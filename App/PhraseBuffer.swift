import Foundation

/// Collects recognized words into phrases worth translating: a finished sentence goes out at once,
/// an unfinished piece waits a little for its rest.
@MainActor
final class PhraseBuffer {
    private var pending = ""
    private var timer: Task<Void, Never>?

    var onPhrase: ((String) -> Void)?

    func add(_ text: String) {
        if text.isEmpty { return }
        pending += pending.isEmpty ? text : " " + text
        timer?.cancel()
        let ended = pending.last.map { ".!?。？！…".contains($0) } ?? false
        if ended || pending.count > 160 {
            flush()
            return
        }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            if Task.isCancelled { return }
            self?.flush()
        }
    }

    func flush() {
        timer?.cancel()
        timer = nil
        let text = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        pending = ""
        if !text.isEmpty { onPhrase?(text) }
    }

    func reset() {
        timer?.cancel()
        timer = nil
        pending = ""
    }
}
