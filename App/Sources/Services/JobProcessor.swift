import Foundation
import InvoiceCore
import Observation
import SwiftData

/// Runs each recording through transcription and extraction, then adds the results to its job.
/// Failures leave the recording in a retryable state; nothing Dad said is ever thrown away.
@MainActor
@Observable
final class JobProcessor {
    private let context: ModelContext
    private let gmail: GmailClient?
    private var running = Set<UUID>()
    /// Jobs whose screen is open right now; deleting one of those under the screen could crash.
    private var openJobs = Set<UUID>()

    init(context: ModelContext, gmail: GmailClient? = nil) {
        self.gmail = gmail
        self.context = context
    }

    /// Creates a new job holding this recording, and starts processing it.
    @discardableResult
    func startNewJob(fileName: String, duration: TimeInterval, answering kind: GuidedAnswer.Kind? = nil) -> Job {
        let job = Job()
        context.insert(job)
        add(fileName: fileName, duration: duration, to: job, answering: kind)
        return job
    }

    /// Adds another recording to an existing job (an accidental stop, or something forgotten).
    /// `kind` is set when the clip answers the recorder's "Who is the client?" or "What's the address?".
    /// `replacing` is set for "Fix by talking": the new clip takes the place of that recording.
    /// `fixingItem` is set when saying one item again: only that item changes.
    func add(fileName: String, duration: TimeInterval, to job: Job, answering kind: GuidedAnswer.Kind? = nil,
             replacing old: Recording? = nil, fixingItem itemID: UUID? = nil, correctsAddress: Bool = false) {
        let recording = Recording(fileName: fileName, duration: duration)
        recording.guidedKindRaw = correctsAddress ? "addressCorrection" : ((old?.guidedKind ?? kind)?.rawValue ?? "")
        recording.replacesRecordingID = old?.id
        recording.fixesItemID = old?.fixesItemID ?? itemID
        context.insert(recording)
        recording.job = job
        if job.status == .invoiced { job.status = .draft }
        try? context.save()
        Task { await process(recording) }
    }

    /// Adds written text to a job: an email Dad chose to use, or something he shared into the
    /// app. It is kept like a recording's transcript (so it goes in the job record) and written
    /// up into items the same way. `source` is the Gmail id, or "shared".
    func addWritten(_ text: String, source: String, date: Date, to job: Job) {
        let recording = Recording(fileName: "written-\(UUID().uuidString).txt", duration: 0)
        recording.transcript = text
        recording.sourceEmailID = source
        recording.recordedAt = date
        context.insert(recording)
        recording.job = job
        if job.status == .invoiced { job.status = .draft }
        try? context.save()
        Task { await process(recording) }
    }

    #if targetEnvironment(simulator)
    /// Simulator only (the Mac's microphone can't be used there): typed text stands in for what
    /// was heard. It is handled exactly like a spoken recording (filler words cleaned, then
    /// written up by Claude through the proxy), not like an email. Never built for a real iPhone.
    @discardableResult
    func addTyped(_ text: String, to existing: Job?) -> Job {
        let job = existing ?? Job()
        if existing == nil { context.insert(job) }
        let recording = Recording(fileName: "typed-\(UUID().uuidString).m4a", duration: 0)
        recording.transcript = TranscriptCleaner.clean(text)
        context.insert(recording)
        recording.job = job
        if job.status == .invoiced { job.status = .draft }
        try? context.save()
        Task { await process(recording) }
        return job
    }
    #endif

    private func discard(_ recording: Recording) {
        let job = recording.job
        try? FileManager.default.removeItem(at: recording.fileURL)
        context.delete(recording)
        try? context.save()
        // Remove the job too if that was all it had. If its screen is open, the screen closes
        // itself and the job is removed as it closes (see jobScreenClosed).
        if let job, job.isEmpty, !openJobs.contains(job.id) {
            context.delete(job)
            try? context.save()
        }
    }

    func jobScreenOpened(_ job: Job) { openJobs.insert(job.id) }

    func jobScreenClosed(_ job: Job) {
        openJobs.remove(job.id)
        guard !job.isGone, job.isEmpty, !job.isProcessing else { return }
        context.delete(job)
        try? context.save()
    }

