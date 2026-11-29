//
//  MochiSettingsView.swift
//  MochiLoad
//
//  The simple Settings screen: only what a normal person needs. Everything else is automatic,
//  and the old full settings are one tap away under "All Settings" for anyone who wants them.
//

import SwiftUI
import UIKit

extension Notification.Name
{
    static let mochiSignIn = Notification.Name("mochi.signIn")
    static let mochiOpenAllSettings = Notification.Name("mochi.openAllSettings")
    static let mochiAccountChanged = Notification.Name("mochi.accountChanged")
}

struct MochiAppIconChoice: Identifiable, Equatable
{
    var id: String { self.iconName }
    let name: String
    let iconName: String     // alternate icon name ("AppIcon" = the main one)
    let imageName: String    // preview image
}

@MainActor
final class MochiSettingsModel: ObservableObject
{
    @Published var name = ""
    @Published var email = ""
    @Published var isSignedIn = false
    @Published var signingSummary = ""
    @Published var currentIcon: String? = UIApplication.shared.alternateIconName

    let icons: [MochiAppIconChoice] = {
        guard let url = Bundle.main.url(forResource: "AltIcons", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: [[String: String]]]
        else { return [] }
        let entries = (plist["classic"] ?? []) + (plist["modern"] ?? [])
        return entries.compactMap { entry in
            guard let name = entry["name"], let iconName = entry["iconName"], let imageName = entry["imageName"],
                  UIImage(named: imageName) != nil else { return nil }
            return MochiAppIconChoice(name: name.replacingOccurrences(of: " (default)", with: ""), iconName: iconName, imageName: imageName)
        }
    }()

    func reload()
    {
        guard DatabaseManager.shared.isStarted else { return }
        let context = DatabaseManager.shared.viewContext
        if let account = DatabaseManager.shared.activeAccount(in: context)
        {
            self.isSignedIn = true
            let full = "\(account.firstName) \(account.lastName)".trimmingCharacters(in: .whitespaces)
            self.name = full.isEmpty ? account.appleID : full
            self.email = account.appleID
        }
        else
        {
            self.isSignedIn = false
            self.name = ""
            self.email = ""
        }

        if let summary = MochiPaidCertificate.summary, MochiPaidCertificate.isEnabled, summary.expirationDate > Date()
        {
            self.signingSummary = String(format: NSLocalizedString("Paid certificate · until %@", comment: ""),
                                         DateFormatter.localizedString(from: summary.expirationDate, dateStyle: .medium, timeStyle: .none))
        }
        else
        {
            self.signingSummary = NSLocalizedString("Free Apple ID · apps last 7 days", comment: "")
        }
        self.currentIcon = UIApplication.shared.alternateIconName
    }

    func setIcon(_ choice: MochiAppIconChoice)
    {
        let name: String? = choice.iconName == "AppIcon" ? nil : choice.iconName
        guard name != UIApplication.shared.alternateIconName else { return }
        MochiHaptics.select()
        UIApplication.shared.setAlternateIconName(name) { [weak self] _ in
            DispatchQueue.main.async { self?.currentIcon = UIApplication.shared.alternateIconName }
        }
    }

    func signOut() async
    {
        // Keep the certificate so signing back in doesn't need to replace it.
        await AuthManager.shared.signOut(keepCertificate: true)
        NotificationCenter.default.post(name: .mochiAccountChanged, object: nil)
        self.reload()
        MochiHaptics.success()
    }
}

struct MochiSettingsView: View
{
    @StateObject private var model = MochiSettingsModel()
    @AppStorage(MochiSelfUpdater.autoUpdateKey) private var autoUpdateMochiLoad = true
    @AppStorage(MochiAppUpdater.autoUpdateKey) private var autoUpdateApps = true
    @AppStorage(MochiRefreshLiveActivity.enabledKey) private var lockScreenProgress = true
    @State private var keepFresh = UserDefaults.standard.isBackgroundRefreshEnabled && MochiAutomation.autoRefreshOnOpen
    @State private var confirmSignOut = false

