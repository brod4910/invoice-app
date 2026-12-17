import XCTest
@testable import InvoiceCore

final class MonthlyBillingTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func testBillingDayIsTheLastDayOfTheMonth() {
        let month = MonthlyBilling.monthStart(date(2026, 2, 14), calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: MonthlyBilling.billingDay(month, calendar: calendar)), 28)
        XCTAssertFalse(MonthlyBilling.isReady(month, now: date(2026, 2, 27, 23), calendar: calendar))
        XCTAssertTrue(MonthlyBilling.isReady(month, now: date(2026, 2, 28, 0), calendar: calendar))
    }

    func testReadyMonthsStopsAtTheCurrentUnfinishedMonth() {
        let months = MonthlyBilling.readyMonths(from: date(2026, 10, 1), now: date(2026, 12, 8), calendar: calendar)
        XCTAssertEqual(months.map { calendar.component(.month, from: $0) }, [10, 11])
        let onLastDay = MonthlyBilling.readyMonths(from: date(2026, 12, 1), now: date(2026, 12, 31, 8), calendar: calendar)
        XCTAssertEqual(onLastDay.count, 1)
        XCTAssertTrue(MonthlyBilling.readyMonths(from: date(2026, 12, 1), now: date(2026, 12, 8), calendar: calendar).isEmpty)
    }

    func testUnitOrderPutsWholePropertyFirstThenListedUnits() {
        let order = MonthlyBilling.unitOrder(["2B", "", "Unit 1", "garage", "2b"], listed: ["1", "2B", "3"])
        XCTAssertEqual(order, ["", "Unit 1", "2B", "garage"])
    }
}

final class PropertyCatalogTests: XCTestCase {
    func testPastAddressesNeedConfirmationOnlyOnce() {
        let history = ["  ", "123 Oak Street", "123 Oak St.", "21 Elm St", " 88 Birch Ave ", "88 Birch Avenue"]
        XCTAssertEqual(PropertyCatalog.unsaved(history, saved: ["123 Oak St, Los Angeles"]), ["21 Elm St", "88 Birch Avenue"])
        XCTAssertTrue(PropertyCatalog.unsaved(["21 Elm Street"], saved: ["21 Elm St"]).isEmpty)
    }

    func testCompleteOnlyUniqueAddressForThisClient() {
        let saved = ["125 Oak Street, Los Angeles", "125 Oak Street, Pasadena"]
        XCTAssertNil(PropertyCatalog.completion("125 Oak St", in: saved))
        XCTAssertEqual(PropertyCatalog.matchingIndices("125 Oak St, Pasadena", in: saved), [1])
        XCTAssertEqual(PropertyCatalog.completion("125 Oak St", in: [saved[0]]), saved[0])
        XCTAssertNil(PropertyCatalog.completion("127 Oak Street", in: saved))
        XCTAssertNil(PropertyCatalog.completion("125 Oak St Unit 2", in: ["125 Oak Street"]))
    }

    func testSuggestedPropertyCannotChangeNumbers() {
        XCTAssertFalse(PropertyCatalog.allowsSuggestion("125 Oak St", for: "127 Oak Street"))
        XCTAssertFalse(PropertyCatalog.allowsSuggestion("125 Oak St Unit 3", for: "125 Oak St #4"))
        XCTAssertFalse(PropertyCatalog.allowsSuggestion("125 Oak St Apt 3", for: "125 Oak St"))
        XCTAssertTrue(PropertyCatalog.allowsSuggestion("125 Oak St", for: "125 Oak St #4"))
        XCTAssertTrue(PropertyCatalog.allowsSuggestion("125 Oak St Unit 3", for: "125 Oak Street #3"))
    }

    func testKeepDistinctUnitsAndDoNotGuessAnApartment() {
        let saved = ["22 Main St Apt 2B", "22 Main Street #3"]
        XCTAssertEqual(PropertyCatalog.matchingIndices("22 Main Street Unit #2B", in: saved), [0])
        XCTAssertEqual(PropertyCatalog.matchingIndices("22 Main St Apartment 3", in: saved), [1])
        XCTAssertEqual(PropertyCatalog.unsaved(["22 Main St Apt 4"], saved: saved), ["22 Main St Apt 4"])
        XCTAssertNil(PropertyCatalog.completion("22 Main St", in: [saved[0]]))
        XCTAssertTrue(PropertyCatalog.matchingIndices("22 Main St", in: saved).isEmpty)
    }

    private let entries = [
        PropertyEntry(id: UUID(), name: "Oak Apartments", address: "123 Oak St", clientName: "Crown Management", units: ["1", "2B"]),
        PropertyEntry(id: UUID(), address: "9 Elm Ave", clientName: "Mary Johnson"),
    ]

    func testLinesGiveCodesAddressesClientsAndUnits() {
        XCTAssertEqual(PropertyCatalog.lines(entries), [
            "P1: Oak Apartments, 123 Oak St (Crown Management). Units: 1, 2B",
            "P2: 9 Elm Ave (Mary Johnson)",
        ])
    }

