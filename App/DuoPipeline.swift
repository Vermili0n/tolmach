import AVFoundation
import SwiftUI
import Translation
import UIKit

/// Two phones, each with its owner. A phone recognizes only its owner's speech and sends the
/// text to the other phone, which translates it into its own owner's language and speaks it
/// into that owner's headphones. The languages are exchanged when the phones connect.
@MainActor
final class DuoPipeline: ObservableObject {
    enum Phase: Equatable {
        case idle
        case hosting(String)   // showing the code, waiting for the other phone
        case joining
        case connected
        case failed(String)
    }

    @Published var myLang: Lang { didSet { UserDefaults.standard.set(myLang.code, forKey: "myLang") } }
    /// On: the phones decide by loudness who is speaking. Off: speak only while "my turn" is on.
    @Published var handsFree: Bool {
        didSet {
            UserDefaults.standard.set(handsFree, forKey: "handsFree")
            arbiter.manual = !handsFree
            if handsFree { setTalking(false) }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = ""
    @Published private(set) var peerLang: Lang?
    @Published private(set) var lines: [Line] = []
    @Published private(set) var partial = ""
    @Published private(set) var progress: Double?
    @Published private(set) var headphones = AudioCapture.headphonesConnected
    @Published private(set) var talking = false
    @Published private(set) var translationConfig: TranslationSession.Configuration?

    private let link = PeerLink()
    private let capture = AudioCapture()
    private let recognizer = Recognizer()
    private let speaker = Speaker()
    private let arbiter = Arbiter()
    private let buffer: PhraseBuffer

    private var run = 0
    private var prepareTask: Task<Void, Never>?
    private var recognitionReady = false
    private var linked = false
    private var greeted = false
    private var downloading = false
    private var sentences: AsyncStream<String>?
    private var input: AsyncStream<String>.Continuation?
    private var early: [String] = []      // phrases that came before translation was set up
    private var speaking = false
    private var announcedLoud = false
    private var routeObserver: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        let system = Locale.current.language.languageCode?.identifier
        myLang = Lang.byCode(defaults.string(forKey: "myLang"))
            ?? Lang.byCode(defaults.string(forKey: "target"))
            ?? Lang.byCode(system)
            ?? Lang.byCode("ru")!
        handsFree = defaults.object(forKey: "handsFree") as? Bool ?? true
        buffer = PhraseBuffer()

        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.received(message) }
        recognizer.onEvents = { [weak self] events, _, final in self?.handle(events, final: final) }
        recognizer.onFailure = { [weak self] message in self?.fail(message) }
        buffer.onPhrase = { [weak self] text in self?.say(text) }
        speaker.onBusy = { [weak self] busy, _ in
            self?.speaking = busy
            self?.updateLoud()
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.headphones = AudioCapture.headphonesConnected
                self?.updateLoud()
            }
        }
    }

    var isActive: Bool {
        switch phase {
        case .idle, .failed: return false
        case .hosting, .joining, .connected: return true
        }
    }

    // MARK: - The code

    static func link(for code: String) -> String {
        "tolmach://duo?c=\(code)"
    }

    /// The six digits out of a scanned link, or out of what was typed by hand.
    static func code(from raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: candidate), components.scheme != nil {
            guard components.scheme == "tolmach" else { return nil }
            candidate = components.queryItems?.first { $0.name == "c" }?.value ?? ""
        }
        let digits = candidate.filter { ("0"..."9").contains($0) }
        return digits.count == 6 ? digits : nil
    }

    // MARK: - Connect and leave

    func host() {
        guard !isActive else { return }
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        begin(asHost: true)
        phase = .hosting(code)
        link.host(code: code)
    }

    func join(code raw: String) {
        guard !isActive else { return }
        guard let code = Self.code(from: raw) else {
            phase = .failed("Это не код Толмача.")
            return
        }
        begin(asHost: false)
        phase = .joining
        link.join(code: code)
    }

    func leave() {
        if isActive { link.send(PeerMessage(kind: "bye")) }
        run += 1
        teardown()
        phase = .idle
    }

    func setTalking(_ on: Bool) {
        talking = on
        arbiter.talking = on
    }

    func clear() {
        lines = []
    }

    private func begin(asHost: Bool) {
        run += 1
        let id = run
        arbiter.reset(isHost: asHost, manual: !handsFree)
        lines = []
        prepareTask = Task { await self.prepare(id) }
    }

    /// The microphone and the model of the owner's language: done while the phones find each other.
    private func prepare(_ id: Int) async {
        do {
            status = "Доступ к микрофону…"
            guard await AVAudioApplication.requestRecordPermission() else {
                throw ASRError(message: "Нет доступа к микрофону. Разрешите его в Настройках iOS.")
            }
            try check(id)

            let vadName = "silero_vad.onnx"
            let packName = myLang.pack + ".tzf"
            status = "Загрузка модели: \(myLang.name.lowercased())…"
            let vad = try await ModelStore.ensure(vadName) { _ in }
            let pack = try await download(packName, run: id)
            try check(id)

            status = "Запуск распознавания…"
            do {
                let source = Recognizer.Source(pack: myLang.pack, path: pack.path, language: myLang.code)
                try await recognizer.open(sources: [source], vadPath: vad.path, start: 0)
            } catch {
                ModelStore.remove(packName)
                ModelStore.remove(vadName)
                throw error
            }
            try check(id)
            recognitionReady = true
            status = ""
            startIfReady()
        } catch {
            guard run == id else { return }
            fail(error.localizedDescription)
        }
    }

    private func download(_ name: String, run id: Int) async throws -> URL {
        downloading = true
        defer {
            downloading = false
            progress = nil
        }
        return try await ModelStore.ensure(name) { [weak self] value in
            Task { @MainActor in
                guard let self, self.downloading, self.run == id else { return }
                self.progress = value
            }
        }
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
        prepareTask?.cancel()
        prepareTask = nil
        capture.stop()
        recognizer.close()
        speaker.stop()
        link.stop()
        buffer.reset()
        partial = ""
        progress = nil
        status = ""
        input?.finish()
        input = nil
        sentences = nil
        early = []
        translationConfig = nil
        peerLang = nil
        recognitionReady = false
        linked = false
        greeted = false
        talking = false
        announcedLoud = false
        arbiter.reset(isHost: false, manual: !handsFree)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - The other phone

    private func linkChanged(_ state: LinkState) {
        guard isActive else { return }
        switch state {
        case .connecting:
            break
        case .connected:
            guard !linked else { return }
            linked = true
            link.send(PeerMessage(kind: "hello", lang: myLang.code))
            startIfReady()
        case .lost:
            fail(linked
                 ? "Связь с собеседником потеряна."
                 : "Не удалось соединиться. Проверьте, что Bluetooth и Wi‑Fi включены на обоих телефонах.")
        }
    }

    private func received(_ message: PeerMessage) {
        guard isActive else { return }
        switch message.kind {
        case "hello":
            let id = run
            let code = message.lang
            Task { await self.greet(code, run: id) }
        case "phrase":
            if let text = message.text, !text.isEmpty { incoming(text) }
        case "level":
            if let level = message.level { arbiter.setPeer(level: level) }
        case "speaking":
            arbiter.peerLoud = message.on ?? false
        case "bye":
            fail("Собеседник завершил разговор.")
        default:
            break
        }
    }

    /// The other phone said which language its owner speaks: set up the translation from it into mine.
    private func greet(_ code: String?, run id: Int) async {
        guard run == id, !greeted else { return }
        guard let peer = Lang.byCode(code) else {
            fail("Язык собеседника в этой версии не поддерживается.")
            return
        }
        if peer != myLang {
            let availability = LanguageAvailability()
            let supported = await availability.supportedLanguages
            guard run == id else { return }
            guard let from = peer.translationLanguage(in: supported),
                  let to = myLang.translationLanguage(in: supported),
                  await availability.status(from: from, to: to) != .unsupported else {
                if run == id { fail("iOS не умеет переводить с «\(peer.name)» на «\(myLang.name)».") }
                return
            }
            guard run == id else { return }
            let (stream, continuation) = AsyncStream<String>.makeStream()
            sentences = stream
            input = continuation
            translationConfig = TranslationSession.Configuration(source: from, target: to)
        }
        peerLang = peer
        greeted = true
        let waiting = early
        early = []
        for text in waiting { incoming(text) }
        startIfReady()
    }

    /// Everything is in place: my recognizer, the link, and the other side's language.
    private func startIfReady() {
        guard isActive, phase != .connected, recognitionReady, linked, greeted else { return }
        capture.onSamples = { [arbiter, recognizer, link] samples in
            let result = arbiter.process(samples)
            for chunk in result.chunks { recognizer.push(chunk) }
            if let level = result.report {
                link.send(PeerMessage(kind: "level", level: level), reliable: false)
            }
        }
        do {
            try capture.start()
        } catch {
            fail(error.localizedDescription)
            return
        }
        headphones = AudioCapture.headphonesConnected
        UIApplication.shared.isIdleTimerDisabled = true
        phase = .connected
        updateLoud()
    }

    // MARK: - My speech

    private func handle(_ events: [ASREvent], final: Bool) {
        guard phase == .connected else { return }
        for event in events {
            switch event.type {
            case "partial":
                partial = ASRWord.render((event.open ?? []) + (event.tail ?? []))
            case "commit":
                buffer.add(ASRWord.render(event.words ?? []))
                partial = ""
            case "eou":
                if (event.p ?? 0) > 0.5 { buffer.flush() }
            default:
                break
            }
        }
        if final { buffer.flush() }
    }

    private func say(_ text: String) {
        guard phase == .connected else { return }
        append(Line(original: text, translated: "", mine: true))
        link.send(PeerMessage(kind: "phrase", lang: myLang.code, text: text))
    }

    // MARK: - The other person's speech

    private func incoming(_ text: String) {
        guard greeted else {
            early.append(text)
            return
        }
        if let input {
            input.yield(text)
        } else {
            // The same language on both phones: nothing to translate.
            hear(original: text, translated: "")
        }
    }

    /// Runs inside the view's `translationTask`.
    func runTranslation(_ session: TranslationSession) async {
        guard let stream = sentences else { return }
        let id = run
        do {
            try await session.prepareTranslation()
        } catch {
            if run == id, isActive { fail("Перевод не готов: \(error.localizedDescription)") }
            return
        }
        for await text in stream {
            guard run == id else { break }
            do {
                let translated = try await session.translate(text).targetText
                guard run == id else { break }
                hear(original: text, translated: translated)
            } catch {
                append(Line(original: text, translated: "— не удалось перевести —"))
            }
        }
    }

    private func hear(original: String, translated: String) {
        append(Line(original: original, translated: translated))
        speaker.speak(translated.isEmpty ? original : translated, voiceLanguage: myLang.voice, languageCode: myLang.code)
    }

    private func append(_ line: Line) {
        lines.append(line)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    /// Without headphones my phone reads the translation aloud and both microphones hear it:
    /// both phones stop listening until it is over.
    private func updateLoud() {
        let loud = speaking && !headphones
        if loud {
            guard !announcedLoud else { return }
            announcedLoud = true
            arbiter.selfLoud = true
            link.send(PeerMessage(kind: "speaking", on: true))
        } else if announcedLoud {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))   // let the room go quiet
                guard let self, self.announcedLoud, !(self.speaking && !self.headphones) else { return }
                self.announcedLoud = false
                self.arbiter.selfLoud = false
                self.link.send(PeerMessage(kind: "speaking", on: false))
            }
        }
    }
}
