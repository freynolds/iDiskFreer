import ActivityKit
import Foundation

struct CompressionActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: String
        var percent: Int
        var detail: String
    }

    var videoName: String
}