    func testEntryForCodeIsForgiving() {
        XCTAssertEqual(PropertyCatalog.entry(forCode: "P2", in: entries)?.address, "9 Elm Ave")
        XCTAssertEqual(PropertyCatalog.entry(forCode: "p1: 123 Oak", in: entries)?.address, "123 Oak St")
        XCTAssertNil(PropertyCatalog.entry(forCode: "P3", in: entries))
        XCTAssertNil(PropertyCatalog.entry(forCode: nil, in: entries))
    }

    func testSpokenUnitsUseThePropertysSpelling() {
        XCTAssertEqual(PropertyCatalog.unit("apartment 2b", listed: ["1", "2B"]), "2B")
        XCTAssertEqual(PropertyCatalog.unit("Unit #1", listed: ["1", "2B"]), "1")
        XCTAssertEqual(PropertyCatalog.unit("upstairs", listed: ["1", "2B"]), "upstairs")
        XCTAssertNil(PropertyCatalog.unit("  ", listed: ["1"]))
        XCTAssertEqual(PropertyCatalog.heading(for: "2B"), "Unit 2B")
        XCTAssertEqual(PropertyCatalog.heading(for: "Upstairs"), "Upstairs")
    }

    func testDecodesPropertyAndUnitFromServer() throws {
        let json = """
        {"client_name":null,"client_email":null,"client_phone":null,"job_address":null,"job_title":null,
         "property":"P1","items":[{"description":"Replace faucet","quantity":1,"unit_price_cents":12000,"details":null,"unit":"2B"}],
         "notes":null,"changes":[]}
        """
        let result = try ExtractionDecoding.decode(Data(json.utf8))
        XCTAssertEqual(result.property, "P1")
        XCTAssertEqual(result.items.first?.unit, "2B")
    }

    func testEncodesKnownProperties() throws {
        let data = try JSONEncoder().encode(ExtractionRequest(transcript: "t", knownProperties: ["P1: 123 Oak St"]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"known_properties\":[\"P1: 123 Oak St\"]"))
    }

    func testSharedPriceIsNotFoldedAcrossUnits() {
        let result = ExtractionResult(items: [
            ExtractedItem(description: "Paint unit 1", unitPriceCents: 45000, unit: "1"),
            ExtractedItem(description: "Clean unit 2", unit: "2"),
        ])
        let out = ExtractionGrounding.combineSharedPrice(result, transcript: "paint unit 1 clean unit 2 450 for the whole job")
        XCTAssertEqual(out.items.count, 2)
    }
}

final class GroupedInvoiceTests: XCTestCase {
    func testLinesAreGroupedByUnitWithSubtotals() {
        let doc = InvoiceDocument(number: 12, date: Date(), business: BusinessInfo(), clientName: "Crown Management", lines: [
            InvoiceLine(description: "Common area cleaning", quantity: 1, unitPriceCents: 30000),
            InvoiceLine(description: "Landscaping", quantity: 1, unitPriceCents: 8000, group: "Unit 1"),
            InvoiceLine(description: "Replace faucet", quantity: 1, unitPriceCents: 12000, group: "Unit 1"),
            InvoiceLine(description: "Landscaping", quantity: 1, unitPriceCents: 8000, group: "Unit 2B"),
        ])
        XCTAssertEqual(doc.sections.map { $0.title }, ["Whole property", "Unit 1", "Unit 2B"])
        XCTAssertEqual(doc.totalCents, 58000)
        let html = InvoiceRenderer.html(doc)
        XCTAssertTrue(html.contains("Unit 1 total"))
        XCTAssertTrue(html.contains("$200.00"))
        XCTAssertTrue(InvoiceRenderer.plainText(doc).contains("UNIT 2B"))
    }

    func testUngroupedInvoiceHasNoHeadings() {
        let doc = InvoiceDocument(number: 1, date: Date(), business: BusinessInfo(), clientName: "Mary",
                                  lines: [InvoiceLine(description: "Fix fence", quantity: 1, unitPriceCents: 100)])
        XCTAssertEqual(doc.sections.count, 1)
        XCTAssertNil(doc.sections[0].title)
        XCTAssertFalse(InvoiceRenderer.html(doc).contains("Whole property"))
    }

    func testSeedFileDecodes() throws {
        let json = """
        {"clients":[{"name":"Crown Management","email":"office@cmc.rent","properties":[
          {"name":"Oak Apartments","address":"123 Oak St","units":["1","2B"],
           "monthly":[{"description":"Common area cleaning","price_cents":30000},
                      {"description":"Landscaping","unit":"2B","price_cents":8000}]}]}]}
        """
        let seed = try PropertySeed.decode(Data(json.utf8))
        XCTAssertEqual(seed.clients.first?.properties.first?.monthly?.last?.unit, "2B")
        XCTAssertEqual(seed.clients.first?.properties.first?.monthly?.first?.priceCents, 30000)
    }
}
