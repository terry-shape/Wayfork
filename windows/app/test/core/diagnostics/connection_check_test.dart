import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayfork/core/diagnostics/connection_check.dart';

void main() {
  test(
    'connection checks distinguish portal, TLS and truncated requests',
    () async {
      final code = await ConnectionChecks.statusLine(
        Stream.fromIterable([
          ascii.encode('HTTP/1.'),
          ascii.encode('1 302 Found\r\nLocation: private-marker'),
        ]),
      );
      expect(PathResult.http(code).possiblePortal, isTrue);
      expect(
        const PathResult.http(
          204,
        ).rows.every((r) => r.state == CheckState.passed),
        isTrue,
      );
      const failed = PathResult.failure(PathStage.tls, PathProblem.certificate);
      expect(failed.rows.map((r) => r.state), [
        CheckState.passed,
        CheckState.passed,
        CheckState.failed,
        CheckState.skipped,
      ]);
      expect(
        PathProblem.fromError(TimeoutException('marker'), PathStage.tcp),
        PathProblem.timeout,
      );
      expect(
        PathProblem.fromError(
          const SocketException('marker', osError: OSError('refused', 10061)),
          PathStage.tcp,
        ),
        PathProblem.refused,
      );
      await expectLater(
        ConnectionChecks.statusLine(Stream.value(List.filled(513, 65))),
        throwsFormatException,
      );
    },
  );
}
