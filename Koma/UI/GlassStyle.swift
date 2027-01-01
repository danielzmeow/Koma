//
//  GlassStyle.swift
//  Koma
//
//  Design system. Koma adopts a minimal camera companion aesthetic elevated with
//  iOS 26 Liquid Glass surfaces, interactive glass pills/controls, and clean
//  fallbacks for earlier iOS releases.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
typealias KomaPlatformColor = UIColor
#else
import AppKit
typealias KomaPlatformColor = NSColor
#endif

private func komaRGB(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> KomaPlatformColor {
    #if canImport(UIKit)
    UIColor(red: red, green: green, blue: blue, alpha: alpha)
    #else
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    #endif
}

private func komaWhite(_ white: CGFloat, _ alpha: CGFloat = 1) -> KomaPlatformColor {
    #if canImport(UIKit)
    UIColor(white: white, alpha: alpha)
    #else
    NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    #endif
}

extension Color {
    static func komaAdaptive(light: KomaPlatformColor, dark: KomaPlatformColor) -> Color {
        #if canImport(UIKit)
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
        #else
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
        #endif
    }

    static let komaCanvas = komaAdaptive(
        light: komaRGB(0.94, 0.945, 0.96),
        dark: komaRGB(0.055, 0.058, 0.068)
    )

    static let komaCanvasAccent = komaAdaptive(
        light: komaRGB(0.87, 0.89, 0.93, 0.55),
        dark: komaRGB(0.14, 0.16, 0.20, 0.48)
    )

    static let komaSurface = komaAdaptive(
        light: komaRGB(1.0, 1.0, 1.0),
        dark: komaRGB(0.11, 0.11, 0.125)
    )

    static let komaSubtleFill = komaAdaptive(
        light: komaWhite(0.0, 0.045),
        dark: komaWhite(1.0, 0.06)
    )

    static let komaHairline = komaAdaptive(
        light: komaWhite(0.0, 0.09),
        dark: komaWhite(1.0, 0.11)
    )

    static let komaPrimaryButtonBg = komaAdaptive(
        light: komaRGB(0.08, 0.08, 0.09),
        dark: komaWhite(1.0)
    )
    static let komaPrimaryButtonFg = komaAdaptive(
        light: komaWhite(1.0),
        dark: komaWhite(0.0)
    )

    private static let komaActiveLight = komaRGB(0.10, 0.64, 0.36)
    private static let komaActiveDark = komaRGB(0.24, 0.84, 0.50)

    private static let komaWaitingLight = komaRGB(0.84, 0.48, 0.04)
    private static let komaWaitingDark = komaRGB(0.96, 0.68, 0.24)

    private static let komaAlertLight = komaRGB(0.84, 0.20, 0.20)
    private static let komaAlertDark = komaRGB(0.96, 0.36, 0.36)

    static let komaActive = komaAdaptive(
        light: komaActiveLight,
        dark: komaActiveDark
    )

    static let komaWaiting = komaAdaptive(
        light: komaWaitingLight,
        dark: komaWaitingDark
    )

    static let komaAlert = komaAdaptive(
        light: komaAlertLight,
        dark: komaAlertDark
    )

    /// Fujifilm crimson soft-release shutter cap accent (matching 3D X-E5 `#CA2931`).
    static let komaShutterRed = komaAdaptive(
        light: komaRGB(0.80, 0.16, 0.19),
        dark: komaRGB(0.90, 0.22, 0.25)
    )

    static let komaShutterRedDeep = komaAdaptive(
        light: komaRGB(0.64, 0.10, 0.14),
        dark: komaRGB(0.73, 0.13, 0.17)
    )

    /// Inverted semantic accents for high-contrast rendering on `komaPrimaryButtonBg` surfaces.
    static let komaActiveOnPrimary = komaAdaptive(
        light: komaActiveDark,
        dark: komaActiveLight
    )

    static let komaWaitingOnPrimary = komaAdaptive(
        light: komaWaitingDark,
        dark: komaWaitingLight
    )

    static let komaAlertOnPrimary = komaAdaptive(
        light: komaAlertDark,
        dark: komaAlertLight
    )
}

// MARK: - Layout Environment

private struct KomaIsInSplitViewKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var komaIsInSplitView: Bool {
        get { self[KomaIsInSplitViewKey.self] }
        set { self[KomaIsInSplitViewKey.self] = newValue }
    }
}

// MARK: - Liquid Glass Modifiers & Containers

private struct KomaCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    let padding: CGFloat
    let bordered: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        let shape = RoundedRectangle(cornerRadius: min(cornerRadius, 12), style: .continuous)
        let shadowColor = colorScheme == .dark ? Color.clear : Color.black.opacity(0.04)
        let shadowRadius: CGFloat = 6
        let shadowY: CGFloat = 2
        #else
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let shadowColor = Color.black.opacity(0.05)
        let shadowRadius: CGFloat = 10
        let shadowY: CGFloat = 4
        #endif

        content
            .padding(padding)
            .background(Color.komaSurface, in: shape)
            .overlay {
                if bordered {
                    shape.strokeBorder(Color.komaHairline, lineWidth: 1)
                }
            }
            .shadow(color: shadowColor, radius: shadowRadius, y: shadowY)
    }
}

