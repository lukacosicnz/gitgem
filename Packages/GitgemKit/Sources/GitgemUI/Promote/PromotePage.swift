import GitgemDesign
import GitgemModel
import SwiftUI

/// All repos that promote, and the line of commits of the selected one.
struct PromotePage: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool
    /// 0: as high as it needs to be.
    @AppStorage("promote.table") private var height = 0.0

    var body: some View {
        let desk = PromoteDesk.of[model], repos = model.visibleRepos.filter { $0.stages.count > 1 }
        let groups = PromoteGroup.all(in: repos, settings: model.settings, search: model.search), listed = groups.flatMap(\.repos), current = listed.first { $0.id == desk.selected } ?? listed.first
        VStack(spacing: 0) {
            PageHeader(title: "Promote") {
                HeaderFind { isFocused = true }
                FetchAllButton()
            }
            if repos.isEmpty {
                if !model.isScanning { StageSettings() }
            } else {
                GeometryReader { space in
                    let whole = Double(StageTableView.height(of: groups)), least = min(whole, 90), most = max(least, min(whole, space.size.height - 160))
                    // Unless somebody dragged it, it leaves the larger part to the commits.
                    let shown = min(max(height == 0 ? min(whole, space.size.height * 0.46) : height, least), most)
                    VStack(spacing: 0) {
                        StageTableView(groups: groups, columns: StageColumns(repos.map { $0.stages.map(\.name) }), selected: current?.id, desk: desk, isFocused: $isFocused) { id in
                            if id != current?.id { desk.pick(.usual, in: id) }
                            desk.selected = id
                        }
                        .frame(height: shown)
                        PaneDivider(label: "Height of Repos", height: $height, shown: shown, limits: least...most, usual: 0)
                        if let current { PromoteDetail(repo: current, desk: desk) } else { Color.clear }
                    }
                }
            }
        }
        .pageCommands { PageCommands(checkout: current?.main?.id) }
        .onAppear { isFocused = true }
        .onChange(of: model.fullDiff) { _, full in if full == nil { isFocused = true } }
        .onDisappear { desk.takesMates = false }
    }
}
