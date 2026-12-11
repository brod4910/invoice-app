import SwiftData
import SwiftUI

// Testing in the iOS Simulator, where the Mac's microphone can't be used: a keyboard button
// (top right on the Jobs screen and on a job) opens a box to type what Dad would have said,
// or pick a sample. The text goes through the same clean-up and Claude write-up as a real
// recording. Everything here is compiled only for the Simulator, so it never exists on a
// real iPhone, in any build (Xcode, TestFlight or App Store).

extension View {
    /// Adds the Simulator's "type a recording" button. Does nothing on a real iPhone.
    /// `job` is nil on the Jobs screen (typing makes a new job); `onNewJob` opens that job.
    func simulatorTyping(job: Job?, onNewJob: @escaping (Job) -> Void = { _ in }) -> some View {
        #if targetEnvironment(simulator)
        modifier(SimulatorTypingModifier(job: job, onNewJob: onNewJob))
        #else
        self
        #endif
    }
}

#if targetEnvironment(simulator)
private struct SimulatorTypingModifier: ViewModifier {
    let job: Job?
    let onNewJob: (Job) -> Void
    @State private var showing = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showing = true } label: {
                        Image(systemName: "keyboard").accessibilityLabel("Type a recording (Simulator)")
                    }
                }
            }
            .sheet(isPresented: $showing) {
                SimulatorTypingSheet(job: job, onNewJob: onNewJob)
            }
    }
}

private struct SimulatorTypingSheet: View {
    let job: Job?
    let onNewJob: (Job) -> Void
    @Environment(JobProcessor.self) private var processor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 200)
                } header: {
                    Text(job == nil ? "What Dad says (makes a new job)" : "What Dad says (added to this job)")
                } footer: {
                    Text("Simulator only. Treated like a spoken recording: filler words are cleaned, then Claude writes up the items.")
                }
                if job == nil {
                    Section {
                        Button("Add a finished job, ready for Gmail") {
                            finish(SimulatorFinishedJobs.ready(in: context))
                        }
                        Button("Add a job whose invoice was sent") {
                            finish(SimulatorFinishedJobs.sent(in: context))
                        }
                        Button("Address found on the map") {
                            finish(SimulatorAddressJobs.make(.found, in: context))
                        }
                        Button("Address that could be several places") {
                            finish(SimulatorAddressJobs.make(.several, in: context))
                        }
                        Button("Address not found on the map") {
                            finish(SimulatorAddressJobs.make(.notFound, in: context))
                        }
                    } header: {
                        Text("Finished sample jobs")
                    } footer: {
                        Text("Filled in straight away (client, place, priced items, words and notes), without Claude or Apple Maps. The address ones show what a job looks like after the map check.")
                    }
                }
                Section("Samples to type") {
                    ForEach(SimulatorSamples.all, id: \.title) { sample in
                        Button(sample.title) { text = sample.text }
                    }
                }
            }
            .navigationTitle("Type a recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(job == nil ? "Make job" : "Add") { submit() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func finish(_ made: Job) {
        dismiss()
        onNewJob(made)
    }

    private func submit() {
        let made = processor.addTyped(text, to: job)
        dismiss()
        if job == nil { onNewJob(made) }
    }
}

/// Complete made-up jobs, put straight into the app to see what a finished job looks like.
/// Client and place are made up; the email is example.com so a draft goes nowhere real.
@MainActor
private enum SimulatorFinishedJobs {
    static let transcript = """
    OK so this is for Ocean View Apartments, 320 Wilshire Boulevard, apartment 4B. So I go there \
    today and the kitchen faucet it was leaking bad, so I change the faucet, the Moen one, the \
    cartridge also, that one is one hundred eighty five dollars. Then the bathroom, the toilet, I \
    change the flapper and the fill valve, sixty five. And also I check the smoke detector in the \
    hallway, I put new battery, that's fifteen. And the closet door in the bedroom was off the \
    track, I fix it, put new rollers, seventy five. Yeah, that's it.
    """

    static func ready(in context: ModelContext) -> Job {
        make(in: context, daysAgo: 0)
    }

    static func sent(in context: ModelContext) -> Job {
        let job = make(in: context, daysAgo: 6)
        let invoice = Invoice(number: 900, sentTo: job.client?.email ?? "", gmailDraftID: "", totalCents: job.totalCents)
        context.insert(invoice)
        invoice.job = job
        invoice.fingerprint = InvoiceBuilder.fingerprint(for: job)
        invoice.sentAt = job.jobDate.addingTimeInterval(86_400)
        job.status = .invoiced
        try? context.save()
        return job
    }

    private static func make(in context: ModelContext, daysAgo: Double) -> Job {
        let client = sampleClient(in: context)
        let property = client.properties.first ?? {
            let place = ClientProperty(address: "320 Wilshire Blvd, Santa Monica, CA", name: "Ocean View Apartments")
            place.unitNames = ["4A", "4B", "4C"]
            context.insert(place)
            place.client = client
            return place
        }()

        let job = Job(jobDate: Date().addingTimeInterval(-daysAgo * 86_400))
        context.insert(job)
        job.client = client
        job.property = property
        job.title = "Kitchen faucet and bathroom repairs"
        job.status = .ready

        let recording = Recording(fileName: "sample-\(UUID().uuidString).m4a", duration: 48)
        recording.recordedAt = job.jobDate
        recording.transcript = transcript
        recording.state = .done
        recording.notes = "Heard \"wheelchair Boulevard\"; taken as 320 Wilshire Boulevard."
        context.insert(recording)
        recording.job = job
        job.notes = recording.notes

        let items: [(String, String, Int?)] = [
            ("Replaced leaking kitchen faucet", "Moen faucet and new cartridge", 18_500),
            ("Replaced toilet flapper and fill valve", "Bathroom toilet", 6_500),
            ("Replaced smoke detector battery", "Hallway", 1_500),
            ("Fixed bedroom closet door", "Door was off the track; put in new rollers", 7_500),
        ]
        for (index, (text, details, cents)) in items.enumerated() {
            let line = LineItem(description: text, details: details, unitPriceCents: cents, sortIndex: index,
                                sourceRecordingID: recording.id)
            line.unitLabel = "4B"
            context.insert(line)
            line.job = job
        }
        try? context.save()
        return job
    }

