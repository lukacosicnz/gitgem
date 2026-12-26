import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

struct PromptItem: Identifiable {
    let prompt: Prompt
    var id: Prompt { prompt }
}

extension AppModel {
    var promptItem: PromptItem? {
        get { prompt.map(PromptItem.init) }
        set { prompt = newValue?.prompt }
    }
}

/// Asks for the name an action still needs.
struct PromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let prompt: Prompt
    @State private var name = ""
    @State private var isPrivate = true
    /// As it was when the prompt opened. Typing takes a while, and agents go on working.
    @State private var seen: [RepoID: Repo]?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            TextField("", text: $name).labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled().focused($isFocused).onSubmit(confirm).accessibilityLabel(isPublishing ? "Name" : "Branch")
            HStack(spacing: 8) {
                if isPublishing {
                    Text("Private").accessibilityHidden(true)
                    Toggle("Private", isOn: $isPrivate).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(button, action: confirm).keyboardShortcut(.defaultAction).disabled(!isValid)
            }
        }
        .padding(16)
        .frame(width: 340)
        .foregroundStyle(Palette.text)
        .task {
            seen = model.repos
            isFocused = true
            guard let suggestion = await suggestion, name.isEmpty else { return }
            name = suggestion
        }
    }

    private var isPublishing: Bool { if case .publish = prompt { true } else { false } }

    private var title: String {
        switch prompt {
        case .newBranch: "New Branch"
        case .commitToBranch: "Commit to New Branch"
        case .moveToBranch(_, let opensPull): opensPull ? "Move and Open Pull Request" : "Move to New Branch"
        case .publish: "Publish to GitHub"
        }
    }
    private var button: String {
        switch prompt {
        case .newBranch: "Create"
        case .commitToBranch(_, let commission): commission.pushes ? "Commit & Push" : "Commit"
        case .moveToBranch: "Move"
        case .publish: "Publish"
        }
    }

    private var suggestion: String? {
        get async {
            let title: String
            switch prompt {
            case .newBranch: return nil
            case .publish(let repo): return model.repos[repo]?.name
            case .moveToBranch(let session, _): title = session.title
            case .commitToBranch(let checkout, let commission):
                if let message = commission.message { title = message } else { title = await model.engine?.message(for: checkout, paths: commission.paths, fresh: false) ?? "" }
            }
            return BranchName.suggestion(for: title).map { BranchName.free($0, among: taken) }
        }
    }

    private var repo: Repo? {
        switch prompt {
        case .newBranch(let id), .commitToBranch(let id, _): model.repo(of: id)
        case .moveToBranch(let session, _): model.repos[session.repo]
        case .publish(let id): model.repos[id]
        }
    }
    private var taken: [String] { repo?.branches.map(\.name) ?? [] }
    private var isValid: Bool {
        isPublishing ? name.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil && name != "." && name != ".." : BranchName.isValid(name) && BranchName.isFree(name, among: taken)
    }

    private var action: Action {
        switch prompt {
        case .newBranch(let checkout): return .newBranch(checkout, name: name)
        case .commitToBranch(let checkout, var commission):
            commission.branch = name
            return .commit(checkout, commission)
        case .moveToBranch(let session, let opensPull): return .moveToBranch(session, name: name, opensPull: opensPull)
        case .publish(let repo): return .publish(repo, name: name, isPrivate: isPrivate)
        }
    }

    private func confirm() {
        guard isValid else { return }
        dismiss()
        model.request(action, seen: seen ?? model.repos)
    }
}

/// Shows a question as a sheet of the window it is in, as long as there is one.
struct ConfirmationSheet: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let question: Question?

    final class Asker {
        var question: Question?
        var alert: NSAlert?
    }
    func makeCoordinator() -> Asker { Asker() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let asker = context.coordinator, model = model, question = question
        guard question != asker.question else { return }
        asker.question = question
        // A sheet must not open or close in the middle of an update.
        Task {
            if let open = asker.alert?.window { open.sheetParent?.endSheet(open, returnCode: .abort) }
            guard let question, asker.question == question, let window = view.window else { return }
            let alert = Self.alert(question.text, isReversible: question.action?.isReversible ?? true)
            asker.alert = alert
            let answer = await alert.beginSheetModal(for: window)
            asker.alert = nil
            model.answer(question, answer == .alertFirstButtonReturn ? .yes : answer == .alertSecondButtonReturn && question.text.other != nil ? .other : .no)
        }
    }

    private static func alert(_ question: Confirmation, isReversible: Bool) -> NSAlert {
        let alert = NSAlert()
        // Whoever quits has answered it.
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.messageText = question.title
        alert.informativeText = question.detail
        let button = alert.addButton(withTitle: question.button)
        if let other = question.other { alert.addButton(withTitle: other) }
        alert.addButton(withTitle: "Cancel")
        if !isReversible {
            button.hasDestructiveAction = true
            // Return is pressed too easily for something that can't be taken back.
            button.keyEquivalent = ""
        }
        return alert
    }
}

private extension Action {
    var isReversible: Bool { if case .commit(_, let commission) = self { !commission.pushes } else { false } }
}
