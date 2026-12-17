import Foundation
import InvoiceCore
import Observation

/// Creates Gmail drafts for the signed-in Google account, and checks whether they were sent.
/// Never sends mail.
@MainActor
@Observable
final class GmailClient {
    private static let emailKey = "gmail.signedInEmail"

    private(set) var signedInEmail: String?

    var isSignedIn: Bool { signedInEmail != nil }

    func restore() async {
        guard GoogleAuth.shared.hasRefreshToken else { signedInEmail = nil; return }
        signedInEmail = UserDefaults.standard.string(forKey: Self.emailKey)
    }

    func signIn() async throws {
        let email = try await GoogleAuth.shared.signIn()
        UserDefaults.standard.set(email, forKey: Self.emailKey)
        signedInEmail = email
    }

    func signOut() {
        GoogleAuth.shared.signOut()
        UserDefaults.standard.removeObject(forKey: Self.emailKey)
        signedInEmail = nil
    }

    enum DraftResult {
        /// The existing draft was overwritten.
        case updated(id: String, threadID: String)
        /// A new draft was made (first time, or the old one was already sent or deleted).
        case created(id: String, threadID: String, replacedMissing: Bool)

        var id: String {
            switch self {
            case .updated(let id, _), .created(let id, _, _): id
            }
        }

        /// The Gmail conversation the draft is in. Sending it from Gmail keeps it there.
        var threadID: String {
            switch self {
            case .updated(_, let thread), .created(_, let thread, _): thread
            }
        }
    }

    /// Overwrites the draft `existingID` if it still exists, otherwise creates a new draft.
    func saveDraft(
        replacing existingID: String?,
        to: String?,
        subject: String,
        html: String,
        text: String,
        attachments: [MIMEMessage.Attachment] = []
    ) async throws -> DraftResult {
        let token: String
        do {
            token = try await GoogleAuth.shared.validAccessToken()
        } catch {
            signedInEmail = nil
            throw error
        }
        // Sent through Gmail's upload endpoint as a plain email file, which allows large
        // attachments (photos and videos); the normal endpoint is limited to a few MB.
        let mime = Data(MIMEMessage.build(to: to, subject: subject, html: html, text: text, attachments: attachments).utf8)

        if let existingID, !existingID.isEmpty {
            // PUT replaces the whole draft. 404 means it was sent or deleted in Gmail.
            let (status, id, thread) = try await upload(method: "PUT", path: "drafts/\(existingID)", mime: mime, token: token)
            if (200..<300).contains(status), let id { return .updated(id: id, threadID: thread ?? "") }
            if status != 404 { throw GmailError.failed(status) }
        }

        let (status, id, thread) = try await upload(method: "POST", path: "drafts", mime: mime, token: token)
        guard (200..<300).contains(status), let id else { throw GmailError.failed(status) }
        return .created(id: id, threadID: thread ?? "", replacedMissing: !(existingID ?? "").isEmpty)
    }

    /// What became of a draft the app made.
    enum SendState: Equatable {
        /// Still in Gmail drafts, not sent yet.
        case waiting
        /// Sent from Gmail, on this day.
        case sent(Date, messageID: String)
        /// Gone from drafts and nothing was sent: it was deleted.
        case deleted
    }

    /// Looks the draft up in Gmail. When it's gone from drafts, looks for it in Sent mail: first in
    /// its own conversation, then by its subject ("Invoice #0012"), so older drafts without a
    /// saved conversation are found too. Read-only.
    func sendState(draftID: String, threadID: String, invoiceNumber: Int) async throws -> SendState {
        let token = try await accessToken()
        let (draftStatus, _) = try await get("drafts/\(draftID)?format=minimal", token: token)
        if (200..<300).contains(draftStatus) { return .waiting }
        guard draftStatus == 404 else { throw GmailError.failed(draftStatus) }

        let subject = "Invoice #\(String(format: "%04d", invoiceNumber))"
        if !threadID.isEmpty {
            let (status, json) = try await get("threads/\(threadID)?format=metadata&metadataHeaders=Subject", token: token)
            if (200..<300).contains(status), let sent = Self.sentMessage(in: json?["messages"] as? [[String: Any]] ?? [], subject: subject) {
                return sent
            }
            if status != 404, !(200..<300).contains(status) { throw GmailError.failed(status) }
        }

        // The subject search: "Job record for Invoice #0012" is left out by checking the start.
        var search = URLComponents()
        search.queryItems = [URLQueryItem(name: "q", value: "in:sent subject:\"\(subject)\""),
                             URLQueryItem(name: "maxResults", value: "10")]
        let (listStatus, list) = try await get("messages?\(search.percentEncodedQuery ?? "")", token: token)
        guard (200..<300).contains(listStatus) else { throw GmailError.failed(listStatus) }
        var found: [[String: Any]] = []
        for ref in (list?["messages"] as? [[String: Any]] ?? []).prefix(10) {
            guard let id = ref["id"] as? String else { continue }
            let (status, message) = try await get("messages/\(id)?format=metadata&metadataHeaders=Subject", token: token)
            if (200..<300).contains(status), let message { found.append(message) }
        }
        if let sent = Self.sentMessage(in: found, subject: subject) { return sent }
        return .deleted
    }

