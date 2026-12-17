import Foundation
import InvoiceCore
import SwiftData

/// Turns a job into an invoice document, and records the draft once Gmail accepts it.
@MainActor
enum InvoiceBuilder {
    private static var busyJobs = Set<UUID>()

    static func deleteJob(_ job: Job, gmail: GmailClient, context: ModelContext) async throws {
        let id = job.id
        guard !job.isGone, busyJobs.insert(id).inserted else { throw JobDraftDeletion.Failure.busy }
        defer { busyJobs.remove(id) }

        let links = job.invoices.flatMap(\.draftLinks)
        if !links.isEmpty {
            // A link reused by another job or a shared monthly bill is never safe to remove.
            let others = try context.fetch(FetchDescriptor<Invoice>()).filter { $0.job?.id != id }
            let monthly = try context.fetch(FetchDescriptor<MonthlyInvoice>())
            var protected = Set(others.flatMap { [$0.gmailDraftID, $0.recordDraftID] })
            protected.formUnion(monthly.flatMap { [$0.gmailDraftID, $0.recordDraftID] })
            protected.formUnion(job.invoices.filter(\.isSent).map(\.gmailDraftID))
            let account = gmail.signedInEmail
            let invoices = job.invoices.filter(\.isWaitingToSend).map { ($0.gmailDraftID, $0.id) }
            try await gmail.removeJobDrafts(links, protectedIDs: protected) { removed in
                if let (_, invoiceID) = invoices.first(where: { $0.0 == removed }) {
                    InvoiceTrialStore.shared.observe(.deleted, id: invoiceID, draftID: removed, account: account)
                }
            }
        }
        try context.save()
        context.delete(job)
        do { try context.save() }
        catch {
            context.rollback()
            throw error
        }
    }

    static func document(for job: Job, number: Int) -> InvoiceDocument {
        InvoiceDocument(
            number: number,
            date: Date(),
            business: BusinessSettings.info,
            clientName: job.client?.name ?? (job.clientNameHint == "Unknown client" ? "" : job.clientNameHint),
            clientEmail: job.client?.email,
            jobAddress: job.address.isEmpty ? job.client?.address : job.address,
            jobTitle: job.title,
            lines: sortedByUnit(job.sortedItems, listed: job.property?.unitNames ?? []).map {
                InvoiceLine(
                    description: $0.itemDescription,
                    details: $0.details,
                    quantity: $0.quantity,
                    priceCents: $0.unitPriceCents,
                    group: $0.unitLabel.isEmpty ? nil : PropertyCatalog.heading(for: $0.unitLabel)
                )
            },
            notes: nil,
            contactName: MailDirectoryStore.shared.name(for: job.client?.email)
        )
    }

    /// Items for the whole property first, then by unit, keeping the spoken order within each.
    static func sortedByUnit(_ items: [LineItem], listed: [String]) -> [LineItem] {
        guard items.contains(where: { !$0.unitLabel.isEmpty }) else { return items }
        let order = MonthlyBilling.unitOrder(items.map(\.unitLabel), listed: listed).map(PropertyCatalog.unitKey)
        return items.enumerated().sorted { a, b in
            let ra = order.firstIndex(of: PropertyCatalog.unitKey(a.element.unitLabel)) ?? 0
            let rb = order.firstIndex(of: PropertyCatalog.unitKey(b.element.unitLabel)) ?? 0
            return (ra, a.offset) < (rb, b.offset)
        }.map(\.element)
    }

    /// Everything that appears on the invoice, so a change to any of it can be detected.
    static func fingerprint(for job: Job) -> String {
        var parts = [job.client?.name ?? job.clientNameHint, job.client?.invoiceEmails.joined(separator: ",") ?? "",
                     job.displayAddress, job.title]
        parts += job.sortedItems.map { "\($0.itemDescription)|\($0.details)|\($0.quantity)|\($0.unitPriceCents ?? -1)" + ($0.unitLabel.isEmpty ? "" : "|\($0.unitLabel)") }
        parts += job.sortedMedia.map { "media|\($0.fileName)" }
        return parts.joined(separator: "\n")
    }

    /// True when the job has a Gmail draft, not sent yet, that no longer matches the job.
    static func draftIsOutOfDate(_ job: Job) -> Bool {
        guard let invoice = job.latestInvoice, invoice.isWaitingToSend else { return false }
        return invoice.fingerprint != fingerprint(for: job)
    }

