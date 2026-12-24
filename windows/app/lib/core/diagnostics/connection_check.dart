import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:wayfork/core/ipc/payloads.dart';
import 'package:wayfork/core/rules/fake_ip.dart';

enum CheckState { passed, failed, warning, skipped }

/// Only fixed descriptions, timings and counts enter the copyable report.
final class CheckRow {
  const CheckRow(this.title, this.state, this.message);
  final String title;
  final CheckState state;
  final String message;

  String get plainText => '$title [${state.name}] $message';
}

enum PathStage { dns, tcp, tls, http }

enum PathProblem {
  timeout('Timed out'),
  name('Name missing or no IPv4 answer'),
  lookup('Resolver error'),
  refused('Connection refused'),
  reset('Connection reset'),
  route('No route to host'),
  certificate('Certificate could not be verified'),
  handshake('TLS handshake or protocol error'),
  invalidResponse('Invalid HTTP response'),
  unavailable('Connection failed');

  const PathProblem(this.description);
  final String description;

  static PathProblem fromError(Object error, PathStage stage) {
    if (error is TimeoutException) return timeout;
    if (error is TlsException) {
      final text = error.message.toLowerCase();
      return text.contains('certificate') ||
              text.contains('x509') ||
              (error.osError?.message.toLowerCase().contains('certificate') ??
                  false)
          ? certificate
          : handshake;
    }
    if (error is SocketException) {
      final code = error.osError?.errorCode;
      if (const {10060, 110, 60}.contains(code)) return timeout;
      if (stage == PathStage.dns) {
        return const {11001, 11004, -2}.contains(code) ? name : lookup;
      }
      if (const {10061, 111, 61}.contains(code)) return refused;
      if (const {10054, 104, 54}.contains(code)) return reset;
      if (const {10051, 10065, 101, 113}.contains(code)) return route;
    }
    if (stage == PathStage.http) return invalidResponse;
    if (stage == PathStage.dns) return lookup;
    return unavailable;
  }
}

/// The reference request runs under the user's current routing rules. It is
/// independent of the service probe through a specific tunnel.
final class PathResult {
  const PathResult.http(int this.status)
    : stage = PathStage.http,
      problem = null;
  const PathResult.failure(this.stage, PathProblem this.problem)
    : status = null;
  final PathStage stage;
  final PathProblem? problem;
  final int? status;

  bool get possiblePortal =>
      status == 200 ||
      status == 511 ||
      (status != null && status! >= 300 && status! < 400);

  List<CheckRow> get rows {
    const labels = ['DNS', 'TCP', 'TLS', 'HTTPS'];
    const passed = [
      'IPv4 answer received',
      'Port 443 connected',
      'Certificate verified',
      'HTTP 204 received',
    ];
    return [
      for (final step in PathStage.values)
        if (step.index < stage.index || (step == stage && status == 204))
          CheckRow(labels[step.index], CheckState.passed, passed[step.index])
        else if (step.index > stage.index)
          CheckRow(
            labels[step.index],
            CheckState.skipped,
            'Previous step failed',
          )
        else if (problem != null)
          CheckRow(labels[step.index], CheckState.failed, problem!.description)
        else
          CheckRow(
            'HTTPS',
            CheckState.warning,
            possiblePortal
                ? 'HTTP $status. A network sign-in page may be present.'
                : 'HTTP $status. Expected 204 from the reference site.',
          ),
    ];
  }
}

enum NodeLookup {
  literal(CheckState.skipped, 'The endpoint is an IPv4 address'),
  resolved(CheckState.passed, 'System resolver returned IPv4'),
  fake(
    CheckState.warning,
    'Only a Wayfork fake IP was returned. The engine may resolve the name separately.',
  ),
  missing(CheckState.failed, 'Name missing or no IPv4 answer'),
  timeout(CheckState.failed, 'System DNS timed out'),
  error(CheckState.failed, 'Resolver error'),
  skipped(CheckState.skipped, 'Requires an enabled tunnel and Wayfork on');

  const NodeLookup(this.state, this.message);
  final CheckState state;
  final String message;
  CheckRow get row => CheckRow('Node DNS', state, message);
}

final class ConnectionReport {
  ConnectionReport(List<CheckRow> results, this.advice)
    : rows = List.unmodifiable(results);
  final List<CheckRow> rows;
  final String advice;
  String get plainText => [
    'Wayfork connection check · current rules · cp.cloudflare.com',
    for (final row in rows) row.plainText,
    advice,
  ].join('\n');

