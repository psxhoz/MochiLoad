//
//  MochiCertificateReminder.swift
//  MochiLoad
//
//  Reminders before the paid certificate expires (a week before and the day before), so there's
//  time to get a new one. Rescheduled whenever the certificate changes and at launch.
//

import Foundation
import UserNotifications

enum MochiCertificateReminder
{
    private static let identifiers = ["mochi.certificate.week", "mochi.certificate.day", "mochi.certificate.expired"]

    static func schedule()
    {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: self.identifiers)

        guard let summary = MochiPaidCertificate.summary, MochiPaidCertificate.isEnabled else { return }
        let expiration = summary.expirationDate

        let reminders: [(String, TimeInterval, String, String)] = [
            (self.identifiers[0], -7 * 24 * 3600,
             NSLocalizedString("Your certificate expires in a week", comment: ""),
             String(format: NSLocalizedString("%@ stops working on %@. Get a new certificate and add it in MochiLoad.", comment: ""), summary.teamName,
                    DateFormatter.localizedString(from: expiration, dateStyle: .medium, timeStyle: .none))),
            (self.identifiers[1], -24 * 3600,
             NSLocalizedString("Your certificate expires tomorrow", comment: ""),
             NSLocalizedString("Add a new one in MochiLoad → Settings → Your Certificate, or turn it off to go back to your Apple ID.", comment: "")),
            (self.identifiers[2], 60,
             NSLocalizedString("Your certificate expired", comment: ""),
             NSLocalizedString("Open MochiLoad and refresh your apps to put them back on your Apple ID, or add a new certificate.", comment: "")),
        ]

        for (identifier, offset, title, body) in reminders
        {
            let date = expiration.addingTimeInterval(offset)
            guard date > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = "mochi.certificate"
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        }
    }
}
