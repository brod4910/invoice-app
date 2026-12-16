import Foundation

/// A work request found in Dad's email (or shared into the app), waiting for him to use it:
/// either on a job he already has at that address, or as a new job.
public struct EmailLead: Codable, Equatable, Identifiable, Sendable {
    public struct Attachment: Codable, Equatable, Sendable {
        public var id: String
        public var fileName: String
        public var mimeType: String
        public var size: Int

        public init(id: String, fileName: String, mimeType: String, size: Int) {
            self.id = id
            self.fileName = fileName
            self.mimeType = mimeType
            self.size = size
        }

        /// Photos worth putting on the job. Tiny images are logos and signature icons.
        public var isPhoto: Bool { mimeType.lowercased().hasPrefix("image/") && size >= 15_000 }
    }

    /// The Gmail message id.
    public var id: String
    public var threadID: String?
    public var fromName: String
    public var fromEmail: String
    public var date: Date
    public var subject: String
    public var body: String
    public var attachments: [Attachment]
    /// What Claude read from it.
    public var clientName: String?
    public var propertyID: UUID?
    public var jobAddress: String?
    public var summary: String?
    /// Jobs where Dad said "No" to this email: it isn't offered on those again.
    public var declinedForJobs: [UUID] = []

    public init(id: String, fromName: String, fromEmail: String, date: Date, subject: String, body: String,
                attachments: [Attachment] = [], threadID: String? = nil, clientName: String? = nil, propertyID: UUID? = nil,
                jobAddress: String? = nil, summary: String? = nil) {
        self.id = id
        self.threadID = threadID
        self.fromName = fromName
        self.fromEmail = fromEmail
        self.date = date
        self.subject = subject
        self.body = body
        self.attachments = attachments
        self.clientName = clientName
        self.propertyID = propertyID
        self.jobAddress = jobAddress
        self.summary = summary
    }

