import Foundation

public enum CLIKind: String, CaseIterable, Hashable, Codable, Sendable {
    case codex, claude, antigravity, cursor, opencode

    /// Those that stand in for each other, best first. The others are only used when the user has chosen them.
    public static let usual: [CLIKind] = [.codex, .claude, .antigravity]

    /// "Claude Code"
    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        }
    }
    /// "Claude": who did it.
    public var agent: String { self == .claude ? "Claude" : title }
    public var command: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .antigravity: "agy"
        case .cursor: "cursor-agent"
        case .opencode: "opencode"
        }
    }
}

/// One of the user's AI command line tools, and what it said about itself.
public struct CLI: Identifiable, Hashable, Codable, Sendable {
    public var id: CLIKind { kind }
    public var kind: CLIKind
    public var version: String?
    public var state: State
    /// As the tool lists them, in its order. Kept from last time until it has answered again.
    public var models: [AIModel]
    public var isLoading: Bool
    /// It was asked something, and `state` is what came back instead of an answer. Until then nobody asks it again, unless the user wants that.
    /// `distantFuture`: it won't get better by itself.
    public var restsUntil: Date?

    public init(kind: CLIKind, version: String? = nil, state: State = .missing, models: [AIModel] = [], isLoading: Bool = false, restsUntil: Date? = nil) {
        self.kind = kind
        self.version = version
        self.state = state
        self.models = models
        self.isLoading = isLoading
        self.restsUntil = restsUntil
    }
    public var works: Bool { state == .ready }
    /// Why it can't be used, in a few words.
    public var problem: String? {
        switch state {
        case .ready: nil
        case .missing: "Not installed"
        case .signedOut: "Not signed in"
        case .failed(let reason): reason.isEmpty ? "Doesn’t answer" : reason
        }
    }
    public enum State: Hashable, Codable, Sendable {
        case missing
        case ready
        /// Installed, but it needs the user to sign in first.
        case signedOut
        case failed(String)
    }
}

public struct AIModel: Identifiable, Hashable, Codable, Sendable {
    /// What the tool takes after `--model`.
    public var id: String
    /// "Opus"
    public var name: String
    /// "Opus 5.5 · For complex work and everyday tasks"
    public var detail: String
    /// Levels of reasoning effort it supports, from low to high and no further. Empty: it has none to choose from.
    public private(set) var efforts: [String]
    /// The one it uses unless told otherwise. nil: it doesn't say.
    public private(set) var defaultEffort: String?
    /// The one the tool uses unless told otherwise.
    public var isDefault: Bool
    /// The tool itself only shows it among older ones.
    public var isOlder: Bool

    /// `efforts`: as the tool lists them, from the lowest to the highest.
    public init(id: String, name: String, detail: String = "", efforts: [String] = [], defaultEffort: String? = nil, isDefault: Bool = false, isOlder: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.efforts = Self.upToHigh(efforts)
        // One that goes further may do so by itself, whether it says so or not.
        let isKnown = defaultEffort.map(self.efforts.contains) ?? (self.efforts.count == efforts.count)
        self.defaultEffort = isKnown ? defaultEffort : self.efforts.last
        self.isDefault = isDefault
        self.isOlder = isOlder
    }

    // Lists that an older version kept don't say which models are older.
    public init(from decoder: any Decoder) throws {
        let all = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try all.decode(String.self, forKey: .id), name: try all.decode(String.self, forKey: .name), detail: try all.decode(String.self, forKey: .detail), efforts: try all.decode([String].self, forKey: .efforts),
                  defaultEffort: try all.decodeIfPresent(String.self, forKey: .defaultEffort), isDefault: try all.decode(Bool.self, forKey: .isDefault), isOlder: try all.decodeIfPresent(Bool.self, forKey: .isOlder) ?? false)
    }
}

extension AIModel {
    /// Efforts above High take far too long for what they are needed for here. What they are called differs, but they come after it.
    private static let aboveHigh: Set = ["xhigh", "max", "ultra", "persistent"]
    private static func upToHigh(_ efforts: [String]) -> [String] {
        Array(efforts.prefix(efforts.firstIndex(of: "high").map { $0 + 1 } ?? efforts.firstIndex(where: aboveHigh.contains) ?? efforts.count))
    }
    /// For an effort of a model that isn't known.
    public static func atMostHigh(_ effort: String) -> String { aboveHigh.contains(effort) ? "high" : effort }

    /// The wanted effort, or its default if it doesn't offer that.
    public func effort(_ wanted: String?) -> String? { wanted.flatMap { efforts.contains($0) ? $0 : nil } ?? defaultEffort }
}

extension CLI {
    /// What it is really asked for. Left to itself it might take more effort than it is offered with.
    public func settled(_ choice: AIChoice) -> AIChoice {
        let usual = models.first(where: \.isDefault)
        let model = choice.model.map { id in models.first { $0.id == id } } ?? usual
        // Cursor's own model may be one that isn't offered, because there the effort is part of the model.
        return AIChoice(cli: choice.cli, model: choice.model ?? (kind == .cursor ? usual?.id : nil), effort: model.map { $0.effort(choice.effort) } ?? choice.effort.map(AIModel.atMostHigh))
    }
}

