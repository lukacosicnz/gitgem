import Foundation
import GitgemModel

extension GitClient {
    public func arguments(of command: String) -> [String]? { PlanCommand.words(in: command).flatMap(PlanCommand.init)?.arguments }
    public func isReading(_ arguments: [String]) -> Bool { PlanCommand(arguments)?.isReading == true }
}

/// A git or gh command that an AI came up with. The AI has read names and messages that others wrote, and one of them may be there to make it say this.
///
/// So only what is known counts as one of these. It does what it looks like and stays in this repo: no option that starts a program, reads or writes a file
/// somewhere else, or leads to another server. These can be undone completely. All others run in a shell like anything else, see `run(inShell:in:)`.
struct PlanCommand: Sendable {
    /// The tool comes first.
    let arguments: [String]
    /// "push", "stash pop", "pr create"
    let name: String
    /// It only shows something.
    private(set) var isReading: Bool
    /// The working tree below .git/gitgem that it's for. nil: the one it is run in.
    private(set) var place: String?
    /// What comes after the name, one by one.
    var parts: [Part] = []

    enum Part: Hashable, Sendable {
        /// Without the dashes. The value is empty when there is none.
        case option(String, String)
        /// "-5"
        case number(String)
        case operand(String)
        /// "--", behind which there are only files.
        case divider
    }

    var isGit: Bool { arguments[0] == "git" }
    /// Everything that isn't an option.
    var operands: [String] { parts.compactMap { if case .operand(let text) = $0 { text } else { nil } } }
    func values(_ options: String...) -> [String] { parts.compactMap { if case .option(let name, let value) = $0, options.contains(name) { value } else { nil } } }
    func has(_ options: String...) -> Bool { parts.contains { if case .option(let name, _) = $0 { options.contains(name) } else { false } } }

    /// What the tool gets. Put together again from how it was understood here, so that nobody can understand it in another way.
    var words: [String] {
        name.split(separator: " ").map(String.init) + parts.flatMap { part -> [String] in
            switch part {
            case .operand(let text): return [text]
            case .number(let text): return [text]
            case .divider: return ["--"]
            case .option(let name, let value):
                if name.count > 1 { return ["--" + name + (value.isEmpty && !needsValue(name) ? "" : "=" + value)] }
                // gh would take a "=" at the start of a value for something else.
                return isGit && !value.isEmpty ? ["-" + name + value] : ["-" + name] + (value.isEmpty && !needsValue(name) ? [] : [value])
            }
        }
    }
    private func needsValue(_ option: String) -> Bool { [.value, .text].contains(kinds[option]) }
    private let kinds: [String: Kind]

    init?(_ arguments: [String]) {
        guard let tool = arguments.first, tool == "git" || tool == "gh" else { return nil }
        self.arguments = arguments
        var rest = arguments.dropFirst()
        if tool == "git" {
            while let option = rest.first, option.hasPrefix("-") {
                rest.removeFirst()
                if option == "--no-pager" { continue }
                guard option == "-C", place == nil, let path = rest.popFirst(), Self.isOwn(path) else { return nil }
                place = path
            }
        }
        guard let (name, rule, isReading) = tool == "git" ? Self.git(&rest) : Self.hub(&rest) else { return nil }
        (self.name, self.isReading, kinds) = (name, isReading, Self.kinds(rule))
        guard read(rest) else { return nil }
        if name == "config" {
            let leading = parts.prefix { if case .option = $0 { true } else { false } }
            func leads(_ options: String...) -> Bool { leading.contains { if case .option(let name, _) = $0 { options.contains(name) } else { false } } }
            self.isReading = leads("get", "get-all", "get-regexp", "list", "l") || (operands.count == 1 && !leads("add", "replace-all", "unset", "unset-all"))
        }
        guard isHarmless else { return nil }
    }

    // MARK: Words

