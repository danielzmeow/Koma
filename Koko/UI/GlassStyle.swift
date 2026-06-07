//
//  GlassStyle.swift
//  Koko
//
//  Design system. Koko adopts a flat, monochrome dark aesthetic inspired by
//  minimal first-party camera companion apps: a near-black canvas, a single
//  white primary action, and quiet secondary surfaces.
//

import SwiftUI

extension Color {
    /// The flat canvas behind everything.
    static let kokoCanvas = Color(red: 0.13, green: 0.13, blue: 0.14)
    /// Quiet secondary surface (sub-buttons, chips) on the canvas.
    static let kokoSurface = Color(red: 0.20, green: 0.20, blue: 0.21)
    /// Hairline separators / borders.
    static let kokoHairline = Color.white.opacity(0.12)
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

/// Full-bleed primary action button: solid white on the dark canvas.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Quiet secondary action used for the paired side-by-side controls.
struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .white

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
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(
                prominent ? AnyShapeStyle(.white) : AnyShapeStyle(Color.kokoSurface),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Flat dark canvas behind every screen.
struct KokoBackground: View {
    var body: some View {
        Color.kokoCanvas.ignoresSafeArea()
    }
}
