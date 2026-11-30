//
//  MochiStyle.swift
//  MochiLoad
//
//  MochiLoad's shared look: a slowly moving "aurora" background, frosted glass
//  cards and buttons. Background style and motion are user settings.
//

import SwiftUI
import CoreText
import UIKit

/// The three background looks people can pick in Settings.
enum MochiBackgroundStyle: String, CaseIterable, Identifiable
{
    case mochi = "Mochi"
    case aurora = "Aurora"
    case nebula = "Nebula"
    case midnight = "Midnight"

    var id: String { self.rawValue }

    static let userDefaultsKey = "mochi.backgroundStyle"
    static let liveUserDefaultsKey = "mochi.liveBackground"

    var colors: [Color] {
        switch self
        {
        case .mochi:    return [Color(hex: 0x9C6BF1), Color(hex: 0xFF9FD6), Color(hex: 0x5B3FA8)]
        case .aurora:   return [Color(hex: 0x7C3AED), Color(hex: 0x0D9488), Color(hex: 0x2563EB)]
        case .nebula:   return [Color(hex: 0xC026D3), Color(hex: 0x4338CA), Color(hex: 0xEA580C)]
        case .midnight: return [Color(hex: 0x312E81), Color(hex: 0x1E293B), Color(hex: 0x4C1D95)]
        }
    }

    /// One-line description shown under the picker.
    var blurb: String {
        switch self
        {
        case .mochi:    return NSLocalizedString("Dark with a soft lavender and pink glow, like MochiWare.", comment: "")
        case .aurora:   return NSLocalizedString("Violet, teal and blue.", comment: "")
        case .nebula:   return NSLocalizedString("Magenta, indigo and orange.", comment: "")
        case .midnight: return NSLocalizedString("Deep and dark, easy on the eyes at night.", comment: "")
        }
    }
}

/// MochiWare palette.
enum MochiColors
{
    /// The near-black ink every screen sits on.
    static let ink = Color(hex: 0x0D0A14)
    static let panel = Color(hex: 0x110D1A)
    static let card = Color(hex: 0x17121F)
    static let card2 = Color(hex: 0x1C1627)
    static let line = Color.white.opacity(0.075)
    static let text = Color(hex: 0xF6F3FC)
    static let mutedText = Color(hex: 0x8F88A6)
    static let dim = Color(hex: 0x625B79)
    static let lavender = Color(hex: 0x9C6BF1)
    static let pink = Color(hex: 0xFF9FD6)
    static let ok = Color(hex: 0x34D399)
    static let warning = Color(hex: 0xF5B84A)
    static let error = Color(hex: 0xEF5D6A)

