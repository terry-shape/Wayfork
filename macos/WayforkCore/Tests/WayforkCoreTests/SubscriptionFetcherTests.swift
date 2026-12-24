import Foundation
import Testing

@testable import WayforkCore

private struct BodyBytes: AsyncSequence, AsyncIteratorProtocol {
    var remaining: Int
    var byte: UInt8 = 65

    func makeAsyncIterator() -> BodyBytes { self }

    mutating func next() async -> UInt8? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return byte
    }
}

@Test func subscriptionBodyStopsAtTheFirstExcessByte() async throws {
    let limit = SubscriptionFetcher.maxBodyBytes
    let result = try await SubscriptionFetcher.readBody(
        BodyBytes(remaining: limit), verdict: .none, sentDeviceID: true)
    #expect(result.body.utf8.count == limit)
    await #expect(throws: ProxyLinkError.invalid("subscription is larger than 1 MiB")) {
        try await SubscriptionFetcher.readBody(
            BodyBytes(remaining: limit + 1), verdict: .none, sentDeviceID: true)
    }
}

@Test func subscriptionVerdictSurvivesMalformedNotices() async throws {
    let headers = [
        "x-hwid-max-devices-reached": "false, TRUE ", "x-hwid-not-supported": "true",
    ]
    let verdict = DeviceLimitStatus { headers[$0] }
    #expect(verdict == .limitReached)
    let bad = BodyBytes(remaining: 1, byte: 255)
    for status in [verdict, .rejected] {
        let result = try await SubscriptionFetcher.readBody(
            bad, verdict: status, sentDeviceID: false)
        #expect(result == SubscriptionResponse(body: "", deviceLimit: status, sentDeviceID: false))
    }
    let notice = try await SubscriptionFetcher.readBody(
        BodyBytes(remaining: 3), verdict: .rejected, sentDeviceID: true)
    #expect(notice.body == "AAA")
    let aborted = AsyncThrowingStream<UInt8, Error> { $0.finish(throwing: URLError(.timedOut)) }
    let rejected = try await SubscriptionFetcher.readBody(
        aborted, verdict: .rejected, sentDeviceID: true)
    #expect(rejected.deviceLimit == .rejected)
    #expect(rejected.body.isEmpty)
    await #expect(throws: ProxyLinkError.invalid("subscription is not text")) {
        try await SubscriptionFetcher.readBody(bad, verdict: .none, sentDeviceID: false)
    }
}

@Test func subscriptionRedirectsKeepDeviceHeadersOnOriginalOriginOnly() throws {
    let origin = try #require(URL(string: "https://panel.example.invalid/private-marker"))
    let policy = SubscriptionRedirects(original: origin)
    var request = URLRequest(url: origin)
    request.setValue("sentinel", forHTTPHeaderField: "x-hwid")
    request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer")
    #expect(policy.checked(request)?.value(forHTTPHeaderField: "x-hwid") == "sentinel")
    request.url = URL(string: "http://panel.example.invalid/list")
    #expect(policy.checked(request) == nil)
    for url in ["https://cdn.example.invalid/list", "https://panel.example.invalid:8443/list"] {
        request.url = URL(string: url)
        let safe = try #require(policy.checked(request))
        #expect(safe.value(forHTTPHeaderField: "x-hwid") == nil)
        #expect(safe.value(forHTTPHeaderField: "Referer") == nil)
    }
    let error = URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLErrorKey: origin])
    #expect(SubscriptionFetcher.describe(error) == "DNS lookup failed")
}
