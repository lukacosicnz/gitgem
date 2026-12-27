import GitgemModel
import Observation
import SwiftUI

/// Connects the menu bar with the page in front. The menu bar knows the keys, but only the page knows which files are
/// checked, what the message says, or which row is selected.
///
/// A page says what it has to offer with `pageCommands`:
///
///     .pageCommands {
///         PageCommands(primary: Command(title: "Commit & Push") { commit(pushes: true) }, secondary: Command(title: "Commit") { commit(pushes: false) })
///     }
///
/// Several views can do so at once, each with the part it knows about. Whatever nobody offers is about all changes of
/// the checkout that is selected in the sidebar.
@Observable
final class Commands {
    /// The checkout whose ask panel is open.
    var asking: CheckoutID?
    /// Whether an Ask panel is open on the current checkout.
    func isAsking(in model: AppModel) -> Bool { asking != nil && asking == model.selected?.id }
    /// The repo the settings should show, when they are opened for one.
    var settingsRepo: RepoID?

    @ObservationIgnored private var offers: [(owner: ObjectIdentifier, offer: () -> PageCommands)] = []

    var primary: Command? { first(\.primary) }
    var secondary: Command? { first(\.secondary) }
    var checkout: CheckoutID? { first(\.checkout) }
    var diff: FullDiff? { first(\.diff) }

    private func first<Value>(_ part: (PageCommands) -> Value?) -> Value? {
        // The innermost view was the last to appear and knows best.
        for entry in offers.reversed() { if let value = part(entry.offer()) { return value } }
        return nil
    }

    fileprivate func set(_ offer: @escaping () -> PageCommands, for owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if let index = offers.firstIndex(where: { $0.owner == id }) { offers[index].offer = offer } else { offers.append((id, offer)) }
    }
    fileprivate func remove(_ owner: AnyObject) { offers.removeAll { $0.owner == ObjectIdentifier(owner) } }
}

/// What a page lets the menu bar do. Made anew each time it is needed, so it is never out of date.
struct PageCommands {
    /// What ⌘↩ does: the same as the main button of the page, or of its selected row.
    var primary: Command?
    /// What ⇧⌘↩ does: commit without pushing.
    var secondary: Command?
    /// The working tree the Repo menu is about, on pages that show more than one.
    var checkout: CheckoutID?
    /// The diff that is on screen.
    var diff: FullDiff?
}

struct Command {
    /// As its button says it: "Commit & Push", "Promote".
    var title: String
    var isEnabled = true
    var run: () -> Void
}

extension View {
    /// Offers these to the menu bar for as long as the view is on screen.
    func pageCommands(_ offer: @escaping () -> PageCommands) -> some View { modifier(Offering(offer: offer)) }
}

private struct Offering: ViewModifier {
    @Environment(Commands.self) private var commands: Commands?
    let offer: () -> PageCommands
    func body(content: Content) -> some View {
        content.background { if let commands { Registration(commands: commands, offer: offer) } }
    }
}

/// Hears of every update of the view it belongs to, and of its end.
private struct Registration: NSViewRepresentable {
    let commands: Commands
    let offer: () -> PageCommands
    final class Owner {
        weak var commands: Commands?
    }
    func makeCoordinator() -> Owner { Owner() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.commands = commands
        commands.set(offer, for: context.coordinator)
    }
    static func dismantleNSView(_ view: NSView, coordinator: Owner) { coordinator.commands?.remove(coordinator) }
}
