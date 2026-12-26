import GitgemDesign
import GitgemModel
import SwiftUI

/// Unified or side by side, full screen, and the editor.
struct DiffControls: View {
    @Environment(AppModel.self) private var model
    let source: DiffSource
    let path: String?
    /// The full-screen diff has a mode of its own, and doesn't need the button that opens it.
    var isFull = false

    var body: some View {
        @Bindable var model = model
        Segments([DiffMode.unified, .split], selection: isFull ? $model.settings.fullDiffMode : $model.settings.diffMode, height: 18, padding: 6) { mode, _ in
            // An `IconView` is hidden from VoiceOver, and here nothing else says what it is.
            let title = mode == .unified ? "Unified" : "Side by Side"
            Image(systemName: (mode == .unified ? Icon.unified : .split).rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text).frame(width: 14).help(title).accessibilityLabel(title)
        }
        if !isFull { IconButton(.expand, "Full Screen", size: 11) { if let path { model.fullDiff = FullDiff(source: source, path: path) } }.disabled(path == nil) }
        EditorButton(source: source, path: path)
    }
}

/// Opens the file in the default editor, or in another one.
struct EditorButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openAppSettings) private var openSettings
    let source: DiffSource
    let path: String?
    var body: some View {
        if let checkout = model.checkout(of: source) {
            SplitButton(model.editor?.name ?? "Open", image: model.editor.flatMap(AppIcons.icon)) { model.engine?.open(path, line: nil, in: checkout, with: nil) } menu: {
                Menus(model).editors(path, in: checkout) { openSettings() }
            }
        }
    }
}
