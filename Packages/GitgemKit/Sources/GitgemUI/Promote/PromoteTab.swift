import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// A repo's way to production.
struct PromoteTab: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    @State private var takesFocus = false

    var body: some View {
        let desk = PromoteDesk.of[model]
        Group { if let repo = model.repo(of: checkout.id), repo.stages.count > 1 { PromoteDetail(repo: repo, desk: desk, takesFocus: takesFocus) } else { StageSettings() } }
            // Whoever walks through the repos in the sidebar with the arrow keys wants to go on doing that.
            .onAppear {
                takesFocus = !desk.isTabOpen && !(NSApp.keyWindow?.firstResponder is NSText)
                desk.isTabOpen = true
            }
            .onDisappear {
                desk.isTabOpen = model.selected != nil && model.tab == .promote
                desk.takesMates = false
            }
    }
}

/// Without any stages there is nothing to do but to say which there are.
struct StageSettings: View {
    @Environment(\.openAppSettings) private var openSettings
    var body: some View { PushButton("Settings…") { openSettings(.repos) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
}
