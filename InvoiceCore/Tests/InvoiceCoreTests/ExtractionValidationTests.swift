import XCTest
@testable import InvoiceCore

final class ExtractionValidationTests: XCTestCase {
    private func line(_ work: String, _ cents: Int?, _ quantity: Double = 1, quote: String? = nil) -> ExtractedItem {
        ExtractedItem(description: work, quantity: quantity, unitPriceCents: cents, priceQuote: quote)
    }

    private func check(_ text: String, _ items: [ExtractedItem], expected: [ExtractedItem],
                       file: StaticString = #filePath, line: UInt = #line) {
        for local in [true, false] {
            let result = ExtractionGrounding.validate(ExtractionResult(items: items), request: .init(transcript: text),
                                                       existing: [], onDevice: local)
            XCTAssertEqual(result.items, expected, "\(text) local=\(local)", file: file, line: line)
        }
    }

    func testHoursAndFlatTotal() {
        let hourly = line("Labor", 8000, 3, quote: "eighty dollars")
        check("Three hours at eighty dollars", [hourly], expected: [hourly])
        check("Three hours, two forty total", [line("Three hours", 24000, 3)], expected: [line("Three hours", 24000)])
        check("Painted two bedrooms, four hundred for both", [line("Painted bedrooms", 40000, 2)],
              expected: [line("Painted bedrooms", 40000)])
        XCTAssertEqual(ItemFix.priceOnly("a hundred and twenty-five dollars"), 12500)
        XCTAssertNil(ItemFix.priceOnly("two doors, fifty each"))
    }

    func testNonPricesAreRejected() {
        for text in ["Apartment 250, fixed the sink", "Fixed the sink in unit 250", "250 Oak Street, fixed the sink"] {
            check(text, [line("Fixed the sink", 25000)], expected: [line("Fixed the sink", nil)])
        }
        check("Painted two bedrooms", [line("Painted bedrooms", 200)], expected: [line("Painted bedrooms", nil)])
    }

    func testDiscountAndPriceEvidence() {
        let text = "Normally I charge 300, but I charged him 250"
        check(text, [line("Charge", 25000, quote: "charged him 250")],
              expected: [line("Charge", 25000, quote: "charged him 250")])
        check(text, [line("Charge", 30000)], expected: [line("Charge", nil)])
        check("Labor 200, materials 75", [line("Labor", 7500, quote: "Labor 75")],
              expected: [line("Labor", nil, quote: "Labor 75")])
        check("Labor 200, materials 75", [line("Labor", 7500, quote: "Labor 200")],
              expected: [line("Labor", nil, quote: "Labor 200")])
    }

    func testTotalIsNotAnotherCharge() {
        let work = [line("Labor", 20000), line("Materials", 7500)]
        check("Labor 200, materials 75, total 275", work + [line("Total", 27500)], expected: work)
        check("Painted kitchen and cleaned floor, four hundred for both",
              [line("Painted kitchen", 40000), line("Cleaned floor", 40000)],
              expected: [line("Painted kitchen and cleaned floor", 40000)])
    }

    func testAddressCorrectionsWinWithoutInventingCharges() {
        let old = "125 Oak Street, Unit 2B"
        for (text, expected) in [("125 Oak Street… no, 152 Oak Street", "152 Oak Street"),
                                 ("Actually, apartment 3B", "125 Oak Street, apartment 3B")] {
            let request = ExtractionRequest(transcript: text, currentAddress: old)
            let raw = ExtractionResult(jobAddress: old, items: [line("Street", 15200)], property: "P1")
            let result = ExtractionGrounding.validate(raw, request: request, existing: [], onDevice: false)
            XCTAssertEqual(result.jobAddress, expected)
            XCTAssertNil(result.property)
            XCTAssertTrue(result.items.isEmpty)
        }
        XCTAssertEqual(GuidedAnswer.correctedAddress("It's actually 152", previous: old), "152 Oak Street, Unit 2B")
        XCTAssertNil(GuidedAnswer.requestedAddressChange(in: "Actually, 152"))
    }

    func testUnitAfterCommaPreservesCityAndZip() {
        let previous = "125 Oak Street, Unit 2B, Los Angeles, CA 90001"
        XCTAssertEqual(GuidedAnswer.correctedAddress("Apartment 3B", previous: previous),
                       "125 Oak Street, Apartment 3B, Los Angeles, CA 90001")
        XCTAssertEqual(AddressConfirming.city(of: previous), "los angeles")
    }

