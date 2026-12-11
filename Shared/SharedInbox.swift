import Foundation

/// A folder both the app and its Share button can reach (an App Group). The Share button leaves
/// each share there as its own folder of text and photos; the app turns each into a job the
/// next time it opens, then removes the folder.
enum SharedInbox {
    static let textFile = "text.txt"
    /// Written last, so the app never picks up a share that is still being saved.
    static let doneFile = "done"

    struct Item {
        let folder: URL
        let text: String
        let photos: [URL]
        let sharedAt: Date
    }

    static var folder: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String, !group.isEmpty,
              let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let url = base.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A new, empty folder for one share.
    static func newShareFolder() throws -> URL {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        let url = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func markDone(_ share: URL) throws {
        try Data().write(to: share.appendingPathComponent(doneFile))
    }

    /// Finished shares, oldest first.
    static func pending() -> [Item] {
        guard let folder else { return [] }
        let fm = FileManager.default
        let shares = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return shares.compactMap { share -> Item? in
            let date = (try? share.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            guard fm.fileExists(atPath: share.appendingPathComponent(doneFile).path) else {
                // A share that never finished (the Share sheet was closed mid-save) is cleared after a day.
                if date < Date().addingTimeInterval(-24 * 3600) { try? fm.removeItem(at: share) }
                return nil
            }
            let files = (try? fm.contentsOfDirectory(at: share, includingPropertiesForKeys: nil)) ?? []
            let text = (try? String(contentsOf: share.appendingPathComponent(textFile), encoding: .utf8)) ?? ""
            let photos = files.filter { $0.lastPathComponent.hasPrefix("photo-") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return Item(folder: share, text: text, photos: photos, sharedAt: date)
        }
        .sorted { $0.sharedAt < $1.sharedAt }
    }

    static func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.folder)
    }
}
