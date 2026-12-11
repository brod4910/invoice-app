import SwiftUI
import SwiftData

@main
struct InvoiceApp: App {
    let container: ModelContainer
    @State private var processor: JobProcessor
    @State private var gmail = GmailClient()

    init() {
        let container = try! ModelContainer(
            for: Client.self, Job.self, Recording.self, LineItem.self, Invoice.self, JobMedia.self,
            ClientProperty.self, MonthlyCharge.self, MonthlyInvoice.self
        )
        self.container = container
        _processor = State(initialValue: JobProcessor(context: container.mainContext))
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(processor)
                .environment(gmail)
                .dynamicTypeSize(.large ... .accessibility3)
                .task {
                    await gmail.restore()
                    processor.removeEmptyJobs()
                    processor.mergeDuplicateClients()
                    // Dad's regular clients and monthly charges, when Brian bundled the list into this build.
                    PropertyImporter.loadBundledIfChanged(context: container.mainContext)
                    // Once: fold away the copies of places that recordings used to create.
                    processor.cleanUpPropertiesFromRecordings()
                    processor.assignPropertiesToPastJobs()
                    MediaImporter.removeOrphanedFiles(context: container.mainContext)
                    await processor.retryPending()
                    await processor.tidyOldNotes()
                    await MailDirectoryStore.shared.refreshIfNeeded()
                }
        }
        .modelContainer(container)
    }
}
