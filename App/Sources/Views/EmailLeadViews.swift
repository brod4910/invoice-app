import InvoiceCore
import SwiftData
import SwiftUI

extension EmailLead {
    /// Who the email is from, as Dad would say it. Mail he forwarded to himself shows the client.
    var fromLabel: String {
        let own = UserDefaults.standard.string(forKey: "gmail.signedInEmail")?.lowercased()
        if fromEmail == own, let client = clientName, !client.isEmpty { return client }
        return senderShortName
    }

    var photoCount: Int { attachments.filter(\.isPhoto).count }

    /// What the work is, in a few words; the subject if Claude gave none.
    var headline: String {
        if let summary, !summary.isEmpty { return summary }
        return subject.isEmpty ? "Work request" : subject
    }
}

/// One work request on the home screen's "New jobs from email" list.
struct EmailLeadCard: View {
    let lead: EmailLead
    var busy = false
    let onStart: () -> Void
    let onNotAJob: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(lead.headline).font(.title3.bold())
            } icon: {
                Image(systemName: "envelope.fill").foregroundStyle(Color.accentColor)
            }
            if let address = lead.jobAddress, !address.isEmpty {
                Label(address, systemImage: "mappin.and.ellipse")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text("From \(lead.fromLabel)")
                Text("·")
                Text(lead.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                if lead.photoCount > 0 {
                    Text("·")
                    Label("\(lead.photoCount)", systemImage: "photo")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            ActionButton(title: "Start this job", systemImage: "plus.circle.fill", busy: busy, action: onStart)
                .disabled(busy)
                .padding(.top, 4)
            Button("Not a job", action: onNotAJob)
                .font(.body.weight(.semibold))
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity)
        }
        .card()
    }
}

/// The home screen's list of work requests found in email.
struct EmailLeadsSection: View {
    let onStarted: (Job) -> Void
    @Environment(JobProcessor.self) private var processor
    @Environment(\.modelContext) private var context
    @Query(sort: \Job.createdAt, order: .reverse) private var jobs: [Job]
    @State private var expanded = false
    @State private var matchingLead: EmailLead?
    @State private var starting: String?
    @State private var askingAbout: EmailLead?
    private var emailJobs = EmailJobs.shared

    init(onStarted: @escaping (Job) -> Void) {
        self.onStarted = onStarted
    }

    var body: some View {
        if !emailJobs.leads.isEmpty {
            let groups = emailJobs.state.conversations
            Button { withAnimation { expanded.toggle() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: "envelope.fill").foregroundStyle(Color.accentColor)
                    Text("New jobs from email").font(.headline)
                    Spacer()
                    Text("\(groups.count)").font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 3).background(Color.accentColor, in: Capsule())
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }.card()
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            ForEach(expanded ? groups : []) { group in
                if group.others.isEmpty {
                    card(group.newest)
                } else {
                    DisclosureGroup {
                        card(group.newest)
                        ForEach(group.others) { card($0) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(group.newest.headline).font(.title3.bold())
                            Text("\(group.others.count + 1) related emails · Tap to review")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .confirmationDialog("Is this for an open job?",
                                isPresented: Binding(get: { matchingLead != nil }, set: { if !$0 { matchingLead = nil } }),
                                titleVisibility: .visible, presenting: matchingLead) { lead in
                ForEach(matches(lead)) { job in
                    Button("Add to \(job.displayTitle) · \(job.displayAddress) · \(job.jobDate.formatted(date: .abbreviated, time: .omitted))") {
                        start(lead, existing: job)
                    }
                }
                Button("Start a separate job") { start(lead) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Not a job?",
                isPresented: Binding(get: { askingAbout != nil }, set: { if !$0 { askingAbout = nil } }),
                titleVisibility: .visible,
                presenting: askingAbout
            ) { lead in
                Button("Remove this email") { emailJobs.dismiss(lead) }
                Button("Never show email from \(lead.fromLabel)", role: .destructive) { emailJobs.mute(lead) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func matches(_ lead: EmailLead) -> [Job] {
        jobs.filter { job in
            !InvoiceBuilder.isFinished(job) && job.status != .invoiced && !lead.declinedForJobs.contains(job.id)
                && lead.fits(address: job.displayAddress, propertyID: job.property?.id)
        }
    }

    private func card(_ lead: EmailLead) -> some View {
        EmailLeadCard(lead: lead, busy: starting == lead.id,
                      onStart: {
                          if matches(lead).isEmpty { start(lead) } else { matchingLead = lead }
                      },
                      onNotAJob: { askingAbout = lead })
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button { emailJobs.dismiss(lead) } label: { Label("Not a job", systemImage: "xmark") }
                    .tint(.gray)
            }
    }

    private func start(_ lead: EmailLead, existing: Job? = nil) {
        guard starting == nil else { return }
        starting = lead.id
        Task {
            let job: Job
            if let existing {
                job = existing
                await emailJobs.use(lead, on: job, processor: processor, context: context)
            } else {
                job = await emailJobs.startJob(from: lead, processor: processor, context: context)
            }
            starting = nil
            onStarted(job)
        }
    }
}

/// On a job's screen: "Found an email from Ryan about 123 Oak St. Use it?"
struct FoundEmailBanner: View {
    let job: Job
    @Environment(JobProcessor.self) private var processor
    @Environment(\.modelContext) private var context
    @State private var using = false
    private var emailJobs = EmailJobs.shared

    init(job: Job) {
        self.job = job
    }

    var body: some View {
        if let lead = emailJobs.lead(for: job) {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(question(lead)).font(.title3.bold())
                } icon: {
                    Image(systemName: "envelope.badge.fill").foregroundStyle(Color.accentColor)
                }
                Text(lead.headline)
                    .font(.body)
                    .foregroundStyle(.secondary)
                if lead.photoCount > 0 {
                    Label(lead.photoCount == 1 ? "1 photo" : "\(lead.photoCount) photos", systemImage: "photo")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                AdaptiveStack {
                    ActionButton(title: "Yes, use it", systemImage: "checkmark", kind: .primary, busy: using) {
                        using = true
                        Task {
                            await emailJobs.use(lead, on: job, processor: processor, context: context)
                            using = false
                        }
                    }
                    .disabled(using)
                    ActionButton(title: "No", systemImage: "xmark") { emailJobs.decline(lead, for: job) }
                        .disabled(using)
                }
            }
            .card()
        }
    }

    private func question(_ lead: EmailLead) -> String {
        let place = lead.jobAddress.flatMap { $0.isEmpty ? nil : $0 } ?? "this job"
        return "Found an email from \(lead.fromLabel) about \(place). Use it?"
    }
}
