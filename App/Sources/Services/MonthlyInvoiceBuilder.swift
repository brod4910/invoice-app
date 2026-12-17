import Foundation
import InvoiceCore
import SwiftData

/// One property's invoice for one month: its monthly charges plus the extra work done there,
/// split by unit, the way Dad's spreadsheets did it. Made on the last day of the month.
@MainActor
enum MonthlyInvoiceBuilder {
    /// A month that's ready to put in Gmail, or whose Gmail draft no longer matches.
    struct Due: Identifiable {
        let property: ClientProperty
        let month: Date
        /// True when a draft exists but the jobs or charges changed since.
        let needsUpdate: Bool
        var id: String { "\(property.id.uuidString)-\(month.timeIntervalSince1970)" }
    }

    /// Everything Dad needs to look at now, oldest month first.
    static func due(_ properties: [ClientProperty], now: Date = Date()) -> [Due] {
        var out: [Due] = []
        for property in properties where property.billsMonthly && !property.isGone {
            for month in MonthlyBilling.readyMonths(from: property.billingStart, now: now) {
                // No invoice yet, or its draft was deleted without being sent.
                guard let invoice = property.invoice(for: month), !invoice.isOpen else {
                    out.append(Due(property: property, month: month, needsUpdate: false))
                    continue
                }
                if isOutOfDate(invoice) {
                    out.append(Due(property: property, month: month, needsUpdate: true))
                }
            }
        }
        return out.sorted { ($0.month, $0.property.displayName) < ($1.month, $1.property.displayName) }
    }

    static func isOutOfDate(_ invoice: MonthlyInvoice) -> Bool {
        guard let property = invoice.property, !invoice.skipped, !invoice.sent, !invoice.gmailDraftID.isEmpty else { return false }
        return invoice.fingerprint != fingerprint(property: property, month: invoice.month, jobs: jobs(for: property, month: invoice.month))
    }

    /// The extra work that goes on this month's invoice.
    /// Once a month's invoice is in Gmail it keeps the jobs it had; work recorded after that goes
    /// on the next month. Until then, the earliest unbilled month also picks up late work from
    /// earlier months, so nothing is left off.
    static func jobs(for property: ClientProperty, month: Date) -> [Job] {
        let start = MonthlyBilling.monthStart(month)
        let end = MonthlyBilling.monthEnd(month)
        if let invoice = property.invoice(for: start), !invoice.gmailDraftID.isEmpty || invoice.skipped {
            return invoice.jobs.filter { !$0.isGone }.sorted { $0.jobDate < $1.jobDate }
        }
        let open = MonthlyBilling.readyMonths(from: property.billingStart, now: Date())
            .filter { property.invoice(for: $0)?.isOpen ?? true }
        let isEarliestOpen = open.first.map { MonthlyBilling.monthStart($0) == start } ?? true
        return property.jobs
            .filter { !$0.isGone && $0.goesOnMonthlyInvoice && $0.monthlyInvoice == nil }
            .filter { $0.jobDate < end && ($0.jobDate >= start || isEarliestOpen) }
            .sorted { $0.jobDate < $1.jobDate }
    }

    /// Monthly charges, then the extra work, for the whole property and then unit by unit.
    static func lines(property: ClientProperty, jobs: [Job]) -> [InvoiceLine] {
        struct Entry { let unit: String; let line: InvoiceLine }
        var entries: [Entry] = property.sortedCharges.map { charge in
            Entry(unit: charge.unitLabel, line: InvoiceLine(
                description: charge.itemDescription,
                details: charge.details.isEmpty ? nil : charge.details,
                quantity: charge.quantity,
                unitPriceCents: charge.unitPriceCents
            ))
        }
        for job in jobs {
            let day = job.jobDate.formatted(.dateTime.month(.abbreviated).day())
            for item in job.sortedItems {
                let details = [day, item.details].filter { !$0.isEmpty }.joined(separator: " · ")
                entries.append(Entry(unit: item.unitLabel, line: InvoiceLine(
                    description: item.itemDescription,
                    details: details,
                    quantity: item.quantity,
                    priceCents: item.unitPriceCents
                )))
            }
        }
        let grouped = entries.contains { !$0.unit.isEmpty }
        let order = MonthlyBilling.unitOrder(entries.map(\.unit), listed: property.unitNames).map(PropertyCatalog.unitKey)
        return entries.enumerated()
            .sorted { a, b in
                let ra = order.firstIndex(of: PropertyCatalog.unitKey(a.element.unit)) ?? 0
                let rb = order.firstIndex(of: PropertyCatalog.unitKey(b.element.unit)) ?? 0
                return (ra, a.offset) < (rb, b.offset)
            }
            .map { pair in
                var line = pair.element.line
                if grouped, !pair.element.unit.isEmpty { line.group = PropertyCatalog.heading(for: pair.element.unit) }
                return line
            }
    }

