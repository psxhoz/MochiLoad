//
//  MochiFixItView.swift
//  MochiLoad
//
//  "Fix It": one screen that checks everything MochiLoad needs and offers a one-tap fix (or a plain
//  instruction) for each problem. Also shows Apple's free-account limits in plain words.
//

import SwiftUI
import UIKit
import UserNotifications
import Minimuxer

struct MochiCheck: Identifiable, Equatable
{
    enum Status: Equatable { case checking, good, warning, problem }
    enum Fix: Equatable { case none, signIn, pair, openVPN, installVPN, openSettings, openWiFi, refreshAll, notifications, myApps, certificate }

    let id: String
    var title: String
    var detail: String
    var status: Status
    var fix: Fix = .none
    var fixTitle: String = ""
}

struct MochiLimits: Equatable
{
    var isFreeAccount = true
    var appSlotsUsed = 0
    var appSlotsTotal = 3
    var appIDsUsed = 0
    var appIDsTotal = 10
    var nextAppIDFreesUp: Date?
}

@MainActor
final class MochiFixItModel: ObservableObject
{
    @Published var checks: [MochiCheck] = []
    @Published var limits = MochiLimits()
    @Published var isChecking = false

    private static let vpnConnectURL = URL(string: "localdevvpn://enable?scheme=sidestore")!
    private static let vpnSchemeURL = URL(string: "localdevvpn://")!
    private static let vpnAppStoreURL = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!

    var problemCount: Int { self.checks.filter { $0.status == .problem }.count }

