import AVFoundation

/// Speaks translated sentences one after another with the system voices (offline).
/// A sentence can be "loud": it goes out of the phone's own loudspeaker even with headphones on,
/// for the other person to hear. Use from the main thread.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private struct Item {
        let text: String
        let voiceLanguage: String
        let languageCode: String
        let loud: Bool
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var waiting: [Item] = []
    private var current: AVSpeechUtterance?
    private var switching = false   // the output is being moved, the sentence has not started yet
    private var loudNow = false
    private var epoch = 0           // grows on stop: late callbacks of earlier speech are ignored

    /// Called on the main thread: speech starts (true, and whether it is loud) or the queue ran empty (false).
    var onBusy: (@MainActor (_ busy: Bool, _ loud: Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, voiceLanguage: String, languageCode: String, loud: Bool = false) {
        waiting.append(Item(text: text, voiceLanguage: voiceLanguage, languageCode: languageCode, loud: loud))
        pump()
    }

    func stop() {
        epoch += 1
        waiting.removeAll()
        current = nil
        switching = false
        synthesizer.stopSpeaking(at: .immediate)
        setLoud(false)
        report(false, loud: false)
    }

    private func pump() {
        guard current == nil, !switching, !waiting.isEmpty else { return }
        let item = waiting.removeFirst()
        let behind = waiting.count
        report(true, loud: item.loud)   // the microphone closes before the sound starts
        if item.loud == loudNow {
            begin(item, behind: behind)
            return
        }
        // Moving the sound between headphones and loudspeaker takes a moment: wait, or the first word is cut.
        setLoud(item.loud)
        switching = true
        let started = epoch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard self.epoch == started else { return }
            self.switching = false
            self.begin(item, behind: behind)
        }
    }

    private func begin(_ item: Item, behind: Int) {
        let utterance = AVSpeechUtterance(string: item.text)
        utterance.voice = Self.bestVoice(voiceLanguage: item.voiceLanguage, languageCode: item.languageCode)
        // A little faster than the default, and faster still when sentences pile up.
        let speedUp: Float = behind >= 2 ? 0.10 : (behind == 1 ? 0.06 : 0.03)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate + speedUp)
        current = utterance
        synthesizer.speak(utterance)
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard utterance === self.current else { return }
            self.current = nil
            if self.waiting.isEmpty {
                self.setLoud(false)
                self.report(false, loud: false)
            } else {
                self.pump()
            }
        }
    }

    private func setLoud(_ loud: Bool) {
        guard loud != loudNow else { return }
        loudNow = loud
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(loud ? .speaker : .none)
    }

    private func report(_ busy: Bool, loud: Bool) {
        let handler = onBusy
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(busy, loud) }
        }
    }

    private static func bestVoice(voiceLanguage: String, languageCode: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let exact = voices.filter { $0.language == voiceLanguage }
        let pool = exact.isEmpty ? voices.filter { $0.language.hasPrefix(languageCode) } : exact
        // Enhanced and premium voices (downloaded in iOS Settings) sound much better: prefer them.
        return pool.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: voiceLanguage)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(utterance)
    }
}
