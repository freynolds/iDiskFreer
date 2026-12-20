import SwiftUI

struct InventoryFilterBar: View {
    @Binding var query: InventoryQuery
    let availableKinds: [InventoryKind]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Sort", selection: $query.sort) {
                ForEach(InventorySort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }

            Picker("Minimum size", selection: $query.minimumSize) {
                ForEach(SizeThreshold.allCases) { threshold in
                    Text(threshold.title).tag(threshold)
                }
            }

            Picker("Date", selection: $query.dateWindow) {
                ForEach(DateWindow.allCases) { window in
                    Text(window.title).tag(window)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    FilterChip(
                        title: "All types",
                        isSelected: query.kinds.isEmpty
                    ) {
                        query.kinds = []
                    }
                    ForEach(availableKinds) { kind in
                        FilterChip(
                            title: kind.title,
                            isSelected: query.kinds.contains(kind)
                        ) {
                            if query.kinds.contains(kind) {
                                query.kinds.remove(kind)
                            } else {
                                query.kinds.insert(kind)
                            }
                        }
                    }
                }
            }
        }
        .pickerStyle(.menu)
    }
}

private struct FilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
