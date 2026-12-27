import Foundation

/// A script that runs a command in a terminal's window and leaves it open afterwards.
struct Script {
    var command: String
    var folder: String

    /// The command gets what it would get if the user had typed it: everything from the shell's profile, aliases too.
    /// Without the trap, the shell would go away with a command that is interrupted.
    var text: String {
        let steps = "trap : INT\n\(command)\ntrap - INT\nexec \"$SHELL\" -l -i"
        return """
        #!/bin/sh
        rm -f -- "$0"
        cd -- \(Self.quoted(folder)) || exit
        export SHELL="${SHELL:-/bin/zsh}"
        case "${SHELL##*/}" in
        fish)
            trap : INT
            "$SHELL" -l -i -c \(Self.quoted(command))
            trap - INT
            exec "$SHELL" -l -i
            ;;
        csh|tcsh)
            trap : INT
            "$SHELL" -c \(Self.quoted(command))
            trap - INT
            exec "$SHELL" -l
            ;;
        *)
            exec "$SHELL" -l -i -c \(Self.quoted(steps))
            ;;
        esac

        """
    }

    /// In single quotes nothing has a meaning, except for another one.
    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// Puts it into a temporary folder. The terminal shows the file's name, so it starts like the command.
    func write(in place: String = NSTemporaryDirectory()) throws -> String {
        let word = command.split(separator: " ").first.map { ($0 as Substring).filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } } ?? ""
        let path = (place as NSString).appendingPathComponent("\(word.isEmpty ? "command" : String(word.prefix(20)))-\(UUID().uuidString.prefix(8)).command")
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else { throw CocoaError(.fileWriteUnknown) }
        return path
    }
}
