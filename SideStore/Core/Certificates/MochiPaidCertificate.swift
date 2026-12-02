//
//  MochiPaidCertificate.swift
//  MochiLoad
//
//  Optional paid certificate (a .p12 + .mobileprovision, like the ones Feather uses).
//  When one is added, MochiLoad signs your apps with it automatically: no 7-day expiry and no
//  3-app limit. Without one, MochiLoad keeps using your free Apple ID.
//
//  It builds on the existing per-app profile support (ProfileManager + CertificateManager):
//  this only decides which apps use the certificate by default.
//

import Foundation
import SideSign

enum MochiPaidCertificateError: LocalizedError
{
    case noP12
    case noProfile
    case wrongPassword
    case profileExpired(Date)
    case doesNotMatch
    case notForThisDevice
    case unreadableZip
    case unreadableFiles

    var errorDescription: String? {
        switch self
        {
        case .noP12: return NSLocalizedString("No certificate (.p12) file was found.", comment: "")
        case .noProfile: return NSLocalizedString("No provisioning profile (.mobileprovision) file was found.", comment: "")
        case .wrongPassword: return NSLocalizedString("The password didn't open the certificate. Check the password file that came with it.", comment: "")
        case .profileExpired(let date):
            return String(format: NSLocalizedString("This provisioning profile expired on %@.", comment: ""), DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none))
        case .doesNotMatch: return NSLocalizedString("The certificate and the provisioning profile don't belong together. Make sure both came from the same place.", comment: "")
        case .notForThisDevice: return NSLocalizedString("This certificate wasn't set up for this iPhone. Ask whoever gave it to you to add this iPhone.", comment: "")
        case .unreadableZip: return NSLocalizedString("MochiLoad couldn't open that zip file.", comment: "")
        case .unreadableFiles: return NSLocalizedString("MochiLoad couldn't read those files. If they're in iCloud Drive, open the folder in Files once so they download, then try again.", comment: "")
        }
    }
}

enum MochiPaidCertificate
{
    private static let profileKey = "mochi.paidProfileUUID"
    private static let enabledKey = "mochi.paidCertificateEnabled"

    struct Summary: Equatable
    {
        var name: String
        var teamName: String
        var expirationDate: Date
        var appScope: String
    }

    // MARK: - State

    /// The profile used for every app, if one was added and it's still valid.
    static var activeProfile: ALTProvisioningProfile? {
        guard self.isEnabled,
              let uuidString = UserDefaults.standard.string(forKey: profileKey),
              let profile = ProfileManager.shared.getProfile(uuidString: uuidString),
              profile.expirationDate > Date(),
              self.signingCertificate(for: profile) != nil
        else { return nil }
        return profile
    }

    // MARK: - The certificate itself

