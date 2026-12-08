import XCTest
@testable import InvoiceCore

final class SpeechVocabularyTests: XCTestCase {
    func testStreetNames() {
        XCTAssertEqual(SpeechVocabulary.streetName("2452 Wilshire Blvd"), "Wilshire")
        XCTAssertEqual(SpeechVocabulary.streetName("856 S Robertson Blvd"), "Robertson")
        XCTAssertEqual(SpeechVocabulary.streetName("205 South Beverly Drive"), "Beverly")
        XCTAssertEqual(SpeechVocabulary.streetName("11285 Santa Monica Blvd."), "Santa Monica")
        XCTAssertEqual(SpeechVocabulary.streetName("1360 Main Street"), "Main")
        XCTAssertEqual(SpeechVocabulary.streetName("12 Oak St #4"), "Oak")
        XCTAssertNil(SpeechVocabulary.streetName("24 17th St"))
    }

    func testPhrasesOrderedAndDeduplicated() {
        let properties = [
            PropertyEntry(id: UUID(), name: "17 Brooks Building", address: "17 Brooks Ave, Venice, CA", clientName: "General Real Estate"),
            PropertyEntry(id: UUID(), address: "2452 Wilshire Blvd, Santa Monica, CA 90403", clientName: "Crown"),
            PropertyEntry(id: UUID(), address: "320 Wilshire Blvd", clientName: "Crown"),
            PropertyEntry(id: UUID(), address: "24 17th St, Venice, CA", clientName: "Crown"),
        ]
        let phrases = SpeechVocabulary.phrases(properties: properties, clientNames: ["Crown", "crown", ""])
        XCTAssertEqual(phrases, ["Brooks", "Wilshire", "17 Brooks Building", "Crown", "Venice", "Santa Monica"])
    }

    func testPhrasesAreCapped() {
        let clients = (1...150).map { "Client \($0)" }
        XCTAssertEqual(SpeechVocabulary.phrases(properties: [], clientNames: clients).count, 100)
    }
}
