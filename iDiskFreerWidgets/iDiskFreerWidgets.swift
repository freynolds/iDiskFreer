import ActivityKit
import SwiftUI
import WidgetKit

@main
struct iDiskFreerWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CompressionLiveActivity()
    }
}

struct CompressionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompressionActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                Text(context.attributes.videoName)
                    .font(.headline)
                Text(context.state.detail)
                    .font(.subheadline)
                ProgressView(value: Double(context.state.percent), total: 100)
                Text("\(context.state.percent)%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("Compress")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.percent)%")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.detail)
                        .font(.caption)
                }
            } compactLeading: {
                Text("ZIP")
            } compactTrailing: {
                Text("\(context.state.percent)%")
            } minimal: {
                Text("\(context.state.percent)%")
            }
        }
    }
}
