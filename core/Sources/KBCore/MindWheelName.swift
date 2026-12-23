import Foundation

/// What a MindWheel is called where phones and other people see it (the phones' switcher and top bar, other people's
/// MindWheels, notifications): the name its owner gave it, else "<owner's first name>'s MindWheel", else the
/// computer's name. `hello` and `join` send it as `title`; `name` stays the computer's.
public enum MindWheelName {
    /// Where the engine keeps the name the owner gave it, in its preferences (Settings → Remote on the Mac,
    /// `mindwheel.name` for a desktop shell).
    public static let defaultsKey = "mindwheel.name"
    public static let maxLength = 60

    /// The name to show: `custom` when the owner set one, else the suggestion.
    public static func resolved(custom: String?, owner: String, machine: String) -> String {
        custom.flatMap(cleaned) ?? suggested(owner: owner, machine: machine)
    }

    /// "Mads' MindWheel" for an owner called Mads Langkilde; the computer's name when the owner has no name.
    public static func suggested(owner: String, machine: String) -> String {
        guard let first = owner.split(whereSeparator: \.isWhitespace).first.map(String.init), !first.isEmpty else {
            return cleaned(machine) ?? "MindWheel"
        }
        return possessive(first) + " MindWheel"
    }

    /// "Anna's", "Mads'".
    public static func possessive(_ name: String) -> String {
        guard let last = name.last?.lowercased() else { return name }
        return name + (last == "s" || last == "x" || last == "z" ? "'" : "'s")
    }

    /// The name as typed: spaces trimmed and runs of them made one, at most `maxLength` characters; nil when nothing
    /// is left, which means "use the suggestion".
    public static func cleaned(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(maxLength)).trimmingCharacters(in: .whitespaces)
    }

    /// How a phone or another MindWheel names one it knows: its `title`, else the computer's `name` (older MindWheels
    /// send no `title`).
    public static func shown(title: String?, name: String) -> String {
        title.flatMap(cleaned) ?? name
    }
}
