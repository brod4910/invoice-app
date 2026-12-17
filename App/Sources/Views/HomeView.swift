import InvoiceCore
import SwiftData
import SwiftUI

/// The first screen: one big button that starts a new job.
struct HomeView: View {
    @Query(sort: \Job.createdAt, order: .reverse) private var jobs: [Job]
    @Query private var properties: [ClientProperty]
    @Environment(GmailClient.self) private var gmail
    @State private var showRecorder = false
    @State private var navigator = Navigator()
    @State private var permissionMessage: String?
    @State private var deletingJob: Job?
    @Environment(\.modelContext) private var context
    @Environment(JobProcessor.self) private var processor
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $navigator.path) {
            // A List (not a ScrollView) so the recent-job cards can be swiped to delete.
            List {
                Group {
                    RecordButton { Task { await startRecording() } }
                        .buttonStyle(.plain)
                        .padding(.top, 8)

                    let due = MonthlyInvoiceBuilder.due(properties)
                    if !due.isEmpty {
                        MonthlyDueCard(due: due)
                    }

                    // Work requests found in Dad's email, to start a job from with one tap.
                    EmailLeadsSection { job in navigator.path = [.job(job)] }

                    if let permissionMessage {
                        Text(permissionMessage)
                            .font(.title3)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    // Jobs whose invoice was sent are done; they're under Sent invoices.
                    let open = jobs.filter { !InvoiceBuilder.isFinished($0) }
                    if !open.isEmpty {
                        Text("Recent jobs").font(.title2.bold())
                            .padding(.top, 16)
                        ForEach(open.prefix(3)) { job in
                            JobCardLink(job: job)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button { deletingJob = job } label: { Label("Delete", systemImage: "trash") }
                                        .tint(.red)
                                }
                        }
                        Button { navigator.open(.allJobs) } label: {
                            Label("All open jobs", systemImage: "list.bullet").actionLabel()
                        }
                        .buttonStyle(.glass)
                        .padding(.top, 4)
                    }
                    Button { navigator.open(.sentInvoices) } label: {
                        Label("Sent invoices", systemImage: "checkmark.circle").actionLabel()
                    }
                    .buttonStyle(.glass)
                    .padding(.top, open.isEmpty ? 16 : 0)
                    Color.clear.frame(height: 24)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            }
            .listStyle(.plain)
            // Pull down to look for new jobs in email right away.
            .refreshable { await checkInbox(force: true) }
            .task { await checkInbox() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await checkInbox() } }
            }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .sheet(item: $deletingJob) { job in
                DeleteConfirmView.forJob(job)
            }
            .navigationTitle("Jobs")
            .routeDestinations()
            // Simulator only: type what Dad would say, since the Mac's mic can't be used there.
            .simulatorTyping(job: nil) { job in navigator.path = [.job(job)] }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { navigator.open(.settings) } label: {
                        Image(systemName: "gearshape").accessibilityLabel("Settings")
                    }
                }
            }
            .fullScreenCover(isPresented: $showRecorder) {
                RecordingView(existingJob: nil) { job in
                    showRecorder = false
                    if let job, !job.isGone { navigator.path = [.job(job)] }
                }
            }
        }
        .environment(navigator)
    }

    /// Makes jobs from anything shared with the Share button (opening it if there's just one),
    /// then looks for new work requests in email.
    private func checkInbox(force: Bool = false) async {
        let made = SharedImports.importPending(processor: processor, context: context)
        if made.count == 1, let job = made.first, !showRecorder { navigator.path = [.job(job)] }
        await EmailJobs.shared.scan(context: context, processor: processor, force: force)
        await SentTracker.refresh(context: context, gmail: gmail, force: force)
    }

    private func startRecording() async {
        guard await AudioRecorder.requestPermission() else {
            permissionMessage = "Please allow the microphone in Settings so the app can hear you."
            return
        }
        _ = await Transcriber.requestPermission()
        permissionMessage = nil
        showRecorder = true
    }
}

