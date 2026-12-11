import XCTest
@testable import InvoiceCore

final class AddressConfirmingTests: XCTestCase {
    private let wilshireSM = AddressConfirming.Found(houseNumber: "320", street: "Wilshire Blvd",
                                                     city: "Santa Monica", zip: "90401")
    private let wilshireLA = AddressConfirming.Found(houseNumber: "320", street: "Wilshire Blvd",
                                                     city: "Los Angeles", zip: "90010")

    func testSameHouseAndStreetMatches() {
        XCTAssertTrue(AddressConfirming.matches("320 Wilshire Boulevard, Santa Monica, CA", wilshireSM))
        XCTAssertTrue(AddressConfirming.matches("320 W Wilshire Blvd", wilshireSM))
        XCTAssertFalse(AddressConfirming.matches("322 Wilshire Blvd", wilshireSM))
        XCTAssertFalse(AddressConfirming.matches("320 Wheelchair Blvd", wilshireSM))
        XCTAssertFalse(AddressConfirming.matches("Wilshire Blvd", wilshireSM))
    }

    func testNumberedStreets() {
        let fifth = AddressConfirming.Found(houseNumber: "1200", street: "W 5th St", city: "Los Angeles", zip: "90017")
        XCTAssertTrue(AddressConfirming.matches("1200 West Fifth Street, Los Angeles, CA", fifth))
        XCTAssertFalse(AddressConfirming.matches("1200 W 6th St", fifth))
    }

    func testOneRealAddressIsConfirmed() {
        let outcome = AddressConfirming.decide(
            candidates: ["320 Wheelchair Blvd", "320 Wilshire Blvd, Santa Monica, CA"],
            results: [[], [wilshireSM, wilshireLA]])
        XCTAssertEqual(outcome, .confirmed("320 Wilshire Blvd, Santa Monica, CA 90401"))
    }

    func testSameAddressFromTwoReadingsCountsOnce() {
        let outcome = AddressConfirming.decide(
            candidates: ["320 Wilshire Blvd, Santa Monica, CA", "320 Wilshire Boulevard, Santa Monica"],
            results: [[wilshireSM], [wilshireSM]])
        XCTAssertEqual(outcome, .confirmed(wilshireSM.formatted))
    }

    func testSeveralRealAddressesAreChoices() {
        let outcome = AddressConfirming.decide(
            candidates: ["320 Wilshire Blvd", "320 Wilshire Blvd, Los Angeles, CA"],
            results: [[wilshireSM, wilshireLA], [wilshireLA]])
        XCTAssertEqual(outcome, .choices([wilshireSM.formatted, wilshireLA.formatted]))
    }

    func testNothingRealIsNotFound() {
        XCTAssertEqual(AddressConfirming.decide(candidates: ["320 Wheelchair Blvd"], results: [[]]), .notFound)
        let otherNumber = AddressConfirming.Found(houseNumber: "300", street: "Wilshire Blvd", city: "Santa Monica")
        XCTAssertEqual(AddressConfirming.decide(candidates: ["320 Wilshire Blvd"], results: [[otherNumber]]), .notFound)
    }

    func testUnitIsKept() {
        XCTAssertEqual(AddressConfirming.unit(in: "320 Wilshire Blvd Apt 4, Santa Monica"), "Apt 4")
        XCTAssertNil(AddressConfirming.unit(in: "123 Stewart St, Los Angeles"))
        XCTAssertEqual(AddressConfirming.keepingUnit(of: "320 wilshire blvd unit 2B", in: wilshireSM.formatted),
                       "320 Wilshire Blvd unit 2B, Santa Monica, CA 90401")
        XCTAssertEqual(AddressConfirming.keepingUnit(of: "320 Wilshire Blvd", in: wilshireSM.formatted), wilshireSM.formatted)
    }
}
