import ExpoModulesCore
import UIKit

// Keeps JavaScript running for the short while iOS allows after the app leaves
// the screen (about 30 seconds), so an answer on its way can still arrive. At
// most one task is held, it is only touched on the main queue, and it is always
// ended: by JavaScript, or here when iOS says the time is up. A task that is
// never ended makes iOS close the app.
public class BackgroundTimeModule: Module {
    private var task = UIBackgroundTaskIdentifier.invalid

    public func definition() -> ModuleDefinition {
        Name("BackgroundTime")

        Function("begin") { () -> Void in
            DispatchQueue.main.async { self.beginTask() }
        }

        Function("end") { () -> Void in
            DispatchQueue.main.async { self.endTask() }
        }

        OnDestroy {
            DispatchQueue.main.async { self.endTask() }
        }
    }

    private func beginTask() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "chat-answer") {
            self.endTask()
        }
    }

    private func endTask() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