    static func title(for month: Date) -> String { "Monthly service for \(MonthlyBilling.monthName(month))" }

    static func address(of property: ClientProperty) -> String {
        let name = property.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? property.address : "\(name)\n\(property.address)"
    }

    static func document(property: ClientProperty, month: Date, jobs: [Job], number: Int) -> InvoiceDocument {
        InvoiceDocument(
            number: number,
            date: Date(),
            business: BusinessSettings.info,
            clientName: property.client?.name ?? "",
            clientEmail: property.client?.email,
            jobAddress: address(of: property),
            jobTitle: title(for: month),
            lines: lines(property: property, jobs: jobs),
            notes: nil,
            contactName: MailDirectoryStore.shared.name(for: property.client?.email)
        )
    }

    /// The invoice number this month has or will get.
    static func number(property: ClientProperty, month: Date) -> Int {
        if let n = property.invoice(for: month)?.number, n > 0 { return n }
        return BusinessSettings.nextInvoiceNumber
    }

    static func fingerprint(property: ClientProperty, month: Date, jobs: [Job]) -> String {
        var parts = [property.client?.name ?? "", property.client?.email ?? "", address(of: property), title(for: month)]
        parts += lines(property: property, jobs: jobs).map {
            "\($0.group ?? "")|\($0.description)|\($0.details ?? "")|\($0.quantity)|\($0.unitPriceCents)"
        }
        parts += jobs.flatMap(\.sortedMedia).map { "media|\($0.fileName)" }
        return parts.joined(separator: "\n")
    }

    /// Problems worth showing before drafting. Empty means good to go.
    static func warnings(property: ClientProperty, month: Date, jobs: [Job]) -> [String] {
        var out: [String] = []
        if property.client == nil || property.client?.name.isEmpty == true {
            out.append("This property has no client. Set it up in Settings, Clients & properties.")
        }
        if !EmailAddress.isPlausible(property.client?.email) {
            out.append("The client's email address is missing or looks wrong.")
        }
        if jobs.contains(where: \.hasMissingPrices) { out.append("Some extra work doesn't have a price yet.") }
        if jobs.contains(where: \.isProcessing) { out.append("A recording is still being written up. Wait a moment.") }
        // Work for this client that hasn't been placed yet might belong here.
        let unplaced = property.client?.jobs.filter { !$0.isGone && $0.needsPropertyChoice } ?? []
        if !unplaced.isEmpty {
            out.append(unplaced.count == 1
                       ? "One job for this client doesn't say which property it was at. Open it and choose, so it isn't missed."
                       : "\(unplaced.count) jobs for this client don't say which property they were at. Open them and choose, so they aren't missed.")
        }
        if !MonthlyBilling.isReady(month, now: Date()) {
            out.append("This month isn't over yet. The invoice is normally made on \(MonthlyBilling.billingDay(month).formatted(.dateTime.month(.wide).day())).")
        }
        return out
    }

    static func record(property: ClientProperty, month: Date, jobs: [Job], number: Int) -> JobRecord {
        JobRecord(
            invoiceNumber: number,
            clientName: property.client?.name ?? "",
            address: property.address,
            jobDate: MonthlyBilling.billingDay(month),
            items: property.sortedCharges.map { charge in
                JobRecord.Item(description: unitPrefix(charge.unitLabel) + "Monthly: " + charge.itemDescription,
                               quantity: charge.quantity, unitPriceCents: charge.unitPriceCents)
            } + jobs.flatMap(\.sortedItems).map { item in
                // Keeps "NO PRICE" visible in the record, where the invoice shows no price.
                JobRecord.Item(description: unitPrefix(item.unitLabel) + item.itemDescription,
                               quantity: item.quantity, unitPriceCents: item.unitPriceCents)
            },
            said: jobs.flatMap(\.sortedRecordings).filter { !$0.transcript.isEmpty }.map {
                JobRecord.Said(at: $0.recordedAt, text: $0.transcript)
            },
            notes: jobs.map(\.notes).filter { !$0.isEmpty }.joined(separator: "\n")
        )
    }

    private static func unitPrefix(_ label: String) -> String {
        label.isEmpty ? "" : PropertyCatalog.heading(for: label) + ": "
    }

