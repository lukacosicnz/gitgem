import GitgemDesign
import GitgemModel
import SwiftUI

/// Says something to the tool that solves the conflicts, or has solved them. Return sends it.
struct TalkField: View {
    @Environment(AppModel.self) private var model
    let run: MergeRun
    /// nil: about all files.
    let path: String?
    let name: String?
    let agent: CLIKind
    let leave: () -> Void
    @State private var isFocused = false

    var body: some View {
        let desk = RunDesk.of[model], text = desk[draft: run, path], isEmpty = text.allSatisfy(\.isWhitespace), prompt = "Message \(agent.title)" + (name.map { " about \($0)" } ?? "")
        HStack(alignment: .bottom, spacing: 2) {
            MessageEditor(text: text, label: prompt, isTitled: false, returnCommits: true, change: { desk[draft: run, path] = $0 }, commit: send, leave: leave, focus: { isFocused = $0 })
                .overlay(alignment: .topLeading) { if text.isEmpty { Text(prompt).font(.row).foregroundStyle(Palette.dim).lineLimit(1).padding(.top, MessageEditor.inset).allowsHitTesting(false).accessibilityHidden(true) } }
                // One of its own for each, or ⌘Z would bring back what was written about another file.
                .id("\(run.id) \(path ?? "")")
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
        let text = RunDesk.of[model][draft: run, path]
        guard !text.allSatisfy(\.isWhitespace) else { return }
        model.tell(text, about: path, run)
    }
}
