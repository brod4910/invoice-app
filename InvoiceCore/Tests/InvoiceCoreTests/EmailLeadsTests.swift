import XCTest
@testable import InvoiceCore

final class EmailLeadsTests: XCTestCase {
    private func lead(_ id: String, from: String = "ryan@crownmgmt.com", address: String? = "123 Oak St",
                      property: UUID? = nil, daysAgo: Double = 1) -> EmailLead {
        EmailLead(id: id, fromName: "Ryan Lee", fromEmail: from, date: Date().addingTimeInterval(-daysAgo * 86400),
                  subject: "Leak", body: "Leak under the sink", propertyID: property, jobAddress: address)
    }

    func testCopiesCollapseButRepliesAndPhotosRemainAvailable() throws {
        var state = EmailLeadState()
        var first = lead("a")
        first.threadID = "thread"
        var reply = lead("reply")
        reply.threadID = "thread"
        reply.body = "Also check the faucet"
        var photo = lead("photo")
        photo.attachments = [.init(id: "pic", fileName: "sink.jpg", mimeType: "image/jpeg", size: 30000)]
        state.add([first, lead("copy"), reply, photo], checked: ["a", "copy", "reply", "photo"])
        XCTAssertEqual(state.leads.count, 3)
        XCTAssertEqual(state.checkedIDs.count, 4)
        XCTAssertEqual(state.conversations.count, 1)
        XCTAssertEqual(state.conversations.first?.others.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(EmailLeadState.self, from: JSONEncoder().encode(state)), state)
    }

    func testThreadAndSubjectGroupingDoesNotMergeSeparateRepairs() {
        var state = EmailLeadState()
        var reply = lead("b")
        reply.subject = "Re: Leak"
        reply.body = "More details"
        var other = lead("c")
        other.subject = "Broken window"
        state.add([lead("a"), reply, other, lead("d", address: "123 Oak St Unit 2")], checked: [])
        XCTAssertEqual(state.conversations.count, 3)
        var first = lead("a", address: nil)
        first.threadID = "thread"
        other.threadID = "thread"
        XCTAssertTrue(first.related(to: other))
    }

    func testFitsByPropertyOrAddress() {
        let place = UUID()
        XCTAssertTrue(lead("a", property: place).fits(address: "", propertyID: place))
        XCTAssertTrue(lead("a").fits(address: "123 Oak Street", propertyID: nil))
        XCTAssertFalse(lead("a").fits(address: "125 Oak St", propertyID: nil))
        XCTAssertFalse(lead("a", address: nil).fits(address: "123 Oak St", propertyID: UUID()))
    }

    func testMutingDropsTheSendersLeadsAndKeepsThemOut() {
        var state = EmailLeadState()
        state.add([lead("a"), lead("b", from: "amy@x.com")], checked: ["a", "b"])
        state.mute("Ryan@CrownMgmt.com")
        XCTAssertEqual(state.leads.map(\.id), ["b"])
        state.add([lead("c")], checked: ["c"])
        XCTAssertEqual(state.leads.map(\.id), ["b"])
        XCTAssertTrue(state.checkedIDs.contains("c"))
    }

    func testDeclinedLeadIsNotOfferedOnThatJobAgain() {
        var state = EmailLeadState()
        state.add([lead("a")], checked: ["a"])
        let job = UUID(), other = UUID()
        XCTAssertEqual(state.lead(forJob: job, address: "123 Oak St", propertyID: nil)?.id, "a")
        state.decline("a", forJob: job)
        XCTAssertNil(state.lead(forJob: job, address: "123 Oak St", propertyID: nil))
        XCTAssertEqual(state.lead(forJob: other, address: "123 Oak St", propertyID: nil)?.id, "a")
    }

    func testSkippedEmailsComeBackOnceTheSenderIsKnown() {
        var state = EmailLeadState()
        state.skip(["m1": "new@x.com", "m2": "spam@y.com"])
        XCTAssertEqual(state.takeNowKnown(["ryan@x.com"]), [])
        XCTAssertEqual(state.takeNowKnown(["new@x.com"]), ["m1"])
        XCTAssertEqual(state.skipped, ["m2": "spam@y.com"])
    }

    func testPruneDropsOldLeads() {
        var state = EmailLeadState()
        state.add([lead("old", daysAgo: 40), lead("new")], checked: ["old", "new"])
        state.prune()
        XCTAssertEqual(state.leads.map(\.id), ["new"])
        XCTAssertTrue(state.checkedIDs.contains("old"))
    }

    func testSenderShortName() {
        XCTAssertEqual(lead("a").senderShortName, "Ryan")
        let unnamed = EmailLead(id: "x", fromName: "", fromEmail: "bob@x.com", date: Date(), subject: "", body: "")
        XCTAssertEqual(unnamed.senderShortName, "bob")
        XCTAssertTrue(unnamed.transcript(dateText: "Dec 9").hasPrefix("Email from bob@x.com, Dec 9"))
    }

    func testReadsPlainTextAndAttachmentsFromGmail() throws {
        let text = Data("Hi Lorenzo,\r\n\r\n\r\nUnit 2B leaks.".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let json = """
        {"mimeType":"multipart/mixed","parts":[
          {"mimeType":"multipart/alternative","parts":[
            {"mimeType":"text/plain","filename":"","body":{"size":20,"data":"\(text)"}},
            {"mimeType":"text/html","filename":"","body":{"size":20,"data":"PGI-aGk8L2I-"}}]},
          {"mimeType":"image/jpeg","filename":"sink.jpg","body":{"attachmentId":"att1","size":250000}},
          {"mimeType":"image/png","filename":"logo.png","body":{"attachmentId":"att2","size":3000}}]}
        """
        let part = try JSONDecoder().decode(GmailPart.self, from: Data(json.utf8))
        XCTAssertEqual(part.text, "Hi Lorenzo,\n\nUnit 2B leaks.")
        XCTAssertEqual(part.attachments.map(\.id), ["att1", "att2"])
        XCTAssertEqual(part.attachments.filter(\.isPhoto).map(\.fileName), ["sink.jpg"])
    }

    func testHTMLBecomesText() {
        let html = "<html><head><style>p{color:red}</style></head><body><p>Hi&nbsp;there</p><div>Unit 4 &amp; 5<br>Thanks</div></body></html>"
        XCTAssertEqual(MailText.tidy(MailText.fromHTML(html)), "Hi there\nUnit 4 & 5\nThanks")
    }
}
