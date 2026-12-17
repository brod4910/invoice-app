import Foundation
import InvoiceCore
import Observation
import PDFKit
import SwiftData

/// Independent of SwiftData so deleting a job cannot erase a trial result.
@MainActor @Observable
final class InvoiceTrialStore {
    static let shared = InvoiceTrialStore()
    static let limitKey = "invoiceTrial.limitDollars"
    static let defaultLimit = 1000

    private(set) var trial = InvoiceTrial()
    private(set) var error: String?
    private(set) var checking = false
    private var readable = true
    private let url = URL.applicationSupportDirectory.appendingPathComponent("invoice-trial-v1.json")

    private init() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { trial = try JSONDecoder().decode(InvoiceTrial.self, from: Data(contentsOf: url)) }
        catch {
            readable = false
            self.error = "The saved trial could not be read. The original file has been preserved."
        }
    }

    private func save() {
        guard readable else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(trial).write(to: url, options: [.atomic, .completeFileProtection])
            error = nil
        } catch {
            self.error = "Trial results could not be saved on this phone."
        }
    }

    func trust(_ contact: InvoiceTrial.Contact, enabled: Bool) {
        if enabled { trial.verify(contact) } else { trial.revoke(contact) }
        save()
    }

    func snapshot(doc: InvoiceDocument, client: Client?, account: String, recipients: [String],
                  jobs: [Job], property: ClientProperty?, invoiceID: UUID, sent: Bool, uncertain: Bool,
                  media: [JobMedia], photos: [MIMEMessage.Attachment], links: [MediaLink], pdf: Data,
                  otherWarnings: Bool, context: ModelContext) -> InvoiceTrial.Snapshot {
        let contact = InvoiceTrial.Contact(account: account, clientID: client?.id, name: doc.clientName, recipients: recipients)
        let address = doc.jobAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let knownProperty = property.map {
            !$0.address.isEmpty && $0.client?.id == client?.id &&
                (address == MonthlyInvoiceBuilder.address(of: $0) || AddressMatching.normalize(address) == AddressMatching.normalize($0.address))
        } ?? false
        let previouslyMatched = trial.trusted.contains(contact) && trial.entries.contains {
            $0.outcome == .matched && $0.latest.contact == contact && $0.latest.address == address
        }
        let confirmed = (knownProperty || previouslyMatched) && !jobs.contains { $0.needsAddressCheck || $0.needsPropertyChoice }
        let number = doc.number
        let existing = try? context.fetch(FetchDescriptor<Invoice>(predicate: #Predicate { $0.number == number }))
        let months = try? context.fetch(FetchDescriptor<MonthlyInvoice>(predicate: #Predicate { $0.number == number }))
        let duplicate = sent || trial.duplicate(number: number, id: invoiceID, account: account)
            || existing?.contains(where: { $0.id != invoiceID || $0.isSent }) == true
            || months?.contains(where: { $0.id != invoiceID || $0.sent }) == true
        let complete = photos.count + links.count == media.count && photos.allSatisfy { !$0.data.isEmpty }
            && links.allSatisfy { URL(string: $0.url)?.scheme == "https" } && (PDFDocument(data: pdf)?.pageCount ?? 0) > 0
        let limit = UserDefaults.standard.object(forKey: Self.limitKey) as? Int ?? Self.defaultLimit
        return InvoiceTrial.Snapshot(document: doc, contact: contact, limit: max(0, min(1_000_000, limit)) * 100,
                                     trusted: trial.trusted.contains(contact), addressConfirmed: confirmed,
                                     duplicate: duplicate, uncertain: uncertain || existing == nil || months == nil,
                                     recordingsComplete: jobs.flatMap(\.recordings).allSatisfy { $0.state == .done },
                                     mediaComplete: complete, pdf: pdf,
                                     hasNotes: jobs.contains { !$0.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                                     otherWarnings: otherWarnings)
    }

    func record(_ snapshot: InvoiceTrial.Snapshot, id: UUID, monthly: Bool, result: GmailClient.DraftResult) {
        let missing: Bool
        if case .created(_, _, true) = result { missing = true } else { missing = false }
        trial.record(id: id, monthly: monthly, snapshot: snapshot, threadID: result.threadID, draftID: result.id,
                     replacedMissing: missing)
        save()
    }

    func observe(_ state: GmailClient.SendState, id: UUID, draftID: String, account: String?) {
        guard let account else { return }
        switch state {
        case .waiting: return
        case .deleted: trial.close(id: id, draftID: draftID, account: account, sentAt: nil)
        case .sent(let date, let messageID):
            trial.close(id: id, draftID: draftID, account: account, sentAt: date, messageID: messageID)
        }
        save()
    }

    func comparePending(gmail: GmailClient, context: ModelContext, retry: Bool = false) async {
        guard !checking, let account = gmail.signedInEmail?.lowercased() else { return }
        checking = true
        defer { checking = false }
        let pending = trial.entries.reversed().filter {
            $0.latest.contact.account == account && $0.outcome == .unverified &&
                (retry || ($0.sentAt ?? .distantPast) > Date().addingTimeInterval(-86400))
        }
        for entry in pending {
            guard gmail.signedInEmail?.lowercased() == account else { return }
            guard let copy = try? await gmail.trialCopy(entry) else { continue }
            guard gmail.signedInEmail?.lowercased() == account else { return }
            trial.compare(entry, recipients: copy.recipients, pdf: copy.pdf)
            save()
            if let verified = trial.entries.first(where: { $0.id == entry.id && $0.draftID == entry.draftID && $0.latest.contact.account == account }) {
                // The history scan also covers invoices that predate the trial or need a retry.
                try? SentPropertyImport.learn(verified, context: context)
            }
        }
    }
}
