import Foundation
import InvoiceCore

/// Business details. Name, address and contact are fixed below; terms, tax and invoice numbers live in UserDefaults.
enum BusinessSettings {
    private static let defaults = UserDefaults.standard

    enum Key {
        static let terms = "business.terms"
        static let tax = "business.taxPercent"
        static let nextInvoice = "business.nextInvoiceNumber"
        static let recordEmail = "business.jobRecordEmail"
    }

    /// The only business details used on invoices and emails (Brian, 2026-12-11). Fixed here,
    /// not editable on the phone, so nothing else can creep onto an invoice.
    static let ownerName = "Lorenzo Rodriguez"
    static let businessName = "Dependable Maintenance"
    static let address = "5137 W 137th Pl\nHawthorne, CA 90250"
    static let phone = "310-220-9106"
    static let email = "dependablemain@gmail.com"

    static var info: BusinessInfo {
        BusinessInfo(
            name: businessName,
            ownerName: ownerName,
            address: address,
            phone: phone,
            email: email,
            paymentTerms: defaults.string(forKey: Key.terms) ?? "",
            taxRatePercent: defaults.double(forKey: Key.tax)
        )
    }

    /// Who the job-record draft is addressed to (e.g. Brian). Empty: no recipient.
    static var recordEmail: String {
        defaults.string(forKey: Key.recordEmail)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Next invoice number to use. Starts at 1.
    static var nextInvoiceNumber: Int {
        get { max(1, defaults.integer(forKey: Key.nextInvoice)) }
        set { defaults.set(newValue, forKey: Key.nextInvoice) }
    }
}

/// Values injected at build time from Config/Secrets.xcconfig through Info.plist.
enum AppConfig {
    static var extractionURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "ExtractionProxyURL") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    static var appToken: String {
        Bundle.main.object(forInfoDictionaryKey: "ExtractionAppToken") as? String ?? ""
    }
}
