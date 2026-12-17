import Foundation

/// Answers to the recorder's spoken questions ("Who is the client?", "What's the address?").
/// Because the app asked, it already knows what the answer is, so Dad doesn't have to say
/// "client" or "address" first. If he does anyway, the lead-in is dropped.
public enum GuidedAnswer {
    public enum Kind: String, Sendable {
        case client, address

        /// How the answer is written into the transcript, e.g. "Client: Mary Johnson".
        public var label: String { self == .client ? "Client" : "Address" }

        var leadIns: [String] {
            switch self {
            case .client:
                return ["the client's name is", "the client name is", "the client is", "client's name is",
                        "client name is", "client name", "client is", "client", "customer name is",
                        "customer name", "customer is", "customer", "the name is", "name is", "name",
                        "it's for", "it is for", "this is for", "for"]
            case .address:
                return GuidedAnswer.correctionPhrases + ["the address is", "address is", "the address", "address", "it's at", "it is at",
                        "the job is at", "job is at", "located at", "at"]
            }
        }
    }

    /// The cleaned answer, or nil if nothing is left.
    public static func value(_ kind: Kind, from transcript: String) -> String? {
        var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        // Drop a lead-in once ("Client name is Mary Johnson" -> "Mary Johnson").
        let lower = text.lowercased()
        if let lead = kind.leadIns.first(where: { lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + ",") || lower.hasPrefix($0 + ":") }) {
            text = String(text.dropFirst(lead.count))
        }
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:;-.!?")))
        guard !text.isEmpty else { return nil }
        switch kind {
        case .client: return SpokenFields.capitalizeWords(SpokenFields.limitWords(text, 8))
        case .address: return SpokenFields.limitWords(finalAddress(in: text) ?? text, 15)
        }
    }

    private static let correctionPhrases = ["change the address to", "change address to", "the correct address is",
                                            "the address is actually", "the address should be"]

    /// Restrict informal corrections to address-shaped answers. "Actually 152"
    /// alone can be a price outside the dedicated address step.
    private static func finalAddress(in text: String) -> String? {
        let marker = #"(?i)\b(?:no(?: wait)?|actually|i mean(?:t)?)\b[,.…\s]+"#
        guard let split = text.range(of: marker, options: [.regularExpression, .backwards]) else { return nil }
        let first = text[..<split.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ,.…"))
        let last = text[split.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ,.?!"))
        if first.isEmpty, AddressConfirming.unit(in: last) == last { return last }
        let street = #"(?i)^\d+\s+[\p{L}\d .'-]+\s+(?:street|st|avenue|ave|boulevard|blvd|drive|dr|way|road|rd|lane|ln|court|ct)$"#
        guard first.range(of: street, options: .regularExpression) != nil,
              last.range(of: street, options: .regularExpression) != nil else { return nil }
        return last
    }

    /// In a general job recording only an explicit correction can replace a saved address.
    public static func requestedAddressChange(in text: String) -> String? {
        if let corrected = finalAddress(in: text) { return corrected }
        guard correctionPhrases.contains(where: { text.lowercased().hasPrefix($0 + " ") }),
              let answer = value(.address, from: text) else { return nil }
        // Leave any following work or prices for normal item extraction.
        let first = answer.components(separatedBy: ". ").first ?? answer
        guard first.range(of: #"(?i)\b(and|also|dollars?|charged?|costs?)\b|\$"#, options: .regularExpression) == nil else { return nil }
        return first
    }

    /// Keep the rest of the address when only the house number or unit was repeated.
    public static func correctedAddress(_ answer: String, previous: String) -> String {
        let answer = answer.replacingOccurrences(of: #"(?i)^(?:it['’]s |it is )?(?:actually |no,? )(?=\d+\b)"#, with: "", options: .regularExpression)
        if answer.allSatisfy(\.isNumber), !answer.isEmpty,
           let number = previous.range(of: #"^\d+\b"#, options: .regularExpression) {
            return previous.replacingCharacters(in: number, with: answer)
        }
        if !previous.isEmpty, AddressConfirming.unit(in: answer) == answer {
            if let old = AddressConfirming.unit(in: previous) {
                return previous.replacingOccurrences(of: old, with: answer)
            }
            return AddressConfirming.keepingUnit(of: answer, in: previous)
        }
        return answer
    }
}
