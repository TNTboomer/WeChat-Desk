import SwiftUI

/// Native macOS 26 Liquid Glass design primitives with graceful fallback for macOS 13–15.
extension View {
    @ViewBuilder
    func liquidCard(cornerRadius: CGFloat = 20, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            self
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .shadow(color: Color.black.opacity(0.05), radius: 14, x: 0, y: 6)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                )
                .shadow(color: Color.black.opacity(0.06), radius: 12, x: 0, y: 5)
        }
    }

    @ViewBuilder
    func liquidCapsule(interactive: Bool = true) -> some View {
        let shape = Capsule()
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.45), lineWidth: 0.8))
        }
    }

    @ViewBuilder
    func primaryGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func subtleGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    func privacyMask(_ active: Bool) -> some View {
        self.blur(radius: active ? 6 : 0)
            .animation(.easeOut(duration: 0.16), value: active)
    }
}

/// Calm, airy ambient backdrop inspired by Apple Messages × macOS Tahoe glass refraction.
struct AmbientBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            (scheme == .dark ? Color(red: 0.06, green: 0.08, blue: 0.10) : Color(red: 0.94, green: 0.96, blue: 0.97))
            RadialGradient(
                colors: [Color.teal.opacity(scheme == .dark ? 0.22 : 0.16), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 560
            )
            RadialGradient(
                colors: [Color.indigo.opacity(scheme == .dark ? 0.18 : 0.10), .clear],
                center: .topTrailing,
                startRadius: 40,
                endRadius: 520
            )
            RadialGradient(
                colors: [Color.cyan.opacity(scheme == .dark ? 0.10 : 0.09), .clear],
                center: .bottom,
                startRadius: 60,
                endRadius: 620
            )
        }
        .ignoresSafeArea()
    }
}

/// Clean circular monogram avatar with deterministic harmonious tint.
struct MonogramAvatar: View {
    let name: String
    var size: CGFloat = 34
    var masked: Bool = false

    private static let palettes: [LinearGradient] = [
        LinearGradient(colors: [.teal, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [.mint, .teal], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [.purple.opacity(0.85), .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [.orange.opacity(0.85), .pink.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing),
    ]

    private var gradient: LinearGradient {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.palettes[abs(sum) % Self.palettes.count]
    }

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "微" : String(trimmed.prefix(1)).uppercased()
    }

    var body: some View {
        ZStack {
            Circle().fill(gradient)
            Text(initial)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .privacyMask(masked)
    }
}
