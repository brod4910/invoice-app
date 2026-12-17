import Foundation
import SwiftData
import InvoiceCore

@Model
final class Client {
    var id: UUID = UUID()
    var name: String = ""
    var email: String = ""
    var phone: String = ""
    var address: String = ""
    /// More people who get this client's invoices (e.g. a property manager and the owner).
    var otherEmails: [String] = []
    @Relationship(inverse: \Job.client) var jobs: [Job] = []
    /// The places Dad works for this client. Those with monthly charges get a monthly invoice.
    @Relationship(deleteRule: .cascade, inverse: \ClientProperty.client) var properties: [ClientProperty] = []

    var sortedProperties: [ClientProperty] {
        properties.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Everyone the invoice goes to: the main email first, then the others.
    var invoiceEmails: [String] {
        ([email] + otherEmails)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    init(name: String, email: String = "", phone: String = "", address: String = "") {
        self.name = name
        self.email = email
        self.phone = phone
        self.address = address
    }
}

enum JobStatus: String, Codable, CaseIterable {
    case draft, ready, invoiced

    var label: String {
        switch self {
        case .draft: "Needs review"
        case .ready: "Ready"
        case .invoiced: "Invoiced"
        }
    }
}

@Model
final class Job {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var jobDate: Date = Date()
    var title: String = ""
    var address: String = ""
    var notes: String = ""
    /// The spoken client name when it couldn't be matched to one past client (ambiguous).
    /// Non-empty means the job screen asks "Which client is this?".
    var clientNameHint: String = ""
    /// Set when a spoken address matching no known place couldn't be confirmed on Apple Maps,
    /// or fits more than one real address. The job screen asks to check it.
    var addressNeedsCheck: Bool = false
    /// The real addresses Apple Maps found for it, when more than one fits.
    var addressChoices: [String] = []
    var statusRaw: String = JobStatus.draft.rawValue
    var client: Client?
    /// Where the work was, when it's one of the client's known places.
    var property: ClientProperty?
    /// The monthly invoice this job's items went on (only for properties billed monthly).
    var monthlyInvoice: MonthlyInvoice?
    /// Dad said this work at a monthly property gets its own invoice, not the monthly one.
    var ownInvoice: Bool = false
    @Relationship(deleteRule: .cascade, inverse: \Recording.job) var recordings: [Recording] = []
    @Relationship(deleteRule: .cascade, inverse: \LineItem.job) var items: [LineItem] = []
    @Relationship(deleteRule: .cascade, inverse: \Invoice.job) var invoices: [Invoice] = []
    @Relationship(deleteRule: .cascade, inverse: \JobMedia.job) var media: [JobMedia] = []

    init(jobDate: Date = Date()) {
        self.jobDate = jobDate
        self.createdAt = Date()
    }

    var status: JobStatus {
        get { JobStatus(rawValue: statusRaw) ?? .draft }
        set { statusRaw = newValue.rawValue }
    }

    var sortedItems: [LineItem] { items.sorted { $0.sortIndex < $1.sortIndex } }
    var sortedRecordings: [Recording] { recordings.sorted { $0.recordedAt < $1.recordedAt } }

    /// Calculated, never stored, so it can't drift from the line items.
    var totalCents: Int { items.reduce(0) { $0 + $1.totalCents } }

    var hasMissingPrices: Bool { items.contains { $0.unitPriceCents == nil } }

    var displayTitle: String {
        if let name = client?.name, !name.isEmpty { return name }
        if !clientNameHint.isEmpty { return clientNameHint }
        if !title.isEmpty { return title }
        return "New job"
    }

    /// The job's address, or the property's or client's address if the job has none.
    var displayAddress: String {
        if !address.isEmpty { return address }
        if let property, !property.address.isEmpty { return property.address }
        return client?.address ?? ""
    }

    /// True when this job's items go on its property's monthly invoice instead of their own.
    /// Jobs from before monthly billing started, or already invoiced on their own, never do.
    var goesOnMonthlyInvoice: Bool {
        if monthlyInvoice != nil { return true }
        guard let property, property.billsMonthly, !ownInvoice, invoices.isEmpty else { return false }
        return jobDate >= property.billingStart
    }

    /// The client has monthly properties but it isn't clear whether, or at which, this work was.
    var needsPropertyChoice: Bool {
        guard property == nil, !ownInvoice, let client else { return false }
        return client.properties.contains(where: \.billsMonthly)
    }

    /// The invoice drafted for this job, if any (one per job; re-drafting updates it).
    var latestInvoice: Invoice? { invoices.max { $0.updatedAt < $1.updatedAt } }

    /// The address was spoken, isn't a known place, and Apple Maps couldn't settle it.
    var needsAddressCheck: Bool { addressNeedsCheck && property == nil && !address.isEmpty }

    var needsClientChoice: Bool { client == nil && !clientNameHint.isEmpty }

    var isProcessing: Bool { recordings.contains { $0.state == .transcribing || $0.state == .extracting } }

    /// True when only silence was recorded: nothing heard, nothing typed, nothing invoiced.
    var isEmpty: Bool { recordings.isEmpty && items.isEmpty && invoices.isEmpty && media.isEmpty }

    var sortedMedia: [JobMedia] { media.sorted { $0.addedAt < $1.addedAt } }

    /// True once the job has been deleted, so screens holding on to it can let go.
    var isGone: Bool { isDeleted || modelContext == nil }
}

enum RecordingState: String, Codable {
    case recorded, transcribing, extracting, done, failed
}

@Model
final class Recording {
    var id: UUID = UUID()
    var job: Job?
    /// File name inside the app's Documents/Recordings folder.
    var fileName: String = ""
    var transcript: String = ""
    var recordedAt: Date = Date()
    var duration: TimeInterval = 0
    var stateRaw: String = RecordingState.recorded.rawValue
    var lastError: String = ""
    /// Set when this clip answered one of the recorder's questions: "client" or "address".
    var guidedKindRaw: String = ""
    /// Set when this clip was recorded with "Fix by talking": the recording it corrects.
    /// Once this one is written up, it overwrites what that one set and the old one is removed.
    var replacesRecordingID: UUID?
    /// Set when this clip says one item again (tapped on the job screen): only that item changes.
    var fixesItemID: UUID?
    /// Reviewer notes from reading this recording, as last written. The job's notes are made
    /// from these, so a recording that is replaced or deleted takes its notes with it.
    var notes: String = ""
    /// Set when this isn't a recording but written text: the Gmail id of an email Dad chose to
    /// use ("Found an email…"), or "shared" for text shared into the app with the Share button.
    /// Its transcript is the text itself, written up the same way as a recording.
    var sourceEmailID: String = ""

    init(fileName: String, duration: TimeInterval) {
        self.fileName = fileName
        self.duration = duration
        self.recordedAt = Date()
    }

    var state: RecordingState {
        get { RecordingState(rawValue: stateRaw) ?? .recorded }
        set { stateRaw = newValue.rawValue }
    }

    var fileURL: URL { AudioStorage.directory.appendingPathComponent(fileName) }

    // Keep the intent across retries, even if the original job came from email.
    var correctsAddress: Bool { guidedKindRaw == "addressCorrection" }
    var requestedAddressChange: String? {
        guard !isWritten, guidedKind == nil, fixesItemID == nil else { return nil }
        return GuidedAnswer.requestedAddressChange(in: transcript)
    }
    var guidedKind: GuidedAnswer.Kind? { correctsAddress ? .address : GuidedAnswer.Kind(rawValue: guidedKindRaw) }

    /// Written text (an email or something shared), not something Dad said.
    var isWritten: Bool { !sourceEmailID.isEmpty }
}

@Model
final class LineItem {
    var id: UUID = UUID()
    var job: Job?
    var itemDescription: String = ""
    var details: String = ""
    var quantity: Double = 1
    /// nil means Dad didn't say a price; the UI flags it.
    var unitPriceCents: Int?
    var sortIndex: Int = 0
    var sourceRecordingID: UUID?
    /// The unit or apartment the work was in ("2B"); empty for the whole property.
    var unitLabel: String = ""

    init(description: String, details: String = "", quantity: Double = 1, unitPriceCents: Int?, sortIndex: Int, sourceRecordingID: UUID? = nil) {
        self.itemDescription = description
        self.details = details
        self.quantity = quantity
        self.unitPriceCents = unitPriceCents
        self.sortIndex = sortIndex
        self.sourceRecordingID = sourceRecordingID
    }

    var totalCents: Int {
        guard let price = unitPriceCents else { return 0 }
        return Money.lineTotal(quantity: quantity, unitPriceCents: price)
    }
}

@Model
final class Invoice {
    var id: UUID = UUID()
    var job: Job?
    var number: Int = 0
    var sentTo: String = ""
    var gmailDraftID: String = ""
    /// The private job-record draft (transcripts and notes) made next to the invoice.
    var recordDraftID: String = ""
    var recordThreadID: String = ""
    var draftAccount: String = ""
    var createdAt: Date = Date()
    var totalCents: Int = 0
    /// What the drafted invoice contained, to tell when the job has changed since.
    var fingerprint: String = ""
    var updatedAt: Date = Date()
    /// The Gmail conversation the invoice draft is in, to find it in Sent mail once it's sent.
    var gmailThreadID: String = ""
    /// When Dad sent the invoice from Gmail. Found by checking Gmail; nil while not sent.
    var sentAt: Date?

    init(number: Int, sentTo: String, gmailDraftID: String, totalCents: Int) {
        self.number = number
        self.sentTo = sentTo
        self.gmailDraftID = gmailDraftID
        self.totalCents = totalCents
        self.createdAt = Date()
    }

    var isSent: Bool { sentAt != nil }
    /// In Gmail drafts, waiting for Dad to press Send.
    var isWaitingToSend: Bool { !gmailDraftID.isEmpty && sentAt == nil }
}

/// A building or house Dad works at for a client, e.g. "Oak Apartments, 123 Oak St" with units
/// 1 to 6. If it has monthly charges, it gets one invoice on the last day of every month holding
/// those charges plus any extra work done there that month, split by unit.
@Model
final class ClientProperty {
    var id: UUID = UUID()
    var client: Client?
    /// Optional short name, e.g. "Oak Apartments".
    var name: String = ""
    var address: String = ""
    var unitNames: [String] = []
    /// The first month that gets a monthly invoice.
    var billingStart: Date = Date()
    var createdAt: Date = Date()
    @Relationship(deleteRule: .cascade, inverse: \MonthlyCharge.property) var monthlyCharges: [MonthlyCharge] = []
    @Relationship(deleteRule: .nullify, inverse: \Job.property) var jobs: [Job] = []
    @Relationship(deleteRule: .cascade, inverse: \MonthlyInvoice.property) var monthlyInvoices: [MonthlyInvoice] = []

    init(address: String, name: String = "") {
        self.address = address
        self.name = name
        self.createdAt = Date()
        self.billingStart = MonthlyBilling.monthStart(Date())
    }

    var billsMonthly: Bool { !monthlyCharges.isEmpty }

    var displayName: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (address.isEmpty ? "Property" : address) : n
    }

    var sortedCharges: [MonthlyCharge] {
        monthlyCharges.sorted { ($0.sortIndex, $0.id.uuidString) < ($1.sortIndex, $1.id.uuidString) }
    }

    var monthlyTotalCents: Int { monthlyCharges.reduce(0) { $0 + $1.totalCents } }

    func invoice(for month: Date) -> MonthlyInvoice? {
        let start = MonthlyBilling.monthStart(month)
        return monthlyInvoices.first { MonthlyBilling.monthStart($0.month) == start }
    }

    var isGone: Bool { isDeleted || modelContext == nil }
}

/// Something billed every month at a property, for the whole property or one unit.
@Model
final class MonthlyCharge {
    var id: UUID = UUID()
    var property: ClientProperty?
    var itemDescription: String = ""
    var details: String = ""
    var quantity: Double = 1
    var unitPriceCents: Int = 0
    /// Empty for the whole property.
    var unitLabel: String = ""
    var sortIndex: Int = 0

