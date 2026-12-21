//
//  GlassStyle.swift
//  Koma
//
//  Design system. Koma adopts a flat, monochrome dark aesthetic inspired by
//  minimal camera companion instruments: a near-black canvas, a high-contrast
//  primary action, and quiet secondary surfaces.
//

import SwiftUI
import UIKit

extension Color {
    static func komaAdaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let komaCanvas = komaAdaptive(
        light: UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1),
        dark: UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
    )

    static let komaSurface = komaAdaptive(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: UIColor(red: 0.11, green: 0.11, blue: 0.125, alpha: 1)
    )

    static let komaSubtleFill = komaAdaptive(
        light: UIColor(white: 0.0, alpha: 0.04),
        dark: UIColor(white: 1.0, alpha: 0.05)
    )

    static let komaHairline = komaAdaptive(
        light: UIColor(white: 0.0, alpha: 0.09),
        dark: UIColor(white: 1.0, alpha: 0.10)
    )

    static let komaPrimaryButtonBg = komaAdaptive(
        light: UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1),
        dark: UIColor.white
    )
    static let komaPrimaryButtonFg = komaAdaptive(
        light: UIColor.white,
        dark: UIColor.black
    )

    static let komaActive = komaAdaptive(
        light: UIColor(red: 0.10, green: 0.64, blue: 0.36, alpha: 1),
        dark: UIColor(red: 0.24, green: 0.84, blue: 0.50, alpha: 1)
    )

    static let komaWaiting = komaAdaptive(
        light: UIColor(red: 0.84, green: 0.48, blue: 0.04, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.68, blue: 0.24, alpha: 1)
    )

    static let komaAlert = komaAdaptive(
        light: UIColor(red: 0.84, green: 0.20, blue: 0.20, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.36, blue: 0.36, alpha: 1)
    )
}

extension View {
    @ViewBuilder
    func komaCard(cornerRadius: CGFloat = 16, padding: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        self.padding(padding)
            .background(Color.komaSurface, in: shape)
            .overlay(shape.strokeBorder(Color.komaHairline, lineWidth: 1))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.komaPrimaryButtonFg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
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
        configuration.label
            .font(.headline)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.komaPrimaryButtonFg : Color.primary)
            .background(
                prominent ? AnyShapeStyle(Color.komaPrimaryButtonBg) : AnyShapeStyle(Color.komaSurface),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : Color.komaHairline, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct KomaBackground: View {
    var body: some View {
        Color.komaCanvas.ignoresSafeArea()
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