    /// The job is done with: its invoice (or its month's invoice) was sent and nothing changed
    /// since. Such jobs leave the job lists and are found under Sent invoices.
    static func isFinished(_ job: Job) -> Bool {
        if job.monthlyInvoice?.sent == true { return true }
        guard job.latestInvoice?.isSent == true else { return false }
        return !changedSinceSent(job)
    }

    /// True when the job was changed after its invoice was sent.
    static func changedSinceSent(_ job: Job) -> Bool {
        guard let invoice = job.latestInvoice, invoice.isSent else { return false }
        return invoice.fingerprint != fingerprint(for: job)
    }

    /// Puts the invoice in Gmail drafts, overwriting this job's earlier draft if there is one.
    /// Only show a separate alert for a correction or a missing draft.
    static func saveToGmail(job: Job, gmail: GmailClient, context: ModelContext) async throws -> String? {
        let id = job.id
        guard !job.isGone, busyJobs.insert(id).inserted else { throw JobDraftDeletion.Failure.busy }
        defer { busyJobs.remove(id) }
        if !gmail.isSignedIn { try await gmail.signIn() }
        let existing = job.latestInvoice
        let account = gmail.signedInEmail ?? ""
        if let existing, !existing.linkedAccount.isEmpty, existing.linkedAccount.lowercased() != account.lowercased() {
            throw JobDraftDeletion.Failure.account
        }
        let trialID = existing?.id ?? UUID()
        var uncertain = false
        // Before writing over the draft, see if it was sent or deleted in Gmail meanwhile.
        if let existing, existing.isWaitingToSend {
            if let state = try? await gmail.sendState(draftID: existing.gmailDraftID, threadID: existing.gmailThreadID,
                                                     invoiceNumber: existing.number) {
                SentTracker.apply(state, to: existing, account: account)
                if state == .deleted { uncertain = true }
            } else { uncertain = true }
        }
        let wasSent = existing?.sentAt
        let number = existing?.number ?? BusinessSettings.nextInvoiceNumber
        let doc = document(for: job, number: number)
        // Everyone who gets this client's invoices, in one To line.
        let recipients = job.client?.invoiceEmails ?? []
        let to = recipients.isEmpty ? nil : recipients.joined(separator: ", ")
        let pdf = MIMEMessage.Attachment(filename: doc.pdfFilename, mimeType: "application/pdf", data: InvoicePDF.make(doc))

        let original = fingerprint(for: job)
        let media = job.sortedMedia
        let (photos, links) = try await mediaFor(media, doc: doc, context: context)
        let snapshot = InvoiceTrialStore.shared.snapshot(
            doc: doc, client: job.client, account: account, recipients: recipients, jobs: [job], property: job.property,
            invoiceID: trialID, sent: wasSent != nil, uncertain: uncertain || original != fingerprint(for: job),
            media: media, photos: photos, links: links, pdf: pdf.data,
            otherWarnings: job.needsClientChoice || job.needsPropertyChoice, context: context)
        let attachments = [pdf] + photos

        let result = try await gmail.saveDraft(
            replacing: existing?.gmailDraftID,
            to: to,
            subject: doc.subject,
            html: InvoiceRenderer.coverNoteHTML(doc, photosAttached: attachments.count - 1, mediaLinks: links),
            text: InvoiceRenderer.coverNoteText(doc, photosAttached: attachments.count - 1, mediaLinks: links),
            attachments: attachments
        )

        let invoice: Invoice
        if let existing {
            invoice = existing
        } else {
            invoice = Invoice(number: number, sentTo: "", gmailDraftID: "", totalCents: 0)
            invoice.id = trialID
            context.insert(invoice)
            invoice.job = job
            BusinessSettings.nextInvoiceNumber = number + 1
        }
        invoice.draftAccount = account
        invoice.gmailDraftID = result.id
        invoice.gmailThreadID = result.threadID
        // A corrected copy waits in drafts until it's sent too.
        invoice.sentAt = nil
        invoice.sentTo = to ?? ""
        invoice.totalCents = doc.totalCents
        invoice.fingerprint = original
        invoice.updatedAt = Date()
        job.status = .invoiced
        try? context.save()

        InvoiceTrialStore.shared.record(snapshot, id: invoice.id, monthly: false, result: result)

        // The private job record goes in a second draft, never to the client. If it fails,
        // the invoice draft is still fine; it's tried again on the next update.
        let record = jobRecord(for: job, number: number)
        let recordTo = BusinessSettings.recordEmail
        if let saved = try? await gmail.saveDraft(
            replacing: invoice.recordDraftID,
            to: EmailAddress.isPlausible(recordTo) ? recordTo : nil,
            subject: record.subject,
            html: record.html(),
            text: record.plainText()
        ) {
            invoice.recordDraftID = saved.id
            invoice.recordThreadID = saved.threadID
            try? context.save()
        }

        if let wasSent {
            return "Invoice #\(String(format: "%04d", number)) was sent on \(wasSent.formatted(.dateTime.month(.abbreviated).day())). A corrected copy is now in your Gmail drafts. Check it in Gmail and press Send."
        }
        if case .created(_, _, true) = result {
            return "The earlier draft was already sent or deleted in Gmail, so a new draft was made. Check Gmail before sending it."
        }
        return nil
    }

