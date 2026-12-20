import SwiftUI
import UIKit

struct CopyableErrorView: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.red)
            Text(message)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .foregroundStyle(.red)
            Button("Copy error") {
                UIPasteboard.general.string = message
            }
        }
        .padding(.vertical, 4)
    }
}

struct DebugLogSection: View {
    @Bindable var log: AppLog

    var body: some View {
        Section("Debug log") {
            if log.lines.isEmpty {
                Text("No log lines yet.")
                    .foregroundStyle(.secondary)
            } else {
                Text(log.text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
            }
            Button("Copy debug log") {
                UIPasteboard.general.string = log.text
            }
            .disabled(log.lines.isEmpty)
            Button("Clear debug log") {
                log.clear()
            }
            .disabled(log.lines.isEmpty)
        }
    }
}