struct RecordButton: View {
    var title = "Record a job"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .frame(width: 80, height: 80)
                    .background(.white.opacity(0.18), in: Circle())
                Text(title).font(.largeTitle.bold())
                Text("Tap, then talk through the job")
                    .font(.body)
                    .opacity(0.85)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 16)
            // Red is kept for recording only, as everywhere on iPhone.
            .background(
                LinearGradient(colors: [Color(red: 0.95, green: 0.30, blue: 0.28), Color(red: 0.82, green: 0.16, blue: 0.20)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 32, style: .continuous)
            )
            .shadow(color: Color.red.opacity(0.25), radius: 16, y: 8)
        }
        .accessibilityHint("Starts recording. Talk through the job, then tap Stop.")
    }
}

/// A job card that opens the job, without the list's arrow beside it.
struct JobCardLink: View {
    let job: Job
    @Environment(Navigator.self) private var navigator: Navigator?

    var body: some View {
        Button { navigator?.open(.job(job)) } label: { JobCard(job: job) }
            .buttonStyle(.plain)
    }
}

struct JobCard: View {
    let job: Job
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Name and total side by side; stacked at large text so neither gets squeezed.
            if size.isAccessibilitySize {
                name
                total
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    name
                    Spacer(minLength: 0)
                    total
                }
            }
            if !job.displayAddress.isEmpty {
                Text(job.displayAddress).foregroundStyle(.secondary).lineLimit(2)
            }
            Text(job.jobDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .font(.subheadline)
                .foregroundStyle(.secondary)
            StatusBadge(job: job).padding(.top, 2)
        }
        .card()
    }

    private var name: some View {
        Text(job.displayTitle).font(.title3.bold()).lineLimit(2)
    }

    private var total: some View {
        Text(Money.format(cents: job.totalCents) + (job.hasMissingPrices ? " so far" : ""))
            .font(.title3.bold())
            .monospacedDigit()
    }
}

/// Where a job stands, as a small tinted pill.
struct StatusBadge: View {
    let job: Job

    var body: some View {
        let (text, icon, color) = info
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var info: (String, String, Color) {
        if job.recordings.isEmpty && job.items.isEmpty {
            return ("Nothing was heard", "ear.trianglebadge.exclamationmark", .secondary)
        } else if job.isProcessing {
            return ("Working on it…", "hourglass", .secondary)
        } else if job.recordings.contains(where: { $0.state == .failed }) {
            return ("Tap to fix", "exclamationmark.triangle.fill", .orange)
        }
        if job.hasMissingPrices { return ("Missing a price", "exclamationmark.circle.fill", .orange) }
        if job.needsAddressCheck { return ("Check address", "mappin.circle.fill", .orange) }
        // Whether the invoice was actually sent, as Gmail shows it.
        if let invoice = job.latestInvoice {
            if invoice.isSent {
                return InvoiceBuilder.changedSinceSent(job)
                    ? ("\(SentLabel.text(invoice.sentAt)). Changed since", "exclamationmark.circle.fill", Color.orange)
                    : (SentLabel.text(invoice.sentAt), "checkmark.circle.fill", Color.green)
            }
            if invoice.isWaitingToSend {
                return InvoiceBuilder.draftIsOutOfDate(job)
                    ? ("Invoice needs updating", "envelope.badge", Color.orange)
                    : ("In Gmail drafts · Not sent", "envelope.fill", Color.blue)
            }
            if job.status != .draft { return ("Not sent", "envelope.open", Color.orange) }
        }
        if let monthly = job.monthlyInvoice {
            if monthly.sent { return (SentLabel.text(monthly.sentAt), "checkmark.circle.fill", Color.green) }
            if monthly.isWaitingToSend { return ("In Gmail drafts · Not sent", "envelope.fill", Color.blue) }
        }
        switch job.status {
        case .draft: return (job.status.label, "pencil", .orange)
        case .ready: return ("Ready to review", "doc.text", .blue)
        case .invoiced: return (job.status.label, "envelope.fill", .green)
        }
    }
}
