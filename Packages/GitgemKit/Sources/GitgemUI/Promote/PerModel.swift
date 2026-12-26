import AppKit
import GitgemModel

/// What a page remembers while the user is on another one. There is one for each model, made when it is first asked for.
final class PerModel<Memory: AnyObject> {
    private let all = NSMapTable<AppModel, Memory>.weakToStrongObjects()
    private let make: () -> Memory
    init(_ make: @escaping () -> Memory) { self.make = make }

    subscript(model: AppModel) -> Memory {
        if let memory = all.object(forKey: model) { return memory }
        let memory = make()
        all.setObject(memory, forKey: model)
        return memory
    }
}
