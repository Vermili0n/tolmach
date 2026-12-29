import SwiftUI
import Translation

/// Two phones: one shows a code, the other reads it, and each owner hears the other in their own language.
struct DuoView: View {
    @ObservedObject var duo: DuoPipeline
    @State private var scanning = false
    @State private var typedCode = ""

    var body: some View {
        VStack(spacing: 0) {
            switch duo.phase {
            case .idle, .failed:
                lobby
            case .hosting(let code):
                hosting(code)
            case .joining:
                joining
            case .connected:
                conversation
            }
        }
        .translationTask(duo.translationConfig) { session in
            await duo.runTranslation(session)
        }
        .sheet(isPresented: $scanning) {
            scannerSheet
        }
    }

    // MARK: - Before the conversation

    private var lobby: some View {
        VStack(spacing: 20) {
            Spacer()
            Text("Разговор на двух телефонах")
                .font(.title2.weight(.semibold))
            Text("Каждый говорит на своём языке в свой телефон и слышит перевод в своих наушниках. Интернет не нужен: телефоны соединяются напрямую.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            LanguagePicker(title: "Я говорю на", selection: $duo.myLang)
                .frame(maxWidth: 240)

            if case .failed(let message) = duo.phase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            Button {
                duo.host()
            } label: {
                Label("Показать код", systemImage: "qrcode")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)

            Button {
                scanning = true
            } label: {
                Label("Сканировать код", systemImage: "qrcode.viewfinder")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
        }
        .padding()
    }

    private func hosting(_ code: String) -> some View {
        VStack(spacing: 18) {
            Spacer()
            if let image = QRCode.image(for: DuoPipeline.link(for: code)) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260)
                    .padding(14)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            Text("\(code.prefix(3)) \(code.suffix(3))")
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
            Text("Собеседник открывает Толмач, вкладку «Вдвоём», и нажимает «Сканировать код». Код можно ввести и цифрами.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            preparation
            Spacer()
            Button("Отмена") { duo.leave() }
                .buttonStyle(.bordered)
        }
        .padding()
    }

    private var joining: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView()
            Text("Соединяемся с собеседником…")
                .foregroundStyle(.secondary)
            preparation
            Spacer()
            Button("Отмена") { duo.leave() }
                .buttonStyle(.bordered)
        }
        .padding()
    }

    @ViewBuilder
    private var preparation: some View {
        if !duo.status.isEmpty {
            Text(duo.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let progress = duo.progress {
            ProgressView(value: progress)
                .frame(maxWidth: 240)
        }
    }

    private var scannerSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if QRScannerView.isAvailable {
                    QRScannerView { value in
                        scanning = false
                        duo.join(code: value)
                    }
                } else {
                    Spacer()
                    Text("Камера недоступна. Разрешите её в Настройках iOS или введите код цифрами.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                    Spacer()
                }
                HStack {
                    TextField("Код из 6 цифр", text: $typedCode)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                    Button("Войти") {
                        let code = typedCode
                        typedCode = ""
                        scanning = false
                        duo.join(code: code)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(DuoPipeline.code(from: typedCode) == nil)
                }
                .padding()
            }
            .navigationTitle("Код собеседника")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { scanning = false }
                }
            }
        }
    }

    // MARK: - The conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "person.2.fill")
                Text("Собеседник: \(duo.peerLang?.name.lowercased() ?? "—")")
                Spacer()
                Text(duo.headphones ? "в наушники" : "из динамика")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()
            TranscriptView(
                lines: duo.lines,
                partial: duo.partial,
                placeholder: "Говорите на своём языке — собеседник услышит перевод. Держите телефон ближе к себе, чем к нему."
            )
            Divider()
            VStack(spacing: 12) {
                if !duo.handsFree {
                    Button {
                        duo.setTalking(!duo.talking)
                    } label: {
                        Label(duo.talking ? "Готово" : "Говорю я", systemImage: duo.talking ? "checkmark" : "mic.fill")
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(duo.talking ? Color.orange : Color.accentColor)
                }
                Toggle("Свободные руки", isOn: $duo.handsFree)
                    .font(.subheadline)
                Text(duo.handsFree
                     ? "Телефоны сами решают, кто говорит: чей микрофон слышит громче. Если путаются — выключите."
                     : "Телефон слушает вас, только пока нажато «Говорю я».")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    duo.leave()
                } label: {
                    Label("Завершить", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .padding()
        }
    }
}
