import Foundation
import WayforkCore

extension AppModel {
    /// Snapshot local evidence before starting the reference requests so the
    /// check cannot report its own traffic as a recent application failure.
    func checkConnection(tunnelID: UUID?) async -> ConnectionReport {
        let tunnel = tunnelID.flatMap { store.tunnel(id: $0) }
        let running = status?.engine.isRunning == true
        let snapshot = SystemDNS.snapshot()
        let previous = appliedSystemDNS
        let changed = lastNetworkChange
        let now = Date()
        let id = tunnel?.id.uuidString.lowercased()
        let host = running && tunnel?.isEnabled == true ? tunnel?.kind.serverHosts.first : nil
        let latest = failedHosts.first {
            $0.exit == id && $0.lastSeen >= now.addingTimeInterval(-FailedText.recentWindow)
        }
        let udp = id.flatMap { traffic?.tunnels[$0]?.oneWayUDPFlows } ?? 0
        let override = settings.overrideSystemDNS ? SingBoxConfigGenerator.resolverAddress : nil
        let direct = settings.directDNS
        let dnsProblem: Bool =
            switch status?.resolverOverride {
            case .failed, .shadowed: override != nil
            default: false
            }

        var rows: [ConnectionCheckRow] = [
            snapshot.router == nil
                ? ConnectionCheckRow("IPv4", .warning, "No default gateway detected")
                : ConnectionCheckRow("IPv4", .passed, "Default gateway detected")
        ]
        if case .failed = status?.engine {
            rows.append(.init("Engine", .failed, "Local routing engine failed. Check Logs."))
        } else if !running {
            rows.append(
                .init(
                    "Engine", .skipped,
                    desiredOn ? "Waiting for the routing engine" : "Wayfork is off"))
        } else {
            rows.append(.init("Engine", .passed, "Routing engine running"))
        }
        if running {
            if dnsProblem {
                rows.append(
                    .init("DNS plan", .warning, "System DNS override failed or is shadowed"))
            } else if let previous {
                if snapshot.requiresApply(after: previous, override: override, directDNS: direct) {
                    rows.append(
                        .init(
                            "DNS plan", .warning,
                            "Current network differs from the last accepted plan. Retry after it updates."
                        ))
                } else {
                    let text =
                        changed.map {
                            "Matches the plan. Network change \(max(0, Int(now.timeIntervalSince($0)))) s ago."
                        } ?? "Matches the last accepted plan"
                    rows.append(.init("DNS plan", .passed, text))
                }
            } else {
                rows.append(.init("DNS plan", .skipped, "No accepted plan to compare"))
            }
        }

        async let pathCheck = ConnectionChecks.currentRoute()
        async let nodeCheck = ConnectionChecks.node(host)
        let exit = await checkTunnel(tunnel, running: running)
        let (path, node) = await (pathCheck, nodeCheck)
        rows.append(contentsOf: path.rows)
        rows.append(node.row)
        rows.append(exit)
        if udp > 0 {
            rows.append(
                .init(
                    "UDP", .warning,
                    "\(udp) one-way flows on this exit. Replies may be missing."))
        }
        if let latest {
            rows.append(
                .init(
                    "App traffic", .warning,
                    "Latest on this exit in 5 min · \(FailedText.summary(latest))"))
        } else if running, id != nil {
            rows.append(.init("App traffic", .skipped, "No failure recorded on this exit in 5 min"))
        }
        let moved =
            SystemDNS.snapshot().requiresApply(
                after: snapshot, override: override, directDNS: direct)
            || lastNetworkChange != changed || running != (status?.engine.isRunning == true)
        if moved {
            rows.append(.init("Network", .warning, "Network or engine changed during this run"))
        }
        return ConnectionReport(
            rows: rows,
            advice: moved
                ? "Run again once the connection settles."
                : ConnectionReport.suggestion(path: path, node: node, tunnel: exit))
    }

    private func checkTunnel(_ tunnel: Tunnel?, running: Bool) async -> ConnectionCheckRow {
        guard let tunnel, tunnel.isEnabled else {
            return .init("Tunnel", .skipped, "No enabled tunnel selected")
        }
        guard running else { return .init("Tunnel", .skipped, "Requires the routing engine") }
        guard !missingSecrets.contains(tunnel.id) else {
            return .init("Tunnel", .failed, "Missing credentials. Check the tunnel settings.")
        }
        let target = RuleTarget.tunnel(tunnel.id)
        guard !isProbing else { return .init("Tunnel", .skipped, "Another test is running") }
        guard probeExitInactiveReason(for: target) == nil else {
            return .init("Tunnel", .failed, "Tunnel is not connected. Check its status in Tunnels.")
        }
        let request = ProbeRequest(
            host: ConnectionChecks.reference.host ?? "", exitTag: target.outboundTag)
        let response = await ConnectionChecks.bounded(seconds: LatencyProbe.onDemandTimeout + 2) {
            try? await self.client.probe(request)
        }
        guard let response, let result = response else {
            return .init("Tunnel", .warning, "No reply from the local service")
        }
        if result.ok, let ms = result.milliseconds {
            return .init("Tunnel", .passed, "Reference host reached via this exit in \(ms) ms")
        }
        switch result.error {
        case .busy: return .init("Tunnel", .skipped, "Another test is running")
        case .notRunning, .invalidExit:
            return .init("Tunnel", .skipped, "Exit unavailable. Check the routing engine.")
        case .timeout: return .init("Tunnel", .failed, "Reference probe timed out on this exit")
        default: return .init("Tunnel", .failed, "Reference probe failed on this exit")
        }
    }
}
