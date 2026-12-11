import InvoiceCore
import SwiftData
import SwiftUI

struct JobDetailView: View {
    @Bindable var job: Job
    @Environment(\.modelContext) private var context
    @Environment(JobProcessor.self) private var processor
    @Environment(GmailClient.self) private var gmail
    @Environment(\.dismiss) private var dismiss
    @Environment(Navigator.self) private var navigator: Navigator?

    @State private var showRecorder = false
    @State private var deletingItem: LineItem?
    @State private var sayingAgain: Recording?
    /// The client, address or an item was tapped: the voice asks whether to change it (see ChangeFlowView).
    @State private var changing: ChangeRequest?
    @State private var viewingMedia: JobMedia?
    @State private var deletingMedia: JobMedia?
    @State private var editingClient = false
    @State private var pickingClient = false
    @State private var pickingProperty = false
    /// Apple Maps couldn't settle a spoken address: choose one it found, keep it, or change it.
    @State private var checkingAddress = false
    @State private var combiningItems = false
    @State private var confirmDelete = false
    @State private var updatingDraft = false
    @State private var draftMessage: String?
    /// Problems found before drafting (no email, missing prices): asks before going ahead.
    @State private var draftWarnings: [String]?
    /// Several people could get the invoice: Dad ticks who.
    @State private var emailChoices: EmailChoices?
    /// Set when the email choices were answered, so drafting carries on once that sheet closes.
    @State private var draftAfterChoosing = false

