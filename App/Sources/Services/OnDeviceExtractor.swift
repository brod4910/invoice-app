import Foundation
import FoundationModels
import InvoiceCore

/// Pulls client, items and prices out of a transcript with Apple's on-device model (iOS 26).
/// Free and private, but needs an iPhone with Apple Intelligence (iPhone 15 Pro or newer) with it turned on.
enum OnDeviceExtractor {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// A plain-English reason the model can't be used, or nil if it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.deviceNotEligible):
            return "This iPhone can't run Apple's on-device AI. It needs an iPhone 15 Pro or newer."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in Settings so the app can write up jobs."
        case .unavailable(.modelNotReady):
            return "Apple Intelligence is still downloading. It will try again later."
        case .unavailable:
            return "Apple's on-device AI isn't available right now."
        }
    }

    static func extract(_ request: ExtractionRequest) async throws -> ExtractionResult {
        let session = LanguageModelSession(instructions: instructions)
        // Greedy sampling: the same words always give the same write-up.
        let response = try await session.respond(
            to: prompt(for: request),
            generating: JobNotes.self,
            options: GenerationOptions(samplingMode: .greedy)
        )
        return response.content.asResult()
    }

    static func prompt(for request: ExtractionRequest) -> String {
        var parts = ["Purpose: " + request.purpose.rawValue]
        if let client = request.currentClient { parts.append("Current client: " + client) }
        if let address = request.currentAddress { parts.append("Current address: " + address) }
        if let hint = request.spellingHint { parts.append("Past spelling for the same words, a hint only: " + hint) }
        let properties = request.relevantProperties
        if !properties.isEmpty { parts.append("Known properties:\n" + properties.joined(separator: "\n")) }
        // Keep the prompt small: the on-device model has a short context window.
        let clients = request.knownClients.suffix(50)
        if !clients.isEmpty { parts.append("Known clients:\n" + clients.joined(separator: "\n")) }
        if !request.existingItems.isEmpty {
            parts.append("Items already on this job, numbered:\n" + request.existingItems.joined(separator: "\n"))
        }
        parts.append("Transcript:\n" + request.transcript)
        return parts.joined(separator: "\n\n")
    }

    static let instructions = """
    You read a transcript of a handyman describing a job and copy out the details he said.
    Copy only what is in the transcript. Do not add anything that is not in it.

    Rules:
    - Current job, clients, properties and existing items are context only. Never copy their numbers as charges.
    - For client or address questions, extract only the answer. Match a property code only when clear. Keep the spoken number and unit. Sound-alikes such as Dohini/Doheny or Whire Share/Wilshire need supporting evidence. Keep uncertain words in notes.
    - Email is a request. Record sender, site and requested tasks in notes, no charges or changes. For shared text and speech bill only completed work. Leave planned or declined work in notes.
    - Copy the exact phrase supporting each final price into priceQuote. If uncertain which task it belongs to, leave price empty and flag in notes. Apartment 250 is never a price.
    - Three hours at eighty dollars = 3 at 80. Three hours, two forty total = 1 at 240. Two bedrooms, four hundred for both = 1 at 400.
    - Normally 300 but charged 250 means only 250. Labor 200, materials 75, total 275 means two charges, never a third for the total.
    - When one price covers several tasks, such as a price for the whole job, for both, or a total, those tasks share one charge. Do not split them up.
    - Only make a charge with an empty price for work that clearly has no price said for it.
    - Every charge must be work the transcript says was done. If no work is described, return no charges.
    - A price must be a number said in the transcript. Never make up a price.
    - Prices are US dollars. For a per-unit or hourly price, set quantity to the count or hours. Otherwise quantity is 1.
    - Leave any field empty if the transcript does not mention it. Use the exact known spelling only for a clear match.
    - Write spoken email addresses with @ and dots.
    - If the client's name matches a known client, use that spelling.
    - Do not repeat items already on the job.

    Corrections:
    - If the speaker corrects an item already on the job, for example "instead of", "I meant", "change", "make that", or "actually", add a change with that item's number. Do not add a new charge for it.
    - In a change, fill in only what the speaker corrected. For new wording, write the whole item again with only the corrected words swapped.
    - Use the last correction. "125 Oak Street, no, 152 Oak Street" means 152. "Actually apartment 3B" changes only the unit.
    - For correctItem target item 1. "Make that two fifty" changes only the price to 250. "Bathroom, I mean kitchen" keeps the price. "I didn't do the painting" removes only the painting. Leave ambiguous targets unchanged and flag in notes.
    """
}

