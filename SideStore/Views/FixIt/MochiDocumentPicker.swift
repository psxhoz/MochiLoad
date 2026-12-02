//
//  MochiDocumentPicker.swift
//  MochiLoad
//
//  The Files picker, the way Feather does it: UIKit's document picker with "copy", so iPhone hands
//  MochiLoad its own copy of the picked files (downloaded from iCloud first if needed). SwiftUI's
//  fileImporter could close without ever telling MochiLoad what was picked.
//

import UIKit
import UniformTypeIdentifiers

final class MochiDocumentPicker: NSObject, UIDocumentPickerDelegate
{
    /// The picker on screen (kept alive here: the system only holds its delegate weakly).
    private static var current: MochiDocumentPicker?

    private let completion: ([URL]) -> Void

    private init(completion: @escaping ([URL]) -> Void)
    {
        self.completion = completion
    }

    /// Shows the picker. `completion` gets the picked files (empty if cancelled), on the main thread.
    /// Files come back as copies MochiLoad owns; a folder comes back as the folder itself (security-scoped).
    @MainActor
    static func present(types: [UTType], allowsMultipleSelection: Bool, from presenter: UIViewController? = nil, completion: @escaping ([URL]) -> Void)
    {
        guard let presenter = presenter ?? UIApplication.shared.topViewController() else
        {
            debugLog("[MochiDocumentPicker] Nothing to present the picker from.")
            completion([])
            return
        }

        let isFolderPicker = types.contains(.folder)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: !isFolderPicker)
        picker.allowsMultipleSelection = allowsMultipleSelection && !isFolderPicker
        picker.shouldShowFileExtensions = true
        picker.modalPresentationStyle = .formSheet

        let handler = MochiDocumentPicker(completion: completion)
        picker.delegate = handler
        self.current = handler

        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])
    {
        debugLog("[MochiDocumentPicker] Picked \(urls.map { $0.lastPathComponent })")
        let completion = self.completion
        MochiDocumentPicker.current = nil
        // Let the picker finish closing so whatever comes next (alerts, sheets) can show.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { completion(urls) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController)
    {
        debugLog("[MochiDocumentPicker] Cancelled")
        let completion = self.completion
        MochiDocumentPicker.current = nil
        DispatchQueue.main.async { completion([]) }
    }
}

extension UIApplication
{
    /// Shows a simple alert on top of whatever is on screen.
    @MainActor
    func mochiShowAlert(title: String, message: String)
    {
        guard let top = self.topViewController() else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        top.present(alert, animated: true)
    }
}
