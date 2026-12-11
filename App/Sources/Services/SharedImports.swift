import Foundation
import SwiftData
import UIKit

/// Turns what Dad shared with the Share button (text of an email or message, photos) into new
/// jobs. Dad chose to share it, so it always becomes a job; the text is written up like a
/// recording and kept in the job's record, and the photos go on the job.
@MainActor
enum SharedImports {
    /// Returns the jobs made, oldest first.
    @discardableResult
    static func importPending(processor: JobProcessor, context: ModelContext) -> [Job] {
        var jobs: [Job] = []
        for item in SharedInbox.pending() {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let photos = item.photos.compactMap { UIImage(contentsOfFile: $0.path) }
            guard !text.isEmpty || !photos.isEmpty else {
                SharedInbox.remove(item)
                continue
            }
            let job = Job()
            context.insert(job)
            try? context.save()
            for photo in photos { MediaImporter.addPhoto(photo, to: job, context: context) }
            if !text.isEmpty {
                let when = item.sharedAt.formatted(date: .abbreviated, time: .shortened)
                processor.addWritten("Shared from another app, \(when):\n\n\(text)", source: "shared",
                                     date: item.sharedAt, to: job)
            }
            // Only removed once the job holds everything.
            SharedInbox.remove(item)
            jobs.append(job)
        }
        return jobs
    }
}
