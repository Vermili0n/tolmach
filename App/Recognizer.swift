import Foundation

/// Owns the TinyASR model and the live session; all native calls run on one serial queue.
final class Recognizer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tolmach.asr", qos: .userInitiated)
    private var model: ASRModel?
    private var pack: String?
    private var session: ASRSession?

    private let lock = NSLock()
    private var backlog = 0   // samples waiting in the queue

    /// Set once, before `open`. Called on the main thread, in order.
    var onEvents: (@MainActor ([ASREvent]) -> Void)?

    /// Loads the pack (kept in memory between runs while it is the same one) and starts a session.
    func open(pack: String, asrPath: String, vadPath: String, language: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    self.session = nil
                    if self.model == nil || self.pack != pack {
                        self.model = nil
                        self.model = try ASRModel(asrPath: asrPath, vadPath: vadPath)
                        self.pack = pack
                    }
                    guard let model = self.model else { throw ASRError(message: "Модель не загружена") }
                    self.session = try ASRSession(model: model, language: language)
                    continuation.resume()
                } catch {
                    self.model = nil
                    self.pack = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Safe from any thread.
    func push(_ samples: [Float]) {
        lock.lock()
        // If the phone cannot keep up, lose audio and not the freshness: never fall 8 s behind.
        let overloaded = backlog > 16_000 * 8
        if !overloaded { backlog += samples.count }
        lock.unlock()
        if overloaded { return }

        queue.async {
            self.lock.lock()
            self.backlog -= samples.count
            self.lock.unlock()
            guard let session = self.session, let events = try? session.push(samples), !events.isEmpty else { return }
            self.deliver(events)
        }
    }

    /// Ends the session; what was still open comes out as the last events.
    func close() {
        queue.async {
            guard let session = self.session else { return }
            self.session = nil
            if let events = try? session.finish(), !events.isEmpty { self.deliver(events) }
        }
    }

    private func deliver(_ events: [ASREvent]) {
        let handler = onEvents
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(events) }
        }
    }
}
