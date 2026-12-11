import Foundation
import InvoiceCore
import MapKit

/// Checks spoken addresses on Apple Maps, in greater Los Angeles where Dad works.
/// Claude suggests several sound-alike readings; each is looked up, and only a reading that
/// Maps has with the same house number on the same street counts (see AddressConfirming).
@MainActor
enum AddressFinder {
    /// Greater Los Angeles: LA County plus the edges of Orange and Ventura counties.
    static let area = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 34.05, longitude: -118.25),
        span: MKCoordinateSpan(latitudeDelta: 1.4, longitudeDelta: 1.8))

    /// `reached` is false when Apple Maps couldn't be reached for any reading.
    static func check(_ readings: [String]) async -> (outcome: AddressConfirming.Outcome, reached: Bool) {
        var list: [String] = []
        for reading in readings.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !reading.isEmpty {
            if !list.contains(where: { $0.caseInsensitiveCompare(reading) == .orderedSame }) { list.append(reading) }
        }
        list = Array(list.prefix(6))
        guard !list.isEmpty else { return (.notFound, true) }

        var results = Array(repeating: [AddressConfirming.Found](), count: list.count)
        var reached = false
        await withTaskGroup(of: (Int, [AddressConfirming.Found]?).self) { group in
            for (index, reading) in list.enumerated() {
                group.addTask { (index, await search(reading)) }
            }
            for await (index, found) in group {
                if let found {
                    results[index] = found
                    reached = true
                }
            }
        }
        return (AddressConfirming.decide(candidates: list, results: results), reached)
    }

    /// Street addresses Maps has for one reading, or nil if Maps couldn't be reached.
    private static func search(_ query: String) async -> [AddressConfirming.Found]? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = area
        request.resultTypes = .address
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.compactMap(found)
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        } catch {
            return nil
        }
    }

    private static func found(_ item: MKMapItem) -> AddressConfirming.Found? {
        let place = item.placemark
        guard let number = place.subThoroughfare, let street = place.thoroughfare, inArea(place.coordinate) else {
            return nil
        }
        return AddressConfirming.Found(houseNumber: number, street: street, city: place.locality ?? "",
                                       state: place.administrativeArea ?? "CA", zip: place.postalCode ?? "")
    }

    private static func inArea(_ point: CLLocationCoordinate2D) -> Bool {
        abs(point.latitude - area.center.latitude) <= area.span.latitudeDelta / 2
            && abs(point.longitude - area.center.longitude) <= area.span.longitudeDelta / 2
    }
}
