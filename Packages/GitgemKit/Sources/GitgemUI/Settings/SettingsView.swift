import GitgemDesign
import GitgemModel
import SwiftUI

struct SettingsView: View {
    @State private var state: SettingsState
    init(tab: OpenSettingsAction.Tab = .general) { self.init(state: SettingsState(tab: tab)) }
    init(state: SettingsState) { _state = State(initialValue: state) }

    var body: some View {
        VStack(spacing: 0) {
            Segments(OpenSettingsAction.Tab.allCases, selection: $state.tab, padding: 12) { tab, _ in Text(tab.title).font(.system(size: Metrics.small, weight: .semibold)) }
                .frame(maxWidth: .infinity)
                .frame(height: Metrics.header)
                .background(WindowDragArea())
                .overlay(alignment: .bottom) { Hairline() }
            switch state.tab {
            case .general: GeneralSettings(visits: state.visits)
            case .repos: RepoSettings()
            case .icons: IconSettings()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .background(Palette.window)
        .background(alignment: .topLeading) { WindowButtons(center: CGPoint(x: 19, y: 19)).frame(width: 1, height: 1) }
        .foregroundStyle(Palette.text)
        .font(.row)
    }
}
