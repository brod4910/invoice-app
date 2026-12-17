import InvoiceCore
import SwiftData
import SwiftUI
import PDFKit

struct InvoicePreviewView: View {
    @Bindable var job: Job
    @Environment(\.modelContext) private var context
    @State private var working = false
    @State private var emailSearch: EmailSearch = .idle
    @Environment(JobProcessor.self) private var processor

    enum EmailSearch { case idle, searching, found, notFound, choose([EmailSuggestion]) }

    /// Reuse the job's earlier invoice number if it already has one, so numbers don't skip.
    private var number: Int {
        job.latestInvoice?.number ?? BusinessSettings.nextInvoiceNumber
    }

    @State private var showPDF = false
    @State private var editClient = false
    @State private var choices: EmailChoices?

    var body: some View {
        let doc = InvoiceBuilder.document(for: job, number: number)
        let warnings = InvoiceBuilder.warnings(for: job)
        let recipients = job.client?.invoiceEmails ?? []
        List {
            Section {
                VStack(spacing: 6) {
                    Text("Invoice #\(doc.formattedNumber)").font(.headline).foregroundStyle(.secondary)
                    Text(Money.format(cents: doc.totalCents))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                    if job.hasMissingPrices { Text("Total so far").foregroundStyle(.orange) }
                    if !job.displayAddress.isEmpty { Text(job.displayAddress).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section("Email to") {
                Button { editClient = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(doc.clientName.isEmpty ? "Add client" : doc.clientName).font(.title3.bold())
                            ForEach(Array(recipients.enumerated()), id: \.offset) { _, email in
                                Text(email).foregroundStyle(.secondary)
                            }
                            if recipients.isEmpty { Text("Add email").foregroundStyle(Color.accentColor) }
                        }
                        Spacer()
                        Image(systemName: "pencil").foregroundStyle(Color.accentColor)
                    }
                }.buttonStyle(.plain).disabled(working || searching)
                if case .searching = emailSearch {
                    ProgressView("Looking for an email address…")
                }
                if case .choose(let people) = emailSearch, recipients.isEmpty {
                    Button("Choose recipients") { choices = EmailChoices(people: people) }
                }
                Label(Greeting.line(contactName: doc.contactName, email: doc.clientEmail, clientName: doc.clientName),
                      systemImage: "text.bubble").font(.title3)
                    .accessibilityHint("Email greeting")
            }
            Section {
                if warnings.isEmpty {
                    Label {
                        Text(job.items.count == 1 ? "1 item priced" : "All \(job.items.count) items priced")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                } else {
                    ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
                if !job.media.isEmpty { Label("Photos and videos: \(job.media.count)", systemImage: "photo") }
                Button { showPDF = true } label: {
                    Label("View full invoice", systemImage: "doc.text.magnifyingglass").font(.headline)
                        .frame(minHeight: 44)
                }
            }
        }
        .listSectionSpacing(18)
        .safeAreaInset(edge: .bottom) {
            InvoiceDraftActions(job: job, working: $working)
                .disabled(searching)
                .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
        }
        .sheet(isPresented: $editClient) { ClientEditor(job: job) }
        .sheet(item: $choices) { selected in
            EmailChoiceSheet(clientName: doc.clientName, people: selected.people) { emails in
                if let client = job.client, let first = emails.first {
                    client.email = first
                    client.otherEmails = Array(emails.dropFirst())
                    try? context.save()
                }
                choices = nil
            }
        }
        .sheet(isPresented: $showPDF) {
            NavigationStack {
                PDFPreview(data: InvoicePDF.make(doc))
                    .navigationTitle("Invoice #\(doc.formattedNumber)").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { showPDF = false } }
            }
        }
        .task { await searchForEmail() }
        .navigationTitle("Review invoice")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var searching: Bool {
        if case .searching = emailSearch { return true }
        return false
    }

}

/// Both entry points save the same draft. Only the job screen offers optional review.
struct InvoiceDraftActions: View {
    let job: Job
    @Binding var working: Bool
    var review: (() -> Void)?
    @Environment(GmailClient.self) private var gmail
    @Environment(JobProcessor.self) private var processor
    @Environment(\.modelContext) private var context
    @State private var message: String?
    @State private var confirmDraft = false
    @State private var lookingUpEmail = false

    var body: some View {
        VStack(spacing: 4) {
            if working {
                Text(progressText).multilineTextAlignment(.center)
                ProgressView().frame(maxWidth: .infinity, minHeight: 52)
            } else if let invoice = job.latestInvoice, invoice.isWaitingToSend, !InvoiceBuilder.draftIsOutOfDate(job) {
                Text("In Gmail drafts, open Invoice #\(String(format: "%04d", invoice.number)) and tap Send.")
                    .multilineTextAlignment(.center)
                OpenGmailButton()
            } else {
                if let review {
                    Button(action: review) {
                        Label("Review invoice first", systemImage: "doc.text.magnifyingglass")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                } else {
                    Text("You’ll send it yourself in Gmail.").foregroundStyle(.secondary)
                }
                ActionButton(title: draftTitle, systemImage: "envelope.fill", kind: .primary) {
                    Task { await save() }
                }
                .disabled(job.items.isEmpty || job.isProcessing)
                .accessibilityHint("Saves a draft. You send it yourself in Gmail.")
            }
        }
        .alert("Gmail draft", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
        .confirmationDialog("Save a draft anyway?", isPresented: $confirmDraft, titleVisibility: .visible) {
            Button("Save draft") { Task { await save(confirmed: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(InvoiceBuilder.warnings(for: job).joined(separator: "\n")) }
    }

    private var progressText: String {
        if lookingUpEmail { return "Looking for an email address…" }
        return job.media.contains { $0.isVideo && $0.driveLink.isEmpty }
            ? "Uploading videos. Keep the app open." : "Saving draft…"
    }

    private var draftTitle: String {
        if job.latestInvoice?.isSent == true { return "Save corrected draft" }
        return job.latestInvoice?.isWaitingToSend == true ? "Update Gmail draft" : "Save to Gmail"
    }

    private func save(confirmed: Bool = false) async {
        guard !working, !job.isProcessing, !job.items.isEmpty else { return }
        working = true
        defer { working = false }
        // Review already runs lookup and offers the recipient picker on entry.
        if let review, let client = job.client, !client.name.isEmpty, client.email.isEmpty {
            lookingUpEmail = true
            await processor.findEmail(for: client, address: job.address)
            lookingUpEmail = false
            guard !job.isGone, job.client == client else { return }
            if client.email.isEmpty { review(); return }
        }
        if !confirmed && !InvoiceBuilder.warnings(for: job).isEmpty {
            if let review { review() } else { confirmDraft = true }
            return
        }
        do {
            await processor.refreshNotes(of: job)
            let result = try await InvoiceBuilder.saveToGmail(job: job, gmail: gmail, context: context)
            message = result
        } catch {
            message = error.localizedDescription
        }
    }
}

struct OpenGmailButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        ActionButton(title: "Open Gmail", systemImage: "envelope.open.fill", kind: .primary) {
            openURL(URL(string: "googlegmail://")!) { opened in
                if !opened { openURL(URL(string: "https://mail.google.com/mail/#drafts")!) }
            }
        }
    }
}

/// Shows the exact PDF that will be attached.
struct PDFPreview: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .secondarySystemBackground
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        view.document = PDFDocument(data: data)
    }
}

extension InvoicePreviewView {
    /// Fills a missing email when the invoice is opened, for jobs recorded before lookup existed
    /// or when the name was fixed by hand.
    fileprivate func searchForEmail() async {
        guard EmailAddress.isPlausible(job.client?.email) == false else { return }
        guard let client = job.client, !client.name.isEmpty else {
            emailSearch = .notFound
            return
        }
        // Something was typed but looks wrong: leave it for Dad to fix, don't overwrite it.
        guard client.email.isEmpty else { return }
        emailSearch = .searching
        switch await processor.findEmail(for: client, address: job.address) {
        case .found: emailSearch = .found
        case .choices(let people):
            emailSearch = .choose(people)
            choices = EmailChoices(people: people)
        case .none: emailSearch = client.email.isEmpty ? .notFound : .found
        }
    }
}

