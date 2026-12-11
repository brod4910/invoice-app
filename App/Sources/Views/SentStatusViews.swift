import InvoiceCore
import SwiftUI

/// An invoice in Gmail drafts that hasn't been sent: a job's own invoice or a monthly one.
struct WaitingInvoice: Identifiable {
    let id: String
    let number: Int
    let name: String
    let totalCents: Int
    let draftedAt: Date
    let route: Route

    static func list(invoices: [Invoice], monthly: [MonthlyInvoice]) -> [WaitingInvoice] {
        let own: [WaitingInvoice] = invoices.compactMap { invoice in
            guard invoice.isWaitingToSend, let job = invoice.job, !job.isGone else { return nil }
            return WaitingInvoice(id: "job-\(invoice.id)", number: invoice.number, name: job.displayTitle,
                                  totalCents: invoice.totalCents, draftedAt: invoice.updatedAt, route: .job(job))
        }
        let months: [WaitingInvoice] = monthly.compactMap { invoice in
            guard invoice.isWaitingToSend, let property = invoice.property, !property.isGone else { return nil }
            return WaitingInvoice(id: "month-\(invoice.id)", number: invoice.number,
                                  name: "\(property.displayName), \(invoice.monthName)",
                                  totalCents: invoice.totalCents, draftedAt: invoice.updatedAt,
                                  route: .monthlyInvoice(property, invoice.month))
        }
        return (own + months).sorted { $0.draftedAt < $1.draftedAt }
    }
}

/// On the first screen: the invoices still sitting in Gmail drafts, oldest first, and one big
/// button to open Gmail and send them. Tapping one opens its job.
struct WaitingToSendCard: View {
    let waiting: [WaitingInvoice]
    @Environment(Navigator.self) private var navigator: Navigator?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(waiting.count == 1 ? "1 invoice waiting to send" : "\(waiting.count) invoices waiting to send",
                  systemImage: "envelope.badge.fill")
                .font(.title2.bold())
            Text("These are in your Gmail drafts. Nobody has them yet.")
                .font(.body)
                .foregroundStyle(.secondary)

            ForEach(waiting.prefix(5)) { item in
                Button { navigator?.open(item.route) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.title3.weight(.semibold)).lineLimit(2)
                            Text("Invoice #\(String(format: "%04d", item.number))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(Money.format(cents: item.totalCents)).font(.title3.bold()).monospacedDigit()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4)
            }
            if waiting.count > 5 {
                Text("and \(waiting.count - 5) more").font(.body).foregroundStyle(.secondary)
            }

            OpenGmailButton()
        }
        .card()
    }
}

/// Opens the Gmail app (or Gmail in Safari if the app isn't there) to send the drafts.
struct OpenGmailButton: View {
    var title = "Open Gmail to send"
    @Environment(\.openURL) private var openURL

    var body: some View {
        ActionButton(title: title, systemImage: "envelope.open.fill", kind: .primary) {
            openURL(URL(string: "googlegmail://")!) { opened in
                if !opened { openURL(URL(string: "https://mail.google.com/mail/u/0/#drafts")!) }
            }
        }
    }
}
