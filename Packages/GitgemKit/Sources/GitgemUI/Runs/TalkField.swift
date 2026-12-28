import GitgemDesign
import GitgemModel
import SwiftUI

/// Says something to a tool that works on an answer, or has given it. Return sends it.
struct TalkField: View {
    /// What it is about. Each has a field of its own, or ⌘Z would bring back what was written about something else.
    let id: String
    @Binding var text: String
    /// The file. nil: about all of it.
    var name: String?
    let agent: CLIKind
    let leave: () -> Void
    let tell: (String) -> Void
    @State private var isFocused = false

    var body: some View {
        let isEmpty = text.allSatisfy(\.isWhitespace), prompt = "Message \(agent.title)"
        HStack(alignment: .bottom, spacing: 2) {
            MessageEditor(text: text, label: prompt + (name.map { " about \($0)" } ?? ""), isTitled: false, returnCommits: true, change: { text = $0 }, commit: send, leave: leave, focus: { isFocused = $0 })
                .overlay(alignment: .topLeading) { if text.isEmpty { Text(prompt).font(.row).foregroundStyle(Palette.dim).lineLimit(1).padding(.top, MessageEditor.inset).allowsHitTesting(false).accessibilityHidden(true) } }
                .id(id)
            Button(action: send) {
                IconView(.arrowUp, size: 12, weight: .bold).foregroundStyle(isEmpty ? Palette.secondary : Palette.onAccent).frame(width: 22, height: 22)
                    .background(isEmpty ? Palette.segment : Palette.accent, in: .rect(cornerRadius: 5, style: .continuous)).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isEmpty)
            .help("Send")
            .accessibilityLabel("Send")
            .padding(.vertical, 3)
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .background(Palette.button, in: .rect(cornerRadius: 7, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(isFocused ? Palette.accentLine : Palette.buttonLine).allowsHitTesting(false) }
        .padding(8)
    }

    private func send() {
        let text = text
        guard !text.allSatisfy(\.isWhitespace) else { return }
        self.text = ""
        tell(text)
    }
}