    func run() async
    {
        guard !self.isChecking else { return }
        self.isChecking = true
        defer { self.isChecking = false }

        var checks: [MochiCheck] = []
        let context = DatabaseManager.shared.isStarted ? DatabaseManager.shared.viewContext : nil

        // 1. Apple ID
        let account = context.flatMap { DatabaseManager.shared.activeAccount(in: $0) }
        if let account
        {
            checks.append(MochiCheck(id: "account", title: NSLocalizedString("Signed in", comment: ""),
                                     detail: account.appleID, status: .good))
        }
        else
        {
            checks.append(MochiCheck(id: "account", title: NSLocalizedString("Not signed in", comment: ""),
                                     detail: NSLocalizedString("MochiLoad needs your Apple ID to sign apps.", comment: ""),
                                     status: .problem, fix: .signIn, fixTitle: NSLocalizedString("Sign In", comment: "")))
        }

        // 2. Pairing
        let isPaired = PairingFileManager.shared.fetchPairingFile() != nil
        if isPaired
        {
            checks.append(MochiCheck(id: "pairing", title: NSLocalizedString("iPhone paired", comment: ""),
                                     detail: NSLocalizedString("Only needed once.", comment: ""), status: .good))
        }
        else
        {
            checks.append(MochiCheck(id: "pairing", title: NSLocalizedString("iPhone not paired", comment: ""),
                                     detail: NSLocalizedString("Pairing lets MochiLoad install apps. Connect to Wi-Fi first.", comment: ""),
                                     status: .problem, fix: .pair, fixTitle: NSLocalizedString("Pair Now", comment: "")))
        }

        // 3. LocalDevVPN
        if isPaired
        {
            checks.append(MochiCheck(id: "vpn", title: NSLocalizedString("Checking LocalDevVPN…", comment: ""), detail: "", status: .checking))
            self.checks = checks

            let connected = await Self.isConnected()
            checks.removeLast()
            if connected
            {
                checks.append(MochiCheck(id: "vpn", title: NSLocalizedString("LocalDevVPN connected", comment: ""),
                                         detail: NSLocalizedString("MochiLoad can install and refresh.", comment: ""), status: .good))
            }
            else if UIApplication.shared.canOpenURL(Self.vpnSchemeURL)
            {
                checks.append(MochiCheck(id: "vpn", title: NSLocalizedString("LocalDevVPN is off", comment: ""),
                                         detail: NSLocalizedString("Turn it on, then come back. It can stay on all the time.", comment: ""),
                                         status: .problem, fix: .openVPN, fixTitle: NSLocalizedString("Turn On", comment: "")))
            }
            else
            {
                checks.append(MochiCheck(id: "vpn", title: NSLocalizedString("LocalDevVPN not installed", comment: ""),
                                         detail: NSLocalizedString("It's free on the App Store and lets MochiLoad talk to your iPhone.", comment: ""),
                                         status: .problem, fix: .installVPN, fixTitle: NSLocalizedString("Get It", comment: "")))
            }
        }

        // 4. Wi-Fi (pairing needs it; with a Remote Pairing file, installing does too)
        let onWiFi = minimuxer.network.isWifiSatisfied
        let needsWiFi = !isPaired || minimuxer.core.pairingFileType == .rppairing
        if onWiFi
        {
            checks.append(MochiCheck(id: "wifi", title: NSLocalizedString("On Wi-Fi", comment: ""), detail: "", status: .good))
        }
        else if needsWiFi
        {
            checks.append(MochiCheck(id: "wifi", title: NSLocalizedString("Not on Wi-Fi", comment: ""),
                                     detail: isPaired
                                        ? NSLocalizedString("This iPhone was paired in Settings, which only works on Wi-Fi. Connect to Wi-Fi or a hotspot to install or refresh.", comment: "")
                                        : NSLocalizedString("Pairing only works on Wi-Fi. A hotspot from another phone works too.", comment: ""),
                                     status: .warning, fix: .openWiFi, fixTitle: NSLocalizedString("Wi-Fi Settings", comment: "")))
        }
        else
        {
            checks.append(MochiCheck(id: "wifi", title: NSLocalizedString("On cellular data", comment: ""),
                                     detail: NSLocalizedString("That's fine with your pairing.", comment: ""), status: .good))
        }

        // 5. Apps expiring
        if let context
        {
            let soon = Date().addingTimeInterval(2 * 24 * 60 * 60)
            let apps = InstalledApp.fetchActiveApps(in: context)
            let expiring = apps.filter { $0.expirationDate < soon }
            if expiring.isEmpty
            {
                checks.append(MochiCheck(id: "expiry", title: NSLocalizedString("Apps are fresh", comment: ""),
                                         detail: apps.isEmpty ? NSLocalizedString("No apps installed yet.", comment: "") : NSLocalizedString("Nothing expires in the next 2 days.", comment: ""),
                                         status: .good))
            }
            else
            {
                let names = expiring.map(\.name).joined(separator: ", ")
                checks.append(MochiCheck(id: "expiry", title: NSLocalizedString("Apps need a refresh", comment: ""),
                                         detail: names, status: .problem, fix: .refreshAll, fixTitle: NSLocalizedString("Refresh", comment: "")))
            }
        }

        // 6. How apps are signed
        if let summary = MochiPaidCertificate.summary
        {
            if summary.expirationDate <= Date()
            {
                checks.append(MochiCheck(id: "signing", title: NSLocalizedString("Your certificate expired", comment: ""),
                                         detail: NSLocalizedString("Apps signed with it stop opening. Remove it to go back to your Apple ID, or add a new one.", comment: ""),
                                         status: .problem, fix: .certificate, fixTitle: NSLocalizedString("Fix", comment: "")))
            }
            else
            {
                let days = Int(summary.expirationDate.timeIntervalSinceNow / 86400)
                checks.append(MochiCheck(id: "signing", title: NSLocalizedString("Signing with your certificate", comment: ""),
                                         detail: String(format: NSLocalizedString("%d days left · %@", comment: ""), days, summary.teamName),
                                         status: days < 14 ? .warning : .good, fix: .certificate, fixTitle: NSLocalizedString("Manage", comment: "")))
            }
        }
        else
        {
            checks.append(MochiCheck(id: "signing", title: NSLocalizedString("Signing with your Apple ID", comment: ""),
                                     detail: NSLocalizedString("Free: apps last 7 days. Have a paid certificate? Add it for longer.", comment: ""),
                                     status: .good, fix: .certificate, fixTitle: NSLocalizedString("Add", comment: "")))
        }

        // MochiLoad's own updates
        if let context, let running = MochiRunningSignature.current,
           case .blocked = MochiRunningSignature.selfUpdatePlan(appleIDTeamID: DatabaseManager.shared.activeTeam(in: context)?.identifier)
        {
            checks.append(MochiCheck(id: "selfupdate", title: NSLocalizedString("MochiLoad can't update itself yet", comment: ""),
                                     detail: String(format: NSLocalizedString("It was installed with another certificate (%@). Add that certificate here and updates work again.", comment: ""), running.teamName),
                                     status: .problem, fix: .certificate, fixTitle: NSLocalizedString("Add", comment: "")))
        }

        // 7. Notifications
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .denied
        {
            checks.append(MochiCheck(id: "notifications", title: NSLocalizedString("Notifications are off", comment: ""),
                                     detail: NSLocalizedString("You won't be told when apps are about to expire.", comment: ""),
                                     status: .warning, fix: .notifications, fixTitle: NSLocalizedString("Turn On", comment: "")))
        }
        else
        {
            checks.append(MochiCheck(id: "notifications", title: NSLocalizedString("Notifications on", comment: ""), detail: "", status: .good))
        }

        // 8. Background App Refresh
        if UIApplication.shared.backgroundRefreshStatus != .available
        {
            checks.append(MochiCheck(id: "background", title: NSLocalizedString("Background App Refresh is off", comment: ""),
                                     detail: NSLocalizedString("MochiLoad can't refresh apps on its own while closed. Turn it on in Settings → General → Background App Refresh.", comment: ""),
                                     status: .warning, fix: .openSettings, fixTitle: NSLocalizedString("Settings", comment: "")))
        }
        else
        {
            checks.append(MochiCheck(id: "background", title: NSLocalizedString("Background refresh on", comment: ""), detail: "", status: .good))
        }

        self.checks = checks
        self.limits = Self.loadLimits()
    }

