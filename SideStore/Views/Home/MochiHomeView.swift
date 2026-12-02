//
//  MochiHomeView.swift
//  MochiLoad
//
//  The first tab: is everything set up, when does the next app expire, one big Refresh button,
//  and plain-English answers underneath. Made for people who have never sideloaded before.
//

import SwiftUI
import UIKit
import CoreData

extension Notification.Name
{
    /// Home asks the tab bar to refresh every app (shows progress in My Apps).
    static let mochiRefreshAllApps = Notification.Name("mochi.refreshAllApps")
    /// Home asks the tab bar to open the pairing screen.
    static let mochiOpenPairing = Notification.Name("mochi.openPairing")
    /// Home asks the tab bar to switch to Settings (to sign in).
    static let mochiOpenSettings = Notification.Name("mochi.openSettings")
    /// Home asks the tab bar to switch to My Apps (to update MochiLoad).
    static let mochiOpenMyApps = Notification.Name("mochi.openMyApps")
    /// Updates every app that has a newer version.
    static let mochiUpdateAllApps = Notification.Name("mochi.updateAllApps")
    /// Opens "Your Certificate".
    static let mochiOpenCertificate = Notification.Name("mochi.openCertificate")
    /// Opens the "Fix It" check-up screen.
    static let mochiOpenFixIt = Notification.Name("mochi.openFixIt")
    /// Home asks the tab bar to install the new MochiLoad version.
    static let mochiUpdateMochiLoad = Notification.Name("mochi.updateMochiLoad")
}

enum MochiAutomation
{
    static let autoRefreshOnOpenKey = "mochi.autoRefreshOnOpen"

    /// Refresh apps that expire within 2 days whenever MochiLoad is opened. On by default.
    static var autoRefreshOnOpen: Bool {
        get { UserDefaults.standard.object(forKey: autoRefreshOnOpenKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoRefreshOnOpenKey) }
    }
}

struct MochiHomeApp: Identifiable
{
    let id: String
    let name: String
    let refreshedDate: Date
    let expirationDate: Date

    var secondsLeft: TimeInterval { self.expirationDate.timeIntervalSinceNow }

    /// 1 = just refreshed, 0 = expired.
    var fractionLeft: Double {
        let total = self.expirationDate.timeIntervalSince(self.refreshedDate)
        guard total > 0 else { return 0 }
        return min(max(self.secondsLeft / total, 0), 1)
    }

    var color: Color {
        switch self.secondsLeft
        {
        case ..<(60 * 60 * 24): return MochiColors.error
        case ..<(60 * 60 * 24 * 3): return MochiColors.warning
        default: return MochiColors.ok
        }
    }

    var timeLeftText: String {
        let seconds = self.secondsLeft
        if seconds <= 0 { return NSLocalizedString("Expired", comment: "") }
        let days = Int(seconds / 86400)
        if days >= 1
        {
            return days == 1 ? NSLocalizedString("1 day left", comment: "") : String(format: NSLocalizedString("%d days left", comment: ""), days)
        }
        let hours = max(Int(seconds / 3600), 1)
        return hours == 1 ? NSLocalizedString("1 hour left", comment: "") : String(format: NSLocalizedString("%d hours left", comment: ""), hours)
    }
}

@MainActor
final class MochiHomeViewModel: ObservableObject
{
    @Published var accountName: String?
    @Published var isPaired = false
    /// nil while checking.
    @Published var isConnected: Bool?
    @Published var apps: [MochiHomeApp] = []
    /// App icons by bundle ID, loaded once.
    @Published var icons: [String: UIImage] = [:]
    /// Other MochiLoad copies on this iPhone (names), to offer deleting them.
    @Published var oldCopyCount = 0
    @Published var oldCopyNames = ""
    /// Apps still signed with the Apple ID although a paid certificate could sign them.
    @Published var appsToMove: [String] = []
    @Published var certificate: MochiPaidCertificate.Summary?

    private var connectionTask: Task<Void, Never>?

