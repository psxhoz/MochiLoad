//
//  MochiShareView.swift
//  MochiLoad
//
//  "Share MochiLoad": a QR code and share button so a friend can get MochiLoad,
//  plus a QR for adding your source.
//

import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins

struct MochiShareCard: View
{
    @State private var showQR = false

    static let downloadPage = URL(string: "https://github.com/psxhoz/MochiLoad/releases/tag/latest-build")!

    var body: some View {
        SwiftUI.Button {
            MochiHaptics.tap()
            self.showQR = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "qrcode")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Color(hex: 0xF9A8D4))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(hex: 0xF9A8D4).opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(NSLocalizedString("Share MochiLoad", comment: ""))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(MochiColors.text)
                    Text(NSLocalizedString("Show a QR code a friend can scan.", comment: ""))
                        .font(.footnote)
                        .foregroundColor(MochiColors.mutedText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(MochiColors.mutedText)
            }
            .padding(14)
            .mochiGlass(cornerRadius: 20)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: self.$showQR) {
            MochiShareSheet(url: Self.downloadPage)
        }
    }
}

private struct MochiShareSheet: View
{
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            MochiAuroraBackground()
            VStack(spacing: 20) {
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 40, height: 5).padding(.top, 10)

                Text(NSLocalizedString("Get MochiLoad", comment: ""))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(MochiColors.text)
                Text(NSLocalizedString("Your friend scans this with their Camera to download MochiLoad. They'll need a computer (or a signing app) for the very first install.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(MochiColors.mutedText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                if let image = Self.qrImage(for: self.url.absoluteString)
                {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 230, height: 230)
                        .padding(18)
                        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white))
                        .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
                }

                SwiftUI.Button {
                    Self.presentShareSheet(items: [self.url])
                } label: {
                    Label(NSLocalizedString("Share Link", comment: ""), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(MochiPrimaryButtonStyle())
                .padding(.horizontal, 24)

                SwiftUI.Button(NSLocalizedString("Done", comment: "")) { self.dismiss() }
                    .foregroundColor(MochiColors.mutedText)

                Spacer()
            }
        }
        .environment(\.colorScheme, .dark)
    }

    static func qrImage(for text: String) -> UIImage?
    {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    static func presentShareSheet(items: [Any])
    {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = top.view
        activity.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(activity, animated: true)
    }
}
