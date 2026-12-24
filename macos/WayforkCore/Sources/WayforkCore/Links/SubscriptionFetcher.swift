import Foundation

/// Fetches a subscription body for `SubscriptionDecoder` (docs/design/04-tunnels.md,
/// "Subscriptions"): https only, redirects followed, 15 s, 1 MiB, a neutral User-Agent so
/// converters answer with raw links rather than Clash YAML, and the device headers
/// device-limited panels require ("Device ID and provider notices"). The URL is a bearer
/// token — callers must not log or store it; this type never does.
public enum SubscriptionFetcher {
    public static let timeout: TimeInterval = 15
    public static let maxBodyBytes = 1_048_576

    public static func fetch(
        _ url: URL, device: DeviceFacts = .current(), session: URLSession? = nil
    ) async throws -> SubscriptionResponse {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            throw ProxyLinkError.unsupported("subscriptions must use https")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Wayfork/\(WayforkCore.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain, */*;q=0.1", forHTTPHeaderField: "Accept")
        // The host the user pasted, before any redirect, keys the device ID.
        let deviceHeaders = device.headers(host: url.host ?? "")
        for (name, value) in deviceHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let client = session ?? URLSession(configuration: configuration)
        defer { if session == nil { client.invalidateAndCancel() } }
        do {
            let (bytes, response) = try await client.bytes(
                for: request, delegate: SubscriptionRedirects(original: url))
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else {
                throw ProxyLinkError.invalid("no HTTP response")
            }
            guard http.url?.scheme?.lowercased() == "https" else {
                throw ProxyLinkError.unsupported("subscription redirected away from https")
            }
            if (300...399).contains(http.statusCode),
                let location = http.value(forHTTPHeaderField: "Location"),
                URL(string: location, relativeTo: http.url)?.scheme?.lowercased() != "https"
            {
                throw ProxyLinkError.unsupported("subscription redirected away from https")
            }
            guard (200...299).contains(http.statusCode) else {
                throw ProxyLinkError.invalid("server answered \(http.statusCode)")
            }
            let verdict = DeviceLimitStatus { http.value(forHTTPHeaderField: $0) }
            return try await readBody(
                bytes, verdict: verdict, sentDeviceID: deviceHeaders["x-hwid"] != nil)
        } catch let error as ProxyLinkError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw ProxyLinkError.invalid(describe(error))
        }
    }

    /// A device verdict remains useful even if its optional notice cannot be decoded.
    static func readBody<Bytes: AsyncSequence>(
        _ bytes: Bytes, verdict: DeviceLimitStatus, sentDeviceID: Bool
    ) async throws -> SubscriptionResponse where Bytes.Element == UInt8 {
        func result(_ text: String) -> SubscriptionResponse {
            SubscriptionResponse(body: text, deviceLimit: verdict, sentDeviceID: sentDeviceID)
        }
        if verdict == .limitReached { return result("") }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < maxBodyBytes else {
                    throw ProxyLinkError.invalid("subscription is larger than 1 MiB")
                }
                data.append(byte)
            }
        } catch  where verdict == .rejected {
            try Task.checkCancellation()
            return result("")
        }
        guard let body = String(data: data, encoding: .utf8) else {
            if verdict == .rejected { return result("") }
            throw ProxyLinkError.invalid("subscription is not text")
        }
        return result(body)
    }

    /// Do not surface transport errors containing the subscription URL.
    static func describe(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: "timed out"
        case .cannotFindHost, .dnsLookupFailed: "DNS lookup failed"
        case .cannotConnectToHost, .networkConnectionLost: "connection failed"
        case .notConnectedToInternet: "no internet connection"
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            "TLS handshake or certificate verification failed"
        default: "could not fetch subscription"
        }
    }
}

/// Validate the next request before any token or device information is sent.
final class SubscriptionRedirects: NSObject, URLSessionTaskDelegate {
    let original: URL

    init(original: URL) { self.original = original }

    func checked(_ request: URLRequest) -> URLRequest? {
        guard let target = request.url,
            target.scheme?.lowercased() == "https", target.host?.isEmpty == false
        else { return nil }
        var next = request
        if target.host?.lowercased() != original.host?.lowercased()
            || (target.port ?? 443) != (original.port ?? 443)
        {
            for header in ["x-hwid", "x-device-os", "x-ver-os", "x-device-model", "Referer"] {
                next.setValue(nil, forHTTPHeaderField: header)
            }
        }
        return next
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(checked(request))
    }
}
