//
//  MochiMascot.swift
//  MochiLoad
//
//  The animated cat on Home, confetti, and haptics.
//  The cat sleeps when everything is fine, looks worried when something needs a refresh,
//  works while apps refresh (with a progress ring), and jumps with confetti when it's done.
//

import SwiftUI
import UIKit

extension Notification.Name
{
    /// object: the refresh Progress
    static let mochiRefreshStarted = Notification.Name("mochi.refreshStarted")
    /// userInfo["failedCount"]: Int
    static let mochiRefreshFinished = Notification.Name("mochi.refreshFinished")
}

// MARK: - Haptics

enum MochiHaptics
{
    static func tap()
    {
        DispatchQueue.main.async { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    static func select()
    {
        DispatchQueue.main.async { UISelectionFeedbackGenerator().selectionChanged() }
    }

    static func success()
    {
        DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    static func warning()
    {
        DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    }
}

// MARK: - Mascot

enum MochiMascotMood: Equatable
{
    case sleeping       // all good
    case awake          // setting up / neutral
    case worried        // something expires soon
    case working        // refreshing
    case celebrating    // just finished
}

struct MochiCatMascot: View
{
    var mood: MochiMascotMood
    /// 0...1, shown as a ring while working.
    var progress: Double = 0
    var size: CGFloat = 84

    @State private var breathe = false
    @State private var float = false
    @State private var jump = false
    @State private var spin = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Glow
            Circle()
                .fill(self.glowColor.opacity(0.35))
                .blur(radius: self.size * 0.25)
                .scaleEffect(self.breathe ? 1.08 : 0.92)

            // Ring: progress while working, otherwise a soft outline
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 6)
            if self.mood == .working
            {
                Circle()
                    .trim(from: 0, to: max(0.04, self.progress))
                    .stroke(AngularGradient(colors: [Color.accentColor.opacity(0.3), Color.accentColor], center: .center),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: self.progress)
                Circle()
                    .trim(from: 0, to: 0.12)
                    .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(self.spin ? 360 : 0))
                    .padding(-6)
            }

            Image(UIImage(named: "MochiHead") != nil ? "MochiHead" : "SideStore")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: self.size * 0.74, height: self.size * 0.74)
                .shadow(color: self.glowColor.opacity(0.55), radius: 10)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                .scaleEffect(self.mood == .sleeping ? (self.breathe ? 1.0 : 0.97) : 1)
                .rotationEffect(.degrees(self.mood == .worried ? (self.breathe ? -4 : 4) : 0))
                .offset(y: self.jump ? -self.size * 0.22 : (self.float ? -3 : 3))
                .saturation(self.mood == .sleeping ? 0.85 : 1)

            // Little extras
            if self.mood == .sleeping
            {
                MochiSleepyZs(size: self.size)
            }
            else if self.mood == .worried
            {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: self.size * 0.22, weight: .bold))
                    .foregroundStyle(Color.white, MochiColors.warning)
                    .offset(x: self.size * 0.34, y: -self.size * 0.34)
                    .scaleEffect(self.breathe ? 1.1 : 0.9)
            }
            else if self.mood == .celebrating
            {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: self.size * 0.24, weight: .bold))
                    .foregroundStyle(Color.white, MochiColors.ok)
                    .offset(x: self.size * 0.34, y: -self.size * 0.34)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: self.size, height: self.size)
        .onAppear { self.startLoops() }
        .onChange(of: self.mood) { mood in
            if mood == .celebrating { self.doJump() }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(self.accessibilityText))
    }

    private var glowColor: Color {
        switch self.mood
        {
        case .worried: return MochiColors.warning
        case .celebrating: return MochiColors.ok
        default: return Color.accentColor
        }
    }

    private var accessibilityText: String {
        switch self.mood
        {
        case .sleeping: return NSLocalizedString("Everything is fine", comment: "")
        case .awake: return NSLocalizedString("MochiLoad", comment: "")
        case .worried: return NSLocalizedString("Something needs attention", comment: "")
        case .working: return NSLocalizedString("Refreshing", comment: "")
        case .celebrating: return NSLocalizedString("Done", comment: "")
        }
    }

    private func startLoops()
    {
        guard !self.reduceMotion else { return }
        withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { self.breathe = true }
        withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { self.float = true }
        withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { self.spin = true }
        if self.mood == .celebrating { self.doJump() }
    }

    private func doJump()
    {
        guard !self.reduceMotion else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.45)) { self.jump = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { self.jump = false }
        }
    }
}

private struct MochiSleepyZs: View
{
    let size: CGFloat
    @State private var rise = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { index in
                Text("z")
                    .font(.system(size: self.size * (0.14 + CGFloat(index) * 0.04), weight: .bold, design: .rounded))
                    .foregroundColor(.white.opacity(0.8))
                    .offset(x: self.size * 0.30 + CGFloat(index) * 6,
                            y: -self.size * 0.25 - (self.rise ? CGFloat(index) * 10 + 8 : CGFloat(index) * 10))
                    .opacity(self.rise ? 0.2 : 0.9)
                    .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true).delay(Double(index) * 0.3), value: self.rise)
            }
        }
        .onAppear { self.rise = true }
    }
}

// MARK: - Confetti

