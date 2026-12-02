//
//  MochiCertificateView.swift
//  MochiLoad
//
//  "Your Certificate": add a paid certificate (zip, folder, or the .p12 + .mobileprovision files),
//  see when it expires, turn it off, replace or remove it.
//

import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name
{
    static let mochiCertificateFileReceived = Notification.Name("mochiCertificateFileReceived")
    static let mochiCertificateChanged = Notification.Name("mochiCertificateChanged")
}

/// A certificate file opened into MochiLoad from Files or the share sheet, waiting for the
/// certificate screen to pick it up.
enum MochiCertificateInbox
{
    static var pendingURL: URL?

    static func isCertificateFile(_ url: URL) -> Bool
    {
        ["zip", "p12", "pfx", "mobileprovision"].contains(url.pathExtension.lowercased())
    }

    /// Copies a shared file somewhere MochiLoad owns and opens "Your Certificate" to import it.
    @discardableResult
    static func receive(_ url: URL) -> Bool
    {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiCertInbox-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do
        {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
        }
        catch
        {
            debugLog("[MochiCertificateInbox] Couldn't copy \(url.lastPathComponent): \(error)")
            return false
        }
        self.pendingURL = copy
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mochiOpenCertificate, object: nil)
            NotificationCenter.default.post(name: .mochiCertificateFileReceived, object: nil)
        }
        return true
    }
}

