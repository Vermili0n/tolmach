import AVFoundation

/// Speaks translated sentences one after another with the system voices (offline).
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var queued = 0

    /// Called on the main thread when speech starts (true) and when the queue runs empty (false).
    var onBusy: (@MainActor (Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Call on the main thread.
    func speak(_ text: String, voiceLanguage: String, languageCode: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(voiceLanguage: voiceLanguage, languageCode: languageCode)
        // Speak a little faster than the default, and faster still when sentences pile up.
        let speedUp: Float = queued >= 2 ? 0.10 : (queued == 1 ? 0.06 : 0.03)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate + speedUp)
        queued += 1
        if queued == 1 { report(true) }
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private static func bestVoice(voiceLanguage: String, languageCode: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let exact = voices.filter { $0.language == voiceLanguage }
        let pool = exact.isEmpty ? voices.filter { $0.language.hasPrefix(languageCode) } : exact
        // Enhanced and premium voices (downloaded in iOS Settings) sound much better: prefer them.
        return pool.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: voiceLanguage)
    }

    private func finishedOne() {
        DispatchQueue.main.async {
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.report(false) }
        }
    }

    private func report(_ busy: Bool) {
        let handler = onBusy
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(busy) }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishedOne()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishedOne()
    }
}
