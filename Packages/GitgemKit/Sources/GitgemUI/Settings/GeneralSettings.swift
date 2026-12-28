import GitgemDesign
import GitgemModel
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    /// Changes when the window comes to the front.
    let visits: Int

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow("Editor") { AppPopup(label: "Editor", apps: model.editors, choice: model.editor, pick: { model.settings.editor = $0.id }) }
                SettingsRow("Terminal") { AppPopup(label: "Terminal", apps: model.terminals, choice: model.terminal, pick: { model.settings.terminal = $0.id }) }
                SettingsRow("AI") { AIPopups() }
                SettingsRow("AI commands") { ChoicePopup("AI commands", [(true, "Run Automatically"), (false, "Ask First")], selection: $model.settings.runsPlans) }
                SettingsRow("Commit message") {
                    ChoicePopup("Commit message", [(.ai, "Written by AI"), (.files, "From File Names"), (.last, "Same as Last"), (.blank, "Blank")], selection: $model.settings.message)
                    if model.settings.message == .ai { ModelPopups(labels: ("Commit message model", "Commit message effort"), choice: Binding { model.messageChoice } set: { model.settings.messageChoices[$0.cli] = $0 }) }
                }
                SettingsRow("Commit button") { ChoicePopup("Commit button", [(.commitAndPush, "Commit & Push"), (.commit, "Commit"), (.newBranch, "Commit to New Branch")], selection: $model.settings.commitButton) }
                SettingsRow("Undo") { ChoicePopup("Undo", [(3, "3 seconds"), (5, "5 seconds"), (10, "10 seconds"), (0, "Off")], selection: $model.settings.undoSeconds) { "\($0) seconds" } }
                SettingsRow("Fetch") { ChoicePopup("Fetch", [(5, "Every 5 minutes"), (15, "Every 15 minutes"), (60, "Every hour"), (0, "Manually")], selection: $model.settings.fetchMinutes) { "Every \($0) minutes" } }
                SettingsRow("Appearance") { ChoicePopup("Appearance", [(.system, "System"), (.light, "Light"), (.dark, "Dark")], selection: $model.settings.appearance) }
                SettingsRow("Folders") { FolderList() }
                SettingsRow("Never commit") { PatternList() }
            }
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task(id: Load(cli: model.ai, visits: visits)) { model.engine?.loadModels(of: model.ai) }
    }
    private struct Load: Hashable { let cli: CLIKind, visits: Int }
}

/// A label at the left and what it is about next to it.
struct SettingsRow<Content: View>: View {
    private let title: String, content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(title).foregroundStyle(Palette.secondary).frame(width: 200, height: 32, alignment: .trailing).padding(.trailing, 10)
            HStack(spacing: 6) { content }.frame(minHeight: 32)
            Spacer(minLength: 14)
        }
    }
}

/// One of a few choices. `other` names a value that isn't among them.
private struct ChoicePopup<Value: Hashable>: View {
    private let label: String, choices: [(value: Value, title: String)], other: (Value) -> String
    @Binding private var selection: Value
    init(_ label: String, _ choices: [(Value, String)], selection: Binding<Value>, other: @escaping (Value) -> String = { "\($0)" }) {
        self.label = label
        self.choices = choices
        self.other = other
        _selection = selection
    }
    var body: some View {
        PopupButton(choices.first { $0.value == selection }?.title ?? other(selection), label: label) { choices.map { choice in MenuEntry(choice.title, isOn: choice.value == selection) { selection = choice.value } } }
    }
}

private struct AppPopup: View {
    let label: String, apps: [InstalledApp], choice: InstalledApp?
    let pick: (InstalledApp) -> Void
    var body: some View {
        PopupButton(choice?.name ?? "None", label: label, image: choice.flatMap(AppIcons.icon)) { apps.map { app in MenuEntry(app.name, isOn: app == choice, image: AppIcons.icon(for: app)) { pick(app) } } }.disabled(apps.isEmpty)
    }
}

private struct FolderList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.settings.folders, id: \.self) { folder in
                HStack(spacing: 6) {
                    IconView(.folder, size: 11).foregroundStyle(Palette.secondary)
                    Text(folder.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                    IconButton(.xmark, "Remove \(folder.abbreviatedPath)", size: 9, box: 18) { model.settings.folders.removeAll { $0 == folder } }.padding(.leading, -2)
                    if folder == model.settings.folders.last { add.padding(.leading, -4) }
                }
                .frame(height: 32)
            }
            if model.settings.folders.isEmpty { add.frame(height: 32) }
        }
    }
    private var add: some View { IconButton(.plus, "Add Folder", size: 11, box: 22) { model.askForFolders() } }
}

/// Files that match one of these are never committed by accident.
private struct PatternList: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(model.settings.neverCommit, id: \.self) { pattern in
                HStack(spacing: 0) {
                    Text(pattern).font(.code).lineLimit(1)
                    IconButton(.xmark, "Remove \(pattern)", size: 8, box: 18) { model.settings.neverCommit.removeAll { $0 == pattern } }
                }
                .padding(.leading, 8)
                .padding(.trailing, 2)
                .frame(height: 21)
                .background(Palette.segment, in: .rect(cornerRadius: 6, style: .continuous))
            }
            if isAdding {
                TextField("Pattern", text: $text, prompt: Text("")).labelsHidden().textFieldStyle(.plain).font(.code).autocorrectionDisabled().focused($isFocused)
                    .onSubmit(add)
                    .onExitCommand(perform: stop)
                    .onChange(of: isFocused) { if !isFocused { add() } }
                    .task { isFocused = true }
                    .padding(.horizontal, 8)
                    .frame(width: 110, height: 21)
                    .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.accentLine) }
            } else {
                IconButton(.plus, "Add Pattern", size: 11, box: 22) { isAdding = true }
            }
        }
        .padding(.vertical, 5)
    }

    private func add() {
        let pattern = text.trimmingCharacters(in: .whitespaces)
        if !pattern.isEmpty, !model.settings.neverCommit.contains(pattern) { model.settings.neverCommit.append(pattern) }
        stop()
    }
    private func stop() {
        text = ""
        isAdding = false
    }
}

/// One after another, and on to the next line when there is no more room.
private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(subviews, width: bounds.width)) { view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size)) }
    }
    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += height + spacing
                height = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            height = max(height, size.height)
        }
        return frames
    }
}
