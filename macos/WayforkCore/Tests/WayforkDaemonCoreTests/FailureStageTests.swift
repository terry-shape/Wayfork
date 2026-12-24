import Foundation
import Testing
import WayforkCore

@testable import WayforkDaemonCore

@Test func failureStageRecordsOnlyTheLatestOperation() throws {
    let cases: [(String, String?, FailureReason)] = [
        ("dial tcp: lookup test.invalid: i/o timeout", "DNS", .noAnswer),
        (
            "lookup test.invalid: server misbehaving", "DNS",
            .other("lookup test.invalid: server misbehaving")
        ),
        ("lookup test.invalid: no such host", "DNS", .noSuchName),
        ("dial tcp: context deadline exceeded", "TCP", .noAnswer),
        ("dial tcp: connection refused", "TCP", .refused),
        ("read tcp: connection reset by peer", "TCP", .reset),
        ("tls handshake timed out", "TLS", .noAnswer),
        (
            "tls: failed to verify certificate: x509: bad date", "TLS",
            .other("tls: failed to verify certificate: x509: bad date")
        ),
        ("read udp: i/o timeout", "UDP", .noAnswer),
        ("dial tcp: no route to host", "Route", .other("dial tcp: no route to host")),
        ("wireguard handshake timeout", "Tunnel", .noAnswer),
        ("HTTP status 503", "Target", .other("HTTP status 503")),
        ("i/o timeout", nil, .noAnswer),
    ]
    var tracker = FailedConnections()
    for (index, item) in cases.enumerated() {
        let (text, stage, reason) = item
        tracker.ingest(
            "[\(index) 1ms] connection: open connection to test.invalid:443 using outbound/vless[t-lab]: \(text)",
            level: .info, at: Date(timeIntervalSince1970: Double(index)))
        let row = try #require(tracker.snapshot.first)
        #expect(row.count == index + 1)
        #expect(row.stage == stage)
        #expect(row.reason == reason)
        let data = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(FailedHost.self, from: data) == row)
        if stage == nil { #expect(!String(decoding: data, as: UTF8.self).contains("\"stage\"")) }
    }
}