    func reload()
    {
        self.isPaired = PairingFileManager.shared.fetchPairingFile() != nil

        if DatabaseManager.shared.isStarted
        {
            let context = DatabaseManager.shared.viewContext
            if let account = DatabaseManager.shared.activeAccount(in: context)
            {
                self.accountName = account.firstName.isEmpty ? account.appleID : account.firstName
            }
            else
            {
                self.accountName = nil
            }

            MochiSelfUpdater.shared.reloadAvailableVersion()
            MochiAppUpdater.shared.reload()

            let allActive = InstalledApp.fetchActiveApps(in: context)
            let oldCopies = MochiOldCopies.all(in: context)
            self.oldCopyCount = oldCopies.count
            self.oldCopyNames = oldCopies.map { $0.mochiIsAppleIDLeftover ? String(format: NSLocalizedString("%@ (Apple ID)", comment: ""), $0.name) : $0.name }.joined(separator: ", ")
            self.certificate = MochiPaidCertificate.isEnabled ? MochiPaidCertificate.summary : nil
            self.appsToMove = MochiCertificateMigration.appsToMove(in: context).map { $0.name }
            let installedApps = allActive.filter { !$0.mochiIsOldCopy }
            self.apps = installedApps
                .map { MochiHomeApp(id: $0.bundleIdentifier, name: $0.name, refreshedDate: $0.refreshedDate, expirationDate: $0.expirationDate) }
                .sorted { $0.expirationDate < $1.expirationDate }

            for installedApp in installedApps where self.icons[installedApp.bundleIdentifier] == nil
            {
                let bundleID = installedApp.bundleIdentifier
                Task { [weak self] in
                    if let icon = try? await installedApp.loadIcon()
                    {
                        self?.icons[bundleID] = icon
                    }
                }
            }
        }

        self.connectionTask?.cancel()
        guard self.isPaired else {
            self.isConnected = false
            return
        }
        self.connectionTask = Task { [weak self] in
            do
            {
                try await ensureMinimuxerReady()
                if !Task.isCancelled { self?.isConnected = true }
            }
            catch
            {
                if !Task.isCancelled { self?.isConnected = false }
            }
        }
    }

    var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let base: String
        switch hour
        {
        case 5..<12: base = NSLocalizedString("Good morning", comment: "")
        case 12..<18: base = NSLocalizedString("Good afternoon", comment: "")
        default: base = NSLocalizedString("Good evening", comment: "")
        }
        if let name = self.accountName, !name.contains("@") { return base + ", " + name }
        return base
    }

    var isReady: Bool { self.accountName != nil && self.isPaired && self.isConnected == true }
}

struct MochiHomeView: View
{
    @StateObject private var model = MochiHomeViewModel()
    @ObservedObject private var updater = MochiSelfUpdater.shared
    @ObservedObject private var appUpdater = MochiAppUpdater.shared
    @Environment(\.scenePhase) private var scenePhase

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    // Refresh state for the cat.
    @State private var isRefreshing = false
    @State private var refreshProgress: Double = 0
    @State private var justFinished = false
    @State private var confettiTrigger = 0
    @State private var progressObservation: NSKeyValueObservation?

