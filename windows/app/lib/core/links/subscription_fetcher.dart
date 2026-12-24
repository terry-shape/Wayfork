import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:wayfork/core/links/proxy_link_parser.dart';
import 'package:wayfork/core/links/subscription_device_id.dart';
import 'package:wayfork/core/version.dart';

/// The panel's verdict on the device, from the `x-hwid-*` response headers.
enum DeviceLimitStatus {
  none,

  /// `x-hwid-max-devices-reached: true`.
  limitReached,

  /// `x-hwid-not-supported: true`: the panel did not accept the device ID
  /// (or got none).
  rejected;

  /// Reads the status from response headers; [header] looks a name up
  /// case-insensitively, values compare case-insensitively to `true`.
  static DeviceLimitStatus fromHeaders(String? Function(String name) header) {
    bool isTrue(String name) =>
        header(
          name,
        )?.split(',').any((value) => value.trim().toLowerCase() == 'true') ??
        false;
    if (isTrue('x-hwid-max-devices-reached')) return limitReached;
    if (isTrue('x-hwid-not-supported')) return rejected;
    return none;
  }
}

/// A fetched subscription: the body for `SubscriptionDecoder` and the device
/// verdict.
final class SubscriptionResponse {
  const SubscriptionResponse({
    required this.body,
    this.deviceLimit = DeviceLimitStatus.none,
    this.sentDeviceId = true,
  });

  final String body;
  final DeviceLimitStatus deviceLimit;

  /// Whether the request carried `x-hwid`; false only when the machine ID was
  /// unreadable.
  final bool sentDeviceId;
}

/// Fetches a subscription body for `SubscriptionDecoder`
/// (docs/design/04-tunnels.md, "Subscriptions"): https only, redirects
/// followed, 15 s, 1 MiB, a neutral User-Agent so converters answer with raw
/// links rather than Clash YAML, and the device headers device-limited panels
/// require ("Device ID and provider notices"). The URL is a bearer token —
/// callers must not log or store it; this class never does.
abstract final class SubscriptionFetcher {
  static const timeout = Duration(seconds: 15);
  static const maxBodyBytes = 1048576;

  static Future<SubscriptionResponse> fetch(
    Uri url, {
    DeviceFacts? device,
    HttpClient? client,
  }) async {
    if (url.scheme != 'https' || url.host.isEmpty) {
      throw const ProxyLinkException(
        ProxyLinkError.unsupported,
        'subscriptions must use https',
      );
    }
    final http = client ?? HttpClient();
    http.connectionTimeout = timeout;
    http.userAgent = 'Wayfork/${WayforkVersion.app}';
    // The host the user pasted, before any redirect, keys the device ID.
    final deviceHeaders = device?.headers(url.host) ?? const <String, String>{};
    var rejected = false;
    try {
      // One deadline for DNS, connection, all redirects and the response body.
      return await _load(
        http,
        url,
        deviceHeaders,
        () => rejected = true,
      ).timeout(timeout);
    } on ProxyLinkException {
      rethrow;
    } on Object catch (error) {
      // Slow or truncated provider notices are optional once rejection is known.
      if (rejected) {
        return SubscriptionResponse(
          body: '',
          deviceLimit: DeviceLimitStatus.rejected,
          sentDeviceId: deviceHeaders.containsKey('x-hwid'),
        );
      }
      // Transport exception messages can contain the full bearer URL.
      throw ProxyLinkException(ProxyLinkError.invalid, _describe(error));
    } finally {
      if (client == null) http.close(force: true);
    }
  }

  static Future<SubscriptionResponse> _load(
    HttpClient http,
    Uri original,
    Map<String, String> deviceHeaders,
    void Function() onRejection,
  ) async {
    var target = original;
    for (var hops = 0; hops <= 5; hops++) {
      final request = await http.getUrl(target);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'text/plain, */*;q=0.1');
      if (target.origin == original.origin) {
        deviceHeaders.forEach(request.headers.set);
      }
      final response = await request.close();
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.listen(null).cancel();
        if (location == null) {
          throw const ProxyLinkException(
            ProxyLinkError.invalid,
            'missing redirect location',
          );
        }
        target = target.resolve(location);
        if (target.scheme != 'https' || target.host.isEmpty) {
          throw const ProxyLinkException(
            ProxyLinkError.unsupported,
            'subscription redirected away from https',
          );
        }
        continue;
      }
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw ProxyLinkException(
          ProxyLinkError.invalid,
          'server answered ${response.statusCode}',
        );
      }
      final verdict = DeviceLimitStatus.fromHeaders(
        (name) => response.headers[name]?.join(','),
      );
      if (verdict == DeviceLimitStatus.rejected) onRejection();
      return readBody(
        response,
        verdict: verdict,
        sentDeviceId: deviceHeaders.containsKey('x-hwid'),
      );
    }
    throw const ProxyLinkException(
      ProxyLinkError.invalid,
      'too many redirects',
    );
  }

  /// Verdicts apply even if the provider sends an unusable notice body.
  static Future<SubscriptionResponse> readBody(
    Stream<List<int>> body, {
    required DeviceLimitStatus verdict,
    required bool sentDeviceId,
  }) async {
    SubscriptionResponse result(String text) => SubscriptionResponse(
      body: text,
      deviceLimit: verdict,
      sentDeviceId: sentDeviceId,
    );
    if (verdict == DeviceLimitStatus.limitReached) return result('');
    final bytes = BytesBuilder();
    await for (final chunk in body) {
      if (chunk.length > maxBodyBytes - bytes.length) {
        if (verdict == DeviceLimitStatus.rejected) return result('');
        throw const ProxyLinkException(
          ProxyLinkError.invalid,
          'subscription is larger than 1 MiB',
        );
      }
      bytes.add(chunk);
    }
    try {
      return result(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      if (verdict == DeviceLimitStatus.rejected) return result('');
      throw const ProxyLinkException(
        ProxyLinkError.invalid,
        'subscription is not text',
      );
    }
  }

  static String _describe(Object error) => switch (error) {
    TimeoutException() => 'timed out',
    TlsException() => 'TLS handshake or certificate verification failed',
    SocketException(:final message)
        when message.toLowerCase().contains('host lookup') =>
      'DNS lookup failed',
    SocketException() => 'connection failed',
    HttpException() => 'invalid HTTP response',
    _ => 'could not fetch subscription',
  };
}
