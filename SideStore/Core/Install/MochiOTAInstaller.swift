//
//  MochiOTAInstaller.swift
//  MochiLoad
//
//  Installs an app signed with your paid certificate the way Feather does: no computer, no pairing,
//  no LocalDevVPN. MochiLoad serves the signed .ipa from a tiny server inside itself and asks iPhone's
//  own installer to fetch it ("… would like to install …" → Install). iPhone only accepts the install
//  instructions (the "manifest") over HTTPS, so a small public helper writes them for the local
//  address, exactly like Feather's default "Semi Local" mode.
//
//  Apps signed with a paid certificate need no "Trust" in Settings and work for as long as the
//  certificate does.
//

import UIKit
import Network

enum MochiOTAError: LocalizedError
{
    case serverFailed
    case manifestUnavailable
    case couldNotOpen
    case notConfirmed
    case interrupted

    var errorDescription: String? {
        switch self
        {
        case .serverFailed: return NSLocalizedString("MochiLoad couldn't get the app ready to install. Try again.", comment: "")
        case .manifestUnavailable: return NSLocalizedString("Installing without a computer needs the internet for a moment. Check your connection and try again.", comment: "")
        case .couldNotOpen: return NSLocalizedString("iPhone didn't open the install pop-up. Try again.", comment: "")
        case .notConfirmed: return NSLocalizedString("The install wasn't confirmed. Tap Get again and then tap Install on the pop-up.", comment: "")
        case .interrupted: return NSLocalizedString("The install stopped halfway. Keep MochiLoad open while it installs and try again.", comment: "")
        }
    }
}

@MainActor
enum MochiOTAInstaller
{
    private static let enabledKey = "mochi.installWithoutComputer"

    /// Install apps signed with the paid certificate without pairing (on by default).
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// The public helper that writes the install instructions (same one Feather uses).
    private static let manifestService = "https://api.palera.in/genPlist"

    /// True if apps will be installed this way right now (a paid certificate that can sign, and the option on).
    nonisolated static var isAvailable: Bool {
        let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        return enabled && MochiPaidCertificate.activeProfile != nil
    }

    private static var isBusy = false

    /// Installs the signed .ipa. Returns when iPhone has received the whole app (it finishes installing by itself).
    static func install(ipaURL: URL, bundleIdentifier: String, name: String, version: String, isMochiLoadItself: Bool) async throws
    {
        while self.isBusy { try await Task.sleep(nanoseconds: 300_000_000) } // one install pop-up at a time
        self.isBusy = true
        defer { self.isBusy = false }

        let audio = BackgroundAudioService.shared
        let audioWasRunning = audio.isRunning
        if !audioWasRunning { _ = audio.start() } // keeps MochiLoad serving if the screen dims
        defer { if !audioWasRunning { audio.stop() } }

        let icon = self.iconData()
        let server = try await Task.detached { () throws -> MochiLocalServer in
            let server = try MochiLocalServer(fileURL: ipaURL, images: ["/icon57.png": icon.small, "/icon512.png": icon.large])
            try server.start()
            return server
        }.value
        defer {
            // Give iPhone a moment in case it asks again, then shut down.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { server.stop() }
        }

        let host = self.localAddress()
        let payloadURL = "http://\(host):\(server.port)\(server.payloadPath)"
        guard let manifestURL = self.manifestURL(bundleIdentifier: bundleIdentifier, name: name, version: version, payloadURL: payloadURL) else
        {
            throw MochiOTAError.serverFailed
        }
        debugLog("[MochiOTAInstaller] Payload: \(payloadURL)\n[MochiOTAInstaller] Manifest: \(manifestURL.absoluteString)")

        // Make sure the instructions can be fetched before showing anything.
        try await self.checkManifest(manifestURL, payloadURL: payloadURL)

        let allowed = CharacterSet.alphanumerics
        guard let encoded = manifestURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed),
              let itmsURL = URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
        else { throw MochiOTAError.serverFailed }

