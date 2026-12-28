import Foundation

public struct Settings: Hashable, Codable, Sendable {
    /// Folders to look for repos in.
    public var folders: [String] = []
    /// Bundle identifiers. nil: the first one found.
    public var editor: String?
    public var terminal: String?
    /// While this one doesn't work, `AppModel.ai` is another.
    public var ai: CLIKind = .codex
    /// Model and effort for each tool, so that switching back and forth doesn't lose them.
    public var choices: [CLIKind: AIChoice] = [:]
    /// The same for commit messages. They should be quick, so they have their own.
    public var messageChoices: [CLIKind: AIChoice] = [:]
    /// Whether the commands an AI comes up with run by themselves. Otherwise the user looks at them first.
    public var runsPlans = true
    public var commitButton = CommitButton.commitAndPush
    public var message = MessageSource.ai
    /// How long an action waits before it happens. 0: not at all.
    public var undoSeconds = 3
    /// 0: only when asked.
    public var fetchMinutes = 5
    public var appearance = Appearance.system
    public var appIcon = AppIcon.bundled
    public var neverCommit = Settings.usualSecrets
    public var rules: [RepoID: RepoRule] = [:]
    public var diffMode = DiffMode.unified
    public var fullDiffMode = DiffMode.split
    /// Up to when the user has seen what agents did.
    public var seen = Date.distantPast

    public init() {}

    public static let usualSecrets = [".env*", "*.pem", "*.key", "*.p12", "credentials*"]
    public enum CommitButton: String, CaseIterable, Hashable, Codable, Sendable { case commitAndPush, commit, newBranch }
    public enum MessageSource: String, CaseIterable, Hashable, Codable, Sendable { case ai, files, last, blank }
    public enum Appearance: String, CaseIterable, Hashable, Codable, Sendable { case system, light, dark }

    /// What to use for plans and conflicts.
    public func choice(of kind: CLIKind) -> AIChoice { choices[kind] ?? AIChoice(cli: kind) }

    /// Whether a folder is one of `folders`, or somewhere in one of them.
    public func hasFolder(_ path: String) -> Bool {
        let clean = Self.clean(path)
        guard !clean.isEmpty else { return false }
        return folders.contains { Self.contains($0, clean) }
    }
    /// A folder inside another one would show its repos twice, so the outer one stands for both.
    public mutating func add(_ folder: String) {
        let clean = Self.clean(folder)
        guard !clean.isEmpty, !hasFolder(clean) else { return }
        folders = folders.filter { !Self.contains(clean, $0) } + [clean]
    }
    private static func clean(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? clean(String(path.dropLast())) : path }
    private static func contains(_ outer: String, _ inner: String) -> Bool {
        let outer = clean(outer), inner = clean(inner)
        guard !outer.isEmpty, !inner.isEmpty else { return false }
        return inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/")
    }

    public func rule(for repo: RepoID) -> RepoRule { rules[repo] ?? RepoRule() }
    public func allowsTrunk(_ repo: Repo) -> Bool { rule(for: repo.id).allowsTrunk ?? repo.usuallyWorksOnTrunk }

    // Settings written by an older version lack what came later. Each missing or unreadable one keeps its default.
    public init(from decoder: any Decoder) throws {
        let all = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<Settings, Value>) { if let value = try? all.decode(Value.self, forKey: key) { self[keyPath: path] = value } }
        read(.folders, \.folders)
        read(.editor, \.editor)
        read(.terminal, \.terminal)
        read(.ai, \.ai)
        read(.choices, \.choices)
        read(.messageChoices, \.messageChoices)
        read(.runsPlans, \.runsPlans)
        read(.commitButton, \.commitButton)
        read(.message, \.message)
        read(.undoSeconds, \.undoSeconds)
        read(.fetchMinutes, \.fetchMinutes)
        read(.appearance, \.appearance)
        read(.appIcon, \.appIcon)
        read(.neverCommit, \.neverCommit)
        read(.rules, \.rules)
        read(.diffMode, \.diffMode)
        read(.fullDiffMode, \.fullDiffMode)
        read(.seen, \.seen)
    }
}

public enum AppIcon: String, CaseIterable, Codable, Sendable {
    case strata, slip, fluorite, phosphor, prism, pickup, vein, needle, socket, section

    /// The artwork in App/AppIcon.icon.
    public static let bundled = AppIcon.vein
}

public enum DiffMode: String, Hashable, Codable, Sendable { case unified, split }

/// What the user decided about one repo.
public struct RepoRule: Hashable, Codable, Sendable {
    /// Whether agents may commit on the trunk. nil: `Repo.usuallyWorksOnTrunk`.
    public var allowsTrunk: Bool?
    /// Branches from the trunk to production. nil: found by their names. Empty: none.
    public var stages: [String]?
    /// Repos that are promoted together with this one.
    public var mates: [RepoID]
    public var isHidden: Bool
    public init(allowsTrunk: Bool? = nil, stages: [String]? = nil, mates: [RepoID] = [], isHidden: Bool = false) {
        self.allowsTrunk = allowsTrunk
        self.stages = stages
        self.mates = mates
        self.isHidden = isHidden
    }
}

/// An app that can open files or folders.
public struct InstalledApp: Identifiable, Hashable, Codable, Sendable {
    /// Its bundle identifier.
    public var id: String
    public var name: String
    public var path: String
    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }
}
