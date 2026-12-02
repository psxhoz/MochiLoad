//
//  TabBarController.swift
//  AltStore
//
//  Created by Riley Testut on 9/19/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import SwiftUI

extension TabBarController
{
    /// MochiLoad: Home, Sources, My Apps, Settings. (SideStore's Browse tab is gone.)
    private enum Tab: Int, CaseIterable
    {
        case news
        case sources
        case myApps
        case settings
    }

    /// Positions of the tabs in Main.storyboard (before MochiLoad rearranges them).
    private enum StoryboardTab: Int
    {
        case news, sources, browse, myApps, settings
    }
}

final class TabBarController: UITabBarController
{
    private var initialSegue: (identifier: String, sender: Any?)?
    
    private var _viewDidAppear = false
    
    // MochiLoad: moving aurora background shown behind every tab
    private var mochiBackgroundHost: UIHostingController<MochiAuroraBackground>?
    
    // MochiLoad: the full (expert) settings screen, opened from the simple Settings.
    private var mochiFullSettingsViewController: UIViewController?
    
    required init?(coder aDecoder: NSCoder)
    {
        super.init(coder: aDecoder)
        
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.presentSources(_:)), name: AppDelegate.addSourceDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.openErrorLog(_:)), name: ToastView.openErrorLogNotification, object: nil)
    }
    
    override func viewDidLoad() 
    {
        super.viewDidLoad()
        debugLog("[TabBarController] viewDidLoad()")
        
        // MochiLoad: Home instead of News, the Feather-style Sources instead of SideStore's, and no Browse.
        if let storyboardTabs = self.viewControllers, storyboardTabs.count > StoryboardTab.settings.rawValue
        {
            let tabs: [UIViewController] = [
                MochiHomeTab.makeNavigationController(),
                MochiSourcesTab.makeNavigationController(),
                storyboardTabs[StoryboardTab.myApps.rawValue],
                storyboardTabs[StoryboardTab.settings.rawValue],
            ]
            self.setViewControllers(tabs, animated: false)
        }
        
        // MochiLoad: simple Settings first; the full (expert) settings are pushed from it.
        if let settingsNavigation = self.viewControllers?[Tab.settings.rawValue] as? UINavigationController,
           let fullSettings = settingsNavigation.viewControllers.first
        {
            self.mochiFullSettingsViewController = fullSettings
            let simple = UIHostingController(rootView: MochiSettingsView())
            simple.title = NSLocalizedString("Settings", comment: "")
            simple.view.backgroundColor = .clear
            settingsNavigation.setViewControllers([simple], animated: false)
        }
        
        self.mochiApplyTabIcons()
        
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiRefreshAllApps(_:)), name: .mochiRefreshAllApps, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenPairing(_:)), name: .mochiOpenPairing, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenSettings(_:)), name: .mochiOpenSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenMyApps(_:)), name: .mochiOpenMyApps, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiUpdateMochiLoad(_:)), name: .mochiUpdateMochiLoad, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenFixIt(_:)), name: .mochiOpenFixIt, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiUpdateAllApps(_:)), name: .mochiUpdateAllApps, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenCertificate(_:)), name: .mochiOpenCertificate, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiSignIn(_:)), name: .mochiSignIn, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiOpenAllSettings(_:)), name: .mochiOpenAllSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.mochiAppDidBecomeActive(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)

        // MochiLoad: dark look everywhere, with the chosen accent color.
        self.overrideUserInterfaceStyle = .dark
        self.view.window?.overrideUserInterfaceStyle = .dark
        self.mochiInstallBackground()
        
        // MochiLoad: keep the aurora visible when switching tabs. (Overriding tabBar(_:didSelect:) and
        // calling super crashed on recent iOS, where UITabBarController no longer implements it.)
        if self.delegate == nil
        {
            self.delegate = self
        }
    }
    
    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        debugLog("[TabBarController] viewDidAppear() — TabBarController is now visible")
        
        let isFirstAppearance = !_viewDidAppear
        _viewDidAppear = true
        self.mochiMakeSelectedTabTransparent()
        if MochiSafeMode.isActive && !MochiSafeMode.didShowNotice
        {
            MochiSafeMode.didShowNotice = true
            let alert = UIAlertController(title: NSLocalizedString("Safe Mode", comment: ""),
                                          message: NSLocalizedString("MochiLoad closed unexpectedly a few times, so it opened in Safe Mode. Automatic refreshing and updating are paused until it opens normally again. Everything else works.\n\nIf this keeps happening, send the crash details to whoever set MochiLoad up for you.", comment: ""),
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in
                MochiCrashReporter.presentPendingReportIfNeeded(from: self)
            })
            self.present(alert, animated: true)
        }
        else
        {
            MochiCrashReporter.presentPendingReportIfNeeded(from: self)
        }
        
        // MochiLoad: the "app became active" event at launch fires before this screen exists,
        // so run the open-the-app automation once here too.
        if isFirstAppearance
        {
            Task { @MainActor in await MochiSources.setUpIfNeeded() }
            MochiCertificateReminder.schedule()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.mochiAppDidBecomeActive(Notification(name: UIApplication.didBecomeActiveNotification))
            }
        }
        
        if let (identifier, sender) = self.initialSegue
        {
            self.initialSegue = nil
            self.performSegue(withIdentifier: identifier, sender: sender)
        }
    }
    
    override func performSegue(withIdentifier identifier: String, sender: Any?)
    {
        guard _viewDidAppear else {
            self.initialSegue = (identifier, sender)
            return
        }
        
        super.performSegue(withIdentifier: identifier, sender: sender)
    }
}

