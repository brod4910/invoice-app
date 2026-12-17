import Foundation
import InvoiceCore
import Observation
import PDFKit
import SwiftData

/// Only reads sent invoices. The cursor belongs to the signed-in mailbox, not the phone.
@MainActor @Observable
final class SentPropertyImport {
    static let shared = SentPropertyImport()
    private(set) var running = false
    private(set) var checked = 0
    private(set) var added = 0
    private(set) var skipped = 0
    private(set) var status: String?
    private(set) var mailbox: String?
    private var lastAttempt: Date?

    private struct Page: Decodable {
        struct Ref: Decodable { let id: String }
        var messages: [Ref]?
        var nextPageToken: String?
    }
    private struct Mail: Decodable {
        var labelIds: [String]?
        var payload: GmailPart?
    }
    private struct File: Decodable { let data: String? }

    /// A matched trial copy proves the client, recipients and exact PDF, including when
    /// the job has been edited locally since the draft was made.
    static func learn(_ entry: InvoiceTrial.Entry, context: ModelContext) throws {
        let snapshot = entry.latest
        guard entry.outcome == .matched, !entry.monthly,
              let id = snapshot.contact.clientID,
              let address = SentProperty.street(snapshot.address, excluding: BusinessSettings.address) else { return }
        let clients = try context.fetch(FetchDescriptor<Client>())
        guard let client = clients.first(where: { $0.id == id }),
              client.name.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot.contact.name,
              InvoiceTrial.normalized(client.invoiceEmails) == snapshot.contact.recipients else { return }
        _ = try add(address, to: client, context: context)
    }

    /// Link existing jobs without changing their invoice, address or monthly charges.
    @discardableResult
    static func add(_ address: String, to client: Client, context: ModelContext) throws -> Bool {
        guard !client.isDeleted, client.modelContext != nil, !client.name.isEmpty else { return false }
        let saved = client.properties.filter { !$0.isGone }.map(\.address)
        guard !PropertyCatalog.unsaved([address], saved: saved).isEmpty else { return false }
        let property = ClientProperty(address: address)
        context.insert(property)
        property.client = client
        let matches = client.jobs.filter {
            !$0.isGone && $0.property == nil && $0.monthlyInvoice == nil && !$0.isProcessing &&
                PropertyCatalog.matchingIndices($0.address, in: saved + [address]) == [saved.count]
        }
        for job in matches { job.property = property }
        do { try context.save() } catch {
            for job in matches { job.property = nil }
            context.delete(property)
            throw error
        }
        return true
    }