        MochiInstallHUD.show(title: name, detail: NSLocalizedString("Tap Install on the pop-up", comment: ""), progress: nil, icon: "hand.tap.fill")
        defer { MochiInstallHUD.hide(after: 1.5) }

        let opened = await UIApplication.shared.open(itmsURL)
        guard opened else
        {
            MochiInstallHUD.show(title: name, detail: MochiOTAError.couldNotOpen.localizedDescription, progress: nil, icon: "exclamationmark.triangle.fill")
            throw MochiOTAError.couldNotOpen
        }

        // Wait for iPhone to ask for the app (that's when Install was tapped).
        let started = Date()
        while !server.state.payloadRequested
        {
            if Date().timeIntervalSince(started) > 180 { throw MochiOTAError.notConfirmed }
            try await Task.sleep(nanoseconds: 250_000_000)
        }

        // Sending.
        var lastBytes: Int64 = -1
        var lastChange = Date()
        while !server.state.payloadFinished
        {
            let state = server.state
            if state.failure != nil { throw MochiOTAError.interrupted }
            if state.bytesSent != lastBytes
            {
                lastBytes = state.bytesSent
                lastChange = Date()
                let fraction = server.fileSize > 0 ? Double(state.bytesSent) / Double(server.fileSize) : 0
                MochiInstallHUD.show(title: name, detail: String(format: NSLocalizedString("Sending… %d%%", comment: ""), Int(fraction * 100)),
                                     progress: fraction, icon: "arrow.down.app.fill")
            }
            if Date().timeIntervalSince(lastChange) > 90 { throw MochiOTAError.interrupted }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        if isMochiLoadItself
        {
            MochiInstallHUD.show(title: name, detail: NSLocalizedString("Installing… MochiLoad closes and comes back updated.", comment: ""), progress: 1, icon: "sparkles")
        }
        else
        {
            MochiInstallHUD.show(title: name, detail: NSLocalizedString("Installing… check your Home Screen", comment: ""), progress: 1, icon: "checkmark.circle.fill")
        }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
    }

    // MARK: - Self-test (used by the crash test)

    /// Checks the internet helper still writes install instructions. Returns nil if fine, else the problem.
    static func checkManifestHelper() async -> String?
    {
        guard let url = self.manifestURL(bundleIdentifier: "com.psxhoz.mochitest", name: "Mochi Test", version: "1.0",
                                         payloadURL: "http://127.0.0.1:4321/test.ipa") else { return "bad URL" }
        do { try await self.checkManifest(url, payloadURL: "http://127.0.0.1:4321/test.ipa"); return nil }
        catch { return error.localizedDescription }
    }

    // MARK: - Pieces

    private static func manifestURL(bundleIdentifier: String, name: String, version: String, payloadURL: String) -> URL?
    {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        let query = [
            "bundleid=\(encode(bundleIdentifier))",
            "name=\(encode(name))",
            "version=\(encode(version))",
            "fetchurl=\(encode(payloadURL))",
        ].joined(separator: "&")
        return URL(string: "\(self.manifestService)?\(query)")
    }

    private static func checkManifest(_ url: URL, payloadURL: String) async throws
    {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("MochiLoad", forHTTPHeaderField: "User-Agent")
        do
        {
            let (data, response) = try await URLSession.shared.data(for: request)
            let text = String(decoding: data, as: UTF8.self)
            guard (response as? HTTPURLResponse)?.statusCode == 200, text.contains("software-package") else
            {
                debugLog("[MochiOTAInstaller] Manifest helper answered unexpectedly: \((response as? HTTPURLResponse)?.statusCode ?? 0) \(text.prefix(300))")
                throw MochiOTAError.manifestUnavailable
            }
        }
        catch let error as MochiOTAError { throw error }
        catch
        {
            debugLog("[MochiOTAInstaller] Couldn't reach the manifest helper: \(error)")
            throw MochiOTAError.manifestUnavailable
        }
    }

