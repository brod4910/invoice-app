import Foundation
import InvoiceCore
import SwiftData

/// Rebuilds jobs from the drafts the app left in Gmail, e.g. after moving to a new phone or a
/// new version of the app. Each job comes from its job-record draft (client, address, date,
/// items, what was said, notes); the invoice draft next to it says who it's addressed to and is
/// linked again, so "Update invoice in Gmail" edits it instead of making a second one.
/// Read-only in Gmail. Photos, videos and item details aren't in the drafts' text, so they
/// don't come back.
@MainActor
enum GmailRestore {
    struct Outcome {
        var restored = 0
        /// Already in the app (same invoice number).
        var alreadyHere = 0
    }

    static func restore(since: Date, ownEmail: String?, context: ModelContext) async throws -> Outcome {
        let token = try await GoogleAuth.shared.validAccessToken()
        let day = DateFormatter()
        day.dateFormat = "yyyy/MM/dd"
        day.locale = Locale(identifier: "en_US_POSIX")
        let after = day.string(from: since)

        // Job records and invoices among the drafts, by invoice number.
        var records: [Int: (draftID: String, record: JobRecord)] = [:]
        var invoices: [Int: (draftID: String, to: [String], updated: Date)] = [:]
        for draftID in try await draftIDs(query: "after:\(after) subject:Invoice", token: token) {
            guard let draft = try await message(path: "drafts/\(draftID)", token: token) else { continue }
            if let record = JobRecord.parse(subject: draft.subject, text: draft.text) {
                // Several drafts for one number (shouldn't happen): Gmail lists newest first; keep that.
                if records[record.invoiceNumber] == nil { records[record.invoiceNumber] = (draftID, record) }
            } else if let number = JobRecord.invoiceNumber(inInvoiceSubject: draft.subject), invoices[number] == nil {
                invoices[number] = (draftID, emails(in: draft.to), draft.date)
            }
        }

        let existing = Set(((try? context.fetch(FetchDescriptor<Invoice>())) ?? []).map(\.number))
        let skip = Set([ownEmail, BusinessSettings.recordEmail].compactMap { $0?.lowercased() })
        var outcome = Outcome()
        for (number, found) in records.sorted(by: { $0.key < $1.key }) {
            if existing.contains(number) { outcome.alreadyHere += 1; continue }
            let invoiceDraft = invoices[number]
            var sentTo: [String] = []
            var sentAt: Date?
            if invoiceDraft == nil {
                // No invoice draft left: it was probably sent. Find who it went to, and when.
                if let sent = try await sentInvoice(number: number, token: token) {
                    sentTo = sent.to
                    sentAt = sent.date
                }
            }
            let recipients = (invoiceDraft?.to ?? sentTo).filter { !skip.contains($0.lowercased()) }
            rebuild(found.record, account: ownEmail ?? "", recordDraftID: found.draftID, invoiceDraftID: invoiceDraft?.draftID ?? "",
                    sentAt: invoiceDraft == nil ? sentAt : nil, recipients: recipients,
                    updated: invoiceDraft?.updated ?? Date(), context: context)
            outcome.restored += 1
        }

        // Never hand out a number that's already on an invoice.
        if let highest = records.keys.max(), highest >= BusinessSettings.nextInvoiceNumber {
            BusinessSettings.nextInvoiceNumber = highest + 1
        }
        try? context.save()
        return outcome
    }

    private static func rebuild(_ record: JobRecord, account: String, recordDraftID: String, invoiceDraftID: String, sentAt: Date?,
                                recipients: [String], updated: Date, context: ModelContext) {
        let job = Job(jobDate: record.jobDate)
        context.insert(job)
        job.address = record.address
        job.notes = record.notes

        if !record.clientName.isEmpty {
            let clients = (try? context.fetch(FetchDescriptor<Client>())) ?? []
            let client = clients.first { ClientMatching.normalize($0.name) == ClientMatching.normalize(record.clientName) }
                ?? { let new = Client(name: record.clientName); context.insert(new); return new }()
            if client.email.isEmpty, let first = recipients.first {
                client.email = first
                client.otherEmails = Array(recipients.dropFirst())
            }
            job.client = client
        }

        for (index, item) in record.items.enumerated() {
            let line = LineItem(description: item.description, quantity: item.quantity,
                                unitPriceCents: item.unitPriceCents, sortIndex: index)
            context.insert(line)
            line.job = job
        }
        // What was said, as finished recordings without audio, so the job record keeps it.
        for entry in record.said {
            let recording = Recording(fileName: "restored-\(UUID().uuidString).m4a", duration: 0)
            context.insert(recording)
            recording.transcript = entry.text
            recording.recordedAt = entry.at
            recording.state = .done
            recording.job = job
        }

        let invoice = Invoice(number: record.invoiceNumber, sentTo: recipients.joined(separator: ", "),
                              gmailDraftID: invoiceDraftID, totalCents: job.totalCents)
        context.insert(invoice)
        invoice.job = job
        invoice.recordDraftID = recordDraftID
        invoice.draftAccount = account
        invoice.updatedAt = updated
        invoice.fingerprint = InvoiceBuilder.fingerprint(for: job)
        invoice.sentAt = sentAt
        job.status = invoiceDraftID.isEmpty && sentAt == nil ? .draft : .invoiced
    }

