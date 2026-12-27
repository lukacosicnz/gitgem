import Foundation
import GitgemModel

/// Where a repo is published and who works on it, as its settings say.
struct RemoteList: Sendable {
    var remotes: [Remote] = []
    var user: Repo.User?
    /// The remote that each branch follows.
    private var followed: [String: String] = [:]

    init() {}

    /// Reads `git config --list -z`.
    init(_ data: Data) {
        var urls: [(name: String, url: String)] = [], shortcuts: [(short: String, long: String)] = []
        var name = "", email = ""
        for entry in data.texts() {
            // The key's middle part can be anything, dots included.
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false), value = parts.count > 1 ? String(parts[1]) : ""
            // What comes later is closer to this repo.
            if parts.first == "user.name" { name = value }
            if parts.first == "user.email" { email = value }
            guard let key = parts.first, let first = key.firstIndex(of: "."), let last = key.lastIndex(of: "."), first < last else { continue }
            let name = String(key[key.index(after: first)..<last])
            switch (key[..<first], key[key.index(after: last)...]) {
            case ("remote", "url") where !urls.contains { $0.name == name }: urls.append((name, value))
            case ("url", "insteadof") where !value.isEmpty: shortcuts.append((value, name))
            case ("branch", "remote"): followed[name] = value
            default: break
            }
        }
        if !name.isEmpty || !email.isEmpty { user = Repo.User(name: name, email: email) }
        remotes = urls.map { name, url in
            let shortcut = shortcuts.filter { url.hasPrefix($0.short) }.max { $0.short.count < $1.short.count }
            let url = Self.withoutPassword(shortcut.map { $0.long + url.dropFirst($0.short.count) } ?? url)
            return Remote(name: name, url: url, slug: Self.slug(url))
        }
    }

    /// The one this repo lives on: "origin", or else the one its trunk follows, or any branch.
    var home: Remote? { remotes.first { $0.name == "origin" } ?? remotes.first { [followed["main"], followed["master"]].contains($0.name) } ?? remotes.first { isFollowed($0) } ?? remotes.first }
    func isFollowed(_ remote: Remote) -> Bool { followed.values.contains(remote.name) }

    /// Some tools put a token into the address.
    static func withoutPassword(_ url: String) -> String {
        guard let scheme = url.range(of: "://"), ["http", "https"].contains(url[..<scheme.lowerBound].lowercased()),
              let at = url[scheme.upperBound...].prefix(while: { $0 != "/" }).lastIndex(of: "@") else { return url }
        return String(url[..<scheme.upperBound] + url[url.index(after: at)...])
    }

    /// "owner/name" for "https://github.com/owner/name.git" and "git@github.com:owner/name".
    static func slug(_ url: String) -> String? {
        var rest = withoutPassword(url)[...]
        let host: String, path: Substring
        if let scheme = rest.range(of: "://") {
            guard rest[..<scheme.lowerBound].lowercased() != "file" else { return nil }
            rest = rest[scheme.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var authority = rest[..<slash]
            if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
            if let colon = authority.firstIndex(of: ":") {
                guard Int(authority[authority.index(after: colon)...]) != nil else { return nil }
                host = authority[..<colon].lowercased()
            } else {
                host = authority.lowercased()
            }
            path = rest[rest.index(after: slash)...]
        } else {
            // SCP-style remote URLs require ":" before any "/"; otherwise it is a local path.
            guard let end = rest.firstIndex(of: ":"), !rest[..<end].contains("/") else { return nil }
            let authority = rest[..<end]
            if let at = authority.lastIndex(of: "@") {
                guard at > authority.startIndex else { return nil }
                host = authority[authority.index(after: at)...].lowercased()
            } else {
                host = authority.lowercased()
            }
            path = rest[rest.index(after: end)...]
        }
        // People with two accounts give the host another name for each: "github.com-work".
        guard ["github.com", "www.github.com", "ssh.github.com"].contains(host) || host.hasPrefix("github.com-") else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        let repo = parts[1].hasSuffix(".git") ? parts[1].dropLast(4) : parts[1]
        guard !repo.isEmpty else { return nil }
        return "\(parts[0])/\(repo)"
    }
}

extension GitClient {
    func remotes(in folder: String) async throws -> RemoteList { RemoteList(try await read(["config", "--list", "-z"], in: folder).stdout) }
}