    func scan(gmail: GmailClient, context: ModelContext, all: Bool = false) async {
        guard !running, let account = gmail.signedInEmail?.lowercased(), !account.isEmpty else { return }
        if !all, mailbox == account, let lastAttempt, Date().timeIntervalSince(lastAttempt) < 900 { return }
        let key = "sentProperties.v1." + account
        let start = Date()
        let partialKey = key + ".progress"
        let defaults = UserDefaults.standard
        var progress = SentProperty.Progress()
        if !all, let data = defaults.data(forKey: partialKey),
           let saved = try? JSONDecoder().decode(SentProperty.Progress.self, from: data) {
            progress = saved
        } else if all {
            defaults.removeObject(forKey: partialKey)
        }
        let since = all || progress.fullScan ? 0 : defaults.integer(forKey: key)
        progress.fullScan = since == 0
        var finished = false
        func checkpoint() {
            if let data = try? JSONEncoder().encode(progress) { defaults.set(data, forKey: partialKey) }
        }
        defer {
            if finished { defaults.removeObject(forKey: partialKey) }
            else { checkpoint() }
            if Task.isCancelled { lastAttempt = nil }
        }
        running = true
        mailbox = account
        lastAttempt = start
        checked = progress.checked
        added = progress.added
        skipped = progress.skipped
        status = nil
        defer { running = false }
        do {
            let clients = try context.fetch(FetchDescriptor<Client>())
            let emails = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0.invoiceEmails) })
            guard emails.values.contains(where: { !$0.isEmpty }) else {
                status = "Add an email to an existing client first."
                return
            }
            var query = "in:sent {subject:invoice subject:invoices filename:invoice} -subject:\"Job record\""
            if since > 0 { query += " after:\(since - 300)" }
            var pageToken: String?
            repeat {
                var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: "100")]
                if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
                let page: Page = try await get("messages", items: items)
                for ref in page.messages ?? [] where !progress.contains(ref.id) {
                    try Task.checkCancellation()
                    guard gmail.signedInEmail?.lowercased() == account else { return }
                    let result = try await process(ref.id, account: account, emails: emails, clients: clients,
                                                   gmail: gmail, context: context)
                    progress.record(ref.id, result: result)
                    checked = progress.checked
                    added = progress.added
                    skipped = progress.skipped
                    if checked.isMultiple(of: 25) { checkpoint() }
                }
                pageToken = page.nextPageToken
            } while pageToken != nil
            try Task.checkCancellation()
            guard gmail.signedInEmail?.lowercased() == account else { return }
            finished = true
            defaults.set(Int(start.timeIntervalSince1970), forKey: key)
            status = "Checked \(checked) messages. Added \(added) properties. Skipped \(skipped) unclear matches."
        } catch is CancellationError {
            lastAttempt = nil
            status = "Stopped. Saved properties are kept."
        } catch {
            status = "Stopped after \(checked) messages. Added \(added) properties. \(error.localizedDescription)"
        }
    }

    private func process(_ messageID: String, account: String, emails: [UUID: [String]], clients: [Client],
                         gmail: GmailClient, context: ModelContext) async throws -> SentProperty.Progress.Result {
        let mail: Mail = try await get("messages/\(messageID)", items: [URLQueryItem(name: "format", value: "full")])
        guard mail.labelIds?.contains("SENT") == true, mail.labelIds?.contains("DRAFT") != true,
              let part = mail.payload, let recipients = part.trialRecipients,
              let id = SentProperty.clientID(recipients: recipients, emails: emails, own: account),
              let client = clients.first(where: { $0.id == id }),
              let address = try await address(part, messageID: messageID) else { return .skipped }
        try Task.checkCancellation()
        guard gmail.signedInEmail?.lowercased() == account else { throw CancellationError() }
        guard client.modelContext != nil, client.invoiceEmails == emails[id] else { return .skipped }
        return try Self.add(address, to: client, context: context) ? .added : .known
    }

    private func address(_ part: GmailPart, messageID: String) async throws -> String? {
        let files = part.invoicePDFs
        let subject = part.header("Subject") ?? ""
        guard SentProperty.isInvoice(subject: subject, filenames: files.compactMap(\.filename)), files.count <= 1 else { return nil }
        if let value = SentProperty.address(in: part.text, excluding: BusinessSettings.address) { return value }
        // Older templates sometimes have a labeled job location only in the PDF.
        guard let body = files.first?.body, (body.size ?? 0) <= 8_000_000 else { return nil }
        var encoded = body.data
        if let attachment = body.attachmentId {
            let file: File = try await get("messages/\(messageID)/attachments/\(attachment)")
            encoded = file.data
        }
        guard let encoded, let data = MailText.base64URLData(encoded), let document = PDFDocument(data: data),
              document.pageCount <= 12, let text = document.string else { return nil }
        return SentProperty.address(in: text, excluding: BusinessSettings.address)
    }

    private func get<T: Decodable>(_ path: String, items: [URLQueryItem] = []) async throws -> T {
        try Task.checkCancellation()
        var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!
        if !items.isEmpty { url.queryItems = items }
        let token = try await GoogleAuth.shared.validAccessToken()
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw GmailClient.GmailError.needsSignIn }
        guard status == 200 else { throw GmailRestore.RestoreError.failed(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
