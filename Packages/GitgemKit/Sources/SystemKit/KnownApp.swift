import Foundation

/// An editor or terminal with a way of its own to be told what to open.
struct KnownApp: Sendable {
    var name: String
    /// Bundle identifiers, of older versions and variants too. Of these only the first that is installed is offered.
    var ids: [String]
    var ways: @Sendable (Opening) -> [Launch]

    init(_ name: String, _ ids: String..., ways: @escaping @Sendable (Opening) -> [Launch] = Ways.plain) {
        self.name = name
        self.ids = ids
        self.ways = ways
    }

    func matches(_ id: String) -> Bool { ids.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }

    /// In the order they are offered. Editors that aren't here come after them, and Xcode last.
    static let editors: [KnownApp] = [
        KnownApp("Zed", "dev.zed.Zed", ways: Ways.zed),
        KnownApp("Zed Preview", "dev.zed.Zed-Preview", ways: Ways.zed),
        KnownApp("Cursor", "com.todesktop.230313mzl4w4u92", ways: Ways.cursor),
        KnownApp("VS Code", "com.microsoft.VSCode", ways: Ways.code),
        KnownApp("VS Code Insiders", "com.microsoft.VSCodeInsiders", ways: Ways.code),
        KnownApp("VSCodium", "com.vscodium", "com.visualstudio.code.oss", ways: Ways.code),
        KnownApp("Windsurf", "com.exafunction.windsurf", ways: Ways.code),
        KnownApp("Windsurf Next", "com.exafunction.windsurfNext", ways: Ways.code),
        KnownApp("Kiro", "dev.kiro.desktop", ways: Ways.code),
        KnownApp("Trae", "com.trae.app", "cn.trae.app", ways: Ways.code),
        KnownApp("Antigravity", "com.google.antigravity-ide", "com.google.antigravity", ways: Ways.code),
        KnownApp("Sublime Text", "com.sublimetext.4", "com.sublimetext.3", "com.sublimetext.2", ways: Ways.sublime),
        KnownApp("T3 Code", "com.t3tools.t3code", ways: Ways.t3),
        KnownApp("Nova", "com.panic.Nova", ways: Ways.nova),
        KnownApp("BBEdit", "com.barebones.bbedit", ways: Ways.bbedit),
        KnownApp("TextMate", "com.macromates.TextMate", "com.macromates.TextMate.preview", ways: Ways.textMate),
        KnownApp("CotEditor", "com.coteditor.CotEditor", ways: Ways.cotEditor),
        KnownApp("IntelliJ IDEA", "com.jetbrains.intellij", ways: Ways.jetBrains),
        KnownApp("IntelliJ IDEA CE", "com.jetbrains.intellij.ce", ways: Ways.jetBrains),
        KnownApp("WebStorm", "com.jetbrains.WebStorm", ways: Ways.jetBrains),
        KnownApp("PyCharm", "com.jetbrains.pycharm", ways: Ways.jetBrains),
        KnownApp("PyCharm CE", "com.jetbrains.pycharm.ce", ways: Ways.jetBrains),
        KnownApp("GoLand", "com.jetbrains.goland", ways: Ways.jetBrains),
        KnownApp("RustRover", "com.jetbrains.rustrover", ways: Ways.jetBrains),
        KnownApp("PhpStorm", "com.jetbrains.PhpStorm", ways: Ways.jetBrains),
        KnownApp("RubyMine", "com.jetbrains.rubymine", ways: Ways.jetBrains),
        KnownApp("CLion", "com.jetbrains.CLion", ways: Ways.jetBrains),
        KnownApp("Rider", "com.jetbrains.rider", ways: Ways.jetBrains),
        KnownApp("DataGrip", "com.jetbrains.datagrip", ways: Ways.jetBrains),
        KnownApp("Android Studio", "com.google.android.studio", ways: Ways.jetBrains),
        KnownApp("Fleet", "Fleet.app", "com.jetbrains.fleet"),
        KnownApp("MacVim", "org.vim.MacVim", ways: Ways.macVim),
        KnownApp("Neovide", "com.neovide.neovide", ways: Ways.neovide),
        KnownApp("VimR", "com.qvacua.VimR"),
        KnownApp("Emacs", "org.gnu.Emacs", ways: Ways.emacs),
        KnownApp("Pulsar", "dev.pulsar-edit.pulsar"),
        KnownApp("Lapce", "io.lapce"),
        KnownApp("Lite XL", "com.lite-xl"),
        KnownApp("CodeRunner", "com.krill.CodeRunner"),
        KnownApp("RStudio", "com.rstudio.desktop", "org.rstudio.RStudio"),
    ]
    static let xcode = KnownApp("Xcode", "com.apple.dt.Xcode", ways: Ways.xcode)

    static let terminals: [KnownApp] = [
        KnownApp("Terminal", "com.apple.Terminal"),
        KnownApp("iTerm2", "com.googlecode.iterm2"),
        KnownApp("Ghostty", "com.mitchellh.ghostty", ways: Ways.ghostty),
        KnownApp("Warp", "dev.warp.Warp-Stable", "dev.warp.Warp-Preview", "dev.warp.Warp-Beta"),
        KnownApp("WezTerm", "com.github.wez.wezterm", ways: Ways.wezTerm),
        KnownApp("kitty", "net.kovidgoyal.kitty", ways: Ways.kitty),
        KnownApp("Alacritty", "org.alacritty", "io.alacritty", ways: Ways.alacritty),
        KnownApp("Hyper", "co.zeit.hyper"),
        KnownApp("Tabby", "org.tabby", ways: Ways.tabby),
    ]
}
