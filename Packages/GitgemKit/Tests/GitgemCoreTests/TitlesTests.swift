import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@Suite struct TitlesTests {
    private func title(_ files: (String, FileChange.Kind)...) -> String { Titles.commit(files.map { FileChange(path: $0.0, kind: $0.1) }) }

    @Test func oneFileGoesByItsName() {
        #expect(title(("src/Pricing/QuoteService.cs", .modified)) == "Update QuoteService.cs")
        #expect(title(("docs/new.md", .added)) == "Add new.md" && title(("old.txt", .deleted)) == "Delete old.txt" && title(("a.txt", .conflicted)) == "Update a.txt")
    }

    @Test func manyFilesGoByTheirFolder() {
        #expect(title(("a.swift", .modified), ("b.swift", .modified)) == "Update a.swift and b.swift")
        #expect(title(("x/index.ts", .modified), ("y/index.ts", .modified)) == "Update 2 files")
        #expect(title(("src/studio/a.ts", .modified), ("src/studio/x/b.ts", .added), ("src/studio/c.ts", .modified)) == "Update 3 files in src/studio")
        #expect(title(("a/1", .added), ("a/2", .added), ("a/3", .added)) == "Add 3 files in a" && title(("a/1", .deleted), ("b/2", .deleted), ("a/3", .deleted)) == "Delete 3 files")
        #expect(title(("src/one/a", .modified), ("src/onetwo/b", .modified), ("src/one/c", .modified)) == "Update 3 files in src")
        #expect(title() == "Update files")
    }

    @Test func longPathsKeepTheirEnd() {
        let folder = "apps/marketing-site/src/components/landing-page/sections"
        #expect(title((folder + "/a", .modified), (folder + "/b", .modified), (folder + "/c", .modified)) == "Update 3 files in src/components/landing-page/sections")
    }

    @Test func movesSayWhere() {
        func moved(_ old: String, _ new: String) -> String { Titles.commit([FileChange(path: new, oldPath: old, kind: .renamed)]) }
        #expect(moved("src/a.ts", "src/b.ts") == "Rename a.ts to b.ts" && moved("src/a.ts", "lib/a.ts") == "Move a.ts to lib" && moved("src/a.ts", "a.ts") == "Move a.ts out of src")
    }

    @Test func pullRequestsSayWhatIsInThem() {
        let first = Commit(id: "1", title: "Add prices", body: "Because.", date: .now), second = Commit(id: "2", title: "Fix prices", date: .now), merge = Commit(id: "3", title: "Merge main", date: .now, parents: ["1", "2"])
        #expect(Titles.pull("feat/x", [first]) == ("Add prices", "Because.") && Titles.pull("feat/x", [merge, second, first]) == ("Add prices", "- Add prices\n- Fix prices"))
        #expect(Titles.pull("feat/event-dedupe_v2", []) == ("Event dedupe v2", ""))
    }

    @Test func errorsBecomeAFewWords() {
        #expect(Failure(from: Failure("As it is", detail: "x")) == Failure("As it is", detail: "x"))
        #expect(Failure(from: ToolError("fatal: not a git repository.")) == Failure("not a git repository", detail: "fatal: not a git repository."))
        #expect(Failure(from: ToolError("Everything up to here was fine\nerror: failed to push some refs\nhint: try again")).title == "failed to push some refs")
        #expect(Failure(from: ToolError("ssh: Could not resolve hostname github.com: nodename")).title == "Offline")
        #expect(Failure(from: ToolError(String(repeating: "long ", count: 40))).title.count == 90 && Failure(from: ToolError("")).title == "Failed")
        #expect(Failure(from: ToolError("One line")) == Failure("One line"))
        #expect(Failure("feat/x", "has moved on").title == "feat/x has moved on" && Failure("feat/something-with-a-long-name", "has moved on").title == "feat/something-wit… has moved on")
        #expect(Failure("feat/very-long-name", String(repeating: "a", count: 35)).title.count <= 32)
    }

    @Test func pagesOnGitHub() {
        let repo = Repo.make("/w/a"), other = Repo.make("/w/a") { $0.remote?.slug = nil }
        #expect(HubPage.repo.url(in: repo)?.absoluteString == "https://github.com/me/a" && HubPage.pull(31).url(in: repo)?.absoluteString == "https://github.com/me/a/pull/31")
        #expect(HubPage.branch("feat/ä #1").url(in: repo)?.absoluteString == "https://github.com/me/a/tree/feat/%C3%A4%20%231" && HubPage.commit("abc").url(in: repo)?.absoluteString == "https://github.com/me/a/commit/abc")
        #expect(HubPage.repo.url(in: other) == nil)
    }
}
