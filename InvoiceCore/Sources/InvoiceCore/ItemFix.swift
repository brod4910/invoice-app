import Foundation

/// Saying one item again from the job screen. When Dad says only a price ("250",
/// "make it 250 dollars"), only that item's price changes; no AI needed.
public enum ItemFix {
    /// Words that can surround a spoken price without making it more than a price.
    static let priceWords: Set<String> = [
        "the", "a", "price", "is", "it", "it's", "its", "make", "change", "to", "should", "be",
        "that", "that's", "was", "charge", "cost", "costs", "total", "each", "dollars", "dollar",
        "bucks", "just", "for", "now", "new", "actually", "sorry", "no", "oh", "okay", "ok", "so",
    ]

    /// The price in cents when the words are just a price; nil when anything else was said.
    public static func priceOnly(_ transcript: String) -> Int? {
        let words = transcript.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"")) }
            .filter { !$0.isEmpty && !priceWords.contains($0) }
        guard words.count == 1, let cents = Money.parseCents(words[0]), cents >= 0 else { return nil }
        return cents
    }
}
