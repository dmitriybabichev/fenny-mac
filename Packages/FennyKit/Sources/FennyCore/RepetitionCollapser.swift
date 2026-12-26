import Foundation

/// Collapses immediate word repetitions produced by stuttering ("я я я думаю").
/// Doubled short words ("да да") and known intensifiers ("очень очень") are kept;
/// three or more repeats are always collapsed.
enum RepetitionCollapser {
    /// Doubling these is a legitimate intensifier.
    private static let intensifiers: Set<String> = [
        "очень", "давно", "долго", "много", "мало", "быстро", "медленно", "тихо", "громко",
        "далеко", "еле", "чуть", "сильно", "совсем", "почти", "еще", "уже", "ладно", "хорошо",
        "very", "really", "so", "too", "far", "long", "many", "much", "super", "pretty", "quite",
    ]
    /// Short function words whose doubling is always a stutter.
    private static let shortSafe: Set<String> = [
        "я", "в", "на", "с", "по", "из", "за", "мы", "ты", "он", "она", "они", "это", "мне", "нам",
        "the", "a", "an", "to", "of", "in", "on", "at", "is", "it", "i", "we", "you", "he", "she", "my",
    ]

    // word, then one or more ", word" / " word" repeats (case-insensitive backreference).
    private static let regex = Rx.make("(?<![\\p{L}\\p{N}-])([\\p{L}\\p{N}]+)((?:,?\\s+\\1)+)(?![\\p{L}\\p{N}-])")

    static func apply(_ text: String) -> String {
        Rx.replace(text, regex) { m, ns in
            let first = Rx.group(1, m, ns)
            let rest = Rx.group(2, m, ns)
            let repeats = 1 + rest.split { $0.isWhitespace || $0 == "," }.count
            let key = first.wordKey
            let collapse: Bool
            if repeats >= 3 {
                collapse = true
            } else if shortSafe.contains(key) {
                collapse = true
            } else {
                collapse = first.count >= 4 && !intensifiers.contains(key)
            }
            return collapse ? first : first + rest
        }
    }
}
