import Foundation

/// Names Dad is likely to say (streets, buildings, clients), given to the speech recognizer so
/// it hears "Wilshire" instead of "whire share". Apple asks for short phrases (one or two words)
/// and at most 100 in total, so addresses are cut down to the street's own name.
public enum SpeechVocabulary {
    public static let limit = 100

    /// Most useful first: street names, then building names, then clients, then cities.
    public static func phrases(properties: [PropertyEntry], clientNames: [String], limit: Int = limit) -> [String] {
        var streets: [String] = []
        var cities: [String] = []
        for entry in properties {
            let parts = entry.address.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if let first = parts.first, let street = streetName(first) { streets.append(street) }
            if parts.count >= 2, let city = cleaned(parts[1]), !isStateOrZip(city) { cities.append(city) }
        }
        let buildings = properties.compactMap { cleaned($0.name) }
        let clients = clientNames.compactMap { cleaned($0) }

        var seen = Set<String>()
        var result: [String] = []
        for phrase in streets + buildings + clients + cities {
            let key = ClientMatching.normalize(phrase)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(phrase)
            if result.count == limit { break }
        }
        return result
    }

    /// "2452 Wilshire Blvd" → "Wilshire", "856 S Robertson Blvd" → "Robertson",
    /// "11285 Santa Monica Blvd" → "Santa Monica". nil when nothing sayable is left ("24 17th St").
    public static func streetName(_ line: String) -> String? {
        var words = line.split(whereSeparator: { $0 == " " || $0 == "." }).map(String.init)
        // House number (and a "#4"/"Unit 4" tail).
        if let first = words.first, first.first?.isNumber == true { words.removeFirst() }
        if let cut = words.firstIndex(where: { $0.hasPrefix("#") || unitWords.contains($0.lowercased()) }) {
            words = Array(words[..<cut])
        }
        if words.count > 1, let first = words.first, directions.contains(first.lowercased()) { words.removeFirst() }
        if words.count > 1, let last = words.last, streetTypes.contains(last.lowercased()) { words.removeLast() }
        if words.count > 1, let last = words.last, directions.contains(last.lowercased()) { words.removeLast() }
        guard words.contains(where: { $0.contains(where: \.isLetter) && !isOrdinal($0) }) else { return nil }
        return cleaned(words.joined(separator: " "))
    }

    private static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: \.isLetter) else { return nil }
        // Long phrases are rarely recognized as a whole; keep names short.
        guard trimmed.split(separator: " ").count <= 4 else { return nil }
        return trimmed
    }

    private static func isOrdinal(_ word: String) -> Bool {
        word.first?.isNumber == true
    }

    private static func isStateOrZip(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        return words.allSatisfy { ($0.count == 2 && String($0).uppercased() == String($0)) || $0.allSatisfy(\.isNumber) }
    }

    private static let streetTypes: Set<String> = [
        "st", "street", "ave", "av", "avenue", "blvd", "boulevard", "dr", "drive", "rd", "road",
        "ln", "lane", "way", "ct", "court", "pl", "place", "pkwy", "parkway", "hwy", "highway",
        "ter", "terrace", "cir", "circle", "sq", "square", "trl", "trail",
    ]
    private static let directions: Set<String> = [
        "n", "s", "e", "w", "ne", "nw", "se", "sw", "north", "south", "east", "west",
    ]
    private static let unitWords: Set<String> = ["unit", "apt", "apartment", "suite", "ste"]
}