    private static func isConnected() async -> Bool
    {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do { try await ensureMinimuxerReady(); return true } catch { return false }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    static func loadLimits() -> MochiLimits
    {
        var limits = MochiLimits()
        guard DatabaseManager.shared.isStarted else { return limits }
        let context = DatabaseManager.shared.viewContext
        guard let team = DatabaseManager.shared.activeTeam(in: context) else { return limits }

        limits.isFreeAccount = team.type == .free
        limits.appSlotsTotal = UserDefaults.standard.activeAppsLimit ?? InstalledApp.freeAccountActiveAppsLimit
        limits.appSlotsUsed = InstalledApp.fetchActiveApps(in: context)
            .filter { ($0.team?.type ?? .free) == .free }
            .map(\.requiredActiveSlots).reduce(0, +)

        let now = Date()
        let activeIDs = team.appIDs.filter { ($0.expirationDate ?? .distantFuture) > now }
        limits.appIDsTotal = Team.maximumFreeAppIDs
        limits.appIDsUsed = activeIDs.count
        limits.nextAppIDFreesUp = activeIDs.compactMap(\.expirationDate).min()
        return limits
    }

    func perform(_ fix: MochiCheck.Fix)
    {
        MochiHaptics.tap()
        switch fix
        {
        case .none: break
        case .signIn: NotificationCenter.default.post(name: .mochiOpenSettings, object: nil)
        case .pair: NotificationCenter.default.post(name: .mochiOpenPairing, object: nil)
        case .refreshAll: NotificationCenter.default.post(name: .mochiRefreshAllApps, object: nil)
        case .myApps: NotificationCenter.default.post(name: .mochiOpenMyApps, object: nil)
        case .certificate: NotificationCenter.default.post(name: .mochiOpenCertificate, object: nil)
        case .openVPN: UIApplication.shared.open(Self.vpnConnectURL)
        case .installVPN: UIApplication.shared.open(Self.vpnAppStoreURL)
        case .openSettings: UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        case .notifications: WirelessPairViewModel.openNotificationSettings()
        case .openWiFi:
            let settingsURL = URL(string: UIApplication.openSettingsURLString)!
            if let wifiURL = URL(string: "App-prefs:WIFI")
            {
                UIApplication.shared.open(wifiURL) { opened in
                    if !opened { UIApplication.shared.open(settingsURL) }
                }
            }
        }
    }
}

struct MochiFixItView: View
{
    @StateObject private var model = MochiFixItModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            MochiAuroraBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    self.summary
                        .mochiAppear(delay: 0.02)

