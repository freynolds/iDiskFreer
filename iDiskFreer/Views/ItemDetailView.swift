import SwiftUI

struct ItemDetailView: View {
    let item: InventoryItem
    @Environment(InventoryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Preview")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    MediaPreviewView(item: item)
                }

                VStack(alignment: .leading, spacing: 0) {
                    Text("Inventory")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    detailRow("Name", item.name)
                    detailRow("Source", item.source.title)
                    detailRow("Type", item.kind.title)
                    detailRow("Size", item.formattedSize)
                    if let createdAt = item.createdAt {
                        detailRow("Created", createdAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let modifiedAt = item.modifiedAt {
                        detailRow("Modified", modifiedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let dimensions = item.dimensionsLabel {
                        detailRow("Dimensions", dimensions)
                    }
                    if let duration = item.duration {
                        detailRow("Duration", duration.formatted(.number.precision(.fractionLength(1))) + " s")
                    }
                    if item.isFavorite {
                        detailRow("Favorite", "Yes")
                    }
                    if item.source == .files {
                        detailRow("Availability", item.cloudAvailability.title)
                    }
                    if let path = item.relativePath {
                        detailRow("Path", path)
                    }
                    detailRow("Recording device", item.recordingDeviceLabel)
                }

                if item.isCompressibleVideo {
                    VideoCompressionView(item: item) {
                        dismiss()
                    }
                }

                if let error = store.deleteError {
                    CopyableErrorView(title: "Delete failed", message: error)
                        .padding(.horizontal, 16)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button("Delete", role: .destructive) {
                        confirmDelete = true
                    }
                    .disabled(store.isDeleting)
                    Text(deleteFootnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await store.deleteItems([item])
                    if store.deleteError == nil {
                        dismiss()
                    }
                }
            }
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var deleteTitle: String {
        item.source == .photos
            ? "Delete this item from Photos?"
            : "Delete this file?"
    }

    private var deleteFootnote: String {
        if item.source == .photos {
            return "Photos moves deleted items to Recently Deleted. Space is fully freed after Recently Deleted is emptied."
        }
        return "This removes the file from the chosen folder, including iCloud Drive if that is where it lives."
    }
}
