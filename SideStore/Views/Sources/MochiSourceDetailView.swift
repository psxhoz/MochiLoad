//
//  MochiSourceDetailView.swift
//  MochiLoad
//
//  A source's apps, Feather-style: one row per app with its version, when it was updated, and a
//  Get / Update / Open button. Tap the row for the full app page.
//

import SwiftUI
import CoreData

struct MochiSourceDetailView: View
{
    @ObservedObject var source: Source
    @Environment(\.managedObjectContext) private var viewContext
    @State private var tick = 0

    var body: some View {
        let _ = self.tick
        ZStack {
            MochiAuroraBackground()

            if self.source.isDeleted || self.source.managedObjectContext == nil
            {
                Text(NSLocalizedString("This source was deleted.", comment: ""))
                    .font(.mochiBody(15))
                    .foregroundColor(MochiColors.mutedText)
            }
            else
            {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        self.header.mochiAppear(delay: 0.02)

                        Text(NSLocalizedString("Apps", comment: "")).mochiSectionLabel()

                        if self.source.apps.isEmpty
                        {
                            Text(NSLocalizedString("No apps here yet. Pull down on Sources to check again.", comment: ""))
                                .font(.mochiBody(14))
                                .foregroundColor(MochiColors.mutedText)
                                .padding(18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .mochiGlass(cornerRadius: 20)
                        }
                        else
                        {
                            VStack(spacing: 10) {
                                ForEach(self.source.apps, id: \.objectID) { app in
                                    MochiStoreAppRow(app: app)
                                }
                            }
                            .mochiAppear(delay: 0.08)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: self.viewContext)) { _ in self.tick &+= 1 }
    }

    private var header: some View {
        HStack(spacing: 14) {
            MochiSourceIcon(url: self.source.effectiveIconURL, size: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(self.source.name)
                    .font(.mochiTitle(21, .bold))
                    .foregroundColor(MochiColors.text)
                    .lineLimit(2)
                Text(self.source.mochiDisplayURL)
                    .font(.mochiMono(11))
                    .foregroundColor(MochiColors.mutedText)
                    .lineLimit(1)
                if let updated = MochiTimeText.ago(self.source.lastUpdatedDate)
                {
                    Text(String(format: NSLocalizedString("Updated %@", comment: ""), updated))
                        .font(.mochiBody(12))
                        .foregroundColor(MochiColors.dim)
                }
            }
            Spacer(minLength: 0)
            SwiftUI.Button {
                UIApplication.shared.open(self.source.websiteURL ?? self.source.sourceURL)
            } label: {
                Image(systemName: "safari")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(MochiColors.lavender)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(MochiColors.lavender.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NSLocalizedString("Open Website", comment: ""))
        }
        .padding(16)
        .mochiGlass(cornerRadius: 22)
    }
}

struct MochiStoreAppRow: View
{
    @ObservedObject var app: StoreApp
    @State private var progress: Progress?
    @State private var showNotes = false

    private enum Action { case get, update, open }

    private var action: Action {
        guard let installedApp = self.app.installedApp else { return .get }
        return installedApp.hasUpdate ? .update : .open
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SwiftUI.Button {
                    self.openPage()
                } label: {
                    HStack(spacing: 12) {
                        MochiSourceIcon(url: self.app.iconURL, size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(self.app.name)
                                .font(.mochiBody(16, .bold))
                                .foregroundColor(MochiColors.text)
                                .lineLimit(1)
                            Text(self.versionLine)
                                .font(.mochiMono(11))
                                .foregroundColor(MochiColors.mutedText)
                                .lineLimit(1)
                            if let date = self.app.latestAvailableVersion?.date, let ago = MochiTimeText.ago(date)
                            {
                                Text(String(format: NSLocalizedString("Updated %@", comment: ""), ago))
                                    .font(.mochiBody(12))
                                    .foregroundColor(self.action == .update ? MochiColors.pink : MochiColors.dim)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                self.actionButton
            }

            if let notes = self.app.latestAvailableVersion?.localizedDescription, !notes.isEmpty
            {
                SwiftUI.Button {
                    withAnimation(.easeInOut(duration: 0.2)) { self.showNotes.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(self.showNotes ? NSLocalizedString("Hide what's new", comment: "") : NSLocalizedString("What's new", comment: ""))
                        Image(systemName: self.showNotes ? "chevron.up" : "chevron.down")
                    }
                    .font(.mochiBody(12, .semibold))
                    .foregroundColor(MochiColors.lavender)
                }
                .buttonStyle(.plain)

                if self.showNotes
                {
                    Text(notes)
                        .font(.mochiBody(13))
                        .foregroundColor(MochiColors.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
        }
        .padding(14)
        .mochiGlass(cornerRadius: 20)
        .onAppear {
            self.progress = AppManager.shared.installationProgress(for: self.app)
        }
    }

    private var versionLine: String {
        var parts: [String] = []
        if let version = self.app.latestAvailableVersion
        {
            parts.append("v" + version.localizedVersion)
            if version.size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file)) }
        }
        if let installed = self.app.installedApp, self.action == .update
        {
            parts.append(String(format: NSLocalizedString("you have %@", comment: ""), installed.version))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var actionButton: some View {
        if let progress = self.progress, !progress.isFinished, !progress.isCancelled
        {
            ProgressView(progress)
                .progressViewStyle(.linear)
                .tint(MochiColors.lavender)
                .frame(width: 74, height: 32)
        }
        else
        {
            let title: String = {
                switch self.action
                {
                case .get: return NSLocalizedString("Get", comment: "")
                case .update: return NSLocalizedString("Update", comment: "")
                case .open: return NSLocalizedString("Open", comment: "")
                }
            }()
            SwiftUI.Button {
                self.perform()
            } label: {
                Text(title)
                    .font(.mochiBody(14, .bold))
                    .foregroundColor(self.action == .open ? MochiColors.lavender : MochiColors.ink)
                    .frame(minWidth: 74, minHeight: 32)
                    .background(
                        Capsule().fill(self.action == .open ? AnyShapeStyle(MochiColors.lavender.opacity(0.16)) : AnyShapeStyle(MochiColors.gradient))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) \(self.app.name)")
        }
    }

    private func openPage()
    {
        MochiHaptics.tap()
        let page = AppViewController.makeAppViewController(app: self.app)
        MochiSourcesTab.navigationController?.pushViewController(page, animated: true)
    }

    private func perform()
    {
        MochiHaptics.tap()
        if self.action == .open, let installedApp = self.app.installedApp
        {
            UIApplication.shared.open(installedApp.openAppURL)
            return
        }

        guard let presenter = UIApplication.shared.topViewController() else { return }
        let app = self.app

        Task { @MainActor in
            // With a paid certificate, apps install Feather-style: no LocalDevVPN needed.
            if !MochiPaidCertificate.installsWithoutComputer(app.bundleIdentifier)
            {
                do
                {
                    try await ensureMinimuxerReady()
                }
                catch
                {
                    ToastView(text: NSLocalizedString("Turn on LocalDevVPN first", comment: ""),
                              detailText: NSLocalizedString("Then tap the button again.", comment: "")).show(in: presenter)
                    return
                }
            }

            do
            {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if let installedApp = app.installedApp, installedApp.hasUpdate
                    {
                        self.progress = AppManager.shared.update(installedApp, presentingViewController: presenter) { result in
                            continuation.resume(with: result.map { _ in () })
                        }
                    }
                    else
                    {
                        let group = AppManager.shared.install(.app(app), presentingViewController: presenter) { result in
                            continuation.resume(with: result.map { _ in () })
                        }
                        self.progress = group.progress
                    }
                }
                MochiHaptics.success()
                ToastView(text: String(format: NSLocalizedString("%@ is ready", comment: ""), app.name), detailText: nil).show(in: presenter)
            }
            catch is CancellationError {}
            catch OperationError.cancelled {}
            catch
            {
                MochiHaptics.warning()
                ToastView(error: error, opensLog: true).show(in: presenter)
            }
            self.progress = nil
        }
    }
}
