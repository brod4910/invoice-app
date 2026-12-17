import Foundation

/// A property Dad works at regularly, as shown to the AI so it can say which one a recording is about.
public struct PropertyEntry: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var address: String
    public var clientName: String
    public var units: [String]

    public init(id: UUID, name: String = "", address: String, clientName: String, units: [String] = []) {
        self.id = id
        self.name = name
        self.address = address
        self.clientName = clientName
        self.units = units
    }
}

public enum PropertyCatalog {
    /// "P1", "P2", … : short codes the AI answers with, so it never has to copy an address exactly.
    public static func code(_ index: Int) -> String { "P\(index + 1)" }

    /// One line per property for the prompt: "P1: Oak Apartments, 123 Oak St (Crown Management). Units: 1, 2, 2B"
    public static func lines(_ entries: [PropertyEntry]) -> [String] {
        entries.enumerated().map { index, entry in
            var line = "\(code(index)): "
            let name = entry.name.trimmingCharacters(in: .whitespaces)
            line += name.isEmpty ? entry.address : "\(name), \(entry.address)"
            if !entry.clientName.isEmpty { line += " (\(entry.clientName))" }
            let units = entry.units.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !units.isEmpty { line += ". Units: " + units.joined(separator: ", ") }
            return line
        }
    }

    /// The property the AI picked, by its code. Tolerates "p3" and "P3: 12 Oak St".
    public static func entry(forCode code: String?, in entries: [PropertyEntry]) -> PropertyEntry? {
        guard let code = code?.trimmingCharacters(in: .whitespaces).uppercased(), code.hasPrefix("P") else { return nil }
        let digits = code.dropFirst().prefix { $0.isNumber }
        guard let n = Int(digits), n >= 1, n <= entries.count else { return nil }
        return entries[n - 1]
    }

    /// Properties at this address.
    public static func atAddress(_ address: String, in entries: [PropertyEntry]) -> [PropertyEntry] {
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return entries.filter { AddressMatching.same($0.address, address) }
    }

    /// Compare only properties belonging to the selected client. A short street address
    /// can match several cities or units, so never settle a tie by list order.
    public static func matchingIndices(_ address: String, in saved: [String]) -> [Int] {
        let key = propertyKey(address)
        guard !key.isEmpty else { return [] }
        let keys = saved.map(propertyKey)
        let exact = keys.indices.filter { keys[$0] == key }
        if !exact.isEmpty { return exact }
        return keys.indices.filter { index in
            let other = keys[index]
            guard AddressMatching.same(key, other) else { return false }
            // Don't assume a unit that wasn't spoken.
            return !other.split(separator: " ").contains("unit") || key.split(separator: " ").contains("unit")
        }
    }

    private static func propertyKey(_ value: String) -> String {
        AddressMatching.normalize(value.replacingOccurrences(of: "#", with: " unit "))
            .replacingOccurrences(of: "unit unit ", with: "unit ")
    }

    /// A similar-sounding street can be useful, but an explicit number takes precedence.
    public static func allowsSuggestion(_ saved: String, for spoken: String) -> Bool {
        let heard = propertyKey(spoken).split(separator: " ")
        let proposed = propertyKey(saved).split(separator: " ")
        guard !proposed.isEmpty else { return false }
        if let number = heard.first, number.first?.isNumber == true, number != proposed.first { return false }
        if let unit = proposed.firstIndex(of: "unit") {
            guard let said = heard.firstIndex(of: "unit"), said + 1 < heard.count, unit + 1 < proposed.count,
                  heard[said + 1] == proposed[unit + 1] else { return false }
        }
        return true
    }

    /// Complete only a unique prefix. Never drop a spoken unit or a more detailed address.
    public static func completion(_ address: String, in saved: [String]) -> String? {
        let matches = matchingIndices(address, in: saved)
        guard matches.count == 1, let index = matches.first,
              propertyKey(saved[index]).hasPrefix(propertyKey(address) + " ") else { return nil }
        return saved[index]
    }

    /// Present past job addresses for confirmation without using them as trusted properties.
    public static func unsaved(_ addresses: [String], saved: [String]) -> [String] {
        var result: [String] = []
        for raw in addresses {
            let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !propertyKey(address).isEmpty, matchingIndices(address, in: saved).isEmpty else { continue }
            if let index = result.firstIndex(where: { propertyKey($0) == propertyKey(address) }) {
                if address.count > result[index].count { result[index] = address }
            } else {
                result.append(address)
            }
        }
        return result
    }

    /// Comparison form of a unit name: "Unit #2B", "apt 2b" and "2B" are all "2b".
    public static func unitKey(_ label: String) -> String {
        let words = ClientMatching.normalize(label).split(separator: " ").map(String.init)
        let fillers: Set<String> = ["unit", "apt", "apartment", "suite", "ste", "no", "number", "num"]
        let kept = words.drop { fillers.contains($0) }
        return (kept.isEmpty ? words[...] : kept).joined(separator: " ")
    }

    /// The property's own spelling of a spoken unit, or the spoken name (tidied) if it isn't listed.
    /// nil when no unit was said.
    public static func unit(_ spoken: String?, listed: [String]) -> String? {
        guard let spoken = spoken?.trimmingCharacters(in: .whitespaces), !spoken.isEmpty else { return nil }
        let key = unitKey(spoken)
        guard !key.isEmpty else { return nil }
        if let match = listed.first(where: { unitKey($0) == key }) { return match }
        return spoken
    }

    /// The heading a unit gets on the invoice: "2B" becomes "Unit 2B"; "Apt 3" or "Upstairs" stay as they are.
    public static func heading(for label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return "" }
        return first.isNumber || trimmed.count <= 2 ? "Unit \(trimmed)" : trimmed
    }
}
