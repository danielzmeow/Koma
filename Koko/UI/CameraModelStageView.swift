//
//  CameraModelStageView.swift
//  Koko
//
//  Hero camera showcase stage for the Home screen:
//   1. Unpaired (`pairedCamera == nil`): minimalist machined optical lens
//      front-element centerpiece (brand- and model-agnostic).
//   2. Paired with a bundled `.usdz` (via `CameraAssetCatalog`): interactive
//      SceneKit 3D showcase with 360° orbit controls.
//   3. Paired without a bundled `.usdz`: metallic two-tone rangefinder
//      hardware illustration with anodized top plate, leatherette body,
//      multi-coated optical prime lens, and live status LED.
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
                        accentTint: accentTint,
                        isLive: state == .ready,
                        isInactive: state == .paused || state == .disconnected
                    )
                }
            } else {
                CameraHardwareVisual(
                    accentTint: Color(white: 0.55),
                    isLive: false,
                    isInactive: false,
                    scale: 1.0,
                    showShadow: true
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: pairedCamera == nil ? 168 : 144)
    }
}

// MARK: - High-Craft Metallic Fallback Camera Illustration

struct CameraHardwareVisual: View {
    var accentTint: Color = .kokoActive
    var isLive: Bool = true
    var isInactive: Bool = false
    var scale: CGFloat = 0.92
    var showShadow: Bool = true

    var body: some View {
        ZStack {
            if showShadow {
                // Grounded studio contact shadow
                Ellipse()
                    .fill(Color.black.opacity(0.28))
                    .frame(width: 158 * scale, height: 14 * scale)
                    .blur(radius: 8 * scale)
                    .offset(y: 52 * scale)
            }

            cameraBody
                .scaleEffect(x: -scale, y: scale)
                .opacity(isInactive ? 0.72 : 1.0)
                .saturation(isInactive ? 0.65 : 1.0)
                .animation(.easeInOut(duration: 0.25), value: isInactive)
        }
        .frame(width: 178 * scale, height: 112 * scale)
    }

    private var cameraBody: some View {
        ZStack {
            HStack {
                strapLug
                Spacer()
                strapLug
            }
            .frame(width: 178)
            .offset(y: -16)

            topDialsRow
                .offset(y: -49)

            chassis
                .frame(width: 168, height: 94)

            frontDetails
                .frame(width: 168, height: 94)

            // Multi-layered optical prime lens (offset to the right when viewed from front,
            // leaving room for the ergonomic front grip on the left)
            opticalPrimeLens
                .offset(x: -10, y: 6)
        }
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

    private var topDialsRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            knurledDial(width: 20, height: 6.5)
                .padding(.leading, 18)

            Spacer()

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.84), Color(white: 0.62)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 26, height: 4)
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color(white: 0.28))
                    .frame(width: 18, height: 2)
            }

            Spacer()

            HStack(alignment: .bottom, spacing: 5) {
                knurledDial(width: 19, height: 7)

                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color(red: 0.78, green: 0.16, blue: 0.18))
                        .frame(width: 8, height: 2.5)
                    Rectangle()
                        .fill(Color(white: 0.78))
                        .frame(width: 6, height: 3.5)
                }

                knurledDial(width: 13, height: 5.5)
            }
            .padding(.trailing, 14)
        }
        .frame(width: 168)
    }

    private func knurledDial(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(white: 0.88),
                        Color(white: 0.64),
                        Color(white: 0.82),
                        Color(white: 0.54),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.22), lineWidth: 0.5)
            )
    }

    private var chassis: some View {
        let bodyShape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.165, blue: 0.18),
                    Color(red: 0.10, green: 0.105, blue: 0.12),
                    Color(red: 0.13, green: 0.135, blue: 0.15),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Sculpted ergonomic front handgrip contour (ends up on the left when flipped to front view)
            HStack {
                Spacer()
                ZStack(alignment: .leading) {
                    // Molded grip body extending from seam to baseplate
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.22, green: 0.225, blue: 0.245),
                                    Color(red: 0.14, green: 0.145, blue: 0.165),
                                    Color(red: 0.08, green: 0.085, blue: 0.10),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 24, height: 61)
                        .overlay(
                            // Crisp highlight ridge along the grip crest
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(Color.white.opacity(0.14))
                                    .frame(width: 1.5)
                                    .padding(.leading, 4)
                                Spacer()
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.42), lineWidth: 0.75)
                        )
                        .shadow(color: Color.black.opacity(0.45), radius: 3, x: -2, y: 0)
                }
                .padding(.top, 26)
                .padding(.bottom, 6)
                .padding(.trailing, 3)
            }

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
        .overlay(
            bodyShape.strokeBorder(Color.black.opacity(0.24), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 12, y: 6)
    }

    private var frontDetails: some View {
        VStack {
            HStack(alignment: .center) {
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
                .padding(.leading, 14)

                Spacer()

                Circle()
                    .fill(accentTint)
                    .frame(width: 5.5, height: 5.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.6))
                    .shadow(color: accentTint.opacity(isLive ? 0.9 : 0.25), radius: 4)
                    .padding(.trailing, 18)
            }
            .padding(.top, 6)

            Spacer()

            // Front lens release button sits on the grip side of the lens
            HStack {
                Spacer()
                Circle()
                    .fill(Color(white: 0.68))
                    .frame(width: 5.5, height: 5.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.6))
                    .padding(.trailing, 36)
                    .padding(.bottom, 16)
            }
        }
    }

    private var opticalPrimeLens: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.45))
                .frame(width: 78, height: 78)
                .blur(radius: 5)
                .offset(y: 4)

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
                .frame(width: 74, height: 74)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.75))

            Circle()
                .fill(Color(red: 0.82, green: 0.16, blue: 0.18))
                .frame(width: 2.5, height: 2.5)
                .offset(y: -35)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.22), Color(white: 0.08), Color(white: 0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 66, height: 66)
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )

            Circle()
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                .frame(width: 54, height: 54)

            Circle()
                .fill(Color(white: 0.05))
                .frame(width: 46, height: 46)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))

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
                        endRadius: 21
                    )
                )
                .frame(width: 38, height: 38)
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
                        .frame(width: 34, height: 34)
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))

            Circle()
                .fill(Color.black.opacity(0.85))
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))

            Capsule()
                .fill(Color.white.opacity(0.68))
                .frame(width: 9, height: 3.5)
                .rotationEffect(.degrees(-38))
                .offset(x: -7.5, y: -7.5)

            Circle()
                .fill(Color.cyan.opacity(0.5))
                .frame(width: 3, height: 3)
                .offset(x: 7, y: 8)
        }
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