    /// MochiLoad keeps its own copy of the paid certificate (encrypted, in its own storage), so signing
    /// never depends on the Keychain. A MochiLoad installed by another app (Feather, a computer) can
    /// have a Keychain it can't write to, which made apps quietly fall back to the Apple ID.
    private static var certificateDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MochiLoad", isDirectory: true)
            .appendingPathComponent("PaidCertificate", isDirectory: true)
    }

    private static let cacheLock = NSLock()
    private static var cachedCertificate: ALTCertificate?

    private static func storeCertificate(_ certificate: ALTCertificate)
    {
        guard let directory = self.certificateDirectory else { return }
        do
        {
            let password = self.cleanSerial(certificate.serialNumber)
            let data = try CertificateManager.convert(certificate, password: password)
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var url = directory.appendingPathComponent(password).appendingPathExtension("p12")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            self.cacheLock.lock(); self.cachedCertificate = certificate; self.cacheLock.unlock()
            debugLog("[MochiPaidCertificate] Saved MochiLoad's own copy of certificate \(certificate.serialNumber).")
        }
        catch
        {
            debugLog("[MochiPaidCertificate] Couldn't save MochiLoad's own copy of the certificate: \(error)")
        }
    }

    private static func loadStoredCertificate() -> ALTCertificate?
    {
        self.cacheLock.lock()
        if let cached = self.cachedCertificate { self.cacheLock.unlock(); return cached }
        self.cacheLock.unlock()

        guard let directory = self.certificateDirectory,
              let file = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "p12" }),
              let data = try? Data(contentsOf: file),
              let certificate = try? ALTCertificate(p12Data: data, password: file.deletingPathExtension().lastPathComponent)
        else { return nil }

        self.cacheLock.lock(); self.cachedCertificate = certificate; self.cacheLock.unlock()
        return certificate
    }

    /// The certificate (with its private key) that signs with `profile`, or nil.
    static func signingCertificate(for profile: ALTProvisioningProfile) -> ALTCertificate?
    {
        let serials = Set(profile.certificates.map { self.cleanSerial($0.serialNumber) })
        if let stored = self.loadStoredCertificate(), serials.contains(self.cleanSerial(stored.serialNumber))
        {
            return stored
        }
        if let fromKeychain = ProfileManager.shared.getMatchingCertificate(for: profile)
        {
            // Older MochiLoad versions only kept it in the Keychain: keep a copy from now on.
            if self.isPaidProfile(profile) { self.storeCertificate(fromKeychain) }
            return fromKeychain
        }
        return nil
    }

    /// Why the saved certificate can or can't sign right now (shown on Your Certificate).
    enum Readiness: Equatable
    {
        case none, ready, turnedOff, expired, missingKey
    }

    static var readiness: Readiness {
        guard let profile = self.savedProfile else { return .none }
        if profile.expirationDate <= Date() { return .expired }
        if self.signingCertificate(for: profile) == nil { return .missingKey }
        if !self.isEnabled { return .turnedOff }
        return .ready
    }

    /// The saved profile even if it's expired (to show its state).
    static var savedProfile: ALTProvisioningProfile? {
        guard let uuidString = UserDefaults.standard.string(forKey: profileKey) else { return nil }
        return ProfileManager.shared.getProfile(uuidString: uuidString)
    }

    /// Lets you keep the certificate saved but sign with your Apple ID again.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            // Turning it off: apps go back to the Apple ID at their next refresh.
            if !newValue, let profile = self.savedProfile
            {
                for bundleID in ProfileManager.shared.getAppsUsingProfile(uuid: profile.uuid)
                {
                    ProfileManager.shared.setAssignedProfile(nil, for: bundleID)
                }
            }
            MochiCertificateReminder.schedule()
        }
    }

    static var summary: Summary? {
        guard let profile = self.savedProfile else { return nil }
        return Summary(name: profile.name, teamName: profile.teamName, expirationDate: profile.expirationDate,
                       appScope: profile.bundleIdentifier.contains("*") ? NSLocalizedString("Any app", comment: "") : profile.bundleIdentifier)
    }

    /// Serial number of the certificate in use, to tell paid-signed apps apart.
    static var activeSerialNumber: String? {
        guard let profile = self.activeProfile else { return nil }
        return self.signingCertificate(for: profile)?.serialNumber
    }

    /// The profile to sign `bundleIdentifier` with, or nil to use the Apple ID as usual.
    /// Like Feather, every app keeps its own bundle ID; only the signature comes from the certificate.
    /// MochiLoad itself normally stays on the Apple ID, unless the running MochiLoad was installed
    /// with this very certificate (e.g. by Feather): iPhone only accepts updates from the same signer.
    static func profile(for bundleIdentifier: String) -> ALTProvisioningProfile?
    {
        if bundleIdentifier.isAltStoreAppID
        {
            guard let profile = self.savedProfile,
                  profile.expirationDate > Date(),
                  let running = MochiRunningSignature.current,
                  profile.teamIdentifier == running.teamID,
                  self.signingCertificate(for: profile) != nil
            else { return nil }
            return profile
        }
        return self.activeProfile
    }

    /// True if `bundleIdentifier` will be signed with the paid certificate and installed Feather-style
    /// (no pairing or LocalDevVPN needed).
    static func installsWithoutComputer(_ bundleIdentifier: String) -> Bool
    {
        guard UserDefaults.standard.object(forKey: "mochi.installWithoutComputer") as? Bool ?? true else { return false }
        if let assigned = ProfileManager.shared.getAssignedProfile(for: bundleIdentifier)
        {
            return self.isPaidProfile(assigned) && self.activeProfile != nil
        }
        return self.profile(for: bundleIdentifier) != nil
    }

    /// True if `profile` is the saved paid certificate's profile.
    static func isPaidProfile(_ profile: ALTProvisioningProfile) -> Bool
    {
        guard let uuidString = UserDefaults.standard.string(forKey: profileKey) else { return false }
        return profile.uuid.uuidString == uuidString
    }

    // MARK: - Adding

    /// Adds a certificate from the separate files.
    @discardableResult
    static func add(p12Data: Data, passwords: [String], profileData: Data, deviceUDID: String?) throws -> Summary
    {
        // Try every candidate password, then no password and the usual defaults.
        var certificate: ALTCertificate?
        var tried = Set<String>()
        for password in passwords + ["", "1234", "123456", "123", "0000", "password", "AppleP12.com"] where tried.insert(password).inserted
        {
            if let candidate = try? ALTCertificate(p12Data: p12Data, password: password)
            {
                certificate = candidate
                break
            }
        }
        guard let certificate else { throw MochiPaidCertificateError.wrongPassword }

        let profile: ALTProvisioningProfile
        do { profile = try ALTProvisioningProfile(data: profileData) }
        catch { throw MochiPaidCertificateError.noProfile }

        guard profile.expirationDate > Date() else { throw MochiPaidCertificateError.profileExpired(profile.expirationDate) }

        let serial = self.cleanSerial(certificate.serialNumber)
        let matches = profile.certificates.contains { self.cleanSerial($0.serialNumber) == serial }
        guard matches else { throw MochiPaidCertificateError.doesNotMatch }

        // Ad-hoc profiles list the iPhones they work on; enterprise ones list none.
        if let deviceUDID, !profile.deviceIDs.isEmpty,
           !profile.deviceIDs.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame })
        {
            throw MochiPaidCertificateError.notForThisDevice
        }

        CertificateManager.shared.saveCertificate(certificate)
        let imported = try ProfileManager.shared.importProfile(data: profileData)
        self.storeCertificate(certificate)
        UserDefaults.standard.set(imported.uuid.uuidString, forKey: profileKey)
        self.isEnabled = true

        debugLog("[MochiPaidCertificate] Added certificate \(certificate.serialNumber) with profile \(imported.name) (expires \(imported.expirationDate)).")
        return self.summary!
    }

    /// Adds a certificate from a zip like the ones certificate sellers send: a .p12, a .mobileprovision
    /// and usually a text file with the password, in any folder layout.
    @discardableResult
    static func add(zipURL: URL, typedPassword: String?, deviceUDID: String?) throws -> Summary
    {
        let data: Data
        do { data = try Data(contentsOf: zipURL) }
        catch { throw MochiPaidCertificateError.unreadableFiles }

        if let entries = try? MochiZip.entries(in: data)
        {
            debugLog("[MochiPaidCertificate] Zip \(zipURL.lastPathComponent) has: \(entries.map { $0.path })")
            return try self.add(files: entries, typedPassword: typedPassword, deviceUDID: deviceUDID)
        }

        // Fallback: SideSign's unzipper.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiCertificate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do
        {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.unzipArchive(at: zipURL, to: folder)
        }
        catch
        {
            debugLog("[MochiPaidCertificate] Couldn't unzip \(zipURL.lastPathComponent): \(error)")
            throw MochiPaidCertificateError.unreadableZip
        }
        return try self.add(folderURL: folder, typedPassword: typedPassword, deviceUDID: deviceUDID)
    }

    /// Adds the files in a folder (searching subfolders; zips inside are opened too).
    @discardableResult
    static func add(folderURL: URL, typedPassword: String?, deviceUDID: String?) throws -> Summary
    {
        var files: [MochiZip.Entry] = []
        let enumerator = FileManager.default.enumerator(at: folderURL, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [])
        while let url = enumerator?.nextObject() as? URL
        {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            if let size = values?.fileSize, size > 20_000_000 { continue } // certificates are tiny
            guard let data = try? Data(contentsOf: url) else { continue }
            let relative = url.path.replacingOccurrences(of: folderURL.path + "/", with: "")
            files.append(MochiZip.Entry(path: relative, data: data))
        }
        debugLog("[MochiPaidCertificate] Folder \(folderURL.lastPathComponent) has: \(files.map { $0.path })")
        return try self.add(files: files, typedPassword: typedPassword, deviceUDID: deviceUDID)
    }

    private enum Kind { case p12, profile, text, zip, other }

    /// What a file is, by its name and, if that doesn't say, by what's inside it.
    private static func kind(of file: MochiZip.Entry) -> Kind
    {
        let name = file.name
        if name.hasPrefix(".") || file.path.contains("__MACOSX") { return .other }
        switch file.pathExtension
        {
        case "p12", "pfx": return .p12
        case "mobileprovision", "provisionprofile": return .profile
        case "zip": return .zip
        default: break
        }

        let head = [UInt8](file.data.prefix(4))
        if head.count >= 4, head[0] == 0x50, head[1] == 0x4b, head[2] == 0x03, head[3] == 0x04 { return .zip }
        if file.data.count < 200_000, let text = String(data: file.data, encoding: .isoLatin1),
           text.contains("<key>DeveloperCertificates</key>") { return .profile }
        // A PKCS#12 file is binary DER: SEQUENCE, then version 3.
        if head.count >= 2, head[0] == 0x30, (head[1] == 0x82 || head[1] == 0x83 || head[1] == 0x80),
           file.data.count > 500, file.data.count < 200_000, self.text(from: file.data) == nil { return .p12 }
        if file.data.count < 4096, self.text(from: file.data) != nil { return .text }
        return .other
    }

    /// The core: finds the certificate, profile and password among the files and adds them.
    /// When there are several certificates or profiles (e.g. development + distribution), every pair
    /// is tried and the first one that fits this iPhone wins.
    @discardableResult
    static func add(files: [MochiZip.Entry], typedPassword: String?, deviceUDID: String?) throws -> Summary
    {
        var p12s: [MochiZip.Entry] = []
        var profiles: [MochiZip.Entry] = []
        var passwords: [String] = []
        if let typedPassword
        {
            let trimmed = typedPassword.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typedPassword.isEmpty { passwords.append(typedPassword) }
            if !trimmed.isEmpty && trimmed != typedPassword { passwords.append(trimmed) }
        }

        var queue = files
        var depth = 0
        while !queue.isEmpty && depth < 4
        {
            var next: [MochiZip.Entry] = []
            for file in queue
            {
                switch self.kind(of: file)
                {
                case .p12: p12s.append(file)
                case .profile: profiles.append(file)
                case .text:
                    if let text = self.text(from: file.data) { passwords.append(contentsOf: self.passwordCandidates(in: text)) }
                case .zip:
                    if let inner = try? MochiZip.entries(in: file.data)
                    {
                        next.append(contentsOf: inner.map { MochiZip.Entry(path: file.path + "/" + $0.path, data: $0.data) })
                    }
                case .other: break
                }
            }
            queue = next
            depth += 1
        }

        debugLog("[MochiPaidCertificate] Found \(p12s.count) certificate(s), \(profiles.count) profile(s), \(passwords.count) password candidate(s).")
        guard !p12s.isEmpty else { throw MochiPaidCertificateError.noP12 }
        guard !profiles.isEmpty else { throw MochiPaidCertificateError.noProfile }

        // Distribution first (that's what sellers mean), then the rest.
        func rank(_ file: MochiZip.Entry) -> Int { file.path.lowercased().contains("dist") ? 0 : 1 }
        p12s.sort { rank($0) < rank($1) }
        profiles.sort { rank($0) < rank($1) }

        var bestError: Error?
        for p12 in p12s
        {
            // Prefer the profile next to the certificate.
            let folder = (p12.path as NSString).deletingLastPathComponent
            let ordered = profiles.filter { ($0.path as NSString).deletingLastPathComponent == folder }
                        + profiles.filter { ($0.path as NSString).deletingLastPathComponent != folder }
            for profile in ordered
            {
                do
                {
                    return try self.add(p12Data: p12.data, passwords: passwords, profileData: profile.data, deviceUDID: deviceUDID)
                }
                catch
                {
                    debugLog("[MochiPaidCertificate] \(p12.path) + \(profile.path): \(error)")
                    // "Doesn't match" is the least useful thing to report, so anything else wins.
                    var isMismatch = false
                    if case .doesNotMatch? = error as? MochiPaidCertificateError { isMismatch = true }
                    if bestError == nil || !isMismatch { bestError = error }
                }
            }
        }
        throw bestError ?? MochiPaidCertificateError.noP12
    }

    /// Small text in whatever encoding it uses (nil for binary data).
    private static func text(from data: Data) -> String?
    {
        guard !data.isEmpty, data.count < 4096 else { return nil }
        if data.contains(0) && String(data: data, encoding: .utf16) == nil { return nil }
        for encoding in [String.Encoding.utf8, .utf16]
        {
            if let text = String(data: data, encoding: encoding)
            {
                let cleaned = text.replacingOccurrences(of: "\u{FEFF}", with: "")
                // Mostly printable characters = text.
                let printable = cleaned.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil || " \t\r\n!@#$%^&*()-_=+[]{};:'\",.<>/?\\|`~".unicodeScalars.contains($0) }
                if printable.count >= cleaned.unicodeScalars.count * 9 / 10 { return cleaned }
            }
        }
        return nil
    }

    private static func cleanSerial(_ serial: String) -> String
    {
        var s = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("0X") { s.removeFirst(2) }
        while s.hasPrefix("0") && s.count > 1 { s.removeFirst() }
        return s
    }

    /// Password files look like "name: password" or just "password". Try every reasonable piece.
    static func passwordCandidates(in text: String) -> [String]
    {
        var candidates: [String] = []
        for rawLine in text.components(separatedBy: .newlines)
        {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.allSatisfy({ $0 == "=" || $0 == "-" }) else { continue }
            candidates.append(line)
            if let colon = line.lastIndex(of: ":")
            {
                let after = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !after.isEmpty { candidates.append(after) }
            }
            if let lastWord = line.split(separator: " ").last { candidates.append(String(lastWord)) }
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// Stops using the certificate and forgets it. Apps switch back to the Apple ID at their next refresh.
    static func remove()
    {
        if let uuidString = UserDefaults.standard.string(forKey: profileKey), let uuid = UUID(uuidString: uuidString)
        {
            ProfileManager.shared.deleteProfile(uuid: uuid)
        }
        UserDefaults.standard.removeObject(forKey: profileKey)
        ProfileManager.shared.cleanupStaleAssignments()
        if let directory = self.certificateDirectory { try? FileManager.default.removeItem(at: directory) }
        self.cacheLock.lock(); self.cachedCertificate = nil; self.cacheLock.unlock()
        MochiCertificateReminder.schedule()
    }
}
