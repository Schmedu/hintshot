import Foundation

public enum Hints {
    /// Vimium's default hint characters: home row first.
    public static let alphabet: [Character] = Array("sadfjklewcmpgh")

    /// Vimium's hint codes: as short as possible, no code a prefix of another,
    /// and codes with the same first letter spread over the screen.
    /// - Parameter first: the letters a code may start with.
    public static func codes(count: Int, first: [Character] = alphabet) -> [String] {
        guard count > 0 else { return [] }
        var hints = first.map(String.init)
        var offset = 0
        while hints.count - offset < count {
            let hint = hints[offset]
            offset += 1
            for ch in alphabet { hints.append(String(ch) + hint) }
        }
        return hints[offset..<(offset + count)].sorted().map { String($0.reversed()) }
    }
}