    var body: some View {
        ZStack {
            MochiAuroraBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    Text(self.model.greeting)
                        .font(.mochiBody(15, .medium))
                        .foregroundColor(MochiColors.mutedText)
                        .padding(.top, 4)

                    if let version = self.updater.availableVersion
                    {
                        self.updateCard(version: version)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    self.heroCard
                        .mochiAppear(delay: 0.05)

                    if !self.appUpdater.pendingNames.isEmpty
                    {
                        self.appUpdatesCard
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if self.model.oldCopyCount > 0
                    {
                        self.oldCopiesCard
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let certificate = self.model.certificate
                    {
                        self.certificateCard(certificate)
                            .mochiAppear(delay: 0.07)
                    }

                    if !self.model.appsToMove.isEmpty
                    {
                        self.moveAppsCard
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    self.fixItButton
                        .mochiAppear(delay: 0.09)

                    Text(NSLocalizedString("Setup", comment: "")).mochiSectionLabel()
                        .mochiAppear(delay: 0.12)
                    self.setupCard
                        .mochiAppear(delay: 0.15)

                    if !self.model.apps.isEmpty
                    {
                        Text(NSLocalizedString("Your apps", comment: "")).mochiSectionLabel()
                            .mochiAppear(delay: 0.2)
                        self.appsCard
                            .mochiAppear(delay: 0.24)
                    }

                    Text(NSLocalizedString("Quick answers", comment: "")).mochiSectionLabel()
                        .mochiAppear(delay: 0.3)
                    MochiLearnCards()
                        .mochiAppear(delay: 0.34)

                    MochiPhotoCard()
                        .mochiAppear(delay: 0.38)

                    MochiShareCard()
                        .mochiAppear(delay: 0.42)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }

            MochiConfetti(trigger: self.confettiTrigger)
                .ignoresSafeArea()
        }
        .navigationTitle(NSLocalizedString("Home", comment: ""))
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: self.updater.availableVersion)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: self.model.oldCopyCount)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: self.model.appsToMove)
        .onAppear {
            self.model.reload()
            Task { await self.updater.checkForUpdate() }
        }
        .onReceive(self.timer) { _ in self.model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiAccountChanged)) { _ in self.model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiOldCopiesChanged)) { _ in self.model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiCertificateChanged)) { _ in self.model.reload() }
        .onChange(of: self.scenePhase) { phase in
            if phase == .active { self.model.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiRefreshStarted)) { notification in
            self.justFinished = false
            self.refreshProgress = 0
            withAnimation(.spring()) { self.isRefreshing = true }
            if let progress = notification.object as? Progress
            {
                self.progressObservation = progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
                    let fraction = progress.fractionCompleted
                    DispatchQueue.main.async { self.refreshProgress = fraction }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiRefreshFinished)) { notification in
            self.progressObservation?.invalidate()
            self.progressObservation = nil
            let failed = (notification.userInfo?["failedCount"] as? Int) ?? 0
            withAnimation(.spring()) {
                self.isRefreshing = false
                self.justFinished = failed == 0
            }
            if failed == 0 { self.confettiTrigger += 1 }
            self.model.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                withAnimation(.easeInOut) { self.justFinished = false }
            }
        }
    }

    /// MochiWare-style status pill above the hero title.
    private var heroBadge: some View {
        let mood = self.mascotMood
        let (text, color): (String, Color) = {
            switch mood
            {
            case .working: return (NSLocalizedString("Refreshing", comment: ""), MochiColors.lavender)
            case .celebrating: return (NSLocalizedString("Done", comment: ""), MochiColors.ok)
            case .worried: return (NSLocalizedString("Needs refresh", comment: ""), MochiColors.warning)
            case .sleeping: return (NSLocalizedString("All good", comment: ""), MochiColors.ok)
            case .awake: return (NSLocalizedString("Setup", comment: ""), MochiColors.pink)
            }
        }()
        return MochiBadge(text: text, color: color)
    }

    private var mascotMood: MochiMascotMood {
        if self.isRefreshing { return .working }
        if self.justFinished { return .celebrating }
        guard let next = self.model.apps.first else { return self.model.isReady ? .sleeping : .awake }
        return next.secondsLeft < 60 * 60 * 24 * 2 ? .worried : .sleeping
    }

    // MARK: - Hero

    private var heroCard: some View
    {
        let next = self.model.apps.first

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 18) {
                MochiCatMascot(mood: self.mascotMood, progress: self.refreshProgress, size: 88)

                VStack(alignment: .leading, spacing: 4) {
                    self.heroBadge
                    Text(self.heroTitle)
                        .font(.mochiTitle(22, .bold))
                        .foregroundColor(MochiColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(self.heroSubtitle)
                        .font(.mochiBody(15))
                        .foregroundColor(MochiColors.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !self.model.apps.isEmpty
            {
                SwiftUI.Button {
                    MochiHaptics.tap()
                    NotificationCenter.default.post(name: .mochiRefreshAllApps, object: nil)
                } label: {
                    Label(NSLocalizedString("Refresh All Apps", comment: ""), systemImage: "arrow.clockwise")
                }
                .buttonStyle(MochiPrimaryButtonStyle(isEnabled: self.model.isConnected == true))
                .disabled(self.model.isConnected != true)

                if self.model.isConnected != true
                {
                    Text(NSLocalizedString("Turn on LocalDevVPN first, then come back here.", comment: ""))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.warning)
                }
            }
        }
        .padding(20)
        .mochiGlass(cornerRadius: 26)
    }

    private var heroSymbol: String {
        guard let next = self.model.apps.first else { return self.model.isReady ? "checkmark" : "sparkles" }
        return next.secondsLeft < 60 * 60 * 24 * 2 ? "exclamationmark" : "checkmark"
    }

    private var heroTitle: String {
        if self.isRefreshing { return NSLocalizedString("Refreshing your apps…", comment: "") }
        if self.justFinished { return NSLocalizedString("All refreshed!", comment: "") }
        guard let next = self.model.apps.first else {
            return self.model.isReady ? NSLocalizedString("You're all set", comment: "") : NSLocalizedString("Let's get you set up", comment: "")
        }
        if next.secondsLeft <= 0 { return NSLocalizedString("Refresh needed", comment: "") }
        if next.secondsLeft < 60 * 60 * 24 * 2 { return NSLocalizedString("Refresh soon", comment: "") }
        return NSLocalizedString("All apps are working", comment: "")
    }

    private var heroSubtitle: String {
        if self.isRefreshing
        {
            return String(format: NSLocalizedString("%d%% done. Keep LocalDevVPN on.", comment: ""), Int((self.refreshProgress * 100).rounded()))
        }
        if self.justFinished { return NSLocalizedString("Good for another 7 days.", comment: "") }
        guard let next = self.model.apps.first else {
            return self.model.isReady
                ? NSLocalizedString("Install apps from Browse, or open an IPA file.", comment: "")
                : NSLocalizedString("Finish the steps below. It only takes a few minutes.", comment: "")
        }
        if next.secondsLeft <= 0
        {
            return String(format: NSLocalizedString("%@ stopped opening. Tap Refresh All Apps to fix it.", comment: ""), next.name)
        }
        return String(format: NSLocalizedString("%@ expires first: %@.", comment: ""), next.name, next.timeLeftText.lowercased())
    }

    // MARK: - Update

    private func updateCard(version: String) -> some View
    {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: self.updater.isUpdating ? "arrow.down.circle" : "sparkles")
                    .font(.mochiBody(20, .semibold))
                    .foregroundColor(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.accentColor.opacity(0.18)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(self.updater.isUpdating
                         ? NSLocalizedString("Updating MochiLoad…", comment: "")
                         : NSLocalizedString("MochiLoad update ready", comment: ""))
                        .font(.mochiTitle(16, .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(self.updater.isUpdating
                         ? NSLocalizedString("It closes by itself when done. Open it again from the notification.", comment: "")
                         : String(format: NSLocalizedString("Version %@. Your apps and sign-in stay.", comment: ""), version))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if !self.updater.isUpdating
                {
                    SwiftUI.Button {
                        NotificationCenter.default.post(name: .mochiUpdateMochiLoad, object: nil)
                    } label: {
                        Text(NSLocalizedString("Update", comment: ""))
                            .font(.mochiBody(14, .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundColor(MochiColors.ink)
                    }
                    .buttonStyle(.plain)
                }
            }

            if self.updater.isUpdating
            {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule().fill(Color.accentColor)
                            .frame(width: max(geometry.size.width * self.updater.progress, 8))
                            .animation(.easeOut(duration: 0.3), value: self.updater.progress)
                    }
                }
                .frame(height: 6)
            }
            else if self.model.isConnected != true
            {
                Text(NSLocalizedString("Turn on LocalDevVPN first, then tap Update.", comment: ""))
                    .font(.mochiBody(13))
                    .foregroundColor(MochiColors.warning)
            }
        }
        .padding(16)
        .mochiGlass(cornerRadius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.accentColor.opacity(0.6), lineWidth: 1.5))
    }

    // MARK: - Setup

    private var appUpdatesCard: some View
    {
        let names = self.appUpdater.pendingNames
        return HStack(spacing: 14) {
            Image(systemName: "arrow.down.app.fill")
                .font(.mochiBody(20, .semibold))
                .foregroundColor(MochiColors.ok)
                .frame(width: 40, height: 40)
                .background(Circle().fill(MochiColors.ok.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(names.count == 1
                     ? NSLocalizedString("1 app update", comment: "")
                     : String(format: NSLocalizedString("%d app updates", comment: ""), names.count))
                    .font(.mochiTitle(16, .semibold))
                    .foregroundColor(MochiColors.text)
                Text(names.joined(separator: ", "))
                    .font(.mochiBody(13))
                    .foregroundColor(MochiColors.mutedText)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if self.appUpdater.isUpdating
            {
                ProgressView().tint(.white)
            }
            else
            {
                SwiftUI.Button {
                    MochiHaptics.tap()
                    NotificationCenter.default.post(name: .mochiUpdateAllApps, object: nil)
                } label: {
                    Text(NSLocalizedString("Update All", comment: ""))
                        .font(.mochiBody(14, .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(MochiColors.ok))
                        .foregroundColor(MochiColors.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .mochiGlass(cornerRadius: 22)
    }

    private var oldCopiesCard: some View
    {
        HStack(spacing: 14) {
            Image(systemName: "square.on.square.dashed")
                .font(.mochiBody(19, .semibold))
                .foregroundColor(MochiColors.warning)
                .frame(width: 40, height: 40)
                .background(Circle().fill(MochiColors.warning.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(self.model.oldCopyCount == 1 ? NSLocalizedString("An old copy is still installed", comment: "") : String(format: NSLocalizedString("%d old copies are still installed", comment: ""), self.model.oldCopyCount))
                    .font(.mochiTitle(16, .semibold))
                    .foregroundColor(MochiColors.text)
                Text(self.model.oldCopyNames.isEmpty
                     ? NSLocalizedString("You only need the new one. Delete the old copy?", comment: "")
                     : String(format: NSLocalizedString("%@ — you have the new one now. Delete the old?", comment: ""), self.model.oldCopyNames))
                    .font(.mochiBody(13))
                    .foregroundColor(MochiColors.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            SwiftUI.Button {
                MochiHaptics.tap()
                Task { @MainActor in
                    await MochiOldCopies.deleteAll(presenter: UIApplication.shared.topViewController())
                    self.model.reload()
                }
            } label: {
                Text(NSLocalizedString("Delete", comment: ""))
                    .font(.mochiBody(14, .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(MochiColors.warning))
                    .foregroundColor(MochiColors.ink)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .mochiGlass(cornerRadius: 22)
    }

    private var moveAppsCard: some View
    {
        HStack(spacing: 14) {
            Image(systemName: "arrow.right.circle.fill")
                .font(.mochiBody(19, .semibold))
                .foregroundColor(MochiColors.lavender)
                .frame(width: 40, height: 40)
                .background(Circle().fill(MochiColors.lavender.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString("Still on your Apple ID", comment: ""))
                    .font(.mochiTitle(16, .semibold))
                    .foregroundColor(MochiColors.text)
                Text(String(format: NSLocalizedString("%@ — move to your certificate so they never expire in 7 days.", comment: ""), self.model.appsToMove.joined(separator: ", ")))
                    .font(.mochiBody(13))
                    .foregroundColor(MochiColors.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            SwiftUI.Button {
                MochiHaptics.tap()
                MochiCertificateMigration.moveAll(presenter: UIApplication.shared.topViewController())
            } label: {
                Text(NSLocalizedString("Move", comment: ""))
                    .font(.mochiBody(14, .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(MochiColors.gradient))
                    .foregroundColor(MochiColors.ink)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .mochiGlass(cornerRadius: 22)
    }

    private func certificateCard(_ certificate: MochiPaidCertificate.Summary) -> some View
    {
        let days = Calendar.current.dateComponents([.day], from: Date(), to: certificate.expirationDate).day ?? 0
        let color = days < 0 ? MochiColors.error : (days <= 14 ? MochiColors.warning : MochiColors.ok)
        return SwiftUI.Button {
            MochiHaptics.tap()
            NotificationCenter.default.post(name: .mochiOpenCertificate, object: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: days < 0 ? "xmark.seal.fill" : "checkmark.seal.fill")
                    .font(.mochiBody(17, .semibold))
                    .foregroundColor(color)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(color.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(days < 0 ? NSLocalizedString("Your certificate expired", comment: "") : NSLocalizedString("Signing with your certificate", comment: ""))
                        .font(.mochiBody(15, .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(days < 0
                         ? NSLocalizedString("Tap to add a new one or turn it off.", comment: "")
                         : String(format: NSLocalizedString("%@ · %d days left · no 7-day limit", comment: ""), certificate.teamName, days))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.mochiBody(13, .semibold))
                    .foregroundColor(MochiColors.mutedText)
            }
            .padding(14)
            .mochiGlass(cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }

    private var fixItButton: some View
    {
        SwiftUI.Button {
            MochiHaptics.tap()
            NotificationCenter.default.post(name: .mochiOpenFixIt, object: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "stethoscope")
                    .font(.mochiBody(17, .semibold))
                    .foregroundColor(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.accentColor.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(NSLocalizedString("Something not working?", comment: ""))
                        .font(.mochiBody(15, .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Tap to check everything and fix it.", comment: ""))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.mochiBody(13, .semibold))
                    .foregroundColor(MochiColors.mutedText)
            }
            .padding(14)
            .mochiGlass(cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }

    private var setupCard: some View
    {
        VStack(spacing: 0) {
            self.setupRow(icon: "person.crop.circle",
                          title: NSLocalizedString("Apple ID", comment: ""),
                          detail: self.model.accountName.map { String(format: NSLocalizedString("Signed in as %@", comment: ""), $0) }
                              ?? NSLocalizedString("Sign in so MochiLoad can sign your apps.", comment: ""),
                          isDone: self.model.accountName != nil,
                          actionTitle: NSLocalizedString("Sign In", comment: "")) {
                NotificationCenter.default.post(name: .mochiSignIn, object: nil)
            }

            Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

            self.setupRow(icon: "link",
                          title: NSLocalizedString("Paired with this iPhone", comment: ""),
                          detail: self.model.isPaired
                              ? NSLocalizedString("Done. You only do this once.", comment: "")
                              : NSLocalizedString("Lets MochiLoad install apps without a computer.", comment: ""),
                          isDone: self.model.isPaired,
                          actionTitle: NSLocalizedString("Pair", comment: "")) {
                NotificationCenter.default.post(name: .mochiOpenPairing, object: nil)
            }

            Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

            self.setupRow(icon: "network",
                          title: NSLocalizedString("LocalDevVPN connected", comment: ""),
                          detail: self.connectionDetail,
                          isDone: self.model.isConnected == true,
                          isChecking: self.model.isPaired && self.model.isConnected == nil,
                          actionTitle: nil,
                          action: nil)
        }
        .mochiGlass(cornerRadius: 22)
    }

    private var connectionDetail: String {
        switch self.model.isConnected
        {
        case .some(true): return NSLocalizedString("Ready to install and refresh.", comment: "")
        case .some(false) where !self.model.isPaired: return NSLocalizedString("Pair first, then turn on LocalDevVPN.", comment: "")
        case .some(false): return NSLocalizedString("Open LocalDevVPN and tap Connect. Keep it on while installing.", comment: "")
        case .none: return NSLocalizedString("Checking…", comment: "")
        }
    }

    private func setupRow(icon: String, title: String, detail: String, isDone: Bool, isChecking: Bool = false,
                          actionTitle: String?, action: (() -> Void)?) -> some View
    {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(isDone ? MochiColors.ok.opacity(0.18) : Color.white.opacity(0.08))
                if isChecking
                {
                    ProgressView().scaleEffect(0.7)
                }
                else
                {
                    Image(systemName: isDone ? "checkmark" : icon)
                        .font(.mochiBody(15, .bold))
                        .foregroundColor(isDone ? MochiColors.ok : MochiColors.mutedText)
                }
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.mochiTitle(16, .semibold))
                    .foregroundColor(MochiColors.text)
                Text(detail)
                    .font(.mochiBody(13))
                    .foregroundColor(MochiColors.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if !isDone, let actionTitle, let action
            {
                SwiftUI.Button(action: action) {
                    Text(actionTitle)
                        .font(.mochiBody(14, .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundColor(MochiColors.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Apps

    private var appsCard: some View
    {
        VStack(spacing: 0) {
            ForEach(Array(self.model.apps.enumerated()), id: \.element.id) { index, app in
                if index > 0
                {
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 66)
                }
                HStack(spacing: 14) {
                    Group {
                        if let icon = self.model.icons[app.id]
                        {
                            Image(uiImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                        else
                        {
                            Text(String(app.name.prefix(1)).uppercased())
                                .font(.mochiTitle(18, .bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(LinearGradient(colors: [Color.accentColor, app.color.opacity(0.8)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(app.name)
                                .font(.mochiBody(15, .semibold))
                                .foregroundColor(MochiColors.text)
                                .lineLimit(1)
                            Spacer()
                            Text(app.timeLeftText)
                                .font(.mochiTitle(13, .semibold))
                                .foregroundColor(app.color)
                        }
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(app.color)
                                    .frame(width: max(geometry.size.width * app.fractionLeft, 6))
                            }
                        }
                        .frame(height: 6)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
        }
        .mochiGlass(cornerRadius: 22)
    }
}

/// Wraps Home for the UIKit tab bar.
enum MochiHomeTab
{
    @MainActor
    static func makeNavigationController() -> UINavigationController
    {
        let hosting = UIHostingController(rootView: MochiHomeView())
        hosting.view.backgroundColor = UIColor(red: 11/255, green: 10/255, blue: 18/255, alpha: 1)
        let navigationController = UINavigationController(rootViewController: hosting)
        navigationController.navigationBar.prefersLargeTitles = true
        navigationController.overrideUserInterfaceStyle = .dark
        navigationController.tabBarItem = UITabBarItem(title: NSLocalizedString("Home", comment: ""),
                                                       image: UIImage(systemName: "house"),
                                                       selectedImage: UIImage(systemName: "house.fill"))
        return navigationController
    }
}
