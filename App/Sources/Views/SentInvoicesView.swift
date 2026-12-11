import InvoiceCore
import SwiftData
import SwiftUI

/// Every invoice that was sent, by the month the work was done, with each month's total.
/// Jobs move here from the job lists once their invoice is sent.
struct SentInvoicesView: View {
    @Query private var invoices: [Invoice]
    @Query private var monthlyInvoices: [MonthlyInvoice]
    @Environment(\.modelContext) private var context
    @Environment(GmailClient.self) private var gmail

    struct Row: Identifiable {
        let id: String
        let number: Int
        let name: String
        let detail: String
        let sentAt: Date
        /// When the work was done: the job's day, or the month a monthly invoice covers.
        let workDate: Date
        let totalCents: Int
        let route: Route
    }

    struct Month: Identifiable {
        let start: Date
        let rows: [Row]
        var id: Date { start }
        var totalCents: Int { rows.reduce(0) { $0 + $1.totalCents } }
    }

    var body: some View {
        let months = Self.months(invoices: invoices, monthly: monthlyInvoices)
        List {
            ForEach(months) { month in
                Section {
                    ForEach(month.rows) { row in
                        NavigationLink(value: row.route) { rowView(row) }
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(MonthlyBilling.monthName(month.start)).font(.title2.bold())
                        Spacer()
                        Text(Money.format(cents: month.totalCents)).font(.title2.bold()).monospacedDigit()
                    }
                    .foregroundStyle(.primary)
                    .textCase(nil)
                } footer: {
                    Text(month.rows.count == 1 ? "1 invoice sent" : "\(month.rows.count) invoices sent")
                        .font(.body)
                }
            }
        }
        .navigationTitle("Sent invoices")
        .overlay {
            if months.isEmpty {
                ContentUnavailableView("No sent invoices yet", systemImage: "checkmark.circle",
                                       description: Text("Invoices show up here once they've been sent from Gmail."))
            }
        }
        // Catch anything sent since the last look.
        .task { await SentTracker.refresh(context: context, gmail: gmail) }
        .refreshable { await SentTracker.refresh(context: context, gmail: gmail, force: true) }
    }

    private func rowView(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.name).font(.title3.bold()).lineLimit(2)
                Spacer(minLength: 0)
                Text(Money.format(cents: row.totalCents)).font(.title3.bold()).monospacedDigit()
            }
            Text("Invoice #\(String(format: "%04d", row.number)) · \(SentLabel.text(row.sentAt))")
                .font(.body)
                .foregroundStyle(.secondary)
            if !row.detail.isEmpty {
                Text(row.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    /// Newest month of work first; latest work first within a month.
    static func months(invoices: [Invoice], monthly: [MonthlyInvoice]) -> [Month] {
        let own: [Row] = invoices.compactMap { invoice in
            guard let sentAt = invoice.sentAt, let job = invoice.job, !job.isGone else { return nil }
            return Row(id: "job-\(invoice.id)", number: invoice.number, name: job.displayTitle,
                       detail: [job.jobDate.formatted(.dateTime.month(.abbreviated).day()), job.displayAddress]
                           .filter { !$0.isEmpty }.joined(separator: " · "), sentAt: sentAt, workDate: job.jobDate, totalCents: invoice.totalCents, route: .job(job))
        }
        let months: [Row] = monthly.compactMap { invoice in
            guard invoice.sent, !invoice.skipped, let property = invoice.property, !property.isGone else { return nil }
            // Ones marked sent before the date was kept count from when they were drafted.
            return Row(id: "month-\(invoice.id)", number: invoice.number, name: property.client?.name ?? property.displayName,
                       detail: "\(property.displayName), \(invoice.monthName) monthly",
                       sentAt: invoice.sentAt ?? invoice.updatedAt, workDate: invoice.month, totalCents: invoice.totalCents,
                       route: .monthlyInvoice(property, invoice.month))
        }
        let grouped = Dictionary(grouping: own + months) { MonthlyBilling.monthStart($0.workDate) }
        return grouped
            .map { Month(start: $0.key, rows: $0.value.sorted { ($0.workDate, $0.sentAt) > ($1.workDate, $1.sentAt) }) }
            .sorted { $0.start > $1.start }
    }
}
