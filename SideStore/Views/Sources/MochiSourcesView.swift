//
//  MochiSourcesView.swift
//  MochiLoad
//
//  The Sources tab, Feather-style: your sources with when they were last updated and whether
//  something has an update. Swipe left to delete, + to add a GitHub repo or source link, or import
//  an .ipa from Files. Tap a source to see and get its apps.
//

import SwiftUI
import CoreData
import UniformTypeIdentifiers

extension Notification.Name
{
    static let mochiSourceDeepLink = Notification.Name("mochiSourceDeepLink")
}

enum MochiSourcesTab
{
    /// The tab's navigation controller (SwiftUI screens push app pages onto it).
    static weak var navigationController: UINavigationController?

    /// A source link opened from outside MochiLoad, shown in "Add Source".
    static var pendingSourceURL: URL?

    @MainActor
    static func makeNavigationController() -> UINavigationController
    {
        let hosting = UIHostingController(rootView: MochiSourcesView()
            .environment(\.managedObjectContext, DatabaseManager.shared.viewContext))
        hosting.title = NSLocalizedString("Sources", comment: "")
        hosting.view.backgroundColor = .clear
        let navigationController = UINavigationController(rootViewController: hosting)
        navigationController.navigationBar.prefersLargeTitles = true
        navigationController.overrideUserInterfaceStyle = .dark
        navigationController.tabBarItem = UITabBarItem(title: NSLocalizedString("Sources", comment: ""),
                                                       image: UIImage(systemName: "tray.2"),
                                                       selectedImage: UIImage(systemName: "tray.2.fill"))
        self.navigationController = navigationController
        return navigationController
    }

    @MainActor
    static func push<Content: View>(_ view: Content, title: String)
    {
        let hosting = UIHostingController(rootView: view.environment(\.managedObjectContext, DatabaseManager.shared.viewContext))
        hosting.title = title
        hosting.view.backgroundColor = .clear
        hosting.navigationItem.largeTitleDisplayMode = .never
        self.navigationController?.pushViewController(hosting, animated: true)
    }
}

// MARK: - Shared bits

enum MochiTimeText
{
    static func ago(_ date: Date?) -> String?
    {
        guard let date else { return nil }
        if Date().timeIntervalSince(date) < 60 { return NSLocalizedString("just now", comment: "") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

extension Source
{
    /// "owner/repo" for GitHub sources, otherwise the website's name.
    var mochiDisplayURL: String {
        if let repo = MochiGitHubSource.repo(from: self.sourceURL) { return repo.fullName }
        if let host = self.sourceURL.host, host == "raw.githubusercontent.com"
        {
            let parts = self.sourceURL.path.split(separator: "/")
            if parts.count >= 2 { return "\(parts[0])/\(parts[1])" }
        }
        return self.sourceURL.host ?? self.sourceURL.absoluteString
    }

    var mochiIsBuiltIn: Bool { self.identifier == Source.altStoreIdentifier }

    var mochiUpdateCount: Int {
        self.apps.filter { $0.installedApp?.hasUpdate == true }.count
    }
}

struct MochiSourceIcon: View
{
    let url: URL?
    var size: CGFloat = 46

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: self.size * 0.26, style: .continuous)
                .fill(MochiColors.card2)
            if let url = self.url
            {
                AsyncImage(url: url) { phase in
                    if let image = phase.image
                    {
                        image.resizable().aspectRatio(contentMode: .fill)
                    }
                    else
                    {
                        Image(systemName: "shippingbox.fill").foregroundColor(MochiColors.lavender)
                    }
                }
            }
            else
            {
                Image(systemName: "shippingbox.fill").foregroundColor(MochiColors.lavender)
            }
        }
        .frame(width: self.size, height: self.size)
        .clipShape(RoundedRectangle(cornerRadius: self.size * 0.26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: self.size * 0.26, style: .continuous).stroke(MochiColors.line, lineWidth: 1))
    }
}

