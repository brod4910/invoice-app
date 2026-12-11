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
                Section("Samples") {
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

    private func submit() {
        let made = processor.addTyped(text, to: job)
        dismiss()
        if job == nil { onNewJob(made) }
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
