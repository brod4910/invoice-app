import CryptoKit
import Foundation
import InvoiceCore
import SwiftData

/// Reads the list of regular clients, properties, units and monthly charges made from Dad's old
/// spreadsheets: from a file picked in Settings, or from the copy bundled into the app.
@MainActor
enum PropertyImporter {
    private static let bundledHashKey = "propertySeed.bundledHash"

    /// The bundled list as last loaded, to tell what the file set from what was changed in the app.
    private static var lastBundledURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("monthly-clients-loaded.json")
    }

    /// The bundled list as last loaded into the app, if there is one.
    static func loadedSeed() -> PropertySeed? {
        (try? Data(contentsOf: lastBundledURL)).flatMap { try? PropertySeed.decode($0) }
    }

    /// Loads Config/monthly-clients.json from the app bundle on first launch, and again whenever
    /// a new build carries a different file. Does nothing if the build has no list.
    static func loadBundledIfChanged(context: ModelContext) {
        guard let url = Bundle.main.url(forResource: "monthly-clients", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard UserDefaults.standard.string(forKey: bundledHashKey) != hash else { return }
        guard let seed = try? PropertySeed.decode(data) else { return }
        let previous = (try? Data(contentsOf: lastBundledURL)).flatMap { try? PropertySeed.decode($0) }
        _ = load(seed, previous: previous ?? PropertySeed(clients: []), context: context)
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: lastBundledURL)
        UserDefaults.standard.set(hash, forKey: bundledHashKey)
    }

    /// Adds and updates clients and properties from `seed`. Matching clients and properties are
    /// updated, never doubled.
    ///
    /// `previous` is the list as it was last loaded. With it, anything changed in the app since
    /// (an email, a name, a property's monthly charges) is left alone, and a property deleted in
    /// the app isn't brought back. Without it (a file picked by hand), the file wins.
    static func load(_ seed: PropertySeed, previous: PropertySeed? = nil, context: ModelContext) -> String {
        var clients = (try? context.fetch(FetchDescriptor<Client>())) ?? []
        var newClients = 0, newProperties = 0, updatedProperties = 0
        for entry in seed.clients {
            let name = entry.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let before = previous?.clients.first { ClientMatching.normalize($0.name) == ClientMatching.normalize(name) }

            // By name, or, if the client was renamed in the app, by one of their addresses.
            let existing = clients.first { ClientMatching.normalize($0.name) == ClientMatching.normalize(name) }
                ?? clients.first { client in
                    client.properties.contains { property in
                        entry.properties.contains { AddressMatching.same($0.address, property.address) }
                    }
                }
            let client: Client
            if let existing {
                client = existing
            } else {
                client = Client(name: name)
                context.insert(client)
                clients.append(client)
                newClients += 1
            }
            if let email = entry.email, !email.isEmpty,
               previous == nil || client.email.isEmpty || client.email == (before?.email ?? "") {
                client.email = email
            }
            if let phone = entry.phone, !phone.isEmpty, client.phone.isEmpty { client.phone = phone }

            for place in entry.properties {
                let placeBefore = before?.properties.first { AddressMatching.same($0.address, place.address) }
                let property: ClientProperty
                if let found = client.properties.first(where: { !$0.isGone && AddressMatching.same($0.address, place.address) }) {
                    property = found
                    updatedProperties += 1
                } else if placeBefore != nil {
                    // Loaded before and since deleted in the app: leave it deleted.
                    continue
                } else {
                    property = ClientProperty(address: place.address)
                    context.insert(property)
                    property.client = client
                    newProperties += 1
                }
                if let newName = place.name, !newName.isEmpty,
                   previous == nil || property.name.isEmpty || property.name == (placeBefore?.name ?? "") {
                    property.name = newName
                }
                for unit in place.units ?? [] where !property.unitNames.contains(where: {
                    PropertyCatalog.unitKey($0) == PropertyCatalog.unitKey(unit)
                }) {
                    property.unitNames.append(unit)
                }
                guard let monthly = place.monthly else { continue }
                // Replace the monthly charges only if they're still what the file last set
                // (or there are none yet), so a price changed in the app is never overwritten.
                let untouched: Bool
                if previous == nil {
                    untouched = true
                } else if let placeBefore {
                    untouched = signature(of: property.sortedCharges) == signature(of: placeBefore.monthly ?? [])
                } else {
                    untouched = property.monthlyCharges.isEmpty
                }
                guard untouched, signature(of: property.sortedCharges) != signature(of: monthly) else { continue }
                for old in property.monthlyCharges { context.delete(old) }
                for (index, charge) in monthly.enumerated() {
                    let new = MonthlyCharge(
                        description: charge.description,
                        details: charge.details ?? "",
                        quantity: charge.quantity ?? 1,
                        unitPriceCents: charge.priceCents ?? 0,
                        unitLabel: PropertyCatalog.unit(charge.unit, listed: property.unitNames) ?? "",
                        sortIndex: index
                    )
                    context.insert(new)
                    new.property = property
                }
            }
        }
        try? context.save()
        return "Loaded: \(newClients) new clients, \(newProperties) new properties, \(updatedProperties) updated."
    }

    private static func signature(of charges: [MonthlyCharge]) -> [String] {
        charges.map { line($0.itemDescription, $0.details, $0.unitLabel, $0.quantity, $0.unitPriceCents) }
    }

    private static func signature(of charges: [PropertySeed.Charge]) -> [String] {
        charges.map { line($0.description, $0.details ?? "", $0.unit ?? "", $0.quantity ?? 1, $0.priceCents ?? 0) }
    }

    private static func line(_ description: String, _ details: String, _ unit: String, _ quantity: Double, _ cents: Int) -> String {
        [ClientMatching.normalize(description), ClientMatching.normalize(details), PropertyCatalog.unitKey(unit),
         String(quantity), String(cents)].joined(separator: "|")
    }
}