    var body: some View {
        List {
            headerSection

            actionsSection
            draftStatusSections
            Section("Items") {
                if job.items.isEmpty {
                    Text(job.isProcessing ? "Writing up what you said…" : "No items yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(job.sortedItems) { item in
                    LineItemRow(item: item, onTap: { changing = ChangeRequest(target: .item(item)) })
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { deletingItem = item } label: { Label("Delete", systemImage: "trash") }
                                .tint(.red)
                        }
                }
                if job.items.count > 1 {
                    // Dad often says one price for several things; this folds them into one item.
                    Button { combiningItems = true } label: {
                        Label("Combine items into one", systemImage: "square.stack.3d.up")
                            .font(.body.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }

            JobMediaSection(job: job, onOpen: { viewingMedia = $0 }, onDelete: { deletingMedia = $0 })

            failedRecordingsSection
        }
        .navigationTitle(job.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                // Emails can't be said reliably, so typing them stays possible, out of Dad's way.
                Button { editingClient = true } label: { Label("Edit client details", systemImage: "person.text.rectangle") }
                if job.client?.properties.isEmpty == false {
                    Button { pickingProperty = true } label: { Label("Change property", systemImage: "building.2") }
                }
                if job.property?.billsMonthly == true, job.monthlyInvoice == nil {
                    Button { job.ownInvoice.toggle(); try? context.save() } label: {
                        Label(job.ownInvoice ? "Put on the monthly invoice" : "Give this job its own invoice",
                              systemImage: job.ownInvoice ? "calendar" : "envelope")
                    }
                }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete job", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("More")
            }
        }
        // Simulator only: type more for this job, since the Mac's mic can't be used there.
        .simulatorTyping(job: job)
        .onAppear { processor.jobScreenOpened(job) }
        // Was the invoice sent from Gmail since it was last checked?
        .task { await SentTracker.refresh(context: context, gmail: gmail) }
        .onDisappear { processor.jobScreenClosed(job) }
        // Only silence was recorded and the recording was dropped: nothing to show, so go back.
        .onChange(of: job.isEmpty) { _, empty in
            if empty && !showRecorder && sayingAgain == nil && changing == nil { dismiss() }
        }
        .sheet(isPresented: $editingClient) { ClientEditor(job: job) }
        // A system pop-up, so it stays tidy with large text. Cancel undoes an accidental tap.
        .sheet(isPresented: $pickingClient) { ClientPickerView(job: job) }
        .sheet(isPresented: $pickingProperty) { PropertyPickerView(job: job) }
        .sheet(isPresented: $combiningItems) { CombineItemsView(job: job) }
        .confirmationDialog(job.addressChoices.isEmpty ? "Check the address" : "Which address is it?",
                            isPresented: $checkingAddress, titleVisibility: .visible) {
            ForEach(job.addressChoices, id: \.self) { option in
                Button(option) { useAddress(option) }
            }
            Button("Keep it as it is") {
                job.addressNeedsCheck = false
                job.addressChoices = []
                try? context.save()
            }
            Button("Change the address") { changing = ChangeRequest(target: .address) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(job.addressChoices.isEmpty
                 ? "\"\(job.address)\" wasn't found on Apple Maps."
                 : "\"\(job.address)\" could be more than one place on Apple Maps.")
        }
        .confirmationDialog(
            "Put it in Gmail anyway?",
            isPresented: Binding(get: { draftWarnings != nil }, set: { if !$0 { draftWarnings = nil } }),
            titleVisibility: .visible,
            presenting: draftWarnings
        ) { _ in
            Button("Put it in Gmail") { Task { await updateDraft() } }
            Button("Cancel", role: .cancel) {}
        } message: { warnings in
            Text(warnings.joined(separator: "\n"))
        }
        .sheet(item: $emailChoices, onDismiss: {
            if draftAfterChoosing {
                draftAfterChoosing = false
                checkThenDraft()
            }
        }) { choices in
            EmailChoiceSheet(clientName: job.client?.name ?? "this client", people: choices.people) { emails in
                if let client = job.client, let first = emails.first {
                    client.email = first
                    client.otherEmails = Array(emails.dropFirst())
                    try? context.save()
                }
                draftAfterChoosing = true
                emailChoices = nil
            }
        }
        .fullScreenCover(isPresented: $showRecorder) {
            RecordingView(existingJob: job) { _ in showRecorder = false }
        }
        .fullScreenCover(item: $sayingAgain) { recording in
            // Says this recording again: the new clip replaces its client, address, title or items.
            RecordingView(existingJob: job, replacing: recording) { _ in sayingAgain = nil }
        }
        .fullScreenCover(item: $changing) { request in
            ChangeFlowView(job: job, target: request.target) { changing = nil }
        }
        .fullScreenCover(item: $viewingMedia) { MediaViewer(media: $0) }
        .sheet(item: $deletingMedia) { media in
            DeleteConfirmView(
                question: media.isVideo ? "Are you sure you want to delete this video?" : "Are you sure you want to delete this photo?",
                name: job.displayTitle,
                detail: nil,
                deleteLabel: media.isVideo ? "Yes, delete video" : "Yes, delete photo"
            ) {
                MediaImporter.delete(media, context: context)
            }
        }
        .sheet(item: $deletingItem) { item in
            DeleteConfirmView.forItem(item) {
                context.delete(item)
                try? context.save()
            }
        }
        .sheet(isPresented: $confirmDelete) {
            DeleteConfirmView.forJob(job) {
                context.delete(job)
                try? context.save()
                dismiss()
            }
        }
    }
}

extension JobDetailView {
    /// Client, address, emails, date and total. Tap the client or address to change it.
    fileprivate var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if job.needsClientChoice {
                    Button { pickingClient = true } label: {
                        Label("Which client is this? Tap to choose.", systemImage: "questionmark.circle.fill")
                            .font(.title3.bold())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                Button { changing = ChangeRequest(target: .client) } label: {
                    Label {
                        Text(job.client?.name.isEmpty == false ? job.client!.name
                             : (job.needsClientChoice ? job.displayTitle : "Add client name"))
                            .foregroundStyle(job.client == nil && !job.needsClientChoice ? .secondary : .primary)
                    } icon: {
                        Image(systemName: "person.fill").foregroundStyle(BoxColor.client)
                    }
                    .font(.title2.bold())
                }
                .buttonStyle(FieldBoxStyle(tint: BoxColor.client))
                if job.client == nil && !job.needsClientChoice {
                    Button("Pick a past client") { pickingClient = true }
                        .font(.body.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                Button { changing = ChangeRequest(target: .address) } label: {
                    Label {
                        Text(job.displayAddress.isEmpty ? "Add address" : job.displayAddress)
                            .foregroundStyle(job.displayAddress.isEmpty ? .secondary : .primary)
                    } icon: {
                        Image(systemName: "mappin.and.ellipse").foregroundStyle(BoxColor.address)
                    }
                    .font(.body.weight(.medium))
                }
                .buttonStyle(FieldBoxStyle(tint: BoxColor.address))
                if job.needsAddressCheck {
                    Button { checkingAddress = true } label: {
                        Label(job.addressChoices.isEmpty ? "Address not found on the map. Tap to check."
                                                         : "Which address is it? Tap to choose.",
                              systemImage: "questionmark.circle.fill")
                            .font(.title3.bold())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                if let property = job.property, !property.name.isEmpty {
                    Label(property.name, systemImage: "building.2")
                        .font(.body.weight(.medium))
                }
                if job.needsPropertyChoice {
                    Button { pickingProperty = true } label: {
                        Label("Which property was this? Tap to choose.", systemImage: "questionmark.circle.fill")
                            .font(.title3.bold())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                if let emails = job.client?.invoiceEmails, !emails.isEmpty {
                    Label(emails.joined(separator: ", "), systemImage: "envelope")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Divider().padding(.vertical, 4)

                // What the job was, when, how much, and where it stands.
                if !job.title.isEmpty { Text(job.title).font(.headline) }
                Text(job.jobDate, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(Money.format(cents: job.totalCents))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                StatusBadge(job: job)
            }
            .padding(.vertical, 6)
        }
    }

    /// The three things Dad does on a job, together near the top.
    @ViewBuilder
    fileprivate var actionsSection: some View {
        Section {
            VStack(spacing: 10) {
                // An email about this place that hasn't been used yet: one tap adds it.
                FoundEmailBanner(job: job)

                ActionButton(title: "Add more to this job", systemImage: "mic.fill") { showRecorder = true }

                AddMediaButtons(job: job)

                if job.goesOnMonthlyInvoice {
                    // Extra work at a monthly property is billed with that month's invoice.
                    ActionButton(title: "On the \(MonthlyBilling.monthName(monthlyMonth)) invoice",
                                 systemImage: "calendar", kind: .primary) {
                        if let property = job.property { navigator?.open(.monthlyInvoice(property, monthlyMonth)) }
                    }
                    Text(monthlyInvoiceNote)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    // The main action: straight into Gmail drafts, no extra page to go through.
                    ActionButton(title: invoiceButtonTitle,
                                 systemImage: "paperplane.fill", kind: .primary, busy: updatingDraft) {
                        Task { await startDraft() }
                    }
                    .disabled(job.items.isEmpty || updatingDraft)

                    Button("See the invoice first") { navigator?.open(.invoicePreview(job)) }
                        .font(.body.weight(.semibold))
                        .buttonStyle(.borderless)
                        .padding(.top, 2)
                        .disabled(job.items.isEmpty)
                }
            }
            .listRowInsets(EdgeInsets())
        }
        .listRowBackground(Color.clear)

    }

    fileprivate var invoiceButtonTitle: String {
        guard let invoice = job.latestInvoice else { return "Put invoice in Gmail" }
        if invoice.isSent { return "Make a corrected invoice" }
        return invoice.isWaitingToSend ? "Update invoice in Gmail" : "Put invoice in Gmail"
    }

    /// Whether the invoice was sent, is waiting in Gmail drafts, needs updating, or is being put there.
    @ViewBuilder
    fileprivate var draftStatusSections: some View {
        if let invoice = job.latestInvoice, invoice.isSent, draftMessage == nil, !updatingDraft {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Invoice #\(String(format: "%04d", invoice.number)) was sent").font(.title3.bold())
                        Text("Sent \(invoice.sentAt?.formatted(date: .long, time: .omitted) ?? "")\(invoice.sentTo.isEmpty ? "" : " to \(invoice.sentTo)").")
                            .font(.body)
                        if InvoiceBuilder.changedSinceSent(job) {
                            Text("You changed this job after it was sent. The client has the old invoice. To send a corrected one, tap Make a corrected invoice.")
                                .font(.body)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } else if let invoice = job.latestInvoice, invoice.isWaitingToSend, !InvoiceBuilder.draftIsOutOfDate(job) {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "envelope.badge.fill").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Invoice #\(String(format: "%04d", invoice.number)) is in Gmail drafts").font(.title3.bold())
                        Text("It has not been sent yet.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        } else if let invoice = job.latestInvoice, !invoice.isWaitingToSend, !invoice.isSent, job.status != .draft,
                  draftMessage == nil, !updatingDraft {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Invoice #\(String(format: "%04d", invoice.number)) was not sent").font(.title3.bold())
                        Text("Its Gmail draft was deleted before it was sent. Tap Put invoice in Gmail to make it again.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }

        if InvoiceBuilder.draftIsOutOfDate(job) || draftMessage != nil || updatingDraft {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if updatingDraft {
                        Text(job.media.contains(where: { $0.isVideo && $0.driveLink.isEmpty })
                             ? "Putting the invoice in Gmail. The videos go on Google Drive first, which can take a few minutes. Keep the app open."
                             : "Putting the invoice in Gmail…")
                            .font(.subheadline)
                    } else if InvoiceBuilder.draftIsOutOfDate(job) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "envelope.badge").foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Invoice needs updating").font(.headline)
                                Text("You've changed this job since the invoice was saved to Gmail. Tap Update invoice in Gmail.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let draftMessage {
                        Text(draftMessage).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }

    }

    @ViewBuilder
    fileprivate var failedRecordingsSection: some View {
        // What he said isn't shown (it goes to Gmail in the job record draft); only recordings
        // that couldn't be written up appear, so he can try again.
        let failed = job.sortedRecordings.filter { $0.state == .failed }
        if !failed.isEmpty {
            Section("Couldn't write these up") {
                ForEach(failed) { recording in
                    RecordingRow(
                        recording: recording,
                        onRetry: { Task { await processor.process(recording) } },
                        onSayAgain: { sayingAgain = recording }
                    )
                }
            }
        }
    }

    /// The invoice button: finds the client's email if it's missing, then drafts.
    fileprivate func startDraft() async {
        draftMessage = nil
        if let client = job.client, !client.name.isEmpty, client.email.isEmpty {
            updatingDraft = true
            let outcome = await processor.findEmail(for: client, address: job.address)
            updatingDraft = false
            if case .choices(let people) = outcome {
                emailChoices = EmailChoices(people: people)
                return
            }
        }
        checkThenDraft()
    }

    /// Drafts right away, or first asks if something's missing (it can still go to drafts).
    /// One of the real addresses Apple Maps found, picked by hand.
    fileprivate func useAddress(_ address: String) {
        job.address = AddressConfirming.keepingUnit(of: job.address, in: address)
        job.addressNeedsCheck = false
        job.addressChoices = []
        processor.resolveProperty(for: job)
        try? context.save()
    }

    fileprivate func checkThenDraft() {
        let warnings = InvoiceBuilder.warnings(for: job)
        if warnings.isEmpty {
            Task { await updateDraft() }
        } else {
            draftWarnings = warnings
        }
    }

    /// Under the monthly invoice button: its number once made, otherwise the day it will be.
    fileprivate var monthlyInvoiceNote: String {
        if let invoice = job.monthlyInvoice, invoice.number > 0 {
            return "Invoice #\(String(format: "%04d", invoice.number))"
        }
        return "Made on \(MonthlyBilling.billingDay(monthlyMonth).formatted(.dateTime.month(.wide).day()))"
    }

    /// The month whose invoice this job's work goes on.
    fileprivate var monthlyMonth: Date {
        if let month = job.monthlyInvoice?.month { return month }
        guard let property = job.property else { return MonthlyBilling.monthStart(job.jobDate) }
        // Late work from a month that's already billed goes on the next unbilled month.
        var month = MonthlyBilling.monthStart(job.jobDate)
        while let invoice = property.invoice(for: month), !invoice.gmailDraftID.isEmpty || invoice.skipped {
            month = MonthlyBilling.monthEnd(month)
        }
        return month
    }

    fileprivate func updateDraft() async {
        updatingDraft = true
        defer { updatingDraft = false }
        do {
            // Drop notes the job has settled since (e.g. a price typed in), before the job record is made.
            await processor.refreshNotes(of: job)
            draftMessage = try await InvoiceBuilder.saveToGmail(job: job, gmail: gmail, context: context)
        } catch {
            draftMessage = error.localizedDescription
        }
    }
}

/// One line item. Tap the arrow to open its details (the "drop-down"); tap the text to edit.
struct LineItemRow: View {
    let item: LineItem
    /// Tapping the item asks whether to say it again.
    let onTap: () -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if !item.details.isEmpty { Text(item.details) }
                Text("Quantity: \(formatQuantity(item.quantity))")
                Text("Price each: \(item.unitPriceCents.map { Money.format(cents: $0) } ?? "not set")")
            }
            .font(.body)
            .padding(.vertical, 4)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.itemDescription.isEmpty ? "New item" : item.itemDescription)
                        .font(.title3)
                    if !item.unitLabel.isEmpty {
                        Text(PropertyCatalog.heading(for: item.unitLabel))
                            .font(.subheadline.bold())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.unitPriceCents == nil {
                    Text("Price?")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.orange, in: Capsule())
                } else {
                    Text(Money.format(cents: item.totalCents)).font(.title3.bold()).monospacedDigit()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
        }
    }

    private func formatQuantity(_ q: Double) -> String {
        q == q.rounded() ? String(Int(q)) : String(format: "%.2f", q)
    }
}

/// People who might get the invoice, found in contacts and Gmail.
struct EmailChoices: Identifiable {
    let id = UUID()
    let people: [EmailSuggestion]
}

/// Several people could get a client's invoice (like Veronica and Earle at Crown Management).
/// Dad ticks one or more; they're saved on the client, so he's only asked once.
struct EmailChoiceSheet: View {
    let clientName: String
    let people: [EmailSuggestion]
    let onDone: ([String]) -> Void
    @State private var picked: [String] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(people) { person in
                        Button {
                            if let index = picked.firstIndex(of: person.email) {
                                picked.remove(at: index)
                            } else {
                                picked.append(person.email)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name.isEmpty ? person.email : person.name).font(.title3.bold())
                                    if !person.name.isEmpty { Text(person.email).font(.body) }
                                }
                                Spacer()
                                Image(systemName: picked.contains(person.email) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(.tint)
                            }
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Who gets the invoice for \(clientName)? Tap everyone who should get it.")
                        .font(.title3)
                        .textCase(nil)
                } footer: {
                    Text("None of these? Tap Skip. The email can be added later under ⋯ → Edit client details.")
                        .font(.body)
                }
            }
            .navigationTitle("Who gets it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { onDone([]) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone(picked) }
                        .font(.title3.bold())
                        .disabled(picked.isEmpty)
                }
            }
        }
    }
}

struct RecordingRow: View {
    let recording: Recording
    let onRetry: () -> Void
    let onSayAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(recording.recordedAt, format: .dateTime.hour().minute())
                Text("· \(Int(recording.duration.rounded())) sec").foregroundStyle(.secondary)
                Spacer()
                switch recording.state {
                case .transcribing, .extracting: ProgressView()
                case .failed:
                    Button("Try again", action: onRetry).buttonStyle(.bordered)
                default: EmptyView()
                }
            }
            if !recording.transcript.isEmpty {
                Text(recording.transcript).foregroundStyle(.secondary)
            }
            if recording.state == .failed, !recording.lastError.isEmpty {
                Text(recording.lastError).font(.footnote).foregroundStyle(.orange)
            }
            if recording.state == .done {
                Button(action: onSayAgain) {
                    Label("Fix by talking", systemImage: "mic")
                }
                .font(.body.bold())
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
        }
    }
}
