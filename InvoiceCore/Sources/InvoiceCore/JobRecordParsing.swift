import Foundation

/// Reads back the drafts the app wrote, to rebuild jobs from Gmail (e.g. on a new phone).
extension JobRecord {
    /// Rebuilds a job record from its draft: the subject and the plain-text body written by
    /// `plainText()`. Nil if it isn't one of the app's job records.
    public static func parse(subject: String, text: String,
                             locale: Locale = Locale(identifier: "en_US"), timeZone: TimeZone = .current) -> JobRecord? {
        let prefix = "Job record for Invoice #"
        guard subject.hasPrefix(prefix) else { return nil }
        let rest = subject.dropFirst(prefix.count)
        let digits = rest.prefix { $0.isNumber }
        guard let number = Int(digits) else { return nil }
        var clientName = ""
        if let dash = rest.range(of: " - ") { clientName = String(rest[dash.upperBound...]).trimmingCharacters(in: .whitespaces) }

        enum Part { case top, items, said, notes }
        var part = Part.top
        var address = "", jobDate: Date?
        var items: [Item] = []
        var said: [Said] = []
        var notes: [String] = []
        var saidAt: Date?, saidLines: [String] = []

        func endSaid() {
            if let at = saidAt, !saidLines.isEmpty {
                said.append(Said(at: at, text: saidLines.joined(separator: "\n")))
            }
            saidAt = nil
            saidLines = []
        }

        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            switch line {
            case "ITEMS ON THE INVOICE": part = .items; continue
            case "WHAT WAS SAID": part = .said; continue
            case "NOTES": endSaid(); part = .notes; continue
            default: break
            }
            switch part {
            case .top:
                if line.hasPrefix("Address: ") { address = String(line.dropFirst("Address: ".count)) }
                if line.hasPrefix("Job date: ") {
                    jobDate = date(String(line.dropFirst("Job date: ".count)), locale: locale, timeZone: timeZone, time: false)
                }
            case .items:
                if line.hasPrefix("- "), let item = parseItem(String(line.dropFirst(2))) { items.append(item) }
            case .said:
                if line.hasPrefix("["), line.hasSuffix("]") {
                    endSaid()
                    let stamp = String(line.dropFirst().dropLast())
                    saidAt = date(stamp, locale: locale, timeZone: timeZone, time: true) ?? jobDate ?? Date()
                } else if line.isEmpty {
                    endSaid()
                } else if saidAt != nil {
                    saidLines.append(raw)
                }
            case .notes:
                notes.append(raw)
            }
        }
        endSaid()

        return JobRecord(
            invoiceNumber: number,
            clientName: clientName,
            address: address,
            jobDate: jobDate ?? Date(),
            items: items,
            said: said,
            notes: notes.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// "Painted the kitchen x 2: $1,200.00" or "Hauling: NO PRICE".
    static func parseItem(_ line: String) -> Item? {
        guard let colon = line.range(of: ": ", options: .backwards) else { return nil }
        let priceText = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
        let price = priceText == "NO PRICE" ? nil : Money.parseCents(priceText)
        guard priceText == "NO PRICE" || price != nil else { return nil }
        var description = String(line[..<colon.lowerBound])
        var quantity = 1.0
        if let times = description.range(of: " x ", options: .backwards),
           let q = Double(description[times.upperBound...]) {
            quantity = q
            description = String(description[..<times.lowerBound])
        }
        return Item(description: description, quantity: quantity, unitPriceCents: price)
    }

    private static func date(_ text: String, locale: Locale, timeZone: TimeZone, time: Bool) -> Date? {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateStyle = .medium
        f.timeStyle = time ? .short : .none
        return f.date(from: text)
    }

    /// The invoice number in an invoice draft's subject ("Invoice #0012 from ..."), or nil.
    public static func invoiceNumber(inInvoiceSubject subject: String) -> Int? {
        guard subject.hasPrefix("Invoice #") else { return nil }
        return Int(subject.dropFirst("Invoice #".count).prefix { $0.isNumber })
    }
}
