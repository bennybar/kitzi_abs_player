import BackgroundTasks
import Foundation

/// Long work the person started (saving a sweep, Fix All, Shelfarr requests),
/// carried on when the app goes to the background, its progress shown by the
/// system (Dynamic Island, Lock Screen). When iOS won't take it, the job just
/// runs as it did before.
final class BackgroundWork {
    /// iOS took the time back: the job stops as soon as it safely can.
    private(set) var expired = false
    private let title: String
    private var task: BGContinuedProcessingTask?
    private var latest = (done: 0, total: 0, subtitle: "")
    private var finished = false

    private init(title: String) { self.title = title }

    static func run(_ title: String, _ subtitle: String, _ job: (BackgroundWork) async -> Void) async {
        let work = BackgroundWork(title: title)
        work.latest.subtitle = subtitle
        // Each run its own identifier: one can be registered only once.
        let id = "com.bennybar.kitzi.work.\(UUID().uuidString)"
        if register(id, work) {
            let r = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
            // Now or not at all: queued, it could start after the job is done.
            r.strategy = .fail
            do { try BGTaskScheduler.shared.submit(r) } catch { log("not submitted: \(error)") }
        }
        await job(work)
        work.finished = true
        work.task?.setTaskCompleted(success: true)
        work.task = nil
        log("completed \(title)")
    }

    func update(_ done: Int, of total: Int, _ subtitle: String) {
        latest = (done, total, subtitle)
        guard let task else { return }
        task.progress.totalUnitCount = Int64(total)
        task.progress.completedUnitCount = Int64(done)
        task.updateTitle(title, subtitle: subtitle)
        Self.log("progress \(done)/\(total) \(subtitle)")
    }

    private func attach(_ t: BGContinuedProcessingTask) {
        Self.log("launched \(title)")
        if finished { t.setTaskCompleted(success: true); return }
        task = t
        t.expirationHandler = { Task { @MainActor in self.expire() } }
        update(latest.done, of: latest.total, latest.subtitle)
    }

    private func expire() {
        Self.log("expired \(title)")
        expired = true
        task?.setTaskCompleted(success: false)
        task = nil
    }

    /// The launch handler runs on a background queue: registered from nonisolated code.
    nonisolated private static func register(_ id: String, _ work: BackgroundWork) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let t = task as? BGContinuedProcessingTask else { return }
            nonisolated(unsafe) let unsafeTask = t
            Task { @MainActor in work.attach(unsafeTask) }
        }
    }

    private static func log(_ s: String) {
        #if DEBUG
        print("KITZITEST work \(s)")
        #endif
    }
}