/// A short confetti burst. Toggle `trigger` to fire it again.
struct MochiConfetti: View
{
    var trigger: Int

    @State private var particles: [Particle] = []
    @State private var startDate = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Particle
    {
        var angle: Double
        var speed: Double
        var spin: Double
        var color: Color
        var size: CGFloat
        var isCircle: Bool
    }

    private static let duration: TimeInterval = 1.8
    private static let colors: [Color] = [MochiColors.lavender, MochiColors.ok, MochiColors.warning, MochiColors.pink, .white]

    var body: some View {
        TimelineView(.animation(paused: Date().timeIntervalSince(self.startDate) > Self.duration)) { timeline in
            Canvas { context, size in
                let elapsed = timeline.date.timeIntervalSince(self.startDate)
                guard elapsed >= 0, elapsed < Self.duration else { return }
                let origin = CGPoint(x: size.width / 2, y: size.height * 0.35)
                let fade = 1 - elapsed / Self.duration

                for particle in self.particles
                {
                    let distance = particle.speed * elapsed
                    let x = origin.x + cos(particle.angle) * distance
                    let y = origin.y + sin(particle.angle) * distance + 260 * elapsed * elapsed
                    var piece = context
                    piece.opacity = fade
                    piece.translateBy(x: x, y: y)
                    piece.rotate(by: .degrees(particle.spin * elapsed * 360))
                    let rect = CGRect(x: -particle.size / 2, y: -particle.size / 2, width: particle.size, height: particle.size * (particle.isCircle ? 1 : 0.5))
                    let path = particle.isCircle ? Path(ellipseIn: rect) : Path(rect)
                    piece.fill(path, with: .color(particle.color))
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: self.trigger) { _ in self.fire() }
    }

    private func fire()
    {
        guard !self.reduceMotion else { return }
        self.particles = (0..<70).map { _ in
            Particle(angle: Double.random(in: -Double.pi * 0.95 ... -Double.pi * 0.05),
                     speed: Double.random(in: 160...420),
                     spin: Double.random(in: -2...2),
                     color: Self.colors.randomElement() ?? .white,
                     size: CGFloat.random(in: 5...10),
                     isCircle: Bool.random())
        }
        self.startDate = Date()
    }
}

// MARK: - Shimmer (loading placeholder)

struct MochiShimmer: ViewModifier
{
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geometry in
                    LinearGradient(colors: [.clear, Color.white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geometry.size.width * 0.6)
                        .offset(x: self.phase * geometry.size.width * 1.6)
                }
                .mask(content)
            )
            .onAppear {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { self.phase = 1 }
            }
    }
}

extension View
{
    func mochiShimmer() -> some View { self.modifier(MochiShimmer()) }

    /// Cards slide up and fade in, one after another.
    func mochiAppear(delay: Double) -> some View { self.modifier(MochiAppearModifier(delay: delay)) }
}

private struct MochiAppearModifier: ViewModifier
{
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(self.shown ? 1 : 0)
            .offset(y: self.shown || self.reduceMotion ? 0 : 18)
            .onAppear {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.85).delay(self.delay)) { self.shown = true }
            }
    }
}

// MARK: - Mochi photo card

/// A random photo of the real Mochi with a little caption. Tap for another one.
struct MochiPhotoCard: View
{
    private static let photos = ["loaf", "blep", "stare", "gaze", "sweater", "xmas", "pocket", "floor", "flash", "leopard"]
    private static let captions = [
        NSLocalizedString("Mochi is guarding your apps.", comment: ""),
        NSLocalizedString("Mochi approves of this refresh schedule.", comment: ""),
        NSLocalizedString("Mochi says: keep LocalDevVPN on.", comment: ""),
        NSLocalizedString("Mochi checked. Everything's fine.", comment: ""),
        NSLocalizedString("Mochi would like a snack now.", comment: ""),
        NSLocalizedString("Mochi is watching the expiry dates.", comment: ""),
        NSLocalizedString("Mochi did the hard part.", comment: ""),
    ]

    @State private var index = Int.random(in: 0..<MochiPhotoCard.photos.count)
    @State private var caption = MochiPhotoCard.captions.randomElement() ?? ""
    @State private var bob = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SwiftUI.Button {
            MochiHaptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                self.index = (self.index + Int.random(in: 1..<Self.photos.count)) % Self.photos.count
                self.caption = Self.captions.randomElement() ?? ""
            }
        } label: {
            HStack(spacing: 14) {
                Image("MochiPhoto-\(Self.photos[self.index])")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 92, height: 92)
                    .shadow(color: MochiColors.lavender.opacity(0.35), radius: 12)
                    .offset(y: self.bob ? -3 : 3)
                    .id(self.index)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))

                VStack(alignment: .leading, spacing: 6) {
                    MochiBadge(text: NSLocalizedString("Mochi", comment: ""), color: MochiColors.pink)
                    Text(self.caption)
                        .font(.mochiTitle(16, .semibold))
                        .foregroundColor(MochiColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(NSLocalizedString("Tap for another Mochi.", comment: ""))
                        .font(.mochiBody(12))
                        .foregroundColor(MochiColors.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .mochiGlass(cornerRadius: 22)
        }
        .buttonStyle(.plain)
        .onAppear {
            guard !self.reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { self.bob = true }
        }
    }
}
