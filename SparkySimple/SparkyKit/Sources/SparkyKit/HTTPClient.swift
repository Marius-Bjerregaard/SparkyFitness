import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// URLSession without cookies or a cache: an old session cookie would win over
/// the token on the server, and health data should not lie in a cache file.
public final class HTTPClient: Sendable {
    private let session: URLSession
    private let streams: StreamDelegate
    private let access: AccessKey?

    public init(access: AccessKey? = nil) {
        self.access = access
        streams = StreamDelegate(access: access)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 90
        session = URLSession(configuration: configuration, delegate: streams, delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (response, chunks) = try await stream(for: request)
        var data = Data()
        for try await chunk in chunks { data.append(chunk) }
        return (data, response)
    }

    func stream(
        for request: URLRequest
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        let request = AccessKey.sign(request, with: access)
        let task = session.dataTask(with: request)
        let chunks = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.onTermination = { _ in task.cancel() }
            streams.register(task, chunks: continuation)
        }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                streams.awaitResponse(of: task, continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        do { try AccessKey.check(response, to: request) } catch {
            task.cancel()
            throw error
        }
        return (response, chunks)
    }
}

private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Entry {
        var chunks: AsyncThrowingStream<Data, any Error>.Continuation
        var response: CheckedContinuation<HTTPURLResponse, any Error>?
    }

    private let access: AccessKey?
    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    init(access: AccessKey?) { self.access = access }

    func register(
        _ task: URLSessionTask, chunks: AsyncThrowingStream<Data, any Error>.Continuation
    ) {
        lock.withLock { entries[task.taskIdentifier] = Entry(chunks: chunks) }
    }

    func awaitResponse(
        of task: URLSessionTask, _ continuation: CheckedContinuation<HTTPURLResponse, any Error>
    ) {
        let isWaiting = lock.withLock {
            guard entries[task.taskIdentifier] != nil else { return false }
            entries[task.taskIdentifier]?.response = continuation
            return true
        }
        // Cancelled before it began.
        if !isWaiting { continuation.resume(throwing: URLError(.cancelled)) }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let waiting = lock.withLock {
            let waiting = entries[dataTask.taskIdentifier]?.response
            entries[dataTask.taskIdentifier]?.response = nil
            return waiting
        }
        guard let response = response as? HTTPURLResponse else {
            waiting?.resume(throwing: URLError(.badServerResponse))
            return completionHandler(.cancel)
        }
        waiting?.resume(returning: response)
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(
            AccessKey.isLogin(request.url) ? nil : AccessKey.sign(request, with: access))
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        _ = lock.withLock { entries[dataTask.taskIdentifier]?.chunks.yield(data) }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        let entry = lock.withLock { entries.removeValue(forKey: task.taskIdentifier) }
        entry?.response?.resume(throwing: error ?? URLError(.badServerResponse))
        entry?.chunks.finish(throwing: error)
    }
}
