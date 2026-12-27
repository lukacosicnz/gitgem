import Foundation
import GitgemDesign
import GitgemModel
import Observation

/// What the user is in the middle of, kept for as long as the app runs: messages, files that stay out, selected rows.
final class Desk {
    let needs = NeedList()
    private weak var model: AppModel?
    private var drafts: [CheckoutID: Draft] = [:]
    private var finished: Set<CheckoutID> = []

    private static let all = NSMapTable<AppModel, Desk>.weakToStrongObjects()
    static func of(_ model: AppModel) -> Desk {
        if let desk = all.object(forKey: model) { return desk }
        let desk = Desk(model)
        all.setObject(desk, forKey: model)
        return desk
    }

    /// Commits also end while another page is in front, so this doesn't leave it to a view to notice.
    private init(_ model: AppModel) {
        self.model = model
        Task { [weak self, weak model] in
            for await news in Observations({ [weak self, weak model] in News(model, self?.drafts.keys.map { $0 } ?? [], self?.needs.later.keys.map { $0 } ?? []) }) { self?.follow(news) }
        }
    }

    subscript(checkout: CheckoutID) -> Draft {
        if let draft = drafts[checkout] { return draft }
        let draft = Draft(checkout)
        drafts[checkout] = draft
        return draft
    }

    private struct News: Sendable {
        var jobs: [JobID: Job] = [:]
        /// Nothing is left there to commit, whoever did it. The end of a merge is a commit even when it changes nothing.
        var empty: [CheckoutID] = []
        /// What waits for other actions.
        var later: [JobID] = []

        @MainActor init(_ model: AppModel?, _ drafts: [CheckoutID], _ later: [JobID]) {
            guard let model else { return }
            jobs = model.jobs
            self.later = later
            // Read repos even before any draft exists so Observations tracks later repo updates.
            _ = model.repos
            empty = drafts.filter { model.checkout($0).map { $0.isClean && $0.operation == nil } ?? false }
        }
    }
    private func follow(_ news: News) {
        var done: Set<CheckoutID> = []
        for job in news.jobs.values {
            guard case .commit(let id, let commission) = job.action, case .done = job.phase else { continue }
            done.insert(id)
            if !finished.contains(id) { drafts[id]?.finish(commission) }
        }
        finished = done
        for id in news.empty { drafts[id]?.clear() }
        for due in needs.advance(news.jobs) { model?.request(due.action, seen: due.seen) }
    }
}

/// One commit in the making: its message, its files, and how the list of them was left.
@Observable
final class Draft {
    let checkout: CheckoutID
    /// What is in the message field. The first line becomes the commit's title.
    private(set) var message = ""
    /// The engine is writing one.
    private(set) var isWriting = false
    /// Files the next commit leaves out.
    private(set) var leftOut: Set<String> = []
    /// Files that a commit usually leaves out and that the user wants in anyway.
    private(set) var takenIn: Set<String> = []

    /// nil: not read yet. Kept so that coming back doesn't start with an empty list.
    private(set) var files: ChangedFiles?
    /// The file whose diff is on screen.
    private(set) var path: String?
    /// The stash that is on screen instead.
    private(set) var stash: Stash.ID?
    var selection = FileSelection()
    /// By the folder's path, for those that the user opened or closed.
    var folded: [String: Bool] = [:]

    /// The user wrote it or changed it, so nothing else replaces it.
    @ObservationIgnored private(set) var isTyped = false
    @ObservationIgnored private var basis: Basis?
    @ObservationIgnored private var turn = 0

    init(_ checkout: CheckoutID) { self.checkout = checkout }

    // MARK: Message
    func type(_ text: String) {
        // Whatever is still being written comes too late.
        turn += 1
        if isWriting { isWriting = false }
        isTyped = !text.isEmpty
        if text != message { message = text }
    }

    /// Fills the field for a commit of these paths, unless the user has written something or it is up to date.
    func prefill(for paths: [String]?, in model: AppModel) async {
        let now = Basis(revision: model.repo(of: checkout)?.revision, paths: paths, source: model.settings.message)
        guard !isTyped, model.settings.message != .blank, message.isEmpty || basis != now else { return }
        basis = now
        await write(for: paths, fresh: false, in: model)
    }
    /// Asks for another message, also when the user has written one.
    func rewrite(for paths: [String]?, in model: AppModel) { Task { await write(for: paths, fresh: true, in: model) } }

