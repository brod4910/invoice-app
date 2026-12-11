import Foundation

/// Folds several work items into one, e.g. when Dad said one price for work that was
/// written up as separate items (Brian, 2026-12-11).
public enum ItemCombining {
    public struct Item: Equatable, Sendable {
        public var description: String
        public var details: String
        public var quantity: Double
        public var unitPriceCents: Int?
        public var unitLabel: String

        public init(description: String, details: String = "", quantity: Double = 1, unitPriceCents: Int?, unitLabel: String = "") {
            self.description = description
            self.details = details
            self.quantity = quantity
            self.unitPriceCents = unitPriceCents
            self.unitLabel = unitLabel
        }
    }

    /// The first item names the work; the others are listed in its details. The price is the
    /// total of the prices that were said, or none when none was. Nothing that was said is lost.
    public static func combine(_ items: [Item]) -> Item? {
        guard let first = items.first else { return nil }
        guard items.count > 1 else { return first }
        let named = items.map(\.description).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let extraDetails = items.map(\.details).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let description = named.first ?? ""
        let details = (Array(named.dropFirst()) + extraDetails).joined(separator: ", ")
        let prices = items.compactMap { item in item.unitPriceCents.map { Money.lineTotal(quantity: item.quantity, unitPriceCents: $0) } }
        let units = Set(items.map(\.unitLabel))
        return Item(
            description: description,
            details: details,
            quantity: 1,
            unitPriceCents: prices.isEmpty ? nil : prices.reduce(0, +),
            unitLabel: units.count == 1 ? first.unitLabel : ""
        )
    }
}
