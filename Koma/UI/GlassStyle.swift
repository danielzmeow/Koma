//
//  GlassStyle.swift
//  Koma
//
//  Design system. Koma adopts a minimal camera companion aesthetic elevated with
//  iOS 26 Liquid Glass surfaces, interactive glass pills/controls, and clean
//  fallbacks for earlier iOS releases.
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
        light: UIColor(red: 0.94, green: 0.945, blue: 0.96, alpha: 1),
        dark: UIColor(red: 0.055, green: 0.058, blue: 0.068, alpha: 1)
    )

    static let komaCanvasAccent = komaAdaptive(
        light: UIColor(red: 0.87, green: 0.89, blue: 0.93, alpha: 0.55),
        dark: UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 0.48)
    )

    static let komaSurface = komaAdaptive(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: UIColor(red: 0.11, green: 0.11, blue: 0.125, alpha: 1)
    )

    static let komaSubtleFill = komaAdaptive(
        light: UIColor(white: 0.0, alpha: 0.045),
        dark: UIColor(white: 1.0, alpha: 0.06)
    )

    static let komaHairline = komaAdaptive(
        light: UIColor(white: 0.0, alpha: 0.09),
        dark: UIColor(white: 1.0, alpha: 0.11)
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

// MARK: - Liquid Glass Modifiers & Containers

extension View {
    @ViewBuilder
    func komaCard(cornerRadius: CGFloat = 16, padding: CGFloat = 18, bordered: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        self.padding(padding)
            .background(Color.komaSurface, in: shape)
            .overlay {
                if bordered {
                    shape.strokeBorder(Color.komaHairline, lineWidth: 1)
                }
            }
            .shadow(color: Color.black.opacity(0.05), radius: 10, y: 4)
    }

    @ViewBuilder
    func komaGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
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
        if #available(iOS 26.0, *) {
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
            if #available(iOS 26.0, *) {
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
