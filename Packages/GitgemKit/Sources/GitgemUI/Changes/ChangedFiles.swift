import Foundation
import GitgemModel

/// The changed files of a working tree in the order they are listed: conflicts, then by folder, and last those that a commit leaves out.
struct ChangedFiles: Equatable {
    struct Folder: Identifiable, Equatable {
        /// Empty for files at the top.
        let path: String
        var files: [FileChange]
        var id: String { path + "/" }
    }
    private(set) var conflicts: [FileChange] = []
    private(set) var folders: [Folder] = []
    /// Too large for GitHub.
    private(set) var large: [FileChange] = []
    private(set) var secrets: [FileChange] = []
    var leftOut: [FileChange] { large + secrets }
    /// Without those. One that is in conflict is here: it has to be solved like any other.
    private(set) var usual: [FileChange] = []

    init(_ changes: ChangeSet = ChangeSet()) {
        var index: [String: Int] = [:]
        for file in changes.files {
            if file.isLeftOut, file.kind != .conflicted { if file.isSecret { secrets.append(file) } else { large.append(file) } } else {
                usual.append(file)
                if file.kind == .conflicted { conflicts.append(file) } else if let known = index[file.folder] { folders[known].files.append(file) } else {
                    index[file.folder] = folders.count
                    folders.append(Folder(path: file.folder, files: [file]))
                }
            }
        }
    }
    var isEmpty: Bool { usual.isEmpty && large.isEmpty && secrets.isEmpty }

    /// More files than this would bury the other folders.
    static let many = 60
    func isFolded(_ folder: Folder, _ choices: [String: Bool]) -> Bool { choices[folder.path] ?? (folder.files.count > Self.many && folders.count > 1) }

    enum Line: Identifiable, Equatable {
        case conflicts(Int)
        case folder(Folder, isFolded: Bool)
        case large(Int)
        case secrets(Int)
        /// `isLoose`: not below its folder, so it says where it is.
        case file(FileChange, isLoose: Bool)

        var id: String {
            switch self {
            case .conflicts: "/conflicts"
            case .folder(let folder, _): folder.id
            case .large: "/large"
            case .secrets: "/secrets"
            case .file(let file, _): file.path
            }
        }
        var file: FileChange? { if case .file(let file, _) = self { file } else { nil } }
    }
    func lines(_ choices: [String: Bool]) -> [Line] {
        var lines: [Line] = []
        lines.reserveCapacity(usual.count + large.count + secrets.count + folders.count + 3)
        if !conflicts.isEmpty { lines.append(.conflicts(conflicts.count)) }
        for file in conflicts { lines.append(.file(file, isLoose: true)) }
        for folder in folders {
            let isFolded = isFolded(folder, choices)
            lines.append(.folder(folder, isFolded: isFolded))
            if !isFolded { for file in folder.files { lines.append(.file(file, isLoose: false)) } }
        }
        if !large.isEmpty { lines.append(.large(large.count)) }
        for file in large { lines.append(.file(file, isLoose: true)) }
        if !secrets.isEmpty { lines.append(.secrets(secrets.count)) }
        for file in secrets { lines.append(.file(file, isLoose: true)) }
        return lines
    }
}

/// What is selected in a list of files. Works on the lines as they are shown, the way Finder's list does.
struct FileSelection: Equatable {
    private(set) var ids: Set<String> = []
    /// Where the keyboard is.
    private(set) var cursor: String?
    /// Where a range began.
    private var anchor: String?

    mutating func pick(_ id: String?) {
        ids = id.map { [$0] } ?? []
        cursor = id
        anchor = id
    }
    mutating func toggle(_ id: String) {
        if ids.remove(id) == nil { ids.insert(id) } else if ids.isEmpty { return pick(id) }
        cursor = ids.contains(id) ? id : ids.first
        anchor = cursor
    }
    mutating func extend(to id: String, in lines: [String]) {
        guard let start = lines.firstIndex(of: anchor ?? id), let end = lines.firstIndex(of: id) else { return pick(id) }
        ids = Set(lines[min(start, end)...max(start, end)])
        cursor = id
    }
    mutating func move(by step: Int, extending: Bool, in lines: [String]) {
        guard !lines.isEmpty else { return }
        guard let index = cursor.flatMap(lines.firstIndex) else { return pick(step > 0 ? lines.first : lines.last) }
        let next = lines[min(max(index + step, 0), lines.count - 1)]
        if extending { extend(to: next, in: lines) } else { pick(next) }
    }
    mutating func pickAll(_ all: [String]) {
        ids = Set(all)
        if cursor.map(ids.contains) != true { cursor = all.first }
        anchor = all.first
    }
}
