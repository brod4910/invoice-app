import InvoiceCore
import SwiftData
import SwiftUI

struct InvoiceTrialView: View {
    @Environment(GmailClient.self) private var gmail
    @Environment(\.modelContext) private var context
    @AppStorage(InvoiceTrialStore.limitKey) private var limit = InvoiceTrialStore.defaultLimit
    @State private var refreshing = false
    private let store = InvoiceTrialStore.shared

    var body: some View {
        let account = gmail.signedInEmail?.lowercased()
        let entries = store.trial.entries.reversed().filter { $0.first.contact.account == account }
        let trusted = store.trial.trusted.filter { $0.account == account }.sorted { $0.name < $1.name }
        List {
            Section {
                Label("Direct sending is off", systemImage: "lock.fill").font(.headline)
                Text("Only you can send from Gmail. This trial checks new drafts on this phone, including monthly invoices.")
                if let error = store.error { Text(error).foregroundStyle(.red) }
                if let account {
                    Text(account).foregroundStyle(.secondary)
                    Button(refreshing ? "Checking Gmail…" : "Check sent invoices") {
                        refreshing = true
                        Task {
                            await SentTracker.refresh(context: context, gmail: gmail, force: true)
                            refreshing = false
                        }
                    }.disabled(refreshing || store.checking)
                } else {
                    Text("Sign in to Gmail to see this account’s results.")
                }
            }
            Section {
                Stepper("Flag totals over \(Money.format(cents: limit * 100))", value: $limit, in: 50...100000, step: 50)
            } footer: {
                Text("Applies to future drafts. The first draft keeps its original result when updated.")
            }
            if account != nil {
                if entries.isEmpty {
                    Text("Save your next invoice to Gmail to start the report.")
                } else {
                    summary(entries)
                }
                Section {
                    if trusted.isEmpty { Text("No verified recipients yet.") }
                    ForEach(trusted, id: \.self) { contact in
                        VStack(alignment: .leading) {
                            Text(contact.name).bold()
                            Text(contact.recipients.joined(separator: ", "))
                            Button("Remove verification", role: .destructive) { store.trust(contact, enabled: false) }
                                .buttonStyle(.borderless)
                        }
                    }
                } header: { Text("Verified recipients") } footer: {
                    Text("Open a matched sent invoice to verify its recipients for this client. A new address or a different recipient list needs another check.")
                }
                Section("Invoices") {
                    ForEach(entries) { entry in
                        NavigationLink {
                            TrialDetails(id: entry.id, account: entry.first.contact.account)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("#\(entry.latest.number) · \(entry.latest.contact.name)").font(.headline)
                                Text(entry.passed ? "Passed initial checks" : "Needed review")
                                    .foregroundStyle(entry.passed ? Color.primary : .orange)
                                Text(entry.outcome.rawValue).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Invoice safety trial")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func summary(_ entries: [InvoiceTrial.Entry]) -> some View {
        let passed = entries.filter(\.passed)
        Section {
            count("Invoices prepared", entries.count)
            count("Passed initial checks", passed.count)
            count("Needed review", entries.count - passed.count)
            count("Passed, then changed", passed.filter { !$0.changes.isEmpty || $0.previouslySent }.count)
            count("Passed and matched unchanged", passed.filter(\.unchanged).count)
        } header: { Text("Trial results") } footer: {
            Text("Aim for 30–50 invoices. Review any changes, especially after a pass. A match can’t prove the original details were correct.")
        }
        Section("Why drafts needed review") {
            ForEach(InvoiceTrial.Reason.allCases, id: \.self) { reason in
                let total = entries.filter { $0.first.reasons.contains(reason) }.count
                if total > 0 { count(reason.rawValue, total) }
            }
            if passed.count == entries.count { Text("No flags") }
        }
        Section {
            ForEach(InvoiceTrial.Outcome.allCases, id: \.self) { outcome in
                count(outcome.rawValue, entries.filter { $0.outcome == outcome }.count)
            }
        } header: { Text("Latest draft compared with Gmail") } footer: {
            Text("Checks the PDF and visible recipients, including Cc and Bcc. It can’t verify changes to the email text, photos or links. An unverified copy never counts as a match.")
        }
        Section {
            ForEach(InvoiceTrial.Change.allCases, id: \.self) { change in
                count(change.rawValue, entries.filter { $0.changes.contains(change) }.count)
            }
        } header: { Text("Changes since the first draft") } footer: {
            Text("One invoice can have several changes. Price and address changes come from updates in this app. Edits before the first draft aren’t tracked.")
        }
    }

    private func count(_ title: String, _ total: Int) -> some View {
        LabeledContent(title, value: String(total)).monospacedDigit()
    }
}

private struct TrialDetails: View {
    let id: UUID
    let account: String
    private let store = InvoiceTrialStore.shared
    @State private var confirm = false

    var body: some View {
        if let entry = store.trial.entries.first(where: { $0.id == id && $0.first.contact.account == account }) {
            let contact = entry.latest.contact
            List {
                Section(entry.monthly ? "Monthly invoice" : "Job invoice") {
                    Text(entry.first.date, style: .date)
                    Text(entry.outcome.rawValue)
                    LabeledContent("Draft updates", value: String(entry.revisions))
                    if entry.previouslySent { Text("A previous version was sent.").foregroundStyle(.orange) }
                }
                snapshot(entry.first, title: "First draft")
                if entry.revisions > 0 { snapshot(entry.latest, title: "Latest draft") }
                Section("Changes observed") {
                    if entry.changes.isEmpty { Text("None observed") }
                    ForEach(InvoiceTrial.Change.allCases.filter(entry.changes.contains), id: \.self) { change in
                        Text(change.rawValue)
                    }
                }
                if entry.outcome == .matched && contact.valid && !store.trial.trusted.contains(contact) {
                    Section {
                        Button("Verify recipients for this client") { confirm = true }
                    } footer: {
                        Text("Only verify these addresses if you know they belong to the right people. This affects future checks only.")
                    }
                    .confirmationDialog("Verify \(contact.recipients.joined(separator: ", ")) for \(contact.name)?",
                                        isPresented: $confirm, titleVisibility: .visible) {
                        Button("Verify recipients") { store.trust(contact, enabled: true) }
                        Button("Cancel", role: .cancel) {}
                    }
                }
            }
            .navigationTitle("Invoice #\(entry.latest.number)")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func snapshot(_ value: InvoiceTrial.Snapshot, title: String) -> some View {
        Section(title) {
            Text(value.contact.name)
            Text(value.contact.recipients.joined(separator: ", "))
            Text(value.address)
            LabeledContent("Total", value: Money.format(cents: value.total))
            LabeledContent("Trial limit", value: Money.format(cents: value.limit))
            if value.reasons.isEmpty { Label("Passed checks", systemImage: "checkmark.circle") }
            ForEach(value.reasons, id: \.self) { reason in
                Label(reason.rawValue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
        }
    }
}
