//
//  MochiSmokeTest.swift
//  MochiLoad
//
//  Automatic crash test, used by CI only. When MochiLoad is launched in the iOS Simulator with
//  `-MochiSmokeTest`, it taps through every tab and opens every Settings screen by itself, the way
//  a person would, in the "fresh install" state (signed out, not paired). If anything crashes, the
//  process dies before printing "MOCHI_SMOKE: DONE" and the build fails before reaching anyone's phone.
//  Without the launch argument this does nothing.
//

import UIKit

enum MochiSmokeTest
{
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-MochiSmokeTest")
    }

    private static var steps: [(name: String, action: () -> Void)] = []
    private static let stepDelay: TimeInterval = 2.0

    static func log(_ message: String)
    {
        print("MOCHI_SMOKE: \(message)")
        fflush(stdout)
    }

    /// Called from the app delegate at launch.
    static func start()
    {
        guard self.isEnabled else { return }
        self.log("start")

        // Show every Settings row so every screen gets opened.
        SettingsViewController.mochiShowsAdvanced = true
        // Skip the first-time setup steps so the main screen opens (still signed out and not paired).
        UserDefaults.standard.hasCompletedOnboarding = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            self.waitForTabs(attempt: 0)
        }
    }

    // MARK: - Finding screens

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }

    private static func describeTop() -> String
    {
        var controller = self.keyWindow?.rootViewController
        var names: [String] = []
        while let current = controller
        {
            names.append(String(describing: type(of: current)))
            controller = current.presentedViewController
        }
        return names.joined(separator: " > ")
    }

    private static func findTabBarController() -> TabBarController?
    {
        var controller = self.keyWindow?.rootViewController
        while let current = controller
        {
            if let tabs = current as? TabBarController { return tabs }
            if let tabs = current.children.compactMap({ $0 as? TabBarController }).first { return tabs }
            controller = current.presentedViewController
        }
        return nil
    }

    private static func waitForTabs(attempt: Int)
    {
        if let tabs = self.findTabBarController()
        {
            self.log("tabs ready (\(self.describeTop()))")
            self.buildSteps(tabs)
            self.runNextStep()
        }
        else if attempt < 40
        {
            if attempt % 5 == 0 { self.log("waiting for main screen: \(self.describeTop())") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.waitForTabs(attempt: attempt + 1) }
        }
        else
        {
            self.log("STUCK: main screen never appeared (\(self.describeTop()))")
            self.finish()
        }
    }

    // MARK: - Steps

    private static func add(_ name: String, _ action: @escaping () -> Void)
    {
        self.steps.append((name, action))
    }

    private static func buildSteps(_ tabs: TabBarController)
    {
        // Whatever is on top at launch (setup screens) gets shown first, then closed.
        self.add("close launch sheets") { self.closeEverything(tabs) }

        let tabCount = tabs.viewControllers?.count ?? 0
        for round in 0..<2
        {
            for index in 0..<tabCount
            {
                self.add("tab \(index) (round \(round + 1))") {
                    self.select(tabIndex: index, in: tabs)
                }
                self.add("scroll tab \(index)") {
                    self.scrollEverything(in: tabs.selectedViewController)
                }
            }
        }

        self.add("app becomes active") {
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }
        self.add("app goes to background and back") {
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        // Home buttons
        self.add("home: open pairing") {
            self.select(tabIndex: 0, in: tabs)
            NotificationCenter.default.post(name: .mochiOpenPairing, object: nil)
        }
        self.add("close pairing") { self.closeEverything(tabs) }
        self.add("home: open my apps") { NotificationCenter.default.post(name: .mochiOpenMyApps, object: nil) }
        self.add("home: refresh all (not paired)") {
            self.select(tabIndex: 0, in: tabs)
            NotificationCenter.default.post(name: .mochiRefreshAllApps, object: nil)
        }
        self.add("close refresh") { self.closeEverything(tabs) }
        self.add("home: update MochiLoad") { NotificationCenter.default.post(name: .mochiUpdateMochiLoad, object: nil) }
        self.add("close update") { self.closeEverything(tabs) }

        self.add("home: update all apps (none)") { NotificationCenter.default.post(name: .mochiUpdateAllApps, object: nil) }
        self.add("close update all") { self.closeEverything(tabs) }
        self.add("home: open Fix It") { NotificationCenter.default.post(name: .mochiOpenFixIt, object: nil) }
        self.add("scroll Fix It") { self.scrollEverything(in: tabs.selectedViewController) }
        self.add("wait for checks") {}
        self.add("close Fix It") { self.closeEverything(tabs) }

        // Sources (Feather-style)
        self.add("sources: refresh") {
            self.select(tabIndex: 1, in: tabs)
            Task { @MainActor in await MochiSources.refreshAll(force: true) }
        }
        self.add("wait for sources") {}
        self.add("sources: open each source") {
            let context = DatabaseManager.shared.viewContext
            let sources = Source.all(in: context)
            self.log("sources: \(sources.map { $0.name })")
            if let source = sources.first(where: { !$0.mochiIsBuiltIn }) ?? sources.first
            {
                Task { @MainActor in MochiSourcesTab.push(MochiSourceDetailView(source: source), title: source.name) }
            }
        }
        self.add("scroll source") { self.scrollEverything(in: tabs.selectedViewController) }
        self.add("close source") { self.closeEverything(tabs) }
        self.add("sources: add source deep link") {
            NotificationCenter.default.post(name: AppDelegate.addSourceDeepLinkNotification, object: nil,
                                            userInfo: [AppDelegate.addSourceDeepLinkURLKey: URL(string: "https://github.com/psxhoz/mochichange-releases")!])
        }
        self.add("close add source") { self.closeEverything(tabs) }

        // Certificate import, with test certificates the crash test script made (see make_test_certificate.py).
        self.add("certificate import test") {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("MochiSmokeCert")
            var items: [(String, URL)] = []
            for name in ["legacy.zip", "modern.zip"]
            {
                let url = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { items.append((name, url)) }
            }
            let picked = folder.appendingPathComponent("folder/certs_00008030-001", isDirectory: true)
            if FileManager.default.fileExists(atPath: picked.path) { items.append(("folder", picked)) }
            if items.isEmpty { self.log("cert test: no test certificates (skipped)") }

            Task { @MainActor in
                for (name, url) in items
                {
                    do
                    {
                        let summary = try await MochiCertificateImporter.importCertificate(from: [url], typedPassword: "")
                        let active = MochiPaidCertificate.activeProfile != nil
                        let readiness = MochiPaidCertificate.readiness
                        let noComputer = MochiPaidCertificate.installsWithoutComputer("com.psxhoz.mochilocation")
                        self.log("cert \(name): OK (\(summary.teamName), active: \(active), readiness: \(readiness), installs without computer: \(noComputer))")
                        if !active || readiness != .ready || !noComputer
                        {
                            self.log("cert \(name): FAILED it was added but can't sign apps")
                        }
                    }
                    catch
                    {
                        self.log("cert \(name): FAILED \(error.localizedDescription) [\(error)]")
                    }
                    MochiPaidCertificate.remove()
                }
                self.log("cert test: finished")
            }
        }
        self.add("local install server test") {
            Task.detached {
                do
                {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiServerTest-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: folder) }
                    var bytes = [UInt8](repeating: 0, count: 3 * 1024 * 1024 + 123)
                    for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
                    let original = Data(bytes)
                    let file = folder.appendingPathComponent("test.ipa")
                    try original.write(to: file)

                    let server = try MochiLocalServer(fileURL: file)
                    try server.start()
                    defer { server.stop() }
                    let url = URL(string: "http://127.0.0.1:\(server.port)\(server.payloadPath)")!

                    let (whole, response) = try await URLSession.shared.data(from: url)
                    let wholeOK = (response as? HTTPURLResponse)?.statusCode == 200 && whole == original && server.state.payloadFinished

                    var request = URLRequest(url: url)
                    request.setValue("bytes=100-199", forHTTPHeaderField: "Range")
                    let (part, partResponse) = try await URLSession.shared.data(for: request)
                    let partOK = (partResponse as? HTTPURLResponse)?.statusCode == 206 && part == original.subdata(in: 100 ..< 200)

                    let missing = URL(string: "http://127.0.0.1:\(server.port)/nope.ipa")!
                    let (_, missingResponse) = try await URLSession.shared.data(from: missing)
                    let missingOK = (missingResponse as? HTTPURLResponse)?.statusCode == 404

                    if wholeOK && partOK && missingOK
                    {
                        self.log("server: OK (whole file, range, 404)")
                    }
                    else
                    {
                        self.log("server: FAILED whole=\(wholeOK) range=\(partOK) 404=\(missingOK)")
                    }
                }
                catch
                {
                    self.log("server: FAILED \(error)")
                }

                if let problem = await MochiOTAInstaller.checkManifestHelper()
                {
                    self.log("manifest helper: unreachable from CI (\(problem))")
                }
                else
                {
                    self.log("manifest helper: OK")
                }
            }
        }
        self.add("wait for certificate test") {}
        self.add("wait for certificate test (2)") {}

        self.add("open certificate screen") { NotificationCenter.default.post(name: .mochiOpenCertificate, object: nil) }
        self.add("scroll certificate screen") { self.scrollEverything(in: tabs.selectedViewController) }
        self.add("close certificate screen") { self.closeEverything(tabs) }

        // Every Settings screen
        self.add("open settings") { NotificationCenter.default.post(name: .mochiOpenSettings, object: nil) }
        self.add("scroll simple settings") { self.scrollEverything(in: tabs.selectedViewController) }
        self.add("settings: sign in sheet") { NotificationCenter.default.post(name: .mochiSignIn, object: nil) }
        self.add("close sign in") { self.closeEverything(tabs) }
        self.add("settings: error log") { NotificationCenter.default.post(name: ToastView.openErrorLogNotification, object: nil) }
        self.add("close error log") { self.closeEverything(tabs) }
        self.add("open all settings") { NotificationCenter.default.post(name: .mochiOpenAllSettings, object: nil) }
        self.add("settings: queue rows") {
            guard let settings = self.settingsViewController(in: tabs) else {
                self.log("settings screen not found")
                return
            }
            settings.tableView.reloadData()
            let rows = settings.mochiSmokeTestIndexPaths()
            self.log("settings rows to open: \(rows.count)")

            // Insert row steps right after this one.
            var rowSteps: [(name: String, action: () -> Void)] = []
            for indexPath in rows
            {
                rowSteps.append(("settings row \(indexPath.section).\(indexPath.row)", {
                    guard let settings = self.settingsViewController(in: tabs) else { return }
                    guard indexPath.section < settings.tableView.numberOfSections,
                          indexPath.row < settings.tableView.numberOfRows(inSection: indexPath.section) else { return }
                    settings.tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                    settings.tableView(settings.tableView, didSelectRowAt: indexPath)
                }))
                rowSteps.append(("scroll opened screen", {
                    self.scrollEverything(in: tabs.selectedViewController)
                }))
                rowSteps.append(("back to settings", { self.closeEverything(tabs) }))
            }
            self.steps.insert(contentsOf: rowSteps, at: 0)
        }
        self.add("settings: simple mode") {
            SettingsViewController.mochiShowsAdvanced = false
            self.settingsViewController(in: tabs)?.tableView.reloadData()
        }
        self.add("scroll settings") { self.scrollEverything(in: tabs.selectedViewController) }

        // Back to every tab once more after all of that.
        for index in 0..<tabCount
        {
            self.add("final tab \(index)") { self.select(tabIndex: index, in: tabs) }
        }
    }

    private static func runNextStep()
    {
        guard !self.steps.isEmpty else {
            self.log("DONE")
            self.finish()
            return
        }

        let step = self.steps.removeFirst()
        self.log("step: \(step.name)")
        step.action()

        DispatchQueue.main.asyncAfter(deadline: .now() + self.stepDelay) {
            self.runNextStep()
        }
    }

    private static func finish()
    {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            exit(0)
        }
    }

    // MARK: - Actions

    private static func select(tabIndex index: Int, in tabs: TabBarController)
    {
        guard let controllers = tabs.viewControllers, index < controllers.count else { return }
        let controller = controllers[index]
        // Go through the delegate like a real tap does.
        if tabs.delegate?.tabBarController?(tabs, shouldSelect: controller) == false { return }
        tabs.selectedIndex = index
        tabs.delegate?.tabBarController?(tabs, didSelect: controller)
    }

    private static func closeEverything(_ tabs: TabBarController)
    {
        if let presented = tabs.presentedViewController
        {
            self.log("closing \(String(describing: type(of: presented)))")
            presented.dismiss(animated: false)
        }
        if let navigationController = tabs.selectedViewController as? UINavigationController
        {
            // Stay on the full settings screen if it's open, so its rows can be tested one by one.
            if let settings = navigationController.viewControllers.first(where: { $0 is SettingsViewController })
            {
                navigationController.popToViewController(settings, animated: false)
            }
            else
            {
                navigationController.popToRootViewController(animated: false)
            }
        }
    }

    private static func settingsViewController(in tabs: TabBarController) -> SettingsViewController?
    {
        for case let navigationController as UINavigationController in tabs.viewControllers ?? []
        {
            if let settings = navigationController.viewControllers.first(where: { $0 is SettingsViewController }) as? SettingsViewController
            {
                return settings
            }
        }
        return nil
    }

    private static func scrollEverything(in controller: UIViewController?)
    {
        guard let controller else { return }
        var top: UIViewController = controller
        if let navigationController = controller as? UINavigationController, let visible = navigationController.visibleViewController
        {
            top = visible
        }
        if let presented = top.presentedViewController
        {
            top = presented
        }

        func scroll(_ view: UIView, depth: Int)
        {
            guard depth < 12 else { return }
            if let scrollView = view as? UIScrollView, scrollView.contentSize.height > scrollView.bounds.height
            {
                let bottom = CGPoint(x: 0, y: scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
                scrollView.setContentOffset(bottom, animated: false)
                scrollView.layoutIfNeeded()
                scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: false)
            }
            for subview in view.subviews
            {
                scroll(subview, depth: depth + 1)
            }
        }

        if top.isViewLoaded
        {
            scroll(top.view, depth: 0)
        }
    }
}
