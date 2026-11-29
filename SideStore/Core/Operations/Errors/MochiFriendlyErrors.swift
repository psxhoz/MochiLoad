//
//  MochiFriendlyErrors.swift
//  MochiLoad
//
//  Turns the most common technical errors into plain English with what to do next.
//  Used by every error message (toast) in the app.
//

import Foundation

enum MochiFriendlyErrors
{
    struct Explanation
    {
        var title: String
        var detail: String
    }

    private static let rules: [(needles: [String], title: String, detail: String)] = [
        (["MismatchedApplicationIdentifierEntitlement"],
         NSLocalizedString("Installed with a different certificate", comment: ""),
         NSLocalizedString("This app was put on your iPhone with another certificate (for example by Feather), and iPhone only lets that same certificate update it. Add that certificate in Fix It → Signing, or delete the app and install it again from MochiLoad.", comment: "")),
        (["session has expired", "Please log in"],
         NSLocalizedString("Apple sign-in expired", comment: ""),
         NSLocalizedString("Sign in again in Settings (Sign Out, then Sign In). Your apps stay installed.", comment: "")),
        (["maximum number of App IDs", "App ID limit", "Cannot create more than 10 App IDs", "maximum App ID"],
         NSLocalizedString("Weekly app limit reached", comment: ""),
         NSLocalizedString("A free Apple ID can add 10 new apps (or extras) per week. Refreshing still works. Fix It shows when the next one frees up.", comment: "")),
        (["maximum number of apps", "3 active apps", "active app limit"],
         NSLocalizedString("3-app limit reached", comment: ""),
         NSLocalizedString("A free Apple ID can have 3 sideloaded apps working at once, MochiLoad included. Turn one off in My Apps, or add a paid certificate.", comment: "")),
        (["NoConnection", "Heartbeat", "heartbeat", "Connection refused", "Socket", "not connected to LocalDevVPN", "CreateDevice", "NoDevice"],
         NSLocalizedString("Can't reach your iPhone", comment: ""),
         NSLocalizedString("Turn on LocalDevVPN, then try again. If this iPhone was paired in Settings, it also needs Wi-Fi.", comment: "")),
        (["PairingFile", "pairing file", "InvalidHostID", "PasswordProtected"],
         NSLocalizedString("Pairing needs to be redone", comment: ""),
         NSLocalizedString("Open Fix It and tap Pair Now. It only takes a minute on Wi-Fi.", comment: "")),
        (["ApplicationVerificationFailed", "A valid provisioning profile for this executable was not found", "Unable to verify app"],
         NSLocalizedString("iPhone didn't accept the signature", comment: ""),
         NSLocalizedString("The certificate may be revoked or expired. Open Fix It to check your signing, then try again.", comment: "")),
        (["DeviceOSVersionTooLow", "MinimumOSVersion"],
         NSLocalizedString("Needs a newer iOS", comment: ""),
         NSLocalizedString("This app needs a newer iOS version than this iPhone has.", comment: "")),
        (["not enough space", "NotEnoughSpace", "ENOSPC"],
         NSLocalizedString("iPhone storage is full", comment: ""),
         NSLocalizedString("Free up some space in Settings → General → iPhone Storage, then try again.", comment: "")),
        (["The Internet connection appears to be offline", "NSURLErrorDomain error -1009", "-1009"],
         NSLocalizedString("No internet", comment: ""),
         NSLocalizedString("Connect to Wi-Fi or cellular data and try again.", comment: "")),
    ]

    /// A plain-English version of `text`, if it's a known problem.
    static func explain(_ text: String) -> Explanation?
    {
        let lowered = text.lowercased()
        for rule in self.rules where rule.needles.contains(where: { lowered.contains($0.lowercased()) })
        {
            return Explanation(title: rule.title, detail: rule.detail)
        }
        return nil
    }
}