extension TabBarController
{
    @objc func presentSources(_ sender: Any)
    {
        if let presentedViewController = self.presentedViewController
        {
            presentedViewController.dismiss(animated: true) {
                self.presentSources(sender)
            }
            
            return
        }
                
        self.selectedIndex = Tab.sources.rawValue
        MochiSourcesTab.navigationController?.popToRootViewController(animated: false)
        
        if let notification = (sender as? Notification), let sourceURL = notification.userInfo?[AppDelegate.addSourceDeepLinkURLKey] as? URL
        {
            MochiSourcesTab.pendingSourceURL = sourceURL
            NotificationCenter.default.post(name: .mochiSourceDeepLink, object: nil)
        }
    }
}

// MochiLoad: let the aurora background show through the main screens. Needs proper testing per screen.
extension TabBarController
{
    fileprivate func mochiInstallBackground()
    {
        guard self.mochiBackgroundHost == nil else { return }
        
        let host = UIHostingController(rootView: MochiAuroraBackground())
        host.view.backgroundColor = MochiColors.uiInk
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        self.view.insertSubview(host.view, at: 0)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: self.view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
        ])
        self.mochiBackgroundHost = host
        
        // Glassy bars so the colors show behind them too.
        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithTransparentBackground()
        // MochiWare fonts: Fredoka titles.
        let titleAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: MochiColors.uiText, .font: MochiFonts.uiTitle(17, weight: .semibold)]
        let largeTitleAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: MochiColors.uiText, .font: MochiFonts.uiTitle(34, weight: .bold)]
        navigationAppearance.titleTextAttributes = titleAttributes
        navigationAppearance.largeTitleTextAttributes = largeTitleAttributes
        let scrolledAppearance = UINavigationBarAppearance()
        scrolledAppearance.configureWithDefaultBackground()
        scrolledAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        scrolledAppearance.backgroundColor = MochiColors.uiInk.withAlphaComponent(0.55)
        scrolledAppearance.shadowColor = UIColor.white.withAlphaComponent(0.075)
        scrolledAppearance.titleTextAttributes = titleAttributes
        scrolledAppearance.largeTitleTextAttributes = largeTitleAttributes
        
        for case let navigationController as UINavigationController in self.viewControllers ?? []
        {
            navigationController.navigationBar.scrollEdgeAppearance = navigationAppearance
            navigationController.navigationBar.standardAppearance = scrolledAppearance
        }
        
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        tabAppearance.backgroundColor = MochiColors.uiInk.withAlphaComponent(0.6)
        tabAppearance.shadowColor = UIColor.white.withAlphaComponent(0.075)
        let tabFont = MochiFonts.uiBody(10, weight: .bold)
        for itemAppearance in [tabAppearance.stackedLayoutAppearance, tabAppearance.inlineLayoutAppearance, tabAppearance.compactInlineLayoutAppearance]
        {
            itemAppearance.normal.titleTextAttributes = [.font: tabFont]
            itemAppearance.selected.titleTextAttributes = [.font: tabFont]
        }
        self.tabBar.standardAppearance = tabAppearance
        self.tabBar.scrollEdgeAppearance = tabAppearance
    }
    
    fileprivate func mochiMakeSelectedTabTransparent()
    {
        guard let navigationController = self.selectedViewController as? UINavigationController else { return }
        navigationController.view.backgroundColor = .clear
        
        for viewController in navigationController.viewControllers
        {
            guard viewController.isViewLoaded else { continue }
            viewController.view.backgroundColor = .clear
            (viewController as? UICollectionViewController)?.collectionView.backgroundColor = .clear
            (viewController as? UITableViewController)?.tableView.backgroundColor = .clear
        }
    }
}

