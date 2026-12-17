import InvoiceCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Clients & properties. Set up once (by Brian): who the regular clients are, their
/// buildings and units, and what each building is billed every month.
struct ClientsPropertiesView: View {
    @Query(sort: \Client.name) private var clients: [Client]
    @Environment(\.modelContext) private var context
    @State private var importing = false
    @State private var importMessage: String?
    @State private var search = ""

    private var shown: [Client] {
        let named = clients.filter { !$0.name.isEmpty }
        guard !search.isEmpty else { return named }
        return ClientMatching.candidates(for: search, in: named.map(\.name)).map { named[$0] }
    }

    var body: some View {
        List {
            Section {
                Button { importing = true } label: {
                    Label("Load from a file", systemImage: "square.and.arrow.down")
                }
                if let importMessage { Text(importMessage).foregroundStyle(.secondary) }
            } footer: {
                Text("A .json file of clients, properties, units and monthly charges. Clients and properties already here are updated, not doubled.")
            }
            Section("Clients") {
                ForEach(shown) { client in
                    NavigationLink {
                        ClientSetupView(client: client)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.name).font(.headline)
                            let monthly = client.properties.filter(\.billsMonthly).count
                            Text(monthly > 0
                                 ? "\(client.properties.count) properties, \(monthly) billed monthly"
                                 : "\(client.properties.count) properties")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search clients")
        .navigationTitle("Clients & properties")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let client = Client(name: "New client")
                    context.insert(client)
                    try? context.save()
                } label: {
                    Image(systemName: "plus").accessibilityLabel("Add client")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let seed = try PropertySeed.decode(Data(contentsOf: url))
                    importMessage = PropertyImporter.load(seed, context: context)
                } catch {
                    importMessage = "Couldn't read that file: \(error.localizedDescription)"
                }
            case .failure(let error):
                importMessage = error.localizedDescription
            }
        }
    }
}

struct ClientSetupView: View {
    @Bindable var client: Client
    @Environment(\.modelContext) private var context

    private var unsavedAddresses: [String] {
        let past = client.jobs.filter {
            !$0.isGone && $0.property == nil && !$0.needsAddressCheck && !$0.isProcessing && $0.monthlyInvoice == nil
        }.sorted { $0.jobDate > $1.jobDate }
        return PropertyCatalog.unsaved(past.map(\.address), saved: client.properties.map(\.address))
    }

