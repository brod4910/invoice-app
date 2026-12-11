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
    private var running = Set<UUID>()
    /// Jobs whose screen is open right now; deleting one of those under the screen could crash.
    private var openJobs = Set<UUID>()

    init(context: ModelContext) {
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
             replacing old: Recording? = nil, fixingItem itemID: UUID? = nil) {
        let recording = Recording(fileName: fileName, duration: duration)
        recording.guidedKindRaw = (old?.guidedKind ?? kind)?.rawValue ?? ""
        recording.replacesRecordingID = old?.id
        recording.fixesItemID = old?.fixesItemID ?? itemID
        context.insert(recording)
        recording.job = job
        if job.status == .invoiced { job.status = .draft }
        try? context.save()
        Task { await process(recording) }
    }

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
            for other in group where other.id != keep.id {
                for job in other.jobs { job.client = keep }
                for property in other.properties { property.client = keep }
                // Save the moves first so deleting the duplicate can't take its properties with it.
                try? context.save()
                if keep.email.isEmpty { keep.email = other.email }
                if keep.phone.isEmpty { keep.phone = other.phone }
                if keep.address.isEmpty { keep.address = other.address }
                context.delete(other)
            }
        }
        try? context.save()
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
                finishReplacing(replaced, with: recording)
                recording.state = .done
                recording.lastError = ""
                try? context.save()
                return
            }
            // Saying one item again: change only that item (if it hasn't been deleted meanwhile).
            if let itemID = recording.fixesItemID, let item = job.items.first(where: { $0.id == itemID }) {
                try await fixItem(item, from: recording, job: job)
                finishReplacing(replaced, with: recording)
                recording.state = .done
                recording.lastError = ""
                try? context.save()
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
                knownProperties: PropertyCatalog.lines(catalog.map({ $0.entry }))
            )
            let result = try await ExtractionClient.extract(request, existing: existing)
            for item in previous { context.delete(item) }
            applyChanges(result.changes, to: current)
            apply(result, to: job, from: recording, overwrite: overwrite, catalog: catalog)
            finishReplacing(replaced, with: recording)
            recording.state = .done
            recording.lastError = ""
        } catch {
            recording.state = .failed
            recording.lastError = error.localizedDescription
        }
        try? context.save()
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
        let catalog = propertyCatalog()
        let matched = try? await ExtractionClient.extract(ExtractionRequest(
            transcript: recording.transcript,
            knownClients: knownClientNames(),
            knownProperties: PropertyCatalog.lines(catalog.map({ $0.entry }))
        ))
        if let notes = matched?.notes, !notes.isEmpty {
            job.notes = job.notes.isEmpty ? notes : job.notes + "\n" + notes
        }
        switch kind {
        case .client:
            let name = matched?.clientName?.trimmingCharacters(in: .whitespaces)
            apply(ExtractionResult(clientName: name?.isEmpty == false ? name : value), to: job, from: recording, overwrite: true)
        case .address:
            let picked = PropertyCatalog.entry(forCode: matched?.property, in: catalog.map({ $0.entry }))
            let heard = matched?.jobAddress?.trimmingCharacters(in: .whitespaces)
            let address = picked?.address ?? (heard?.isEmpty == false ? heard! : value)
            forgetProperty(of: job, unlessAt: address)
            job.address = address
            // The address can settle which past client this is, or help find their email.
            apply(ExtractionResult(property: matched?.property), to: job, from: recording, catalog: catalog)
        }
    }

    /// Changes one item from what was said about it. Just a price changes just the price;
    /// otherwise the AI reads the words, and anything not said (e.g. the price) stays as it was.
    private func fixItem(_ item: LineItem, from recording: Recording, job: Job) async throws {
        defer { job.status = .draft }
        if let cents = ItemFix.priceOnly(recording.transcript) {
            item.unitPriceCents = cents
            return
        }
        let existing = [ExistingItem(description: item.itemDescription, unitPriceCents: item.unitPriceCents, quantity: item.quantity)]
        let request = ExtractionRequest(transcript: recording.transcript, existingItems: ExistingItem.numberedList(existing))
        let result = try await ExtractionClient.extract(request, existing: existing)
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
        if let address = result.jobAddress, job.address.isEmpty || overwrite {
            if overwrite { forgetProperty(of: job, unlessAt: address) }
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
        if job.property == nil, let entry = PropertyCatalog.entry(forCode: result.property, in: catalog.map({ $0.entry })),
           let picked = catalog.first(where: { $0.entry.id == entry.id })?.property,
           job.client == nil || job.client?.id == picked.client?.id {
            place(job, at: picked)
            // Claude matched the place: use its address as listed, not the words as heard.
            if result.jobAddress != nil || job.address.isEmpty { job.address = picked.address }
        }
        if job.client == nil && !clientSettled { resolveClient(for: job, spokenName: result.clientName) }
        if job.property == nil { resolveProperty(for: job) }
        if let client = job.client {
            if client.email.isEmpty, let email = result.clientEmail { client.email = email }
            if client.phone.isEmpty, let phone = result.clientPhone { client.phone = phone }
        }
        if let client = job.client, client.email.isEmpty, !client.name.isEmpty {
            lookUpEmail(for: client, address: job.address)
        }
        if let title = result.jobTitle, job.title.isEmpty || overwrite { job.title = title }
        if let notes = result.notes, !notes.isEmpty {
            job.notes = job.notes.isEmpty ? notes : job.notes + "\n" + notes
        }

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
    private func propertyCatalog() -> [(property: ClientProperty, entry: PropertyEntry)] {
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

    /// Finds which of the client's places the job was at, from its address. A new address
    /// becomes a new (not monthly) property of the client, so it's known next time. With no
    /// address, a client with just one place gets that one; otherwise the job screen asks.
    func resolveProperty(for job: Job) {
        guard job.property == nil, let client = job.client else { return }
        let places = client.properties.filter { !$0.isGone }
        if !job.address.trimmingCharacters(in: .whitespaces).isEmpty {
            if let match = places.first(where: { AddressMatching.same($0.address, job.address) }) {
                place(job, at: match)
            } else {
                let property = ClientProperty(address: job.address)
                context.insert(property)
                property.client = client
                place(job, at: property)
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

    private func knownClientNames() -> [String] {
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