private extension TabBarController
{
    @objc func importApp(_ notification: Notification)
    {
        self.selectedIndex = Tab.myApps.rawValue
    }

    @objc func openErrorLog(_ notification: Notification)
    {
        self.presentedViewController?.dismiss(animated: false)
        self.selectedIndex = Tab.settings.rawValue
        guard let settingsNavigation = self.viewControllers?[Tab.settings.rawValue] as? UINavigationController,
              let fullSettings = self.mochiFullSettingsViewController else { return }
        
        // Error Log lives under the full settings: open those, then the log.
        settingsNavigation.popToRootViewController(animated: false)
        settingsNavigation.pushViewController(fullSettings, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard settingsNavigation.topViewController === fullSettings else { return }
            fullSettings.performSegue(withIdentifier: "showErrorLog", sender: nil)
        }
    }
}

extension TabBarController: UITabBarControllerDelegate
{
    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController)
    {
        self.mochiMakeSelectedTabTransparent()
        self.mochiBounceSelectedTab()
    }
    
    /// MochiLoad: a little bounce and a light tap when switching tabs.
    private func mochiBounceSelectedTab()
    {
        MochiHaptics.select()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        
        // The tab buttons are private views, so find them by position, left to right.
        let buttons = self.tabBar.subviews
            .filter { $0 is UIControl }
            .sorted { $0.frame.minX < $1.frame.minX }
        guard self.selectedIndex < buttons.count else { return }
        let button = buttons[self.selectedIndex]
        
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            button.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        } completion: { _ in
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 6, options: [.allowUserInteraction]) {
                button.transform = .identity
            }
        }
    }
}

// MochiLoad: actions coming from the Home tab, and refreshing automatically when the app opens.
extension TabBarController
{
    private static var mochiLastAutoRefresh: Date?
    private static var mochiLastAutomation: Date?
    
    private var mochiMyAppsViewController: MyAppsViewController? {
        guard let tabs = self.viewControllers, tabs.count > Tab.myApps.rawValue,
              let navigationController = tabs[Tab.myApps.rawValue] as? UINavigationController else { return nil }
        return navigationController.viewControllers.first as? MyAppsViewController
    }
    
