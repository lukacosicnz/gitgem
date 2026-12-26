import AppKit
import GitgemModel

extension AppModel {
    /// Lets the user choose folders to look for repos in.
    func askForFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        let add = { (answer: NSApplication.ModalResponse) in
            guard answer == .OK else { return }
            self.addFolders(panel.urls.isEmpty ? [panel.url].compactMap { $0 } : panel.urls)
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil, !window.isSheet { panel.beginSheetModal(for: window, completionHandler: add) } else { panel.begin(completionHandler: add) }
    }

    /// False when none of them is a folder.
    @discardableResult
    func addFolders(_ urls: [URL]) -> Bool {
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.map(\.folderPath)
        guard !folders.isEmpty else { return false }
        let all = Self.folders(settings.folders, adding: folders)
        if all != settings.folders { settings.folders = all }
        return true
    }

    /// A folder inside another one would show its repos twice, so the outer one stands for both.
    static func folders(_ folders: [String], adding new: [String]) -> [String] {
        func contains(_ outer: String, _ inner: String) -> Bool { inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/") }
        return new.reduce(folders) { all, folder in all.contains { contains($0, folder) } ? all : all.filter { !contains(folder, $0) } + [folder] }
    }
}

private extension URL {
    /// Without the slash at the end.
    var folderPath: String {
        let path = standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
