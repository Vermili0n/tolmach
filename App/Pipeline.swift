import AVFoundation
import SwiftUI
import Translation
import UIKit

struct Line: Identifiable {
    let id = UUID()
    let original: String
    let translated: String
}

/// Microphone -> TinyASR -> iOS translation -> voice. All on the device.
@MainActor
final class Pipeline: ObservableObject {
    enum Phase: Equatable {
        case idle
        case preparing(String)
        case listening
        case failed(String)
    }

    @Published var source: Lang { didSet { UserDefaults.standard.set(source.code, forKey: "source") } }
    @Published var target: Lang { didSet { UserDefaults.standard.set(target.code, forKey: "target") } }
    @Published var speakAloud: Bool { didSet { UserDefaults.standard.set(speakAloud, forKey: "speakAloud") } }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var partial = ""
    @Published private(set) var progress: Double?
    @Published private(set) var headphones = AudioCapture.headphonesConnected
    @Published private(set) var translationConfig: TranslationSession.Configuration?

    private let capture = AudioCapture()
    private let recognizer = Recognizer()
    private let speaker = Speaker()
    private let gate = InputGate()

    private var run = 0                 // grows with every start and stop: stale work checks it
    private var runTask: Task<Void, Never>?
    private var sentences: AsyncStream<String>?
    private var sentenceInput: AsyncStream<String>.Continuation?
    private var pending = ""            // recognized words waiting to be sent to translation
    private var flushTask: Task<Void, Never>?
    private var speaking = false
    private var routeObserver: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        source = Lang.byCode(defaults.string(forKey: "source")) ?? Lang.byCode("th")!
        target = Lang.byCode(defaults.string(forKey: "target")) ?? Lang.byCode("ru")!
        speakAloud = defaults.object(forKey: "speakAloud") as? Bool ?? true

        recognizer.onEvents = { [weak self] events in self?.handle(events) }
        speaker.onBusy = { [weak self] busy in
            self?.speaking = busy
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

    private func prepareAndListen(_ id: Int) async {
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw ASRError(message: "Нет доступа к микрофону. Разрешите его в Настройках iOS.")
            }
            try check(id)

            phase = .preparing("Проверка перевода…")
            let availability = LanguageAvailability()
            let supported = await availability.supportedLanguages
            guard let from = Self.match(source, in: supported), let to = Self.match(target, in: supported) else {
                throw ASRError(message: "iOS не умеет переводить с «\(source.name)» на «\(target.name)».")
            }
            if await availability.status(from: from, to: to) == .unsupported {
                throw ASRError(message: "iOS не умеет переводить с «\(source.name)» на «\(target.name)».")
            }
            try check(id)

            phase = .preparing("Загрузка модели распознавания…")
            let vadName = "silero_vad.onnx"
            let packName = source.pack + ".tzf"
            let vad = try await ModelStore.ensure(vadName) { _ in }
            let pack = try await ModelStore.ensure(packName) { [weak self] value in
                Task { @MainActor in
                    guard let self, self.run == id else { return }
                    self.progress = value
                }
            }
            progress = nil
            try check(id)

            phase = .preparing("Запуск распознавания…")
            do {
                try await recognizer.open(pack: source.pack, asrPath: pack.path, vadPath: vad.path, language: source.code)
            } catch {
                // Most likely a broken download: the next start fetches the files again.
                ModelStore.remove(packName)
                ModelStore.remove(vadName)
                throw error
            }
            try check(id)

            let (stream, input) = AsyncStream<String>.makeStream()
            sentences = stream
            sentenceInput = input
            translationConfig = TranslationSession.Configuration(source: from, target: to)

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

    private func check(_ id: Int) throws {
        if run != id || Task.isCancelled { throw CancellationError() }
    }

    private func teardown() {
        capture.stop()
        recognizer.close()
        speaker.stop()
        flushTask?.cancel()
        flushTask = nil
        pending = ""
        partial = ""
        progress = nil
        sentenceInput?.finish()
        sentenceInput = nil
        sentences = nil
        translationConfig = nil
        gate.closed = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// The Translation framework names languages with regions and scripts ("en-US", "zh-Hans"):
    /// take the system's own value for ours.
    private static func match(_ lang: Lang, in supported: [Locale.Language]) -> Locale.Language? {
        let candidates = supported.filter { $0.languageCode?.identifier == lang.code }
        let preferred = Locale.Language(identifier: lang.apple)
        return candidates.first { $0.maximalIdentifier == preferred.maximalIdentifier } ?? candidates.first
    }

    // MARK: - Recognition

    private func handle(_ events: [ASREvent]) {
        guard phase == .listening else { return }
        for event in events {
            switch event.type {
            case "partial":
                partial = ASRWord.render((event.open ?? []) + (event.tail ?? []))
            case "commit":
                let text = ASRWord.render(event.words ?? [])
                if text.isEmpty { continue }
                pending += pending.isEmpty ? text : " " + text
                partial = ""
                scheduleFlush()
            case "eou":
                if (event.p ?? 0) > 0.5 { flush() }
            default:
                break
            }
        }
    }

    /// A finished sentence goes to translation at once; an unfinished piece waits a little for its rest.
    private func scheduleFlush() {
        flushTask?.cancel()
        let ended = pending.last.map { ".!?。？！…".contains($0) } ?? false
        if ended || pending.count > 160 {
            flush()
            return
        }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            if Task.isCancelled { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        let text = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        pending = ""
        if !text.isEmpty { sentenceInput?.yield(text) }
    }

    // MARK: - Translation and voice

    /// Runs inside the view's `translationTask`: it lives as long as the language pair does.
    func runTranslation(_ session: TranslationSession) async {
        guard let stream = sentences else { return }
        let id = run
        do {
            // Shows the system sheet that downloads the languages when they are not on the phone yet.
            try await session.prepareTranslation()
        } catch {
            if run == id, isRunning {
                run += 1
                teardown()
                phase = .failed("Перевод не готов: \(error.localizedDescription)")
            }
            return
        }
        for await text in stream {
            guard run == id else { break }
            do {
                let translated = try await session.translate(text).targetText
                guard run == id else { break }
                append(Line(original: text, translated: translated))
                if speakAloud {
                    speaker.speak(translated, voiceLanguage: target.voice, languageCode: target.code)
                }
            } catch {
                append(Line(original: text, translated: "— не удалось перевести —"))
            }
        }
    }

    private func append(_ line: Line) {
        lines.append(line)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    /// Without headphones the microphone would hear the translation itself: pause it while speaking.
    private func updateGate() {
        if speaking && !headphones {
            gate.closed = true
        } else if gate.closed {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))   // let the room go quiet
                guard let self, !(self.speaking && !self.headphones) else { return }
                self.gate.closed = false
            }
        }
    }
}