                    Text(NSLocalizedString("Checks", comment: "")).mochiSectionLabel()
                    VStack(spacing: 0) {
                        ForEach(Array(self.model.checks.enumerated()), id: \.element.id) { index, check in
                            if index > 0 { Divider().background(Color.white.opacity(0.08)) }
                            self.row(check)
                        }
                        if self.model.checks.isEmpty
                        {
                            ForEach(0..<4, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06))
                                    .frame(height: 44).padding(.vertical, 8).mochiShimmer()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .mochiGlass(cornerRadius: 22)
                    .mochiAppear(delay: 0.08)

                    if self.model.limits.isFreeAccount
                    {
                        Text(NSLocalizedString("Free Apple ID limits", comment: "")).mochiSectionLabel()
                        MochiLimitsCard(limits: self.model.limits)
                            .mochiAppear(delay: 0.14)
                    }
                }
                .padding(20)
            }
            .refreshable { await self.model.run() }
        }
        .navigationTitle(NSLocalizedString("Fix It", comment: ""))
        .environment(\.colorScheme, .dark)
        .task { await self.model.run() }
        .onChange(of: self.scenePhase) { phase in
            if phase == .active { Task { await self.model.run() } }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: self.model.checks)
    }

    private var summary: some View {
        HStack(spacing: 16) {
            MochiCatMascot(mood: self.model.isChecking ? .working : (self.model.problemCount == 0 ? .sleeping : .worried),
                           progress: 0.3, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(self.model.isChecking && self.model.checks.isEmpty
                     ? NSLocalizedString("Checking everything…", comment: "")
                     : (self.model.problemCount == 0
                        ? NSLocalizedString("Everything looks good", comment: "")
                        : (self.model.problemCount == 1
                           ? NSLocalizedString("1 thing to fix", comment: "")
                           : String(format: NSLocalizedString("%d things to fix", comment: ""), self.model.problemCount))))
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundColor(MochiColors.text)
                Text(NSLocalizedString("Tap a button to fix each one. Pull down to check again.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(MochiColors.mutedText)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mochiGlass(cornerRadius: 24)
    }

    private func row(_ check: MochiCheck) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                switch check.status
                {
                case .checking: ProgressView().tint(.white)
                case .good: Image(systemName: "checkmark.circle.fill").foregroundColor(Color(hex: 0x5EEAD4))
                case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(MochiColors.warning)
                case .problem: Image(systemName: "xmark.circle.fill").foregroundColor(Color(hex: 0xF87171))
                }
            }
            .font(.system(size: 20))
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(MochiColors.text)
                if !check.detail.isEmpty
                {
                    Text(check.detail)
                        .font(.footnote)
                        .foregroundColor(MochiColors.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if check.fix != .none
            {
                SwiftUI.Button {
                    self.model.perform(check.fix)
                } label: {
                    Text(check.fixTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(check.status == .problem ? Color.accentColor : Color.white.opacity(0.14)))
                        .foregroundColor(check.status == .problem ? MochiColors.ink : MochiColors.text)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
    }
}

struct MochiLimitsCard: View
{
    let limits: MochiLimits

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            self.meter(title: NSLocalizedString("App slots", comment: ""),
                       used: self.limits.appSlotsUsed, total: self.limits.appSlotsTotal,
                       explanation: NSLocalizedString("Apple lets a free Apple ID have 3 sideloaded apps working at once, MochiLoad included.", comment: ""))
            self.meter(title: NSLocalizedString("New apps this week", comment: ""),
                       used: self.limits.appIDsUsed, total: self.limits.appIDsTotal,
                       explanation: self.appIDExplanation)
        }
        .padding(18)
        .mochiGlass(cornerRadius: 22)
    }

    private var appIDExplanation: String {
        var text = NSLocalizedString("Each new app (and each of its extras) uses one of 10 App IDs per week. Refreshing doesn't use any.", comment: "")
        if let date = self.limits.nextAppIDFreesUp, self.limits.appIDsUsed >= self.limits.appIDsTotal
        {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            text += " " + String(format: NSLocalizedString("The next one frees up %@.", comment: ""), formatter.localizedString(for: date, relativeTo: Date()))
        }
        return text
    }

    private func meter(title: String, used: Int, total: Int, explanation: String) -> some View {
        let left = max(total - used, 0)
        let fraction = total > 0 ? min(Double(used) / Double(total), 1) : 0
        let color: Color = left == 0 ? Color(hex: 0xF87171) : (fraction >= 0.7 ? MochiColors.warning : Color(hex: 0x5EEAD4))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(MochiColors.text)
                Spacer()
                Text(String(format: NSLocalizedString("%d of %d left", comment: ""), left, total))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(color)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(color)
                        .frame(width: max(geometry.size.width * fraction, used > 0 ? 8 : 0))
                        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: fraction)
                }
            }
            .frame(height: 8)
            Text(explanation)
                .font(.footnote)
                .foregroundColor(MochiColors.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