    /// Removes jobs that ended up empty (only silence was recorded), e.g. if the app was
    /// closed mid-way. Runs at launch, when no job screen is open.
    /// Folds together clients saved twice under the same name (e.g. by tapping "New client"
    /// for a name that already existed), which would otherwise make every later job ask
    /// "Which client is this?". Clients with the same name but different emails are left alone.
    func mergeDuplicateClients() {
        let clients = (try? context.fetch(FetchDescriptor<Client>())) ?? []
        let groups = Dictionary(grouping: clients.filter { !$0.name.isEmpty }) { ClientMatching.normalize($0.name) }
        for (_, group) in groups where group.count > 1 {
            let emails = Set(group.map { $0.email.lowercased() }.filter { !$0.isEmpty })
            guard emails.count <= 1 else { continue }
            let keep = group.max { $0.jobs.count < $1.jobs.count }!
            for other in group where other.id != keep.id { merge(other, into: keep) }
        }
        try? context.save()
    }

    /// Moves every job and property of `other` to `keep`, then removes `other`.
    private func merge(_ other: Client, into keep: Client) {
        for job in other.jobs { job.client = keep }
        for property in other.properties { property.client = keep }
        // Save the moves first so deleting the duplicate can't take its properties with it.
        try? context.save()
        if keep.email.isEmpty { keep.email = other.email }
        if keep.phone.isEmpty { keep.phone = other.phone }
        if keep.address.isEmpty { keep.address = other.address }
        if keep.otherEmails.isEmpty { keep.otherEmails = other.otherEmails }
        context.delete(other)
    }

    /// One-time cleanup of the places that recordings used to create on their own. Every address
    /// that didn't match a known place became a new property, so misheard ones ("320 Wheelchair
    /// Blvd") and "Suite 200" versions piled up as copies of the same building, and Claude then
    /// couldn't tell which one a recording meant. Nothing Dad said is touched: jobs, recordings,
    /// items and invoices all stay; only the links to the copies go.
    ///
    /// 1. A client made from a recording whose name is part of exactly one client on Dad's list
    ///    ("General Real Estate" and "General Real Estate Management") is folded into that one,
    ///    the same way a new recording with that name would be matched.
    /// 2. Properties that aren't on the list and have nothing set by hand (no name, units or
    ///    monthly charges, never on a monthly invoice) are removed, and their jobs are linked
    ///    again to the client's listed place at that address, if there is one. Where no place
    ///    fits, the job keeps its address and the job screen asks which place it was.
    func cleanUpPropertiesFromRecordings() {
        let doneKey = "cleanup.propertiesFromRecordings.v1"
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        let seed = PropertyImporter.loadedSeed()
        let listedNames = Set((seed?.clients ?? []).map { ClientMatching.normalize($0.name) })
        let listedAddresses = (seed?.clients ?? []).flatMap { $0.properties.map(\.address) }

        // 1. Clients made from recordings that are a shorter or longer form of a listed client.
        var clients = ((try? context.fetch(FetchDescriptor<Client>())) ?? []).filter { !$0.name.isEmpty }
        let listed = clients.filter { listedNames.contains(ClientMatching.normalize($0.name)) }
        for client in clients where !listedNames.contains(ClientMatching.normalize(client.name)) {
            let fits = ClientMatching.candidates(for: client.name, in: listed.map(\.name)).map { listed[$0] }
            guard fits.count == 1, let target = fits.first, target.id != client.id else { continue }
            let a = client.email.lowercased(), b = target.email.lowercased()
            guard a.isEmpty || b.isEmpty || a == b else { continue }
            merge(client, into: target)
        }
        try? context.save()
        clients = (try? context.fetch(FetchDescriptor<Client>())) ?? []

        // 2. Properties made from recordings.
        var unlinked: [Job] = []
        for client in clients {
            let places = client.properties.filter { !$0.isGone }
            func setByHand(_ p: ClientProperty) -> Bool {
                p.billsMonthly || !p.name.trimmingCharacters(in: .whitespaces).isEmpty || !p.unitNames.isEmpty
                    || !p.monthlyInvoices.isEmpty || p.jobs.contains { $0.monthlyInvoice != nil }
            }
            func exactlyListed(_ p: ClientProperty) -> Bool {
                listedAddresses.contains { AddressMatching.normalize($0) == AddressMatching.normalize(p.address) }
            }
            var kept = places.filter { setByHand($0) || exactlyListed($0) }
            // A listed address changed a little in the app still counts, once per listed address.
            for place in places where !kept.contains(where: { $0.id == place.id }) {
                guard let listedAddress = listedAddresses.first(where: { AddressMatching.same($0, place.address) }),
                      !kept.contains(where: { AddressMatching.same($0.address, listedAddress) }) else { continue }
                kept.append(place)
            }
            for place in places where !kept.contains(where: { $0.id == place.id }) {
                for job in place.jobs {
                    job.property = nil
                    unlinked.append(job)
                }
                try? context.save()
                context.delete(place)
            }
        }
        try? context.save()
        for job in unlinked where !job.isGone { resolveProperty(for: job) }

        // Notes are now kept per recording; jobs from before keep theirs on their first recording.
        for job in (try? context.fetch(FetchDescriptor<Job>())) ?? [] {
            let recordings = job.sortedRecordings
            guard !job.notes.isEmpty, let first = recordings.first,
                  recordings.allSatisfy({ $0.notes.isEmpty }) else { continue }
            first.notes = job.notes
        }
        try? context.save()
        UserDefaults.standard.set(true, forKey: doneKey)
    }

