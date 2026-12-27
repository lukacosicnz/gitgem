import Foundation
import GitgemModel
import ProcessKit

/// Where the tools are and what they get to know. The app takes that from `Tools`. Tests bring their own, so that they can run side by side.
struct Surroundings: Sendable {
    /// Folders to look for the tools in. nil: those of `Tools`.
    var path: [String]?
    /// Goes on top of `Tools.environment`.
    var environment: [String: String] = [:]
    /// How much of the usual time a tool gets.
    var patience = 1.0

    var home: String { variable("HOME") ?? NSHomeDirectory() }

    func variable(_ name: String) -> String? {
        let value = environment[name] ?? Tools.environment[name]
        return value?.isEmpty == false ? value : nil
    }

    func find(_ tool: String) throws -> String {
        guard let path else { return try Tools.find(tool) }
        guard let found = path.map({ $0 + "/" + tool }).first(where: { candidate in
            var isDirectory: ObjCBool = false
            return FileManager.default.isExecutableFile(atPath: candidate) && FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory) && !isDirectory.boolValue
        }) else { throw CommandError.notFound(tool) }
        return found
    }
}

/// A path without links in it, which is what the system goes by.
func realPath(_ path: String) -> String { realpath(path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? path }
