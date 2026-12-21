//
//  CameraModelStageView.swift
//  Koko
//
//  Hero camera showcase stage for the Home screen:
//   - Paired with a bundled `.usdz` (via `CameraAssetCatalog`): loads the
//     interactive 3D SceneKit showcase with 360° orbit controls.
//   - Otherwise renders a tactile metallic camera hardware visual matched to
//     the body silhouette (`rangefinder` flat-top vs `pentaprism` 军舰头).
//

import SceneKit
import SwiftUI

struct CameraModelStageView: View {
    let pairedCamera: PairedCamera?
    let state: CameraConnectionState
    let accentTint: Color

    var body: some View {
        ZStack {
            if let camera = pairedCamera {
                RadialGradient(
                    colors: [
                        accentTint.opacity(state == .ready ? 0.16 : 0.06),
                        accentTint.opacity(0.015),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 8,
                    endRadius: 108
                )

                if let url = CameraAssetCatalog.usdzURL(for: camera) {
                    USDZSceneView(url: url)
                } else {
                    CameraHardwareVisual(
                        style: CameraAssetCatalog.bodyStyle(for: camera),
                        brand: camera.brand,
                        accentTint: accentTint,
                        isLive: state == .ready,
                        isInactive: state == .paused || state == .disconnected
                    )
                }
            } else {
                CameraHardwareVisual(
                    style: .rangefinder,
                    brand: .fujifilm,
                    accentTint: Color(white: 0.55),
                    isLive: false,
                    isInactive: false,
                    scale: 1.0,
                    showShadow: true
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: pairedCamera == nil ? 168 : 148)
    }
}

// MARK: - High-Craft Metallic Fallback Camera Visual (Rangefinder & Pentaprism)

struct CameraHardwareVisual: View {
    @Environment(\.colorScheme) private var colorScheme

    var style: CameraBodyStyle = .rangefinder
    var brand: CameraBrand = .fujifilm
    var accentTint: Color = .kokoActive
    var isLive: Bool = true
    var isInactive: Bool = false
    var scale: CGFloat = 0.92
    var showShadow: Bool = true

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            // Subtle studio backlight halo in Dark Mode so matte-black pentaprism bodies separate crisply
            if isDark && showShadow && style == .pentaprism {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.11), Color.white.opacity(0.03), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 96 * scale
                        )
                    )
                    .frame(width: 196 * scale, height: 132 * scale)
            }

            if showShadow {
                Ellipse()
                    .fill(Color.black.opacity(0.28))
                    .frame(width: 158 * scale, height: 14 * scale)
                    .blur(radius: 8 * scale)
                    .offset(y: (style == .pentaprism ? 56 : 52) * scale)
            }

