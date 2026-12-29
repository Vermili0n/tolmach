import SwiftUI

/// The running text of a conversation: translation large, the original small under it.
struct TranscriptView: View {
    let lines: [Line]
    let partial: String
    let placeholder: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if lines.isEmpty && partial.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lines) { line in
                        row(line)
                    }
                    if !partial.isEmpty {
                        Text(partial)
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
            .onChange(of: lines.count) { _, _ in
                withAnimation { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: partial) { _, _ in
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    private func row(_ line: Line) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if line.mine {
                Text("Я")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            if line.translated.isEmpty {
                Text(line.original)
                    .font(.title3)
            } else {
                Text(line.translated)
                    .font(.title3)
                Text(line.original)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }
}
