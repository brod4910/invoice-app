import XCTest
@testable import InvoiceCore

final class InvoiceTrialTests: XCTestCase {
    private let id = UUID()
    private let client = UUID()
    private let account = "owner@example.com"
    private let recipients = ["customer@example.com"]
    private let pdf = Data("%PDF-1.7 sample".utf8)

    private func sample(price: Int? = 10000, address: String = "14 Oak Street", to: [String]? = nil,
                        trusted: Bool = true, confirmed: Bool = true, flagged: Bool = false) -> InvoiceTrial.Snapshot {
        let contact = InvoiceTrial.Contact(account: account, clientID: client, name: "Sam Jones", recipients: to ?? recipients)
        let doc = InvoiceDocument(number: 42, date: Date(), business: BusinessInfo(), clientName: contact.name,
                                  jobAddress: address, lines: [InvoiceLine(description: "Repair", quantity: 1, priceCents: price)])
        return InvoiceTrial.Snapshot(document: doc, contact: contact, limit: 10000, trusted: trusted,
                                     addressConfirmed: confirmed, duplicate: flagged, uncertain: flagged,
                                     recordingsComplete: !flagged, mediaComplete: !flagged, pdf: pdf,
                                     hasNotes: flagged, otherWarnings: flagged)
    }

    private func prepared() -> InvoiceTrial {
        var trial = InvoiceTrial()
        trial.record(id: id, monthly: false, snapshot: sample(), threadID: "thread", draftID: "draft")
        return trial
    }

    func testLimitAndMissingAmounts() {
        XCTAssertTrue(sample().reasons.isEmpty)
        XCTAssertEqual(sample(price: 10001).reasons, [.limit])
        XCTAssertEqual(sample(price: nil).reasons, [.price])
        XCTAssertEqual(sample(price: 0).reasons, [.price])
        XCTAssertEqual(sample(price: -100).reasons, [.price])
    }

    func testIncompleteWorkAndAddress() {
        XCTAssertEqual(sample(address: "").reasons, [.address])
        XCTAssertEqual(sample(confirmed: false).reasons, [.address])
        XCTAssertEqual(Set(sample(flagged: true).reasons), [.duplicate, .uncertain, .recording, .media, .notes, .other])
    }

    func testRecipientsAreExactAndScoped() {
        XCTAssertEqual(sample(trusted: false).reasons, [.untrusted])
        for invalid in [[], [account], recipients + recipients, ["a@b.com\nCc:x@y.com"], ["bad"]] {
            XCTAssertEqual(sample(to: invalid).reasons, [.recipient])
        }
        XCTAssertEqual(sample().contact, sample(to: ["CUSTOMER@EXAMPLE.COM"]).contact)
        XCTAssertNotEqual(sample().contact, sample(to: recipients + ["other@example.com"]).contact)
        XCTAssertNotEqual(sample().contact, InvoiceTrial.Contact(account: "other@example.com", clientID: client,
                                                                 name: "Sam Jones", recipients: recipients))
    }

    func testUpdatesSurviveReloadAndKeepFirstResult() throws {
        var trial = prepared()
        trial.record(id: id, monthly: false, snapshot: sample(price: 9900, address: "1 Elm", to: ["x@y.com"]),
                     threadID: "thread", draftID: "draft")
        trial.record(id: id, monthly: false, snapshot: sample(), threadID: "thread", draftID: "draft")
        let saved = try JSONDecoder().decode(InvoiceTrial.self, from: JSONEncoder().encode(trial))
        XCTAssertEqual(saved.entries.count, 1)
        XCTAssertEqual(saved.entries[0].revisions, 2)
        XCTAssertEqual(saved.entries[0].changes, [.price, .address, .recipients])
        XCTAssertTrue(saved.entries[0].passed)
        XCTAssertFalse(saved.entries[0].unchanged)
    }

