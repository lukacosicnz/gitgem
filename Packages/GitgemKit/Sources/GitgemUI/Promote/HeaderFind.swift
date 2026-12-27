import GitgemDesign
import GitgemModel
import SwiftUI

/// The magnifying glass in a page's header. While the user searches it is a field that filters the page's list.
struct HeaderFind: View {
    @Environment(AppModel.self) private var model
    /// Gives the keyboard back to the list.
    let leave: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model
        if model.isSearching {
            HStack(spacing: 5) {
                IconView(.magnifyingglass, size: 11).foregroundStyle(Palette.secondary)
                TextField("Find", text: $model.search)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit(leave)
                    .onKeyPress(.downArrow) {
                        leave()
                        return .handled
                    }
                    .onExitCommand(perform: close)
                IconButton(.xmark, "End Search", size: 9, box: 16, action: close)
            }
            .padding(.leading, 7)
            .padding(.trailing, 4)
            .frame(width: 200, height: 24)
            .background(Palette.button, in: .rect(cornerRadius: Metrics.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(isFocused ? Palette.accentLine : Palette.buttonLine).allowsHitTesting(false) }
            // The button that was clicked goes away at the same moment, and takes a request with it that is made right now.
            .onAppear { Task { isFocused = true } }
        } else {
            IconButton(.magnifyingglass, "Find") { model.isSearching = true }
        }
    }
    private func close() {
        model.endSearch()
        leave()
    }
}

extension View {
    /// Escape shows all rows again, also when the keyboard is already back in the list.
    func endsSearch(in model: AppModel) -> some View {
        onKeyPress(.escape) {
            guard model.fullDiff == nil, model.isSearching else { return .ignored }
            model.endSearch()
            return .handled
        }
    }
}

private extension AppModel {
    func endSearch() {
        search = ""
        isSearching = false
    }
}

/// Fetches all repos. While that goes on it says how far it is.
struct FetchAllButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let job = model.jobs[.fetchAll] { JobStatus(job: job) { model.request(.fetch([])) }.frame(minWidth: 24) } else { IconButton(.sync, "Fetch All") { model.request(.fetch([])) } }
    }
}
