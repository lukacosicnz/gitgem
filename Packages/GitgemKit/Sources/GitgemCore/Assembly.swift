import AgentKit
import GitgemModel
import GitKit
import HubKit
import SystemKit

extension LiveEngine {
    /// The engine of the app: the installed git and gh, the AI tools, and this Mac. `system` may stand in for the last one.
    public convenience init(_ model: AppModel, system: (any SystemService)? = nil) {
        self.init(model, git: GitClient(), agents: AgentClient(), hub: HubClient(), system: system ?? SystemClient())
    }
}
