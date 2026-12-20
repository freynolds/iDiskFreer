import SwiftUI

struct ItemDetailView: View {
    let item: InventoryItem

    var body: some View {
        List {
            Section {
                HStack {
                    Spacer()
                    if let identifier = item.photoLocalIdentifier {
                        PhotoThumbnailView(localIdentifier: identifier)
                            .scaleEffect(2)
                            .frame(width: 88, height: 88)
                    } else {
                        Image(systemName: item.kind.systemImage)
                            .font(.largeTitle)
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }

            Section("Inventory") {
                LabeledContent("Name", value: item.name)
                LabeledContent("Source", value: item.source.title)
                LabeledContent("Type", value: item.kind.title)
                LabeledContent("Size", value: item.formattedSize)
                if let createdAt = item.createdAt {
                    LabeledContent("Created", value: createdAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let modifiedAt = item.modifiedAt {
                    LabeledContent("Modified", value: modifiedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let dimensions = item.dimensionsLabel {
                    LabeledContent("Dimensions", value: dimensions)
                }
                if let duration = item.duration {
                    LabeledContent("Duration", value: duration.formatted(.number.precision(.fractionLength(1))) + " s")
                }
                if item.isFavorite {
                    LabeledContent("Favorite", value: "Yes")
                }
                if item.source == .files {
                    LabeledContent("Availability", value: item.cloudAvailability.title)
                }
                if let path = item.relativePath {
                    LabeledContent("Path", value: path)
                }
            }

            Section {
                Text("This version is read-only. Use Photos or Files if you decide to remove something.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