    func testMissingDraftAndMonthlyInvoice() {
        var trial = InvoiceTrial()
        trial.record(id: id, monthly: true, snapshot: sample(), threadID: "t", draftID: "a", replacedMissing: true)
        trial.record(id: id, monthly: true, snapshot: sample(), threadID: "t", draftID: "b")
        XCTAssertEqual(trial.entries[0].first.reasons, [.uncertain])
        XCTAssertTrue(trial.entries[0].monthly)
        XCTAssertFalse(trial.entries[0].passed)
        trial.close(id: id, draftID: "a", account: account, sentAt: nil)
        XCTAssertEqual(trial.entries[0].outcome, .draft)
        trial.close(id: id, draftID: "b", account: account, sentAt: nil)
        XCTAssertEqual(trial.entries[0].outcome, .deleted)
    }

    func testTrustRequiresExplicitVerificationOfMatchedCopy() {
        var trial = prepared()
        let contact = sample().contact
        trial.verify(contact)
        XCTAssertTrue(trial.trusted.isEmpty)
        trial.close(id: id, draftID: "draft", account: account, sentAt: Date(), messageID: "sent")
        trial.compare(trial.entries[0], recipients: recipients, pdf: nil)
        XCTAssertEqual(trial.entries[0].outcome, .unverified)
        XCTAssertFalse(trial.entries[0].unchanged)
        trial.compare(trial.entries[0], recipients: recipients, pdf: pdf)
        XCTAssertTrue(trial.entries[0].unchanged)
        XCTAssertTrue(trial.trusted.isEmpty)
        trial.verify(contact)
        XCTAssertTrue(trial.trusted.contains(contact))
        trial.revoke(contact)
        XCTAssertTrue(trial.trusted.isEmpty)
    }

    func testGmailDifferencesNeverImplySpecificPriceEdit() {
        var trial = prepared()
        trial.close(id: id, draftID: "draft", account: account, sentAt: Date(), messageID: "sent")
        trial.compare(trial.entries[0], recipients: ["changed@example.com"], pdf: Data("%PDF-different".utf8))
        XCTAssertEqual(trial.entries[0].outcome, .different)
        XCTAssertEqual(trial.entries[0].changes, [.pdf, .recipients])
        trial.verify(sample().contact)
        XCTAssertTrue(trial.trusted.isEmpty)
    }

    func testDuplicateAndStaleResults() {
        var trial = prepared()
        XCTAssertFalse(trial.duplicate(number: 42, id: id, account: account))
        XCTAssertTrue(trial.duplicate(number: 42, id: UUID(), account: account))
        trial.close(id: id, draftID: "draft", account: "elsewhere@example.com", sentAt: Date())
        XCTAssertEqual(trial.entries[0].outcome, .draft)
        trial.close(id: id, draftID: "draft", account: account, sentAt: Date(), messageID: "sent")
        XCTAssertTrue(trial.duplicate(number: 42, id: id, account: account))
        let old = trial.entries[0]
        trial.record(id: id, monthly: false, snapshot: sample(), threadID: "new", draftID: "new")
        trial.compare(old, recipients: recipients, pdf: pdf)
        XCTAssertEqual(trial.entries[0].outcome, .draft)
        XCTAssertTrue(trial.entries[0].previouslySent)
        XCTAssertFalse(trial.entries[0].unchanged)
    }

    func testGmailAttachmentAndAllRecipientHeaders() throws {
        let json = #"""
        {"headers":[{"name":"To","value":"\"Jones, Sam\" <sam@example.com>"},
          {"name":"Cc","value":"other@example.com"},{"name":"Bcc","value":"extra@example.com"}],
          "parts":[{"mimeType":"image/jpeg"},{"parts":[{"mimeType":"application/pdf","filename":"Invoice-0042.pdf"}]}]}
        """#
        let part = try JSONDecoder().decode(GmailPart.self, from: Data(json.utf8))
        XCTAssertEqual(part.trialRecipients, ["sam@example.com", "other@example.com", "extra@example.com"])
        XCTAssertEqual(part.invoicePDFs.map(\.filename), ["Invoice-0042.pdf"])
        XCTAssertNil(try JSONDecoder().decode(GmailPart.self, from: Data("{}".utf8)).trialRecipients)
    }
}
