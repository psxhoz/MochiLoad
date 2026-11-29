//
//  MochiNightRefresh.swift
//  MochiLoad
//
//  Refreshes apps overnight while the iPhone is charging, so you wake up with 7 fresh days.
//  Uses the same refresh as Background App Refresh, but asks iOS for a longer, charging-only slot.
//

import UIKit
import BackgroundTasks

enum MochiNightRefresh
{
    /// Taken from Info.plist so it always matches the installed bundle ID. If it's missing
    /// (for example after a different signer renamed the app), night refresh is simply off.
    private static var identifier: String? {
        (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?
            .first { $0.hasSuffix(".nightRefresh") && $0.hasPrefix(Bundle.main.bundleIdentifier ?? "-") }
    }

    private static var isRegistered = false

    /// Must be called before the app finishes launching.
    static func register()
    {
        guard !isRegistered, let identifier = self.identifier else { return }
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handle(task)
        }
        debugLog("[MochiNightRefresh] registered: \(isRegistered)")
    }

    /// Asks iOS for the next charging window. Called whenever MochiLoad goes to the background.
    static func schedule()
    {
        guard isRegistered, let identifier = self.identifier, UserDefaults.standard.isBackgroundRefreshEnabled else { return }

        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date().addingTimeInterval(3 * 60 * 60)
        do
        {
            try BGTaskScheduler.shared.submit(request)
        }
        catch
        {
            debugLog("[MochiNightRefresh] Could not schedule: \(error)")
        }
    }

    private static func handle(_ task: BGProcessingTask)
    {
        self.schedule() // next night too

        var finished = false
        task.expirationHandler = {
            debugLog("[MochiNightRefresh] iOS ended the night refresh early.")
            if !finished { finished = true; task.setTaskCompleted(success: false) }
        }

        DispatchQueue.main.async {
            guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else {
                if !finished { finished = true; task.setTaskCompleted(success: false) }
                return
            }
            debugLog("[MochiNightRefresh] Refreshing apps while charging.")
            appDelegate.application(UIApplication.shared, performFetchWithCompletionHandler: { result in
                DispatchQueue.main.async {
                    if !finished { finished = true; task.setTaskCompleted(success: result != .failed) }
                }
            })
        }
    }
}
