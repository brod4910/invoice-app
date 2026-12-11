import InvoiceCore
import SwiftData
import SwiftUI

struct JobsListView: View {
    @Query(sort: \Job.jobDate, order: .reverse) private var jobs: [Job]
    @Environment(\.modelContext) private var context
    @State private var deletingJob: Job?

    /// Jobs whose invoice was sent are under Sent invoices instead.
    private var openJobs: [Job] { jobs.filter { !InvoiceBuilder.isFinished($0) } }

    var body: some View {
        List {
            ForEach(openJobs) { job in
                JobCardLink(job: job)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button { deletingJob = job } label: { Label("Delete", systemImage: "trash") }
                            .tint(.red)
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Open jobs")
        .overlay {
            if openJobs.isEmpty {
                ContentUnavailableView(jobs.isEmpty ? "No jobs yet" : "No open jobs", systemImage: "mic", description: Text("Tap Record a job on the first screen."))
            }
        }
        .sheet(item: $deletingJob) { job in
            DeleteConfirmView.forJob(job) {
                context.delete(job)
                try? context.save()
            }
        }
    }
}