    /// The iPhone's own address (Wi-Fi, else cellular), like Feather. Falls back to 127.0.0.1.
    private static func localAddress() -> String
    {
        var addresses: [String: String] = [:]
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return "127.0.0.1" }
        defer { freeifaddrs(interfaces) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer
        {
            let interface = current.pointee
            if let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "pdp_ip0"
                {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
                    {
                        addresses[name] = String(cString: host)
                    }
                }
            }
            pointer = interface.ifa_next
        }
        return addresses["en0"] ?? addresses["pdp_ip0"] ?? "127.0.0.1"
    }

    private static func iconData() -> (small: Data, large: Data)
    {
        func render(_ size: CGFloat) -> Data
        {
            let image = UIImage(named: "MochiHead") ?? UIImage(systemName: "app.fill")
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            return renderer.pngData { context in
                UIColor(red: 156 / 255, green: 107 / 255, blue: 241 / 255, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: size, height: size))
                image?.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
            }
        }
        return (render(57), render(512))
    }
}

// MARK: - Progress banner

/// A small banner at the top of the screen while an app installs.
@MainActor
enum MochiInstallHUD
{
    private static var view: UIView?
    private static var titleLabel: UILabel?
    private static var detailLabel: UILabel?
    private static var progressView: UIProgressView?
    private static var iconView: UIImageView?
    private static var generation = 0

    static func show(title: String, detail: String, progress: Double?, icon: String)
    {
        self.generation &+= 1
        if self.view == nil { self.build() }
        self.titleLabel?.text = title
        self.detailLabel?.text = detail
        self.iconView?.image = UIImage(systemName: icon)
        if let progress
        {
            self.progressView?.isHidden = false
            self.progressView?.setProgress(Float(progress), animated: true)
        }
        else
        {
            self.progressView?.isHidden = true
        }
        if let view = self.view, view.alpha < 1
        {
            UIView.animate(withDuration: 0.25) { view.alpha = 1; view.transform = .identity }
        }
    }

    static func hide(after delay: TimeInterval)
    {
        self.generation &+= 1
        let generation = self.generation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard generation == self.generation, let view = self.view else { return }
            UIView.animate(withDuration: 0.3) {
                view.alpha = 0
                view.transform = CGAffineTransform(translationX: 0, y: -20)
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard generation == self.generation else { return }
            view.removeFromSuperview()
            if self.view === view { self.view = nil }
        }
    }

    private static func build()
    {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first else { return }

        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = UIColor(red: 23 / 255, green: 18 / 255, blue: 31 / 255, alpha: 0.97)
        container.layer.cornerRadius = 20
        container.layer.cornerCurve = .continuous
        container.layer.borderWidth = 1
        container.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.35
        container.layer.shadowRadius = 16
        container.layer.shadowOffset = CGSize(width: 0, height: 8)
        container.alpha = 0
        container.transform = CGAffineTransform(translationX: 0, y: -20)
        container.isUserInteractionEnabled = false

        let lavender = UIColor(red: 156 / 255, green: 107 / 255, blue: 241 / 255, alpha: 1)
        let icon = UIImageView()
        icon.tintColor = lavender
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.font = MochiFonts.uiBody(15, weight: .bold)
        title.textColor = .white
        let detail = UILabel()
        detail.font = MochiFonts.uiBody(13, weight: .regular)
        detail.textColor = UIColor(white: 1, alpha: 0.7)
        detail.numberOfLines = 2

        let progress = UIProgressView(progressViewStyle: .default)
        progress.progressTintColor = lavender
        progress.trackTintColor = UIColor.white.withAlphaComponent(0.1)
        progress.isHidden = true

        let stack = UIStackView(arrangedSubviews: [title, detail, progress])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(icon)
        container.addSubview(stack)
        window.addSubview(container)

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 8),
            container.leadingAnchor.constraint(equalTo: window.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: window.trailingAnchor, constant: -16),
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])

        self.view = container
        self.titleLabel = title
        self.detailLabel = detail
        self.progressView = progress
        self.iconView = icon
    }
}
