import GitgemDesign
import GitgemModel
import SwiftUI

/// Draws one file's changes. Scrolls by itself in both directions.
public struct DiffCanvas: View {
    private let diff: FileDiff, mode: DiffMode, showsMap: Bool, takesFocus: Bool, identity: AnyHashable, hunkMenu: ((Hunk) -> [MenuEntry])?, open: ((Int) -> Void)?, reveal: (() -> Void)?

    /// - Parameters:
    ///   - showsMap: a strip at the right edge that shows where in the file the changes are
    ///   - takesFocus: gets the keyboard as soon as it is there
    ///   - identity: what it is a diff of. As long as it stays the same, new contents don't change where it is scrolled to. nil: the file's path.
    ///   - hunkMenu: what the ⋯ button in a hunk's header offers
    ///   - open: double-clicking a line's number opens it in the editor; gets the line's number in the new file
    ///   - reveal: shows a diff that is too large or secret after all
    public init(_ diff: FileDiff, mode: DiffMode, showsMap: Bool = false, takesFocus: Bool = false, identity: AnyHashable? = nil, hunkMenu: ((Hunk) -> [MenuEntry])? = nil, open: ((Int) -> Void)? = nil, reveal: (() -> Void)? = nil) {
        self.diff = diff
        self.mode = mode
        self.showsMap = showsMap
        self.takesFocus = takesFocus
        self.identity = identity ?? AnyHashable(diff.path)
        self.hunkMenu = hunkMenu
        self.open = open
        self.reveal = reveal
    }

    public var body: some View {
        if diff.hunks.isEmpty { NoteLine(diff: diff, reveal: reveal) } else { Scroller(canvas: self) }
    }

    private struct Scroller: NSViewRepresentable {
        let canvas: DiffCanvas
        func makeNSView(context: Context) -> DiffContainer { DiffContainer() }
        func updateNSView(_ view: DiffContainer, context: Context) {
            view.takesFocus = canvas.takesFocus
            view.showsMap = canvas.showsMap
            view.document.open = canvas.open
            view.document.hunkMenu = canvas.hunkMenu
            view.show(canvas.diff, mode: canvas.mode, identity: canvas.identity)
        }
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: DiffContainer, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 300)) }
    }
}

/// What there is to say about a file without lines to show.
private struct NoteLine: View {
    let diff: FileDiff
    let reveal: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            switch diff.note {
            case .binary(let old, let new): Text(Self.sizes(old, new))
            case .tooLarge(let lines):
                Text("\(lines.grouped) lines")
                button
            case .secret:
                IconView(.lock, size: 12).foregroundStyle(Palette.attention)
                button
            case .noContent: Text(unchanged).lineLimit(1).truncationMode(.middle)
            case nil: EmptyView()
            }
        }
        .font(.small)
        .monospacedDigit()
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var button: some View { if let reveal { PushButton("Show", action: reveal).accessibilityLabel("Show \((diff.path as NSString).lastPathComponent)") } }

    private var unchanged: String {
        switch diff.kind {
        case .renamed: diff.oldPath.map { "Moved from \($0)" } ?? "Moved"
        case .added, .deleted: "Empty"
        case .modified, .conflicted: "Same contents"
        }
    }
    static func sizes(_ old: Int?, _ new: Int?) -> String {
        let sizes = [old, new].compactMap { $0?.bytes }
        return sizes.isEmpty ? "Binary" : "Binary, " + sizes.joined(separator: " → ")
    }
}