    var body: some View {
        ZStack {
            MochiAuroraBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    self.accountCard.mochiAppear(delay: 0.02)

                    Text(NSLocalizedString("Automatic", comment: "")).mochiSectionLabel().mochiAppear(delay: 0.06)
                    self.automaticCard.mochiAppear(delay: 0.08)

                    Text(NSLocalizedString("App icon", comment: "")).mochiSectionLabel().mochiAppear(delay: 0.12)
                    self.iconPicker.mochiAppear(delay: 0.14)

                    Text(NSLocalizedString("Help", comment: "")).mochiSectionLabel().mochiAppear(delay: 0.18)
                    self.helpCard.mochiAppear(delay: 0.2)

                    self.allSettingsButton.mochiAppear(delay: 0.24)

                    self.credits.mochiAppear(delay: 0.28)
                }
                .padding(20)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle(NSLocalizedString("Settings", comment: ""))
        .environment(\.colorScheme, .dark)
        .onAppear { self.model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiAccountChanged)) { _ in self.model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in self.model.reload() }
        .confirmationDialog(NSLocalizedString("Sign out?", comment: ""), isPresented: self.$confirmSignOut, titleVisibility: .visible) {
            SwiftUI.Button(NSLocalizedString("Sign Out", comment: ""), role: .destructive) {
                Task { await self.model.signOut() }
            }
        } message: {
            Text(NSLocalizedString("Your apps stay installed, but they won't refresh until you sign in again.", comment: ""))
        }
    }

    // MARK: - Account

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Color.accentColor, Color(hex: 0xF9A8D4)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    if self.model.isSignedIn
                    {
                        Text(self.initials)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                    }
                    else
                    {
                        Image(systemName: "person.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 58, height: 58)

                VStack(alignment: .leading, spacing: 3) {
                    Text(self.model.isSignedIn ? self.model.name : NSLocalizedString("Not signed in", comment: ""))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundColor(MochiColors.text)
                        .lineLimit(1)
                    Text(self.model.isSignedIn ? self.model.email : NSLocalizedString("Sign in with your Apple ID to install apps.", comment: ""))
                        .font(.subheadline)
                        .foregroundColor(MochiColors.mutedText)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }

            if self.model.isSignedIn
            {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundColor(Color(hex: 0x5EEAD4))
                    Text(self.model.signingSummary)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(MochiColors.text)
                    Spacer()
                    SwiftUI.Button(NSLocalizedString("Sign Out", comment: "")) {
                        self.confirmSignOut = true
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(MochiColors.mutedText)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            else
            {
                SwiftUI.Button {
                    MochiHaptics.tap()
                    NotificationCenter.default.post(name: .mochiSignIn, object: nil)
                } label: {
                    Label(NSLocalizedString("Sign In with Apple ID", comment: ""), systemImage: "apple.logo")
                }
                .buttonStyle(MochiPrimaryButtonStyle())
            }
        }
        .padding(18)
        .mochiGlass(cornerRadius: 24)
    }

    private var initials: String {
        let parts = self.model.name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "M" : letters.uppercased()
    }

    // MARK: - Automatic

    private var automaticCard: some View {
        VStack(spacing: 0) {
            self.toggle(icon: "arrow.triangle.2.circlepath", color: Color(hex: 0x5EEAD4),
                        title: NSLocalizedString("Keep apps working", comment: ""),
                        subtitle: NSLocalizedString("Refreshes apps before they expire: when you open MochiLoad, in the background, and overnight while charging.", comment: ""),
                        isOn: Binding(get: { self.keepFresh }, set: { value in
                            self.keepFresh = value
                            UserDefaults.standard.isBackgroundRefreshEnabled = value
                            MochiAutomation.autoRefreshOnOpen = value
                        }))
            Divider().background(Color.white.opacity(0.08)).padding(.leading, 52)
            self.toggle(icon: "arrow.down.circle", color: Color.accentColor,
                        title: NSLocalizedString("Update automatically", comment: ""),
                        subtitle: NSLocalizedString("Installs new versions of MochiLoad and your apps when you open MochiLoad.", comment: ""),
                        isOn: Binding(get: { self.autoUpdateMochiLoad && self.autoUpdateApps }, set: { value in
                            self.autoUpdateMochiLoad = value
                            self.autoUpdateApps = value
                        }))
            Divider().background(Color.white.opacity(0.08)).padding(.leading, 52)
            self.toggle(icon: "rectangle.badge.checkmark", color: Color(hex: 0xFDBA74),
                        title: NSLocalizedString("Show progress on Lock Screen", comment: ""),
                        subtitle: NSLocalizedString("A live progress bar (and Dynamic Island) while apps refresh.", comment: ""),
                        isOn: self.$lockScreenProgress)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .mochiGlass(cornerRadius: 22)
    }

    private func toggle(icon: String, color: Color, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: Binding(get: { isOn.wrappedValue }, set: { isOn.wrappedValue = $0; MochiHaptics.select() })) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundColor(MochiColors.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Color.accentColor)
        .padding(.vertical, 12)
    }

    // MARK: - Icon

    private var iconPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(self.model.icons) { choice in
                    let selected = (choice.iconName == "AppIcon" && self.model.currentIcon == nil) || self.model.currentIcon == choice.iconName
                    SwiftUI.Button {
                        self.model.setIcon(choice)
                    } label: {
                        VStack(spacing: 6) {
                            Image(choice.imageName)
                                .resizable()
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 3)
                                    .padding(-4))
                                .scaleEffect(selected ? 1.0 : 0.92)
                                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: selected)
                            Text(choice.name)
                                .font(.caption2.weight(selected ? .bold : .regular))
                                .foregroundColor(selected ? MochiColors.text : MochiColors.mutedText)
                                .lineLimit(1)
                        }
                        .frame(width: 70)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .mochiGlass(cornerRadius: 22)
    }

    // MARK: - Help

    private var helpCard: some View {
        VStack(spacing: 0) {
            self.linkRow(icon: "stethoscope", color: Color.accentColor, title: NSLocalizedString("Fix It", comment: ""),
                         subtitle: NSLocalizedString("Check everything and fix problems", comment: "")) {
                NotificationCenter.default.post(name: .mochiOpenFixIt, object: nil)
            }
            Divider().background(Color.white.opacity(0.08)).padding(.leading, 52)
            self.linkRow(icon: "checkmark.seal", color: Color(hex: 0x5EEAD4), title: NSLocalizedString("Your Certificate", comment: ""),
                         subtitle: NSLocalizedString("Use a paid certificate (optional)", comment: "")) {
                NotificationCenter.default.post(name: .mochiOpenCertificate, object: nil)
            }
            Divider().background(Color.white.opacity(0.08)).padding(.leading, 52)
            self.linkRow(icon: "link", color: Color(hex: 0xFDBA74), title: NSLocalizedString("Pair This iPhone Again", comment: ""),
                         subtitle: NSLocalizedString("Only if Fix It says pairing is needed", comment: "")) {
                NotificationCenter.default.post(name: .mochiOpenPairing, object: nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .mochiGlass(cornerRadius: 22)
    }

    private func linkRow(icon: String, color: Color, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        SwiftUI.Button {
            MochiHaptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundColor(MochiColors.mutedText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(MochiColors.mutedText)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var allSettingsButton: some View {
        SwiftUI.Button {
            NotificationCenter.default.post(name: .mochiOpenAllSettings, object: nil)
        } label: {
            HStack {
                Image(systemName: "slider.horizontal.3")
                Text(NSLocalizedString("All Settings (for experts)", comment: ""))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(MochiColors.mutedText)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    private var credits: some View {
        VStack(spacing: 6) {
            Text(String(format: NSLocalizedString("MochiLoad %@", comment: ""), Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                .font(.footnote.weight(.semibold))
                .foregroundColor(MochiColors.mutedText)
            Text(NSLocalizedString("Built on SideStore and AltStore (AGPLv3). Thank you to the SideStore team and everyone who works on it.", comment: ""))
                .font(.caption)
                .foregroundColor(MochiColors.mutedText.opacity(0.8))
                .multilineTextAlignment(.center)
            HStack(spacing: 16) {
                Link(NSLocalizedString("Source code", comment: ""), destination: URL(string: "https://github.com/psxhoz/MochiLoad")!)
                Link("SideStore", destination: URL(string: "https://github.com/SideStore/SideStore")!)
                Link(NSLocalizedString("License", comment: ""), destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
            }
            .font(.caption.weight(.semibold))
            .foregroundColor(Color.accentColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}