    func removeEmptyJobs() {
        let jobs = (try? context.fetch(FetchDescriptor<Job>())) ?? []
        for job in jobs where job.isEmpty {
            context.delete(job)
        }
        try? context.save()
    }

    /// Re-runs anything that failed or was interrupted, e.g. after the phone regains signal.
    func retryPending() async {
        let descriptor = FetchDescriptor<Recording>()
        let all = (try? context.fetch(descriptor)) ?? []
        for recording in all where recording.state != .done && !running.contains(recording.id) {
            await process(recording)
        }
    }

    /// After the words of a recording are corrected: write its items up again from the new words.
    /// The old items stay until the new write-up succeeds, so a failure never loses anything.
    func redo(_ recording: Recording) async {
        recording.state = .recorded
        recording.lastError = ""
        try? context.save()
        await process(recording, rewritingItems: true)
    }

    func process(_ recording: Recording, rewritingItems: Bool = false) async {
        guard !running.contains(recording.id) else { return }
        running.insert(recording.id)
        defer { running.remove(recording.id) }

        do {
            if recording.transcript.isEmpty {
                recording.state = .transcribing
                try? context.save()
                // Keep what was heard, minus "um"/"uh" and stutters; the audio file is kept too.
                recording.transcript = TranscriptCleaner.clean(try await Transcriber.transcribe(fileURL: recording.fileURL))
            }
            guard !recording.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // No words were heard: drop the recording. A job left with nothing in it is
                // cleaned up the next time the app opens (it may be on screen right now).
                discard(recording)
                return
            }

            recording.state = .extracting
            try? context.save()
            guard let job = recording.job else { return }
            // "Fix by talking": the recording this one corrects (gone if it was deleted meanwhile).
            let replaced = recording.replacesRecordingID.flatMap { id in job.recordings.first { $0.id == id } }
            // A correction overwrites the client, address and title instead of only filling blanks.
            let overwrite = rewritingItems || replaced != nil

            // An answer to "Who is the client?" or "What's the address?".
            if let kind = recording.guidedKind {
                await applyGuidedAnswer(kind, recording: recording, job: job)
                guard recording.modelContext != nil, !recording.isDeleted else { return }
                finishReplacing(replaced, with: recording)
                recording.state = .done
                recording.lastError = ""
                try? context.save()
                await refreshNotes(of: job)
                return
            }
            // Saying one item again: change only that item (if it hasn't been deleted meanwhile).
            if let itemID = recording.fixesItemID, let item = job.items.first(where: { $0.id == itemID }) {
                try await fixItem(item, from: recording, job: job)
                finishReplacing(replaced, with: recording)
                recording.state = .done
                recording.lastError = ""
                try? context.save()
                await refreshNotes(of: job)
                return
            }
            // Items this recording (or the one it corrects) made before; replaced only once the
            // new write-up has succeeded.
            let sources = Set([recording.id, replaced?.id].compactMap { $0 })
            let previous = overwrite ? job.items.filter { $0.sourceRecordingID.map(sources.contains) ?? false } : []
            // Number the current items so a spoken correction ("I meant living room") can point at one.
            let current = job.sortedItems.filter { item in !previous.contains { $0.id == item.id } }
            let existing = current.map {
                ExistingItem(description: $0.itemDescription, unitPriceCents: $0.unitPriceCents, quantity: $0.quantity)
            }
            // Regular places, numbered, so Claude can say which one the work was at.
            let catalog = propertyCatalog()
            let request = ExtractionRequest(
                transcript: recording.transcript,
                existingItems: ExistingItem.numberedList(existing),
                knownClients: knownClientNames(),
                knownProperties: PropertyCatalog.lines(catalog.map({ $0.entry })),
                purpose: recording.isWritten ? (recording.sourceEmailID == "shared" ? .shared : .email) : .work,
                currentClient: job.client?.name, currentAddress: job.address
            )
            let result = try await ExtractionClient.extract(request, existing: existing)
            let addressBefore = job.address
            if let change = recording.requestedAddressChange {
                setCorrectedAddress(change, on: job, from: recording)
            }
            for item in previous { context.delete(item) }
            applyChanges(result.changes, to: current)
            apply(result, to: job, from: recording, overwrite: overwrite, catalog: catalog)
            recording.notes = result.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // A spoken address that isn't a known place is looked up on Apple Maps.
            if !recording.isWritten, let heard = result.jobAddress, job.address == heard,
               heard != addressBefore || overwrite {
                await confirmAddress(of: job, heard: heard, readings: result.addressCandidates, recording: recording)
            }
            finishReplacing(replaced, with: recording)
            recording.state = .done
            recording.lastError = ""
            try? context.save()
            await refreshNotes(of: job)
            return
        } catch {
            recording.state = .failed
            recording.lastError = error.localizedDescription
        }
        try? context.save()
    }

    /// Rebuilds the job's notes from the notes of the recordings it has now, keeping only those
    /// that still apply. Each recording is read on its own, so an early "No prices were mentioned"
    /// is out of date once a later recording gives the prices. Claude decides which notes the
    /// job has since settled; without a connection every note is kept. Transcripts are never
    /// changed. Jobs with no recordings (typed in, or restored from Gmail) keep their notes.
    /// Returns false when Claude couldn't be reached (every note was kept as it was).
    @discardableResult
    func refreshNotes(of job: Job) async -> Bool {
        // One entry per line: notes from before they were kept per recording are one block
        // of lines from several recordings, and each line is judged on its own.
        func collected() -> [String] {
            job.sortedRecordings.filter { !$0.isDeleted }
                .flatMap { $0.notes.split(separator: "\n") }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        guard !job.isGone, job.recordings.contains(where: { !$0.isDeleted }) else { return true }
        let notes = collected()
        var stillApply: [String]? = []
        if !notes.isEmpty { stillApply = await NotesTidier.tidy(notes, for: job) }
        // Another recording changed the notes meanwhile: its own refresh will finish the job.
        guard !job.isGone, collected() == notes else { return true }
        job.notes = (stillApply ?? notes).joined(separator: "\n")
        try? context.save()
        return stillApply != nil
    }

    /// Tidies the notes of jobs recorded before notes were kept up to date, so old notes such as
    /// "No prices were mentioned" go once the job has its prices, without waiting for a new
    /// recording or a new draft. Runs at launch until Claude has been reached for every job.
    func tidyOldNotes() async {
        let doneKey = "cleanup.tidyOldNotes.v1"
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        let jobs = ((try? context.fetch(FetchDescriptor<Job>())) ?? []).filter { !$0.notes.isEmpty }
        var allReached = true
        for job in jobs where !job.isProcessing {
            if !(await refreshNotes(of: job)) { allReached = false }
        }
        if allReached { UserDefaults.standard.set(true, forKey: doneKey) }
    }

    private func setCorrectedAddress(_ value: String, on job: Job, from recording: Recording) {
        guard !job.recordings.contains(where: { $0.recordedAt > recording.recordedAt && $0.state == .done
            && ($0.correctsAddress || $0.requestedAddressChange != nil) }) else { return }
        let address = GuidedAnswer.correctedAddress(value, previous: job.displayAddress)
        forgetProperty(of: job, unlessAt: address)
        job.address = address
        job.addressNeedsCheck = false
        job.addressChoices = []
    }

    private func hasAddressCorrection(_ job: Job) -> Bool {
        job.recordings.contains { $0.state == .done && ($0.correctsAddress || $0.requestedAddressChange != nil) }
    }

    /// Reuse the spelling on a sent PDF only after its recipients and PDF matched.
    /// Never send old recordings or the trial report to the extraction service.
    private func spellingHint(for value: String, kind: GuidedAnswer.Kind, job: Job) -> String? {
        guard let account = gmail?.signedInEmail?.lowercased() else { return nil }
        let entries = InvoiceTrialStore.shared.trial.entries.filter {
            !$0.monthly && $0.outcome == .matched && $0.latest.contact.account == account
        }
        guard !entries.isEmpty else { return nil }
        let ids = Set(entries.map(\.id))
        let invoices = (try? context.fetch(FetchDescriptor<Invoice>())) ?? []
        var verified: [String] = []
        for invoice in invoices where ids.contains(invoice.id) && invoice.isSent {
            guard let previous = invoice.job, previous.id != job.id,
                  let entry = entries.first(where: { $0.id == invoice.id && $0.draftID == invoice.gmailDraftID }),
                  let client = previous.client, client.id == entry.latest.contact.clientID,
                  kind == .client || job.client?.id == client.id,
                  let clip = previous.sortedRecordings.last(where: { $0.guidedKind == kind }),
                  !clip.correctsAddress, clip.state == .done,
                  ClientMatching.normalize(clip.transcript) == ClientMatching.normalize(kind.label + ": " + value) else { continue }
            verified.append(kind == .client ? entry.latest.contact.name : entry.latest.address)
        }
        return ExtractionRequest.spellingHint(for: value, kind: kind, verified: verified)
    }

    /// The answer replaces the job's client or address: it was asked for that one thing.
    /// Claude reads it against the known clients and properties, so a misheard name
    /// ("930 Dohini") becomes the known one ("930 Doheny Dr"). Without signal, the words as
    /// heard are used and can be fixed later.
    private func applyGuidedAnswer(_ kind: GuidedAnswer.Kind, recording: Recording, job: Job) async {
        let prefix = kind.label + ": "
        let said = recording.transcript.hasPrefix(prefix) ? String(recording.transcript.dropFirst(prefix.count)) : recording.transcript
        guard let value = GuidedAnswer.value(kind, from: said) else { return }
        // Written with its label so the job record and later write-ups read clearly.
        // The transcript keeps the words as heard; the job gets the matched name.
        recording.transcript = prefix + value
        // An explicit correction wins over fuzzy property matches and Maps suggestions.
        if recording.correctsAddress {
            setCorrectedAddress(value, on: job, from: recording)
            apply(ExtractionResult(), to: job, from: recording)
            return
        }
        let catalog = propertyCatalog()
        let matched = try? await ExtractionClient.extract(ExtractionRequest(
            transcript: recording.transcript,
            knownClients: knownClientNames(),
            knownProperties: PropertyCatalog.lines(catalog.map({ $0.entry })),
            purpose: kind == .address ? .address : .client,
            currentClient: job.client?.name, currentAddress: job.address,
            spellingHint: spellingHint(for: value, kind: kind, job: job)
        ))
        guard !job.isGone, recording.modelContext != nil, !recording.isDeleted else { return }
        if kind == .address, hasAddressCorrection(job) { return }
        recording.notes = matched?.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch kind {
        case .client:
            let name = matched?.clientName?.trimmingCharacters(in: .whitespaces)
            apply(ExtractionResult(clientName: name?.isEmpty == false ? name : value), to: job, from: recording, overwrite: true)
        case .address:
            let suggestion = PropertyCatalog.entry(forCode: matched?.property, in: catalog.map(\.entry))
            let picked = suggestion.flatMap { entry -> PropertyEntry? in
                guard PropertyCatalog.allowsSuggestion(entry.address, for: value),
                      let place = catalog.first(where: { $0.entry.id == entry.id })?.property,
                      !place.isGone, job.client == nil || job.client?.id == place.client?.id else { return nil }
                return entry
            }
            let heard = matched?.jobAddress?.trimmingCharacters(in: .whitespaces)
            let spoken = suggestion == nil ? (heard.flatMap { $0.isEmpty ? nil : $0 } ?? value) : value
            let address = picked.map { AddressConfirming.keepingUnit(of: value, in: $0.address) } ?? spoken
            forgetProperty(of: job, unlessAt: address)
            job.address = address
            // The address can settle which past client this is, or help find their email.
            job.addressNeedsCheck = false
            job.addressChoices = []
            apply(ExtractionResult(property: picked == nil ? nil : matched?.property), to: job, from: recording, catalog: catalog)
            if picked == nil {
                await confirmAddress(of: job, heard: address, readings: suggestion == nil ? matched?.addressCandidates ?? [] : [], recording: recording)
            }
        }
    }

    /// Looks up an address that matched no known place on Apple Maps, trying Claude's
    /// sound-alike readings too ("320 wheelchair boulevard" may be 320 Wilshire Blvd). One real
    /// address fits: it replaces the words with the full street, city and ZIP. Several, or none:
    /// the words stay and the job screen asks to check it. Either way a note says what happened;
    /// the transcript is never changed.
    private func confirmAddress(of job: Job, heard: String, readings: [String], recording: Recording) async {
        guard job.property == nil, recording.requestedAddressChange == nil, !hasAddressCorrection(job),
              !heard.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let (outcome, reached) = await AddressFinder.check([heard] + readings)
        // Changed by hand, or placed at a known property, while Maps was being asked.
        guard !job.isGone, job.address == heard, job.property == nil, !hasAddressCorrection(job) else { return }
        let note: String?
        switch outcome {
        case .confirmed(let full):
            job.address = AddressConfirming.keepingUnit(of: heard, in: full)
            job.addressNeedsCheck = false
            job.addressChoices = []
            note = AddressMatching.normalize(full) == AddressMatching.normalize(heard)
                ? nil : "Address \"\(heard)\" found on Apple Maps as \(job.address)."
            // The full address may be one of the client's places.
            resolveProperty(for: job)
        case .choices(let options):
            job.addressNeedsCheck = true
            job.addressChoices = options
            note = "Address \"\(heard)\" could be more than one place on Apple Maps: \(options.joined(separator: "; ")). Check which one."
        case .notFound:
            job.addressNeedsCheck = true
            job.addressChoices = []
            note = reached
                ? "Address \"\(heard)\" wasn't found on Apple Maps. Check it against the recording."
                : "Couldn't reach Apple Maps to check the address \"\(heard)\". Check it against the recording."
        }
        if let note {
            recording.notes = [recording.notes, note].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        try? context.save()
    }

    /// Changes one item from what was said about it. Just a price changes just the price;
    /// otherwise the AI reads the words, and anything not said (e.g. the price) stays as it was.
    private func fixItem(_ item: LineItem, from recording: Recording, job: Job) async throws {
        defer { job.status = .draft }
        if let cents = ItemFix.priceOnly(recording.transcript) {
            item.unitPriceCents = cents
            recording.notes = ""
            return
        }
        let existing = [ExistingItem(description: item.itemDescription, unitPriceCents: item.unitPriceCents, quantity: item.quantity)]
        let request = ExtractionRequest(transcript: recording.transcript, existingItems: ExistingItem.numberedList(existing),
                                        purpose: .correctItem, currentClient: job.client?.name, currentAddress: job.address)
        let result = try await ExtractionClient.extract(request, existing: existing)
        recording.notes = result.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if result.changes.contains(where: { $0.itemNumber == 1 && $0.remove }) {
            context.delete(item)
            return
        }
        // Said as a correction to item 1 ("make it the living room").
        if let change = result.changes.first(where: { $0.itemNumber == 1 && !$0.remove }) {
            if let text = change.newDescription { item.itemDescription = text }
            if let cents = change.newUnitPriceCents { item.unitPriceCents = cents }
            if let quantity = change.newQuantity { item.quantity = quantity }
        }
        // Said over as a whole item ("painted the living room, 300").
        if let said = result.items.first {
            if !said.description.trimmingCharacters(in: .whitespaces).isEmpty {
                item.itemDescription = said.description
                item.quantity = said.quantity
            }
            if let details = said.details, !details.isEmpty { item.details = details }
            if let cents = said.unitPriceCents { item.unitPriceCents = cents }
        }
    }

    /// After a "Fix by talking" clip is written up: remove the recording it corrected.
    /// Its items were already replaced by the new clip's.
    private func finishReplacing(_ old: Recording?, with recording: Recording) {
        recording.replacesRecordingID = nil
        guard let old, old.id != recording.id else { return }
        try? FileManager.default.removeItem(at: old.fileURL)
        context.delete(old)
    }

    /// A corrected client or address: the job's property is found again from the new one.
    /// Work already on a monthly invoice keeps its property.
    private func forgetProperty(of job: Job, unlessAt address: String? = nil) {
        guard job.monthlyInvoice == nil, let property = job.property else { return }
        if let address, AddressMatching.same(property.address, address) { return }
        job.property = nil
    }

    /// A corrected client name: link the job to that client instead. The old client was made
    /// from the misheard name, so it's removed if no other job uses it.
    private func replaceClient(of job: Job, withName name: String) {
        let old = job.client
        if let old, ClientMatching.normalize(old.name) == ClientMatching.normalize(name) { return }
        job.client = nil
        job.clientNameHint = ""
        resolveClient(for: job, spokenName: name)
        if let old, old.id != job.client?.id, !old.jobs.contains(where: { $0.id != job.id }) {
            context.delete(old)
        }
    }

    /// Edits items in place for spoken corrections. `items` is the list the numbers refer to.
    private func applyChanges(_ changes: [ItemChange], to items: [LineItem]) {
        for change in changes where items.indices.contains(change.itemNumber - 1) {
            let item = items[change.itemNumber - 1]
            if change.remove {
                context.delete(item)
                continue
            }
            if let text = change.newDescription { item.itemDescription = text }
            if let cents = change.newUnitPriceCents { item.unitPriceCents = cents }
            if let quantity = change.newQuantity { item.quantity = quantity }
        }
    }

    /// `overwrite` is for corrections: a client, address or title that was said replaces the
    /// one on the job. Otherwise they only fill in what's blank.
    private func apply(_ result: ExtractionResult, to job: Job, from recording: Recording, overwrite: Bool = false,
                       catalog: [(property: ClientProperty, entry: PropertyEntry)] = []) {
        let protectedAddress = recording.requestedAddressChange != nil || hasAddressCorrection(job)
        if let address = result.jobAddress, !protectedAddress, job.address.isEmpty || overwrite {
            if overwrite { forgetProperty(of: job, unlessAt: address) }
            if job.address != address {
                job.addressNeedsCheck = false
                job.addressChoices = []
            }
            job.address = address
        }
        var clientSettled = false
        if overwrite, let name = result.clientName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            let before = job.client?.id
            replaceClient(of: job, withName: name)
            if job.client?.id != before { forgetProperty(of: job) }
            clientSettled = true
        }
        // A known property settles the client too, even when the name was unclear or not said.
        if !protectedAddress, job.property == nil, let entry = PropertyCatalog.entry(forCode: result.property, in: catalog.map({ $0.entry })),
           let picked = catalog.first(where: { $0.entry.id == entry.id })?.property,
           !picked.isGone, PropertyCatalog.allowsSuggestion(picked.address, for: job.address),
           job.client == nil || job.client?.id == picked.client?.id {
            place(job, at: picked)
            // Claude matched the place: use its address as listed, not the words as heard.
            if result.jobAddress != nil || job.address.isEmpty {
                job.address = AddressConfirming.keepingUnit(of: job.address, in: picked.address)
            }
        }
        if job.client == nil && !clientSettled { resolveClient(for: job, spokenName: result.clientName) }
        if job.property == nil {
            let complete = !protectedAddress && !recording.correctsAddress && !recording.isWritten
                && (recording.guidedKind == .address || result.jobAddress != nil)
            resolveProperty(for: job, completeAddress: complete)
        }
        if let client = job.client {
            if client.email.isEmpty, let email = result.clientEmail { client.email = email }
            if client.phone.isEmpty, let phone = result.clientPhone { client.phone = phone }
        }
        if let client = job.client, client.email.isEmpty, !client.name.isEmpty {
            lookUpEmail(for: client, address: job.address)
        }
        if let title = result.jobTitle, job.title.isEmpty || overwrite { job.title = title }

        var next = (job.items.map(\.sortIndex).max() ?? -1) + 1
        for item in result.items {
            let line = LineItem(
                description: item.description,
                details: item.details ?? "",
                quantity: item.quantity,
                unitPriceCents: item.unitPriceCents,
                sortIndex: next,
                sourceRecordingID: recording.id
            )
            line.unitLabel = PropertyCatalog.unit(item.unit, listed: job.property?.unitNames ?? []) ?? ""
            context.insert(line)
            line.job = job
            next += 1
        }
        job.status = .draft
    }

    /// Fills a client's email from contacts or Gmail when one address is clearly the client's.
    private func lookUpEmail(for client: Client, address: String) {
        Task { await findEmail(for: client, address: address) }
    }

    /// Looks up the client's email and saves it when there's one clear answer.
    /// Returns the people to choose from when there are several (a company like Crown Management).
    @discardableResult
    func findEmail(for client: Client, address: String) async -> ContactLookup.Outcome {
        let name = client.name
        let own = UserDefaults.standard.string(forKey: "gmail.signedInEmail")
        let outcome = await ContactLookup.lookUp(name: name, address: address, ownEmail: own)
        guard client.modelContext != nil, client.email.isEmpty, client.name == name else { return .none }
        if case .found(let email) = outcome {
            client.email = email
            try? context.save()
        }
        return outcome
    }

    /// Every property, in a fixed order, with what Claude is shown about it.
    func propertyCatalog() -> [(property: ClientProperty, entry: PropertyEntry)] {
        let all = (try? context.fetch(FetchDescriptor<ClientProperty>())) ?? []
        return all
            .filter { !$0.isGone && (!$0.address.isEmpty || !$0.name.isEmpty) }
            .sorted { ($0.client?.name ?? "", $0.displayName) < ($1.client?.name ?? "", $1.displayName) }
            .map { property in
                (property: property,
                 entry: PropertyEntry(id: property.id, name: property.name, address: property.address,
                                      clientName: property.client?.name ?? "", units: property.unitNames))
            }
    }

    private func place(_ job: Job, at property: ClientProperty) {
        job.property = property
        if job.client == nil, let client = property.client {
            job.client = client
            job.clientNameHint = ""
        }
        if job.address.isEmpty { job.address = property.address }
    }

    /// Finds which of the client's places the job was at, from its address. With no address, a
    /// client with just one place gets that one; otherwise the job screen asks.
    ///
    /// Draft jobs can use the catalog. Only sent invoices or explicit property setup expand it.
    func resolveProperty(for job: Job, completeAddress: Bool = false) {
        guard job.property == nil, let client = job.client else { return }
        let places = client.properties.filter { !$0.isGone }
        if !job.address.trimmingCharacters(in: .whitespaces).isEmpty {
            let addresses = places.map(\.address)
            let matches = PropertyCatalog.matchingIndices(job.address, in: addresses)
            if matches.count == 1, let index = matches.first {
                if completeAddress, let full = PropertyCatalog.completion(job.address, in: addresses) {
                    job.address = full
                }
                place(job, at: places[index])
            }
        } else if places.count == 1, let only = places.first {
            place(job, at: only)
        }
    }

    /// Gives existing jobs their property, from the address they were recorded with. Safe to run
    /// every launch: jobs that already have one are left alone.
    func assignPropertiesToPastJobs() {
        let jobs = (try? context.fetch(FetchDescriptor<Job>())) ?? []
        for job in jobs where job.property == nil && job.client != nil && !job.address.isEmpty {
            resolveProperty(for: job)
        }
        try? context.save()
    }

    func knownClientNames() -> [String] {
        ((try? context.fetch(FetchDescriptor<Client>())) ?? []).map(\.name)
    }

    /// Links the job to a past client when the name and/or address make it clear who it is.
    /// When it isn't clear, the job keeps the spoken name but no client, so the email stays blank
    /// and the job screen asks which client it is.
    private func resolveClient(for job: Job, spokenName: String?) {
        mergeDuplicateClients()
        let clients = ((try? context.fetch(FetchDescriptor<Client>())) ?? []).filter { !$0.name.isEmpty }
        let history = clients.map { client in
            ClientRecord(
                id: client.id,
                name: client.name,
                addresses: client.jobs.filter { $0.id != job.id }.map(\.address) + [client.address]
                    + client.properties.map(\.address)
            )
        }
        var name = spokenName?.trimmingCharacters(in: .whitespaces) ?? ""
        // A follow-up recording without a name keeps the name said earlier.
        if name.isEmpty, job.clientNameHint != "Unknown client" { name = job.clientNameHint }

        switch ClientResolver.resolve(name: name, address: job.address, history: history) {
        case .existing(let id):
            guard let client = clients.first(where: { $0.id == id }) else { return }
            job.client = client
            job.clientNameHint = ""
            // Repeat job, no address said: use the client's address if they've only ever had one.
            if job.address.isEmpty, let record = history.first(where: { $0.id == id }),
               let usual = ClientResolver.usualAddress(of: record) {
                job.address = usual
            }
        case .new:
            let client = Client(name: name)
            context.insert(client)
            job.client = client
            job.clientNameHint = ""
        case .ambiguous:
            job.clientNameHint = name.isEmpty ? "Unknown client" : name
        case .unknown:
            break
        }
    }
}
