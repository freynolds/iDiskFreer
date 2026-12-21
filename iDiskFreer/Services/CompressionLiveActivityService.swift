import ActivityKit
import Foundation

enum CompressionLiveActivityService {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var activity: Activity<CompressionActivityAttributes>?

    static var isSupported: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    static func endExisting() async {
        clearStoredActivity()
        for current in Activity<CompressionActivityAttributes>.activities {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func clearStoredActivity() {
        lock.lock()
        activity = nil
        lock.unlock()
    }

    static func start(videoName: String, progress: CompressionProgress) {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            AppLog.nonisolatedInfo("live activity unavailable or disabled")
            return
        }
        let attributes = CompressionActivityAttributes(videoName: videoName)
        let state = CompressionActivityAttributes.ContentState(
            phase: progress.phase.rawValue,
            percent: progress.percent,
            detail: progress.message
        )
        do {
            let started = try Activity.request(
                attributes: attributes,
                content: .init(state: state, staleDate: nil),
                pushType: nil
            )
            lock.lock()
            activity = started
            lock.unlock()
            AppLog.nonisolatedInfo("live activity started")
        } catch {
            AppLog.nonisolatedInfo("live activity start failed \(error.localizedDescription)")
        }
    }

    static func update(_ progress: CompressionProgress) {
        lock.lock()
        let activityID = activity?.id
        lock.unlock()
        guard let activityID else { return }
        let state = CompressionActivityAttributes.ContentState(
            phase: progress.phase.rawValue,
            percent: progress.percent,
            detail: progress.message
        )
        Task {
            guard let current = Activity<CompressionActivityAttributes>.activities.first(where: { $0.id == activityID }) else {
                return
            }
            await current.update(.init(state: state, staleDate: nil))
        }
    }

    static func end(detail: String = "Compression finished") {
        lock.lock()
        let activityID = activity?.id
        activity = nil
        lock.unlock()
        guard let activityID else { return }
        let state = CompressionActivityAttributes.ContentState(
            phase: "finished",
            percent: 100,
            detail: detail
        )
        Task {
            guard let current = Activity<CompressionActivityAttributes>.activities.first(where: { $0.id == activityID }) else {
                return
            }
            await current.end(.init(state: state, staleDate: nil), dismissalPolicy: .default)
        }
    }
}
