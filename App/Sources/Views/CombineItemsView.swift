import InvoiceCore
import SwiftData
import SwiftUI

/// Dad ticks the items that are really one piece of work, then taps Combine.
struct CombineItemsView: View {
    let job: Job
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Set<UUID>()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(job.sortedItems) { item in
                        Button { toggle(item) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: picked.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title)
                                    .foregroundStyle(picked.contains(item.id) ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.itemDescription.isEmpty ? "New item" : item.itemDescription).font(.title3)
                                    Text(item.unitPriceCents == nil ? "No price" : Money.format(cents: item.totalCents))
                                        .foregroundStyle(item.unitPriceCents == nil ? .orange : .secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Tick the items that are one job").font(.title3.bold())
                } footer: {
                    Text("They become one item. The first one ticked keeps its name and the others are listed under it. Prices are added together.")
                        .font(.body)
                }
            }
            .safeAreaInset(edge: .bottom) {
                ActionButton(title: picked.count < 2 ? "Tick at least two" : "Combine \(picked.count) items",
                             systemImage: "square.stack.3d.up.fill", kind: .primary) { combine() }
                    .disabled(picked.count < 2)
                    .padding()
            }
            .navigationTitle("Combine items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func toggle(_ item: LineItem) {
        if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
    }

    private func combine() {
        let chosen = job.sortedItems.filter { picked.contains($0.id) }
        guard let keep = chosen.first, chosen.count > 1,
              let merged = ItemCombining.combine(chosen.map {
                  ItemCombining.Item(description: $0.itemDescription, details: $0.details, quantity: $0.quantity,
                                     unitPriceCents: $0.unitPriceCents, unitLabel: $0.unitLabel)
              }) else { return }
        keep.itemDescription = merged.description
        keep.details = merged.details
        keep.quantity = merged.quantity
        keep.unitPriceCents = merged.unitPriceCents
        keep.unitLabel = merged.unitLabel
        for item in chosen.dropFirst() { context.delete(item) }
        try? context.save()
        dismiss()
    }
}