    private static func sentMessage(in messages: [[String: Any]], subject: String) -> SendState? {
        let matches = messages.compactMap { message -> (Date, String)? in
            guard let id = message["id"] as? String,
                  (message["labelIds"] as? [String] ?? []).contains("SENT") else { return nil }
            let headers = (message["payload"] as? [String: Any])?["headers"] as? [[String: Any]] ?? []
            let title = headers.first { ($0["name"] as? String)?.lowercased() == "subject" }?["value"] as? String ?? ""
            guard let number = JobRecord.invoiceNumber(inInvoiceSubject: title.trimmingCharacters(in: .whitespaces)),
                  number == JobRecord.invoiceNumber(inInvoiceSubject: subject) else { return nil }
            let millis = Double(message["internalDate"] as? String ?? "") ?? 0
            return (millis > 0 ? Date(timeIntervalSince1970: millis / 1000) : Date(), id)
        }
        guard let match = matches.max(by: { $0.0 < $1.0 }) else { return nil }
        return .sent(match.0, messageID: match.1)
    }

    /// Read only the matching sent invoice. Subject-only fallback hits are insufficient proof.
    func trialCopy(_ entry: InvoiceTrial.Entry) async throws -> (recipients: [String], pdf: Data?)? {
        guard let id = entry.messageID, !id.isEmpty, !entry.threadID.isEmpty,
              entry.latest.contact.account == signedInEmail?.lowercased(),
              let sentAt = entry.sentAt, sentAt >= entry.latest.date.addingTimeInterval(-2) else { return nil }
        let token = try await accessToken()
        let (status, message) = try await get("messages/\(id)?format=full", token: token)
        guard status == 200, message?["threadId"] as? String == entry.threadID,
              (message?["labelIds"] as? [String])?.contains("SENT") == true,
              let payload = message?["payload"] as? [String: Any] else { return nil }
        let part = try JSONDecoder().decode(GmailPart.self, from: JSONSerialization.data(withJSONObject: payload))
        guard part.header("Subject") == entry.latest.subject, let recipients = part.trialRecipients else { return nil }
        let files = part.invoicePDFs
        guard files.count == 1, let body = files.first?.body else { return (recipients, nil) }
        if let data = body.data, !data.isEmpty { return (recipients, MailText.base64URLData(data)) }
        guard let attachment = body.attachmentId else { return (recipients, nil) }
        let (code, json) = try await get("messages/\(id)/attachments/\(attachment)", token: token)
        guard code == 200, let data = json?["data"] as? String else { return (recipients, nil) }
        return (recipients, MailText.base64URLData(data))
    }

    private func accessToken() async throws -> String {
        do {
            return try await GoogleAuth.shared.validAccessToken()
        } catch {
            signedInEmail = nil
            throw error
        }
    }

    func removeJobDrafts(_ links: [JobDraftDeletion.Link], protectedIDs: Set<String>,
                         didRemove: (String) -> Void) async throws {
        guard !links.isEmpty else { return }
        guard let account = signedInEmail else { throw JobDraftDeletion.Failure.account }
        let token = try await accessToken()
        try await JobDraftDeletion.remove(links, protectedIDs: protectedIDs, account: account, didRemove: didRemove) { method, path in
            guard self.signedInEmail == account else { throw JobDraftDeletion.Failure.account }
            try Task.checkCancellation()
            return try await self.request(method, path: path, token: token)
        }
    }

    private func get(_ path: String, token: String) async throws -> (Int, [String: Any]?) {
        let (status, data) = try await request("GET", path: path, token: token)
        return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    }

    private func request(_ method: String, path: String, token: String) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 {
            signOut()
            throw GmailError.needsSignIn
        }
        return (status, data)
    }

    private func upload(method: String, path: String, mime: Data, token: String) async throws -> (Int, String?, String?) {
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/upload/gmail/v1/users/me/\(path)?uploadType=media")!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("message/rfc822", forHTTPHeaderField: "Content-Type")
        request.httpBody = mime
        request.timeoutInterval = 300

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 {
            signOut()
            throw GmailError.needsSignIn
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = json?["message"] as? [String: Any]
        return (status, json?["id"] as? String, message?["threadId"] as? String)
    }

    enum GmailError: LocalizedError {
        case needsSignIn
        case failed(Int)

        var errorDescription: String? {
            switch self {
            case .needsSignIn: "Please sign in to Gmail again in Settings."
            case .failed(let code): "Gmail didn't accept the draft (\(code))."
            }
        }
    }
}
