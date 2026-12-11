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
            guard let state = try? await gmail.sendState(draftID: invoice.gmailDraftID, threadID: invoice.gmailThreadID,
                                                         invoiceNumber: invoice.number) else { continue }
            apply(state, to: invoice)
        }

        let monthly = ((try? context.fetch(FetchDescriptor<MonthlyInvoice>())) ?? []).filter(\.isWaitingToSend)
        for invoice in monthly {
            guard let state = try? await gmail.sendState(draftID: invoice.gmailDraftID, threadID: invoice.gmailThreadID,
                                                         invoiceNumber: invoice.number) else { continue }
            apply(state, to: invoice)
        }
        try? context.save()
    }

    static func apply(_ state: GmailClient.SendState, to invoice: Invoice) {
        switch state {
        case .waiting:
            break
        case .sent(let date):
            invoice.sentAt = date
            invoice.job?.status = .invoiced
        case .deleted:
            invoice.gmailDraftID = ""
            invoice.gmailThreadID = ""
            if let job = invoice.job, job.status == .invoiced { job.status = .ready }
        }
    }

    static func apply(_ state: GmailClient.SendState, to invoice: MonthlyInvoice) {
        switch state {
        case .waiting:
            break
        case .sent(let date):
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
