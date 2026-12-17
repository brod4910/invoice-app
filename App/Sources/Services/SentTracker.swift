import Foundation
import SwiftData

/// Keeps track of which invoices Dad has actually sent. He sends them from Gmail, so the app
/// checks Gmail for each invoice still waiting in drafts:
/// - still in drafts: waiting to send
/// - in Sent mail: sent, with the day it went
/// - gone and not in Sent mail: the draft was deleted, so the invoice goes back to "not sent"
///   (it keeps its number, items and everything said; only the draft link is cleared).
/// Read-only in Gmail. Runs when the app opens and when the first screen is pulled down.
@MainActor
enum SentTracker {
    private static var lastRun: Date?
    private static var running = false

    static func refresh(context: ModelContext, gmail: GmailClient, force: Bool = false) async {
        guard gmail.isSignedIn, !running else { return }
        if !force, let lastRun, Date().timeIntervalSince(lastRun) < 60 { return }
        running = true
        defer { running = false; lastRun = Date() }

        let invoices = ((try? context.fetch(FetchDescriptor<Invoice>())) ?? []).filter(\.isWaitingToSend)
        for invoice in invoices {
            let draftID = invoice.gmailDraftID
            let account = gmail.signedInEmail
            guard invoice.linkedAccount.isEmpty || invoice.linkedAccount.lowercased() == account?.lowercased() else { continue }
            guard let state = try? await gmail.sendState(draftID: invoice.gmailDraftID, threadID: invoice.gmailThreadID,
                                                         invoiceNumber: invoice.number) else { continue }
            guard invoice.modelContext != nil, !invoice.isDeleted, draftID == invoice.gmailDraftID, account == gmail.signedInEmail else { continue }
            apply(state, to: invoice, account: account)
        }

        let monthly = ((try? context.fetch(FetchDescriptor<MonthlyInvoice>())) ?? []).filter(\.isWaitingToSend)
        for invoice in monthly {
            let draftID = invoice.gmailDraftID
            let account = gmail.signedInEmail
            guard let state = try? await gmail.sendState(draftID: invoice.gmailDraftID, threadID: invoice.gmailThreadID,
                                                         invoiceNumber: invoice.number) else { continue }
            guard draftID == invoice.gmailDraftID, account == gmail.signedInEmail else { continue }
            apply(state, to: invoice, account: account)
        }
        try? context.save()
        await InvoiceTrialStore.shared.comparePending(gmail: gmail, context: context, retry: force)
    }

    static func apply(_ state: GmailClient.SendState, to invoice: Invoice, account: String?) {
        InvoiceTrialStore.shared.observe(state, id: invoice.id, draftID: invoice.gmailDraftID, account: account)
        switch state {
        case .waiting:
            break
        case .sent(let date, _):
            invoice.sentAt = date
            invoice.job?.status = .invoiced
        case .deleted:
            invoice.gmailDraftID = ""
            invoice.gmailThreadID = ""
            if let job = invoice.job, job.status == .invoiced { job.status = .ready }
        }
    }

    static func apply(_ state: GmailClient.SendState, to invoice: MonthlyInvoice, account: String?) {
        InvoiceTrialStore.shared.observe(state, id: invoice.id, draftID: invoice.gmailDraftID, account: account)
        switch state {
        case .waiting:
            break
        case .sent(let date, _):
            invoice.sent = true
            invoice.sentAt = date
        case .deleted:
            // Its jobs are let go so they're picked up again when the month is drafted again.
            invoice.gmailDraftID = ""
            invoice.gmailThreadID = ""
            for job in invoice.jobs {
                job.monthlyInvoice = nil
                if job.status == .invoiced { job.status = .ready }
            }
        }
    }
}
