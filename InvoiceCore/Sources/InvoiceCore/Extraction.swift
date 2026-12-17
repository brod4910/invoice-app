import Foundation

/// What the AI pulls out of a transcript. Mirrors the JSON returned by the proxy.
public struct ExtractionResult: Codable, Equatable, Sendable {
    public var clientName: String?
    public var clientEmail: String?
    public var clientPhone: String?
    public var jobAddress: String?
    public var jobTitle: String?
    /// The code of a known property ("P3") the work was at, from the list sent with the request.
    public var property: String?
    public var items: [ExtractedItem]
    public var notes: String?
    /// Spoken corrections to items already on the job ("instead of kitchen I meant living room").
    public var changes: [ItemChange]
    /// For an address that isn't a known property: real addresses it may be, best first,
    /// in full ("320 Wilshire Blvd, Santa Monica, CA"). The app checks each on Apple Maps.
    public var addressCandidates: [String]

    public init(
        clientName: String? = nil,
        clientEmail: String? = nil,
        clientPhone: String? = nil,
        jobAddress: String? = nil,
        jobTitle: String? = nil,
        items: [ExtractedItem] = [],
        notes: String? = nil,
        changes: [ItemChange] = [],
        property: String? = nil,
        addressCandidates: [String] = []
    ) {
        self.clientName = clientName
        self.clientEmail = clientEmail
        self.clientPhone = clientPhone
        self.jobAddress = jobAddress
        self.jobTitle = jobTitle
        self.items = items
        self.notes = notes
        self.changes = changes
        self.property = property
        self.addressCandidates = addressCandidates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientName = try c.decodeIfPresent(String.self, forKey: .clientName)
        clientEmail = try c.decodeIfPresent(String.self, forKey: .clientEmail)
        clientPhone = try c.decodeIfPresent(String.self, forKey: .clientPhone)
        jobAddress = try c.decodeIfPresent(String.self, forKey: .jobAddress)
        jobTitle = try c.decodeIfPresent(String.self, forKey: .jobTitle)
        // Older servers don't send property.
        property = try c.decodeIfPresent(String.self, forKey: .property)
        items = try c.decodeIfPresent([ExtractedItem].self, forKey: .items) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        // Older servers don't send changes.
        changes = try c.decodeIfPresent([ItemChange].self, forKey: .changes) ?? []
        // Older servers don't send address candidates.
        addressCandidates = try c.decodeIfPresent([String].self, forKey: .addressCandidates) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case clientName = "client_name"
        case clientEmail = "client_email"
        case clientPhone = "client_phone"
        case jobAddress = "job_address"
        case jobTitle = "job_title"
        case property
        case items
        case notes
        case changes
        case addressCandidates = "address_candidates"
    }
}

/// A correction to one item already on the job, by its 1-based number in the list the AI was shown.
public struct ItemChange: Codable, Equatable, Sendable {
    public var itemNumber: Int
    public var newDescription: String?
    public var newQuantity: Double?
    public var newUnitPriceCents: Int?
    public var priceQuote: String?
    public var remove: Bool

    public init(itemNumber: Int, newDescription: String? = nil, newQuantity: Double? = nil,
                newUnitPriceCents: Int? = nil, remove: Bool = false, priceQuote: String? = nil) {
        self.itemNumber = itemNumber
        self.newDescription = newDescription
        self.newQuantity = newQuantity
        self.newUnitPriceCents = newUnitPriceCents
        self.remove = remove
        self.priceQuote = priceQuote
    }

    public var isEmpty: Bool {
        newDescription == nil && newQuantity == nil && newUnitPriceCents == nil && !remove
    }

    enum CodingKeys: String, CodingKey {
        case itemNumber = "item_number"
        case newDescription = "new_description"
        case newQuantity = "new_quantity"
        case newUnitPriceCents = "new_unit_price_cents"
        case priceQuote = "price_quote"
        case remove
    }
}

/// An item already on the job, as shown to the AI so it can be corrected by number.
public struct ExistingItem: Equatable, Sendable {
    public var description: String
    public var unitPriceCents: Int?
    public var quantity: Double

    public init(description: String, unitPriceCents: Int?, quantity: Double = 1) {
        self.description = description
        self.unitPriceCents = unitPriceCents
        self.quantity = quantity
    }

    /// Numbered lines for the prompt: "1. Paint kitchen and clean floor ($450.00)".
    public static func numberedList(_ items: [ExistingItem]) -> [String] {
        items.enumerated().map { index, item in
            var line = "\(index + 1). \(item.description)"
            if item.quantity != 1 { line += " x \(String(format: "%g", item.quantity))" }
            if let cents = item.unitPriceCents { line += " (\(Money.format(cents: cents)))" } else { line += " (no price)" }
            return line
        }
    }
}

public struct ExtractedItem: Codable, Equatable, Sendable {
    public var description: String
    public var quantity: Double
    /// nil when the price was not spoken. The app highlights these for review.
    public var unitPriceCents: Int?
    public var details: String?
    /// The unit or apartment this item was for ("2B"); nil for the whole property.
    public var unit: String?
    public var priceQuote: String?

    public init(description: String, quantity: Double = 1, unitPriceCents: Int? = nil, details: String? = nil, unit: String? = nil, priceQuote: String? = nil) {
        self.description = description
        self.quantity = quantity
        self.unitPriceCents = unitPriceCents
        self.details = details
        self.unit = unit
        self.priceQuote = priceQuote
    }

    enum CodingKeys: String, CodingKey {
        case description
        case quantity
        case unitPriceCents = "unit_price_cents"
        case details
        case unit
        case priceQuote = "price_quote"
    }
}

/// The request body the app sends to the extraction proxy.
public struct ExtractionRequest: Codable, Equatable, Sendable {
    public enum Purpose: String, Codable, Sendable { case work, client, address, correctItem, email, shared }
    public var purpose: Purpose
    public var currentClient: String?
    public var currentAddress: String?
    public var spellingHint: String?
    public var transcript: String
    /// Items already on the job, so a follow-up recording only adds what is new.
    public var existingItems: [String]
    /// Clients Dad has invoiced before, so the AI can reuse the exact spelling.
    public var knownClients: [String]
    /// Properties Dad works at regularly, one line each, from `PropertyCatalog.lines`.
    public var knownProperties: [String]

    public init(transcript: String, existingItems: [String] = [], knownClients: [String] = [], knownProperties: [String] = [],
                purpose: Purpose = .work, currentClient: String? = nil, currentAddress: String? = nil,
                spellingHint: String? = nil) {
        self.spellingHint = spellingHint
        self.purpose = purpose
        self.currentClient = currentClient
        self.currentAddress = currentAddress
        self.transcript = transcript
        self.existingItems = existingItems
        self.knownClients = knownClients
        self.knownProperties = knownProperties
    }

    enum CodingKeys: String, CodingKey {
        case purpose
        case currentClient = "current_client"
        case currentAddress = "current_address"
        case spellingHint = "spelling_hint"
        case transcript
        case existingItems = "existing_items"
        case knownClients = "known_clients"
        case knownProperties = "known_properties"
    }
}

public enum ExtractionDecoding {
    public static func decode(_ data: Data) throws -> ExtractionResult {
        try JSONDecoder().decode(ExtractionResult.self, from: data)
    }
}
