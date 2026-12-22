import Foundation

/// Reads the live view HTTP stream. Complete frames are handed over immediately.
final class LiveStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum End { case closed(Error?), resync }

    private let onFrame: @Sendable (LiveviewFrame, Double) -> Void
    private let onFocus: @Sendable ([FocusFrame]) -> Void
    private let parser = LiveviewParser()
    private let lock = NSLock()
    private var session: URLSession?
    private var continuation: CheckedContinuation<End, Never>?
    private var cancelled = false

    /// Callbacks run on the network queue.
    init(onFrame: @escaping @Sendable (LiveviewFrame, Double) -> Void, 
         onFocus: @escaping @Sendable ([FocusFrame]) -> Void) {
        self.onFrame = onFrame
        self.onFocus = onFocus
    }

    func run(url: URL) async -> End {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let config = URLSessionConfiguration.ephemeral
                config.allowsCellularAccess = false
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.timeoutIntervalForRequest = 4 // idle time without a single byte
                config.timeoutIntervalForResource = 7 * 24 * 3600
                config.networkServiceType = .video
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                queue.qualityOfService = .userInteractive
                let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
                // Created before the session is shared: a cancelled session must not create tasks.
                let task = session.dataTask(with: url)

                lock.lock()
                let alreadyCancelled = cancelled
                self.continuation = continuation
                self.session = session
                lock.unlock()

                if alreadyCancelled { finish(.closed(nil)) } else { task.resume() }
            }
        } onCancel: {
            lock.lock()
            cancelled = true
            lock.unlock()
            finish(.closed(nil))
        }
    }

    /// Drops the connection together with everything queued inside it.
    func resync() { finish(.resync) }

    private func finish(_ end: End) {
        lock.lock()
        let continuation = self.continuation
        let session = self.session
        self.continuation = nil
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        continuation?.resume(returning: end)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = ProcessInfo.processInfo.systemUptime * 1000
        for packet in parser.append(data) {
            switch packet {
            case .image(let frame): onFrame(frame, now)
            case .frameInfo(let frames): onFocus(frames)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.closed(error))
    }
}