    /// One shared sample client, so adding several sample jobs doesn't make duplicates.
    private static func sampleClient(in context: ModelContext) -> Client {
        let name = "Ocean View Apartments (sample)"
        let existing = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.name == name }))) ?? []
        if let client = existing.first { return client }
        let client = Client(name: name, email: "manager@example.com", phone: "(310) 555-0142")
        context.insert(client)
        return client
    }
}

/// A new customer at an address that isn't in the client list, as it looks after the Apple Maps
/// check: found (full address filled in), several places (orange "Which address is it?"), or
/// not found (orange "Address not found on the map").
@MainActor
private enum SimulatorAddressJobs {
    enum Kind { case found, several, notFound }

    static func make(_ kind: Kind, in context: ModelContext) -> Job {
        let said: String, heard: String, address: String, choices: [String], note: String
        switch kind {
        case .found:
            said = "4521 sepulvida boulevard in Culver City"
            heard = "4521 Sepulveda Blvd, Culver City, CA"
            address = "4521 Sepulveda Blvd, Culver City, CA 90230"
            choices = []
            note = "Heard \"sepulvida\", read as Sepulveda. Address \"\(heard)\" found on Apple Maps as \(address)."
        case .several:
            said = "1200 main street"
            heard = "1200 Main St"
            address = heard
            choices = ["1200 Main St, Santa Monica, CA 90401", "1200 S Main St, Los Angeles, CA 90015",
                       "1200 Main St, El Segundo, CA 90245"]
            note = "Address \"\(heard)\" could be more than one place on Apple Maps: \(choices.joined(separator: "; ")). Check which one."
        case .notFound:
            said = "88 cherry wood lane"
            heard = "88 Cherrywood Ln"
            address = heard
            choices = []
            note = "Address \"\(heard)\" wasn't found on Apple Maps. Check it against the recording."
        }

        let name = "Mrs. Gonzalez (sample)"
        let client = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.name == name })))?.first ?? {
            let made = Client(name: name, email: "gonzalez@example.com")
            context.insert(made)
            return made
        }()

        let job = Job()
        context.insert(job)
        job.client = client
        job.title = "Garbage disposal"
        job.address = address
        job.addressNeedsCheck = kind != .found
        job.addressChoices = choices
        job.status = .draft

        let recording = Recording(fileName: "sample-\(UUID().uuidString).m4a", duration: 20)
        recording.transcript = "OK this is a new lady, Mrs. Gonzalez, on \(said). I change the garbage disposal " +
            "under the kitchen sink, two hundred fifty dollars."
        recording.state = .done
        recording.notes = note
        context.insert(recording)
        recording.job = job
        job.notes = note

        let line = LineItem(description: "Replaced the garbage disposal under the kitchen sink.", details: "",
                            unitPriceCents: 25_000, sortIndex: 0, sourceRecordingID: recording.id)
        context.insert(line)
        line.job = job
        try? context.save()
        return job
    }
}

/// Made-up jobs said the way Dad talks: fillers, restarts, a misheard street, an item with no price.
private enum SimulatorSamples {
    struct Sample { let title: String; let text: String }

    static let all: [Sample] = [
        Sample(
            title: "Full job, misheard address, one item with no price",
            text: """
            OK so um this is for uh Ocean View Apartments, the one on uh 320 wheelchair Boulevard, \
            apartment 4B. So I go there today and um the kitchen faucet it was leaking, leaking bad, \
            so I change the faucet, the Moen one, the cartridge also, that one is one hundred eighty \
            five dollars. Then uh the bathroom, the toilet, I change the flapper and the uh the fill \
            valve, sixty five. And also I, you know, I check the smoke detector in the hallway, I put \
            new battery. Um yeah, that's it I think.
            """
        ),
        Sample(
            title: "New customer, misheard street not in the list",
            text: """
            Uh OK this is a new lady, um, Mrs. Gonzalez, she is on forty five twenty one uh sepulvida \
            boulevard in uh Culver City. I change the garbage disposal, the one under the kitchen sink, \
            two hundred fifty dollars.
            """
        ),
        Sample(
            title: "New customer, address with no city (several places)",
            text: """
            This one is uh Mister Kim, new customer, twelve hundred main street. Um I fix the, the \
            fence in the back, the post was falling, I put new post and concrete, three hundred.
            """
        ),
        Sample(
            title: "Short job, client name only",
            text: """
            Uh this is for Mister Patterson, uh, the house. I fix the gate, the side gate, the hinge \
            was broken so I put new hinges and um adjust the latch. Ninety dollars for that.
            """
        ),
        Sample(
            title: "Add-on: forgot something",
            text: """
            Oh and um I forgot, I also paint the, the door frame in the bedroom, the one that was \
            scratched, uh, that's one twenty. One hundred twenty.
            """
        ),
        Sample(
            title: "Correction of an earlier item",
            text: """
            No no, the faucet, I said wrong, it's two hundred, not one eighty five. Two hundred \
            for the faucet.
            """
        ),
    ]
}
#endif