/// Reads picked files and adds the certificate, off the main thread.
enum MochiCertificateImporter
{
    static var fileTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        for ext in ["p12", "pfx", "mobileprovision"]
        {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    static func importCertificate(from urls: [URL], typedPassword: String) async throws -> MochiPaidCertificate.Summary
    {
        let udid = await self.deviceUDID()

        return try await Task.detached(priority: .userInitiated) { () throws -> MochiPaidCertificate.Summary in
            var files: [MochiZip.Entry] = []
            for url in urls
            {
                files.append(contentsOf: self.read(url))
            }
            debugLog("[MochiCertificateImporter] Read \(files.count) file(s) from \(urls.map { $0.lastPathComponent })")
            guard !files.isEmpty else { throw MochiPaidCertificateError.unreadableFiles }
            return try MochiPaidCertificate.add(files: files, typedPassword: typedPassword, deviceUDID: udid)
        }.value
    }

    /// The picked item as in-memory files. Zips are opened later; folders are read whole.
    private static func read(_ url: URL) -> [MochiZip.Entry]
    {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        var result: [MochiZip.Entry] = []
        var coordinatorError: NSError?

        // NSFileCoordinator makes iCloud Drive download the files first. A folder comes back zipped.
        NSFileCoordinator().coordinate(readingItemAt: url, options: isFolder ? .forUploading : [], error: &coordinatorError) { readable in
            guard let data = try? Data(contentsOf: readable) else { return }
            if isFolder
            {
                if let entries = try? MochiZip.entries(in: data) { result = entries }
            }
            else
            {
                result = [MochiZip.Entry(path: url.lastPathComponent, data: data)]
            }
        }

        if result.isEmpty, !isFolder, let data = try? Data(contentsOf: url)
        {
            result = [MochiZip.Entry(path: url.lastPathComponent, data: data)]
        }
        if let coordinatorError { debugLog("[MochiCertificateImporter] Coordinator: \(coordinatorError)") }
        return result
    }

    /// The iPhone's ID (to check the certificate was made for it). Never waits more than a few seconds.
    private static func deviceUDID() async -> String?
    {
        if let cached = Keychain.shared.deviceUDID, !cached.isEmpty { return cached }

        final class Once: @unchecked Sendable
        {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool { self.lock.lock(); defer { self.lock.unlock() }; if self.done { return false }; self.done = true; return true }
        }
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            Task.detached {
                let udid = try? await fetchUDID()
                if once.claim() { continuation.resume(returning: udid) }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }
}

struct MochiCertificateView: View
{
    @State private var summary = MochiPaidCertificate.summary
    @State private var isEnabled = MochiPaidCertificate.isEnabled
    @State private var password = ""
    @State private var problem: String?
    @State private var isWorking = false
    @State private var confirmRemove = false
    @State private var showAddAgain = false
    @State private var confetti = 0
    @State private var refreshTick = 0

    var body: some View {
        ZStack {
            MochiAuroraBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    self.statusCard.mochiAppear(delay: 0.02)

                    if self.summary == nil || self.showAddAgain || MochiPaidCertificate.readiness == .missingKey
                    {
                        Text(self.summary == nil ? NSLocalizedString("Add a certificate", comment: "") : NSLocalizedString("Use a different certificate", comment: ""))
                            .mochiSectionLabel()
                        self.addCard.mochiAppear(delay: 0.08)
                    }

                    if self.summary != nil
                    {
                        Text(NSLocalizedString("Options", comment: "")).mochiSectionLabel()
                        self.optionsCard.mochiAppear(delay: 0.08)
                    }

                    Text(NSLocalizedString("Good to know", comment: "")).mochiSectionLabel()
                    self.infoCard.mochiAppear(delay: 0.14)
                }
                .padding(20)
            }

            if self.isWorking
            {
                self.workingOverlay
            }

            MochiConfetti(trigger: self.confetti).ignoresSafeArea()
        }
        .navigationTitle(NSLocalizedString("Your Certificate", comment: ""))
        .environment(\.colorScheme, .dark)
        .onAppear { self.importFromInbox() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiCertificateFileReceived)) { _ in self.importFromInbox() }
        .confirmationDialog(NSLocalizedString("Remove this certificate?", comment: ""), isPresented: self.$confirmRemove, titleVisibility: .visible) {
            SwiftUI.Button(NSLocalizedString("Remove", comment: ""), role: .destructive) {
                MochiPaidCertificate.remove()
                withAnimation { self.summary = nil }
                MochiHaptics.warning()
                NotificationCenter.default.post(name: .mochiCertificateChanged, object: nil)
            }
        } message: {
            Text(NSLocalizedString("Your apps go back to your free Apple ID the next time they refresh.", comment: ""))
        }
    }

    // MARK: - Cards

    private var workingOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().scaleEffect(1.4).tint(MochiColors.lavender)
                Text(NSLocalizedString("Adding your certificate…", comment: ""))
                    .font(.mochiBody(16, .semibold))
                    .foregroundColor(MochiColors.text)
            }
            .padding(28)
            .mochiGlass(cornerRadius: 24)
        }
        .transition(.opacity)
    }

    private var statusCard: some View {
        HStack(spacing: 16) {
            Image(systemName: self.summary == nil ? "person.badge.key" : "checkmark.seal.fill")
                .font(.mochiBody(28, .semibold))
                .foregroundColor(self.summary == nil ? Color.accentColor : MochiColors.ok)
                .frame(width: 60, height: 60)
                .background(Circle().fill(Color.white.opacity(0.08)))

            VStack(alignment: .leading, spacing: 4) {
                if let summary = self.summary
                {
                    Text(MochiPaidCertificate.readiness == .missingKey
                         ? NSLocalizedString("Add your certificate again", comment: "")
                         : self.isEnabled && summary.expirationDate > Date()
                         ? NSLocalizedString("Signing with your certificate", comment: "")
                         : (summary.expirationDate <= Date()
                            ? NSLocalizedString("Certificate expired", comment: "")
                            : NSLocalizedString("Certificate turned off", comment: "")))
                        .font(.mochiTitle(19, .bold))
                        .foregroundColor(MochiColors.text)
                    Text(String(format: NSLocalizedString("%@ · expires %@", comment: ""), summary.teamName,
                                DateFormatter.localizedString(from: summary.expirationDate, dateStyle: .medium, timeStyle: .none)))
                        .font(.mochiBody(15))
                        .foregroundColor(summary.expirationDate <= Date() ? MochiColors.warning : MochiColors.mutedText)
                    let days = Calendar.current.dateComponents([.day], from: Date(), to: summary.expirationDate).day ?? 0
                    if days >= 0 && days <= 30
                    {
                        Text(String(format: NSLocalizedString("%d days left", comment: ""), days))
                            .font(.mochiBody(13, .semibold))
                            .foregroundColor(MochiColors.warning)
                    }
                }
                else
                {
                    Text(NSLocalizedString("Using your free Apple ID", comment: ""))
                        .font(.mochiTitle(19, .bold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Apps last 7 days and refresh automatically. Max 3 apps.", comment: ""))
                        .font(.mochiBody(15))
                        .foregroundColor(MochiColors.mutedText)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mochiGlass(cornerRadius: 24)
    }

    private var addCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(NSLocalizedString("Pick the zip you got with your certificate, or its folder. MochiLoad finds the .p12, the .mobileprovision and the password file by itself. You can also tap the zip in Files and share it to MochiLoad.", comment: ""))
                .font(.mochiBody(15))
                .foregroundColor(MochiColors.mutedText)
                .fixedSize(horizontal: false, vertical: true)

            if let problem = self.problem
            {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(MochiColors.warning)
                    Text(problem)
                        .font(.mochiBody(14))
                        .foregroundColor(MochiColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MochiColors.warning.opacity(0.14)))
            }

            SecureField(NSLocalizedString("Password (only if there's no password file)", comment: ""), text: self.$password)
                .textContentType(.password)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
                .foregroundColor(MochiColors.text)

            SwiftUI.Button {
                self.pick(folder: false)
            } label: {
                Label(NSLocalizedString("Choose Zip or Files", comment: ""), systemImage: "doc.zipper")
            }
            .buttonStyle(MochiPrimaryButtonStyle(isEnabled: !self.isWorking))
            .disabled(self.isWorking)
            .accessibilityIdentifier("mochi.certificate.chooseFiles")

            SwiftUI.Button {
                self.pick(folder: true)
            } label: {
                Label(NSLocalizedString("Choose a Folder", comment: ""), systemImage: "folder")
            }
            .buttonStyle(MochiSecondaryButtonStyle())
            .disabled(self.isWorking)
        }
        .padding(18)
        .mochiGlass(cornerRadius: 22)
    }

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { self.isEnabled }, set: { newValue in
                MochiPaidCertificate.isEnabled = newValue
                self.isEnabled = newValue
                MochiHaptics.select()
                NotificationCenter.default.post(name: .mochiCertificateChanged, object: nil)
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Use it for my apps", comment: ""))
                        .font(.mochiBody(15, .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Off = back to your free Apple ID at the next refresh.", comment: ""))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                }
            }
            .tint(Color.accentColor)

            self.readinessRow

            let toMove = MochiCertificateMigration.appsToMove().count
            SwiftUI.Button {
                MochiCertificateMigration.moveAll(presenter: UIApplication.shared.topViewController())
            } label: {
                Label(toMove == 0
                      ? NSLocalizedString("All your apps use it", comment: "")
                      : String(format: NSLocalizedString("Move %d App(s) to My Certificate", comment: ""), toMove),
                      systemImage: toMove == 0 ? "checkmark.circle" : "arrow.right.circle")
            }
            .buttonStyle(MochiSecondaryButtonStyle())
            .disabled(toMove == 0)

            Toggle(isOn: Binding(get: { MochiOTAInstaller.isEnabled }, set: { MochiOTAInstaller.isEnabled = $0; MochiHaptics.select(); self.refreshTick &+= 1 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("Install without a computer", comment: ""))
                        .font(.mochiBody(15, .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Like Feather: tap Install on the pop-up. No LocalDevVPN or pairing needed.", comment: ""))
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                }
            }
            .tint(Color.accentColor)

            if !self.showAddAgain
            {
                SwiftUI.Button {
                    withAnimation { self.showAddAgain = true }
                } label: {
                    Label(NSLocalizedString("Use a Different Certificate", comment: ""), systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(MochiSecondaryButtonStyle())
            }

            SwiftUI.Button(role: .destructive) {
                self.confirmRemove = true
            } label: {
                Text(NSLocalizedString("Remove Certificate", comment: ""))
                    .font(.mochiBody(15, .semibold))
                    .foregroundColor(MochiColors.error)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .mochiGlass(cornerRadius: 22)
    }

    private var readinessRow: some View {
        let readiness = MochiPaidCertificate.readiness
        let (icon, color, text): (String, Color, String) = {
            switch readiness
            {
            case .ready: return ("checkmark.circle.fill", MochiColors.ok, NSLocalizedString("Ready: new installs and updates are signed with it.", comment: ""))
            case .turnedOff: return ("pause.circle.fill", MochiColors.warning, NSLocalizedString("Turned off: apps use your Apple ID.", comment: ""))
            case .expired: return ("xmark.circle.fill", MochiColors.error, NSLocalizedString("Expired: add a new certificate.", comment: ""))
            case .missingKey: return ("exclamationmark.triangle.fill", MochiColors.warning, NSLocalizedString("MochiLoad lost the certificate's key. Add the zip again.", comment: ""))
            case .none: return ("circle", MochiColors.mutedText, "")
            }
        }()
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundColor(color)
            Text(text)
                .font(.mochiBody(13, .semibold))
                .foregroundColor(MochiColors.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .id(self.refreshTick)
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            self.infoRow("calendar", NSLocalizedString("Apps last until the certificate expires, not just 7 days.", comment: ""))
            self.infoRow("square.stack.3d.up", NSLocalizedString("No 3-app limit.", comment: ""))
            self.infoRow("arrow.clockwise", NSLocalizedString("After you add it, MochiLoad moves your apps onto it by itself (one Install pop-up per app).", comment: ""))
            self.infoRow("hand.raised", NSLocalizedString("Apps signed with it never need \"Trust\" in Settings.", comment: ""))
            self.infoRow("bell", NSLocalizedString("You get a reminder before the certificate expires.", comment: ""))
            self.infoRow("exclamationmark.shield", NSLocalizedString("If Apple revokes the certificate, apps stop opening. Turn it off here and MochiLoad switches back to your Apple ID.", comment: ""))
            self.infoRow("lock", NSLocalizedString("The certificate stays on this iPhone, in its secure keychain.", comment: ""))
        }
        .padding(18)
        .mochiGlass(cornerRadius: 22)
    }

    private func infoRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(Color.accentColor)
                .frame(width: 22)
            Text(text)
                .font(.mochiBody(13))
                .foregroundColor(MochiColors.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Import

    private func pick(folder: Bool)
    {
        MochiHaptics.tap()
        self.problem = nil
        let types = folder ? [UTType.folder] : MochiCertificateImporter.fileTypes
        MochiDocumentPicker.present(types: types, allowsMultipleSelection: !folder) { urls in
            guard !urls.isEmpty else { return }
            self.importCertificate(from: urls)
        }
    }

    private func importFromInbox()
    {
        guard let url = MochiCertificateInbox.pendingURL, !self.isWorking else { return }
        MochiCertificateInbox.pendingURL = nil
        self.importCertificate(from: [url]) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    private func importCertificate(from urls: [URL], cleanup: (() -> Void)? = nil)
    {
        withAnimation { self.isWorking = true }
        let typedPassword = self.password

        Task { @MainActor in
            defer { cleanup?() }
            do
            {
                let summary = try await MochiCertificateImporter.importCertificate(from: urls, typedPassword: typedPassword)
                withAnimation(.spring()) {
                    self.summary = summary
                    self.isEnabled = true
                    self.isWorking = false
                    self.showAddAgain = false
                }
                self.password = ""
                self.confetti += 1
                MochiHaptics.success()
                MochiCertificateReminder.schedule()
                NotificationCenter.default.post(name: .mochiCertificateChanged, object: nil)

                // Smart: move the apps that still use the Apple ID over right away.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    MochiCertificateMigration.moveAll(presenter: UIApplication.shared.topViewController())
                }
            }
            catch
            {
                debugLog("[MochiCertificateView] Import failed: \(error)")
                withAnimation {
                    self.isWorking = false
                    self.problem = error.localizedDescription
                }
                MochiHaptics.warning()
                UIApplication.shared.mochiShowAlert(title: NSLocalizedString("Couldn't add the certificate", comment: ""),
                                                    message: error.localizedDescription)
            }
        }
    }
}