    var body: some View {
        Form {
            Section("Client") {
                TextField("Name", text: $client.name)
                TextField("Email", text: $client.email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Phone", text: $client.phone).keyboardType(.phonePad)
                if !client.email.isEmpty && !EmailAddress.isPlausible(client.email) {
                    Text("That email address doesn't look right.").foregroundStyle(.orange)
                }
            }
            Section {
                ForEach(client.sortedProperties) { property in
                    NavigationLink {
                        PropertySetupView(property: property)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(property.displayName).font(.headline)
                            if !property.name.isEmpty { Text(property.address).font(.subheadline) }
                            if !property.jobs.isEmpty {
                                Text(property.jobs.count == 1 ? "1 job" : "\(property.jobs.count) jobs")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(property.billsMonthly
                                 ? "\(Money.format(cents: property.monthlyTotalCents)) every month"
                                 : "No monthly charges: each job gets its own invoice")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    let property = ClientProperty(address: "")
                    context.insert(property)
                    property.client = client
                    try? context.save()
                } label: {
                    Label("Add property", systemImage: "plus")
                }
            } header: {
                Text("Properties")
            } footer: {
                Text("A property with monthly charges gets one invoice on the last day of every month, with the extra work done there that month added on.")
            }
            let addresses = unsavedAddresses
            if !addresses.isEmpty && !client.name.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    ForEach(addresses, id: \.self) { address in
                        SavePropertyButton(client: client, address: address, title: address)
                    }
                } header: {
                    Text("Unsaved addresses from past jobs")
                } footer: {
                    Text("Tap an address to save it for next time. New properties have no monthly charges.")
                }
            }
        }
        .navigationTitle(client.name.isEmpty ? "Client" : client.name)
        .onDisappear { try? context.save() }
    }
}

struct PropertySetupView: View {
    @Bindable var property: ClientProperty
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var newUnit = ""
    @State private var editingCharge: MonthlyCharge?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section("Where") {
                TextField("Name (optional), e.g. Oak Apartments", text: $property.name)
                TextField("Address", text: $property.address, axis: .vertical)
            }
            Section {
                ForEach(property.unitNames, id: \.self) { unit in
                    Text(PropertyCatalog.heading(for: unit))
                }
                .onDelete { property.unitNames.remove(atOffsets: $0) }
                HStack {
                    TextField("Add a unit, e.g. 2B", text: $newUnit)
                        .onSubmit(addUnit)
                    Button("Add", action: addUnit)
                        .disabled(newUnit.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Units")
            } footer: {
                Text("Leave empty for a house or a building billed as one.")
            }
            Section {
                ForEach(property.sortedCharges) { charge in
                    Button { editingCharge = charge } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(charge.itemDescription.isEmpty ? "New charge" : charge.itemDescription)
                                Text(charge.unitLabel.isEmpty ? InvoiceDocument.wholeProperty : PropertyCatalog.heading(for: charge.unitLabel))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Money.format(cents: charge.totalCents)).monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    let sorted = property.sortedCharges
                    for index in offsets { context.delete(sorted[index]) }
                    try? context.save()
                }
                Button {
                    let charge = MonthlyCharge(description: "", unitPriceCents: 0,
                                               sortIndex: (property.monthlyCharges.map(\.sortIndex).max() ?? -1) + 1)
                    context.insert(charge)
                    charge.property = property
                    editingCharge = charge
                } label: {
                    Label("Add monthly charge", systemImage: "plus")
                }
                if property.billsMonthly {
                    LabeledContent("Every month", value: Money.format(cents: property.monthlyTotalCents))
                        .font(.headline)
                    DatePicker("First monthly invoice", selection: Binding(
                        get: { property.billingStart },
                        set: { property.billingStart = MonthlyBilling.monthStart($0) }
                    ), displayedComponents: .date)
                }
            } header: {
                Text("Monthly charges")
            } footer: {
                Text(property.billsMonthly
                     ? "Invoiced on the last day of each month starting with \(MonthlyBilling.monthName(property.billingStart))."
                     : "With no monthly charges, every job here gets its own invoice right away.")
            }
            Section {
                Button("Delete this property", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(property.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if !property.isGone { try? context.save() } }
        .sheet(item: $editingCharge) { MonthlyChargeEditor(charge: $0, units: property.unitNames) }
        .confirmationDialog("Delete \(property.displayName)? Its jobs are kept.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete property", role: .destructive) {
                context.delete(property)
                try? context.save()
                dismiss()
            }
        }
    }

    private func addUnit() {
        let unit = newUnit.trimmingCharacters(in: .whitespaces)
        guard !unit.isEmpty else { return }
        if !property.unitNames.contains(where: { PropertyCatalog.unitKey($0) == PropertyCatalog.unitKey(unit) }) {
            property.unitNames.append(unit)
        }
        newUnit = ""
    }
}

struct MonthlyChargeEditor: View {
    @Bindable var charge: MonthlyCharge
    let units: [String]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var priceText = ""
    @State private var quantityText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("What is it") {
                    TextField("e.g. Common area cleaning", text: $charge.itemDescription, axis: .vertical)
                    TextField("Details (optional)", text: $charge.details, axis: .vertical)
                }
                if !units.isEmpty {
                    Section("For") {
                        Picker("For", selection: $charge.unitLabel) {
                            Text(InvoiceDocument.wholeProperty).tag("")
                            ForEach(units, id: \.self) { Text(PropertyCatalog.heading(for: $0)).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
                Section("How many") {
                    TextField("1", text: $quantityText).keyboardType(.decimalPad)
                }
                Section("Price each, every month") {
                    TextField("$0.00", text: $priceText).keyboardType(.decimalPad)
                }
            }
            .navigationTitle("Monthly charge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if charge.itemDescription.isEmpty && charge.unitPriceCents == 0 { context.delete(charge) }
                        dismiss()
                    }
                }
            }
            .onAppear {
                priceText = charge.unitPriceCents == 0 ? "" : String(format: "%.2f", Double(charge.unitPriceCents) / 100)
                quantityText = charge.quantity == charge.quantity.rounded() ? String(Int(charge.quantity)) : String(charge.quantity)
            }
        }
    }

    private func save() {
        charge.unitPriceCents = Money.parseCents(priceText) ?? 0
        if let q = Double(quantityText.trimmingCharacters(in: .whitespaces)), q > 0 { charge.quantity = q }
        try? context.save()
        dismiss()
    }
}

/// "Which property was this?" for a client with several places, asked on the job screen.
struct PropertyPickerView: View {
    @Bindable var job: Job
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    var body: some View {
        NavigationStack {
            List {
                if let client = job.client {
                    Section("\(client.name)'s properties") {
                        ForEach(client.sortedProperties) { property in
                            Button {
                                job.property = property
                                job.ownInvoice = false
                                if job.address.isEmpty { job.address = property.address }
                                // Units said before the property was known keep their spoken names.
                                try? context.save()
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(property.displayName).font(.title3.bold())
                                    if !property.name.isEmpty { Text(property.address) }
                                    if property.billsMonthly {
                                        Text("Goes on the monthly invoice").foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section {
                    Button {
                        job.property = nil
                        job.ownInvoice = true
                        try? context.save()
                        dismiss()
                    } label: {
                        Text("Somewhere else: its own invoice")
                            .font(.title3)
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    }
                }
            }
            .navigationTitle("Which property?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Optional manual import for older local jobs with no matching sent invoice.
struct SavePropertyButton: View {
    let client: Client
    let address: String
    let title: String
    @Environment(\.modelContext) private var context
    @State private var confirming = false
    @State private var failed = false

    var body: some View {
        Button { confirming = true } label: {
            Label(title, systemImage: "plus.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .confirmationDialog("Save \(address) for \(client.name)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Save property", action: save)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The app will recognize this address next time. Each job keeps its own invoice.")
        }
        .alert("Couldn’t save this property", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check the client and address, then try again.")
        }
    }

    private func save() {
        do {
            try SentPropertyImport.add(address, to: client, context: context)
        } catch { failed = true }
    }
}
