//
//  GlassStyle.swift
//  Koko
//
//  Design system. Koko adopts a flat, monochrome dark aesthetic inspired by
//  minimal first-party camera companion apps: a near-black canvas, a single
//  white primary action, and quiet secondary surfaces.
//

import SwiftUI
import UIKit

extension Color {
    /// Helper for crisp adaptive Light / Dark colors.
    static func kokoAdaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    /// Adaptive matte canvas: cool silver-paper in Light Mode, deep charcoal in Dark Mode.
    static let kokoCanvas = kokoAdaptive(
        light: UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1),
        dark: UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
    )

    /// Quiet elevated instrument surface on the canvas.
    static let kokoSurface = kokoAdaptive(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: UIColor(red: 0.11, green: 0.11, blue: 0.125, alpha: 1)
    )

    /// Subtle nested fill for telemetry wells, badges, and stage rings.
    static let kokoSubtleFill = kokoAdaptive(
        light: UIColor(white: 0.0, alpha: 0.04),
        dark: UIColor(white: 1.0, alpha: 0.05)
    )

    /// Hairline separators / borders.
    static let kokoHairline = kokoAdaptive(
        light: UIColor(white: 0.0, alpha: 0.09),
        dark: UIColor(white: 1.0, alpha: 0.10)
    )

    /// High-contrast primary button fill & ink.
    static let kokoPrimaryButtonBg = kokoAdaptive(
        light: UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1),
        dark: UIColor.white
    )
    static let kokoPrimaryButtonFg = kokoAdaptive(
        light: UIColor.white,
        dark: UIColor.black
    )

    /// Focus-lock emerald for active GPS tagging.
    static let kokoActive = kokoAdaptive(
        light: UIColor(red: 0.10, green: 0.64, blue: 0.36, alpha: 1),
        dark: UIColor(red: 0.24, green: 0.84, blue: 0.50, alpha: 1)
    )

    /// Warm amber for searching / attention.
    static let kokoWaiting = kokoAdaptive(
        light: UIColor(red: 0.84, green: 0.48, blue: 0.04, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.68, blue: 0.24, alpha: 1)
    )

    /// Restrained alert red for errors / destructive actions.
    static let kokoAlert = kokoAdaptive(
        light: UIColor(red: 0.84, green: 0.20, blue: 0.20, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.36, blue: 0.36, alpha: 1)
    )
}

extension View {
    /// A flat secondary surface card with a hairline border.
    @ViewBuilder
    func kokoCard(cornerRadius: CGFloat = 16, padding: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        self.padding(padding)
            .background(Color.kokoSurface, in: shape)
            .overlay(shape.strokeBorder(Color.kokoHairline, lineWidth: 1))
    }

    /// Back-compat alias used by older screens; maps onto the flat card.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        kokoCard(cornerRadius: cornerRadius)
    }
}

/// Full-bleed primary action button: adaptive ink on canvas.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.kokoPrimaryButtonFg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(Color.kokoPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Quiet secondary action used for paired side-by-side controls.
struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Back-compat: older screens reference GlassButtonStyle.
struct GlassButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.kokoPrimaryButtonFg : Color.primary)
            .background(
                prominent ? AnyShapeStyle(Color.kokoPrimaryButtonBg) : AnyShapeStyle(Color.kokoSurface),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : Color.kokoHairline, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Flat adaptive canvas behind every screen.
struct KokoBackground: View {
    var body: some View {
        Color.kokoCanvas.ignoresSafeArea()
    }
}

/// Crisp vector Bluetooth rune glyph (SF Symbols omits the trademarked mark).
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
