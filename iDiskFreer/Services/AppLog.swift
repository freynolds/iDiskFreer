import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class AppLog {
    static let shared = AppLog()

    private(set) var lines: [String] = []
    private let logger = Logger(subsystem: "com.freynolds.iDiskFreer", category: "app")
    private let limit = 400

    var text: String {
        lines.joined(separator: "\n")
    }

    func info(_ message: String) {
        append("INFO", message)
        logger.info("\(message, privacy: .public)")
    }

    func error(_ message: String) {
        append("ERROR", message)
        logger.error("\(message, privacy: .public)")
    }

    func error(_ error: Error, context: String) {
        let nsError = error as NSError
        let details = [
            context,
            "localized: \(error.localizedDescription)",
            "domain: \(nsError.domain)",
            "code: \(nsError.code)",
            "userInfo: \(nsError.userInfo)",
        ].joined(separator: " | ")
        self.error(details)
    }

    func clear() {
        lines.removeAll()
    }

    private func append(_ level: String, _ message: String) {
        let stamp = ISO8601DateFormatter().string(from: .now)
        lines.append("\(stamp) [\(level)] \(message)")
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
    }
}

enum ErrorText {
    static func detailed(_ error: Error, context: String) -> String {
        let nsError = error as NSError
        return """
        \(context)
        \(error.localizedDescription)
        domain: \(nsError.domain)
        code: \(nsError.code)
        \(nsError.userInfo)
        """
    }
}
