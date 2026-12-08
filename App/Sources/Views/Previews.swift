#if DEBUG
import SwiftData
import SwiftUI

/// Sample jobs for Xcode previews only (not in the release app).
@MainActor
enum PreviewData {
    static let container: ModelContainer = MainActor.assumeIsolated {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: Client.self, Job.self, Recording.self, LineItem.self, Invoice.self,
                                            JobMedia.self, configurations: config)
        let context = container.mainContext

        let crown = Client(name: "Crown Management", email: "veronica@cmc.rent")
        crown.otherEmails = ["earle@cmc.rent"]
        let mary = Client(name: "Mary Johnson", email: "mary.johnson@gmail.com")
        context.insert(crown)
        context.insert(mary)

        @MainActor func job(_ client: Client?, _ address: String, _ title: String, daysAgo: Double,
                 _ items: [(String, Double, Int?)], status: JobStatus, invoice: Int? = nil) -> Job {
            let job = Job(jobDate: Date().addingTimeInterval(-daysAgo * 86_400))
            context.insert(job)
            job.client = client
            job.address = address
            job.title = title
            job.status = status
            for (index, (text, quantity, cents)) in items.enumerated() {
                let line = LineItem(description: text, quantity: quantity, unitPriceCents: cents, sortIndex: index)
                context.insert(line)
                line.job = job
            }
            if let invoice {
                let record = Invoice(number: invoice, sentTo: client?.email ?? "", gmailDraftID: "draft", totalCents: job.totalCents)
                context.insert(record)
                record.job = job
                record.fingerprint = InvoiceBuilder.fingerprint(for: job)
            }
            return job
        }

        _ = job(crown, "1420 Maple Ave, Unit 3", "Kitchen repaint", daysAgo: 0,
                [("Painted kitchen walls and ceiling", 1, 120_000), ("Replaced cabinet doors", 2, 8_000), ("Hauled debris", 1, nil)],
                status: .draft)
        _ = job(mary, "88 Birch Lane", "Fence repair", daysAgo: 2,
                [("Replaced fence posts", 4, 6_500), ("Labor", 1, 30_000)], status: .invoiced, invoice: 41)
        _ = job(crown, "22 Oak St", "Bathroom caulking", daysAgo: 5, [("Re-caulked tub and shower", 1, 18_000)],
                status: .invoiced, invoice: 40)
        try? context.save()
        return container
    }

    static var firstJob: Job {
        let jobs = (try? container.mainContext.fetch(FetchDescriptor<Job>(sortBy: [SortDescriptor(\.jobDate, order: .reverse)]))) ?? []
        return jobs[0]
    }
}

private struct PreviewEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        content
            .environment(JobProcessor(context: PreviewData.container.mainContext))
            .environment(GmailClient())
            .modelContainer(PreviewData.container)
    }
}

#Preview("Home") {
    HomeView().modifier(PreviewEnvironment())
}

#Preview("Job") {
    NavigationStack { JobDetailView(job: PreviewData.firstJob) }.modifier(PreviewEnvironment())
}

#Preview("Job – large text") {
    NavigationStack { JobDetailView(job: PreviewData.firstJob) }
        .modifier(PreviewEnvironment())
        .dynamicTypeSize(.accessibility2)
}

#Preview("Change client") {
    ChangeFlowView(job: PreviewData.firstJob, target: .client) {}.modifier(PreviewEnvironment())
}

#Preview("Recorder") {
    RecordingView(existingJob: nil) { _ in }.modifier(PreviewEnvironment())
}
#endif