    /// Don't bill this property for this month. Its extra work moves to the next month.
    static func skip(property: ClientProperty, month: Date, context: ModelContext) {
        let invoice = property.invoice(for: month) ?? {
            let new = MonthlyInvoice(month: month)
            context.insert(new)
            new.property = property
            return new
        }()
        invoice.skipped = true
        try? context.save()
    }

    /// Puts the month's invoice in Gmail drafts, or updates its draft. Returns a message to show.
    static func saveToGmail(property: ClientProperty, month: Date, gmail: GmailClient, context: ModelContext) async throws -> String {
        if !gmail.isSignedIn { try await gmail.signIn() }
        let existing = property.invoice(for: month)
        let account = gmail.signedInEmail ?? ""
        let trialID = existing?.id ?? UUID()
        var uncertain = false
        // A sent invoice must never come back as a second draft with the monthly charges on it again.
        if let existing, existing.isWaitingToSend {
            let state = try await gmail.sendState(draftID: existing.gmailDraftID, threadID: existing.gmailThreadID,
                                                  invoiceNumber: existing.number)
            // Deleted without sending: it's made again below, with the same number.
            SentTracker.apply(state, to: existing, account: account)
            if state == .deleted { uncertain = true }
            try? context.save()
        }
        if let existing, existing.sent {
            return "Invoice #\(String(format: "%04d", existing.number)) was already sent, so it wasn't changed. New extra work goes on next month's invoice."
        }

        let included = jobs(for: property, month: month)
        let invoiceNumber = number(property: property, month: month)
        let doc = document(property: property, month: month, jobs: included, number: invoiceNumber)
        let to = property.client?.email
        let pdf = MIMEMessage.Attachment(filename: doc.pdfFilename, mimeType: "application/pdf", data: InvoicePDF.make(doc))
        let original = fingerprint(property: property, month: month, jobs: included)
        let media = included.flatMap(\.sortedMedia)
        let (photos, links) = try await InvoiceBuilder.mediaFor(media, doc: doc, context: context)
        let snapshot = InvoiceTrialStore.shared.snapshot(
            doc: doc, client: property.client, account: account, recipients: to.map { [$0] } ?? [],
            jobs: included, property: property, invoiceID: trialID, sent: false,
            uncertain: uncertain || original != fingerprint(property: property, month: month, jobs: included),
            media: media, photos: photos, links: links, pdf: pdf.data,
            otherWarnings: !warnings(property: property, month: month, jobs: included).isEmpty, context: context)

        let result = try await gmail.saveDraft(
            replacing: existing?.gmailDraftID,
            to: to,
            subject: doc.subject,
            html: InvoiceRenderer.coverNoteHTML(doc, photosAttached: photos.count, mediaLinks: links),
            text: InvoiceRenderer.coverNoteText(doc, photosAttached: photos.count, mediaLinks: links),
            attachments: [pdf] + photos
        )

        let invoice: MonthlyInvoice
        if let existing {
            invoice = existing
        } else {
            invoice = MonthlyInvoice(month: month)
            invoice.id = trialID
            context.insert(invoice)
            invoice.property = property
        }
        if invoice.number == 0 {
            invoice.number = invoiceNumber
            BusinessSettings.nextInvoiceNumber = invoiceNumber + 1
        }
        invoice.skipped = false
        invoice.gmailDraftID = result.id
        invoice.gmailThreadID = result.threadID
        invoice.sentTo = to ?? ""
        invoice.totalCents = doc.totalCents
        for job in included {
            job.monthlyInvoice = invoice
            job.status = .invoiced
        }
        invoice.fingerprint = original
        invoice.updatedAt = Date()
        try? context.save()

        InvoiceTrialStore.shared.record(snapshot, id: invoice.id, monthly: true, result: result)

        // The private record of everything said, never to the client. Tried again on the next update if it fails.
        let jobRecord = record(property: property, month: month, jobs: included, number: invoiceNumber)
        let recordTo = BusinessSettings.recordEmail
        if let saved = try? await gmail.saveDraft(
            replacing: invoice.recordDraftID,
            to: EmailAddress.isPlausible(recordTo) ? recordTo : nil,
            subject: jobRecord.subject,
            html: jobRecord.html(),
            text: jobRecord.plainText()
        ) {
            invoice.recordDraftID = saved.id
            try? context.save()
        }

        if case .updated = result {
            return "Your Gmail draft has been updated. Open Gmail, check it, and press Send."
        }
        return "The \(MonthlyBilling.monthName(month)) invoice is in your Gmail drafts. Open Gmail, check it, and press Send."
    }
}
