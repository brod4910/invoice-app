import Foundation

/// Use a known full name before trying to infer a name from a mailbox.
public enum Greeting {
    public static func name(contactName: String?, email: String?, clientName: String) -> String {
        let client = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let contact = person(contactName)
        if let contact, contact.contains(" ") { return contact }
        if let full = person(client), full.contains(" "),
           contact == nil || full.split(separator: " ").contains(where: { $0.lowercased() == contact?.lowercased() }) {
            return full
        }
        return contact ?? firstName(fromEmail: email) ?? client
    }

    public static func line(contactName: String?, email: String?, clientName: String) -> String {
        let name = name(contactName: contactName, email: email, clientName: clientName)
        return name.isEmpty ? "Hello," : "Hi \(name),"
    }

    private static func person(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parts = raw.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count <= 2, !parts.contains("") else { return nil }
        // Gmail display names can be written as "Hyman, Earl".
        let words = parts.reversed().joined(separator: " ").split(whereSeparator: \.isWhitespace)
        guard (1...5).contains(words.count), words.allSatisfy({ word in
            word.contains(where: \.isLetter) && word.allSatisfy { $0.isLetter || "-'’.".contains($0) }
                && !genericWords.contains(word.lowercased().replacingOccurrences(of: ".", with: ""))
        }) else { return nil }
        return words.map { word in
            word == word.lowercased() || word == word.uppercased() ? capitalized(String(word)) : String(word)
        }.joined(separator: " ")
    }

    /// "ryan@…", "ryan.lee@…", "ryan_lee@…" -> "Ryan". Office mailboxes (info@, billing@…) give nil.
    static func firstName(fromEmail email: String?) -> String? {
        guard let local = email?.split(separator: "@").first.map(String.init)?.lowercased(), !local.isEmpty else { return nil }
        let parts = local.split(whereSeparator: { ".-_+".contains($0) }).map(String.init)
        guard let first = parts.first, looksLikeFirstName(first),
              !parts.contains(where: { genericWords.contains($0) }) else { return nil }
        return capitalized(first)
    }

    private static func looksLikeFirstName(_ word: String) -> Bool {
        let letters = word.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == "'" }
        let hasVowel = word.lowercased().contains(where: { "aeiouy".contains($0) })
        return letters && hasVowel && (2...12).contains(word.count) && !genericWords.contains(word.lowercased())
    }

    private static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }

    /// Words that mean a shared mailbox or a company, not a person.
    static let genericWords: Set<String> = [
        "info", "office", "admin", "billing", "bills", "accounts", "account", "accounting", "payable", "payables",
        "receivable", "ap", "ar", "invoice", "invoices", "contact", "sales", "support", "help", "hello", "hi",
        "team", "mail", "email", "service", "services", "management", "manager", "property", "properties",
        "leasing", "rentals", "rental", "realty", "estate", "estates", "homes", "home", "group", "llc", "inc",
        "construction", "partners", "development", "holdings", "company", "co", "corp", "maintenance", "frontdesk", "reception", "noreply", "no", "reply", "the",
        "general", "orders", "finance", "hoa", "association", "apartments", "owner", "owners", "tenant",
    ]
}