    private func write(for paths: [String]?, fresh: Bool, in model: AppModel) async {
        guard let engine = model.engine else { return }
        turn += 1
        isWriting = true
        let turn = turn, text = await engine.message(for: checkout, paths: paths, fresh: fresh)
        guard turn == self.turn else { return }
        isWriting = false
        guard !text.isEmpty, !Task.isCancelled else { return }
        message = text
        isTyped = false
    }
    /// What a suggested message was made for.
    private struct Basis: Equatable { let revision: Int?, paths: [String]?, source: Settings.MessageSource }

    /// Something else in here means that the message on screen should be looked at again. An AI isn't asked for every file
    /// that somebody saves. The other ways cost nothing, and neither does what git itself writes for a merge or for each step of a rebase.
    struct Occasion: Hashable {
        let revision: Int?, paths: [String]?, source: Settings.MessageSource
        init(_ checkout: CheckoutID, _ paths: [String]?, in model: AppModel) {
            source = model.settings.message
            revision = source == .ai && [nil, .bisect].contains(model.checkout(checkout)?.operation) ? nil : model.repo(of: checkout)?.revision
            self.paths = paths
        }
    }

    /// The text to commit with. nil: the engine writes one.
    var text: String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The same, away from the field: a message that only the engine wrote may be out of date there.
    func text(isShown: Bool) -> String? { isShown || isTyped ? text : nil }

    // MARK: Files
    func includes(_ file: FileChange) -> Bool { file.isUsual ? !leftOut.contains(file.path) : takenIn.contains(file.path) }

    /// What is in the working tree by now. Stays at the same place in the list when the file on screen is gone.
    func list(_ now: ChangedFiles) {
        let before = files?.lines(folded).compactMap(\.file?.path) ?? [], paths = now.lines(folded).compactMap(\.file?.path)
        files = now
        guard path == nil || !(now.usual + now.leftOut).contains(where: { $0.path == path }) else { return }
        let place = path.flatMap(before.firstIndex) ?? 0, next = paths.isEmpty ? (now.usual.first ?? now.leftOut.first)?.path : paths[min(place, paths.count - 1)]
        // A stash that somebody looks at stays on screen.
        guard stash == nil else { return path = next }
        show(next)
        selection.pick(path)
    }
    func show(_ path: String?) {
        if stash != nil { stash = nil }
        if path != self.path { self.path = path }
    }
    /// Shows what is in a stash until a file is selected again.
    func show(_ stash: Stash) {
        self.stash = stash.id
        selection.pick(nil)
    }
    func leaveStash() {
        guard stash != nil else { return }
        stash = nil
        selection.pick(path)
    }
    /// Selects a file that was found somewhere else, and opens its folder if that is closed.
    func reveal(_ path: String) {
        guard path != self.path || stash != nil, let files else { return }
        if let folder = files.folders.first(where: { $0.files.contains { $0.path == path } }), files.isFolded(folder, folded) { folded[folder.path] = false }
        selection.pick(path)
        show(path)
    }

    func include(_ files: [FileChange], _ isIn: Bool) {
        let usual = Set(files.filter(\.isUsual).map(\.path)), others = Set(files.map(\.path)).subtracting(usual)
        if isIn {
            leftOut.subtract(usual)
            takenIn.formUnion(others)
        } else {
            leftOut.formUnion(usual)
            takenIn.subtract(others)
        }
    }
    func mark(of files: [FileChange]) -> Checkbox.Mark {
        let count = files.count(where: includes)
        return count == 0 ? .off : count == files.count ? .on : .mixed
    }

    /// Forgets what a commit has taken care of.
    fileprivate func finish(_ commission: Commission) {
        guard let paths = commission.paths else { return clear() }
        leftOut.subtract(paths)
        takenIn.subtract(paths)
        type("")
        basis = nil
    }
    fileprivate func clear() {
        if !leftOut.isEmpty { leftOut = [] }
        if !takenIn.isEmpty { takenIn = [] }
        type("")
        basis = nil
    }
}