    @objc func mochiRefreshAllApps(_ notification: Notification)
    {
        guard let myApps = self.mochiMyAppsViewController else { return }
        self.selectedIndex = Tab.myApps.rawValue
        self.mochiMakeSelectedTabTransparent()
        myApps.loadViewIfNeeded()
        DispatchQueue.main.async {
            myApps.mochiStartRefreshAll()
        }
    }
    
    @objc func mochiOpenMyApps(_ notification: Notification)
    {
        self.selectedIndex = Tab.myApps.rawValue
        self.mochiMakeSelectedTabTransparent()
    }
    
    @objc func mochiOpenSettings(_ notification: Notification)
    {
        self.presentedViewController?.dismiss(animated: false)
        self.selectedIndex = Tab.settings.rawValue
        (self.selectedViewController as? UINavigationController)?.popToRootViewController(animated: false)
        self.mochiMakeSelectedTabTransparent()
    }
    
    @objc func mochiSignIn(_ notification: Notification)
    {
        Task { @MainActor in
            do
            {
                _ = try await AuthManager.shared.signIn(presentingViewController: self)
                MochiHaptics.success()
            }
            catch is CancellationError {}
            catch
            {
                ToastView(error: error).show(in: self)
            }
            NotificationCenter.default.post(name: .mochiAccountChanged, object: nil)
        }
    }
    
    @objc func mochiOpenAllSettings(_ notification: Notification)
    {
        guard let settingsNavigation = self.viewControllers?[Tab.settings.rawValue] as? UINavigationController,
              let fullSettings = self.mochiFullSettingsViewController else { return }
        self.selectedIndex = Tab.settings.rawValue
        if settingsNavigation.viewControllers.contains(fullSettings)
        {
            settingsNavigation.popToViewController(fullSettings, animated: true)
        }
        else
        {
            settingsNavigation.pushViewController(fullSettings, animated: true)
        }
    }
    
    /// MochiLoad's own tab icons (nothing from SideStore).
    private func mochiApplyTabIcons()
    {
        let icons: [Tab: (String, String)] = [
            .news: ("pawprint", "pawprint.fill"),
            .sources: ("tray.2", "tray.2.fill"),
            .myApps: ("square.grid.2x2", "square.grid.2x2.fill"),
            .settings: ("slider.horizontal.3", "slider.horizontal.3"),
        ]
        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        for (tab, names) in icons
        {
            guard let controllers = self.viewControllers, tab.rawValue < controllers.count else { continue }
            let controller = controllers[tab.rawValue]
            controller.tabBarItem.image = (UIImage(systemName: names.0) ?? UIImage(systemName: "circle"))?.withConfiguration(configuration)
            controller.tabBarItem.selectedImage = (UIImage(systemName: names.1) ?? UIImage(systemName: "circle.fill"))?.withConfiguration(configuration)
        }
    }
    
    @objc func mochiUpdateAllApps(_ notification: Notification)
    {
        Task { @MainActor in
            do { try await ensureMinimuxerReady() }
            catch
            {
                ToastView(text: NSLocalizedString("Turn on LocalDevVPN first", comment: ""),
                          detailText: NSLocalizedString("Then tap Update All again.", comment: "")).show(in: self)
                return
            }
            await MochiAppUpdater.shared.update(MochiAppUpdater.shared.appsWithUpdates(), presentingViewController: self, automatic: false)
        }
    }
    
    @objc func mochiOpenCertificate(_ notification: Notification)
    {
        guard let tabs = self.viewControllers, let home = tabs.first as? UINavigationController else { return }
        self.presentedViewController?.dismiss(animated: false)
        self.selectedIndex = Tab.news.rawValue
        let certificate = UIHostingController(rootView: MochiCertificateView())
        certificate.title = NSLocalizedString("Your Certificate", comment: "")
        certificate.view.backgroundColor = .clear
        home.pushViewController(certificate, animated: true)
    }
    
