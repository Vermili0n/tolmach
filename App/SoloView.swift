import SwiftUI
import Translation

/// One phone: listening to the people around, or a conversation with one person.
struct SoloView: View {
    @ObservedObject var pipeline: Pipeline

    var body: some View {
        VStack(spacing: 0) {
            Picker("Режим", selection: $pipeline.conversation) {
                Text("Слушаю").tag(false)
                Text("Разговор").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .disabled(pipeline.isRunning)

            languageBar
            Divider()
            TranscriptView(
                lines: pipeline.lines,
                partial: pipeline.partial,
                placeholder: pipeline.conversation
                    ? "Собеседника вы слышите в переводе. Чтобы сказать самому, нажмите «Говорю я» — перевод прозвучит из динамика телефона."
                    : "Здесь появится перевод того, что слышит телефон. Наденьте наушники и держите телефон микрофоном к говорящему."
            )
            Divider()
            controls
        }
        .translationTask(pipeline.translationConfig) { session in
            await pipeline.runTranslation(session, direction: 0)
        }
        .background {
            // The second language pair of a conversation: my words into the other person's language.
            Color.clear
                .translationTask(pipeline.replyConfig) { session in
                    await pipeline.runTranslation(session, direction: 1)
                }
        }
    }

    // MARK: - Languages

    private var languageBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            LanguagePicker(title: pipeline.conversation ? "Собеседник" : "Слышу", selection: $pipeline.source)
            Button {
                pipeline.swapLanguages()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .padding(8)
            }
            LanguagePicker(title: pipeline.conversation ? "Я" : "Перевожу на", selection: $pipeline.target)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .disabled(pipeline.isRunning)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            statusText
            if let progress = pipeline.progress {
                ProgressView(value: progress)
            }
            if pipeline.conversation && pipeline.phase == .listening {
                Button {
                    pipeline.setMyTurn(!pipeline.myTurn)
                } label: {
                    Label(pipeline.myTurn ? "Готово — перевести" : "Говорю я",
                          systemImage: pipeline.myTurn ? "checkmark" : "mic.fill")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(pipeline.myTurn ? Color.orange : Color.accentColor)
            }
            Button {
                pipeline.toggle()
            } label: {
                Label(pipeline.isRunning ? "Стоп" : (pipeline.conversation ? "Начать разговор" : "Слушать"),
                      systemImage: pipeline.isRunning ? "stop.fill" : "ear")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
            .tint(pipeline.isRunning ? Color.red : Color.accentColor)

            HStack {
                Toggle("Озвучивать перевод", isOn: $pipeline.speakAloud)
                if !pipeline.lines.isEmpty {
                    Button("Очистить") { pipeline.clear() }
                        .padding(.leading, 12)
                }
            }
            .font(.subheadline)
        }
        .padding()
    }

    private var statusText: some View {
        Text(statusMessage)
            .font(.footnote)
            .foregroundStyle(isFailed ? Color.red : Color.secondary)
            .multilineTextAlignment(.center)
    }

    private var isFailed: Bool {
        if case .failed = pipeline.phase { return true }
        return false
    }

    private var statusMessage: String {
        switch pipeline.phase {
        case .idle:
            return pipeline.headphones ? "Наушники подключены." : "Наушники не подключены — перевод пойдёт из динамика."
        case .preparing(let message):
            return message
        case .failed(let message):
            return message
        case .listening:
            if pipeline.conversation {
                return pipeline.myTurn
                    ? "Говорите. Перевод прозвучит из динамика телефона."
                    : "Слушаю собеседника."
            }
            return pipeline.headphones
                ? "Слушаю. Перевод идёт в наушники."
                : "Слушаю. Без наушников микрофон замолкает, пока звучит перевод."
        }
    }
}

struct LanguagePicker: View {
    let title: String
    @Binding var selection: Lang

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(title, selection: $selection) {
                ForEach(Lang.all) { lang in
                    Text(lang.name).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
