import Foundation
import CryptoKit

/// Observations only. A passing result never authorizes an action.
public struct InvoiceTrial: Codable, Sendable {
    public enum Reason: String, Codable, CaseIterable, Sendable {
        case recipient = "Missing or invalid recipient"
        case untrusted = "Recipients not verified for this client"
        case address = "Address needs confirmation"
        case price = "Missing or invalid price or quantity"
        case limit = "Over the trial limit"
        case duplicate = "Already sent or invoice number reused"
        case uncertain = "Previous draft could not be verified"
        case recording = "Recording unfinished or failed"
        case media = "PDF or media incomplete"
        case notes = "Unresolved job notes"
        case other = "Other invoice warnings"
    }

    public enum Change: String, Codable, CaseIterable, Sendable {
        case recipients = "Recipients changed"
        case price = "Prices, quantities or total changed"
        case address = "Address changed"
        case content = "Other invoice details changed"
        case pdf = "Sent PDF differs"
    }

    public struct Contact: Codable, Hashable, Sendable {
        public let account: String
        public let clientID: UUID?
        public let name: String
        public let recipients: [String]

        public init(account: String, clientID: UUID?, name: String, recipients: [String]) {
            self.account = account.lowercased()
            self.clientID = clientID
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.recipients = InvoiceTrial.normalized(recipients)
        }

        public var valid: Bool {
            clientID != nil && !name.isEmpty && !account.isEmpty && !recipients.isEmpty
                && Set(recipients).count == recipients.count
                && recipients.allSatisfy { email in
                    EmailAddress.isPlausible(email) && email != account
                        && email.range(of: #"^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$"#, options: .regularExpression) != nil
                }
        }
    }

    public struct Snapshot: Codable, Sendable {
        public let contact: Contact
        public let address: String
        public let total: Int
        public let number: Int
        public let subject: String
        public let pdfHash: String
        public let date: Date
        public let limit: Int
        public fileprivate(set) var reasons: [Reason]
        private let prices: [String]
        private let details: String

        public init(document: InvoiceDocument, contact: Contact, limit: Int, trusted: Bool,
                    addressConfirmed: Bool, duplicate: Bool, uncertain: Bool,
                    recordingsComplete: Bool, mediaComplete: Bool, pdf: Data,
                    hasNotes: Bool, otherWarnings: Bool) {
            self.contact = contact
            address = (document.jobAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            total = document.totalCents
            number = document.number
            subject = document.subject
            pdfHash = InvoiceTrial.digest(pdf)
            date = document.date
            self.limit = limit
            prices = document.lines.map { "\($0.quantity):\($0.hasPrice ? $0.unitPriceCents : -1)" }
            let descriptions = document.lines.map { [$0.description, $0.details ?? "", $0.group ?? ""] }
            details = InvoiceTrial.digest((try? JSONEncoder().encode(descriptions + [[document.jobTitle ?? "", document.contactName ?? ""]])) ?? Data())
            var flags: [Reason] = []
            if !contact.valid { flags.append(.recipient) }
            else if !trusted { flags.append(.untrusted) }
            if address.isEmpty || !addressConfirmed { flags.append(.address) }
            if total <= 0 || document.lines.isEmpty || document.lines.contains(where: {
                !$0.hasPrice || $0.unitPriceCents < 0 || $0.quantity <= 0
            }) { flags.append(.price) }
            if total > limit { flags.append(.limit) }
            if duplicate { flags.append(.duplicate) }
            if uncertain { flags.append(.uncertain) }
            if !recordingsComplete { flags.append(.recording) }
            if !mediaComplete || !pdf.starts(with: Data("%PDF-".utf8)) { flags.append(.media) }
            if hasNotes { flags.append(.notes) }
            if otherWarnings { flags.append(.other) }
            reasons = flags
        }

        func changes(from old: Snapshot) -> Set<Change> {
            var result = Set<Change>()
            if contact != old.contact { result.insert(.recipients) }
            if address != old.address { result.insert(.address) }
            if total != old.total || prices != old.prices { result.insert(.price) }
            if details != old.details { result.insert(.content) }
            return result
        }
    }

    public enum Outcome: String, Codable, CaseIterable, Sendable {
        case draft = "Awaiting Gmail"
        case deleted = "Draft removed"
        case unverified = "Sent copy unverified"
        case matched = "Recipients and PDF match"
        case different = "Sent copy differs"
    }