/// Which tool to use, and how. nil means that the default is used.
public struct AIChoice: Hashable, Codable, Sendable {
    public var cli: CLIKind
    public var model: String?
    public var effort: String?
    public init(cli: CLIKind, model: String? = nil, effort: String? = nil) {
        self.cli = cli
        self.model = model
        self.effort = effort
    }
}

extension AIChoice {
    /// For what shouldn't take longer than the commit it is for. A tool that offers nothing quick decides by itself.
    public static func quick(_ cli: CLI) -> AIChoice {
        let quick: Set = ["haiku", "luna", "mini", "flash", "lite", "helium"]
        // Whole words only: there's a "mini" in Gemini.
        let model = cli.models.first { !quick.isDisjoint(with: ($0.id + " " + $0.name).lowercased().split { !$0.isLetter }.map(String.init)) }
        return AIChoice(cli: cli.kind, model: model?.id, effort: model?.efforts.first)
    }
}

/// What the user asked for, and the commands the AI wants to run for it. Nothing runs before the user says so.
public struct Ask: Hashable, Sendable {
    public var prompt: String
    public var choice: AIChoice
    public var phase: Phase
    public var steps: [Step]
    /// What the AI says to that. It may have `code` and **bold** in it.
    public var answer: String?
    /// What went wrong.
    public var note: String?
    /// What the AI is doing right now: "reading README.md".
    public var brief: String?
    /// Who has the question now, because the chosen one gave no answer.
    public var standIn: CLIKind?
    /// The state before it ran is still known.
    public var canUndo: Bool

    public init(prompt: String = "", choice: AIChoice, phase: Phase = .idle, steps: [Step] = [], answer: String? = nil, note: String? = nil, standIn: CLIKind? = nil, canUndo: Bool = false) {
        self.prompt = prompt
        self.choice = choice
        self.phase = phase
        self.steps = steps
        self.answer = answer
        self.note = note
        self.standIn = standIn
        self.canUndo = canUndo
    }
    public enum Phase: Hashable, Sendable {
        /// Nothing goes on. There may be an answer.
        case idle
        /// The AI is working on it. The steps that run meanwhile only show it something.
        case thinking
        /// The plan waits for the user.
        case ready
        case running
        /// All steps ran.
        case done
        /// A step failed, or the user stopped it. The rest didn't run.
        case stopped
    }
    public struct Step: Identifiable, Hashable, Sendable {
        public var id: Int
        /// Exactly what runs: "git switch -c feat/v3-prices".
        public var command: String
        public var state: State
        public init(id: Int, command: String, state: State = .waiting) {
            self.id = id
            self.command = command
            self.state = state
        }
        public enum State: Hashable, Sendable { case waiting, running, done, failed(String) }
        public var hasFailed: Bool { if case .failed = state { true } else { false } }
    }
}

/// Conflicts of one branch, on their way to being solved.
public struct Resolution: Hashable, Sendable {
    public var conflicts: [Conflict]
    public var phase: Phase
    /// Who suggested the answers: "Claude".
    public var by: String?
    /// The commits it was made for. When either moves on, it starts over.
    public var trunkTip: String
    public var branchTip: String
    /// What was changed after that, so that all of it works together.
    public var fixes: [Fix]
    /// What still can't be right. nil: nobody has looked at all of it together.
    public var flaws: [Flaw]?

    public init(conflicts: [Conflict], phase: Phase = .open, by: String? = nil, trunkTip: String = "", branchTip: String = "", fixes: [Fix] = [], flaws: [Flaw]? = nil) {
        self.fixes = fixes
        self.flaws = flaws
        self.conflicts = conflicts
        self.phase = phase
        self.by = by
        self.trunkTip = trunkTip
        self.branchTip = branchTip
    }
    public enum Phase: Hashable, Sendable {
        case open
        /// The AI is at it.
        case resolving
        case failed(String)
    }
    public var counts: [String: Int] { Dictionary(conflicts.map { ($0.path, 1) }, uniquingKeysWith: +) }
    /// How many the AI has solved, and how many it could.
    public var solved: Int { conflicts.count { $0.answer != nil } }
    /// Those that nobody has decided yet.
    public var open: Int { conflicts.count { $0.pick == nil } }
    /// Where only one of the sides can be right, and the user hasn't chosen one.
    public var doubtful: Int { conflicts.count { $0.isDoubtful } }
    /// Every conflict has a pick: it can be merged.
    public var isComplete: Bool { !conflicts.isEmpty && conflicts.allSatisfy { $0.pick != nil } }
}

public struct BranchKey: Hashable, Codable, Sendable {
    public var repo: RepoID
    public var branch: String
    public init(_ repo: RepoID, _ branch: String) {
        self.repo = repo
        self.branch = branch
    }
}
