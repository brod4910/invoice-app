import InvoiceCore
import SwiftData
import SwiftUI

/// On the first screen once a month is over: "3 monthly invoices to check".
struct MonthlyDueCard: View {
    let due: [MonthlyInvoiceBuilder.Due]
    @Environment(Navigator.self) private var navigator: Navigator?

    var body: some View {
        let updates = due.filter(\.needsUpdate).count
        let new = due.count - updates
        Button { navigator?.open(.monthlyInvoices) } label: {
            HStack(spacing: 14) {
                Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 36))
                VStack(alignment: .leading, spacing: 4) {
                    if new > 0 {
                        Text(new == 1 ? "1 monthly invoice to check" : "\(new) monthly invoices to check")
                            .font(.title2.bold())
                    }
                    if updates > 0 {
                        Text(updates == 1 ? "1 monthly invoice needs updating" : "\(updates) monthly invoices need updating")
                            .font(new > 0 ? Font.title3 : Font.title2.bold())
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.title2.bold())
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue, in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }
}

/// The monthly invoices waiting on Dad, then the last few already in Gmail.
struct MonthlyInvoicesView: View {
    @Query private var properties: [ClientProperty]
    @Query(sort: \MonthlyInvoice.month, order: .reverse) private var invoices: [MonthlyInvoice]

    var body: some View {
        let due = MonthlyInvoiceBuilder.due(properties)
        let done = invoices.filter { !$0.gmailDraftID.isEmpty && $0.property != nil && !MonthlyInvoiceBuilder.isOutOfDate($0) }
        List {
            Section {
                if due.isEmpty {
                    Text("Nothing to check right now. Monthly invoices are made on the last day of each month.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                ForEach(due) { item in
                    NavigationLink(value: Route.monthlyInvoice(item.property, item.month)) {
                        MonthlyRow(property: item.property, month: item.month,
                                   status: item.needsUpdate ? "Changed since it went to Gmail" : "Ready to check",
                                   statusColor: item.needsUpdate ? .orange : .blue)
                    }
                }
            } header: {
                Text("To check").font(.title3.bold())
            }
            if !done.isEmpty {
                Section {
                    ForEach(done.prefix(30)) { invoice in
                        if let property = invoice.property {
                            NavigationLink(value: Route.monthlyInvoice(property, invoice.month)) {
                                MonthlyRow(property: property, month: invoice.month,
                                           status: invoice.sent
                                               ? "Invoice #\(String(format: "%04d", invoice.number)). \(SentLabel.text(invoice.sentAt))"
                                               : "Invoice #\(String(format: "%04d", invoice.number)) in Gmail drafts. Not sent yet",
                                           statusColor: invoice.sent ? .green : .blue)
                            }
                        }
                    }
                } header: {
                    Text("In Gmail").font(.title3.bold())
                }
            }
        }
        .navigationTitle("Monthly invoices")
    }
}

private struct MonthlyRow: View {
    let property: ClientProperty
    let month: Date
    let status: String
    let statusColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(property.client?.name ?? "No client").font(.title3.bold())
            Text(property.displayName)
            Text(MonthlyBilling.monthName(month)).foregroundStyle(.secondary)
            Text(status).foregroundStyle(statusColor)
        }
        .padding(.vertical, 4)
    }
}

/// One property's invoice for one month: what it looks like, and one button to put it in Gmail.
struct MonthlyInvoiceView: View {
    let property: ClientProperty
    let month: Date
    @Environment(GmailClient.self) private var gmail
    @Environment(\.modelContext) private var context
    @Environment(JobProcessor.self) private var processor
    @State private var working = false
    @State private var message: String?
    @State private var succeeded = false
    @State private var confirmSkip = false

    var body: some View {
        if property.isGone {
            Text("This property was removed.").font(.title3).padding()
        } else {
            content
        }
    }

    private var content: some View {
        let jobs = MonthlyInvoiceBuilder.jobs(for: property, month: month)
        let number = MonthlyInvoiceBuilder.number(property: property, month: month)
        let doc = MonthlyInvoiceBuilder.document(property: property, month: month, jobs: jobs, number: number)
        let warnings = MonthlyInvoiceBuilder.warnings(property: property, month: month, jobs: jobs)
        let invoice = property.invoice(for: month)
        let drafted = invoice.map { !$0.gmailDraftID.isEmpty } ?? false

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(MonthlyBilling.monthName(month)): \(property.sortedCharges.count) monthly, \(jobs.count) extra job\(jobs.count == 1 ? "" : "s")")
                    .font(.title3.bold())
                ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if invoice?.skipped == true {
                    Label("You chose not to bill this month.", systemImage: "nosign").foregroundStyle(.secondary)
                }
            }
            .font(.title3)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)

            PDFPreview(data: InvoicePDF.make(doc))

            VStack(spacing: 12) {
                if let message {
                    Text(message)
                        .font(.title3)
                        .foregroundStyle(succeeded ? .green : .red)
                        .multilineTextAlignment(.center)
                }
                if let invoice, invoice.sent {
                    Text("\(invoice.sentAt.map { "This invoice was sent on \($0.formatted(date: .long, time: .omitted))." } ?? "This invoice was sent.") New extra work goes on next month's invoice.")
                        .font(.title3)
                        .multilineTextAlignment(.center)
                } else {
                    if let invoice, invoice.isWaitingToSend {
                        Text("It's in your Gmail drafts. It has not been sent yet.")
                            .font(.title3)
                            .multilineTextAlignment(.center)
                        OpenGmailButton()
                    }
                    Button { Task { await draft() } } label: {
                        if working {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 72)
                        } else {
                            Label(drafted ? "Update Gmail draft" : "Put in Gmail drafts", systemImage: "envelope.fill")
                                .font(.title2.bold())
                                .frame(maxWidth: .infinity, minHeight: 72)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    // Made on the last day, so the month's extra work is all on it.
                    .disabled(working || doc.lines.isEmpty || (!drafted && !MonthlyBilling.isReady(month, now: Date())))
                    if !drafted, invoice?.skipped != true {
                        Button("Don't bill this month") { confirmSkip = true }
                            .font(.title3)
                            .disabled(working)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Invoice #\(doc.formattedNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Don't send an invoice for \(property.displayName) for \(MonthlyBilling.monthName(month))?",
                            isPresented: $confirmSkip, titleVisibility: .visible) {
            Button("Yes, skip this month", role: .destructive) {
                MonthlyInvoiceBuilder.skip(property: property, month: month, context: context)
                message = "Skipped. Any extra work moves to next month's invoice."
                succeeded = true
            }
            Button("No, keep it", role: .cancel) {}
        }
        // Was it sent from Gmail since it was last checked?
        .task { await SentTracker.refresh(context: context, gmail: gmail) }
    }

    private func draft() async {
        working = true
        defer { working = false }
        do {
            // Drop notes the jobs have settled since, before the job record is made.
            for job in MonthlyInvoiceBuilder.jobs(for: property, month: month) { await processor.refreshNotes(of: job) }
            message = try await MonthlyInvoiceBuilder.saveToGmail(property: property, month: month, gmail: gmail, context: context)
            succeeded = true
        } catch {
            succeeded = false
            message = error.localizedDescription
        }
    }
}
