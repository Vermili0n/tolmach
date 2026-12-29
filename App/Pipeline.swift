import AVFoundation
import SwiftUI
import Translation
import UIKit

struct Line: Identifiable {
    let id = UUID()
    let original: String
    let translated: String   // empty: nothing to show but the original
    var mine = false         // said by the phone's owner
}

/// One phone: microphone -> TinyASR -> iOS translation -> voice. All on the device.
/// Listening: the other person's speech is translated into the headphones.
/// Conversation: the same, plus "my turn", when the owner's speech is translated and spoken out loud.
@MainActor
final class Pipeline: ObservableObject {
    enum Phase: Equatable {
        case idle
        case preparing(String)
        case listening
        case failed(String)
    }

    // Directions; also the index of the recognizer's source.
    private static let theirs = 0   // the other person -> me
    private static let mine = 1     // me -> the other person

    /// The other person's language.
    @Published var source: Lang { didSet { UserDefaults.standard.set(source.code, forKey: "source") } }
    /// The owner's language.
    @Published var target: Lang { didSet { UserDefaults.standard.set(target.code, forKey: "target") } }
    @Published var speakAloud: Bool { didSet { UserDefaults.standard.set(speakAloud, forKey: "speakAloud") } }
    @Published var conversation: Bool { didSet { UserDefaults.standard.set(conversation, forKey: "conversation") } }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var partial = ""
    @Published private(set) var progress: Double?
    @Published private(set) var headphones = AudioCapture.headphonesConnected
    @Published private(set) var myTurn = false
    @Published private(set) var translationConfig: TranslationSession.Configuration?
    @Published private(set) var replyConfig: TranslationSession.Configuration?

    private let capture = AudioCapture()
    private let recognizer = Recognizer()
    private let speaker = Speaker()
    private let gate = InputGate()
    private let buffers: [PhraseBuffer]

    private var run = 0                 // grows with every start and stop: stale work checks it
    private var runTask: Task<Void, Never>?
    private var sentences: [AsyncStream<String>?] = [nil, nil]
    private var inputs: [AsyncStream<String>.Continuation?] = [nil, nil]
    private var pendingReply: TranslationSession.Configuration?   // becomes replyConfig once the first pair is ready
    private var downloading = false
    private var speaking = false
    private var speakingLoud = false
    private var routeObserver: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        source = Lang.byCode(defaults.string(forKey: "source")) ?? Lang.byCode("th")!
        target = Lang.byCode(defaults.string(forKey: "target")) ?? Lang.byCode("ru")!
        speakAloud = defaults.object(forKey: "speakAloud") as? Bool ?? true
        conversation = defaults.bool(forKey: "conversation")
        buffers = [PhraseBuffer(), PhraseBuffer()]