    // MARK: Gmail

    private static func draftIDs(query: String, token: String) async throws -> [String] {
        var ids: [String] = []
        var pageToken: String?
        repeat {
            var list = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/drafts")!
            list.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: "100")]
            if let pageToken { list.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let page: DraftList = try await get(list.url!, token: token)
            ids += (page.drafts ?? []).map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil && ids.count < 1000
        return ids
    }

    /// Who an already-sent invoice went to and when, from Sent mail.
    private static func sentInvoice(number: Int, token: String) async throws -> (to: [String], date: Date)? {
        var list = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        let subject = "Invoice #\(String(format: "%04d", number))"
        list.queryItems = [URLQueryItem(name: "q", value: "in:sent subject:\"\(subject)\""),
                           URLQueryItem(name: "maxResults", value: "5")]
        let page: MessageList = try await get(list.url!, token: token)
        for ref in page.messages ?? [] {
            if let sent = try await message(path: "messages/\(ref.id)", token: token), sent.subject.hasPrefix(subject) {
                return (emails(in: sent.to), sent.date)
            }
        }
        return nil
    }

    private struct Mail {
        var subject: String
        var to: String
        var text: String
        var date: Date
    }

    /// One message (or a draft's message) with its subject, To line and plain-text body.
    private static func message(path: String, token: String) async throws -> Mail? {
        var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!
        url.queryItems = [URLQueryItem(name: "format", value: "full")]
        let response: MessageResponse = try await get(url.url!, token: token)
        guard let message = response.message ?? response.asMessage else { return nil }
        let headers = message.payload?.headers ?? []
        func header(_ name: String) -> String { headers.first { $0.name.lowercased() == name }?.value ?? "" }
        let millis = Double(message.internalDate ?? "") ?? 0
        return Mail(subject: header("subject"), to: header("to"),
                    text: message.payload.flatMap(plainText) ?? "",
                    date: Date(timeIntervalSince1970: millis / 1000))
    }

    /// The first text/plain part, decoded.
    private static func plainText(_ part: Part) -> String? {
        if part.mimeType == "text/plain", let data = part.body?.data, let decoded = base64URL(data) {
            return String(decoding: decoded, as: UTF8.self)
        }
        for child in part.parts ?? [] {
            if let text = plainText(child) { return text }
        }
        return nil
    }

    private static func base64URL(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    private static func emails(in header: String) -> [String] {
        MailParticipants.parse(headers: [header]).people.flatMap(\.emails)
    }

    private static func get<T: Decodable>(_ url: URL, token: String) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw GmailClient.GmailError.needsSignIn }
        guard (200..<300).contains(status) else { throw RestoreError.failed(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    enum RestoreError: LocalizedError {
        case failed(Int)
        var errorDescription: String? {
            switch self {
            case .failed(let code): "Gmail didn't answer as expected (\(code)). Try again in a moment."
            }
        }
    }

    private struct DraftList: Decodable {
        struct Ref: Decodable { let id: String }
        let drafts: [Ref]?
        let nextPageToken: String?
    }

    private struct MessageList: Decodable {
        struct Ref: Decodable { let id: String }
        let messages: [Ref]?
    }

    private final class Part: Decodable {
        struct Body: Decodable { let data: String? }
        struct Header: Decodable { let name: String; let value: String }
        let mimeType: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Part]?
    }

    private struct Message: Decodable {
        let payload: Part?
        let internalDate: String?
    }

    /// A draft wraps its message; a message is returned bare.
    private struct MessageResponse: Decodable {
        let message: Message?
        let payload: Part?
        let internalDate: String?
        var asMessage: Message? { payload.map { Message(payload: $0, internalDate: internalDate) } }
    }
}
