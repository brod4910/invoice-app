import Foundation

/// A file of clients, their properties, units and monthly charges, read in once to set the app
/// up from the old spreadsheets. Matching clients and properties are updated, never duplicated.
public struct PropertySeed: Codable, Equatable, Sendable {
    public struct Client: Codable, Equatable, Sendable {
        public var name: String
        public var email: String?
        public var phone: String?
        public var properties: [Property]

        public init(name: String, email: String? = nil, phone: String? = nil, properties: [Property] = []) {
            self.name = name
            self.email = email
            self.phone = phone
            self.properties = properties
        }
    }

    public struct Property: Codable, Equatable, Sendable {
        public var name: String?
        public var address: String
        public var units: [String]?
        public var monthly: [Charge]?

        public init(name: String? = nil, address: String, units: [String]? = nil, monthly: [Charge]? = nil) {
            self.name = name
            self.address = address
            self.units = units
            self.monthly = monthly
        }
    }

    public struct Charge: Codable, Equatable, Sendable {
        public var description: String
        public var details: String?
        /// The unit it's for; nil for the whole property.
        public var unit: String?
        public var quantity: Double?
        public var priceCents: Int?

        public init(description: String, details: String? = nil, unit: String? = nil, quantity: Double? = nil, priceCents: Int? = nil) {
            self.description = description
            self.details = details
            self.unit = unit
            self.quantity = quantity
            self.priceCents = priceCents
        }

        enum CodingKeys: String, CodingKey {
            case description, details, unit, quantity
            case priceCents = "price_cents"
        }
    }

    public var clients: [Client]

    public init(clients: [Client]) {
        self.clients = clients
    }

    public static func decode(_ data: Data) throws -> PropertySeed {
        try JSONDecoder().decode(PropertySeed.self, from: data)
    }
}
