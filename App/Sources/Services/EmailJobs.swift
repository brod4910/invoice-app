import Foundation
import InvoiceCore
import Observation
import SwiftData
import UIKit

/// Finds work requests in Dad's email, so a job can start from the email instead of from scratch.
///
/// Spam and unrelated mail are kept out in two steps. Only inbox mail from the last two weeks
/// from people Dad deals with is looked at: his clients' emails, everyone he has sent mail to
/// (the address book from his Sent mail), and himself (mail he forwarded to himself). Claude
/// (Sonnet) then reads those and keeps only real work requests. Each email is read once.
/// Nothing is ever sent or changed in Gmail; this only reads.
@MainActor
@Observable
final class EmailJobs {
    static let shared = EmailJobs()

    private(set) var state = EmailLeadState()
    private(set) var isScanning = false
    private var lastScan: Date?

    private static let lookBackQuery = "in:inbox newer_than:14d -in:chats"
    private static let listLimit = 150
    private static let batchSize = 20

    private var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("email-jobs.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(EmailLeadState.self, from: data) {
            state = saved
            state.collapseCopies()
        }
    }

    var leads: [EmailLead] { state.leads }

    func lead(for job: Job) -> EmailLead? {
        guard !job.isGone, job.status != .invoiced else { return nil }
        return state.lead(forJob: job.id, address: job.displayAddress, propertyID: job.property?.id)
    }

    // MARK: Dad's choices

    /// "Use it" on a job: the email's text is written up into the job's items and its photos are
    /// added. The email itself is kept with the job's record.
    func use(_ lead: EmailLead, on job: Job, processor: JobProcessor, context: ModelContext) async {
        processor.addWritten(lead.transcript(dateText: lead.date.formatted(date: .abbreviated, time: .shortened)),
                             source: lead.id, date: lead.date, to: job)
        state.remove(lead.id)
        save()
        await addPhotos(of: lead, to: job, context: context)
    }

    /// "Start a job" from the list on the home screen.
    func startJob(from lead: EmailLead, processor: JobProcessor, context: ModelContext) async -> Job {
        let job = Job()
        if let address = lead.jobAddress { job.address = address }
        context.insert(job)
        try? context.save()
        await use(lead, on: job, processor: processor, context: context)
        return job
    }

    /// "Not this job": not offered on this job again, but stays in the list for a new job.
    func decline(_ lead: EmailLead, for job: Job) {
        state.decline(lead.id, forJob: job.id)
        save()
    }

    /// "Not a job": removed from the list.
    func dismiss(_ lead: EmailLead) {
        state.remove(lead.id)
        save()
    }

    /// "Never from this sender".
    func mute(_ lead: EmailLead) {
        state.mute(lead.fromEmail)
        save()
    }

    var mutedSenders: [String] { state.mutedSenders.sorted() }

    func unmuteAll() {
        state.mutedSenders = []
        save()
    }

    /// Forgets everything, e.g. when signing out of Gmail.
    func clear() {
        state = EmailLeadState()
        lastScan = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: fileURL, options: .atomic) }
    }

    // MARK: Scanning

    /// Looks for new work requests, at most every 15 minutes unless `force`.
    func scan(context: ModelContext, processor: JobProcessor, force: Bool = false) async {
        guard !isScanning, GoogleAuth.shared.hasRefreshToken, AppConfig.extractionURL != nil else { return }
        // Until the address book from Sent mail is built, it isn't known who Dad deals with.
        let book = MailDirectoryStore.shared
        guard book.directory.syncedThrough != nil, !book.isRefreshing else { return }
        if !force, let lastScan, Date().timeIntervalSince(lastScan) < 15 * 60 { return }
        isScanning = true
        defer { isScanning = false }
        guard let token = try? await GoogleAuth.shared.validAccessToken() else { return }
        lastScan = Date()
        state.prune()

        let own = UserDefaults.standard.string(forKey: "gmail.signedInEmail")?.lowercased()
        let known = knownSenders(context: context, own: own)
        // Emails passed over before because Dad didn't know the sender, who he has since emailed.
        var candidates = state.takeNowKnown(known)
        let ids = await listMessageIDs(token: token)
            .filter { !state.checkedIDs.contains($0) && state.skipped[$0] == nil && !candidates.contains($0) }

        // Who each new email is from; only people Dad deals with go any further.
        let senders = await inParallel(ids) { id in await self.fetchFrom(id, token: token) }
        var notForUs: [String: String] = [:]
        var muted: [String] = []
        for (id, from) in zip(ids, senders) {
            guard let from else { continue } // Not fetched this time; try again next scan.
            let email = from.lowercased()
            if state.mutedSenders.contains(email) || ContactEmailMatching.isAutomated(email) {
                muted.append(id)
            } else if known.contains(email) {
                candidates.append(id)
            } else {
                notForUs[id] = email
            }
        }
        state.add([], checked: muted)
        state.skip(notForUs)
        save()

        let catalog = processor.propertyCatalog()
        let clients = processor.knownClientNames()
        for start in stride(from: 0, to: candidates.count, by: Self.batchSize) {
            let chunk = Array(candidates[start..<min(start + Self.batchSize, candidates.count)])
            let mails = await inParallel(chunk) { id in await self.fetchFull(id, token: token) }.compactMap { $0 }
            guard !mails.isEmpty else { continue }
            guard let answer = await askClaude(mails, clients: clients,
                                                properties: PropertyCatalog.lines(catalog.map({ $0.entry })), own: own) else {
                break // No connection: these are read again next time.
            }
            var found: [EmailLead] = []
            for result in answer.results where result.workRequest {
                guard var lead = mails.first(where: { $0.id == result.id }) else { continue }
                lead.clientName = result.clientName
                lead.jobAddress = result.jobAddress
                lead.summary = result.summary
                if let entry = PropertyCatalog.entry(forCode: result.property, in: catalog.map({ $0.entry })) {
                    lead.propertyID = entry.id
                    if lead.jobAddress?.isEmpty ?? true { lead.jobAddress = entry.address }
                }
                found.append(lead)
            }
            // Emails Claude answered for are done with; any it skipped are read again next time.
            let answered = Set(answer.results.map(\.id))
            state.add(found, checked: mails.map(\.id).filter(answered.contains))
            save()
        }
        save()
    }

    /// Clients' emails, everyone Dad has sent mail to, and Dad himself (forwarded mail).
    private func knownSenders(context: ModelContext, own: String?) -> Set<String> {
        var known = Set(MailDirectoryStore.shared.directory.entries.keys)
        for client in (try? context.fetch(FetchDescriptor<Client>())) ?? [] {
            known.formUnion(client.invoiceEmails.map { $0.lowercased() })
        }
        if let own, !own.isEmpty { known.insert(own) }
        return known
    }

    private func listMessageIDs(token: String) async -> [String] {
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        components.queryItems = [URLQueryItem(name: "q", value: Self.lookBackQuery),
                                 URLQueryItem(name: "maxResults", value: String(Self.listLimit))]
        let list: MessageList? = await Self.get(components.url!, token: token)
        return (list?.messages ?? []).map(\.id)
    }

    /// The sender's address, from the From header only.
    private func fetchFrom(_ id: String, token: String) async -> String? {
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(id)")!
        components.queryItems = [URLQueryItem(name: "format", value: "metadata"),
                                 URLQueryItem(name: "metadataHeaders", value: "From")]
        guard let message: FullMessage = await Self.get(components.url!, token: token) else { return nil }
        let from = message.payload?.header("From") ?? ""
        return MailParticipants.parse(headers: [from]).people.first?.emails.first ?? ""
    }

    /// The whole email: who from, subject, text and attachments (not downloaded yet).
    private func fetchFull(_ id: String, token: String) async -> EmailLead? {
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(id)")!
        components.queryItems = [URLQueryItem(name: "format", value: "full")]
        guard let message: FullMessage = await Self.get(components.url!, token: token),
              let payload = message.payload else { return nil }
        let sender = MailParticipants.parse(headers: [payload.header("From") ?? ""]).people.first
        let millis = Double(message.internalDate ?? "") ?? 0
        return EmailLead(
            id: id,
            fromName: sender?.names.first ?? "",
            fromEmail: (sender?.emails.first ?? "").lowercased(),
            date: millis > 0 ? Date(timeIntervalSince1970: millis / 1000) : Date(),
            subject: payload.header("Subject") ?? "",
            body: MailText.clip(payload.text),
            attachments: payload.attachments, threadID: message.threadId
        )
    }

    private func askClaude(_ mails: [EmailLead], clients: [String], properties: [String], own: String?) async -> ReadEmailsResponse? {
        guard let url = AppConfig.extractionURL else { return nil }
        let request = ReadEmailsRequest(
            knownClients: clients,
            knownProperties: properties,
            ownEmail: own ?? "",
            emails: mails.map { mail in
                ReadEmailsRequest.Email(
                    id: mail.id,
                    from: mail.fromName.isEmpty ? mail.fromEmail : "\(mail.fromName) <\(mail.fromEmail)>",
                    date: mail.date.formatted(date: .abbreviated, time: .omitted),
                    subject: mail.subject,
                    body: mail.body,
                    attachments: mail.attachments.map(\.fileName).filter { !$0.isEmpty }
                )
            }
        )
        var http = URLRequest(url: url.appendingPathComponent("read-emails"))
        http.httpMethod = "POST"
        http.timeoutInterval = 120
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue("Bearer \(AppConfig.appToken)", forHTTPHeaderField: "Authorization")
        http.httpBody = try? JSONEncoder().encode(request)
        guard let (data, response) = try? await URLSession.shared.data(for: http),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
        return try? JSONDecoder().decode(ReadEmailsResponse.self, from: data)
    }

    // MARK: Photos

    private func addPhotos(of lead: EmailLead, to job: Job, context: ModelContext) async {
        guard let token = try? await GoogleAuth.shared.validAccessToken() else { return }
        for attachment in lead.attachments where attachment.isPhoto {
            let url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(lead.id)/attachments/\(attachment.id)")!
            guard let body: AttachmentBody = await Self.get(url, token: token),
                  let data = MailText.base64URLData(body.data ?? ""),
                  let image = UIImage(data: data), !job.isGone else { continue }
            MediaImporter.addPhoto(image, to: job, context: context)
        }
    }

    // MARK: Gmail plumbing

    /// Runs `work` for each id, eight at a time, and returns the answers in the same order.
    private func inParallel<T: Sendable>(_ ids: [String], _ work: @escaping @Sendable (String) async -> T?) async -> [T?] {
        var results = [T?](repeating: nil, count: ids.count)
        for start in stride(from: 0, to: ids.count, by: 8) {
            let end = min(start + 8, ids.count)
            await withTaskGroup(of: (Int, T?).self) { group in
                for index in start..<end {
                    let id = ids[index]
                    group.addTask { (index, await work(id)) }
                }
                for await (index, value) in group { results[index] = value }
            }
        }
        return results
    }

    nonisolated private static func get<T: Decodable>(_ url: URL, token: String) async -> T? {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private struct MessageList: Decodable {
        struct Ref: Decodable { let id: String }
        let messages: [Ref]?
    }

    private struct FullMessage: Decodable {
        let payload: GmailPart?
        let internalDate: String?
        let threadId: String?
    }

    private struct AttachmentBody: Decodable {
        let data: String?
    }
}

struct ReadEmailsRequest: Encodable {
    struct Email: Encodable {
        let id: String
        let from: String
        let date: String
        let subject: String
        let body: String
        let attachments: [String]
    }

    let knownClients: [String]
    let knownProperties: [String]
    let ownEmail: String
    let emails: [Email]

    enum CodingKeys: String, CodingKey {
        case knownClients = "known_clients"
        case knownProperties = "known_properties"
        case ownEmail = "own_email"
        case emails
    }
}

struct ReadEmailsResponse: Decodable {
    struct Result: Decodable {
        let id: String
        let workRequest: Bool
        let clientName: String?
        let property: String?
        let jobAddress: String?
        let summary: String?

        enum CodingKeys: String, CodingKey {
            case id
            case workRequest = "work_request"
            case clientName = "client_name"
            case property
            case jobAddress = "job_address"
            case summary
        }
    }

    let results: [Result]
}