@Generable
struct JobNotes {
    @Guide(description: "The client's name, if mentioned")
    var clientName: String?
    @Guide(description: "The client's email address, written normally")
    var clientEmail: String?
    @Guide(description: "The client's phone number")
    var clientPhone: String?
    @Guide(description: "Where the job was done")
    var jobAddress: String?
    @Guide(description: "A few words summarizing the job, only if work is described")
    var jobTitle: String?
    @Guide(description: "Known property code such as P2 when clearly identified")
    var property: String?
    @Guide(description: "One entry per final charge, including completed work missing a price")
    var charges: [JobNotesCharge]
    @Guide(description: "Corrections to items already on the job, by item number. Empty if nothing is corrected.")
    var changes: [JobNotesChange]
    @Guide(description: "Anything unclear the reviewer should check")
    var notes: String?

    func asResult() -> ExtractionResult {
        ExtractionResult(
            clientName: clientName.nonEmpty,
            clientEmail: clientEmail.nonEmpty,
            clientPhone: clientPhone.nonEmpty,
            jobAddress: jobAddress.nonEmpty,
            jobTitle: jobTitle.nonEmpty,
            items: charges.map {
                ExtractedItem(
                    description: ExtractionGrounding.joinWork($0.work),
                    quantity: $0.quantity > 0 ? $0.quantity : 1,
                    unitPriceCents: $0.priceDollars.map { Int(($0 * 100).rounded()) },
                    details: $0.details.nonEmpty,
                    unit: $0.unit.nonEmpty, priceQuote: $0.priceQuote ?? ""
                )
            },
            notes: notes.nonEmpty,
            changes: changes.map {
                ItemChange(
                    itemNumber: $0.itemNumber,
                    newDescription: $0.newDescription.nonEmpty,
                    newQuantity: $0.newQuantity.flatMap { $0 > 0 ? $0 : nil },
                    newUnitPriceCents: $0.newPriceDollars.map { Int(($0 * 100).rounded()) },
                    remove: $0.remove, priceQuote: $0.priceQuote ?? ""
                )
            },
            property: property.nonEmpty
        )
    }
}

@Generable
struct JobNotesCharge {
    @Guide(description: "Every task this one price pays for, a few words each, as said. Several tasks when one price covers them all.")
    var work: [String]
    @Guide(description: "How many units or hours; 1 for a flat price")
    var quantity: Double
    @Guide(description: "The price said for this work in US dollars, per unit or hour if quantity is more than 1. Empty only if no price was said for it.")
    var priceDollars: Double?
    @Guide(description: "Exact words from this recording giving that price, empty if none")
    var priceQuote: String?
    @Guide(description: "Apartment or unit where this work was done")
    var unit: String?
    @Guide(description: "Materials, sizes or other specifics")
    var details: String?
}

@Generable
struct JobNotesChange {
    @Guide(description: "The number of the item already on the job that the speaker is correcting")
    var itemNumber: Int
    @Guide(description: "The whole item reworded with the correction made. Empty if the wording is not corrected.")
    var newDescription: String?
    @Guide(description: "The corrected price in US dollars. Empty if the price is not corrected.")
    var newPriceDollars: Double?
    @Guide(description: "Exact words from this recording giving that price, empty if none")
    var priceQuote: String?
    @Guide(description: "The corrected count or hours. Empty if not corrected.")
    var newQuantity: Double?
    @Guide(description: "True only if the speaker says to take this item off")
    var remove: Bool
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let s = self?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}