private extension View
{
    @ViewBuilder
    func mochiClearList() -> some View
    {
        if #available(iOS 16.0, *)
        {
            self.scrollContentBackground(.hidden)
        }
        else
        {
            self
        }
    }
}

// MARK: - Sources list

struct MochiSourcesView: View
{
    @Environment(\.managedObjectContext) private var viewContext

    @SwiftUI.FetchRequest(entity: Source.entity(), sortDescriptors: [NSSortDescriptor(keyPath: \Source.name, ascending: true)])
    private var sources: SwiftUI.FetchedResults<Source>

    @ObservedObject private var appUpdater = MochiAppUpdater.shared

    @State private var showAdd = false
    @State private var showImporter = false
    @State private var isRefreshing = false
    @State private var tick = 0
    @State private var toDelete: Source?
    @State private var message: String?

    private var orderedSources: [Source] {
        // Your sources first, MochiLoad's own (built-in) last.
        self.sources.filter { !$0.mochiIsBuiltIn } + self.sources.filter { $0.mochiIsBuiltIn }
    }

    var body: some View {
        let _ = self.tick

        List {
            Section {
                self.statusRow
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

            Section {
                ForEach(self.orderedSources, id: \.objectID) { source in
                    SwiftUI.Button {
                        MochiHaptics.tap()
                        MochiSourcesTab.push(MochiSourceDetailView(source: source), title: source.name)
                    } label: {
                        MochiSourceRow(source: source)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(MochiColors.card)
                    .swipeActions(edge: .trailing, allowsFullSwipe: !source.mochiIsBuiltIn) {
                        if !source.mochiIsBuiltIn
                        {
                            SwiftUI.Button(role: .destructive) {
                                self.toDelete = source
                            } label: {
                                Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        SwiftUI.Button {
                            UIPasteboard.general.url = source.sourceURL
                        } label: {
                            Label(NSLocalizedString("Copy Link", comment: ""), systemImage: "doc.on.doc")
                        }
                        if !source.mochiIsBuiltIn
                        {
                            SwiftUI.Button(role: .destructive) {
                                self.toDelete = source
                            } label: {
                                Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text(NSLocalizedString("Your sources", comment: "")).mochiSectionLabel()
            } footer: {
                Text(NSLocalizedString("Swipe left on a source to delete it. Apps you got from it stay on your iPhone.", comment: ""))
                    .font(.mochiBody(12))
                    .foregroundColor(MochiColors.dim)
            }

            Section {
                SwiftUI.Button {
                    MochiHaptics.tap()
                    self.showAdd = true
                } label: {
                    self.actionRow(icon: "plus.circle.fill", color: MochiColors.lavender,
                                   title: NSLocalizedString("Add a Source", comment: ""),
                                   detail: NSLocalizedString("A GitHub repo or a source link", comment: ""))
                }
                .listRowBackground(MochiColors.card)

                SwiftUI.Button {
                    MochiHaptics.tap()
                    self.showImporter = true
                } label: {
                    self.actionRow(icon: "square.and.arrow.down.fill", color: MochiColors.pink,
                                   title: NSLocalizedString("Import an App", comment: ""),
                                   detail: NSLocalizedString("Install an .ipa file from Files", comment: ""))
                }
                .listRowBackground(MochiColors.card)
            } header: {
                Text(NSLocalizedString("Add", comment: "")).mochiSectionLabel()
            }
        }
        .listStyle(.insetGrouped)
        .mochiClearList()
        .environment(\.colorScheme, .dark)
        .refreshable { await self.refresh() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    SwiftUI.Button { self.showAdd = true } label: { Label(NSLocalizedString("Add a Source", comment: ""), systemImage: "plus") }
                    SwiftUI.Button { self.showImporter = true } label: { Label(NSLocalizedString("Import an App (.ipa)", comment: ""), systemImage: "square.and.arrow.down") }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(MochiColors.lavender)
                }
                .accessibilityLabel(NSLocalizedString("Add", comment: ""))
            }
        }
        .sheet(isPresented: self.$showAdd) {
            MochiAddSourceSheet(initialText: MochiSourcesTab.pendingSourceURL?.absoluteString ?? "") { name in
                self.message = String(format: NSLocalizedString("Added %@", comment: ""), name)
            }
            .onDisappear { MochiSourcesTab.pendingSourceURL = nil }
        }
        .fileImporter(isPresented: self.$showImporter, allowedContentTypes: Self.ipaTypes, allowsMultipleSelection: false) { result in
            self.importIPA(result)
        }
        .confirmationDialog(String(format: NSLocalizedString("Delete “%@”?", comment: ""), self.toDelete?.name ?? ""),
                            isPresented: Binding(get: { self.toDelete != nil }, set: { if !$0 { self.toDelete = nil } }),
                            titleVisibility: .visible) {
            SwiftUI.Button(NSLocalizedString("Delete Source", comment: ""), role: .destructive) {
                guard let source = self.toDelete else { return }
                let identifier = source.identifier
                self.toDelete = nil
                MochiHaptics.warning()
                Task { try? await MochiSources.remove(identifier: identifier) }
            }
        } message: {
            Text(NSLocalizedString("Apps you got from it stay on your iPhone, but won't get updates from it anymore.", comment: ""))
        }
        .alert(self.message ?? "", isPresented: Binding(get: { self.message != nil }, set: { if !$0 { self.message = nil } })) {
            SwiftUI.Button(NSLocalizedString("OK", comment: ""), role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: self.viewContext)) { _ in self.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .mochiSourcesRefreshed)) { _ in self.tick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .mochiSourceDeepLink)) { _ in self.showAdd = true }
        .onAppear {
            if MochiSourcesTab.pendingSourceURL != nil { self.showAdd = true }
            self.appUpdater.reload()
        }
    }

    // MARK: Rows

    private var statusRow: some View {
        let updates = self.appUpdater.pendingNames.count
        return HStack(spacing: 12) {
            Image(systemName: updates > 0 ? "arrow.down.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(updates > 0 ? MochiColors.pink : MochiColors.ok)
            VStack(alignment: .leading, spacing: 2) {
                Text(updates > 0
                     ? String(format: updates == 1 ? NSLocalizedString("%d update available", comment: "") : NSLocalizedString("%d updates available", comment: ""), updates)
                     : NSLocalizedString("Everything is up to date", comment: ""))
                    .font(.mochiBody(15, .semibold))
                    .foregroundColor(MochiColors.text)
                Text(MochiTimeText.ago(MochiSources.lastRefresh).map { String(format: NSLocalizedString("Checked %@", comment: ""), $0) }
                     ?? NSLocalizedString("Pull down to check now", comment: ""))
                    .font(.mochiBody(12))
                    .foregroundColor(MochiColors.mutedText)
            }
            Spacer()
            if self.isRefreshing
            {
                ProgressView().tint(MochiColors.lavender)
            }
            else if updates > 0
            {
                SwiftUI.Button(NSLocalizedString("Update All", comment: "")) {
                    MochiHaptics.tap()
                    NotificationCenter.default.post(name: .mochiUpdateAllApps, object: nil)
                }
                .font(.mochiBody(14, .bold))
                .foregroundColor(MochiColors.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(MochiColors.gradient))
                .buttonStyle(.plain)
            }
            else
            {
                SwiftUI.Button {
                    Task { await self.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(MochiColors.lavender)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(MochiColors.lavender.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(NSLocalizedString("Check for Updates", comment: ""))
            }
        }
        .padding(14)
        .mochiGlass(cornerRadius: 20)
    }

    private func actionRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.mochiBody(15, .semibold)).foregroundColor(MochiColors.text)
                Text(detail).font(.mochiBody(12)).foregroundColor(MochiColors.mutedText)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    // MARK: Actions

    private func refresh() async
    {
        guard !self.isRefreshing else { return }
        self.isRefreshing = true
        await MochiSources.refreshAll(force: true)
        self.isRefreshing = false
        self.tick &+= 1
        MochiHaptics.success()
    }

    static var ipaTypes: [UTType] {
        var types: [UTType] = []
        if let ipa = UTType("com.apple.itunes.ipa") { types.append(ipa) }
        if let ipa = UTType(filenameExtension: "ipa"), !types.contains(ipa) { types.append(ipa) }
        return types.isEmpty ? [.data] : types
    }

    private func importIPA(_ result: Result<[URL], Error>)
    {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let folder = FileManager.default.uniqueTemporaryURL()
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do
        {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var coordinatorError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readable in
                do { try FileManager.default.copyItem(at: readable, to: copy) } catch { copyError = error }
            }
            if let error = coordinatorError ?? copyError { throw error }
        }
        catch
        {
            self.message = NSLocalizedString("MochiLoad couldn't read that file. Try saving it to On My iPhone first.", comment: "")
            return
        }

        NotificationCenter.default.post(name: AppDelegate.importAppDeepLinkNotification, object: nil,
                                        userInfo: [AppDelegate.importAppDeepLinkURLKey: copy])
    }
}

private struct MochiSourceRow: View
{
    @ObservedObject var source: Source

    var body: some View {
        let updates = self.source.mochiUpdateCount
        HStack(spacing: 12) {
            MochiSourceIcon(url: self.source.effectiveIconURL)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(self.source.name)
                        .font(.mochiTitle(17, .semibold))
                        .foregroundColor(MochiColors.text)
                        .lineLimit(1)
                    if self.source.mochiIsBuiltIn
                    {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(MochiColors.dim)
                            .accessibilityLabel(NSLocalizedString("Built in", comment: ""))
                    }
                }
                Text(self.source.mochiDisplayURL)
                    .font(.mochiMono(11))
                    .foregroundColor(MochiColors.mutedText)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if self.source.error != nil
                    {
                        Text(NSLocalizedString("Couldn't load · pull to retry", comment: ""))
                            .foregroundColor(MochiColors.warning)
                    }
                    else if let updated = MochiTimeText.ago(self.source.lastUpdatedDate)
                    {
                        Text(String(format: NSLocalizedString("Updated %@", comment: ""), updated))
                            .foregroundColor(MochiColors.dim)
                    }
                    let count = self.source.apps.count
                    Text("· " + String(format: count == 1 ? NSLocalizedString("%d app", comment: "") : NSLocalizedString("%d apps", comment: ""), count))
                        .foregroundColor(MochiColors.dim)
                }
                .font(.mochiBody(12))
            }

            Spacer(minLength: 4)

            if updates > 0
            {
                MochiBadge(text: updates == 1 ? NSLocalizedString("Update", comment: "") : String(format: NSLocalizedString("%d updates", comment: ""), updates),
                           color: MochiColors.pink)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(MochiColors.dim)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

// MARK: - Add Source

struct MochiAddSourceSheet: View
{
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isAdding = false
    @State private var errorMessage: String?
    let onAdded: (String) -> Void

    init(initialText: String = "", onAdded: @escaping (String) -> Void)
    {
        self._text = State(initialValue: initialText)
        self.onAdded = onAdded
    }

    var body: some View {
        NavigationView {
            ZStack {
                MochiAuroraBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(NSLocalizedString("Paste a GitHub repo or a source link. MochiLoad finds the apps and keeps them up to date.", comment: ""))
                            .font(.mochiBody(15))
                            .foregroundColor(MochiColors.mutedText)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            TextField(NSLocalizedString("github.com/owner/repo", comment: ""), text: self.$text)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .keyboardType(.URL)
                                .submitLabel(.go)
                                .onSubmit { self.add() }
                                .font(.mochiMono(14))
                                .foregroundColor(MochiColors.text)
                            SwiftUI.Button {
                                if let pasted = UIPasteboard.general.string { self.text = pasted.trimmingCharacters(in: .whitespacesAndNewlines) }
                            } label: {
                                Image(systemName: "doc.on.clipboard")
                                    .foregroundColor(MochiColors.lavender)
                            }
                            .accessibilityLabel(NSLocalizedString("Paste", comment: ""))
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MochiColors.line, lineWidth: 1))

                        if let errorMessage = self.errorMessage
                        {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.mochiBody(13))
                                .foregroundColor(MochiColors.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        SwiftUI.Button {
                            self.add()
                        } label: {
                            if self.isAdding
                            {
                                ProgressView().tint(MochiColors.ink)
                            }
                            else
                            {
                                Label(NSLocalizedString("Add Source", comment: ""), systemImage: "plus")
                            }
                        }
                        .buttonStyle(MochiPrimaryButtonStyle(isEnabled: !self.isAdding && !self.text.isEmpty))
                        .disabled(self.isAdding || self.text.isEmpty)

                        Text(NSLocalizedString("Works with", comment: "")).mochiSectionLabel().padding(.top, 6)
                        VStack(alignment: .leading, spacing: 10) {
                            self.hint("chevron.left.forwardslash.chevron.right", NSLocalizedString("GitHub repos with releases that have an .ipa attached", comment: ""))
                            self.hint("doc.text", NSLocalizedString("AltStore, SideStore and Feather source links (.json)", comment: ""))
                            self.hint("lock.shield", NSLocalizedString("Only add sources from people you trust.", comment: ""))
                        }
                        .padding(16)
                        .mochiGlass(cornerRadius: 18)

                        if !self.hasDefaultSource
                        {
                            SwiftUI.Button {
                                self.text = MochiSources.defaultSourceURL.absoluteString
                                self.add()
                            } label: {
                                Label(NSLocalizedString("Add MochiChange again", comment: ""), systemImage: "location.circle.fill")
                            }
                            .buttonStyle(MochiSecondaryButtonStyle())
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle(NSLocalizedString("Add a Source", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SwiftUI.Button(NSLocalizedString("Cancel", comment: "")) { self.dismiss() }
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var hasDefaultSource: Bool {
        guard let identifier = try? Source.sourceID(from: MochiSources.defaultSourceURL) else { return true }
        return Source.first(satisfying: NSPredicate(format: "%K == %@", #keyPath(Source.identifier), identifier),
                            in: DatabaseManager.shared.viewContext) != nil
    }

    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(MochiColors.lavender).frame(width: 22)
            Text(text).font(.mochiBody(13)).foregroundColor(MochiColors.mutedText).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func add()
    {
        let input = self.text
        guard !input.isEmpty, !self.isAdding else { return }
        self.isAdding = true
        self.errorMessage = nil
        Task { @MainActor in
            do
            {
                let name = try await MochiSources.add(input: input)
                MochiHaptics.success()
                self.isAdding = false
                self.dismiss()
                self.onAdded(name)
            }
            catch
            {
                MochiHaptics.warning()
                self.isAdding = false
                self.errorMessage = Self.friendly(error)
            }
        }
    }

    private static func friendly(_ error: Error) -> String
    {
        if error is URLError || (error as NSError).domain == NSURLErrorDomain
        {
            if (error as? URLError)?.code == .badURL { return NSLocalizedString("That doesn't look like a link. Try github.com/owner/repo.", comment: "") }
            return NSLocalizedString("Couldn't reach that link. Check your internet and the spelling.", comment: "")
        }
        if error is DecodingError || (error as NSError).domain.contains("DecodingError")
        {
            return NSLocalizedString("That link isn't a source. Use a GitHub repo or a source .json link.", comment: "")
        }
        return error.localizedDescription
    }
}
