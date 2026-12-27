import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// Where a commit message is written. It grows with its text, and the first line stands out: that is the title.
struct MessageField<Trailing: View>: View {
    let draft: Draft
    /// Return commits, as in a field with a single line. Otherwise it starts a new line.
    var returnCommits = false
    /// Asks for another message. nil: nobody writes one.
    let rewrite: (() -> Void)?
    let commit: () -> Void
    /// Escape gives the keyboard back.
    let leave: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var isFocused = false

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            MessageEditor(text: draft.message, returnCommits: returnCommits, change: draft.type, commit: commit, leave: leave, focus: { isFocused = $0 })
                .overlay(alignment: .topLeading) {
                    if draft.message.isEmpty, !draft.isWriting { Text("Message").font(.row).foregroundStyle(Palette.dim).padding(.top, MessageEditor.inset).allowsHitTesting(false).accessibilityHidden(true) }
                }
            Group {
                if draft.isWriting { Spinner().frame(width: 22, height: 22) } else if let rewrite { IconButton(.sync, "Rewrite Message", size: 11.5, box: 22, action: rewrite) }
                trailing
            }
            .padding(.vertical, 3)
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .background(Palette.button, in: .rect(cornerRadius: 7, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(isFocused ? Palette.accentLine : Palette.buttonLine).allowsHitTesting(false) }
    }
}

/// A text view that is as high as its text, up to five lines.
struct MessageEditor: NSViewRepresentable {
    let text: String
    var label = "Message"
    /// The first line is the title of a commit, and stands out from the others.
    var isTitled = true
    let returnCommits: Bool
    let change: (String) -> Void
    let commit: () -> Void
    let leave: () -> Void
    let focus: (Bool) -> Void

    static let inset: CGFloat = 6
    private static let font = NSFont.systemFont(ofSize: Metrics.body), line: CGFloat = 16, most: CGFloat = 5

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = MessageTextView(usingTextLayoutManager: false), scroll = NSScrollView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.textColor = Palette.text.ns
        view.typingAttributes = [.font: Self.font, .foregroundColor: Palette.text.ns]
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.writingToolsBehavior = .none
        view.textContainerInset = NSSize(width: 0, height: Self.inset)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        scroll.drawsBackground = false
        // It would make room for the title bar of the window when it is below it for a moment, and stay scrolled by that much.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? MessageTextView else { return }
        view.focus = focus
        if view.accessibilityLabel() != label { view.setAccessibilityLabel(label) }
        context.coordinator.show(text, in: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 200, height: Self.line)).width
        guard width.isFinite, width > 0 else { return nil }
        let height = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font]).height
        return CGSize(width: width, height: min(max(height.rounded(.up), Self.line), Self.line * Self.most) + Self.inset * 2)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: MessageEditor
        private var isShowing = false
        /// The window's own would go on to undo what was typed into the field of another repo.
        private let undo = UndoManager()
        init(_ editor: MessageEditor) { self.editor = editor }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// Goes through the undo manager, so that a text that was replaced can be brought back.
        func show(_ text: String, in view: NSTextView) {
            guard view.string != text else { return }
            isShowing = true
            defer { isShowing = false }
            let all = NSRange(location: 0, length: (view.string as NSString).length)
            guard view.shouldChangeText(in: all, replacementString: text) else { return }
            view.textStorage?.replaceCharacters(in: all, with: text)
            view.didChangeText()
            view.scroll(.zero)
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            color(view)
            if !isShowing { editor.change(view.string) }
        }
        private func color(_ view: NSTextView) {
            guard let storage = view.textStorage, !view.hasMarkedText() else { return }
            let text = view.string as NSString, title = text.range(of: "\n").location
            storage.beginEditing()
            storage.setAttributes([.font: MessageEditor.font, .foregroundColor: Palette.text.ns], range: NSRange(location: 0, length: storage.length))
            if title != NSNotFound, editor.isTitled { storage.addAttribute(.foregroundColor, value: Palette.secondary.ns, range: NSRange(location: title, length: text.length - title)) }
            storage.endEditing()
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline) where editor.returnCommits && NSApp.currentEvent?.modifierFlags.contains(.shift) != true: editor.commit()
            case #selector(NSResponder.insertTab): view.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab): view.window?.selectPreviousKeyView(nil)
            case #selector(NSResponder.cancelOperation): editor.leave()
            default: return false
            }
            return true
        }
    }
}

private final class MessageTextView: NSTextView {
    var focus: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        defer { focus?(true) }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { focus?(false) }
        return super.resignFirstResponder()
    }
}
