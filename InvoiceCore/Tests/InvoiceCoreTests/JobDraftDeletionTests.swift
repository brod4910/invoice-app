import XCTest
@testable import InvoiceCore

final class JobDraftDeletionTests: XCTestCase {
    typealias Link = JobDraftDeletion.Link
    private let owner = "owner@example.com"
    private var pair: [Link] {
        Link.links(number: 42, sent: false, invoiceID: "r-12", thread: "one",
                   recordID: "r-34", recordThread: "two", account: owner)
    }

    private func draft(_ id: String, _ thread: String, _ title: String, labels: [String] = ["DRAFT"]) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "id": id, "message": ["threadId": thread, "labelIds": labels,
                                 "payload": ["headers": [["name": "Subject", "value": title]]]]
        ])
    }

    private var mailbox: [String: Data] {
        ["profile": Data(#"{"emailAddress":"owner@example.com"}"#.utf8),
         "drafts/r-12": draft("r-12", "one", "Invoice #0042 from Company"),
         "drafts/r-34": draft("r-34", "two", "Job record for Invoice #0042 - Client"),
         "drafts/unrelated": draft("unrelated", "one", "Invoice #0042 from Company")]
    }

    @MainActor
    private func runDeletion(_ links: [Link], protected: Set<String> = [], mail: [String: Data]? = nil,
                             deleteCode: Int = 204, expectFailure: Bool = false) async -> [String] {
        let responses = mail ?? mailbox
        var deleted: [String] = []
        do {
            try await JobDraftDeletion.remove(links, protectedIDs: protected, account: owner) { method, path in
                let key = String(path.prefix { $0 != "?" })
                if method == "GET" {
                    return responses[key].map { (200, $0) } ?? (404, Data())
                }
                XCTAssertEqual(method, "DELETE")
                deleted.append(path)
                return (deleteCode, Data())
            }
            XCTAssertFalse(expectFailure)
        } catch {
            XCTAssertTrue(expectFailure, "\(error)")
        }
        return deleted
    }

    @MainActor func testOnlyExactStoredDraftIDsEvenWithIdenticalSubjectAndThread() async {
        let paths = await runDeletion(pair)
        XCTAssertEqual(paths, ["drafts/r-12", "drafts/r-34"])
    }

    @MainActor func testSentCustomerCopyNeverTargetedButPrivateRecordCanBe() async {
        let links = Link.links(number: 42, sent: true, invoiceID: "r-12", thread: "one",
                               recordID: "r-34", recordThread: "two", account: owner)
        let paths = await runDeletion(links)
        XCTAssertEqual(paths, ["drafts/r-34"])
    }

    @MainActor func testSentElsewhereAndRetryAfterPartialRemoval() async {
        var mail = mailbox
        mail["drafts/r-12"] = nil
        let paths = await runDeletion(pair, mail: mail)
        XCTAssertEqual(paths, ["drafts/r-34"])
        mail["drafts/r-34"] = nil
        let retry = await runDeletion(pair, mail: mail)
        XCTAssertTrue(retry.isEmpty)
        let raced = await runDeletion(pair, deleteCode: 404)
        XCTAssertEqual(raced.count, 2)
    }

    @MainActor func testAllLinksCheckedBeforeFirstDelete() async {
        for invalid in [
            draft("r-34", "two", "Job record for Invoice #0042", labels: ["SENT", "DRAFT"]),
            draft("r-34", "two", "Job record for Invoice #0042", labels: []),
            draft("wrong", "two", "Job record for Invoice #0042"),
            draft("r-34", "other", "Job record for Invoice #0042"),
            draft("r-34", "two", "Job record for Invoice #00420"),
            draft("r-34", "two", "Invoice #0042"), Data()
        ] {
            var mail = mailbox
            mail["drafts/r-34"] = invalid
            let paths = await runDeletion(pair, mail: mail, expectFailure: true)
            XCTAssertTrue(paths.isEmpty)
        }
    }

    @MainActor func testNumberOnlyRestoreCannotDeleteCustomerDraft() async {
        let links = Link.links(number: 42, sent: false, invoiceID: "r-12", thread: "",
                               recordID: "r-34", recordThread: "", account: "")
        let paths = await runDeletion(links, expectFailure: true)
        XCTAssertTrue(paths.isEmpty)
        var mail = mailbox
        mail["drafts/r-12"] = nil
        let afterManualRemoval = await runDeletion(links, mail: mail)
        XCTAssertEqual(afterManualRemoval, ["drafts/r-34"])
    }

    @MainActor func testPartialFailureReportsOnlyConfirmedDeletionsAndAllowsRetry() async throws {
        var mail = mailbox
        var confirmed: [String] = []
        do {
            try await JobDraftDeletion.remove(pair, protectedIDs: [], account: owner, didRemove: { confirmed.append($0) }) { method, path in
                let key = String(path.prefix { $0 != "?" })
                if method == "GET" { return (200, mail[key]!) }
                if key == "drafts/r-34" { return (503, Data()) }
                mail[key] = nil
                return (204, Data())
            }
            XCTFail("Should keep the job after a partial failure")
        } catch JobDraftDeletion.Failure.unavailable {}
        XCTAssertEqual(confirmed, ["r-12"])
        let retried = await runDeletion(pair, mail: mail)
        XCTAssertEqual(retried, ["drafts/r-34"])
    }

    @MainActor func testSharedAndDuplicateIDsAreProtected() async {
        for id in ["r-12", "r-34"] {
            let paths = await runDeletion(pair, protected: [id], expectFailure: true)
            XCTAssertTrue(paths.isEmpty)
        }
        let duplicate = await runDeletion(pair + pair, expectFailure: true)
        XCTAssertTrue(duplicate.isEmpty)
    }

    @MainActor func testWrongAccountOrUnsafePath() async {
        var mail = mailbox
        mail["profile"] = Data(#"{"emailAddress":"another@example.com"}"#.utf8)
        let mismatch = await runDeletion(pair, mail: mail, expectFailure: true)
        XCTAssertTrue(mismatch.isEmpty)
        for (id, account) in [("r-12", "another@example.com"), ("../messages/x", owner)] {
            let links = Link.links(number: 42, sent: false, invoiceID: id, thread: "one",
                                   recordID: "", recordThread: "", account: account)
            let paths = await runDeletion(links, expectFailure: true)
            XCTAssertTrue(paths.isEmpty)
        }
    }

    @MainActor func testFailureStopsCleanupAndEmptyJobWorksOffline() async throws {
        let paths = await runDeletion(pair, deleteCode: 503, expectFailure: true)
        XCTAssertEqual(paths, ["drafts/r-12"])
        try await JobDraftDeletion.remove([], protectedIDs: [], account: "") { _, _ in
            XCTFail("No Gmail access for a job without drafts")
            return (500, Data())
        }
    }
}
