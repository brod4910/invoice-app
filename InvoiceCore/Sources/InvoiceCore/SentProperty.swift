import Foundation

/// Only infer a property from the service location on an outgoing invoice.
/// The sender's letterhead and a generic billing address are not job locations.
public enum SentProperty {
    /// Keep message IDs only while a scan is incomplete. A resume lists Sent again,
    /// so new messages aren't lost if a page changes while the app is in the background.
    public struct Progress: Codable, Sendable {
        public enum Result { case added, known, skipped }
        private var completed = Set<String>()
        public var fullScan = false
        public var checked: Int { completed.count }
        public private(set) var added = 0
        public private(set) var skipped = 0

        public init() {}
        public func contains(_ id: String) -> Bool { completed.contains(id) }

        public mutating func record(_ id: String, result: Result) {
            guard completed.insert(id).inserted else { return }
            if result == .added { added += 1 }
            if result == .skipped { skipped += 1 }
        }
    }

    public static func clientID(recipients: [String], emails: [UUID: [String]], own: String) -> UUID? {
        let to = Set(InvoiceTrial.normalized(recipients)).subtracting([own.lowercased(), ""])
        guard !to.isEmpty, to.allSatisfy({ EmailAddress.isPlausible($0) }) else { return nil }
        let matches = emails.filter { !to.isDisjoint(with: InvoiceTrial.normalized($0.value)) }
        guard matches.count == 1, let client = matches.first,
              to.isSubset(of: Set(InvoiceTrial.normalized(client.value))) else { return nil }
        return client.key
    }

    public static func isInvoice(subject: String, filenames: [String]) -> Bool {
        let subject = subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !subject.hasPrefix("job record"), !subject.hasPrefix("private"),
              subject.range(of: #"^(re|fw|fwd)\s*:"#, options: .regularExpression) == nil else { return false }
        return subject.range(of: #"\binvoices?\b"#, options: .regularExpression) != nil
            || filenames.contains { $0.lowercased().contains("invoice") }
    }

    public static func address(in text: String, excluding business: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let labels = ["for the work and service on the property at ", "service address:", "job address:",
                      "property address:", "work address:", "job site:", "service location:"]
        var found: [String] = []
        for (index, line) in lines.enumerated() {
            if line.hasPrefix(">") || line.hasPrefix("On ") && line.hasSuffix("wrote:") { break }
            for label in labels {
                guard let range = line.range(of: label, options: .caseInsensitive),
                      range.lowerBound == line.startIndex || line.lowercased().hasPrefix("attached is invoice ") else { continue }
                var value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if value.isEmpty && index + 1 < lines.count { value = lines[index + 1] }
                guard let address = street(value, excluding: business) else { return nil }
                found.append(address)
            }
        }
        guard let first = found.first, found.allSatisfy({ AddressMatching.normalize($0) == AddressMatching.normalize(first) }) else { return nil }
        return first
    }

    public static func street(_ raw: String, excluding business: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Monthly invoices can put a building name on the line before the street.
        if value.first?.isNumber != true, let split = value.firstIndex(where: { $0 == "," || $0.isNewline }) {
            value = value[value.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard (4...160).contains(value.count), value.first?.isNumber == true,
              value.split(separator: " ").count >= 2, value.contains(where: \.isLetter),
              !value.contains(where: \.isNewline), !value.contains("@"), !value.contains("$"),
              !value.contains(";"), !value.contains("://"),
              value.range(of: #"(?i)\.\s+(?:please|thank|the|we|i|you|see|let|call)\b"#, options: .regularExpression) == nil,
              value.range(of: #"(?i)\b(?:and|or)\s+\d|\b(?:invoice|total|phone|date|amount)\b"#,
                          options: .regularExpression) == nil,
              !AddressMatching.same(value, business.components(separatedBy: .newlines).first ?? "") else { return nil }
        return value
    }
}
