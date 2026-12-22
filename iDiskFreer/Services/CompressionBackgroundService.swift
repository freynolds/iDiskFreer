import BackgroundTasks
import Foundation

enum CompressionBackgroundOutcome: Sendable {
    case continuedProcessing
    case foregroundOnly(String)
}

final class CompressionBackgroundService: @unchecked Sendable {
    static let shared = CompressionBackgroundService()
    static let wildcardIdentifier = "com.freynolds.iDiskFreer.compress.*"
    static let staticIdentifier = "com.freynolds.iDiskFreer.compress"

    private let lock = NSLock()
    private var registeredIdentifier: String?
    private var currentTask: BGContinuedProcessingTask?
    private var finishedSuccess: Bool?
    private var cancelFlag = CompressionCancelFlag()
    private var lastProgress = CompressionProgress.checkingSpace()
    private var currentTitle = "Compressing video"

    private init() {}

    func registerAtLaunch() {
        lock.lock()
        defer { lock.unlock() }
        guard registeredIdentifier == nil else { return }
        if registerLocked(Self.wildcardIdentifier) {
            registeredIdentifier = Self.wildcardIdentifier
            return
        }
        if registerLocked(Self.staticIdentifier) {
            registeredIdentifier = Self.staticIdentifier
        }
    }

    func beginJob(title: String = "Compressing video", cancelFlag: CompressionCancelFlag? = nil) -> CompressionCancelFlag {
        lock.lock()
        self.cancelFlag = cancelFlag ?? CompressionCancelFlag()
        lastProgress = .checkingSpace()
        currentTitle = title
        finishedSuccess = nil
        lock.unlock()
        return self.cancelFlag
    }

    func submitContinuedProcessing(title: String, subtitle: String) async -> CompressionBackgroundOutcome {
        registerAtLaunch()
        guard let registered = currentRegisteredIdentifier() else {
            return .foregroundOnly("Background compression is not available on this device. Stay in the app so compression can finish.")
        }
        let identifier = registered.hasSuffix(".*")
            ? "com.freynolds.iDiskFreer.compress.\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            : registered
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: title,
            subtitle: subtitle
        )
        request.strategy = .queue
        do {
            if #available(iOS 27, *) {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } else {
                try BGTaskScheduler.shared.submit(request)
            }
            AppLog.nonisolatedInfo("continued processing submitted id=\(identifier)")
            return .continuedProcessing
        } catch {
            let message = "Background compression was not granted (\(error.localizedDescription)). Stay in the app so compression can finish."
            AppLog.nonisolatedInfo("continued processing submit failed \(error.localizedDescription)")
            return .foregroundOnly(message)
        }
    }

    func report(_ progress: CompressionProgress) {
        lock.lock()
        lastProgress = progress
        let task = currentTask
        let title = currentTitle
        lock.unlock()
        guard let task else { return }
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = Int64(progress.percent)
        task.updateTitle(title, subtitle: progress.message)
    }

    func finish(success: Bool) {
        lock.lock()
        let task = currentTask
        currentTask = nil
        if task == nil {
            finishedSuccess = success
        }
        lock.unlock()
        task?.setTaskCompleted(success: success)
    }

    private func currentRegisteredIdentifier() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return registeredIdentifier
    }

    private func registerLocked(_ identifier: String) -> Bool {
        let registeredOK = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { [weak self] task in
            self?.handle(task)
        }
        AppLog.nonisolatedInfo("continued processing register id=\(identifier) ok=\(registeredOK)")
        return registeredOK
    }

    private func handle(_ task: BGTask) {
        guard let continued = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        lock.lock()
        currentTask = continued
        let flag = cancelFlag
        let progress = lastProgress
        let title = currentTitle
        let alreadyFinished = finishedSuccess
        lock.unlock()

        continued.progress.totalUnitCount = 100
        continued.progress.completedUnitCount = Int64(progress.percent)
        continued.updateTitle(title, subtitle: progress.message)
        continued.expirationHandler = { [weak self] in
            flag.cancel()
            AppLog.nonisolatedInfo("continued processing expired or cancelled")
            self?.finish(success: false)
        }
        if let alreadyFinished {
            continued.setTaskCompleted(success: alreadyFinished)
        }
        AppLog.nonisolatedInfo("continued processing handler started")
    }
}
