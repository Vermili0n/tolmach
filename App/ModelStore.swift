import Foundation
import zlib

/// Downloads TinyASR model files once and keeps them unpacked in Application Support.
enum ModelStore {
    /// Pinned revision of the official model repository: the one the pinned library commit reads.
    private static let base = URL(
        string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/"
    )!

    static var directory: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("models", isDirectory: true)
    }

    static func localURL(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: localURL(name))
    }

    /// name: the unpacked file name ("th-lo.tzf", "silero_vad.onnx"). Returns its local URL.
    static func ensure(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        let destination = localURL(name)
        if fm.fileExists(atPath: destination.path) { return destination }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let packed = try await Downloader().download(base.appendingPathComponent(name + ".gz"), progress: progress)
        defer { try? fm.removeItem(at: packed) }

        let unpacked = directory.appendingPathComponent("." + name + ".part")
        try? fm.removeItem(at: unpacked)
        try gunzip(packed, to: unpacked)
        try fm.moveItem(at: unpacked, to: destination)

        // Models can be downloaded again: keep them out of device backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var marked = destination
        try? marked.setResourceValues(values)
        return destination
    }

    /// gzread also passes plain data through, so a server that already unpacked the file is fine.
    private static func gunzip(_ source: URL, to destination: URL) throws {
        guard let input = gzopen(source.path, "rb") else {
            throw ASRError(message: "Не удалось открыть скачанный файл")
        }
        defer { gzclose(input) }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = gzread(input, &buffer, UInt32(buffer.count))
            if count < 0 { throw ASRError(message: "Скачанный файл повреждён") }
            if count == 0 { break }
            try output.write(contentsOf: Data(buffer[0..<Int(count)]))
        }
    }
}

/// One file download with progress, as an async call.
private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private var progress: (@Sendable (Double) -> Void)?
    private var result: URL?
    private var failure: Error?

    func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        self.progress = progress
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            failure = ASRError(message: "Сервер моделей ответил \(http.statusCode)")
            return
        }
        // The system deletes `location` when this method returns: move the file first.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            result = kept
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { continuation = nil }
        if let error {
            continuation?.resume(throwing: error)
        } else if let result {
            continuation?.resume(returning: result)
        } else {
            continuation?.resume(throwing: failure ?? URLError(.badServerResponse))
        }
    }
}
