import Foundation

/// Owns the TinyASR models and the live session; all native calls run on one serial queue.
/// It can hold several languages ("sources") and switch the session between them.
final class Recognizer: @unchecked Sendable {
    struct Source: Sendable {
        let pack: String       // TinyASR pack name
        let path: String       // the unpacked .tzf file
        let language: String   // one language of that pack
    }

    private let queue = DispatchQueue(label: "tolmach.asr", qos: .userInitiated)
    private var models: [String: ASRModel] = [:]   // by pack, kept between runs
    private var sources: [Source] = []
    private var session: ASRSession?
    private var current = 0

    private let lock = NSLock()
    private var backlog = 0   // samples waiting in the queue

    /// Set once. Called on the main thread, in order: events, the source they belong to, and
    /// whether they are the last ones of that session.
    var onEvents: (@MainActor (_ events: [ASREvent], _ source: Int, _ final: Bool) -> Void)?
    var onFailure: (@MainActor (String) -> Void)?

    /// Loads the packs that are not in memory yet and starts a session for `sources[start]`.
    func open(sources: [Source], vadPath: String, start: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    self.session = nil
                    let needed = Set(sources.map { $0.pack })
                    self.models = self.models.filter { needed.contains($0.key) }
                    for source in sources where self.models[source.pack] == nil {
                        self.models[source.pack] = try ASRModel(asrPath: source.path, vadPath: vadPath)
                    }
                    self.sources = sources
                    try self.startSession(start)
                    continuation.resume()
                } catch {
                    self.session = nil
                    self.models = [:]
                    self.sources = []
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Ends the current session (its last words come out as final events) and listens in another language.
    func switchTo(_ index: Int) {
        queue.async {
            guard index < self.sources.count, index != self.current || self.session == nil else { return }
            self.finishCurrent()
            do {
                try self.startSession(index)
            } catch {
                let handler = self.onFailure
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { handler?(message) }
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
            self.deliver(events, source: self.current, final: false)
        }
    }

    /// Ends the session; what was still open comes out as the last events.
    func close() {
        queue.async { self.finishCurrent() }
    }

    private func startSession(_ index: Int) throws {
        let source = sources[index]
        guard let model = models[source.pack] else { throw ASRError(message: "Модель не загружена") }
        session = try ASRSession(model: model, language: source.language)
        current = index
    }

    private func finishCurrent() {
        guard let session else { return }
        self.session = nil
        let events = (try? session.finish()) ?? []
        deliver(events, source: current, final: true)
    }

    private func deliver(_ events: [ASREvent], source: Int, final: Bool) {
        let handler = onEvents
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(events, source, final) }
        }
    }
}
