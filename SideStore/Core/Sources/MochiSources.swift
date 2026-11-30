//
//  MochiSources.swift
//  MochiLoad
//
//  Sources, Feather-style: add a GitHub repo or source link, swipe to delete, and MochiLoad keeps
//  them fresh. Also sets up the default source (MochiChange's releases), removes the old SideStore
//  sources once, re-links installed apps to their source, and sends a notification when an
//  installed app has an update.
//

import UIKit
import CoreData
import UserNotifications

extension Notification.Name
{
    /// Sources were just fetched (lists and "checked x ago" can update).
    static let mochiSourcesRefreshed = Notification.Name("mochiSourcesRefreshed")
}

@MainActor
enum MochiSources
{
    /// MochiChange's releases: the source every MochiLoad starts with.
    static let defaultSourceURL = URL(string: "https://github.com/psxhoz/mochichange-releases")!

    private static let setupKey = "mochi.sourcesSetUp.v2"
    private static let lastRefreshKey = "mochi.sourcesLastRefresh"
    private static let notifiedKey = "mochi.notifiedUpdates"

    /// When the sources were last refreshed (shown as "Checked x ago").
    static var lastRefresh: Date? {
        get { UserDefaults.standard.object(forKey: lastRefreshKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastRefreshKey) }
    }

    // MARK: - Adding and removing

    /// Adds a source from whatever was typed or pasted. Returns the source's name.
    @discardableResult
    static func add(input: String) async throws -> String
    {
        guard let url = MochiGitHubSource.sourceURL(fromInput: input) else { throw URLError(.badURL) }
        return try await self.add(url: url)
    }

    @discardableResult
    static func add(url: URL) async throws -> String
    {
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        let source = try await AppManager.shared.fetchSource(sourceURL: url, managedObjectContext: context)
        let (name, identifier) = await context.perform { (source.name, source.identifier) }

        let exists = await DatabaseManager.shared.viewContext.perform {
            Source.first(satisfying: NSPredicate(format: "%K == %@", #keyPath(Source.identifier), identifier),
                         in: DatabaseManager.shared.viewContext) != nil
        }
        if exists
        {
            throw NSError(domain: "MochiSources", code: 1, userInfo: [NSLocalizedDescriptionKey: String(format: NSLocalizedString("“%@” is already added.", comment: ""), name)])
        }

        try await context.performAsync { try context.save() }
        await self.relinkInstalledApps()
        NotificationCenter.default.post(name: AppManager.didAddSourceNotification, object: nil)
        return name
    }

    /// Removes a source. Apps installed from it stay installed. MochiLoad's own source can't be removed.
    static func remove(identifier: String) async throws
    {
        guard identifier != Source.altStoreIdentifier else { return }
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        try await context.performAsync {
            let predicate = NSPredicate(format: "%K == %@", #keyPath(Source.identifier), identifier)
            guard let source = Source.first(satisfying: predicate, in: context) else { return }
            context.delete(source)
            try context.save()
        }
        NotificationCenter.default.post(name: AppManager.didRemoveSourceNotification, object: nil)
    }

    // MARK: - Refreshing

    /// Refreshes every source, re-links apps and notifies about new updates.
    static func refreshAll(force: Bool = true) async
    {
        await MochiSelfUpdater.shared.checkForUpdate(force: force)
        MochiAppUpdater.shared.reload()
        await self.notifyAboutUpdates()
    }

    /// First launch (and once after updating to this version): add the default source and remove
    /// the sources that came with SideStore.
    static func setUpIfNeeded() async
    {
        guard DatabaseManager.shared.isStarted, !UserDefaults.standard.bool(forKey: setupKey) else { return }

        // Old SideStore / AltStore sources.
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        try? await context.performAsync {
            for source in Source.all(in: context) where source.identifier != Source.altStoreIdentifier
            {
                let url = source.sourceURL.absoluteString.lowercased()
                if url.contains("sidestore") || url.contains("altstore") || url.contains("sidestore.io")
                {
                    context.delete(source)
                }
            }
            if context.hasChanges { try context.save() }
        }

        do
        {
            try await self.add(url: self.defaultSourceURL)
            UserDefaults.standard.set(true, forKey: setupKey)
        }
        catch
        {
            // Already added counts as done; anything else (offline) tries again next launch.
            let alreadyAdded = (error as NSError).domain == "MochiSources"
            if alreadyAdded { UserDefaults.standard.set(true, forKey: setupKey) }
            debugLog("[MochiSources] Couldn't add the default source yet: \(error)")
        }
    }

    /// Installed apps that lost their source (or were imported from a file) get linked to a source app
    /// with the same bundle ID, so their updates show up.
    static func relinkInstalledApps() async
    {
        guard DatabaseManager.shared.isStarted else { return }
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        try? await context.performAsync {
            // No source, or a source app whose source is gone (e.g. MochiChange moved to its own source).
            let orphans = InstalledApp.all(in: context).filter { $0.storeApp == nil || $0.storeApp?.source == nil }
            for installedApp in orphans where installedApp.bundleIdentifier != StoreApp.altstoreAppID
            {
                let predicate = NSPredicate(format: "%K == %@", #keyPath(StoreApp.bundleIdentifier), installedApp.bundleIdentifier)
                guard let storeApp = StoreApp.all(satisfying: predicate, in: context).first(where: { $0.installedApp == nil && $0.source != nil }) else { continue }
                installedApp.storeApp = storeApp
                if let track = storeApp.latestSupportedVersion?.releaseTrack
                {
                    installedApp.releaseTrack = track
                }
                debugLog("[MochiSources] Linked \(installedApp.name) to \(storeApp.source?.name ?? "a source").")
            }
            if context.hasChanges { try context.save() }
        }
    }

    // MARK: - Update notifications

    /// One notification per new version (never twice for the same one).
    static func notifyAboutUpdates()
    {
        guard DatabaseManager.shared.isStarted else { return }
        let context = DatabaseManager.shared.viewContext
        let apps = (try? context.fetch(InstalledApp.supportedUpdatesFetchRequest())) ?? []

        var notified = Set(UserDefaults.standard.stringArray(forKey: notifiedKey) ?? [])
        var fresh: [(name: String, version: String)] = []
        for app in apps where app.isActive
        {
            guard let version = app.storeApp?.latestSupportedVersion?.version else { continue }
            let key = "\(app.bundleIdentifier)@\(version)"
            guard !notified.contains(key) else { continue }
            notified.insert(key)
            fresh.append((app.name, version))
        }
        guard !fresh.isEmpty else { return }
        UserDefaults.standard.set(Array(notified.suffix(100)), forKey: notifiedKey)

        // While MochiLoad is open, Home already shows the update (and installs it if automatic).
        guard UIApplication.shared.applicationState != .active else { return }

        let content = UNMutableNotificationContent()
        if fresh.count == 1
        {
            content.title = String(format: NSLocalizedString("%@ %@ is out", comment: ""), fresh[0].name, fresh[0].version)
            content.body = MochiAppUpdater.autoUpdateApps
                ? NSLocalizedString("Open MochiLoad and it updates by itself.", comment: "")
                : NSLocalizedString("Open MochiLoad to update it.", comment: "")
        }
        else
        {
            content.title = String(format: NSLocalizedString("%d app updates", comment: ""), fresh.count)
            content.body = fresh.map { "\($0.name) \($0.version)" }.joined(separator: ", ")
        }
        content.sound = .default
        content.threadIdentifier = "mochi.updates"
        let request = UNNotificationRequest(identifier: "mochi.updates.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
