import SwiftUI
import Translation

struct ContentView: View {
    @StateObject private var pipeline = Pipeline()

    var body: some View {
        VStack(spacing: 0) {
            languageBar
            Divider()
            transcript
            Divider()
            controls
        }
        .translationTask(pipeline.translationConfig) { session in
            await pipeline.runTranslation(session)
        }
    }

    // MARK: - Languages

    private var languageBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            languagePicker("Слышу", selection: $pipeline.source)
            Button {
                pipeline.swapLanguages()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .padding(8)
            }
            languagePicker("Перевожу на", selection: $pipeline.target)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .disabled(pipeline.isRunning)
    }

    private func languagePicker(_ title: String, selection: Binding<Lang>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                ForEach(Lang.all) { lang in
                    Text(lang.name).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Text

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if pipeline.lines.isEmpty && pipeline.partial.isEmpty {
                        Text("Здесь появится перевод того, что слышит телефон. Наденьте наушники и держите телефон микрофоном к говорящему.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(pipeline.lines) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.translated)
                                .font(.title3)
                            Text(line.original)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                    }
                    if !pipeline.partial.isEmpty {
                        Text(pipeline.partial)
                            .font(.footnote)
                            .italic()
                            .foregroundStyle(.tertiary)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("end")
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: pipeline.lines.count) { _, _ in
                withAnimation { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: pipeline.partial) { _, _ in
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            statusText
            if let progress = pipeline.progress {
                ProgressView(value: progress)
            }
            Button {
                pipeline.toggle()
            } label: {
                Label(pipeline.isRunning ? "Стоп" : "Слушать",
                      systemImage: pipeline.isRunning ? "stop.fill" : "ear")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(pipeline.isRunning ? .red : .accentColor)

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

    @ViewBuilder
    private var statusText: some View {
        switch pipeline.phase {
        case .idle:
            Text(pipeline.headphones ? "Наушники подключены." : "Наушники не подключены — перевод пойдёт из динамика.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .preparing(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .listening:
            Text(pipeline.headphones
                 ? "Слушаю. Перевод идёт в наушники."
                 : "Слушаю. Без наушников микрофон замолкает, пока звучит перевод.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        }
    }
}
