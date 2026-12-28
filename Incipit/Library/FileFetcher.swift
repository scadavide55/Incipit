import Foundation

/// A problem with a download, described for the person waiting for it.
struct DownloadError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    static let damaged = DownloadError(message: "The downloaded file is damaged. Press Retry to download it again.")

    static func http(_ status: Int) -> DownloadError {
        switch status {
        case 401, 403, 404, 410:
            DownloadError(message: "This file is no longer available on Hugging Face.")
        case 429, 500...599:
            DownloadError(message: "Hugging Face is busy right now. Wait a few minutes, then press Retry.")
        default:
            DownloadError(message: "Hugging Face answered with an error (\(status)). Press Retry to try again.")
        }
    }

    static func explain(_ error: Error) -> DownloadError {
        if let error = error as? DownloadError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return DownloadError(message: "You appear to be offline. Check your internet connection, then press Retry.")
            case .networkConnectionLost, .timedOut:
                return DownloadError(message: "The connection was lost. Press Retry to continue where it stopped.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed:
                return DownloadError(message: "Hugging Face could not be reached. Check your internet connection, then press Retry.")
            default:
                break
            }
        }
        let cocoa = error as NSError
        if cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSFileWriteOutOfSpaceError
            || cocoa.domain == NSPOSIXErrorDomain && cocoa.code == Int(ENOSPC) {
            return DownloadError(message: "The disk is full. Free some space, then press Retry.")
        }
        return DownloadError(message: "The download failed: \(error.localizedDescription)")
    }
}

/// Downloads one file to disk, continuing from whatever is already there.
final class FileFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64) -> Void
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var reported = Date.distantPast
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    private init(destination: URL, progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    /// - Parameter progress: the number of bytes now on disk, a few times a second.
    static func fetch(_ url: URL, to destination: URL, expectedSize: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        var start = size(of: destination)
        if start > expectedSize {
            try FileManager.default.removeItem(at: destination)
            start = 0
        }
        if start == expectedSize, start > 0 { return progress(start) }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if start > 0 { request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range") }

        let fetcher = FileFetcher(destination: destination, progress: progress)
        fetcher.written = start
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: fetcher, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                fetcher.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        // A server that closes early must not pass for a finished file.
        guard size(of: destination) == expectedSize else {
            throw DownloadError(message: "The connection was lost. Press Retry to continue where it stopped.")
        }
    }

    static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Hugging Face sends large files through another server, which must get the same range.
        var redirected = request
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") {
            redirected.setValue(range, forHTTPHeaderField: "Range")
        }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 || status == 206 else { throw DownloadError.http(status) }
            if !FileManager.default.fileExists(atPath: destination.path) {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: destination)
            if status == 206 {
                try handle.seekToEnd()
            } else {
                // The server sent the whole file again.
                try handle.truncate(atOffset: 0)
                written = 0
            }
            self.handle = handle
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
            written += Int64(data.count)
            if -reported.timeIntervalSinceNow > 0.2 {
                reported = Date()
                progress(written)
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        progress(written)
        if let problem = failure ?? error {
            continuation?.resume(throwing: problem)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
