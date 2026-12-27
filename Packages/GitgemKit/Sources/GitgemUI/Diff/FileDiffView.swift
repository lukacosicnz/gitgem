import DiffUI
import GitgemDesign
import GitgemModel
import SwiftUI

/// Loads and shows one file's changes.
struct FileDiffView: View {
    @Environment(AppModel.self) private var model
    let source: DiffSource
    let path: String
    let revision: Int
    /// Covers the window: with a map, and it gets the keys.
    var isFull = false
    @State private var reading = Reading<Place, FileDiff>()
    /// The file that is shown although it is large or secret.
    @State private var revealed: Place?

    private struct Place: Hashable { let source: DiffSource, path: String }
    private struct Load: Hashable { let place: Place, revision: Int, isRevealed: Bool }

    var body: some View {
        let place = Place(source: source, path: path)
        Group {
            if let shown = reading.key, let diff = reading.value {
                DiffCanvas(diff, mode: isFull ? model.settings.fullDiffMode : model.settings.diffMode, showsMap: isFull, takesFocus: isFull, identity: shown,
                           hunkMenu: { Menus(model).hunk($0, path: shown.path, kind: diff.kind, in: shown.source) }, open: diff.kind == .deleted ? nil : { open(shown, $0) }, reveal: { revealed = shown })
                    .overlay(alignment: .top) { if diff.hunks.isEmpty { Hairline() } }
            } else {
                ReadingLine(reading: reading).overlay(alignment: .top) { Hairline() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Load(place: place, revision: revision, isRevealed: revealed == place)) {
            guard let engine = model.engine else { return }
            await reading.read(place) { try await engine.diff(of: path, in: source, force: revealed == place) }
        }
    }
    private func open(_ place: Place, _ line: Int) { if let checkout = model.checkout(of: place.source) { model.engine?.open(place.path, line: line, in: checkout, with: nil) } }
}