    /// Splits like a shell. nil when a shell would do more than that.
    static func words(in text: String) -> [String]? {
        var words: [String] = [], word: String.UnicodeScalarView?, quote: Unicode.Scalar?, rest = text.unicodeScalars[...]
        func add(_ scalar: Unicode.Scalar) { word = (word ?? .init()) + [scalar] }
        while let next = rest.popFirst() {
            switch (quote, next) {
            case ("'", "'"), ("\"", "\""): quote = nil
            case ("'", _): add(next)
            case ("\"", "$"), ("\"", "`"): return nil
            case ("\"", "\\"):
                guard let escaped = rest.popFirst(), escaped != "\n" else { return nil }
                if !"$`\"\\".unicodeScalars.contains(escaped) { add(next) }
                add(escaped)
            case ("\"", _): add(next)
            case (_, "'"), (_, "\""): (quote, word) = (next, word ?? .init())
            case (_, "\\"):
                guard let escaped = rest.popFirst(), escaped != "\n" else { return nil }
                add(escaped)
            case (_, " "), (_, "\t"):
                if let word { words.append(String(word)) }
                word = nil
            case (_, "\n"), (_, "\r"), (_, ";"), (_, "|"), (_, "&"), (_, "$"), (_, "`"), (_, "<"), (_, ">"), (_, "("), (_, ")"): return nil
            // A home folder, a comment, the path of a program.
            case (_, "~"), (_, "#"), (_, "="): if word == nil { return nil } else { add(next) }
            case (_, "{"):
                // "{a,b}" and "{1..3}" are several words, "HEAD@{1}" isn't.
                let inside = String(String.UnicodeScalarView(rest.prefix { !" \t\n}".unicodeScalars.contains($0) }))
                if inside.contains(",") || inside.contains("..") { return nil }
                add(next)
            default: add(next)
            }
        }
        guard quote == nil else { return nil }
        if let word { words.append(String(word)) }
        return words
    }

