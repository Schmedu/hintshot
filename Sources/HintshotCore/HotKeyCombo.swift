import Foundation

/// The hotkey as people write it in the settings: "ctrl+opt+shift+cmd+f", "opt+shift+space".
/// Keys are named by their place on a US keyboard.
public struct HotKeyCombo: Equatable {
    public struct Modifiers: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
        /// All four, what Karabiner and others put on Caps Lock.
        public static let hyper: Modifiers = [.control, .option, .shift, .command]
    }

    public let key: String
    public let keyCode: Int
    public let modifiers: Modifiers

    /// Hyper+F
    public static let standard = HotKeyCombo("hyper+f")!

    /// nil when a part is unknown, or when the key has no modifier: that key could no longer be typed.
    /// Function keys work on their own.
    public init?(_ text: String) {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.popLast(), let code = HotKeyCombo.keyCodes[key] else { return nil }
        var modifiers: Modifiers = []
        for part in parts {
            switch part {
            case "ctrl", "control": modifiers.insert(.control)
            case "opt", "option", "alt": modifiers.insert(.option)
            case "shift": modifiers.insert(.shift)
            case "cmd", "command": modifiers.insert(.command)
            case "hyper": modifiers.formUnion(.hyper)
            default: return nil
            }
        }
        let isFunctionKey = key.count > 1 && key.hasPrefix("f")
        guard isFunctionKey || !modifiers.isSubset(of: .shift) else { return nil }
        (self.key, self.keyCode, self.modifiers) = (key, code, modifiers)
    }

    /// "Hyper+F", "⌥⇧Space"
    public var label: String {
        if modifiers == .hyper { return "Hyper+" + key.capitalized }
        let symbols: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key.capitalized
    }

    /// Virtual key codes (the kVK_ constants in Carbon's Events.h).
    private static let keyCodes: [String: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "space": 49, "return": 36, "tab": 48,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
    ]
}
