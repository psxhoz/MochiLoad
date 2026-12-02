//
//  MochiOldCopies.swift
//  MochiLoad
//
//  Finds other MochiLoad copies on this iPhone (e.g. one first installed with Feather or a computer,
//  next to the one MochiLoad updated itself into) and deletes them in one tap. The MochiLoad that's
//  running is never touched.
//

import UIKit
import CoreData

extension InstalledApp
{
    /// The MochiLoad that is running right now.
    var mochiIsRunningCopy: Bool {
        self.bundleIdentifier == StoreApp.altstoreAppID || self.resignedBundleIdentifier == Bundle.main.bundleIdentifier
    }

    /// Another MochiLoad (not the running one), or an Apple ID copy of an app that's now also
    /// installed with the paid certificate.
    var mochiIsOldCopy: Bool {
        guard !self.mochiIsRunningCopy else { return false }
        if self.bundleIdentifier.isAltStoreAppID || self.resignedBundleIdentifier.isAltStoreAppID { return true }
        return self.mochiIsAppleIDLeftover
    }

    /// Signed with the Apple ID while a copy signed with the paid certificate is also installed.
    var mochiIsAppleIDLeftover: Bool {
        guard let context = self.managedObjectContext,
              let paidSerial = MochiPaidCertificate.activeSerialNumber,
              self.certificateSerialNumber != paidSerial
        else { return false }
        let predicate = NSPredicate(format: "%K == %@ AND %K != %@ AND %K == %@",
                                    #keyPath(InstalledApp.bundleIdentifier), self.bundleIdentifier,
                                    #keyPath(InstalledApp.resignedBundleIdentifier), self.resignedBundleIdentifier,
                                    #keyPath(InstalledApp.certificateSerialNumber), paidSerial)
        return InstalledApp.first(satisfying: predicate, in: context) != nil
    }

    /// Signed with the paid certificate.
    var mochiIsOnPaidCertificate: Bool {
        guard let paidSerial = MochiPaidCertificate.activeSerialNumber else { return false }
        return self.certificateSerialNumber == paidSerial
    }
}

@MainActor
enum MochiOldCopies
{
    static func all(in context: NSManagedObjectContext = DatabaseManager.shared.viewContext) -> [InstalledApp]
    {
        guard DatabaseManager.shared.isStarted else { return [] }
        return InstalledApp.all(in: context).filter { $0.mochiIsOldCopy }
    }

    /// Deletes the copy from the iPhone (and from the list). If it can't be deleted from here
    /// (not connected, or it's already gone), it's removed from the list and the person is told
    /// how to delete it from the Home Screen.
    static func delete(_ installedApp: InstalledApp, presenter: UIViewController?) async
    {
        let name = installedApp.name
        do
        {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                AppManager.shared.deleteApp(installedApp, presentingViewController: presenter) { result in
                    continuation.resume(with: result.map { _ in () })
                }
            }
            try? DatabaseManager.shared.viewContext.save()
            MochiHaptics.success()
            if let presenter
            {
                ToastView(text: String(format: NSLocalizedString("Deleted the old %@", comment: ""), name), detailText: nil).show(in: presenter)
            }
        }
        catch
        {
            debugLog("[MochiOldCopies] Couldn't uninstall the old copy: \(error). Removing it from the list.")
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                AppManager.shared.removeApp(installedApp, presentingViewController: presenter) { _ in continuation.resume() }
            }
            UIApplication.shared.mochiShowAlert(
                title: NSLocalizedString("Removed from the list", comment: ""),
                message: String(format: NSLocalizedString("If the old %@ is still on your Home Screen, press and hold its icon → Remove App → Delete App. Keep the one that opens.", comment: ""), name))
        }
        NotificationCenter.default.post(name: .mochiOldCopiesChanged, object: nil)
    }

    static func deleteAll(presenter: UIViewController?) async
    {
        for copy in self.all() { await self.delete(copy, presenter: presenter) }
    }
}

extension Notification.Name
{
    static let mochiOldCopiesChanged = Notification.Name("mochiOldCopiesChanged")
}
