import InvoiceCore
import SwiftUI

/// What Dad tapped on the job screen to change.
struct ChangeRequest: Identifiable {
    enum Target {
        case client, address
        case item(LineItem)
    }

    let id = UUID()
    let target: Target
}

/// Tapping the client, the address or an item: the voice asks whether he wants to change it, a
/// screen shows what's there now with Yes / No, and Yes goes straight into the recorder that asks
/// for the new one. All in one full screen, so nothing closes and reopens in between. No (or a
/// tap by accident) changes nothing.
struct ChangeFlowView: View {
    let job: Job
    let target: ChangeRequest.Target
    let onFinish: () -> Void
    @State private var confirmed = false

    var body: some View {
        if confirmed {
            recorder
        } else {
            AskToChangeView(question: question, current: current, icon: icon, tint: tint) {
                confirmed = true
            } onNo: {
                onFinish()
            }
        }
    }

    @ViewBuilder
    private var recorder: some View {
        switch target {
        case .client, .address:
            let kind: GuidedAnswer.Kind = if case .client = target { .client } else { .address }
            // Replaces the last answer to this question, if there was one, so the old one doesn't linger.
            RecordingView(existingJob: job,
                          replacing: job.sortedRecordings.last { $0.guidedKind == kind },
                          answering: kind) { _ in onFinish() }
        case .item(let item):
            RecordingView(existingJob: job, fixingItem: item) { _ in onFinish() }
        }
    }

    private var question: (text: String, clip: String) {
        switch target {
        case .client: ("Do you want to change the client?", "ask-client")
        case .address: ("Do you want to change the address?", "ask-address")
        case .item: ("Do you want to change this item?", "ask-item")
        }
    }

    private var current: String {
        switch target {
        case .client:
            let name = job.client?.name ?? ""
            return name.isEmpty ? "No client yet" : name
        case .address:
            return job.displayAddress.isEmpty ? "No address yet" : job.displayAddress
        case .item(let item):
            let price = item.unitPriceCents.map { Money.format(cents: Money.lineTotal(quantity: item.quantity, unitPriceCents: $0)) }
            return [item.itemDescription, price ?? "No price yet"].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    private var icon: String {
        switch target {
        case .client: "person.fill"
        case .address: "mappin.and.ellipse"
        case .item: "list.bullet"
        }
    }

    private var tint: Color {
        switch target {
        case .client: BoxColor.client
        case .address: BoxColor.address
        case .item: .orange
        }
    }
}

/// "Do you want to change the client?", asked out loud and on screen, with big Yes / No buttons.
private struct AskToChangeView: View {
    let question: (text: String, clip: String)
    let current: String
    let icon: String
    let tint: Color
    let onYes: () -> Void
    let onNo: () -> Void

    @AppStorage("recorder.talkMeThrough") private var talkMeThrough = true
    @State private var prompt = VoicePrompt()

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            Image(systemName: icon)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 96, height: 96)
                .background(tint.opacity(0.14), in: Circle())
            Text(question.text)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            // What's there now, in the same color as its box on the job screen.
            Text(current)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                ActionButton(title: "Yes, change it", systemImage: "mic.fill", kind: .primary) {
                    prompt.stop()
                    onYes()
                }
                ActionButton(title: "No", systemImage: "xmark") {
                    prompt.stop()
                    onNo()
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .task {
            if talkMeThrough { await prompt.say(question.text, clip: question.clip) }
        }
        .onDisappear { prompt.stop() }
    }
}
