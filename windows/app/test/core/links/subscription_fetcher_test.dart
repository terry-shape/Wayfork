import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/core/links/proxy_link_parser.dart';
import 'package:wayfork/core/links/subscription_device_id.dart';
import 'package:wayfork/core/links/subscription_fetcher.dart';

final class _Headers implements HttpHeaders {
  _Headers([this.values = const {}]);
  final Map<String, List<String>> values;
  @override
  List<String>? operator [](String name) => values[name.toLowerCase()];
  @override
  String? value(String name) => this[name]?.single;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = [value.toString()];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(
    this.statusCode, {
    Map<String, List<String>> headers = const {},
    this.chunks = const [],
  }) : headers = _Headers(headers);
  @override
  final int statusCode;
  @override
  final _Headers headers;
  final List<List<int>> chunks;
  bool read = false;
  @override
  bool get isRedirect => statusCode == 302;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    read = true;
    return Stream.fromIterable(chunks).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Request implements HttpClientRequest {
  _Request(this.send);
  final Future<HttpClientResponse> Function() send;
  @override
  final _Headers headers = _Headers({});
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() => send();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Client implements HttpClient {
  _Client(this.next);
  final Future<_Request> Function(Uri) next;
  @override
  String? userAgent;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri url) => next(url);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final url = Uri.https('panel.example.invalid', '/private-test-marker');
  Future<SubscriptionResponse> fetch(_Response response) =>
      SubscriptionFetcher.fetch(
        url,
        client: _Client((_) async => _Request(() async => response)),
      );

  test(
    'HTTP status and device limit take precedence over unreadable bodies',
    () async {
      const flags = {
        'x-hwid-max-devices-reached': ['false', ' TRUE '],
        'x-hwid-not-supported': ['true'],
      };
      final forbidden = _Response(
        403,
        headers: flags,
        chunks: const [
          [255],
        ],
      );
      await expectLater(
        fetch(forbidden),
        throwsA(
          const ProxyLinkException(
            ProxyLinkError.invalid,
            'server answered 403',
          ),
        ),
      );
      expect(forbidden.read, isFalse);
      final full = _Response(
        200,
        headers: flags,
        chunks: const [
          [255],
        ],
      );
      expect((await fetch(full)).deviceLimit, DeviceLimitStatus.limitReached);
      expect(full.read, isFalse);
    },
  );

  test(
    'device rejection keeps usable notices and tolerates invalid bodies',
    () async {
      const headers = {
        'x-hwid-not-supported': ['true'],
      };
      for (final chunks in [
        [utf8.encode('notice')],
        [
          <int>[255],
        ],
        [Uint8List(SubscriptionFetcher.maxBodyBytes + 1)],
      ]) {
        final response = await fetch(
          _Response(200, headers: headers, chunks: chunks),
        );
        expect(response.deviceLimit, DeviceLimitStatus.rejected);
        expect(response.body, chunks.first.length == 6 ? 'notice' : '');
      }
      await expectLater(
        fetch(
          _Response(
            200,
            chunks: const [
              [255],
            ],
          ),
        ),
        throwsA(
          const ProxyLinkException(
            ProxyLinkError.invalid,
            'subscription is not text',
          ),
        ),
      );
    },
  );

  test(
    'the exact cap is accepted and the first excess byte cancels the stream',
    () async {
      final full = Uint8List(SubscriptionFetcher.maxBodyBytes);
      expect(
        (await fetch(_Response(200, chunks: [full]))).body.length,
        full.length,
      );
      var readPastCap = false;
      Stream<List<int>> chunks() async* {
        yield full;
        yield [0];
        readPastCap = true;
      }

      await expectLater(
        SubscriptionFetcher.readBody(
          chunks(),
          verdict: DeviceLimitStatus.none,
          sentDeviceId: false,
        ),
        throwsA(
          const ProxyLinkException(
            ProxyLinkError.invalid,
            'subscription is larger than 1 MiB',
          ),
        ),
      );
      expect(readPastCap, isFalse);
    },
  );

  test('the device identifier stays on the original HTTPS origin', () async {
    final requests = <_Request>[];
    final responses = [
      _Response(
        302,
        headers: const {
          'location': ['/relative'],
        },
      ),
      _Response(
        302,
        headers: const {
          'location': ['https://cdn.example.invalid/list'],
        },
      ),
      _Response(200),
    ];
    final client = _Client((uri) async {
      final request = _Request(() async => responses.removeAt(0));
      requests.add(request);
      return request;
    });
    const device = DeviceFacts(
      machineId: 'fake',
      os: 'Windows',
      osVersion: '11',
    );
    await SubscriptionFetcher.fetch(url, device: device, client: client);
    expect(requests, hasLength(3));
    expect(requests.every((request) => !request.followRedirects), isTrue);
    for (final request in requests.take(2)) {
      expect(request.headers.value('x-hwid'), isNotNull);
    }
    expect(requests.last.headers.value('x-hwid'), isNull);
    expect(requests.last.headers.value('x-device-os'), isNull);
  });

  test('a downgrade stops before the redirected request', () async {
    var requests = 0;
    final client = _Client((uri) async {
      requests++;
      return _Request(
        () async => _Response(
          302,
          headers: const {
            'location': ['http://example.invalid/'],
          },
        ),
      );
    });
    await expectLater(
      SubscriptionFetcher.fetch(url, client: client),
      throwsA(
        const ProxyLinkException(
          ProxyLinkError.unsupported,
          'subscription redirected away from https',
        ),
      ),
    );
    expect(requests, 1);
  });

  test('transport errors cannot echo bearer URLs', () async {
    final client = _Client(
      (uri) async => throw HttpException('bad $uri', uri: uri),
    );
    await expectLater(
      SubscriptionFetcher.fetch(url, client: client),
      throwsA(
        const ProxyLinkException(
          ProxyLinkError.invalid,
          'invalid HTTP response',
        ),
      ),
    );
  });

  testWidgets('connection and response share one deadline', (tester) async {
    const wait = Duration(seconds: 9);
    final client = _Client((uri) async {
      await Future<void>.delayed(wait);
      return _Request(() async {
        await Future<void>.delayed(wait);
        return _Response(200);
      });
    });
    final result = expectLater(
      SubscriptionFetcher.fetch(url, client: client),
      throwsA(const ProxyLinkException(ProxyLinkError.invalid, 'timed out')),
    );
    await tester.pump(wait);
    await tester.pump(const Duration(seconds: 6));
    await result;
    await tester.pump(wait);
  });
}