extension View {
    func komaCard(cornerRadius: CGFloat = 16, padding: CGFloat = 18, bordered: Bool = true) -> some View {
        modifier(KomaCardModifier(cornerRadius: cornerRadius, padding: padding, bordered: bordered))
    }

    @ViewBuilder
    func komaGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            // Keep tinted glass softly translucent so colored foreground text/icons
            // remain crisp and legible instead of turning opaque.
            let base: Glass = tint.map { .regular.tint($0.opacity(0.16)) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: shape)
        } else {
            self.background {
                if let tint {
                    shape.fill(tint.opacity(0.14))
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay(shape.strokeBorder(tint?.opacity(0.28) ?? Color.komaHairline, lineWidth: 1))
        }
    }

    @ViewBuilder
    func komaGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        komaGlassSurface(in: Capsule(), tint: tint, interactive: interactive)
    }

    @ViewBuilder
    func komaGlassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        komaGlassSurface(in: Circle(), tint: tint, interactive: interactive)
    }

    /// Softly fades both edges of a horizontal strip to hint that it scrolls.
    func komaHorizontalScrollFade(edgeFraction: CGFloat = 0.055) -> some View {
        mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: edgeFraction),
                    .init(color: .black, location: 1.0 - edgeFraction),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }
}

struct KomaGlassContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Compact pill badge with a soft colored background for metadata tags
/// (film simulation, dynamic range, category, connection type, etc.).
struct KomaTagPill: View {
    let text: String
    var color: Color = .secondary
    var icon: String? = nil
    var monospaced: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(
                    monospaced
                        ? .system(size: 10.5, weight: .semibold, design: .monospaced)
                        : .system(size: 11, weight: .semibold)
                )
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.14), in: Capsule())
    }
}

// MARK: - Button Styles

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.komaPrimaryButtonFg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Color.komaPrimaryButtonBg, in: shape)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct GlassButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let label = configuration.label
            .font(.headline)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.komaPrimaryButtonFg : Color.primary)

        Group {
            if #available(iOS 26.0, macOS 26.0, *) {
                if prominent {
                    label
                        .background(Color.komaPrimaryButtonBg, in: shape)
                        .glassEffect(.regular.interactive(), in: shape)
                } else {
                    label
                        .glassEffect(.regular.interactive(), in: shape)
                }
            } else {
                label
                    .background(
                        prominent ? AnyShapeStyle(Color.komaPrimaryButtonBg) : AnyShapeStyle(Color.komaSurface),
                        in: shape
                    )
                    .overlay(
                        shape.strokeBorder(prominent ? Color.clear : Color.komaHairline, lineWidth: 1)
                    )
            }
        }
        .opacity(configuration.isPressed ? 0.84 : 1)
        .scaleEffect(configuration.isPressed ? 0.985 : 1)
        .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct KomaBackground: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
            .ignoresSafeArea()
        #else
        ZStack {
            Color.komaCanvas
            RadialGradient(
                colors: [Color.komaCanvasAccent, .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
            RadialGradient(
                colors: [Color.komaCanvasAccent.opacity(0.65), .clear],
                center: .bottomLeading,
                startRadius: 10,
                endRadius: 380
            )
        }
        .ignoresSafeArea()
        #endif
    }
}

struct BluetoothGlyph: View {
    var size: CGFloat = 12

    var body: some View {
        BluetoothRuneShape()
            .stroke(style: StrokeStyle(lineWidth: max(1.25, size * 0.11), lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.62, height: size)
            .accessibilityHidden(true)
    }
}

private struct BluetoothRuneShape: Shape {
    func path(in rect: CGRect) -> Path {
        let midX = rect.midX
        let leftX = rect.minX + rect.width * 0.08
        let rightX = rect.maxX - rect.width * 0.08
        let topY = rect.minY + rect.height * 0.06
        let botY = rect.maxY - rect.height * 0.06
        let upperY = rect.minY + rect.height * 0.28
        let lowerY = rect.minY + rect.height * 0.72

        var p = Path()
        p.move(to: CGPoint(x: leftX, y: upperY))
        p.addLine(to: CGPoint(x: rightX, y: lowerY))
        p.addLine(to: CGPoint(x: midX, y: botY))
        p.addLine(to: CGPoint(x: midX, y: topY))
        p.addLine(to: CGPoint(x: rightX, y: upperY))
        p.addLine(to: CGPoint(x: leftX, y: lowerY))
        return p
    }
}
