import SwiftUI

struct InventoryRow: View {
    let item: InventoryItem

    var body: some View {
        HStack(spacing: 12) {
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
            Image(systemName: item.kind.systemImage)
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
