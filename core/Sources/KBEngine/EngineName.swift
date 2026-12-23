import Foundation
import KBCore

/// This MindWheel's name (`MindWheelName`): what phones and other people's MindWheels call it, sent as `title` in
/// `hello`, `join.challenge`, `join`, the nearby announcement, pairing offers and invite links.
extension MindWheelEngine {
    public var mindWheelTitle: String { mindWheelTitle(owner: network.ownerName) }

    /// For `NetworkCenter` itself, which is still being made when its first announcement asks for the name.
    func mindWheelTitle(owner: String) -> String {
        MindWheelName.resolved(custom: customMindWheelTitle, owner: owner, machine: platform.transport.machineName)
    }

    /// The name the owner typed; nil while it goes by the suggestion.
    public var customMindWheelTitle: String? {
        platform.defaults.string(forKey: MindWheelName.defaultsKey).flatMap(MindWheelName.cleaned)
    }

    public var suggestedMindWheelTitle: String {
        MindWheelName.suggested(owner: network.ownerName, machine: platform.transport.machineName)
    }

    /// Names this MindWheel; nil or blank goes back to the suggestion. Phones hear of it with `projects.changed` (they
    /// ask `state` again), nearby MindWheels from the announcement.
    public func setMindWheelTitle(_ text: String?) {
        let name = text.flatMap(MindWheelName.cleaned)
        guard name != customMindWheelTitle else { return }
        if let name { platform.defaults.set(name, forKey: MindWheelName.defaultsKey) } else {
            platform.defaults.removeObject(forKey: MindWheelName.defaultsKey)
        }
        mindWheelTitleChanged()
    }

    /// The name changed in the preferences (a desktop shell's `settings.set`).
    public func mindWheelTitleChanged() {
        network.updateAdvert()
        remote.broadcast("projects.changed")
    }
}