    /// Who it's from, the way Dad would say it: "Ryan" from "Ryan Lee", else the address.
    public var senderShortName: String {
        let first = fromName.trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespaces))
            .split(separator: " ").first.map(String.init) ?? ""
        if !first.isEmpty, !first.contains("@") { return first }
        return fromEmail.split(separator: "@").first.map(String.init) ?? fromEmail
    }

    /// The email written out for the job record and for Claude to write the items from.
    /// Starts with "Email from" so Claude reads it as a written message, not Dad's speech.
    public func transcript(dateText: String) -> String {
        let from = fromName.isEmpty ? fromEmail : "\(fromName) <\(fromEmail)>"
        return "Email from \(from), \(dateText)\nSubject: \(subject)\n\n\(body)"
    }

    /// Group conversations visually. A reply can describe a second repair, so keep it selectable.
    func related(to other: EmailLead) -> Bool {
        if let threadID, !threadID.isEmpty, threadID == other.threadID { return true }
        guard !fromEmail.isEmpty, fromEmail.lowercased() == other.fromEmail.lowercased(),
              let address = jobAddress, !address.isEmpty,
              AddressMatching.normalize(address) == AddressMatching.normalize(other.jobAddress ?? ""),
              abs(date.timeIntervalSince(other.date)) <= 7 * 86400 else { return false }
        let title = conversationTitle
        return !title.isEmpty && title == other.conversationTitle
    }

    private var conversationTitle: String {
        subject.lowercased().replacingOccurrences(of: #"^(?:\s*(?:re|fw|fwd):\s*)+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only collapse identical, unabridged resends without attachments.
    func isCopy(of other: EmailLead) -> Bool {
        !fromEmail.isEmpty && fromEmail.lowercased() == other.fromEmail.lowercased()
            && !body.isEmpty && body == other.body && !body.hasSuffix("[…the rest of the email was cut]")
            && subject == other.subject && attachments.isEmpty && other.attachments.isEmpty
            && abs(date.timeIntervalSince(other.date)) <= 86400
            && jobAddress == other.jobAddress && propertyID == other.propertyID
    }

    /// True when this email is about the job at this place.
    public func fits(address: String, propertyID: UUID?) -> Bool {
        if let propertyID, self.propertyID == propertyID { return true }
        guard let mine = jobAddress, !mine.isEmpty, !address.isEmpty else { return false }
        return AddressMatching.same(mine, address)
    }
}

/// Everything the app remembers about scanning Dad's email, kept on the phone.
public struct EmailLeadState: Codable, Equatable, Sendable {
    /// Work requests not yet used or dismissed, newest first.
    public var leads: [EmailLead] = []
    /// Emails already read by Claude (work or not), so they're never sent twice.
    public var checkedIDs: Set<String> = []
    /// Senders Dad said never to show again.
    public var mutedSenders: Set<String> = []
    /// Emails not read because Dad didn't know the sender (Gmail id -> sender). If he emails
    /// that person later, these are read after all, without fetching them again.
    public var skipped: [String: String] = [:]

    public init() {}

    public struct Conversation: Identifiable, Sendable {
        public let newest: EmailLead
        public var others: [EmailLead] = []
        public var id: String { newest.id }
    }

    public var conversations: [Conversation] {
        var groups: [Conversation] = []
        for lead in leads {
            if let i = groups.firstIndex(where: { lead.related(to: $0.newest) }) {
                groups[i].others.append(lead)
            } else {
                groups.append(Conversation(newest: lead))
            }
        }
        return groups
    }

    /// Also clean up cached requests from versions that only checked Gmail message IDs.
    public mutating func collapseCopies() {
        var unique: [EmailLead] = []
        for lead in leads {
            if let i = unique.firstIndex(where: { lead.isCopy(of: $0) }) {
                for job in lead.declinedForJobs where !unique[i].declinedForJobs.contains(job) {
                    unique[i].declinedForJobs.append(job)
                }
            } else {
                unique.append(lead)
            }
        }
        leads = unique
    }

    /// Adds newly found work requests. Ones already known, or from muted senders, are skipped.
    public mutating func add(_ found: [EmailLead], checked: [String]) {
        checkedIDs.formUnion(checked)
        for lead in found where !leads.contains(where: { $0.id == lead.id })
            && !mutedSenders.contains(lead.fromEmail.lowercased()) {
            leads.append(lead)
        }
        leads.sort { $0.date > $1.date }
        collapseCopies()
    }

    /// Remembers emails from senders Dad doesn't know (yet).
    public mutating func skip(_ senders: [String: String]) {
        skipped.merge(senders) { _, new in new }
    }

    /// Skipped emails whose sender Dad now deals with; they leave the skipped list.
    public mutating func takeNowKnown(_ known: Set<String>) -> [String] {
        let ids = skipped.filter { known.contains($0.value) && !mutedSenders.contains($0.value) }.map(\.key).sorted()
        for id in ids { skipped[id] = nil }
        return ids
    }

    /// Used on a job, or swiped away: it leaves the list for good.
    public mutating func remove(_ id: String) {
        leads.removeAll { $0.id == id }
    }

    /// Never show mail from this sender again.
    public mutating func mute(_ email: String) {
        let key = email.lowercased()
        mutedSenders.insert(key)
        leads.removeAll { $0.fromEmail.lowercased() == key }
    }

    public mutating func decline(_ id: String, forJob job: UUID) {
        guard let index = leads.firstIndex(where: { $0.id == id }) else { return }
        if !leads[index].declinedForJobs.contains(job) { leads[index].declinedForJobs.append(job) }
    }

    /// The email to offer on a job's screen, if one is about that place.
    public func lead(forJob job: UUID, address: String, propertyID: UUID?) -> EmailLead? {
        leads.first { !$0.declinedForJobs.contains(job) && $0.fits(address: address, propertyID: propertyID) }
    }

    /// Drops requests older than `days` that were never used, so the list doesn't grow forever.
    /// Their ids stay in `checkedIDs`, so they don't come back.
    public mutating func prune(now: Date = Date(), days: Int = 30) {
        let cutoff = now.addingTimeInterval(-Double(days) * 24 * 3600)
        leads.removeAll { $0.date < cutoff }
        // Gmail ids from long ago can't come back in a two-week search; keep the set small.
        if checkedIDs.count > 5000 { checkedIDs = Set(checkedIDs.sorted().suffix(3000)) }
        if skipped.count > 3000 { skipped = [:] }
    }
}

/// Reads the text and attachments out of a Gmail message fetched with `format=full`.
public struct GmailPart: Decodable, Sendable {
    public struct Header: Decodable, Sendable {
        public var name: String
        public var value: String
    }

    public struct Body: Decodable, Sendable {
        public var attachmentId: String?
        public var size: Int?
        public var data: String?
    }

    public var mimeType: String?
    public var filename: String?
    public var headers: [Header]?
    public var body: Body?
    public var parts: [GmailPart]?

    public func header(_ name: String) -> String? {
        headers?.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    /// The message text: plain text if there is any, else the HTML turned into text.
    public var text: String {
        let plain = collect("text/plain")
        if !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return MailText.tidy(plain) }
        return MailText.tidy(MailText.fromHTML(collect("text/html")))
    }

    /// Every attached or inline file.
    public var attachments: [EmailLead.Attachment] {
        var out: [EmailLead.Attachment] = []
        if let id = body?.attachmentId, !id.isEmpty {
            out.append(EmailLead.Attachment(id: id, fileName: filename ?? "", mimeType: mimeType ?? "",
                                            size: body?.size ?? 0))
        }
        for part in parts ?? [] { out += part.attachments }
        return out
    }

    private func collect(_ type: String) -> String {
        var pieces: [String] = []
        if mimeType?.lowercased() == type, (filename ?? "").isEmpty, let data = body?.data,
           let decoded = MailText.base64URL(data) {
            pieces.append(decoded)
        }
        for part in parts ?? [] {
            let inner = part.collect(type)
            if !inner.isEmpty { pieces.append(inner) }
        }
        return pieces.joined(separator: "\n")
    }
}

public enum MailText {
    /// Gmail sends bodies as URL-safe base64 without padding.
    public static func base64URL(_ string: String) -> String? {
        guard let data = base64URLData(string) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func base64URLData(_ string: String) -> Data? {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s = s.filter { !$0.isWhitespace }
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }

    /// A rough but safe HTML to text: drops styles and scripts, keeps line breaks, removes tags.
    public static func fromHTML(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ",
                                       options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</(p|div|tr|li|h[1-6]|blockquote)>", with: "\n",
                                   options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, char) in entities { s = s.replacingOccurrences(of: entity, with: char) }
        return s
    }

    /// Trims spaces on each line and collapses runs of blank lines.
    public static func tidy(_ text: String) -> String {
        var lines: [String] = []
        var blank = false
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !blank && !lines.isEmpty { lines.append("") }
                blank = true
            } else {
                lines.append(line)
                blank = false
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cuts long mail to `limit` characters so one long thread can't crowd out the rest.
    public static func clip(_ text: String, limit: Int = 6000) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n[…the rest of the email was cut]"
    }
}
