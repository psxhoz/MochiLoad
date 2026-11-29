//
//  MochiCertificateView.swift
//  MochiLoad
//
//  "Your Certificate": add a paid certificate (zip, or the .p12 + .mobileprovision files),
//  see when it expires, turn it off, or remove it.
//

import SwiftUI
import UniformTypeIdentifiers

struct MochiCertificateView: View
{
    @State private var summary = MochiPaidCertificate.summary
    @State private var isEnabled = MochiPaidCertificate.isEnabled
    @State private var showImporter = false
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var confirmRemove = false
    @State private var confetti = 0

    private var importTypes: [UTType] {
        var types: [UTType] = [.zip, .folder]
        for ext in ["p12", "pfx", "mobileprovision", "txt"]
        {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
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
        .fileImporter(isPresented: self.$showImporter, allowedContentTypes: self.importTypes, allowsMultipleSelection: true) { result in
            self.handleImport(result)
        }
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
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(self.summary == nil ? Color.accentColor : Color(hex: 0x5EEAD4))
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
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundColor(MochiColors.text)
                    Text(String(format: NSLocalizedString("%@ · expires %@", comment: ""), summary.teamName,
                                DateFormatter.localizedString(from: summary.expirationDate, dateStyle: .medium, timeStyle: .none)))
                        .font(.subheadline)
                        .foregroundColor(summary.expirationDate <= Date() ? MochiColors.warning : MochiColors.mutedText)
                }
                else
                {
                    Text(NSLocalizedString("Using your free Apple ID", comment: ""))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Apps last 7 days and refresh automatically. Max 3 apps.", comment: ""))
                        .font(.subheadline)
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
            Text(NSLocalizedString("Pick the zip you got with your certificate (or the .p12 and .mobileprovision files together). MochiLoad finds the password file by itself.", comment: ""))
                .font(.subheadline)
                .foregroundColor(MochiColors.mutedText)
                .fixedSize(horizontal: false, vertical: true)

            SecureField(NSLocalizedString("Password (only if there's no password file)", comment: ""), text: self.$password)
                .textContentType(.password)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
                .foregroundColor(MochiColors.text)

            SwiftUI.Button {
                MochiHaptics.tap()
                self.showImporter = true
            } label: {
                if self.isWorking
                {
                    ProgressView().tint(MochiColors.ink)
                }
                else
                {
                    Label(NSLocalizedString("Choose Files", comment: ""), systemImage: "doc.badge.plus")
                }
            }
            .buttonStyle(MochiPrimaryButtonStyle(isEnabled: !self.isWorking))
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
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Off = back to your free Apple ID at the next refresh.", comment: ""))
                        .font(.footnote)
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
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(hex: 0xF87171))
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
                .font(.footnote)
                .foregroundColor(MochiColors.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Import

    private func handleImport(_ result: Result<[URL], Error>)
    {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        self.isWorking = true
        let typedPassword = self.password

        Task {
            // Copy what was picked into one folder (security-scoped files can't be read later).
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiCertPick-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }

            var zipURL: URL?
            for url in urls
            {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.copyItem(at: url, to: destination)
                if url.pathExtension.lowercased() == "zip" { zipURL = destination }
            }

            let udid = try? await fetchUDID()

            do
            {
                let summary: MochiPaidCertificate.Summary
                if let zipURL, urls.count == 1
                {
                    summary = try MochiPaidCertificate.add(zipURL: zipURL, typedPassword: typedPassword, deviceUDID: udid)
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
        }
    }
}
