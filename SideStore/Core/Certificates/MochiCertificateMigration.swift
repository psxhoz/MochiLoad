//
//  MochiCertificateMigration.swift
//  MochiLoad
//
//  Moves apps that are still signed with the free Apple ID over to the paid certificate.
//  A refresh can't do this (it only renews profiles; the app keeps its old signature), so each app
//  is re-signed and reinstalled, Feather-style. Runs by itself right after a certificate is added,
//  and from the "still on your Apple ID" card on Home.
//

import UIKit
import CoreData

@MainActor
enum MochiCertificateMigration
{
    static private(set) var isRunning = false

    /// Active apps still on the Apple ID that the certificate would sign.
    static func appsToMove(in context: NSManagedObjectContext = DatabaseManager.shared.viewContext) -> [InstalledApp]
    {
        guard DatabaseManager.shared.isStarted, MochiPaidCertificate.activeProfile != nil else { return [] }
        return InstalledApp.fetchActiveApps(in: context).filter { app in
            !app.mochiIsRunningCopy
                && !app.mochiIsOldCopy
                && !app.mochiIsOnPaidCertificate
                && MochiPaidCertificate.installsWithoutComputer(app.bundleIdentifier)
        }
    }

    /// Re-signs each app with the certificate, one after another (one install pop-up each).
    static func moveAll(presenter: UIViewController?)
    {
        guard !self.isRunning else { return }
        let apps = self.appsToMove()
        guard !apps.isEmpty else { return }
        self.isRunning = true

        Task { @MainActor in
            defer {
                self.isRunning = false
                NotificationCenter.default.post(name: .mochiOldCopiesChanged, object: nil)
                NotificationCenter.default.post(name: .mochiCertificateChanged, object: nil)
            }

            var moved: [String] = []
            var failed: [(String, Error)] = []
            for app in apps
            {
                let name = app.name
                do
                {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        AppManager.shared.resign(app, presentingViewController: presenter) { result in
                            continuation.resume(with: result.map { _ in () })
                        }
                    }
                    moved.append(name)
                }
                catch is CancellationError { break }
                catch OperationError.cancelled { break }
                catch let error as MochiOTAError where error == .notConfirmed
                {
                    // They tapped Cancel on the pop-up: stop asking for the rest.
                    failed.append((name, error))
                    break
                }
                catch
                {
                    debugLog("[MochiCertificateMigration] Couldn't move \(name): \(error)")
                    failed.append((name, error))
                }
            }

            guard let presenter else { return }
            if failed.isEmpty, !moved.isEmpty
            {
                MochiHaptics.success()
                ToastView(text: String(format: NSLocalizedString("%@ now use your certificate", comment: ""), moved.joined(separator: ", ")),
                          detailText: NSLocalizedString("No more 7-day refreshes for them.", comment: "")).show(in: presenter)
            }
            else if let first = failed.first
            {
                ToastView(error: first.1, opensLog: true).show(in: presenter)
            }
        }
    }
}
