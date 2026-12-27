import Foundation
import UniformTypeIdentifiers

/// What an app says about itself.
struct AppBundle {
    var id: String
    var path: String
    /// What the Finder calls it.
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var executable: String?
    var category: String?
    private var documents: [[String: Any]]

    init?(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"), let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], let id = info["CFBundleIdentifier"] as? String else { return nil }
        self.path = path
        self.id = id
        executable = (info["CFBundleExecutable"] as? String).flatMap { $0.isEmpty ? nil : path + "/Contents/MacOS/" + $0 }
        category = info["LSApplicationCategoryType"] as? String
        documents = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
    }

    /// Made from Visual Studio Code.
    var isCode: Bool { has("Contents/Resources/app/product.json") && has("Contents/Resources/app/bin") }
    /// Made from IntelliJ.
    var isJetBrains: Bool { has("Contents/Resources/product-info.json") }
    private func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + file) }

    /// For developers, and it says that it edits source code or folders. Viewers and browsers don't.
    var seemsToEditCode: Bool {
        category == "public.app-category.developer-tools" && documents.contains { document in
            guard document["CFBundleTypeRole"] as? String == "Editor" else { return false }
            return (document["LSItemContentTypes"] as? [String] ?? []).contains(where: Self.isCode) || !Self.extensions.isDisjoint(with: document["CFBundleTypeExtensions"] as? [String] ?? [])
        }
    }

    private static func isCode(_ type: String) -> Bool { ["public.folder", "public.directory", "public.plain-text", "public.text"].contains(type) || UTType(type)?.conforms(to: .sourceCode) == true }
    private static let extensions: Set<String> = ["c", "cpp", "go", "java", "js", "kt", "php", "py", "rb", "rs", "swift", "ts"]
}
