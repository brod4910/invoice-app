import Foundation

/// Who the invoice email says hello to (Brian, 2026-12-11): the person behind the email when
/// there is one ("ryan@generalestate.com" -> "Ryan"), otherwise the whole client name.
public enum Greeting {
    /// - contactName: the name the email address goes by in Dad's mail, e.g. "Ryan Lee".
    public static func name(contactName: String?, email: String?, clientName: String) -> String {
        let client = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = personFirstName(contactName, clientName: client) { return first }
        if let first = firstName(fromEmail: email) { return first }
        return client
    }

    /// "Hello Ryan," / "Hello General Estate," / "Hello,".
    public static func line(contactName: String?, email: String?, clientName: String) -> String {
        let name = name(contactName: contactName, email: email, clientName: clientName)
        return name.isEmpty ? "Hello," : "Hello \(name),"
    }

    /// The first word of a contact's name, unless it is just the client's (company) name again
    /// or an office mailbox like "Accounts Payable".
    static func personFirstName(_ contactName: String?, clientName: String) -> String? {
        guard let name = contactName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              !name.contains("@"),
              name.compare(clientName, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        else { return nil }
        let words = name.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard let first = words.first, looksLikeFirstName(first),
              !words.contains(where: { genericWords.contains($0.lowercased()) }) else { return nil }
        return capitalized(first)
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
        "company", "co", "corp", "maintenance", "frontdesk", "reception", "noreply", "no", "reply", "the",
        "general", "orders", "finance", "hoa", "association", "apartments", "owner", "owners", "tenant",
    ]
}
