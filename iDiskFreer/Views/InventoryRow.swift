import SwiftUI

struct InventoryRow: View {
    let item: InventoryItem
    var isSelecting = false
    var isSelected = false

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.title3)
            }
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(item.kind.title)
                    if let date = item.createdAt ?? item.modifiedAt {
                        Text(date, format: .dateTime.year().month().day())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if item.recordingDeviceLabel != InventorySummaries.unknownRecordingDevice {
                    Text(item.recordingDeviceLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                if let path = item.relativePath, path != item.name {
                    Text(path)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(item.formattedSize)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(item.byteCount == nil ? .secondary : .primary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let identifier = item.photoLocalIdentifier {
            PhotoThumbnailView(localIdentifier: identifier)
        } else {
            Image(systemName: item.isCompressibleVideo ? "video" : item.kind.systemImage)
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