    public struct Entry: Codable, Identifiable, Sendable {
        public let id: UUID
        public let monthly: Bool
        public let first: Snapshot
        public fileprivate(set) var latest: Snapshot
        public fileprivate(set) var changes: Set<Change> = []
        public fileprivate(set) var outcome: Outcome = .draft
        public fileprivate(set) var threadID: String
        public fileprivate(set) var draftID: String
        public fileprivate(set) var messageID: String?
        public fileprivate(set) var sentAt: Date?
        public fileprivate(set) var previouslySent = false
        public fileprivate(set) var revisions = 0

        public var passed: Bool { first.reasons.isEmpty }
        public var unchanged: Bool { outcome == .matched && changes.isEmpty && !previouslySent }
    }

    public private(set) var entries: [Entry] = []
    public private(set) var trusted: Set<Contact> = []
    public init() {}

    public static func digest(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }

    public static func normalized(_ emails: [String]) -> [String] {
        emails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.sorted()
    }

    public mutating func record(id: UUID, monthly: Bool, snapshot: Snapshot, threadID: String, draftID: String,
                                replacedMissing: Bool = false) {
        var snapshot = snapshot
        if (replacedMissing || threadID.isEmpty || draftID.isEmpty) && !snapshot.reasons.contains(.uncertain) {
            snapshot.reasons.append(.uncertain)
        }
        if let i = entries.firstIndex(where: { $0.id == id && $0.first.contact.account == snapshot.contact.account }) {
            var entry = entries[i]
            entry.changes.formUnion(snapshot.changes(from: entry.latest))
            entry.previouslySent = entry.previouslySent || entry.sentAt != nil
            entry.latest = snapshot
            entry.revisions += 1
            entry.outcome = .draft
            entry.threadID = threadID
            entry.draftID = draftID
            entry.sentAt = nil
            entry.messageID = nil
            entries[i] = entry
        } else {
            entries.append(Entry(id: id, monthly: monthly, first: snapshot, latest: snapshot, threadID: threadID, draftID: draftID))
        }
    }

    public mutating func close(id: UUID, draftID: String, account: String, sentAt: Date?, messageID: String? = nil) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.draftID == draftID &&
            $0.latest.contact.account == account.lowercased() && $0.outcome == .draft }) else { return }
        entries[i].messageID = messageID
        entries[i].sentAt = sentAt
        entries[i].outcome = sentAt == nil ? .deleted : .unverified
    }

    /// A changed PDF alone can't tell us which field changed. Don't invent a price or address edit.
    public mutating func compare(_ entry: Entry, recipients: [String], pdf: Data?) {
        guard let i = entries.firstIndex(where: { $0.id == entry.id && $0.draftID == entry.draftID &&
            $0.latest.contact == entry.latest.contact && $0.revisions == entry.revisions && $0.outcome == .unverified }) else { return }
        var changes = Set<Change>()
        if Self.normalized(recipients) != entry.latest.contact.recipients { changes.insert(.recipients) }
        if let pdf, Self.digest(pdf) != entry.latest.pdfHash { changes.insert(.pdf) }
        entries[i].changes.formUnion(changes)
        if !changes.isEmpty { entries[i].outcome = .different }
        else if pdf?.starts(with: Data("%PDF-".utf8)) == true && !recipients.isEmpty { entries[i].outcome = .matched }
    }

    public func duplicate(number: Int, id: UUID, account: String) -> Bool {
        entries.contains { $0.latest.contact.account == account.lowercased() && $0.latest.number == number &&
            ($0.id != id || $0.sentAt != nil || $0.previouslySent) }
    }

    public mutating func verify(_ contact: Contact) {
        guard contact.valid, entries.contains(where: { $0.latest.contact == contact && $0.outcome == .matched }) else { return }
        trusted.insert(contact)
    }

    public mutating func revoke(_ contact: Contact) { trusted.remove(contact) }
}

extension GmailPart {
    public var invoicePDFs: [GmailPart] {
        let own = mimeType?.lowercased() == "application/pdf" || filename?.lowercased().hasSuffix(".pdf") == true
        return (own ? [self] : []) + (parts ?? []).flatMap(\.invoicePDFs)
    }

    /// Include every visible recipient. Never silently drop an unparseable mailbox.
    public var trialRecipients: [String]? {
        var recipients: [String] = []
        for header in headers ?? [] where ["to", "cc", "bcc"].contains(header.name.lowercased()) {
            for mailbox in MailParticipants.splitAddresses(header.value) {
                let addresses = MailParticipants.parse(headers: [mailbox]).people.flatMap(\.emails)
                guard addresses.count == 1, EmailAddress.isPlausible(addresses.first) else { return nil }
                recipients += addresses
            }
        }
        return recipients.isEmpty ? nil : recipients
    }
}
