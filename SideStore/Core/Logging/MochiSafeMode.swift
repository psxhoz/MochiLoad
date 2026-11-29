//
//  MochiSafeMode.swift
//  MochiLoad
//
//  Safe mode + automatic cleanup.
//
//  Safe mode: if MochiLoad crashed the last 2 times in a row, the next
//  launch skips everything automatic (auto-update, auto-refresh, Live Activities) and resets a few
//  display settings, so the app can open and the person can still use it and send the crash details.
//
//  Cleanup: removes leftover downloads and temporary files from earlier installs and updates.
//

import Foundation

enum MochiSafeMode
{
    private static let crashCountKey = "mochi.consecutiveCrashes"

    /// True for this launch if MochiLoad crashed the last 2 times in a row.
    private(set) static var isActive = false
    /// Set once the user has been told about safe mode this launch.
    static var didShowNotice = false

    /// Call at launch, after the crash reporter is installed and before anything automatic runs.
    /// Only real crashes count (swiping the app away does not).
    static func launchStarted()
    {
        let defaults = UserDefaults.standard
        var crashes = defaults.integer(forKey: crashCountKey)
        crashes = MochiCrashReporter.hasPendingReport ? crashes + 1 : 0
        defaults.set(crashes, forKey: crashCountKey)

        self.isActive = crashes >= 2
        if self.isActive
        {
            debugLog("[MochiSafeMode] MochiLoad crashed \(crashes) times in a row. Starting in safe mode.")
            // Put display settings back to the simple defaults in case one of them is the cause.
            defaults.set(false, forKey: "mochi.showAdvancedSettings")
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            MochiCleanup.run()
        }
    }

    /// Called once MochiLoad has run for a while without crashing.
    static func markHealthy()
    {
        UserDefaults.standard.set(0, forKey: crashCountKey)
    }
}

enum MochiCleanup
{
    /// Deletes leftovers older than an hour: downloaded app files, unpacked apps and temporary folders
    /// from installs, refreshes and MochiLoad updates. Anything newer may still be in use, so it stays.
    static func run()
    {
        let fileManager = FileManager.default
        let cutoff = Date().addingTimeInterval(-60 * 60)
        var freedBytes: Int64 = 0
        var removed = 0

        var folders = [URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)]
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
        {
            // Only folders MochiLoad itself downloads into; other caches (images, network) are managed by iOS.
            for name in ["Downloads", "downloads", "IPAs", "Apps"]
            {
                folders.append(caches.appendingPathComponent(name, isDirectory: true))
            }
        }

        for folder in folders
        {
            guard let items = try? fileManager.contentsOfDirectory(at: folder,
                                                                   includingPropertiesForKeys: [.contentModificationDateKey, .totalFileAllocatedSizeKey, .isDirectoryKey],
                                                                   options: [.skipsHiddenFiles]) else { continue }
            for item in items
            {
                guard let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                      let modified = values.contentModificationDate, modified < cutoff else { continue }

                let size = self.size(of: item, isDirectory: values.isDirectory == true)
                if (try? fileManager.removeItem(at: item)) != nil
                {
                    freedBytes += size
                    removed += 1
                }
            }
        }

        if removed > 0
        {
            debugLog("[MochiCleanup] Removed \(removed) leftover item(s), freed \(ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)).")
        }
    }

    private static func size(of url: URL, isDirectory: Bool) -> Int64
    {
        guard isDirectory else {
            return Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        {
            for case let file as URL in enumerator
            {
                total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            }
        }
        return total
    }
}
