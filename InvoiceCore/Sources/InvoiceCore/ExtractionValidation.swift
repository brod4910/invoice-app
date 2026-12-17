import Foundation

public extension ExtractionRequest {
    /// A previously verified spelling is a hint for the same spoken answer only.
    /// Conflicts, a different house number or a different unit make it unusable.
    static func spellingHint(for value: String, kind: GuidedAnswer.Kind, verified: [String]) -> String? {
        let unique = Set(verified)
        guard unique.count == 1, let spelling = unique.first, spelling.count <= 200,
              !spelling.isEmpty, ClientMatching.normalize(value) != ClientMatching.normalize(spelling) else { return nil }
        let words = ClientMatching.normalize(value).split(separator: " ")
        guard words.count >= 2 else { return nil }
        if kind == .client {
            guard words.first == ClientMatching.normalize(spelling).split(separator: " ").first else { return nil }
        } else {
            guard words.first?.first?.isNumber == true, PropertyCatalog.allowsSuggestion(spelling, for: value),
                  PropertyCatalog.allowsSuggestion(value, for: spelling) else { return nil }
        }
        return spelling
    }

    /// Keep the original P numbers when shortening the on-device property list.
    var relevantProperties: [String] {
        let clues = Set(ExtractionGrounding.tokensAllLengths([transcript, currentClient, currentAddress]
            .compactMap { $0 }.joined(separator: " ")))
        var ranked: [(Int, Int)] = knownProperties.enumerated().map { index, line in
            let words = ExtractionGrounding.tokensAllLengths(String(line.prefix(200)))
            return (index, words.filter { clues.contains($0) }.count)
        }
        ranked.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        return ranked.prefix(10).map { String(knownProperties[$0.0].prefix(140)) }
    }
}

extension ExtractionGrounding {
    /// Shared by both models. Current job details can resolve a reference, but
    /// only the new recording can supply evidence for a charge or edit.
    public static func validate(_ raw: ExtractionResult, request: ExtractionRequest,
                                existing: [ExistingItem], onDevice: Bool) -> ExtractionResult {
        let text = request.transcript
        var result = ground(raw, transcript: text, checkItemWords: onDevice, checkNames: onDevice)
        if request.purpose == .email || text.hasPrefix("Email from ") {
            // Clients can request work and quote budgets. Neither authorizes a charge.
            result.items = []
            result.changes = []
            return result
        }
        result = groundChanges(result, transcript: text.replacingOccurrences(of: "’", with: "'"), existing: existing)
        result = combineSharedPrice(result, transcript: text)
        // Keep the grounded suggestion separate. The literal “Address:” field
        // otherwise replaces it before the house number and unit can be checked.
        let suggestedAddress = result.jobAddress
        result = SpokenFields.parse(text).apply(to: result, keepModelNames: !onDevice)
        if request.purpose == .client || request.purpose == .address {
            result.items = []
            result.changes = []
        }
        // A guided name can be transcribed phonetically. Keep the model's spelling
        // only when the full name is in the directory and a name token agrees.
        if request.purpose == .client, let name = raw.clientName,
           request.knownClients.contains(name), tokens(name).contains(where: Set(tokens(text)).contains) {
            result.clientName = name
        }
        if request.purpose == .address, let spoken = GuidedAnswer.value(.address, from: text) {
            if let address = suggestedAddress, PropertyCatalog.allowsSuggestion(address, for: spoken) {
                result.jobAddress = AddressConfirming.keepingUnit(of: spoken, in: address)
            } else {
                result.jobAddress = spoken
                result.property = nil
            }
            result.addressCandidates = result.addressCandidates.filter { PropertyCatalog.allowsSuggestion($0, for: spoken) }
        }
        let answer = GuidedAnswer.requestedAddressChange(in: text)
        if let answer, request.purpose == .work || request.purpose == .address {
            result.jobAddress = GuidedAnswer.correctedAddress(answer, previous: request.currentAddress ?? "")
            result.property = nil
            result.addressCandidates = []
            if !text.contains(". ") {
                result.items = []
                result.changes = []
            }
        }
        if request.purpose == .work || request.purpose == .correctItem {
            // Do not let a rejected edit come back as a duplicate billable item.
            if !raw.changes.isEmpty, result.changes.isEmpty, !existing.isEmpty {
                result.items.removeAll { item in
                    existing.contains { tokensAllLengths($0.description) == tokensAllLengths(item.description) }
                }
            }
            if let cents = ItemFix.priceOnly(text), !existing.isEmpty {
                result.items = []
                result.changes = []
                if existing.count == 1 {
                    if cents != existing[0].unitPriceCents {
                        result.changes = [ItemChange(itemNumber: 1, newUnitPriceCents: cents)]
                    }
                } else {
                    result.notes = "Check which item should cost " + Money.format(cents: cents) + "."
                }
            }
            if !result.changes.isEmpty {
                let changed = result.changes.map { existing[$0.itemNumber - 1] }
                result.items.removeAll { item in
                    changed.contains { tokensAllLengths($0.description) == tokensAllLengths(item.description) }
                }
            }
        }
        return result
    }

    static func matchingItems(_ existing: [ExistingItem], transcript: String) -> [Int] {
        let said = SpokenAmounts.normalized(transcript)
        if let range = said.range(of: #"\b(?:item|line) (?:number )?\d+\b"#, options: .regularExpression),
           let last = said[range].split(separator: " ").last, let number = Int(last) {
            return [number]
        }
        let words = Set(tokens(transcript)).subtracting(["the", "and", "did", "not", "that", "for", "was",
                                                         "item", "make", "price", "change"])
        return existing.indices.compactMap { i in
            tokens(existing[i].description).contains { isSaid($0, in: words) } ? i + 1 : nil
        }
    }

    static func reconcileTotals(_ result: inout ExtractionResult, evidence: SpokenAmounts.Evidence) {
        let said = evidence.pricing
        let shared = said.range(of: #"\b(for both|for everything|whole job|flat rate|flat fee)\b"#, options: .regularExpression) != nil
        if shared, evidence.prices.count == 1, Set(result.items.map(\.unit)).count == 1,
           let cents = result.items.compactMap(\.unitPriceCents).first {
            // A model may repeat the one flat fee against each task.
            for i in result.items.indices {
                result.items[i].quantity = 1
                result.items[i].unitPriceCents = i == 0 ? cents : nil
            }
        }
        guard said.range(of: #"\btotal\b"#, options: .regularExpression) != nil else { return }
        if result.items.count == 1, evidence.prices.count == 1, !said.contains("each"), !said.contains("per hour") {
            result.items[0].quantity = 1
        }
        guard result.items.count > 1 else { return }
        let summaries = ["total", "grand total", "job total", "invoice total", "total cost", "total price"]
        let lines = result.items.filter { !summaries.contains(tokensAllLengths($0.description).joined(separator: " ")) }
        if !lines.isEmpty, lines.count < result.items.count {
            let summaries = result.items.filter { !lines.contains($0) }
            result.items = lines
            let sum = lines.reduce(0) { $0 + Money.lineTotal(quantity: $1.quantity, unitPriceCents: $1.unitPriceCents ?? 0) }
            if summaries.count != 1 || summaries[0].unitPriceCents != sum {
                result.notes = [result.notes, "Check the spoken total against the individual prices."].compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}