            Group {
                switch style {
                case .rangefinder:
                    rangefinderFrontBody
                case .pentaprism:
                    pentaprismFrontBody
                }
            }
            .scaleEffect(scale)
            .opacity(isInactive ? 0.72 : 1.0)
            .saturation(isInactive ? 0.65 : 1.0)
            .animation(.easeInOut(duration: 0.25), value: isInactive)
        }
        .frame(width: 178 * scale, height: (style == .pentaprism ? 124 : 112) * scale)
    }

    // MARK: 1. Flat-Top Rangefinder (Front View: grip + shutter on left, lens offset right, EVF on right)

    private var rangefinderFrontBody: some View {
        ZStack {
            // Left & right machined metal strap lugs
            HStack {
                strapLug
                Spacer()
                strapLug
            }
            .frame(width: 178)
            .offset(y: -16)

            // Top mechanical dials (left: exp comp + crimson shutter + shutter speed; center: hot shoe; right: film sim dial)
            rangefinderTopDials
                .offset(y: -49)

            // Two-tone anodized silver + matte black leatherette chassis
            rangefinderChassis
                .frame(width: 168, height: 94)

            // Front details (left status LED + lens release; right rangefinder EVF window)
            rangefinderFrontDetails
                .frame(width: 168, height: 94)

            // Multi-coated optical prime lens offset right to clear the left ergonomic grip
            opticalPrimeLens(diameter: 74, mountRingAccent: nil, barrelRedStripe: false)
                .offset(x: 10, y: 6)
        }
    }

    private var rangefinderTopDials: some View {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 5) {
                knurledDial(width: 13, height: 5.5, dark: false)

                // Soft-release shutter button with anodized crimson cap
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color(red: 0.78, green: 0.16, blue: 0.18))
                        .frame(width: 8, height: 2.5)
                    Rectangle()
                        .fill(Color(white: 0.78))
                        .frame(width: 6, height: 3.5)
                }

                knurledDial(width: 19, height: 7, dark: false)
            }
            .padding(.leading, 14)

            Spacer()

            hotShoe(dark: false)

            Spacer()

            knurledDial(width: 20, height: 6.5, dark: false)
                .padding(.trailing, 18)
        }
        .frame(width: 168)
    }

    private var rangefinderChassis: some View {
        let bodyShape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return ZStack {
            // Matte vulcanite leatherette body
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.165, blue: 0.18),
                    Color(red: 0.10, green: 0.105, blue: 0.12),
                    Color(red: 0.13, green: 0.135, blue: 0.15),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Left sculpted ergonomic front handgrip
            HStack {
                frontHandgrip(width: 24, height: 61, cornerRadius: 6)
                    .padding(.top, 26)
                    .padding(.bottom, 6)
                    .padding(.leading, 3)
                Spacer()
            }

            // Machined anodized silver aluminum top plate & bottom baseplate
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    LinearGradient(
                        colors: [
                            Color(red: 0.89, green: 0.895, blue: 0.91),
                            Color(red: 0.77, green: 0.78, blue: 0.80),
                            Color(red: 0.83, green: 0.84, blue: 0.86),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    Rectangle()
                        .fill(Color.white.opacity(0.65))
                        .frame(height: 1)
                }
                .frame(height: 25)

                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(height: 1)

                Spacer()

                Rectangle()
                    .fill(Color.black.opacity(0.35))
                    .frame(height: 0.75)
                LinearGradient(
                    colors: [
                        Color(red: 0.74, green: 0.75, blue: 0.77),
                        Color(red: 0.82, green: 0.83, blue: 0.85),
                        Color(red: 0.68, green: 0.69, blue: 0.71),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 5.5)
            }
        }
        .clipShape(bodyShape)
        .overlay(bodyShape.strokeBorder(Color.black.opacity(0.24), lineWidth: 0.75))
        .shadow(color: Color.black.opacity(0.22), radius: 12, y: 6)
    }

    private var rangefinderFrontDetails: some View {
        VStack {
            HStack(alignment: .center) {
                // Live connection status LED on left top plate
                Circle()
                    .fill(accentTint)
                    .frame(width: 5.5, height: 5.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.6))
                    .shadow(color: accentTint.opacity(isLive ? 0.9 : 0.25), radius: 4)
                    .padding(.leading, 18)

                Spacer()

                // Rangefinder EVF window on right top plate
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.14), Color(white: 0.24), Color(white: 0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Path { p in
                        p.move(to: CGPoint(x: 2, y: 12))
                        p.addLine(to: CGPoint(x: 11, y: 2))
                        p.addLine(to: CGPoint(x: 15, y: 2))
                        p.addLine(to: CGPoint(x: 6, y: 12))
                        p.closeSubpath()
                    }
                    .fill(Color.white.opacity(0.22))
                }
                .frame(width: 21, height: 13)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color(white: 0.45), lineWidth: 0.8)
                )
                .padding(.trailing, 14)
            }
            .padding(.top, 6)

            Spacer()

            // Lens release button on grip side of lens
            HStack {
                Circle()
                    .fill(Color(white: 0.68))
                    .frame(width: 5.5, height: 5.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.6))
                    .padding(.leading, 36)
                    .padding(.bottom, 16)
                Spacer()
            }
        }
    }

    // MARK: 2. Centered EVF Pentaprism ("军舰头", e.g. Sony α7 IV, Canon EOS R6 II, Fujifilm X-T5)

    private var pentaprismFrontBody: some View {
        let mountAccent: Color? = brand == .sony ? Color(red: 0.88, green: 0.46, blue: 0.14) : nil
        let canonRedStripe = brand == .canon

        return ZStack {
            // Left & right pro dark-chrome strap eyelets
            HStack {
                strapLug
                Spacer()
                strapLug
            }
            .frame(width: 178)
            .offset(y: -12)

            // Iconic centered EVF pentaprism hump ("军舰头") with hot shoe on crown
            pentaprismCrown
                .offset(x: 6, y: -49)

            // Shoulder controls (left: shutter button + grip shoulder; right: mode dial + drive dial)
            pentaprismShoulders
                .offset(y: -44)

            // Pro matte-black magnesium alloy chassis + deep left handgrip
            pentaprismChassis
                .frame(width: 168, height: 92)
                .offset(y: 4)

            // Front pro details (left status LED, front command wheel, lens release button)
            pentaprismFrontDetails
                .frame(width: 168, height: 92)
                .offset(y: 4)

            // Large-aperture pro lens centered right beneath the pentaprism hump
            opticalPrimeLens(
                diameter: 78,
                mountRingAccent: mountAccent,
                barrelRedStripe: canonRedStripe
            )
            .offset(x: 6, y: 10)
        }
    }

    private var pentaprismCrown: some View {
        ZStack(alignment: .top) {
            // Chamfered trapezoid EVF pentaprism prism housing
            PentaprismHumpShape()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.34, green: 0.35, blue: 0.38),
                                Color(red: 0.22, green: 0.23, blue: 0.26),
                                Color(red: 0.16, green: 0.165, blue: 0.19),
                            ]
                            : [
                                Color(red: 0.25, green: 0.255, blue: 0.28),
                                Color(red: 0.15, green: 0.155, blue: 0.175),
                                Color(red: 0.11, green: 0.115, blue: 0.13),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 68, height: 24)
                .overlay(
                    PentaprismHumpShape()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.52 : 0.18),
                                    Color.white.opacity(isDark ? 0.20 : 0.08),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: isDark ? 1.1 : 0.8
                        )
                )
                .overlay(
                    // Crisp machined crown specular highlight
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.white.opacity(isDark ? 0.42 : 0.24))
                        .frame(width: 36, height: 1)
                        .offset(y: -10.5)
                )

            // Top hot shoe seated right on top of the pentaprism hump
            hotShoe(dark: true)
                .offset(y: -4)

            // Subtle machined center crest line / optical logo recess
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.white.opacity(isDark ? 0.24 : 0.14))
                .frame(width: 16, height: 2)
                .offset(y: 9)
        }
    }

    private var pentaprismShoulders: some View {
        HStack(alignment: .bottom, spacing: 0) {
            // Left grip shoulder: angled pro shutter release button
            VStack(spacing: 0) {
                Capsule()
                    .fill(Color(white: 0.78))
                    .frame(width: 11, height: 3)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color(white: 0.28))
                    .frame(width: 15, height: 4)
            }
            .padding(.leading, 12)

            Spacer()

            // Right shoulder: knurled PASM mode dial + secondary control dial
            HStack(alignment: .bottom, spacing: 5) {
                knurledDial(width: 18, height: 7.5, dark: true)
                knurledDial(width: 12, height: 5.5, dark: true)
            }
            .padding(.trailing, 12)
        }
        .frame(width: 168)
    }

    private var pentaprismChassis: some View {
        let bodyShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            // Pro matte-black magnesium alloy finish (lifted slightly to brushed gunmetal in Dark Mode)
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.26, green: 0.27, blue: 0.30),
                        Color(red: 0.16, green: 0.17, blue: 0.19),
                        Color(red: 0.20, green: 0.21, blue: 0.235),
                    ]
                    : [
                        Color(red: 0.19, green: 0.195, blue: 0.215),
                        Color(red: 0.11, green: 0.115, blue: 0.13),
                        Color(red: 0.14, green: 0.145, blue: 0.165),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle anodized dark-gunmetal top shoulder band
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.33, green: 0.34, blue: 0.37),
                                Color(red: 0.22, green: 0.23, blue: 0.26),
                            ]
                            : [
                                Color(red: 0.24, green: 0.245, blue: 0.27),
                                Color(red: 0.16, green: 0.165, blue: 0.185),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Rectangle()
                        .fill(Color.white.opacity(isDark ? 0.34 : 0.18))
                        .frame(height: 0.9)
                }
                .frame(height: 20)

                Rectangle()
                    .fill(Color.black.opacity(0.5))
                    .frame(height: 1)

                Spacer()
            }

            // Deep sculpted pro handgrip on left side (with recessed front command wheel)
            HStack {
                ZStack(alignment: .top) {
                    frontHandgrip(width: 30, height: 76, cornerRadius: 8)

                    // Recessed front command dial wheel tucked near top of grip
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.48), Color(white: 0.24), Color(white: 0.42)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 14, height: 4.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.6), lineWidth: 0.6)
                        )
                        .padding(.top, 7)

                    // Subtle Canon/Sony red/accent grip line detail
                    if brand == .canon {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(Color(red: 0.86, green: 0.16, blue: 0.18))
                            .frame(width: 16, height: 2)
                            .padding(.top, 16)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 6)
                .padding(.leading, 3)

                Spacer()
            }
        }
        .clipShape(bodyShape)
        .overlay(
            bodyShape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isDark ? 0.44 : 0.16),
                        Color.white.opacity(isDark ? 0.18 : 0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: isDark ? 1.05 : 0.75
            )
        )
        .shadow(color: Color.black.opacity(0.26), radius: 13, y: 6)
    }

    private var pentaprismFrontDetails: some View {
        VStack {
            HStack {
                // AF assist / live connection status LED tucked beside the left grip
                Circle()
                    .fill(accentTint)
                    .frame(width: 5.5, height: 5.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.4), lineWidth: 0.6))
                    .shadow(color: accentTint.opacity(isLive ? 0.9 : 0.25), radius: 4)
                    .padding(.leading, 38)
                    .padding(.top, 10)

                Spacer()
            }

            Spacer()

            // Lens release button on the lower-right side of the pro lens mount
            HStack {
                Spacer()
                Circle()
                    .fill(Color(white: 0.42))
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.55), lineWidth: 0.6))
                    .padding(.trailing, 20)
                    .padding(.bottom, 16)
            }
        }
    }

    // MARK: Shared Hardware Sub-parts

    private func frontHandgrip(width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.085, blue: 0.10),
                        Color(red: 0.15, green: 0.155, blue: 0.175),
                        Color(red: 0.22, green: 0.225, blue: 0.245),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: width, height: height)
            .overlay(
                HStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1.5)
                        .padding(.trailing, 4)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 3, x: 2, y: 0)
    }

    private var strapLug: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(white: 0.86), Color(white: 0.56), Color(white: 0.76)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 6, height: 11)
            .overlay(
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5)
            )
    }

    private func hotShoe(dark: Bool) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: dark
                            ? [Color(white: 0.42), Color(white: 0.24)]
                            : [Color(white: 0.84), Color(white: 0.62)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 26, height: 4)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color(white: dark ? 0.14 : 0.28))
                .frame(width: 18, height: 2)
        }
    }

    private func knurledDial(width: CGFloat, height: CGFloat, dark: Bool) -> some View {
        let darkColors = isDark
            ? [Color(white: 0.56), Color(white: 0.32), Color(white: 0.50), Color(white: 0.26)]
            : [Color(white: 0.36), Color(white: 0.20), Color(white: 0.32), Color(white: 0.16)]
        let lightColors = [Color(white: 0.88), Color(white: 0.64), Color(white: 0.82), Color(white: 0.54)]

        return RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(
                LinearGradient(
                    colors: dark ? darkColors : lightColors,
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(
                        dark && isDark ? Color.white.opacity(0.28) : Color.black.opacity(dark ? 0.45 : 0.22),
                        lineWidth: 0.5
                    )
            )
    }

    private func opticalPrimeLens(
        diameter: CGFloat,
        mountRingAccent: Color?,
        barrelRedStripe: Bool
    ) -> some View {
        let ratio = diameter / 74.0
        return ZStack {
            Circle()
                .fill(Color.black.opacity(0.45))
                .frame(width: 78 * ratio, height: 78 * ratio)
                .blur(radius: 5)
                .offset(y: 4)

            // Brushed aluminum or copper-accented lens mount flange
            Circle()
                .fill(
                    AngularGradient(
                        colors: [
                            Color(white: 0.86),
                            Color(white: 0.56),
                            Color(white: 0.82),
                            Color(white: 0.48),
                            Color(white: 0.86),
                        ],
                        center: .center
                    )
                )
                .frame(width: 74 * ratio, height: 74 * ratio)
                .overlay(
                    Circle().strokeBorder(
                        mountRingAccent ?? Color.black.opacity(0.35),
                        lineWidth: mountRingAccent != nil ? 1.6 : 0.75
                    )
                )

            // Lens mount index dot
            Circle()
                .fill(Color(red: 0.82, green: 0.16, blue: 0.18))
                .frame(width: 2.5, height: 2.5)
                .offset(y: -35 * ratio)

            // Satin anodized black barrel
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.22), Color(white: 0.08), Color(white: 0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 66 * ratio, height: 66 * ratio)
                .overlay(
                    Circle().strokeBorder(
                        barrelRedStripe ? Color(red: 0.84, green: 0.14, blue: 0.16) : Color.white.opacity(0.14),
                        lineWidth: barrelRedStripe ? 1.3 : 0.75
                    )
                )

            Circle()
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                .frame(width: 54 * ratio, height: 54 * ratio)

            Circle()
                .fill(Color(white: 0.05))
                .frame(width: 46 * ratio, height: 46 * ratio)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))

            // Multi-coated optical front glass element
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.12, green: 0.24, blue: 0.34),
                            Color(red: 0.05, green: 0.09, blue: 0.14),
                            Color(white: 0.03),
                        ],
                        center: UnitPoint(x: 0.35, y: 0.32),
                        startRadius: 2,
                        endRadius: 21 * ratio
                    )
                )
                .frame(width: 38 * ratio, height: 38 * ratio)
                .overlay(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    (isLive ? Color.kokoActive : Color.cyan).opacity(0.28),
                                    .clear,
                                    Color.purple.opacity(0.22),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34 * ratio, height: 34 * ratio)
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))

            Circle()
                .fill(Color.black.opacity(0.85))
                .frame(width: 15 * ratio, height: 15 * ratio)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))

            Capsule()
                .fill(Color.white.opacity(0.68))
                .frame(width: 9 * ratio, height: 3.5 * ratio)
                .rotationEffect(.degrees(-38))
                .offset(x: -7.5 * ratio, y: -7.5 * ratio)

            Circle()
                .fill(Color.cyan.opacity(0.5))
                .frame(width: 3 * ratio, height: 3 * ratio)
                .offset(x: 7 * ratio, y: 8 * ratio)
        }
    }
}

/// Chamfered trapezoidal pentaprism hump ("军舰头") silhouette.
private struct PentaprismHumpShape: InsettableShape {
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> PentaprismHumpShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let topInset = r.width * 0.21
        let corner: CGFloat = 4

        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + topInset - corner, y: r.minY + corner))
        p.addQuadCurve(
            to: CGPoint(x: r.minX + topInset + corner, y: r.minY),
            control: CGPoint(x: r.minX + topInset, y: r.minY)
        )
        p.addLine(to: CGPoint(x: r.maxX - topInset - corner, y: r.minY))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX - topInset + corner, y: r.minY + corner),
            control: CGPoint(x: r.maxX - topInset, y: r.minY)
        )
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Interactive SceneKit USDZ Host

private struct USDZSceneView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X

        if let scene = try? SCNScene(url: url, options: [.checkConsistency: true]) {
            scene.background.contents = UIColor.clear

            let spin = SCNAction.repeatForever(
                SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 28)
            )
            scene.rootNode.childNodes.forEach { $0.runAction(spin) }
            view.scene = scene
        }

        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        // Preserve user's manual orbit camera across SwiftUI state updates.
    }
}
