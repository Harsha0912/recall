import Foundation

public enum ProgressFetch {
    public static func fetch(progress: @escaping @Sendable (Double) -> Void) -> ModelFolder.Fetch {
        { url in
            let watcher = ProgressWatcher(report: progress)
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (temporaryURL, response) = try await session.download(from: url, delegate: watcher)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw ModelDownloadError.httpStatus(status, url: url.absoluteString)
            }
            progress(1)
            return temporaryURL
        }
    }
}

final class ProgressWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        let watch = task.progress.observe(\.fractionCompleted) { progress, _ in
            report(progress.fractionCompleted)
        }
        lock.withLock { observation = watch }
    }

    deinit {
        observation?.invalidate()
    }
}
