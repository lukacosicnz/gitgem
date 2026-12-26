import GitgemDesign
import GitgemModel
import SwiftUI

/// What the user decided about each repo, as a table.
struct RepoSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    @State private var highlighted: RepoID?
    @State private var customizing: RepoID?

    var body: some View {
        VStack(spacing: 0) {
            Columns { Text("Repo") } trunk: { Text("Work on main") } stages: { Text("Stages") } mates: { Text("Promote with") }
                .font(.system(size: Metrics.small, weight: .semibold)).foregroundStyle(Palette.secondary)
                .overlay(alignment: .bottom) { Hairline() }
                .accessibilityHidden(true)
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.visibleRepos) { repo in
                            RepoRow(repo: repo) { customizing = repo.id }.background(repo.id == highlighted ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(.clear))
                        }
                    }
                }
                .task(id: commands?.settingsRepo) { await showAsked(scroller) }
            }
        }
        .sheet(isPresented: Binding { customizing != nil } set: { if !$0 { customizing = nil } }) {
            if let repo = customizing.flatMap({ model.repos[$0] }) { StagesSheet(repo: repo, stages: model.stageNames(of: repo)) }
        }
    }

    /// Goes to the repo the settings were opened for, and points it out for a moment.
    private func showAsked(_ scroller: ScrollViewProxy) async {
        guard let repo = commands?.settingsRepo else { return }
        scroller.scrollTo(repo, anchor: .center)
        highlighted = repo
        try? await Task.sleep(for: .seconds(1.6))
        // Meanwhile they may have been opened for another one.
        guard commands?.settingsRepo == repo else { return }
        withAnimation(.easeOut(duration: 0.4)) { highlighted = nil }
        commands?.settingsRepo = nil
    }
}

private struct RepoRow: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let customize: () -> Void

    var body: some View {
        let stages = model.stageNames(of: repo), mates = model.settings.rule(for: repo.id).mates.compactMap { model.repos[$0] }
        Columns {
            RepoName(folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name).truncationMode(.middle)
        } trunk: {
            Toggle("Work on \(repo.trunk)", isOn: Binding { model.settings.allowsTrunk(repo) } set: { model.settings.rules[repo.id, default: RepoRule()].allowsTrunk = $0 }).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Palette.accent.color)
        } stages: {
            PopupButton(stages.count > 1 ? stages.joined(separator: " → ") : "None", label: "Stages of \(repo.fullName)", isBare: true) { stageMenu(stages) }.padding(.leading, -7)
        } mates: {
            if !model.possibleMates(of: repo).isEmpty {
                PopupButton(mates.isEmpty ? "None" : mates.map(\.name).joined(separator: ", "), label: "Promote \(repo.fullName) with", isBare: true, menu: mateMenu).padding(.leading, -7)
            }
        }
        .rowBackground(radius: 0)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(repo.fullName)
    }

    private func stageMenu(_ stages: [String]) -> [MenuEntry] {
        func set(_ names: [String]) { model.settings.rules[repo.id, default: RepoRule()].stages = names }
        return [MenuEntry("None", isOn: stages.count < 2) { set([]) }, .divider]
            + StageOptions.all(for: repo, now: stages).map { names in MenuEntry(names.joined(separator: " → "), isOn: names == stages) { set(names) } }
            + [.divider, MenuEntry("Custom…", isOn: false, action: customize)]
    }
    private func mateMenu() -> [MenuEntry] {
        let mates = model.settings.rule(for: repo.id).mates
        return model.possibleMates(of: repo).map { other in
            let isOn = mates.contains(other.id)
            return MenuEntry(other.name, isOn: isOn) { model.settings.setMates(repo.id, other.id, !isOn) }
        }
    }
}

/// The columns of the table, for its header and its rows.
private struct Columns<A: View, B: View, C: View, D: View>: View {
    @ViewBuilder let repo: A
    @ViewBuilder let trunk: B
    @ViewBuilder let stages: C
    @ViewBuilder let mates: D
    var body: some View {
        HStack(spacing: 0) {
            repo.padding(.leading, 14).padding(.trailing, 10).frame(width: 245, alignment: .leading)
            trunk.frame(width: 109, alignment: .leading)
            stages.padding(.trailing, 6).frame(width: 231, alignment: .leading)
            mates
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 26)
    }
}

/// Puts branches in the order that commits pass through them.
struct StagesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    @State private var stages: [String]

    init(repo: Repo, stages: [String]) {
        self.repo = repo
        _stages = State(initialValue: stages.filter { $0 != repo.trunk })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(repo.fullName).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 0) {
                    HStack { Text(repo.trunk).foregroundStyle(Palette.secondary) }.frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    ForEach(stages, id: \.self) { name in
                        HStack(spacing: 0) {
                            Text(name).truncationMode(.middle)
                            Spacer(minLength: 6)
                            IconButton(.arrowUp, "Move \(name) Up", size: 10, box: 20) { move(name, by: -1) }.disabled(name == stages.first)
                            IconButton(.arrowDown, "Move \(name) Down", size: 10, box: 20) { move(name, by: 1) }.disabled(name == stages.last)
                            IconButton(.xmark, "Remove \(name)", size: 9, box: 20) { stages.removeAll { $0 == name } }
                        }
                        .frame(height: 24)
                    }
                }
                .lineLimit(1)
                .padding(.leading, 9)
                .padding(.trailing, 4)
                .padding(.vertical, 3)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 150)
            .background(Palette.card, in: .rect(cornerRadius: Metrics.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line).allowsHitTesting(false) }
            HStack(spacing: 8) {
                IconMenuButton(.plus, "Add Branch") { rest.map { name in MenuEntry(name) { stages.append(name) } } }.disabled(rest.isEmpty)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    model.settings.rules[repo.id, default: RepoRule()].stages = stages.isEmpty ? [] : [repo.trunk] + stages
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
        .foregroundStyle(Palette.text)
        .font(.row)
    }

    private var rest: [String] { repo.branches.map(\.name).filter { $0 != repo.trunk && !stages.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private func move(_ name: String, by step: Int) {
        guard let index = stages.firstIndex(of: name), stages.indices.contains(index + step) else { return }
        stages.swapAt(index, index + step)
    }
}
