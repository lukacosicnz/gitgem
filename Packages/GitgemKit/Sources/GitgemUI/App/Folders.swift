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
        engine?.add(folders)
        return true
    }
}

private extension URL {
    /// Without the slash at the end.
    var folderPath: String {
        let path = standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