        recognizer.onEvents = { [weak self] events, direction, final in
            self?.handle(events, direction: direction, final: final)
        }
        recognizer.onFailure = { [weak self] message in
            self?.fail(message)
        }
        for direction in [Pipeline.theirs, Pipeline.mine] {
            buffers[direction].onPhrase = { [weak self] text in
                _ = self?.inputs[direction]?.yield(text)
            }
        }
        speaker.onBusy = { [weak self] busy, loud in
            self?.speaking = busy
            self?.speakingLoud = loud
            self?.updateGate()
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.headphones = AudioCapture.headphonesConnected
                self?.updateGate()
            }
        }
    }

    var isRunning: Bool {
        switch phase {
        case .idle, .failed: return false
        case .preparing, .listening: return true
        }
    }

    func toggle() {
        if isRunning { stop() } else { start() }
    }

    func swapLanguages() {
        guard !isRunning else { return }
        (source, target) = (target, source)
    }

    func clear() {
        lines = []
    }

    // MARK: - Start and stop

    func start() {
        guard !isRunning else { return }
        guard source != target else {
            phase = .failed("Выберите два разных языка.")
            return
        }
        run += 1
        let id = run
        phase = .preparing("Доступ к микрофону…")
        runTask = Task { await self.prepareAndListen(id) }
    }

    func stop() {
        run += 1
        runTask?.cancel()
        runTask = nil
        teardown()
        phase = .idle
    }

    /// Conversation only: true while the owner speaks, false to listen to the other person again.
    func setMyTurn(_ on: Bool) {
        guard phase == .listening, conversation, on != myTurn else { return }
        myTurn = on
        partial = ""
        recognizer.switchTo(on ? Pipeline.mine : Pipeline.theirs)
    }

    private func prepareAndListen(_ id: Int) async {
        let both = conversation
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw ASRError(message: "Нет доступа к микрофону. Разрешите его в Настройках iOS.")
            }
            try check(id)

            phase = .preparing("Проверка перевода…")
            let availability = LanguageAvailability()
            let supported = await availability.supportedLanguages
            let cannot = ASRError(message: "iOS не умеет переводить между «\(source.name)» и «\(target.name)».")
            guard let theirs = source.translationLanguage(in: supported),
                  let mine = target.translationLanguage(in: supported) else { throw cannot }
            if await availability.status(from: theirs, to: mine) == .unsupported { throw cannot }
            if both, await availability.status(from: mine, to: theirs) == .unsupported { throw cannot }
            try check(id)

            phase = .preparing("Загрузка модели распознавания…")
            let vadName = "silero_vad.onnx"
            let vad = try await ModelStore.ensure(vadName) { _ in }
            let theirPath = try await packPath(source, run: id)
            var sources = [Recognizer.Source(pack: source.pack, path: theirPath, language: source.code)]
            if both {
                let myPath = try await packPath(target, run: id)
                sources.append(Recognizer.Source(pack: target.pack, path: myPath, language: target.code))
            }

            phase = .preparing("Запуск распознавания…")
            do {
                try await recognizer.open(sources: sources, vadPath: vad.path, start: Pipeline.theirs)
            } catch {
                // Most likely a broken download: the next start fetches the files again.
                for source in sources { ModelStore.remove(source.pack + ".tzf") }
                ModelStore.remove(vadName)
                throw error
            }
            try check(id)

            for direction in both ? [Pipeline.theirs, Pipeline.mine] : [Pipeline.theirs] {
                let (stream, input) = AsyncStream<String>.makeStream()
                sentences[direction] = stream
                inputs[direction] = input
            }
            // One pair at a time: each may show the system sheet that downloads a language.
            pendingReply = both ? TranslationSession.Configuration(source: mine, target: theirs) : nil
            translationConfig = TranslationSession.Configuration(source: theirs, target: mine)

            gate.closed = false
            capture.onSamples = { [recognizer, gate] samples in
                if !gate.closed { recognizer.push(samples) }
            }
            try capture.start()
            headphones = AudioCapture.headphonesConnected
            UIApplication.shared.isIdleTimerDisabled = true
            phase = .listening
        } catch {
            guard run == id else { return }   // stopped by the user meanwhile: already cleaned up
            teardown()
            phase = .failed(error.localizedDescription)
        }
    }

    /// Downloads the language's pack if it is not on the phone yet; returns the path of the file.
    private func packPath(_ lang: Lang, run id: Int) async throws -> String {
        phase = .preparing("Загрузка модели: \(lang.name.lowercased())…")
        downloading = true
        defer {
            downloading = false
            progress = nil
        }
        let url = try await ModelStore.ensure(lang.pack + ".tzf") { [weak self] value in
            Task { @MainActor in
                guard let self, self.downloading, self.run == id else { return }
                self.progress = value
            }
        }
        try check(id)
        return url.path
    }

    private func check(_ id: Int) throws {
        if run != id || Task.isCancelled { throw CancellationError() }
    }

    private func fail(_ message: String) {
        run += 1
        teardown()
        phase = .failed(message)
    }

    private func teardown() {
        capture.stop()
        recognizer.close()
        speaker.stop()
        for direction in [Pipeline.theirs, Pipeline.mine] {
            buffers[direction].reset()
            inputs[direction]?.finish()
            inputs[direction] = nil
            sentences[direction] = nil
        }
        partial = ""
        progress = nil
        myTurn = false
        pendingReply = nil
        translationConfig = nil
        replyConfig = nil
        gate.closed = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Recognition

    private func handle(_ events: [ASREvent], direction: Int, final: Bool) {
        guard phase == .listening else { return }
        let active = direction == (myTurn ? Pipeline.mine : Pipeline.theirs)
        for event in events {
            switch event.type {
            case "partial":
                if active { partial = ASRWord.render((event.open ?? []) + (event.tail ?? [])) }
            case "commit":
                buffers[direction].add(ASRWord.render(event.words ?? []))
                if active { partial = "" }
            case "eou":
                if (event.p ?? 0) > 0.5 { buffers[direction].flush() }
            default:
                break
            }
        }
        if final { buffers[direction].flush() }
    }

    // MARK: - Translation and voice

    /// Runs inside a view's `translationTask`: it lives as long as its language pair does.
    func runTranslation(_ session: TranslationSession, direction: Int) async {
        guard direction < sentences.count, let stream = sentences[direction] else { return }
        let id = run
        do {
            // Shows the system sheet that downloads the languages when they are not on the phone yet.
            try await session.prepareTranslation()
        } catch {
            if run == id, isRunning { fail("Перевод не готов: \(error.localizedDescription)") }
            return
        }
        guard run == id else { return }
        if direction == Pipeline.theirs, let reply = pendingReply {
            pendingReply = nil
            replyConfig = reply
        }
        let fromMe = direction == Pipeline.mine
        for await text in stream {
            guard run == id else { break }
            do {
                let translated = try await session.translate(text).targetText
                guard run == id else { break }
                append(Line(original: text, translated: translated, mine: fromMe))
                if fromMe {
                    // Out loud, in the other person's language: that is what the turn is for.
                    speaker.speak(translated, voiceLanguage: source.voice, languageCode: source.code, loud: true)
                } else if speakAloud {
                    speaker.speak(translated, voiceLanguage: target.voice, languageCode: target.code)
                }
            } catch {
                append(Line(original: text, translated: "— не удалось перевести —", mine: fromMe))
            }
        }
    }

    private func append(_ line: Line) {
        lines.append(line)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    /// The microphone must not hear the phone's own voice: pause it while the loudspeaker talks.
    /// Headphones keep the sound away from it, unless the sentence is sent to the loudspeaker on purpose.
    private func updateGate() {
        let mute = speaking && (speakingLoud || !headphones)
        if mute {
            gate.closed = true
        } else if gate.closed {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))   // let the room go quiet
                guard let self, !(self.speaking && (self.speakingLoud || !self.headphones)) else { return }
                self.gate.closed = false
            }
        }
    }
}
