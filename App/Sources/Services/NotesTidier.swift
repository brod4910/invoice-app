import Foundation
import InvoiceCore

/// Asks Claude which of a job's reviewer notes still apply, now that later recordings or fixes in
/// the app may have settled them ("No prices were mentioned" once every item has a price).
/// Notes about misheard words and possibly missed work are always kept.
enum NotesTidier {
    private struct Request: Encodable {
        var client: String
        var address: String
        var property: String
        var items: [String]
        var notes: [String]
    }

    private struct Response: Decodable {
        var notes: [String]
    }

    /// The notes that still apply, or nil when the server can't be reached (keep them all then).
    @MainActor
    static func tidy(_ notes: [String], for job: Job) async -> [String]? {
        guard !notes.isEmpty, let url = AppConfig.extractionURL else { return nil }
        let items = job.sortedItems.enumerated().map { index, item in
            var line = "\(index + 1). "
            if !item.unitLabel.isEmpty { line += "[\(item.unitLabel)] " }
            line += item.itemDescription
            if item.quantity != 1 { line += " x \(item.quantity)" }
            line += ": " + (item.unitPriceCents.map { Money.format(cents: $0) } ?? "no price")
            return line
        }
        let property = job.property.map { [$0.name, $0.address].filter { !$0.isEmpty }.joined(separator: ", ") } ?? ""
        let body = Request(
            client: job.client?.name ?? "",
            address: job.displayAddress,
            property: property,
            items: items,
            notes: notes
        )
        var http = URLRequest(url: url.appendingPathComponent("notes"))
        http.httpMethod = "POST"
        http.timeoutInterval = 60
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue("Bearer \(AppConfig.appToken)", forHTTPHeaderField: "Authorization")
        http.httpBody = try? JSONEncoder().encode(body)
        guard let (data, response) = try? await URLSession.shared.data(for: http),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        return decoded.notes
    }
}
