part of 'app_model.dart';

/// Read-only snapshot and one on-demand probe through the selected exit.
/// No changes to routes, logging, subscriptions, tunnel state or saved settings.
extension AppModelConnectionCheck on AppModel {
  Future<ConnectionReport> checkConnection(
    String? tunnelID,
    ConnectionChecks checks,
  ) async {
    final tunnel = tunnelID == null ? null : _store.tunnel(tunnelID);
    final running = _status?.engine.isRunning == true;
    final snapshot = _systemDns();
    final previous = _appliedSystemDNS;
    final started = DateTime.now();
    final changed = _lastNetworkChange;
    final id = tunnel?.id;
    final endpoint = running && tunnel?.isEnabled == true
        ? tunnel?.kind.serverHosts.firstOrNull
        : null;
    final latest = failedHosts
        .where(
          (row) =>
              id != null &&
              row.exit == id &&
              !row.lastSeen.isBefore(started.subtract(FailedText.recentWindow)),
        )
        .firstOrNull;
    final udp = id == null ? 0 : _traffic?.tunnels[id]?.oneWayUDPFlows ?? 0;
    final override = _resolverOverrideAddress;
    final direct = _store.settings.directDNS;
    bool differs(SystemDnsSnapshot from, SystemDnsSnapshot to) =>
        to.requiresApply(from, overrideAddress: override, directDNS: direct);
    final resolver = _status?.resolverOverride;
    final dnsProblem =
        override != null &&
        (resolver is ResolverOverrideFailed ||
            resolver is ResolverOverrideShadowed);
    final platform = <CheckRow>[
      if (snapshot.router == null)
        const CheckRow(
          'IPv4',
          CheckState.warning,
          'No default gateway detected',
        )
      else
        const CheckRow('IPv4', CheckState.passed, 'Default gateway detected'),
      if (_status?.engine is EngineStateFailed)
        const CheckRow(
          'Engine',
          CheckState.failed,
          'Local routing engine failed. Check Logs.',
        )
      else if (!running)
        CheckRow(
          'Engine',
          CheckState.skipped,
          _desiredOn ? 'Waiting for the routing engine' : 'Wayfork is off',
        )
      else
        const CheckRow('Engine', CheckState.passed, 'Routing engine running'),
      if (running)
        if (dnsProblem)
          const CheckRow(
            'DNS plan',
            CheckState.warning,
            'System DNS override failed or is shadowed',
          )
        else if (previous == null)
          const CheckRow(
            'DNS plan',
            CheckState.skipped,
            'No accepted plan to compare',
          )
        else if (differs(previous, snapshot))
          const CheckRow(
            'DNS plan',
            CheckState.warning,
            'Current network differs from the last accepted plan. Retry after it updates.',
          )
        else
          CheckRow(
            'DNS plan',
            CheckState.passed,
            changed == null
                ? 'Matches the last accepted plan'
                : 'Matches the plan. Network change ${math.max(0, started.difference(changed).inSeconds)} s ago.',
          ),
    ];
    final (path, node, tunnelCheck) = await (
      checks.currentRoute(),
      endpoint == null
          ? Future.value(NodeLookup.skipped)
          : checks.node(endpoint),
      _connectionTunnelCheck(tunnel, running),
    ).wait;
    final moved =
        differs(snapshot, _systemDns()) ||
        _lastNetworkChange != changed ||
        running != (_status?.engine.isRunning == true);
    return ConnectionReport(
      [
        ...platform,
        ...path.rows,
        node.row,
        tunnelCheck,
        if (udp > 0)
          CheckRow(
            'UDP',
            CheckState.warning,
            '$udp one-way flows on this exit. Replies may be missing.',
          ),
        if (latest != null)
          CheckRow(
            'App traffic',
            CheckState.warning,
            'Latest on this exit in 5 min · ${FailedText.summary(latest)}',
          )
        else if (id != null && running)
          const CheckRow(
            'App traffic',
            CheckState.skipped,
            'No failure recorded on this exit in 5 min',
          ),
        if (moved)
          const CheckRow(
            'Network',
            CheckState.warning,
            'Network or engine changed during this run',
          ),
      ],
      moved
          ? 'Run again once the connection settles.'
          : ConnectionReport.suggestion(path, node, tunnelCheck),
    );
  }

  Future<CheckRow> _connectionTunnelCheck(Tunnel? tunnel, bool running) async {
    if (tunnel == null || !tunnel.isEnabled) {
      return const CheckRow(
        'Tunnel',
        CheckState.skipped,
        'No enabled tunnel selected',
      );
    }
    if (!running) {
      return const CheckRow(
        'Tunnel',
        CheckState.skipped,
        'Requires the routing engine',
      );
    }
    if (_missingSecrets.contains(tunnel.id)) {
      return const CheckRow(
        'Tunnel',
        CheckState.failed,
        'Missing credentials. Check the tunnel settings.',
      );
    }
    final target = RuleTargetTunnel(tunnel.id);
    if (isProbing) {
      return const CheckRow(
        'Tunnel',
        CheckState.skipped,
        'Another test is running',
      );
    }
    if (_probeExitInactiveReason(target) != null) {
      return const CheckRow(
        'Tunnel',
        CheckState.failed,
        'Tunnel is not connected. Check its status in Tunnels.',
      );
    }
    try {
      final result = await _client
          .probe(
            ProbeRequest(
              host: ConnectionChecks.reference.host,
              exitTag: target.outboundTag,
            ),
          )
          .timeout(LatencyProbe.onDemandTimeout + const Duration(seconds: 2));
      if (result.ok && result.milliseconds != null) {
        return CheckRow(
          'Tunnel',
          CheckState.passed,
          'Reference host reached via this exit in ${result.milliseconds} ms',
        );
      }
      return switch (result.error) {
        ProbeErrorKind.busy => const CheckRow(
          'Tunnel',
          CheckState.skipped,
          'Another test is running',
        ),
        ProbeErrorKind.notRunning ||
        ProbeErrorKind.invalidExit => const CheckRow(
          'Tunnel',
          CheckState.skipped,
          'Exit unavailable. Check the routing engine.',
        ),
        ProbeErrorKind.timeout => const CheckRow(
          'Tunnel',
          CheckState.failed,
          'Reference probe timed out on this exit',
        ),
        _ => const CheckRow(
          'Tunnel',
          CheckState.failed,
          'Reference probe failed on this exit',
        ),
      };
    } on Object {
      return const CheckRow(
        'Tunnel',
        CheckState.warning,
        'No reply from the local service',
      );
    }
  }
}
