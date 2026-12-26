import Testing
@testable import GitgemModel

@MainActor struct AddingTests {
    private func text(_ folders: [String], notes: [String] = [], known: [String] = []) -> GitgemModel.Confirmation? {
        let model = AppModel()
        model.settings.folders = known
        model.askToMakeRepos(in: folders, notes: notes)
        return model.question?.text
    }

    @Test func asksWhetherToMakeARepo() {
        #expect(text(["/p/tool"]) == GitgemModel.Confirmation("“tool” isn’t a git repo", button: "Create Repo", other: "Just Add"))
        #expect(text(["/p/tool", "/q/site"], notes: ["Permission denied"]) == GitgemModel.Confirmation("2 folders aren’t git repos", detail: "tool\nsite\nPermission denied", button: "Create 2 Repos", other: "Just Add"))
        // It is in the sidebar's folder already, so there is nothing to add but a repo.
        #expect(text(["/p/tool"], known: ["/p"]) == GitgemModel.Confirmation("“tool” isn’t a git repo", button: "Create Repo"))
        #expect(text([]) == nil)
    }
}
