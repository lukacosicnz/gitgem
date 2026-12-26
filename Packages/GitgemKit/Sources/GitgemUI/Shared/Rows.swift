import GitgemDesign
import GitgemModel
import SwiftUI

/// The bar at the top of a page that isn't about one repo.
struct PageHeader<Trailing: View>: View {
    @Environment(\.headerInset) private var inset
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.leading, max(14, inset))
        .padding(.trailing, 8)
        .frame(height: Metrics.header)
        .background(WindowDragArea())
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// "Uncommitted 13", with room for a button.
struct GroupHeader<Trailing: View>: View {
    let title: String
    let count: Int
    var tone = Palette.secondary
    var height: CGFloat = 30
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(count.grouped).font(.small).monospacedDigit()
            Spacer(minLength: 0)
            trailing
        }
        .foregroundStyle(tone)
        .padding(.leading, 7)
        .padding(.trailing, 5)
        .frame(height: height)
    }
}

/// A changed file: status, name, folder, lines.
struct FileRow: View {
    enum Mark { case none, conflict, solved }
    let file: FileChange
    var isSelected = false
    var mark = Mark.none

    var body: some View {
        HStack(spacing: 7) {
            Text(file.kind.rawValue).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(tone).frame(width: 10)
            if file.isSecret { IconView(.lock, size: 10).foregroundStyle(Palette.attention) }
            switch mark {
            case .none: EmptyView()
            case .conflict: IconView(.warning, size: 10).foregroundStyle(Palette.attention)
            case .solved: IconView(.checkmark, size: 10, weight: .bold).foregroundStyle(Palette.good)
            }
            Text(file.name).font(.row).lineLimit(1).layoutPriority(1)
            Text(file.folder).font(.system(size: 11.5)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let size = file.largeSize { Text(size.bytes).font(.tinyCode).foregroundStyle(Palette.attention).fixedSize() }
            Text((file.additions ?? 0).plus).font(.tinyCode).foregroundStyle(Palette.added)
            Text((file.deletions ?? 0).minus).font(.tinyCode).foregroundStyle(Palette.removed).frame(minWidth: 30, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: Metrics.row)
        .rowBackground(isSelected: isSelected, radius: 0)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
    private var tone: Tone {
        switch file.kind {
        case .added: Palette.added
        case .deleted: Palette.removed
        case .conflicted: Palette.attention
        case .modified, .renamed: Palette.dim
        }
    }
}

/// A commit: hash, title, who, age.
struct CommitRow: View {
    let commit: Commit
    var showsAuthor = true
    /// A clock time instead of an age.
    var showsTime = false
    var isSelected = false
    var body: some View {
        HStack(spacing: 8) {
            Text(commit.short).font(.tinyCode).foregroundStyle(Palette.secondary)
            Text(commit.title).font(.row).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if showsAuthor { Text(commit.who).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).fixedSize() }
            Text(showsTime ? commit.date.formatted(date: .omitted, time: .shortened) : commit.date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).frame(minWidth: 24, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: Metrics.row)
        .rowBackground(isSelected: isSelected, radius: 0)
        .accessibilityElement(children: .combine)
    }
}

/// "357 more"
struct MoreRow: View {
    let count: Int
    var indent: CGFloat = 29
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text("\(count.grouped) more").font(.row).foregroundStyle(Palette.secondary).padding(.leading, indent).frame(maxWidth: .infinity, alignment: .leading).frame(height: Metrics.row).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .rowBackground(radius: 0)
    }
}

/// Dragging it moves the window, a double click does what the title bar would.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class Area: NSView {
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { return window?.performDrag(with: event) ?? () }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window?.performMiniaturize(nil)
            case "None": break
            default: window?.performZoom(nil)
            }
        }
    }
}

/// Opens the settings window. Set by the app.
struct OpenSettingsAction {
    enum Tab: String, CaseIterable {
        case general, repos, icons

        var title: String {
            switch self {
            case .general: "General"
            case .repos: "Repos"
            case .icons: "App Icon"
            }
        }
    }
    var open: (Tab) -> Void = { _ in }
    func callAsFunction(_ tab: Tab = .general) { open(tab) }
}
extension EnvironmentValues { @Entry var openAppSettings = OpenSettingsAction() }
