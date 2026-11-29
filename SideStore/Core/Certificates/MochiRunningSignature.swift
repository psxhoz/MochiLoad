//
//  MochiRunningSignature.swift
//  MochiLoad
//
//  Tells MochiLoad who signed the copy of MochiLoad that's running right now (read from its own
//  embedded provisioning profile). iPhone only lets an app be updated by the same signer, so
//  MochiLoad uses this to update itself the right way, e.g. with your paid certificate if that's
//  what Feather used to install it.
//

import Foundation

enum MochiRunningSignature
{
    struct Info
    {
        /// e.g. "BRW9F79RS3"
        var teamID: String
        /// e.g. "BRW9F79RS3.app.example.id"
        var applicationIdentifier: String
        var teamName: String
    }

    /// nil in the simulator or if the profile can't be read.
    static let current: Info? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let plist = Self.plist(in: data)
        else { return nil }

        let teamID = (plist["TeamIdentifier"] as? [String])?.first ?? ""
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let appID = entitlements["application-identifier"] as? String ?? ""
        guard !teamID.isEmpty else { return nil }

        return Info(teamID: teamID,
                    applicationIdentifier: appID,
                    teamName: plist["TeamName"] as? String ?? "")
    }()

    /// The XML plist inside the signed (CMS) profile.
    private static func plist(in data: Data) -> [String: Any]?
    {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any]
    }

    enum SelfUpdatePlan: Equatable
    {
        /// Same signer as the Apple ID: update normally.
        case appleID
        /// Installed with a certificate MochiLoad has: update with it.
        case paidCertificate
        /// Installed by someone else's certificate MochiLoad doesn't have: can't update in place.
        case blocked(teamName: String)
    }

    /// How MochiLoad can update itself, given who's signed in.
    static func selfUpdatePlan(appleIDTeamID: String?) -> SelfUpdatePlan
    {
        guard let running = self.current else { return .appleID }
        if let appleIDTeamID, running.teamID == appleIDTeamID { return .appleID }
        if let profile = MochiPaidCertificate.savedProfile,
           profile.teamIdentifier == running.teamID,
           profile.expirationDate > Date(),
           ProfileManager.shared.getMatchingCertificate(for: profile) != nil
        {
            return .paidCertificate
        }
        return .blocked(teamName: running.teamName)
    }
}