    /// Photos ride along as attachments while they fit in Gmail's 25 MB. Videos, and any
    /// photos that don't fit, go to Google Drive and are linked in the email instead.
    static func mediaFor(_ media: [JobMedia], doc: InvoiceDocument, context: ModelContext) async throws
        -> (attachments: [MIMEMessage.Attachment], links: [MediaLink]) {
        let photos = media.filter { !$0.isVideo }
        let fits = MediaBudget.pick(sizes: photos.map(\.byteSize))
        var attachments: [MIMEMessage.Attachment] = []
        for (n, index) in fits.attach.enumerated() {
            guard let data = try? Data(contentsOf: photos[index].fileURL) else { continue }
            attachments.append(MIMEMessage.Attachment(filename: "Photo-\(n + 1).jpg", mimeType: "image/jpeg", data: data))
        }
        let shared = fits.skip.map { photos[$0] } + media.filter(\.isVideo)
        var links: [MediaLink] = []
        var videoNumber = 0, photoNumber = fits.attach.count
        for item in shared {
            let title: String
            if item.isVideo { videoNumber += 1; title = "Video \(videoNumber)" } else { photoNumber += 1; title = "Photo \(photoNumber)" }
            let name = "Invoice \(doc.formattedNumber) - \(doc.clientName.isEmpty ? "job" : doc.clientName) - \(title).\(item.isVideo ? "mp4" : "jpg")"
            links.append(MediaLink(title: title, url: try await DriveClient.shareLink(for: item, name: name)))
            try? context.save()
        }
        return (attachments, links)
    }

    static func jobRecord(for job: Job, number: Int) -> JobRecord {
        JobRecord(
            invoiceNumber: number,
            clientName: job.client?.name ?? (job.clientNameHint == "Unknown client" ? "" : job.clientNameHint),
            address: job.displayAddress,
            jobDate: job.jobDate,
            items: job.sortedItems.map {
                JobRecord.Item(description: $0.itemDescription, quantity: $0.quantity, unitPriceCents: $0.unitPriceCents)
            },
            said: job.sortedRecordings.filter { !$0.transcript.isEmpty }.map {
                JobRecord.Said(at: $0.recordedAt, text: $0.transcript)
            },
            notes: job.notes
        )
    }

    /// Problems worth showing before drafting. Empty means good to go.
    static func warnings(for job: Job) -> [String] {
        var out: [String] = []
        if job.needsClientChoice {
            out.append("It isn't clear which client this is, so the email is left blank. Tap the name to choose.")
        } else if job.client == nil || job.client?.name.isEmpty == true {
            out.append("Who is this for? Tap the client box and say the name.")
        }
        if !EmailAddress.isPlausible(job.client?.email) { out.append("The client's email address is missing or looks wrong.") }
        if job.client?.otherEmails.contains(where: { !$0.isEmpty && !EmailAddress.isPlausible($0) }) == true {
            out.append("One of the other email addresses looks wrong.")
        }
        if job.needsAddressCheck { out.append("The address couldn't be checked on the map. Tap the address to check it.") }
        if job.items.isEmpty { out.append("There are no items on this job.") }
        if job.hasMissingPrices { out.append("Some items don't have a price. They'll show on the invoice with no price.") }
        return out
    }
}

extension Invoice {
    @MainActor var draftLinks: [JobDraftDeletion.Link] {
        return JobDraftDeletion.Link.links(number: number, sent: isSent, invoiceID: gmailDraftID,
                                     thread: gmailThreadID, recordID: recordDraftID,
                                     recordThread: recordThreadID, account: linkedAccount)
    }

    /// Older builds only recorded the account in the local safety trial.
    @MainActor var linkedAccount: String {
        if !draftAccount.isEmpty { return draftAccount }
        return InvoiceTrialStore.shared.trial.entries.first { $0.id == id && !$0.monthly }?.latest.contact.account ?? ""
    }
}