    func testKnownSpellingsAndConflictingNumbers() {
        for local in [true, false] {
            let client = ExtractionRequest(transcript: "Client: Earl Highman", knownClients: ["Earl Hyman"], purpose: .client)
            let name = ExtractionGrounding.validate(.init(clientName: "Earl Hyman"), request: client, existing: [], onDevice: local)
            XCTAssertEqual(name.clientName, "Earl Hyman")
            for (heard, known) in [("930 Dohini", "930 Doheny Dr"), ("320 Whire Share", "320 Wilshire Blvd")] {
                let request = ExtractionRequest(transcript: "Address: " + heard, knownProperties: ["P1: " + known], purpose: .address)
                let result = ExtractionGrounding.validate(.init(jobAddress: known, property: "P1"), request: request,
                                                           existing: [], onDevice: local)
                XCTAssertEqual(result.jobAddress, known)
                let conflict = ExtractionGrounding.validate(.init(jobAddress: "152 Other St", property: "P2",
                                                                   addressCandidates: ["152 Other St"]), request: request,
                                                             existing: [], onDevice: local)
                XCTAssertEqual(conflict.jobAddress, heard)
                XCTAssertNil(conflict.property)
                XCTAssertTrue(conflict.addressCandidates.isEmpty)
            }
        }
    }

    func testCorrectOnlyTheIntendedItem() {
        let paint = ExistingItem(description: "Painting the bathroom", unitPriceCents: 30000)
        let sink = ExistingItem(description: "Fixed sink", unitPriceCents: 10000)
        func edit(_ words: String, _ change: ItemChange, items: [ExistingItem]) -> ExtractionResult {
            ExtractionGrounding.validate(.init(changes: [change]), request: .init(transcript: words),
                                          existing: items, onDevice: true)
        }
        let price = ItemChange(itemNumber: 1, newUnitPriceCents: 25000)
        XCTAssertEqual(edit("Make that two fifty", price, items: [paint]).changes, [price])
        XCTAssertTrue(edit("Make that two fifty", price, items: [paint, sink]).changes.isEmpty)
        let remove = ItemChange(itemNumber: 1, remove: true)
        XCTAssertEqual(edit("I didn’t do the painting", remove, items: [paint, sink]).changes, [remove])
        XCTAssertTrue(edit("I didn’t do the painting", remove, items: [sink, paint]).changes.isEmpty)
        let room = ItemChange(itemNumber: 1, newDescription: "Painting the kitchen")
        XCTAssertEqual(edit("The bathroom, I mean the kitchen", room, items: [paint]).changes, [room])
    }

    func testEmailBudgetNeverBillsOrModifiesItems() {
        let request = ExtractionRequest(transcript: "Email from Mary\nPlease paint and clean. Budget $400.", purpose: .email)
        let raw = ExtractionResult(items: [line("Paint and clean", 40000)], notes: "Requested painting and cleaning",
                                   changes: [.init(itemNumber: 1, newUnitPriceCents: 40000)])
        let result = ExtractionGrounding.validate(raw, request: request, existing: [], onDevice: false)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(result.notes, raw.notes)
    }

    func testVerifiedSpellingMustBeUnambiguous() {
        XCTAssertEqual(ExtractionRequest.spellingHint(for: "Earl Highman", kind: .client, verified: ["Earl Hyman"]), "Earl Hyman")
        XCTAssertNil(ExtractionRequest.spellingHint(for: "Earl Highman", kind: .client, verified: ["Earl Hyman", "Earl Heiman"]))
        XCTAssertNil(ExtractionRequest.spellingHint(for: "Earl Highman", kind: .client, verified: []))
        XCTAssertEqual(ExtractionRequest.spellingHint(for: "930 Dohini", kind: .address, verified: ["930 Doheny Dr"]), "930 Doheny Dr")
        XCTAssertNil(ExtractionRequest.spellingHint(for: "930 Dohini", kind: .address, verified: ["931 Doheny Dr"]))
        XCTAssertNil(ExtractionRequest.spellingHint(for: "930 Dohini Unit 2", kind: .address, verified: ["930 Doheny Dr Unit 3"]))
    }

    func testContextAndEvidenceWireFormat() throws {
        let request = ExtractionRequest(transcript: "Fix the sink", knownProperties: (1...15).map { "P\($0): \($0) Elm" },
                                        purpose: .correctItem, currentClient: "Earl Hyman", currentAddress: "15 Elm")
        XCTAssertEqual(request.relevantProperties.first, "P15: 15 Elm")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["current_client"] as? String, "Earl Hyman")
        XCTAssertEqual(json["current_address"] as? String, "15 Elm")
        XCTAssertEqual(json["purpose"] as? String, "correctItem")
        let reply = #"{"items":[{"description":"Labor","quantity":1,"unit_price_cents":25000,"price_quote":"two fifty"}]}"#
        XCTAssertEqual(try ExtractionDecoding.decode(Data(reply.utf8)).items.first?.priceQuote, "two fifty")
    }
}
