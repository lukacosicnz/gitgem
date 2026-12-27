import Foundation

/// Where command line tools are, and what they get to know about their surroundings.
///
/// An app opened from the Dock doesn't get the PATH from the user's shell profile. So the shell is asked once, and
/// the usual places are added in case it doesn't answer.
public enum Tools {
    private static let state = State()

    /// Asks the login shell for its PATH. Call it once at launch, before anything is run.
    public static func prepare() async { await state.prepare() }

    /// Tests put their own tools and home folder here.
    public static func override(path: [String]? = nil, environment: [String: String] = [:]) { state.override(path: path, environment: environment) }

    public static var path: [String] { state.path }
    public static var environment: [String: String] { state.environment }
    public static var home: String { state.home }

    /// The tool's full path. Throws `CommandError.notFound`.
    public static func find(_ tool: String) throws -> String {
        if tool.contains("/") {
            guard isExecutable(tool) else { throw CommandError.notFound((tool as NSString).lastPathComponent) }
            return tool
        }
        // Looked up each time a command runs, and it's always the same few.
        if let last = state.place(of: tool), isExecutable(last) { return last }
        for directory in path {
            let candidate = directory + "/" + tool
            if isExecutable(candidate) {
                state.remember(candidate, for: tool)
                return candidate
            }
        }
        throw CommandError.notFound(tool)
    }

    private static func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.isExecutableFile(atPath: path) && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    public static func has(_ tool: String) -> Bool { (try? find(tool)) != nil }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private let processEnvironment: @Sendable () -> [String: String]
        private var shellPath: [String] = []
        private var overridden: [String]?
        private var extra: [String: String] = [:]
        // Both stay the same until one of the above changes.
        private var places: [String: String] = [:]
        private var all: [String: String]?

        init(processEnvironment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }) {
            self.processEnvironment = processEnvironment
        }

        var path: [String] { lock.withLock { paths() } }
        var home: String { lock.withLock { homeDirectory() } }
        func place(of tool: String) -> String? { lock.withLock { places[tool] } }
        func remember(_ place: String, for tool: String) { lock.withLock { places[tool] = place } }

        private func homeDirectory() -> String {
            let value = extra["HOME"] ?? processEnvironment()["HOME"]
            return value?.isEmpty == false ? value! : NSHomeDirectory()
        }

        private func paths() -> [String] {
            if let overridden { return overridden }
            var home = homeDirectory()
            while home.count > 1, home.hasSuffix("/") { home.removeLast() }
            let prefix = home == "/" ? "" : home
            let own = (processEnvironment()["PATH"] ?? "").split(separator: ":").map(String.init)
            let usual = [prefix + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", prefix + "/.bun/bin", prefix + "/.cargo/bin", prefix + "/.opencode/bin", prefix + "/.claude/local", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            var seen = Set<String>()
            return (shellPath + own + usual).filter { !$0.isEmpty && seen.insert($0).inserted }
        }

        var environment: [String: String] {
            lock.withLock {
                if let all { return all }
                var all = processEnvironment()
                // Set when this app itself was started by such a tool. It would change what they do.
                let kept: Set = ["CLAUDE_CONFIG_DIR", "CODEX_HOME"]
                for key in all.keys where !kept.contains(key) && ["GIT_", "CLAUDE", "CODEX_", "OPENCODE"].contains(where: key.hasPrefix) { all[key] = nil }
                all["PATH"] = paths().joined(separator: ":")
                all.merge(extra) { $1 }
                self.all = all
                return all
            }
        }

        func override(path: [String]?, environment: [String: String]) {
            lock.withLock {
                overridden = path
                extra = environment
                (places, all) = ([:], nil)
            }
        }

        func prepare() async {
            guard lock.withLock({ overridden == nil && shellPath.isEmpty }) else { return }
            let (shell, home, env) = lock.withLock {
                let rawShell = extra["SHELL"] ?? processEnvironment()["SHELL"]
                var env = extra
                let home = homeDirectory()
                if env["HOME"]?.isEmpty != false { env["HOME"] = home }
                return (rawShell?.isEmpty == false ? rawShell! : "/bin/zsh", home, env)
            }
            var isDirectory: ObjCBool = false
            let directory = FileManager.default.fileExists(atPath: home, isDirectory: &isDirectory) && isDirectory.boolValue ? home : NSHomeDirectory()
            // Profiles may print things of their own, hence the markers.
            let name = (shell as NSString).lastPathComponent
            let ask: Command = switch name {
            case "csh", "tcsh":
                // csh/tcsh reject `-l` alongside other options; reading commands from stdin loads both rc and `.login`.
                Command(shell, ["-l"], in: directory, environment: env, input: Data("/usr/bin/printf '\\n<<gitgem:%s>>\\n' \"$PATH\"\nexit\n".utf8), timeout: .seconds(6))
            case "fish":
                Command(shell, ["-l", "-i", "-c", "printf '\\n<<gitgem:%s>>\\n' (string join : $PATH)"], in: directory, environment: env, timeout: .seconds(6))
            default:
                Command(shell, ["-l", "-i", "-c", "printf '\\n<<gitgem:%s>>\\n' \"$PATH\""], in: directory, environment: env, timeout: .seconds(6))
            }
            guard let text = try? await ask.run().text, let start = text.range(of: "<<gitgem:"), let end = text.range(of: ">>", range: start.upperBound..<text.endIndex) else { return }
            let found = text[start.upperBound..<end.lowerBound].split(separator: ":").map(String.init)
            lock.withLock {
                shellPath = found
                (places, all) = ([:], nil)
            }
        }
    }
}