    init(description: String, details: String = "", quantity: Double = 1, unitPriceCents: Int, unitLabel: String = "", sortIndex: Int) {
        self.itemDescription = description
        self.details = details
        self.quantity = quantity
        self.unitPriceCents = unitPriceCents
        self.unitLabel = unitLabel
        self.sortIndex = sortIndex
    }

    var totalCents: Int { Money.lineTotal(quantity: quantity, unitPriceCents: unitPriceCents) }
}

/// One property's invoice for one month, once it has been put in Gmail (or skipped).
@Model
final class MonthlyInvoice {
    var id: UUID = UUID()
    var property: ClientProperty?
    /// The first moment of the month it covers.
    var month: Date = Date()
    var number: Int = 0
    var gmailDraftID: String = ""
    var recordDraftID: String = ""
    var sentTo: String = ""
    var totalCents: Int = 0
    var fingerprint: String = ""
    /// Dad chose not to bill this month (e.g. the contract was paused).
    var skipped: Bool = false
    /// The invoice was sent from Gmail, so it is final and is never redrafted.
    var sent: Bool = false
    /// When it was sent, once Gmail shows it in Sent mail (nil for ones marked sent before this was kept).
    var sentAt: Date?
    /// The Gmail conversation the draft is in, to find it in Sent mail once it's sent.
    var gmailThreadID: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    @Relationship(deleteRule: .nullify, inverse: \Job.monthlyInvoice) var jobs: [Job] = []

