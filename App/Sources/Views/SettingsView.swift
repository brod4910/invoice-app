import SwiftData
import SwiftUI

/// Set up once (by Brian). Business details appear at the top of every invoice.
struct SettingsView: View {
    @Environment(GmailClient.self) private var gmail
    @AppStorage(BusinessSettings.Key.recordEmail) private var recordEmail = ""
    @AppStorage("recorder.talkMeThrough") private var talkMeThrough = true
    @AppStorage(BusinessSettings.Key.terms) private var terms = ""
    @AppStorage(BusinessSettings.Key.tax) private var taxPercent = 0.0
    @AppStorage(BusinessSettings.Key.nextInvoice) private var nextInvoice = 1
    @State private var gmailError: String?
    @Environment(\.modelContext) private var context
    @State private var restoreSince = SettingsView.lastThursday()
    @State private var restoring = false
    @State private var restoreMessage: String?
    private var mailDirectory = MailDirectoryStore.shared
    private var emailJobs = EmailJobs.shared
    private var propertyImport = SentPropertyImport.shared
    @Environment(JobProcessor.self) private var processor

    var body: some View {
        Form {
            Section("Gmail") {
                if let account = gmail.signedInEmail {
                    LabeledContent("Signed in as", value: account)
                    if UserDefaults.standard.bool(forKey: ContactLookup.needsSignInKey) {
                        Text("Sign out and sign in again so the app can look up client emails in your contacts and mail.")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Button("Sign in to Gmail") {
                        Task {
                            do {
                                try await gmail.signIn()
                                gmailError = nil
                                UserDefaults.standard.set(false, forKey: ContactLookup.needsSignInKey)
                                await MailDirectoryStore.shared.refresh()
                            }
                            catch { gmailError = error.localizedDescription }
                        }
                    }
                    .font(.title3.bold())
                }
                if let gmailError { Text(gmailError).foregroundStyle(.red) }
                Text("The app only creates drafts. Nothing is sent until you press Send in Gmail. It uses contacts and mail to find clients, work requests and property addresses from sent invoices.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                NavigationLink {
                    ClientsPropertiesView()
                } label: {
                    Label("Clients & properties", systemImage: "building.2")
                }
                NavigationLink(value: Route.monthlyInvoices) {
                    Label("Monthly invoices", systemImage: "calendar")
                }
            } header: {
                Text("Regular clients")
            } footer: {
                Text("Properties with monthly charges get one invoice on the last day of each month, with the extra work done there added on, by unit.")
            }

            Section("Accounting") {
                NavigationLink {
                    ExportView()
                } label: {
                    Label("Export for accounting", systemImage: "tablecells")
                }
            }


            Section {
                Toggle("Talk me through new jobs", isOn: $talkMeThrough)
            } header: {
                Text("Recording")
            } footer: {
                Text("When recording a new job, the phone asks out loud for the client, then the address, then the work.")
            }

            Section {
                NavigationLink("Advanced settings") {
                    Form { advancedSettings }.navigationTitle("Advanced settings")
                }
            }
        }
        .navigationTitle("Settings")
    }

    @ViewBuilder private var advancedSettings: some View {
        Section {
            NavigationLink {
                InvoiceTrialView()
            } label: {
                Label("Invoice safety trial", systemImage: "checklist")
            }
        }
        if let account = gmail.signedInEmail {
            Section {
                if propertyImport.running {
                    ProgressView("Checked \(propertyImport.checked) messages · Added \(propertyImport.added) properties")
                } else {
                    if propertyImport.mailbox == account.lowercased(), let status = propertyImport.status {
                        Text(status)
                    }
                    Button("Check all sent invoices again") {
                        Task { await propertyImport.scan(gmail: gmail, context: context, all: true) }
                    }
                }
            } header: {
                Text("Properties from sent invoices")
            } footer: {
                Text("Gmail is checked automatically. Matching addresses are saved under existing clients. No monthly charges are added.")
            }
            Section("Gmail") {
                LabeledContent("Address book from sent mail",
                               value: mailDirectory.isRefreshing ? "Updating…" : "\(mailDirectory.peopleCount) people")
                Button("Update address book now") { Task { await mailDirectory.refresh() } }
                    .disabled(mailDirectory.isRefreshing)
                Button("Sign out", role: .destructive) {
                    gmail.signOut()
                    mailDirectory.clear()
                    emailJobs.clear()
                }
            }
        }
        if gmail.isSignedIn {
            Section {
                DatePicker("Jobs since", selection: $restoreSince, in: ...Date(), displayedComponents: .date)
                Button {
                    Task { await restoreFromGmail() }
                } label: {
                    if restoring {
                        HStack { ProgressView(); Text("Looking through your Gmail drafts…") }
                    } else {
                        Label("Bring back jobs from Gmail", systemImage: "arrow.down.doc")
                    }
                }
                .disabled(restoring)
                if let restoreMessage { Text(restoreMessage) }
            } header: {
                Text("Bring back jobs")
            } footer: {
                Text("Rebuilds jobs from the invoice and job record drafts in Gmail: client, address, items, prices and what was said. Jobs already here are left alone. Photos and videos don't come back.")
            }
        }
        if gmail.isSignedIn {
            Section {
                Button {
                    Task { await emailJobs.scan(context: context, processor: processor, force: true) }
                } label: {
                    if emailJobs.isScanning {
                        HStack { ProgressView(); Text("Looking through your email…") }
                    } else {
                        Label("Look for jobs in email now", systemImage: "envelope.badge")
                    }
                }
                .disabled(emailJobs.isScanning)
                if !emailJobs.mutedSenders.isEmpty {
                    ForEach(emailJobs.mutedSenders, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    Button("Show email from these people again") { emailJobs.unmuteAll() }
                }
            } header: {
                Text("Jobs from email")
            } footer: {
                Text("Looks at the last two weeks of inbox mail from clients and people you've emailed, and shows real work requests on the home screen. Mail from someone you've never emailed is skipped.\(emailJobs.mutedSenders.isEmpty ? "" : " Email from the people listed above is never shown.")")
            }
        }
        Section {
            TextField("Email for job records (optional)", text: $recordEmail)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Job records")
        } footer: {
            Text("With each invoice, a second Gmail draft lists everything said about the job, so nothing is missed. It's addressed to this email, or to no one if blank. It never goes to the client.")
        }
        Section("Invoices") {
            Stepper("Next invoice number: \(nextInvoice)", value: $nextInvoice, in: 1...999_999)
            HStack {
                Text("Sales tax %")
                TextField("0", value: $taxPercent, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
            TextField("Payment terms, e.g. Due within 30 days", text: $terms, axis: .vertical)
        }
    }

    private func restoreFromGmail() async {
        restoring = true
        defer { restoring = false }
        do {
            let outcome = try await GmailRestore.restore(since: restoreSince, ownEmail: gmail.signedInEmail, context: context)
            var parts = [outcome.restored == 1 ? "Brought back 1 job." : "Brought back \(outcome.restored) jobs."]
            if outcome.alreadyHere > 0 { parts.append("\(outcome.alreadyHere) were already here.") }
            if outcome.restored > 0 { parts.append("Next invoice number is now \(BusinessSettings.nextInvoiceNumber).") }
            restoreMessage = parts.joined(separator: " ")
            nextInvoice = BusinessSettings.nextInvoiceNumber
        } catch {
            restoreMessage = error.localizedDescription
        }
    }

    /// The most recent Thursday before today.
    private static func lastThursday() -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let back = (calendar.component(.weekday, from: today) - 5 + 7) % 7
        return calendar.date(byAdding: .day, value: -(back == 0 ? 7 : back), to: today) ?? today
    }
}
