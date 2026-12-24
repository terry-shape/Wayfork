import Foundation
import Testing

@testable import WayforkCore

@Test func connectionCheckDistinguishesStagesWithoutExposingDetails() {
    #expect(ConnectionPath(status: 302).possiblePortal)
    #expect(ConnectionPath(status: 204).rows.allSatisfy { $0.state == .passed })
    let tls = ConnectionChecks.failure(URLError(.serverCertificateUntrusted), stage: nil)
    #expect(tls.rows.map(\.state) == [.passed, .passed, .failed, .skipped])
    #expect(ConnectionChecks.failure(URLError(.timedOut), stage: .dns).stage == .dns)
    #expect(ConnectionChecks.failure(URLError(.timedOut), stage: nil).stage == nil)
    #expect(ConnectionChecks.nodeVerdict(addresses: ["198.18.0.1"], code: 0) == .fake)
    #expect(ConnectionChecks.nodeVerdict(addresses: ["192.0.2.1"], code: 0) == .resolved)
}
