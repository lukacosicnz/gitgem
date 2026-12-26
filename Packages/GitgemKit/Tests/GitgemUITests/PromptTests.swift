import AppKit
import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct PromptTests {
    private let id = CheckoutID("/p/api"), repo = RepoID("/p/api")
    private func bench(_ prompt: Prompt) async -> Bench {
        let item = Repo(id: repo, name: "api", checkouts: [Checkout(id: id, repo: repo, name: "api", head: .branch("main"), count: 3)], branches: ["main", "fix/quotes"].map { Branch(name: $0, tip: "a", date: .distantPast) })
        let bench = Bench(item, size: CGSize(width: 340, height: 140)) { _ in PromptSheet(prompt: prompt) }
        await bench.settle()
        return bench
    }
    /// Types over what is in a text field, and says whether the button can be pressed then.
    private func write(_ text: String, into label: String, _ bench: Bench, enables button: String) async -> Bool? {
        for text in ["other", text] {
            await bench.until {
                // The prompt gives its field the focus by itself, and then this is another editor than before.
                guard let field = (bench.item(label)?.element as? NSCell)?.controlView as? NSTextField, field.currentEditor() != nil || field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else { return false }
                if editor.string != text { editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count)) }
                return bench.item(button)?.isEnabled == BranchName.isValid(text)
            }
        }
        return bench.item(button)?.isEnabled
    }

    @Test func aBranchNeedsAGoodName() async {
        let bench = await bench(.newBranch(id))
        #expect(bench.item("Create")?.isEnabled == false)
        for name in ["fix/..", "a b", "-x"] { #expect(await write(name, into: "Branch", bench, enables: "Create") == false, "\(name)") }
        #expect(await write("fix/stills", into: "Branch", bench, enables: "Create") == true)
        #expect(await bench.press("Create"))
        #expect(bench.engine.ran == [.newBranch(id, name: "fix/stills")])
    }

    @Test func aCommitSuggestsWhatItsMessageSays() async {
        var commission = Commission(paths: ["a"], message: "Fix still timeouts in the queue", pushes: true)
        let bench = await bench(.commitToBranch(id, commission))
        await bench.until { bench.item("Commit & Push")?.isEnabled == true }
        #expect(bench.item("Branch")?.value == "fix/still-timeouts-queue")
        #expect(await bench.press("Commit & Push"))
        commission.branch = "fix/still-timeouts-queue"
        #expect(bench.engine.ran == [.commit(id, commission)])
    }

    @Test func aSessionSuggestsWhatItDid() async {
        let session = AgentSession(id: "1", agent: "Claude", repo: repo, checkout: id, start: .distantPast, end: .distantPast, landed: .trunk, title: "Fix quotes", isPushed: false)
        for opensPull in [false, true] {
            let bench = await bench(.moveToBranch(session, opensPull: opensPull))
            await bench.until { bench.item("Move")?.isEnabled == true }
            #expect(bench.item(opensPull ? "Move and Open Pull Request" : "Move to New Branch") != nil)
            // There is a "fix/quotes" already.
            #expect(await bench.press("Move"))
            #expect(bench.engine.ran == [.moveToBranch(session, name: "fix/quotes-2", opensPull: opensPull)])
        }
    }

    @Test func publishingIsPrivateUnlessSaidOtherwise() async {
        let bench = await bench(.publish(repo))
        await bench.until { bench.item("Publish")?.isEnabled == true }
        #expect(bench.item("Name")?.value == "api")
        #expect(await write("my api", into: "Name", bench, enables: "Publish") == false)
        #expect(await write("my-api", into: "Name", bench, enables: "Publish") == true)
        #expect(await bench.press("Publish"))
        #expect(await bench.press("Private"))
        #expect(await bench.press("Publish"))
        #expect(bench.engine.ran == [.publish(repo, name: "my-api", isPrivate: true), .publish(repo, name: "my-api", isPrivate: false)])
    }
}
