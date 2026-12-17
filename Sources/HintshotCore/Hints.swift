import Foundation

public enum Hints {
    /// Vimium's default hint characters: home row first.
    public static let alphabet: [Character] = Array("sadfjklewcmpgh")

    /// Vimium's hint codes: as short as possible, no code a prefix of another,
    /// and codes with the same first letter spread over the screen.
    public static func codes(count: Int, alphabet: [Character] = alphabet) -> [String] {
        guard count > 0 else { return [] }
        var hints = [""]
        var offset = 0
        while hints.count - offset < count || hints.count == 1 {
            let hint = hints[offset]
            offset += 1
            for ch in alphabet { hints.append(String(ch) + hint) }
        }
        return hints[offset..<(offset + count)].sorted().map { String($0.reversed()) }
    }
}