    init(month: Date) {
        self.month = MonthlyBilling.monthStart(month)
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    var monthName: String { MonthlyBilling.monthName(month) }

    /// In Gmail drafts, waiting for Dad to press Send.
    var isWaitingToSend: Bool { !gmailDraftID.isEmpty && !sent && !skipped }

    /// Not in Gmail: its draft was deleted without being sent. It keeps its number and gets
    /// drafted again like a new month.
    var isOpen: Bool { gmailDraftID.isEmpty && !sent && !skipped }
}

/// "Sent Dec 10", for status lines.
enum SentLabel {
    static func text(_ date: Date?) -> String {
        guard let date else { return "Sent" }
        return "Sent \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// A photo or video Dad added to a job. The file lives in Documents/Media.
@Model
final class JobMedia {
    var id: UUID = UUID()
    var job: Job?
    var fileName: String = ""
    /// "photo" or "video"
    var kind: String = "photo"
    var byteSize: Int = 0
    var addedAt: Date = Date()
    /// Set once a video (or an oversized photo) has been shared from Google Drive.
    var driveFileID: String = ""
    var driveLink: String = ""

    init(fileName: String, kind: String, byteSize: Int) {
        self.fileName = fileName
        self.kind = kind
        self.byteSize = byteSize
        self.addedAt = Date()
    }

    var isVideo: Bool { kind == "video" }
    var fileURL: URL { MediaStorage.directory.appendingPathComponent(fileName) }
    var mimeType: String { isVideo ? "video/mp4" : "image/jpeg" }
}

enum MediaStorage {
    static var directory: URL {
        let url = URL.documentsDirectory.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum AudioStorage {
    static var directory: URL {
        let url = URL.documentsDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
