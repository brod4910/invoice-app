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
    var statusRaw: String = JobStatus.draft.rawValue
    var client: Client?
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

    /// The job's address, or the client's address if the job has none.
    var displayAddress: String {
        if !address.isEmpty { return address }
        return client?.address ?? ""
    }

    /// The invoice drafted for this job, if any (one per job; re-drafting updates it).
    var latestInvoice: Invoice? { invoices.max { $0.updatedAt < $1.updatedAt } }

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

    var guidedKind: GuidedAnswer.Kind? { GuidedAnswer.Kind(rawValue: guidedKindRaw) }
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
    var createdAt: Date = Date()
    var totalCents: Int = 0
    /// What the drafted invoice contained, to tell when the job has changed since.
    var fingerprint: String = ""
    var updatedAt: Date = Date()

    init(number: Int, sentTo: String, gmailDraftID: String, totalCents: Int) {
        self.number = number
        self.sentTo = sentTo
        self.gmailDraftID = gmailDraftID
        self.totalCents = totalCents
        self.createdAt = Date()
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