    /// Nothing in it that can't be seen, or that looks like something else. In somebody's text there may be line breaks, and what emoji are put together with.
    private static func isPlain(_ text: String, isText: Bool = false) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if isText, ["\n", "\t", "\u{200D}", "\u{FE0E}", "\u{FE0F}"].contains(scalar) || scalar.properties.generalCategory == .spaceSeparator { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
            case .spaceSeparator: return scalar == " "
            default: return !scalar.properties.isDefaultIgnorableCodePoint && scalar != "\u{2800}"
            }
        } && (isText || !isDisguised(text))
    }
    /// Letters of another alphabet among Latin ones, or Latin ones in disguise: "mаin" with a Cyrillic "а" isn't "main".
    private static func isDisguised(_ text: String) -> Bool {
        func isAmong(_ ranges: [ClosedRange<UInt32>]) -> (Unicode.Scalar) -> Bool { { scalar in ranges.contains { $0.contains(scalar.value) } } }
        return text.unicodeScalars.contains(where: isAmong([0x1D400...0x1D7FF, 0xFF01...0xFF5E])) || text.split { !$0.isLetter }.contains { word in
            word.unicodeScalars.contains(where: \.isASCII) && word.unicodeScalars.contains(where: isAmong([0x370...0x58F, 0x13A0...0x13FF, 0xAB70...0xABBF]))
        }
    }

    // MARK: Options

    enum Kind { case flag, value, optional, text }
    /// The options a command may have: "x" stands alone, "x=" needs a value, "x?" can only have one in the same word, "x~" needs one that is somebody's text,
    /// and "#" is a number, like in "git log -5".
    static func kinds(_ rule: String) -> [String: Kind] {
        rule.split(separator: " ").reduce(into: [:]) { all, option in
            switch option.last {
            case "=": all[String(option.dropLast())] = .value
            case "?": all[String(option.dropLast())] = .optional
            case "~": all[String(option.dropLast())] = .text
            default: all[String(option)] = .flag
            }
        }
    }

    private mutating func read(_ words: ArraySlice<String>) -> Bool {
        var words = words
        /// A value may be in the next word. What looks like an option there is nobody's value, except when it's a text.
        func value(_ kind: Kind, _ same: String?) -> String? {
            switch kind {
            case .flag: return same == nil ? "" : nil
            case .optional: return same.map { Self.isPlain($0) ? $0 : nil } ?? ""
            case .value, .text:
                guard let value = same ?? words.popFirst(), Self.isPlain(value, isText: kind == .text), kind == .text || same != nil || !value.hasPrefix("-") else { return nil }
                return value
            }
        }
        while let word = words.popFirst() {
            if word == "--", !parts.contains(.divider) {
                parts.append(.divider)
            } else if !word.hasPrefix("-") || word == "-" {
                guard Self.isPlain(word) else { return false }
                parts.append(.operand(word))
            } else if parts.contains(.divider) {
                // A file could have such a name. But then nobody should be asked to tell the two apart.
                return false
            } else if word.hasPrefix("--") {
                let halves = word.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard halves[0].count > 1, let kind = kinds[halves[0]], let value = value(kind, halves.count > 1 ? halves[1] : nil) else { return false }
                parts.append(.option(halves[0], value))
            } else {
                var letters = word.dropFirst()
                if kinds["#"] != nil, letters.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    parts.append(.number(word))
                    continue
                }
                while let letter = letters.popFirst() {
                    guard let kind = kinds[String(letter)] else { return false }
                    let same = kind == .flag || letters.isEmpty ? nil : String(letters)
                    guard let value = value(kind, same) else { return false }
                    parts.append(.option(String(letter), value))
                    if same != nil { break }
                }
            }
        }
        return true
    }

    // MARK: Everything else

    private var isHarmless: Bool {
        // Any program called git-merge-<strategy> would do.
        if ["merge", "pull", "rebase", "cherry-pick", "revert"].contains(name), !values("s", "strategy").allSatisfy({ ["", "ort", "recursive", "resolve", "octopus", "ours", "subtree"].contains($0) }) { return false }
        switch name {
        case "push": return operands.first.map(Self.isRemote) != false && operands.dropFirst().allSatisfy { Self.isRefspec($0, writes: true) }
        case "fetch": return operands.first.map { $0 == "." || Self.isRemote($0) } != false && Self.areFetchRefspecs(operands.dropFirst(), isPull: false)
        case "pull": return operands.first.map { $0 == "." || Self.isRemote($0) } != false && Self.areFetchRefspecs(operands.dropFirst(), isPull: true)
        case "ls-remote", "remote show", "remote get-url", "remote prune", "remote remove", "remote rm", "remote set-head": return operands.first.map(Self.isRemote) != false
        case "remote update", "remote rename": return operands.allSatisfy(Self.isRemote)
        case "remote add", "remote set-url": return operands.count == 2 && Self.isRemote(operands[0]) && Self.isOnGitHub(operands[1])
        case "worktree add": return operands.first.map(Self.isNear) == true
        // Two files that aren't both in the repo are compared as they are, wherever they are.
        case "diff": return operands.allSatisfy { !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }
        // Twice, it would delete other repos as well. A negated exclude would override .gitignore and delete ignored files.
        case "clean": return values("f", "force").count <= 1 && values("e", "exclude").allSatisfy { !$0.hasPrefix("!") }
        // Nobody is there to edit the list. This way it's put in order without that.
        case "rebase": return !has("i", "interactive") || has("autosquash")
        case _ where name.hasPrefix("config"):
            // git config stops parsing options at the first non-option, so trailing flags or "--" become values.
            let rest = parts.drop { if case .option = $0 { true } else { false } }
            let trailing = rest.first == .divider ? rest.dropFirst() : rest
            guard trailing.allSatisfy({ if case .operand = $0 { true } else { false } }) else { return false }
            if has("list", "l") || name == "config list" { guard operands.isEmpty else { return false } }
            return isReading || isHarmlessSetting
        case _ where !isGit && !isReading: return operands.allSatisfy { !$0.contains("/") || !$0.contains(":") }
        default: return true
        }
    }

    /// A temporary working tree of this repo: ".git/gitgem/x", wherever the repo is.
    static func isOwn(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 3 && Array(parts.suffix(3).prefix(2)) == [".git", "gitgem"] && (parts.count == 3 || path.hasPrefix("/")) && isName(parts[parts.count - 1]) && !parts.contains("..") && isPlain(path)
    }
    /// Where a new working tree may be: there, next to the repo, or in it. But not among the files that git itself uses, like hooks.
    private static func isNear(_ path: String) -> Bool {
        if isOwn(path) { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false), names = parts.first == ".." ? parts.dropFirst() : parts[...]
        guard !path.hasPrefix("/"), !names.isEmpty, names.allSatisfy({ !["", ".", ".."].contains($0) }) else { return false }
        return parts.first == ".." ? names.count == 1 && isName(names[1]) : names[0].lowercased() != ".git"
    }
    private static func isName(_ text: Substring) -> Bool { text.first.map { !".-~".contains($0) } == true }

    /// The name of a remote, not an address or a folder. Whether the repo has one of that name shows when it's run.
    private static func isRemote(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_.\/-]*/) != nil && !text.contains("..") && !text.contains("//") && !text.hasSuffix(".git") && !text.hasSuffix("/") }
    private static func isOnGitHub(_ url: String) -> Bool { url.wholeMatch(of: /(https:\/\/github\.com\/|git@github\.com:|ssh:\/\/git@github\.com\/)[A-Za-z0-9-]+\/[A-Za-z0-9_][A-Za-z0-9_.-]*/) != nil }

    /// "main", "+HEAD:refs/heads/x", ":x". What this app keeps for itself doesn't go anywhere, and only branches and tags are changed.
    private static func isRefspec(_ text: String, writes: Bool) -> Bool {
        let parts = text.drop { $0 == "+" }.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), target = parts.last ?? ""
        guard !target.isEmpty, !parts.contains(where: { $0.contains(":") || $0.drop { $0 == "^" }.hasPrefix("-") || isInternalRef($0) }) else { return false }
        let isKnown = !target.hasPrefix("refs/") || ["refs/heads/", "refs/tags/"].contains(where: target.hasPrefix) || (!writes && (parts.count == 1 || target.hasPrefix("refs/remotes/")))
        return isKnown && !(writes && text.contains("*"))
    }
    /// Validates fetch/pull operands pair-aware so `tag <name>` only accepts a plain tag name.
    private static func areFetchRefspecs(_ specs: ArraySlice<String>, isPull: Bool) -> Bool {
        var rest = specs
        while let spec = rest.popFirst() {
            if spec == "tag", let name = rest.popFirst() {
                guard isTagOperand(name) else { return false }
            } else {
                guard isPull ? isPullRefspec(spec) : isRefspec(spec, writes: false) else { return false }
            }
        }
        return true
    }
    /// The name following the `tag` shorthand in `git fetch`/`git pull`: a plain tag name, never a refspec with `:`, `*`, `+`, or `^`.
    private static func isTagOperand(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("+") && !name.hasPrefix("^") && !name.hasPrefix("-")
            && !name.contains(":") && !name.contains("*") && !name.contains("..") && !isInternalRef(name)
    }
    /// Wildcards on a pull are only kept when they exclude refs or target remote-tracking refs, never local branches or tags.
    private static func isPullRefspec(_ text: String) -> Bool {
        guard isRefspec(text, writes: false) else { return false }
        guard text.contains("*") else { return true }
        if text.hasPrefix("^") { return !text.contains(":") }
        let parts = text.drop { $0 == "+" }.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 2 && parts[1].hasPrefix("refs/remotes/") && !parts[1].contains("..")
    }
    private static func isInternalRef(_ part: String) -> Bool {
        let lowered = part.lowercased()
        let base = lowered.drop { $0 == "^" }.prefix { !"^~@".contains($0) }
        return base == "stash" || base == "refs/stash" || base == "gitgem" || base.hasPrefix("gitgem/") || base == "refs/gitgem" || base.hasPrefix("refs/gitgem/") || lowered.contains("refs/gitgem") || lowered.contains("refs/stash")
    }

    /// Settings can start programs and lead elsewhere. These can't.
    private static let settings: Set = ["user.name", "user.email", "pull.rebase", "pull.ff", "push.default", "push.autosetupremote", "push.followtags", "fetch.prune", "fetch.prunetags", "rebase.autostash", "rebase.autosquash", "rebase.updaterefs",
                                        "merge.ff", "merge.conflictstyle", "merge.autostash", "rerere.enabled", "rerere.autoupdate", "branch.autosetuprebase", "branch.autosetupmerge", "branch.sort", "tag.sort", "init.defaultbranch", "diff.algorithm"]
    private var isHarmlessSetting: Bool {
        guard let key = operands.first?.lowercased(), operands.count <= 2 else { return false }
        return Self.settings.contains(key) || key.wholeMatch(of: /branch\..+\.(rebase|description)/) != nil
    }

    // MARK: git

    private static func git(_ words: inout ArraySlice<String>) -> (String, String, Bool)? {
        guard let command = words.popFirst() else { return nil }
        if command == "config" { return config(&words) }
        guard let usual = groups[command] else { return find(command, reading, changing) }
        if let next = words.first, !next.hasPrefix("-") {
            if let found = find(command + " " + next, reading, changing) {
                words.removeFirst()
                return found
            }
            // A reflog can be asked for by its name alone.
            guard command == "reflog", !["expire", "delete", "drop", "write"].contains(next) else { return nil }
        }
        return usual.flatMap { find($0, reading, changing) }
    }
    private static func find(_ name: String, _ reading: [String: String], _ changing: [String: String]) -> (String, String, Bool)? {
        if let rule = reading[name] { return (name, rule, true) }
        return changing[name].map { (name, $0, false) }
    }
    /// Commands that consist of others, and which of them it is when nothing is said.
    private static let groups: [String: String?] = ["stash": "stash push", "worktree": nil, "remote": "remote", "submodule": "submodule status", "bisect": nil, "reflog": "reflog show"]

    private static func config(_ words: inout ArraySlice<String>) -> (String, String, Bool)? {
        let form = words.first ?? ""
        switch form {
        case "get", "list", "set", "unset":
            words.removeFirst()
            let isReading = form == "get" || form == "list"
            return ("config " + form, "local all" + (isReading ? " global show-origin show-scope name-only regexp" : ""), isReading)
        default:
            let leading = words.prefix { $0.hasPrefix("-") && $0 != "--" }
            if leading.contains(where: { ["--get", "--get-all", "--get-regexp", "--list", "-l"].contains($0) }) {
                return ("config", "local global show-origin show-scope name-only get get-all get-regexp list l", true)
            }
            // "edit", "rename-section" and whatever else there may be one day. A setting has a dot in its name.
            guard let key = words.first(where: { !$0.hasPrefix("-") }), key.contains(".") else { return nil }
            // Only a name: it wants to know the value.
            return ("config", "local add replace-all unset unset-all", true)
        }
    }

    private static let looking = "# oneline graph all branches? tags? remotes? decorate? no-decorate stat? shortstat numstat dirstat? summary name-only name-status p u patch s no-patch raw n= max-count= skip= since= after= until= before= author= committer= grep= i "
        + "regexp-ignore-case E extended-regexp F fixed-strings all-match invert-grep merges no-merges first-parent reverse format? pretty? abbrev-commit no-abbrev-commit abbrev? no-abbrev date= relative-date topo-order date-order left-right left-only "
        + "right-only cherry cherry-mark cherry-pick not follow simplify-by-decoration M? find-renames? C? find-copies? no-renames U? unified? w ignore-all-space b ignore-space-change ignore-space-at-eol ignore-blank-lines word-diff? color? no-color "
        + "diff-filter= S= G= L= pickaxe-all cached staged merge-base exit-code q quiet R text binary full-index c cc m no-walk? count parents boundary ancestry-path? W function-context relative? no-ext-diff no-notes z"

    static let reading: [String: String] = [
        "status": "s short b branch show-stash porcelain? long v verbose u? untracked-files? ignored? ignore-submodules? z null column? no-column ahead-behind no-ahead-behind renames no-renames M? find-renames?",
        "log": looking, "show": looking, "diff": looking, "rev-list": looking, "range-diff": looking, "diff-tree": looking, "whatchanged": looking, "reflog show": looking, "stash list": looking,
        "stash show": looking + " include-untracked only-untracked", "reflog list": "", "reflog exists": "",
        "shortlog": "s summary n numbered e email c committer group= all since= after= until= before= merges no-merges author=",
        "describe": "contains all tags long first-parent abbrev? no-abbrev exact-match candidates= match= exclude= always dirty? broken?",
        "blame": "w C? M? L= e show-email f show-name n show-number p porcelain line-porcelain b root c t l s ignore-rev= abbrev?",
        "grep": "# n line-number i ignore-case w word-regexp v invert-match E extended-regexp G basic-regexp F fixed-strings P perl-regexp e= l files-with-matches name-only L files-without-match c count o only-matching h H q quiet cached untracked "
            + "recurse-submodules all-match and or not max-depth= A= after-context= B= before-context= C= context= p show-function W function-context m= max-count= heading break column color? no-color z null a text I r recursive full-name",
        "ls-files": "c cached d deleted m modified o others i ignored s stage u unmerged k killed directory x= exclude= exclude-standard full-name error-unmatch z t v abbrev? deduplicate eol recurse-submodules",
        "ls-tree": "d r t l long z name-only name-status object-only full-name full-tree abbrev? format=",
        "ls-remote": "q quiet t tags b branches h heads refs get-url sort= exit-code symref",
        "for-each-ref": "count= sort= format= points-at= merged? no-merged? contains? no-contains? exclude= ignore-case omit-empty color?",
        "rev-parse": "verify q quiet short? abbrev-ref? symbolic symbolic-full-name all branches? tags? remotes? show-toplevel show-prefix git-dir absolute-git-dir git-common-dir is-inside-work-tree is-bare-repository",
        "merge-base": "a all octopus independent is-ancestor fork-point", "cherry": "v verbose abbrev?", "name-rev": "name-only tags refs= exclude= all always", "show-ref": "heads branches tags verify q quiet s? hash? d dereference abbrev? head",
        "count-objects": "v verbose H human-readable", "cat-file": "t s e p", "version": "", "bisect log": "", "submodule status": "cached recursive q quiet",
        "worktree list": "v verbose porcelain z", "remote": "v verbose", "remote show": "n", "remote get-url": "push all",
    ]

    private static let signing = " S? gpg-sign? no-gpg-sign"
    private static let merging = "n stat no-stat compact-summary log? no-log squash no-squash commit no-commit edit no-edit cleanup= ff ff-only no-ff verify-signatures no-verify-signatures s= strategy= X= strategy-option= v verbose q quiet "
        + "allow-unrelated-histories progress no-progress autostash no-autostash verify no-verify" + signing
    private static let replaying = "quit continue abort skip n no-commit commit e edit no-edit s signoff no-signoff m= mainline= X= strategy-option= strategy= cleanup= rerere-autoupdate no-rerere-autoupdate" + signing
    private static let going = "guess no-guess q quiet recurse-submodules? no-recurse-submodules progress no-progress m merge conflict= d detach t? track? no-track f force orphan= no-overwrite-ignore"

    static let changing: [String: String] = [
        "add": "n dry-run v verbose u update A all no-all ignore-removal no-ignore-removal N intent-to-add refresh renormalize sparse ignore-errors chmod=",
        "bisect bad": "", "bisect good": "", "bisect new": "", "bisect next": "", "bisect old": "", "bisect reset": "", "bisect skip": "", "bisect start": "first-parent no-checkout term-new= term-bad= term-old= term-good=",
        "branch": "v verbose q quiet t? track? no-track u= set-upstream-to= unset-upstream color? no-color r remotes contains? no-contains? merged? no-merged? points-at= abbrev? no-abbrev a all d delete D m move M c copy C l list show-current create-reflog "
            + "f force column? no-column sort= i ignore-case format= omit-empty",
        "checkout": "b= B= l overlay no-overlay 2 ours 3 theirs " + going,
        "cherry-pick": "x r ff allow-empty allow-empty-message keep-redundant-commits empty= " + replaying,
        "clean": "q quiet n dry-run f force d e= exclude=",
        "commit": "q quiet v verbose author= date= m~ message~ C= reuse-message= fixup= squash= reset-author trailer= s signoff no-edit cleanup= status no-status a all i include o only n no-verify verify dry-run short branch porcelain long z null amend "
            + "no-post-rewrite u? untracked-files? allow-empty allow-empty-message" + signing,
        "fetch": "v verbose q quiet all set-upstream a append atomic f force t tags n no-tags j= jobs= p prune no-prune P prune-tags no-prune-tags recurse-submodules? no-recurse-submodules dry-run progress no-progress unshallow 4 ipv4 6 ipv6",
        "gc": "q quiet auto",
        "merge": "e m~ message~ into-name= abort quit continue rerere-autoupdate no-rerere-autoupdate signoff no-signoff summary no-summary no-overwrite-ignore " + merging,
        "mv": "v verbose n dry-run f force k sparse",
        "pull": "r? rebase? no-rebase all a append f force t tags no-tags p prune no-prune j? jobs? unshallow set-upstream recurse-submodules? no-recurse-submodules signoff? no-signoff 4 ipv4 6 ipv6 " + merging,
        "push": "v verbose q quiet all branches d delete tags n dry-run porcelain f force force-with-lease? no-force-with-lease force-if-includes no-force-if-includes thin no-thin u set-upstream progress no-progress no-verify verify follow-tags no-follow-tags "
            + "atomic no-atomic 4 ipv4 6 ipv6",
        "rebase": "onto= keep-base no-verify verify q quiet v verbose n no-stat stat signoff no-signoff committer-date-is-author-date reset-author-date ignore-whitespace whitespace= f force-rebase no-ff ff continue skip abort quit apply m merge i interactive "
            + "rerere-autoupdate no-rerere-autoupdate empty= keep-empty no-keep-empty autosquash no-autosquash update-refs no-update-refs autostash no-autostash r? rebase-merges? no-rebase-merges fork-point no-fork-point s= strategy= X= strategy-option= root "
            + "reapply-cherry-picks no-reapply-cherry-picks" + signing,
        "remote add": "f fetch tags no-tags t= track= m= master=", "remote prune": "n dry-run", "remote remove": "", "remote rename": "progress no-progress", "remote rm": "", "remote set-head": "a auto d delete", "remote set-url": "push no-push",
        "remote update": "p prune no-prune",
        "reset": "q quiet no-refresh refresh mixed soft hard merge keep N intent-to-add recurse-submodules? no-recurse-submodules",
        "restore": "s= source= S staged W worktree ignore-unmerged overlay no-overlay q quiet recurse-submodules? no-recurse-submodules progress no-progress m merge conflict= 2 ours 3 theirs",
        "revert": "reference " + replaying,
        "rm": "n dry-run q quiet cached f force r ignore-unmatch sparse",
        "stash apply": "q quiet index", "stash branch": "", "stash clear": "", "stash drop": "q quiet", "stash pop": "q quiet index",
        "stash push": "k keep-index no-keep-index S staged q quiet u include-untracked no-include-untracked m~ message~", "stash save": "k keep-index no-keep-index S staged q quiet u include-untracked no-include-untracked",
        "submodule init": "", "submodule sync": "recursive", "submodule update": "init recursive remote merge rebase checkout N no-fetch j= jobs= recommend-shallow no-recommend-shallow progress q quiet",
        "switch": "c= create= C= force-create= discard-changes " + going,
        "tag": "l list n? d delete v verify a annotate m~ message~ trailer= s sign no-sign u= local-user= cleanup= f force column? no-column contains? no-contains? merged? no-merged? omit-empty sort= points-at? format= color? i ignore-case",
        "worktree add": "b= B= d detach checkout no-checkout lock reason= q quiet track no-track guess-remote no-guess-remote orphan relative-paths", "worktree lock": "reason=", "worktree prune": "n dry-run v verbose", "worktree remove": "", "worktree unlock": "",
    ]

    // MARK: gh

    private static func hub(_ words: inout ArraySlice<String>) -> (String, String, Bool)? {
        guard let group = words.popFirst(), let command = words.popFirst() else { return nil }
        return find(group + " " + command, hubReading, hubChanging)
    }

    private static let showing = "R= repo= json= q= jq= t= template= "
    static let hubReading: [String: String] = [
        "pr view": showing + "c comments", "pr list": showing + "app= a= assignee= A= author= B= base= d draft H= head= l= label= L= limit= S= search= s= state=", "pr status": showing + "c conflict-status",
        "pr checks": showing + "fail-fast i= interval= required watch", "pr diff": "R= repo= color= e= exclude= name-only patch",
        "issue view": showing + "c comments", "issue list": showing + "app= a= assignee= A= author= l= label= L= limit= mention= m= milestone= S= search= s= state= type=", "issue status": showing,
        "run list": showing + "a all b= branch= c= commit= created= e= event= L= limit= s= status= u= user= w= workflow=", "run view": showing + "a= attempt= exit-status j= job= log log-failed v verbose", "run watch": "R= repo= compact exit-status i= interval=",
        "repo view": "b= branch= json= q= jq= t= template=", "release view": showing, "release list": showing + "exclude-drafts exclude-pre-releases L= limit= O= order=",
        "workflow list": showing + "a all L= limit=", "workflow view": "R= repo= r= ref= y yaml",
    ]
    /// Always for this repo: with -R, or the address of a pull request, somebody else would get to read what's in it.
    static let hubChanging: [String: String] = [
        "pr create": "a= assignee= B= base= b~ body~ d draft dry-run f fill fill-first fill-verbose H= head= l= label= m= milestone= no-maintainer-edit p= project= r= reviewer= t~ title~",
        "pr merge": "auto disable-auto A= author-email= b~ body~ d delete-branch match-head-commit= m merge r rebase s squash t~ subject~", "pr close": "c~ comment~ d delete-branch", "pr reopen": "c~ comment~", "pr ready": "undo",
        "pr comment": "b~ body~ create-if-none edit-last", "pr review": "a approve b~ body~ c comment r request-changes", "pr checkout": "b= branch= detach f force recurse-submodules", "pr update-branch": "rebase", "pr revert": "b~ body~ d draft t~ title~",
        "pr edit": "add-assignee= add-label= add-project= add-reviewer= B= base= b~ body~ m= milestone= remove-assignee= remove-label= remove-milestone remove-project= remove-reviewer= t~ title~",
        "issue create": "a= assignee= b~ body~ l= label= m= milestone= p= project= t~ title~ type= parent= blocked-by= blocking=", "issue close": "c~ comment~ r= reason= duplicate-of=", "issue reopen": "c~ comment~",
        "issue comment": "b~ body~ create-if-none edit-last", "issue develop": "b= base= c checkout l list n= name=",
        "issue edit": "add-assignee= add-label= add-project= b~ body~ m= milestone= remove-assignee= remove-label= remove-milestone remove-project= t~ title~ type= parent=",
        "run rerun": "d debug failed j= job=", "run cancel": "force",
    ]
}