    @objc func mochiOpenFixIt(_ notification: Notification)
    {
        guard let tabs = self.viewControllers, let home = tabs.first as? UINavigationController else { return }
        self.presentedViewController?.dismiss(animated: false)
        self.selectedIndex = Tab.news.rawValue
        if home.topViewController is UIHostingController<MochiFixItView> { return }
        let fixIt = UIHostingController(rootView: MochiFixItView())
        fixIt.title = NSLocalizedString("Fix It", comment: "")
        fixIt.view.backgroundColor = .clear
        home.pushViewController(fixIt, animated: true)
    }
    
    @objc func mochiOpenPairing(_ notification: Notification)
    {
        guard let tabs = self.viewControllers, let home = tabs.first as? UINavigationController else { return }
        self.selectedIndex = Tab.news.rawValue
        let pairing = UIHostingController(rootView: PairingFileManagementView())
        pairing.title = NSLocalizedString("Pair This iPhone", comment: "")
        home.pushViewController(pairing, animated: true)
    }
    
    @objc func mochiUpdateMochiLoad(_ notification: Notification)
    {
        MochiSelfUpdater.shared.startUpdate(presentingViewController: self)
    }
    
    /// MochiLoad automation when the app opens: install a new MochiLoad version first (it closes the app),
    /// otherwise refresh apps that expire within 2 days. Both only run when LocalDevVPN is on.
    @objc func mochiAppDidBecomeActive(_ notification: Notification)
    {
        guard DatabaseManager.shared.isStarted else { return }
        MochiSelfUpdater.appDidOpen()
        
        // Safe mode: nothing automatic until MochiLoad opens normally again.
        guard !MochiSafeMode.isActive else { return }
        
        // "Refresh Now" from a notification: refresh right away (when connected).
        if MochiNotificationActions.consumePendingRefresh()
        {
            Task { @MainActor in
                do { try await ensureMinimuxerReady() }
                catch
                {
                    ToastView(text: NSLocalizedString("Turn on LocalDevVPN to refresh", comment: ""),
                              detailText: NSLocalizedString("Then tap Refresh All Apps on Home.", comment: "")).show(in: self)
                    return
                }
                Self.mochiLastAutoRefresh = Date()
                self.mochiMyAppsViewController?.loadViewIfNeeded()
                self.mochiMyAppsViewController?.mochiStartRefreshAll()
            }
            return
        }
        
        if let last = Self.mochiLastAutomation, Date().timeIntervalSince(last) < 5 * 60 { return }
        Self.mochiLastAutomation = Date()
        
        Task { @MainActor in
            if await MochiSelfUpdater.shared.autoUpdateIfNeeded(presentingViewController: self)
            {
                debugLog("[MochiLoad] Updating MochiLoad automatically.")
                return
            }
            
            if await MochiAppUpdater.shared.autoUpdateIfNeeded(presentingViewController: self)
            {
                debugLog("[MochiLoad] Updated apps automatically.")
                return
            }
            
            guard MochiAutomation.autoRefreshOnOpen else { return }
            if let last = Self.mochiLastAutoRefresh, Date().timeIntervalSince(last) < 30 * 60 { return }
            
            let soon = Date().addingTimeInterval(2 * 24 * 60 * 60)
            let needsRefresh = InstalledApp.fetchActiveApps(in: DatabaseManager.shared.viewContext).contains { $0.expirationDate < soon }
            guard needsRefresh, PairingFileManager.shared.fetchPairingFile() != nil else { return }
            
            do
            {
                // Only when LocalDevVPN is on; otherwise stay quiet and let Home explain.
                try await ensureMinimuxerReady()
            }
            catch
            {
                debugLog("[MochiLoad] Skipping refresh on open: not connected (\(error))")
                return
            }
            
            guard let myApps = self.mochiMyAppsViewController else { return }
            Self.mochiLastAutoRefresh = Date()
            debugLog("[MochiLoad] Apps expire within 2 days; refreshing automatically.")
            myApps.loadViewIfNeeded()
            myApps.mochiStartRefreshAll()
        }
    }
}
