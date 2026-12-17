import XCTest
@testable import InvoiceCore

final class SentPropertyTests: XCTestCase {
    let business = "22 Example Avenue\nLos Angeles, CA"
    let own = "owner@example.com"

    func testResumeAfterInterruption() throws {
        var progress = SentProperty.Progress()
        progress.fullScan = true
        progress.record("a", result: .added)
        progress.record("b", result: .known)
        var resumed = try JSONDecoder().decode(SentProperty.Progress.self, from: JSONEncoder().encode(progress))
        XCTAssertTrue(resumed.fullScan)
        XCTAssertTrue(resumed.contains("a"))
        resumed.record("a", result: .added)
        resumed.record("c", result: .skipped)
        XCTAssertEqual(resumed.checked, 3)
        XCTAssertEqual(resumed.added, 1)
        XCTAssertEqual(resumed.skipped, 1)
    }

    func testOnlyExistingUnambiguousRecipients() {
        let first = UUID(), second = UUID()
        let emails = [first: ["sam@example.com", "leasing@example.com"], second: ["other@example.com"]]
        XCTAssertEqual(SentProperty.clientID(recipients: [own, "SAM@example.com", "leasing@example.com"], emails: emails, own: own), first)
        XCTAssertNil(SentProperty.clientID(recipients: ["unknown@example.com"], emails: emails, own: own))
        XCTAssertNil(SentProperty.clientID(recipients: ["sam@example.com", "other@example.com"], emails: emails, own: own))
        XCTAssertNil(SentProperty.clientID(recipients: ["sam@example.com", "unknown@example.com"], emails: emails, own: own))
        XCTAssertNil(SentProperty.clientID(recipients: [own], emails: emails, own: own))
        XCTAssertNil(SentProperty.clientID(recipients: ["sam@example.com"],
            emails: [first: ["sam@example.com"], second: ["sam@example.com"]], own: own))
    }

    func testActualCoverNoteAndMonthlyName() {
        var doc = InvoiceDocument(number: 42, date: Date(), business: BusinessInfo(address: business),
                                  clientName: "Oak Management", jobAddress: "123 Main St Unit 2B, Pasadena", lines: [])
        XCTAssertEqual(SentProperty.address(in: InvoiceRenderer.coverNoteText(doc), excluding: business), doc.jobAddress)
        doc.jobAddress = "Oak Apartments\n125 Oak Ave, Los Angeles"
        XCTAssertEqual(SentProperty.address(in: InvoiceRenderer.coverNoteText(doc), excluding: business), "125 Oak Ave, Los Angeles")
        doc.jobAddress = nil
        XCTAssertNil(SentProperty.address(in: InvoiceRenderer.coverNoteText(doc), excluding: business))
    }

    func testLabeledJobLocationOnly() {
        XCTAssertEqual(SentProperty.address(in: "Bill to: 1 West Rd\nService address:\n124 Elm St #4\nTotal $400", excluding: business), "124 Elm St #4")
        for text in ["BILL TO\n234 Pine St", "Job address: 22 Example Ave", "Job address: 11 Elm St\nJob address: 23 Oak Drive",
                     "On Tuesday, Sam wrote:\nProperty address: 12 Main St", "Property address: 120 Main St and 124 Elm St"] {
            XCTAssertNil(SentProperty.address(in: text, excluding: business))
        }
    }

    func testExcludePrivateRecordsAndReplies() {
        XCTAssertTrue(SentProperty.isInvoice(subject: "Invoice #0042 from Maintenance", filenames: []))
        XCTAssertTrue(SentProperty.isInvoice(subject: "June work", filenames: ["Invoice-123.pdf"]))
        for title in ["Job record for Invoice #0042", "Re: Invoice #42", "Fwd: Invoice #42", "Private invoice"] {
            XCTAssertFalse(SentProperty.isInvoice(subject: title, filenames: ["Invoice-0042.pdf"]))
        }
    }
}
