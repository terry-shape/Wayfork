import Foundation

/// One reference request using the current rules and one system lookup for
/// the first configured endpoint. No secrets, raw errors or log writes.
public enum ConnectionChecks {
    public static let reference = URL(string: LatencyProbe.url)!

    /// Return on the first result, deadline or caller cancellation. A blocking
    /// system resolver can finish later without changing an already closed sheet.
    public static func bounded<Value: Sendable>(
        seconds: TimeInterval, _ operation: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let stream = AsyncStream<Value> { continuation in
            let worker = Task.detached {
                let value = await operation()
                continuation.yield(value)
                continuation.finish()
            }
            let timer = Task.detached {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                worker.cancel()
                timer.cancel()
            }
        }
        for await value in stream { return value }
        return nil
    }

    public static func node(_ host: String?) async -> NodeLookup {
        guard let host, !host.isEmpty else { return .skipped }
        if IPv4Prefix(host)?.isHost == true { return .literal }
        return await bounded(seconds: 5) {
            let result = HostResolver.lookupIPv4(host)
            return nodeVerdict(addresses: result.addresses, code: result.code)
        } ?? .timeout
    }

    static func nodeVerdict(addresses: [String], code: Int32) -> NodeLookup {
        if code == EAI_NONAME || code == EAI_NODATA { return .missing }
        if code != 0 { return .error }
        guard !addresses.isEmpty else { return .missing }
        return addresses.allSatisfy(FakeIPIndex.isFakeIP) ? .fake : .resolved
    }

    public static func currentRoute() async -> ConnectionPath {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let delegate = ReferenceRequest()
        let session = URLSession(
            configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(session: session, continuation: continuation)
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    static func failure(
        _ error: Error?, stage: ConnectionPath.Stage?, usedQUIC: Bool = false
    ) -> ConnectionPath {
        let source = error as NSError?
        let underlying = source?.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix =
            underlying?.domain == NSPOSIXErrorDomain
            ? underlying?.code
            : (source?.domain == NSPOSIXErrorDomain ? source?.code : nil)
        let code = (error as? URLError)?.code
        func failed(_ at: ConnectionPath.Stage?, _ issue: ConnectionPath.Problem) -> ConnectionPath
        {
            ConnectionPath(stage: at, problem: issue, usedQUIC: usedQUIC)
        }
        switch code {
        case .cannotFindHost: return failed(.dns, .name)
        case .dnsLookupFailed: return failed(.dns, .lookup)
        case .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
            .clientCertificateRejected, .clientCertificateRequired:
            return failed(.tls, .certificate)
        case .secureConnectionFailed: return failed(.tls, .handshake)
        case .timedOut: return failed(stage, .timeout)
        case .badServerResponse, .cannotParseResponse: return failed(.http, .invalidResponse)
        case .notConnectedToInternet: return failed(nil, .route)
        default: break
        }
        switch posix {
        case Int(ECONNREFUSED): return failed(.tcp, .refused)
        case Int(ECONNRESET): return failed(stage ?? .tcp, .reset)
        case Int(ETIMEDOUT): return failed(stage, .timeout)
        case Int(EHOSTUNREACH), Int(ENETUNREACH): return failed(stage, .route)
        default: return failed(code == .cannotConnectToHost ? .tcp : stage, .unavailable)
        }
    }
}

/// URLSession serialises all delegate callbacks on its private queue. Only the
/// HTTP status and the last measured phase survive, never headers or HTML.
private final class ReferenceRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var completion: CheckedContinuation<ConnectionPath, Never>?
    private var status: Int?
    private var stage: ConnectionPath.Stage?
    private var usedQUIC = false

    func start(session: URLSession, continuation: CheckedContinuation<ConnectionPath, Never>) {
        completion = continuation
        session.dataTask(with: ConnectionChecks.reference).resume()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        status = (response as? HTTPURLResponse)?.statusCode
        completionHandler(.cancel)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        status = response.statusCode
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        guard let metrics = metrics.transactionMetrics.last else { return }
        usedQUIC = metrics.networkProtocolName?.hasPrefix("h3") == true
        if metrics.requestStartDate != nil {
            stage = .http
        } else if metrics.secureConnectionStartDate != nil {
            stage = .tls
        } else if metrics.connectStartDate != nil {
            stage = .tcp
        } else if metrics.domainLookupStartDate != nil && metrics.domainLookupEndDate == nil {
            stage = .dns
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        let result =
            status.map { ConnectionPath(status: $0, usedQUIC: usedQUIC) }
            ?? ConnectionChecks.failure(error, stage: stage, usedQUIC: usedQUIC)
        completion?.resume(returning: result)
        completion = nil
    }
}