  static String suggestion(PathResult path, NodeLookup node, CheckRow tunnel) {
    if (path.possiblePortal) {
      return 'Open the Wi-Fi sign-in page in a browser and retry. Redirects were not followed.';
    }
    if (path.problem == PathProblem.certificate) {
      return 'Check the clock and Wi-Fi sign-in. Keep certificate checks enabled.';
    }
    if (path.stage == PathStage.dns || node.state == CheckState.failed) {
      return 'Check the network DNS and the node name. Compare with a mobile hotspot.';
    }
    if (path.status != 204) {
      return 'The reference request failed under the current rules. Check Wi-Fi sign-in and compare with a hotspot.';
    }
    if (tunnel.state == CheckState.failed) {
      return 'The reference site responded. Check the selected tunnel and compare the same tunnel on a hotspot.';
    }
    return 'If one site still fails, use Test in Rules and check recent failures in Logs. A single check cannot establish a network block.';
  }
}

/// One short-lived run. Only the fixed reference URL receives an HTTP request.
/// No redirect, cookie, subscription, custom trust store or route change.
class ConnectionChecks {
  static const deadline = Duration(seconds: 10);
  static const lookupLimit = Duration(seconds: 5);
  static final reference = Uri.parse(LatencyProbe.url);
  Socket? _socket;
  bool _closed = false;

  void close() {
    _closed = true;
    _disconnect();
  }

  void _disconnect() {
    _socket?.destroy();
    _socket = null;
  }

  Future<List<InternetAddress>> lookup(String host) => InternetAddress.lookup(
    host,
    type: InternetAddressType.IPv4,
  ).timeout(lookupLimit);

  Future<NodeLookup> node(String host) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      return literal.type == InternetAddressType.IPv4
          ? NodeLookup.literal
          : NodeLookup.missing;
    }
    try {
      final addresses = await lookup(host);
      if (addresses.isEmpty) return NodeLookup.missing;
      return addresses.every((a) => FakeIPIndex.isFakeIP(a.address))
          ? NodeLookup.fake
          : NodeLookup.resolved;
    } on Object catch (error) {
      return switch (PathProblem.fromError(error, PathStage.dns)) {
        PathProblem.timeout => NodeLookup.timeout,
        PathProblem.name => NodeLookup.missing,
        _ => NodeLookup.error,
      };
    }
  }

  Future<PathResult> currentRoute() async {
    var stage = PathStage.dns;
    final clock = Stopwatch()..start();
    Duration remaining() {
      final time = deadline - clock.elapsed;
      if (_closed || time <= Duration.zero) throw TimeoutException('closed');
      return time;
    }

    try {
      final addresses = await lookup(reference.host).timeout(remaining());
      if (addresses.isEmpty) {
        return const PathResult.failure(PathStage.dns, PathProblem.name);
      }
      stage = PathStage.tcp;
      final connectLimit = remaining();
      final socket = await Socket.connect(
        addresses.first,
        reference.port,
        timeout: connectLimit,
      );
      _socket = socket;
      remaining();
      stage = PathStage.tls;
      final secure = await SecureSocket.secure(
        socket,
        host: reference.host,
        supportedProtocols: const ['http/1.1'],
      ).timeout(remaining());
      _socket = secure;
      remaining();
      stage = PathStage.http;
      secure.write(
        'GET ${reference.path} HTTP/1.1\r\nHost: ${reference.host}\r\nConnection: close\r\n\r\n',
      );
      await secure.flush().timeout(remaining());
      final code = await statusLine(secure).timeout(remaining());
      return PathResult.http(code);
    } on Object catch (error) {
      return PathResult.failure(stage, PathProblem.fromError(error, stage));
    } finally {
      _disconnect();
    }
  }

  /// Read only the first line. Never retain a portal page or redirect URL.
  static Future<int> statusLine(Stream<List<int>> input) async {
    final line = <int>[];
    await for (final chunk in input) {
      for (final byte in chunk) {
        if (byte == 10) {
          final match = RegExp(
            r'^HTTP/1\.[01] ([1-5][0-9]{2})(?: |\r?$)',
          ).firstMatch(ascii.decode(line));
          if (match != null) return int.parse(match.group(1)!);
          throw const FormatException();
        }
        if (line.length == 512) throw const FormatException();
        line.add(byte);
      }
    }
    throw const FormatException();
  }
}
