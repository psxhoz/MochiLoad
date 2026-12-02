//
//  MochiAppUpdater.swift
//  MochiLoad
//
//  Updates your other apps (not MochiLoad itself) when their source has a newer version:
//  automatically when MochiLoad opens, or all at once with "Update All" on Home.
//

import UIKit
import CoreData

@MainActor
final class MochiAppUpdater: ObservableObject
{
    static let shared = MochiAppUpdater()
    static let autoUpdateKey = "mochi.autoUpdateApps"

    /// Update other apps automatically when MochiLoad opens. On by default.
    static var autoUpdateApps: Bool {
        get { UserDefaults.standard.object(forKey: autoUpdateKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoUpdateKey) }
    }

    @Published private(set) var isUpdating = false
    @Published private(set) var pendingNames: [String] = []

    private var lastAutoRun: Date?

    private init() {}

    /// Apps with a newer version available, excluding MochiLoad itself.
    func appsWithUpdates() -> [InstalledApp]
    {
        guard DatabaseManager.shared.isStarted else { return [] }
        let context = DatabaseManager.shared.viewContext
        let apps = (try? context.fetch(InstalledApp.supportedUpdatesFetchRequest())) ?? []
        return apps.filter { $0.isActive && $0.bundleIdentifier != StoreApp.altstoreAppID && !$0.bundleIdentifier.isAltStoreAppID }
    }

    func reload()
    {
        self.pendingNames = self.appsWithUpdates().map(\.name)
    }

    /// Called when MochiLoad opens (after checking MochiLoad's own update). Returns true if updates started.
    func autoUpdateIfNeeded(presentingViewController: UIViewController) async -> Bool
    {
        guard Self.autoUpdateApps, !self.isUpdating else { return false }
        if let last = self.lastAutoRun, Date().timeIntervalSince(last) < 6 * 60 * 60 { return false }

        await MochiSelfUpdater.shared.checkForUpdate() // also refreshes every source
        let apps = self.appsWithUpdates()
        guard !apps.isEmpty else { return false }

        // Paid-certificate apps install without a connection (Feather-style); the rest need LocalDevVPN.
        if !apps.allSatisfy({ MochiPaidCertificate.installsWithoutComputer($0.bundleIdentifier) })
        {
            do { try await ensureMinimuxerReady() } catch { return false }
        }

        self.lastAutoRun = Date()
        await self.update(apps, presentingViewController: presentingViewController, automatic: true)
        return true
    }

    /// Updates the given apps one after another. Shows one summary at the end.
    func update(_ apps: [InstalledApp], presentingViewController: UIViewController, automatic: Bool) async
    {
        guard !self.isUpdating, !apps.isEmpty else { return }
        self.isUpdating = true
        defer {
            self.isUpdating = false
            self.reload()
        }

        let names = apps.map(\.name)
        ToastView(text: apps.count == 1
                    ? String(format: NSLocalizedString("Updating %@…", comment: ""), names[0])
                    : String(format: NSLocalizedString("Updating %d apps…", comment: ""), apps.count),
                  detailText: NSLocalizedString("Keep LocalDevVPN on.", comment: ""))
            .show(in: presentingViewController.view, duration: 3)

        var failures: [(String, Error)] = []
        for app in apps
        {
            let name = app.name
            let result: Result<InstalledApp, Error> = await withCheckedContinuation { continuation in
                _ = AppManager.shared.update(app, presentingViewController: presentingViewController) { result in
                    continuation.resume(returning: result)
                }
            }
            if case .failure(let error) = result, !(error is CancellationError)
            {
                failures.append((name, error))
            }
        }

        if failures.isEmpty
        {
            MochiHaptics.success()
            ToastView(text: apps.count == 1
                        ? String(format: NSLocalizedString("%@ updated", comment: ""), names[0])
                        : String(format: NSLocalizedString("%d apps updated", comment: ""), apps.count),
                      detailText: nil).show(in: presentingViewController)
        }
        else if failures.count == 1, let failure = failures.first
        {
            MochiHaptics.warning()
            ToastView(error: failure.1, opensLog: true).show(in: presentingViewController)
        }
        else
        {
            MochiHaptics.warning()
            ToastView(text: String(format: NSLocalizedString("%d apps didn't update", comment: ""), failures.count),
                      detailText: failures.map(\.0).joined(separator: ", ")).show(in: presentingViewController)
        }
    }
}
