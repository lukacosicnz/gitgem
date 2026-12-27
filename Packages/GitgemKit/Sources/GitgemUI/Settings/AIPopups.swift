import Foundation
import GitgemDesign
import GitgemModel
import SwiftUI

/// The tool that does the thinking, its model and effort. When none works, what is the matter with it.
struct AIPopups: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cli = model.cli(model.ai)
        PopupButton(cli.kind.title, label: "AI", menu: menu)
        if let problem = cli.problem {
            IconView(.warning, size: 12).foregroundStyle(Palette.attention).accessibilityHidden(true)
            Text(problem).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.tail).help(problem)
            if cli.state == .signedOut { PushButton("Sign In…") { signIn(cli.kind) } }
        } else {
            ModelPopups(choice: Binding { model.choice } set: { model.settings.choices[$0.cli] = $0 })
        }
        if cli.isLoading { Spinner() }
    }

    private func menu() -> [MenuEntry] {
        let signedOut = model.clis.filter { $0.state == .signedOut }
        return Menus(model).tools(all: true) { model.settings.ai = $0 } + signedOut.map { cli in MenuEntry("Sign In to \(cli.kind.title)…", isOn: false) { signIn(cli.kind) } }
    }
    private func signIn(_ kind: CLIKind) { model.engine?.openTerminal(in: CheckoutID(NSHomeDirectory()), running: kind.login) }
}

private extension CLIKind {
    /// Signs in from a terminal.
    var login: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        // It has no command for that. It asks as soon as it runs.
        case .antigravity: "agy"
        case .cursor: "cursor-agent login"
        case .opencode: "opencode auth login"
        }
    }
}

/// The models a tool offers, and how hard the chosen one can think.
struct ModelPopups: View {
    @Environment(AppModel.self) private var model
    /// What VoiceOver calls the two.
    var labels = (model: "Model", effort: "Effort")
    @Binding var choice: AIChoice

    var body: some View {
        let menu = ModelMenu(models: model.cli(choice.cli).models, choice: choice)
        if !menu.models.isEmpty || choice.model != nil {
            // Some names are long. The other controls of the row keep their size.
            PopupButton(menu.title, label: labels.model) { menu.entries { choice = $0 } }.truncationMode(.middle).layoutPriority(-1).help(menu.detail)
            if menu.isGone { IconView(.warning, size: 12).foregroundStyle(Palette.attention).help("\(choice.cli.title) doesn’t offer this anymore").accessibilityElement().accessibilityLabel("Not offered anymore") }
        }
        if !menu.efforts.isEmpty { PopupButton(menu.effortTitle, label: labels.effort) { menu.effortEntries { choice = $0 } } }
    }
}

/// What the popups for model and effort say.
struct ModelMenu {
    let models: [AIModel]
    let choice: AIChoice

    /// Some tools list what they use by themselves as a model of its own. That's the same as choosing nothing.
    private var ownDefault: AIModel? { models.first { $0.isDefault && $0.id == "default" } }
    private var usual: AIModel? { models.first(where: \.isDefault) }
    private var isDefault: Bool { choice.model == nil || choice.model == ownDefault?.id }
    private var chosen: AIModel? { choice.model.map { id in models.first { $0.id == id } } ?? usual }

    /// The tool has been asked, and the chosen model isn't among its answers.
    var isGone: Bool { choice.model != nil && chosen == nil && !models.isEmpty }
    var title: String { isDefault ? "Default" : chosen.map { Self.split($0).name } ?? choice.model ?? "" }
    /// What the tool says about the chosen one.
    var detail: String { (isDefault ? ownDefault ?? usual : chosen).map { $0.detail.isEmpty ? $0.name : $0.detail } ?? "" }
    /// The default says which one that is, if that takes a few words only.
    private var defaultTitle: String {
        let name = ownDefault.map { String($0.detail.prefix { $0 != "·" }).trimmingCharacters(in: .whitespaces) } ?? usual?.name ?? ""
        return name.isEmpty || name.count > 40 ? "Default" : "Default (\(name))"
    }

    func entries(_ choose: @escaping (AIChoice) -> Void) -> [MenuEntry] {
        /// Another model may not support the same effort.
        func pick(_ id: String?, _ new: AIModel?) {
            let effort = choice.effort.flatMap { effort in new?.efforts.contains(effort) == true ? effort : nil }
            choose(AIChoice(cli: choice.cli, model: id, effort: effort))
        }
        func entry(_ model: AIModel, in group: String?) -> MenuEntry { MenuEntry(group == nil ? model.name : Self.split(model).name, isOn: model.id == choice.model) { pick(model.id, model) } }

        var entries = [MenuEntry(defaultTitle, isOn: isDefault) { pick(nil, usual) }, .divider]
        if isGone, let id = choice.model { entries.append(MenuEntry(id, isOn: true, isEnabled: false)) }
        var groups: [String: [AIModel]] = [:], order: [String] = []
        // The chosen one is in sight, however old it is.
        for model in models where model.id != ownDefault?.id && (!model.isOlder || model.id == choice.model) {
            guard let group = Self.split(model).group else {
                entries.append(entry(model, in: nil))
                continue
            }
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(model)
        }
        entries.append(.divider)
        entries += order.map { group in
            let models = groups[group] ?? []
            return MenuEntry(group, isOn: models.contains { $0.id == choice.model }, children: models.map { entry($0, in: group) })
        }
        let older = models.filter { $0.isOlder && $0.id != ownDefault?.id }
        return older.isEmpty ? entries : entries + [MenuEntry("Older", children: older.map { entry($0, in: nil) })]
    }

    /// "openrouter" and "~anthropic/claude-opus" of "openrouter/~anthropic/claude-opus".
    private static func split(_ model: AIModel) -> (group: String?, name: String) {
        guard let slash = model.id.firstIndex(of: "/") else { return (nil, model.name) }
        let group = String(model.id[..<slash])
        return (group, model.name.hasPrefix(group + "/") ? String(model.name.dropFirst(group.count + 1)) : model.name)
    }

    // MARK: Effort
    var efforts: [String] { chosen?.efforts ?? [] }
    /// nil: the default. So is one that isn't offered anymore.
    private var effort: String? { choice.effort.flatMap { efforts.contains($0) ? $0 : nil } }
    var effortTitle: String { effort.map(Self.title) ?? "Default" }
    func effortEntries(_ choose: @escaping (AIChoice) -> Void) -> [MenuEntry] {
        func pick(_ effort: String?) { choose(AIChoice(cli: choice.cli, model: choice.model, effort: effort)) }
        return [MenuEntry(chosen?.defaultEffort.map { "Default (\(Self.title($0)))" } ?? "Default", isOn: effort == nil) { pick(nil) }, .divider] + efforts.map { level in MenuEntry(Self.title(level), isOn: level == effort) { pick(level) } }
    }
    static func title(_ effort: String) -> String { effort.split { "-_ ".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
}
