import Foundation

/// Picks the real address a spoken one was, from what Apple Maps found for each reading.
///
/// Claude suggests several sound-alike readings of an address that matches no known place
/// ("320 wheelchair boulevard" -> "320 Wilshire Blvd, Santa Monica, CA", ...). The app looks up
/// each reading on Apple Maps; a reading only counts when Maps has that same house number on
/// that same street. One real address: it's used. Several, or none: the job is flagged.
public enum AddressConfirming {
    /// An address Apple Maps returned, in parts.
    public struct Found: Equatable, Sendable {
        public var houseNumber: String
        public var street: String
        public var city: String
        public var state: String
        public var zip: String

        public init(houseNumber: String, street: String, city: String = "", state: String = "CA", zip: String = "") {
            self.houseNumber = houseNumber
            self.street = street
            self.city = city
            self.state = state
            self.zip = zip
        }

        /// "320 Wilshire Blvd, Santa Monica, CA 90401"
        public var formatted: String {
            let region = [state, zip].filter { !$0.isEmpty }.joined(separator: " ")
            return ["\(houseNumber) \(street)", city, region].filter { !$0.isEmpty }.joined(separator: ", ")
        }

        /// Two results are the same place when the house, street and ZIP (or city) agree.
        var key: String {
            AddressConfirming.normalizedNumber(houseNumber) + "|" + coreWords(street).sorted().joined(separator: " ")
                + "|" + (zip.isEmpty ? ClientMatching.normalize(city) : String(zip.prefix(5)))
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Exactly one real address fits: the full address, written out.
        case confirmed(String)
        /// Several real addresses fit: Dad's words stay and these are offered to choose from.
        case choices([String])
        /// Nothing on the map fits (or the map couldn't be reached).
        case notFound
    }

    /// `results[i]` is what Maps found for `candidates[i]`, best first.
    public static func decide(candidates: [String], results: [[Found]], maxChoices: Int = 4) -> Outcome {
        var picked: [Found] = []
        for (candidate, found) in zip(candidates, results) {
            var fits = found.filter { matches(candidate, $0) }
            // A city said with the reading narrows it down, when Maps agrees on the city.
            // (Neighborhoods like Hollywood come back as Los Angeles, so no match keeps them all.)
            if let city = city(of: candidate) {
                let inCity = fits.filter { ClientMatching.normalize($0.city) == city }
                if !inCity.isEmpty { fits = inCity }
            }
            for f in fits where !picked.contains(where: { $0.key == f.key }) { picked.append(f) }
        }
        switch picked.count {
        case 0: return .notFound
        case 1: return .confirmed(picked[0].formatted)
        default: return .choices(picked.prefix(maxChoices).map(\.formatted))
        }
    }

    /// True when Maps' result is the same house number on the same street as the reading.
    public static func matches(_ candidate: String, _ found: Found) -> Bool {
        let line = streetLine(candidate)
        let tokens = AddressMatching.normalize(line).split(separator: " ").map(String.init)
        guard let first = tokens.first, first.first?.isNumber == true else { return false }
        let numbers = found.houseNumber.split(whereSeparator: { $0 == "-" || $0 == " " }).map { normalizedNumber(String($0)) }
        guard numbers.contains(normalizedNumber(first)) else { return false }
        let said = coreWords(line), mapped = coreWords(found.street)
        guard !said.isEmpty, !mapped.isEmpty else { return false }
        return said.isSubset(of: mapped) || mapped.isSubset(of: said)
    }

    /// The unit as said ("Apt 4", "Unit 2B", "#3"), so it isn't lost when the address is replaced.
    public static func unit(in address: String) -> String? {
        // The unit may be on its own line or after the street's comma.
        let line = address
        let pattern = #"(?i)(?:\b(?:apt|apartment|unit|suite|ste)\b\.?|#)\s*[A-Za-z0-9-]+"#
        guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
        return String(line[range]).trimmingCharacters(in: .whitespaces)
    }

    /// The confirmed address with the unit that was said put back after the street.
    public static func keepingUnit(of heard: String, in confirmed: String) -> String {
        guard let said = unit(in: heard), unit(in: confirmed) == nil else { return confirmed }
        guard let comma = confirmed.firstIndex(of: ",") else { return confirmed + " " + said }
        return String(confirmed[..<comma]) + " " + said + String(confirmed[comma...])
    }

    // MARK: - Helpers

    /// "320 Wilshire Blvd, Santa Monica, CA" -> "320 Wilshire Blvd"
    static func streetLine(_ address: String) -> String {
        String(address.split(whereSeparator: { $0 == "," || $0 == "\n" }).first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// The city part of "number street, city, CA", if it has one.
    static func city(of address: String) -> String? {
        let parts = address.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let cityIndex = unit(in: parts[1]) == parts[1] ? 2 : 1
        guard parts.indices.contains(cityIndex) else { return nil }
        let city = ClientMatching.normalize(parts[cityIndex])
        return city.isEmpty || city.first?.isNumber == true ? nil : city
    }

    static func normalizedNumber(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Street-type words, directions and unit parts don't tell streets apart: "W Wilshire Blvd"
    /// and "Wilshire Boulevard" are both just "wilshire".
    private static let generic: Set<String> = [
        "st", "ave", "rd", "dr", "ln", "ct", "blvd", "pl", "cir", "hwy", "pkwy", "ter", "trl", "wy", "way",
        "n", "s", "e", "w", "the",
    ]

    static func coreWords(_ street: String) -> Set<String> {
        var words: [String] = []
        for token in AddressMatching.normalize(street).split(separator: " ").map(String.init) {
            if token == "unit" || token.hasPrefix("#") { break }
            words.append(token)
        }
        // Drop the house number at the front, if any.
        if let first = words.first, first.first?.isNumber == true, words.count > 1,
           !(first.hasSuffix("st") || first.hasSuffix("nd") || first.hasSuffix("rd") || first.hasSuffix("th")) {
            words.removeFirst()
        }
        return Set(words.filter { !generic.contains($0) })
    }
}
