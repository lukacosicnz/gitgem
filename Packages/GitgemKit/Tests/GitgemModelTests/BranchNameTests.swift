import GitgemModel
import Testing

struct BranchNameTests {
    @Test(arguments: ["main", "fix/still-timeouts", "feat/v3_prices", "a", "über", "release-1.2", "x@y", "feat/a.b", "lock", "a.lock.b"]) func valid(_ name: String) { #expect(BranchName.isValid(name)) }

    @Test(arguments: ["", " ", "a b", "-a", "a..b", "a.", ".a", "a/.b", "a.lock", "a.lock/b", "/a", "a/", "a//b", "@", "a@{b", "a~1", "a^", "a:b", "a?", "a*", "a[b", "a\\b", "a\tb", "a\u{7f}", "HEAD", ".\u{0301}", "a..\u{0301}", "-\u{0301}", "a@{\u{0301}", "a/.\u{0301}"]) func invalid(_ name: String) { #expect(!BranchName.isValid(name)) }

    @Test func branchesAreFilesInFolders() {
        let names = ["main", "fix/quotes", "Feat/Wallet"]
        #expect(BranchName.isFree("fix/quotes-2", among: names))
        #expect(!BranchName.isFree("main", among: names))
        #expect(!BranchName.isFree("fix", among: names))
        #expect(!BranchName.isFree("main/a", among: names))
        #expect(!BranchName.isFree("feat/wallet", among: names))
    }

    @Test(arguments: [
        ("Fix still timeouts in the queue", "fix/still-timeouts-queue"),
        ("Retry failed uploads", "fix/retry-failed-uploads"),
        ("feat(pricing): Quote generations with v3 prices", "feat/quote-generations-v3-prices"),
        ("Add a dark mode\n\nIt follows the system.", "feat/dark-mode"),
        ("Don’t lose the café’s orders", "feat/dont-lose-cafes-orders"),
        ("Rename PriceBook to PriceTable", "refactor/rename-pricebook-pricetable"),
    ]) func suggestions(_ title: String, _ name: String) {
        #expect(BranchName.suggestion(for: title) == name)
        #expect(BranchName.isValid(name))
    }

    @Test func takenNamesGetANumber() {
        #expect(BranchName.free("fix/quotes", among: ["main"]) == "fix/quotes")
        #expect(BranchName.free("fix/quotes", among: ["Fix/Quotes"]) == "fix/quotes-2")
        #expect(BranchName.free("fix/quotes", among: ["fix/quotes", "fix/quotes-2/a"]) == "fix/quotes-3")
        // Where there is a branch "fix", there can't be anything in "fix/".
        #expect(BranchName.free("fix/quotes", among: ["fix", "fix-quotes"]) == "fix-quotes-2")
        // Beyond twenty collisions it still finds a free name.
        let many = ["fix/quotes"] + (2...20).map { "fix/quotes-\($0)" }
        #expect(BranchName.isFree(BranchName.free("fix/quotes", among: many), among: many))
        let blockedMany = ["fix", "fix-quotes"] + (2...20).map { "fix-quotes-\($0)" }
        #expect(BranchName.free("fix/quotes", among: blockedMany) == "fix-quotes-21")
    }

    @Test(arguments: ["", "   ", "修正", "the of and", "fix:"]) func nothingToSuggest(_ title: String) { #expect(BranchName.suggestion(for: title) == nil) }
}