    /// Lavender to pink, for buttons and highlights.
    static let gradient = LinearGradient(colors: [Color(hex: 0x9C6BF1).opacity(0.95), Color(hex: 0xFF9FD6)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

    static let uiInk = UIColor(red: 13/255, green: 10/255, blue: 20/255, alpha: 1)
    static let uiCard = UIColor(red: 23/255, green: 18/255, blue: 31/255, alpha: 1)
    static let uiLavender = UIColor(red: 156/255, green: 107/255, blue: 241/255, alpha: 1)
    static let uiText = UIColor(red: 246/255, green: 243/255, blue: 252/255, alpha: 1)
}

/// MochiWare fonts: Fredoka for titles, Nunito for text, monospaced for little labels.
/// Falls back to the system rounded font if the bundled fonts aren't available.
enum MochiFonts
{
    private static var didRegister = false

    /// Registers the bundled .ttf files (wherever they ended up in the app). Call once at launch.
    static func register()
    {
        guard !didRegister else { return }
        didRegister = true
        guard let resourceURL = Bundle.main.resourceURL,
              let enumerator = FileManager.default.enumerator(at: resourceURL, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "ttf"
            && (url.lastPathComponent.hasPrefix("fredoka") || url.lastPathComponent.hasPrefix("nunito"))
        {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static func titleName(_ weight: Font.Weight) -> String
    {
        switch weight
        {
        case .black, .heavy, .bold: return "FredokaLight-Bold"
        case .semibold: return "FredokaLight-SemiBold"
        default: return "FredokaLight-Medium"
        }
    }

    static func bodyName(_ weight: Font.Weight) -> String
    {
        switch weight
        {
        case .black, .heavy: return "NunitoExtraLight-ExtraBold"
        case .bold: return "NunitoExtraLight-Bold"
        case .semibold, .medium: return "NunitoExtraLight-SemiBold"
        default: return "NunitoExtraLight-Regular"
        }
    }

    static func isAvailable(_ name: String) -> Bool { UIFont(name: name, size: 12) != nil }

    static func uiTitle(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont
    {
        let name = weight.rawValue >= UIFont.Weight.bold.rawValue ? "FredokaLight-Bold" : "FredokaLight-SemiBold"
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    static func uiBody(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont
    {
        let name = weight.rawValue >= UIFont.Weight.bold.rawValue ? "NunitoExtraLight-Bold" : (weight.rawValue >= UIFont.Weight.semibold.rawValue ? "NunitoExtraLight-SemiBold" : "NunitoExtraLight-Regular")
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }
}

extension Font
{
    /// Titles (Fredoka).
    static func mochiTitle(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font
    {
        let name = MochiFonts.titleName(weight)
        return MochiFonts.isAvailable(name) ? .custom(name, size: size) : .system(size: size, weight: weight, design: .rounded)
    }

    /// Text (Nunito).
    static func mochiBody(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font
    {
        let name = MochiFonts.bodyName(weight)
        return MochiFonts.isAvailable(name) ? .custom(name, size: size) : .system(size: size, weight: weight, design: .rounded)
    }

    /// Little labels and badges (monospaced, like MochiWare's).
    static func mochiMono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font
    {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension Color
{
    /// MochiLoad: build a color from 0xRRGGBB.
    init(hex: UInt32, opacity: Double = 1)
    {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Slowly drifting, blurred color blobs on dark ink. Respects Reduce Motion and the
/// "Live background" setting.
struct MochiAuroraBackground: View
{
    @AppStorage(MochiBackgroundStyle.userDefaultsKey) private var styleRaw: String = MochiBackgroundStyle.mochi.rawValue
    @AppStorage(MochiBackgroundStyle.liveUserDefaultsKey) private var isLive: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var drift = false

    private var style: MochiBackgroundStyle { MochiBackgroundStyle(rawValue: self.styleRaw) ?? .mochi }
    private var shouldAnimate: Bool { self.isLive && !self.reduceMotion }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let h = geometry.size.height
            let colors = self.style.colors

            ZStack {
                MochiColors.ink

                self.blob(colors[0], size: w * 1.0)
                    .offset(x: self.drift ? -w * 0.12 : -w * 0.34, y: self.drift ? -h * 0.28 : -h * 0.40)

                self.blob(colors[1], size: w * 0.9)
                    .offset(x: self.drift ? w * 0.28 : w * 0.46, y: self.drift ? h * 0.06 : -h * 0.08)

                self.blob(colors[2], size: w * 0.85)
                    .offset(x: self.drift ? -w * 0.22 : -w * 0.04, y: self.drift ? h * 0.42 : h * 0.30)
            }
            .frame(width: w, height: h)
            .animation(.easeInOut(duration: 0.8), value: self.styleRaw)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { self.updateDrift() }
        .onChange(of: self.isLive) { _ in self.updateDrift() }
    }

    private func blob(_ color: Color, size: CGFloat) -> some View
    {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .blur(radius: size * 0.22)
            .opacity(self.style == .mochi ? 0.22 : 0.55)
    }

    private func updateDrift()
    {
        if self.shouldAnimate
        {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) {
                self.drift = true
            }
        }
        else
        {
            withAnimation(.easeInOut(duration: 0.6)) {
                self.drift = false
            }
        }
    }
}

/// Frosted glass card.
struct MochiGlass: ViewModifier
{
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View
    {
        content
            .background(
                RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
                    .fill(MochiColors.card.opacity(0.86))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
                    .stroke(LinearGradient(colors: [Color.white.opacity(0.11), Color.white.opacity(0.04)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
    }
}

extension View
{
    func mochiGlass(cornerRadius: CGFloat = 22) -> some View
    {
        self.modifier(MochiGlass(cornerRadius: cornerRadius))
    }

    /// Small uppercase section label, like "APP SLOTS".
    func mochiSectionLabel() -> some View
    {
        self.font(.mochiMono(11, .semibold))
            .textCase(.uppercase)
            .foregroundColor(MochiColors.dim)
            .padding(.leading, 4)
    }
}

/// Big filled button in the accent color.
struct MochiPrimaryButtonStyle: ButtonStyle
{
    var isEnabled: Bool = true

    func makeBody(configuration: Configuration) -> some View
    {
        configuration.label
            .font(.mochiTitle(17, .semibold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(
                ZStack {
                    if self.isEnabled
                    {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MochiColors.gradient)
                    }
                    else
                    {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.12))
                    }
                }
            )
            .shadow(color: self.isEnabled ? MochiColors.lavender.opacity(0.45) : .clear, radius: 14, y: 4)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Glass button for second choices.
struct MochiSecondaryButtonStyle: ButtonStyle
{
    func makeBody(configuration: Configuration) -> some View
    {
        configuration.label
            .font(.mochiTitle(16, .semibold))
            .foregroundColor(MochiColors.text)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MochiColors.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// A MochiWare-style pill badge with a glowing dot, e.g. "● READY".
struct MochiBadge: View
{
    let text: String
    var color: Color = MochiColors.ok

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(self.color).frame(width: 5, height: 5).shadow(color: self.color, radius: 3)
            Text(self.text).font(.mochiMono(10.5, .semibold)).textCase(.uppercase)
        }
        .foregroundColor(self.color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(self.color.opacity(0.1)))
        .overlay(Capsule().stroke(self.color.opacity(0.35), lineWidth: 1))
    }
}
