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
              ProfileManager.shared.getMatchingCertificate(for: profile) != nil
        else { return nil }
        return profile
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
        return ProfileManager.shared.getMatchingCertificate(for: profile)?.serialNumber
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
                  ProfileManager.shared.getMatchingCertificate(for: profile) != nil
            else { return nil }
            return profile
        }
        return self.activeProfile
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
        // Try every candidate password (and no password).
        var certificate: ALTCertificate?
        for password in passwords + [""]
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
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MochiCertificate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        do
        {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.unzipArchive(at: zipURL, to: folder)
        }
        catch
        {
            throw MochiPaidCertificateError.unreadableZip
        }

        return try self.add(folderURL: folder, typedPassword: typedPassword, deviceUDID: deviceUDID)
    }

    /// Finds the files in a folder (searching subfolders) and adds them.
    @discardableResult
    static func add(folderURL: URL, typedPassword: String?, deviceUDID: String?) throws -> Summary
    {
        var p12URL: URL?
        var profileURL: URL?
        var passwords: [String] = []
        if let typedPassword, !typedPassword.isEmpty { passwords.append(typedPassword) }

        let enumerator = FileManager.default.enumerator(at: folderURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL
        {
            if url.path.contains("__MACOSX") { continue }
            switch url.pathExtension.lowercased()
            {
            case "p12", "pfx": if p12URL == nil { p12URL = url }
            case "mobileprovision": if profileURL == nil { profileURL = url }
            case "txt", "":
                if let text = try? String(contentsOf: url, encoding: .utf8), text.count < 4096
                {
                    passwords.append(contentsOf: self.passwordCandidates(in: text))
                }
            default: break
            }
        }

        guard let p12URL, let p12Data = try? Data(contentsOf: p12URL) else { throw MochiPaidCertificateError.noP12 }
        guard let profileURL, let profileData = try? Data(contentsOf: profileURL) else { throw MochiPaidCertificateError.noProfile }

        return try self.add(p12Data: p12Data, passwords: passwords, profileData: profileData, deviceUDID: deviceUDID)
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
    }
}
