import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The "Invoices" choice in the Share sheet. Saves the shared text and photos for the app,
/// which makes a job from them the next time it opens. Nothing is sent anywhere from here.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        Task { await model.save(items) }
    }
}

@MainActor
@Observable
final class ShareModel {
    enum State: Equatable {
        case saving
        case saved(photos: Int, hasText: Bool)
        case failed
    }

    var state: State = .saving

    func save(_ items: [NSExtensionItem]) async {
        do {
            let share = try SharedInbox.newShareFolder()
            var texts: [String] = []
            var photoCount = 0
            for item in items {
                if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    texts.append(text)
                }
                for provider in item.attachments ?? [] {
                    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        let file = share.appendingPathComponent("photo-\(photoCount + 1)")
                        if await Self.saveImage(provider, to: file) { photoCount += 1 }
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                              let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                              !url.isFileURL {
                        texts.append(url.absoluteString)
                    } else if let text = await Self.loadText(provider) {
                        texts.append(text)
                    }
                }
            }
            // The share sheet often repeats the same text as both the message and an attachment.
            var unique: [String] = []
            for text in texts where !unique.contains(text) { unique.append(text) }
            let text = unique.joined(separator: "\n\n")
            guard !text.isEmpty || photoCount > 0 else {
                try? FileManager.default.removeItem(at: share)
                state = .failed
                return
            }
            try Data(text.utf8).write(to: share.appendingPathComponent(SharedInbox.textFile))
            try SharedInbox.markDone(share)
            state = .saved(photos: photoCount, hasText: !text.isEmpty)
        } catch {
            state = .failed
        }
    }

    /// Writes the photo straight to disk, so many large photos don't use up the share's memory.
    private static func saveImage(_ provider: NSItemProvider, to file: URL) async -> Bool {
        guard let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) else { return false }
        if let url = loaded as? URL {
            return (try? FileManager.default.copyItem(at: url, to: file)) != nil
        }
        if let data = loaded as? Data {
            return (try? data.write(to: file)) != nil
        }
        if let image = loaded as? UIImage, let data = image.jpegData(compressionQuality: 0.8) {
            return (try? data.write(to: file)) != nil
        }
        return false
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        let type = UTType.plainText.identifier
        guard provider.hasItemConformingToTypeIdentifier(type),
              let loaded = try? await provider.loadItem(forTypeIdentifier: type) else { return nil }
        var text: String?
        if let string = loaded as? String { text = string }
        else if let attributed = loaded as? NSAttributedString { text = attributed.string }
        else if let data = loaded as? Data { text = String(data: data, encoding: .utf8) }
        else if let url = loaded as? URL, url.isFileURL { text = try? String(contentsOf: url, encoding: .utf8) }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Big and plain: what happened, and one button.
struct ShareView: View {
    let model: ShareModel
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            switch model.state {
            case .saving:
                ProgressView().controlSize(.large)
                Text("Saving…").font(.title2.bold())
            case .saved(let photos, let hasText):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.green)
                Text("Saved for a new job").font(.largeTitle.bold())
                Text(savedDetail(photos: photos, hasText: hasText))
                    .font(.title3)
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.orange)
                Text("Nothing to save").font(.largeTitle.bold())
                Text("Select the words of the message, or pick photos, then tap Share again.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onDone) {
                Text("Done")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.state == .saving)
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func savedDetail(photos: Int, hasText: Bool) -> String {
        var what: [String] = []
        if hasText { what.append("the message") }
        if photos == 1 { what.append("1 photo") } else if photos > 1 { what.append("\(photos) photos") }
        return "Open the Invoices app. It will make a job from \(what.joined(separator: " and "))."
    }
}
