import Foundation

/// Only stored Gmail draft IDs are candidates. A number, subject or thread is never a deletion target.
public enum JobDraftDeletion {
    public struct Link {
        let id: String
        let number: Int
        let record: Bool
        let thread: String
        let account: String

        public static func links(number: Int, sent: Bool, invoiceID: String, thread: String,
                                 recordID: String, recordThread: String, account: String) -> [Link] {
            var links: [Link] = []
            if !sent && !invoiceID.isEmpty {
                links.append(Link(id: invoiceID, number: number, record: false, thread: thread, account: account))
            }
            // The private record can still be a draft after the customer invoice was sent.
            if !recordID.isEmpty {
                links.append(Link(id: recordID, number: number, record: true, thread: recordThread, account: account))
            }
            return links
        }

        func matches(_ data: Data) -> Bool {
            guard let draft = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  draft["id"] as? String == id,
                  let message = draft["message"] as? [String: Any],
                  let labels = message["labelIds"] as? [String], labels.contains("DRAFT"),
                  !labels.contains("SENT"), !labels.contains("TRASH"),
                  thread.isEmpty || message["threadId"] as? String == thread,
                  let payload = message["payload"] as? [String: Any],
                  let headers = payload["headers"] as? [[String: String]] else { return false }
            let subjects = headers.filter { $0["name"]?.lowercased() == "subject" }
            guard subjects.count == 1, let subject = subjects.first?["value"] else { return false }
            let base = (record ? "Job record for " : "") + "Invoice #" + String(format: "%04d", number)
            return subject == base || subject.hasPrefix(base + (record ? " - " : " from "))
        }
    }

    public enum Failure: LocalizedError {
        case account, unverified, unavailable, busy
        case missingThread(Int)
        public var errorDescription: String? {
            switch self {
            case .account: "Sign in to the Gmail account used for this job, then try again."
            case .unverified: "A draft couldn’t be matched safely to this job. Check your Gmail drafts before trying again."
            case .unavailable: "Gmail couldn’t finish removing the drafts. Check your connection and try again."
            case .missingThread(let number):
                "Check Invoice #\(String(format: "%04d", number)) in Gmail. If the draft belongs to this job, discard it there and try again."
            case .busy: "This job is being updated. Try again in a moment."
            }
        }
    }

    /// Check every link before deleting any. A missing draft may already have been sent,
    /// or a previous attempt may have removed it before losing the connection.
    @MainActor
    public static func remove(_ links: [Link], protectedIDs: Set<String>, account: String,
                              didRemove: (String) -> Void = { _ in },
                              request: (String, String) async throws -> (Int, Data)) async throws {
        guard !links.isEmpty else { return }
        guard !account.isEmpty, links.allSatisfy({ $0.account.isEmpty || $0.account.lowercased() == account.lowercased() })
        else { throw Failure.account }
        var seen = protectedIDs
        for link in links {
            guard link.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                  seen.insert(link.id).inserted else { throw Failure.unverified }
        }
        let (code, profile) = try await request("GET", "profile")
        guard code == 200, let user = try? JSONSerialization.jsonObject(with: profile) as? [String: Any],
              (user["emailAddress"] as? String)?.lowercased() == account.lowercased() else { throw Failure.account }

        var verified: [Link] = []
        for link in links {
            let path = "drafts/" + link.id
            let (status, data) = try await request("GET", path + "?format=full&fields=id,message(threadId,labelIds,payload(headers))")
            if status == 404 { continue }
            guard status == 200 else { throw Failure.unavailable }
            // Restore can pair a customer draft by number alone. Only an app-saved
            // conversation can corroborate that link. Records are the source of a restore.
            if !link.record && link.thread.isEmpty { throw Failure.missingThread(link.number) }
            guard link.matches(data) else { throw Failure.unverified }
            verified.append(link)
        }
        for link in verified {
            let (status, _) = try await request("DELETE", "drafts/" + link.id)
            if status == 404 { continue }
            guard (200..<300).contains(status) else { throw Failure.unavailable }
            didRemove(link.id)
        }
    }
}
