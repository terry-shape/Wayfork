import Foundation

/// Fixed descriptions, timings and counts only. Never copy raw network errors or identifiers.
public struct ConnectionCheckRow: Sendable, Equatable {
    public enum State: String, Sendable { case passed, failed, warning, skipped }
    public let title: String
    public let state: State
    public let message: String

    public init(_ title: String, _ state: State, _ message: String) {
        self.title = title
        self.state = state
        self.message = message
    }

    var plainText: String { "\(title) [\(state.rawValue)] \(message)" }
}

public struct ConnectionPath: Sendable, Equatable {
    public enum Stage: Int, Sendable, CaseIterable {
        case dns, tcp, tls, http
    }

    public enum Problem: String, Sendable {
        case timeout = "Timed out"
        case name = "Name missing or no DNS answer"
        case lookup = "Resolver error"
        case refused = "Connection refused"
        case reset = "Connection reset"
        case route = "No route to host"
        case certificate = "Certificate could not be verified"
        case handshake = "TLS handshake or protocol error"
        case invalidResponse = "Invalid HTTP response"
        case unavailable = "Connection failed"
    }

    let stage: Stage?
    let problem: Problem?
    let status: Int?
    let usedQUIC: Bool

    public init(status: Int, usedQUIC: Bool = false) {
        stage = .http
        self.status = status
        problem = nil
        self.usedQUIC = usedQUIC
    }

    public init(stage: Stage?, problem: Problem, usedQUIC: Bool = false) {
        self.stage = stage
        self.problem = problem
        status = nil
        self.usedQUIC = usedQUIC
    }

    var possiblePortal: Bool {
        guard let status else { return false }
        return status == 200 || status == 511 || (300...399).contains(status)
    }

    public var rows: [ConnectionCheckRow] {
        guard let stage else {
            return [
                ConnectionCheckRow(
                    "Current route", .failed,
                    (problem?.rawValue ?? "Failed") + ". The system did not report the stage.")
            ]
        }
        let labels = ["DNS", "TCP", "TLS", "HTTPS"]
        let passed = [
            "Host resolved", "Port 443 connected", "Certificate verified", "HTTP 204 received",
        ]
        return Stage.allCases.map { step in
            let label = labels[step.rawValue]
            if step == .tcp && usedQUIC {
                return ConnectionCheckRow(label, .skipped, "The system used HTTP/3 over QUIC")
            }
            if step.rawValue < stage.rawValue || (step == stage && status == 204) {
                return ConnectionCheckRow(label, .passed, passed[step.rawValue])
            }
            if step.rawValue > stage.rawValue {
                return ConnectionCheckRow(label, .skipped, "Previous step failed")
            }
            if let problem { return ConnectionCheckRow(label, .failed, problem.rawValue) }
            let code = status.map(String.init) ?? "unknown"
            return ConnectionCheckRow(
                "HTTPS", .warning,
                possiblePortal
                    ? "HTTP \(code). A network sign-in page may be present."
                    : "HTTP \(code). Expected 204 from the reference site.")
        }
    }
}

public enum NodeLookup: String, Sendable {
    case literal = "The endpoint is an IPv4 address"
    case resolved = "System resolver returned IPv4"
    case fake = "Only a Wayfork fake IP was returned. The engine may resolve the name separately."
    case missing = "Name missing or no IPv4 answer"
    case timeout = "System DNS timed out"
    case error = "Resolver error"
    case skipped = "Requires an enabled tunnel and Wayfork on"

    public var row: ConnectionCheckRow {
        let state: ConnectionCheckRow.State =
            switch self {
            case .literal, .skipped: .skipped
            case .fake: .warning
            case .resolved: .passed
            case .missing, .timeout, .error: .failed
            }
        return ConnectionCheckRow("Node DNS", state, rawValue)
    }
}

public struct ConnectionReport: Sendable {
    public let rows: [ConnectionCheckRow]
    public let advice: String

    public init(rows: [ConnectionCheckRow], advice: String) {
        self.rows = rows
        self.advice = advice
    }

    public var plainText: String {
        (["Wayfork connection check · current rules · cp.cloudflare.com"]
            + rows.map(\.plainText) + [advice]).joined(separator: "\n")
    }

    public static func suggestion(
        path: ConnectionPath, node: NodeLookup, tunnel: ConnectionCheckRow
    ) -> String {
        if path.possiblePortal {
            return
                "Open the Wi-Fi sign-in page in a browser and retry. Redirects were not followed."
        }
        if path.problem == .certificate {
            return "Check the clock and Wi-Fi sign-in. Keep certificate checks enabled."
        }
        if path.stage == .dns || node.row.state == .failed {
            return "Check the network DNS and the node name. Compare with a mobile hotspot."
        }
        if path.status != 204 {
            return
                "The reference request failed under the current rules. Check Wi-Fi sign-in and compare with a hotspot."
        }
        if tunnel.state == .failed {
            return
                "The reference site responded. Check the selected tunnel and compare the same tunnel on a hotspot."
        }
        return
            "If one site still fails, use Test in Rules and check recent failures in Logs. A single check cannot establish a network block."
    }
}
