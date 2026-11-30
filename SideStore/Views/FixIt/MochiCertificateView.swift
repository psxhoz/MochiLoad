//
//  MochiCertificateView.swift
//  MochiLoad
//
//  "Your Certificate": add a paid certificate (zip, or the .p12 + .mobileprovision files),
//  see when it expires, turn it off, or remove it.
//

import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name
{
    static let mochiCertificateFileReceived = Notification.Name("mochiCertificateFileReceived")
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

struct MochiCertificateView: View
{
    private enum PickMode { case files, folder }

    @State private var summary = MochiPaidCertificate.summary
    @State private var isEnabled = MochiPaidCertificate.isEnabled
    @State private var showImporter = false
    @State private var pickMode: PickMode = .files
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var confirmRemove = false
    @State private var confetti = 0

    /// Files and folders can't be picked in the same picker: including .folder turns the whole picker
    /// into folder-only mode (that's why the zip couldn't be chosen before).
    private var importTypes: [UTType] {
        switch self.pickMode
        {
        case .folder: return [.folder]
        case .files:
            var types: [UTType] = [.zip, .data]
            for ext in ["p12", "pfx", "mobileprovision"]
            {
                if let type = UTType(filenameExtension: ext) { types.append(type) }
            }
            return types
        }
    }

    var body: some View {
        ZStack {
            MochiAuroraBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    self.statusCard.mochiAppear(delay: 0.02)

                    if self.summary == nil
                    {
                        Text(NSLocalizedString("Add a certificate", comment: "")).mochiSectionLabel()
                        self.addCard.mochiAppear(delay: 0.08)
                    }
                    else
                    {
                        Text(NSLocalizedString("Options", comment: "")).mochiSectionLabel()
                        self.optionsCard.mochiAppear(delay: 0.08)
                    }

                    Text(NSLocalizedString("Good to know", comment: "")).mochiSectionLabel()
                    self.infoCard.mochiAppear(delay: 0.14)
                }
                .padding(20)
            }

            MochiConfetti(trigger: self.confetti).ignoresSafeArea()
        }
        .navigationTitle(NSLocalizedString("Your Certificate", comment: ""))
        .environment(\.colorScheme, .dark)
        .fileImporter(isPresented: self.$showImporter, allowedContentTypes: self.importTypes, allowsMultipleSelection: self.pickMode == .files) { result in
            self.handleImport(result)
        }
        .onAppear { self.importFromInbox() }
        .onReceive(NotificationCenter.default.publisher(for: .mochiCertificateFileReceived)) { _ in self.importFromInbox() }
        .alert(NSLocalizedString("Couldn't add the certificate", comment: ""),
               isPresented: Binding(get: { self.errorMessage != nil }, set: { if !$0 { self.errorMessage = nil } })) {
            SwiftUI.Button(NSLocalizedString("OK", comment: ""), role: .cancel) {}
        } message: {
            Text(self.errorMessage ?? "")
        }
        .confirmationDialog(NSLocalizedString("Remove this certificate?", comment: ""), isPresented: self.$confirmRemove, titleVisibility: .visible) {
            SwiftUI.Button(NSLocalizedString("Remove", comment: ""), role: .destructive) {
                MochiPaidCertificate.remove()
                withAnimation { self.summary = nil }
                MochiHaptics.warning()
            }
        } message: {
            Text(NSLocalizedString("Your apps go back to your free Apple ID the next time they refresh.", comment: ""))
        }
    }

    // MARK: - Cards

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
                    Text(self.isEnabled && summary.expirationDate > Date()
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

            SecureField(NSLocalizedString("Password (only if there's no password file)", comment: ""), text: self.$password)
                .textContentType(.password)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
                .foregroundColor(MochiColors.text)

            SwiftUI.Button {
                MochiHaptics.tap()
                self.pickMode = .files
                self.showImporter = true
            } label: {
                if self.isWorking
                {
                    ProgressView().tint(MochiColors.ink)
                }
                else
                {
                    Label(NSLocalizedString("Choose Zip or Files", comment: ""), systemImage: "doc.zipper")
                }
            }
            .buttonStyle(MochiPrimaryButtonStyle(isEnabled: !self.isWorking))
            .disabled(self.isWorking)

            SwiftUI.Button {
                MochiHaptics.tap()
                self.pickMode = .folder
                self.showImporter = true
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

            SwiftUI.Button {
                NotificationCenter.default.post(name: .mochiRefreshAllApps, object: nil)
            } label: {
                Label(NSLocalizedString("Re-sign My Apps Now", comment: ""), systemImage: "arrow.clockwise")
            }
            .buttonStyle(MochiSecondaryButtonStyle())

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

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            self.infoRow("calendar", NSLocalizedString("Apps last until the certificate expires, not just 7 days.", comment: ""))
            self.infoRow("square.stack.3d.up", NSLocalizedString("No 3-app limit.", comment: ""))
            self.infoRow("cat", NSLocalizedString("MochiLoad itself stays on your Apple ID so it can keep updating itself.", comment: ""))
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

    private func handleImport(_ result: Result<[URL], Error>)
    {
        switch result
        {
        case .failure(let error):
            self.errorMessage = error.localizedDescription
        case .success(let urls):
            guard !urls.isEmpty else { return }
            self.importCertificate(from: urls, securityScoped: true)
        }
    }

    private func importFromInbox()
    {
        guard let url = MochiCertificateInbox.pendingURL, !self.isWorking else { return }
        MochiCertificateInbox.pendingURL = nil
        self.importCertificate(from: [url], securityScoped: false)
    }

    private func importCertificate(from urls: [URL], securityScoped: Bool)
    {
        self.isWorking = true
        let typedPassword = self.password

        Task {
            // Copy what was picked into one folder we own (picked files can't be read later).
            // Reading through NSFileCoordinator makes iCloud Drive download the files first, and a
            // picked folder comes back as one zip with everything inside it.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiCertPick-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }

            var copied: [URL] = []
            for url in urls
            {
                let didAccess = securityScoped && url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                var coordinatorError: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, options: isFolder ? .forUploading : [], error: &coordinatorError) { readableURL in
                    var name = url.lastPathComponent
                    if isFolder { name += ".zip" }
                    let destination = folder.appendingPathComponent(name)
                    try? FileManager.default.removeItem(at: destination)
                    if (try? FileManager.default.copyItem(at: readableURL, to: destination)) != nil { copied.append(destination) }
                }
            }

            let udid = try? await fetchUDID()

            do
            {
                guard !copied.isEmpty else { throw MochiPaidCertificateError.unreadableFiles }
                let summary: MochiPaidCertificate.Summary
                if copied.count == 1, copied[0].pathExtension.lowercased() == "zip"
                {
                    summary = try MochiPaidCertificate.add(zipURL: copied[0], typedPassword: typedPassword, deviceUDID: udid)
                }
                else
                {
                    summary = try MochiPaidCertificate.add(folderURL: folder, typedPassword: typedPassword, deviceUDID: udid)
                }
                await MainActor.run {
                    withAnimation(.spring()) {
                        self.summary = summary
                        self.isEnabled = true
                    }
                    self.isWorking = false
                    self.password = ""
                    self.confetti += 1
                    MochiHaptics.success()
                }
            }
            catch
            {
                await MainActor.run {
                    self.isWorking = false
                    self.errorMessage = error.localizedDescription
                    MochiHaptics.warning()
                }
            }
            if !securityScoped { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        }
    }
}
