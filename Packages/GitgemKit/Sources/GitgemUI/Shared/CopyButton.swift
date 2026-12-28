import AppKit
import GitgemDesign
import SwiftUI

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Next to what an AI has said. Its tick says for a moment that it worked.
struct CopyButton: View {
    let tone: Tone, text: () -> String
    @State private var copied: Date?
    init(_ text: @autoclosure @escaping () -> String, tone: Tone = Palette.secondary) { (self.text, self.tone) = (text, tone) }

    var body: some View {
        IconButton(copied == nil ? .copy : .checkmark, copied == nil ? "Copy" : "Copied", size: 11, box: Self.size, tone: copied == nil ? tone : Palette.good) {
            Clipboard.copy(text())
            copied = .now
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            // Another click counts from the beginning.
            if !Task.isCancelled { copied = nil }
        }
    }
    static let size: CGFloat = 20
}
