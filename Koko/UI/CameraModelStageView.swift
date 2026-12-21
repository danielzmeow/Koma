//
//  CameraModelStageView.swift
//  Koko
//
//  Hero camera showcase stage for the Home screen:
//   1. Unpaired (`pairedCamera == nil`): never displays a specific camera model;
//      instead shows a multi-brand BLE discovery stage.
//   2. Paired with a matching bundled `.usdz` (via `CameraAssetCatalog`): loads
//      the interactive 3D SceneKit model with 360° orbit controls.
//   3. Paired without a bundled `.usdz`: gracefully falls back to a bespoke
//      optical camera hardware schematic silhouette with live status LED.
//

import SceneKit
import SwiftUI

struct CameraModelStageView: View {
    let pairedCamera: PairedCamera?
    let state: CameraConnectionState
    let accentTint: Color

    var body: some View {
        ZStack {
            // Soft studio ambient wash responding to connection state
            RadialGradient(
                colors: [
                    accentTint.opacity(state == .ready ? 0.16 : 0.07),
                    accentTint.opacity(0.015),
                    .clear,
                ],
                center: .center,
                startRadius: 10,
                endRadius: 145
            )

            if let camera = pairedCamera {
                if let url = CameraAssetCatalog.usdzURL(for: camera) {
                    USDZSceneView(url: url)
                } else {
                    CameraHardwareFallbackView(
                        camera: camera,
                        state: state,
                        accentTint: accentTint
                    )
                }
            } else {
                UnpairedDiscoveryStage()
            }

            ViewfinderBrackets(color: Color.primary.opacity(0.14), length: 12, lineWidth: 1.1)
                .padding(8)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, minHeight: 168, maxHeight: 235)
    }
}

// MARK: - Unpaired Discovery Stage (unknown camera)

private struct UnpairedDiscoveryStage: View {
    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                ForEach([128.0, 92.0, 58.0], id: \.self) { diameter in
                    Circle()
                        .strokeBorder(
                            Color.primary.opacity(diameter == 58 ? 0.16 : 0.07),
                            lineWidth: 1
                        )
                        .frame(width: diameter, height: diameter)
                }

                Circle()
                    .fill(Color.kokoSurface)
                    .frame(width: 56, height: 56)
                    .overlay(
                        Circle().strokeBorder(Color.kokoHairline, lineWidth: 1)
                    )

                Image(systemName: "camera.aperture")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.primary.opacity(0.85))
            }

            HStack(spacing: 14) {
                ForEach(CameraBrand.allCases) { brand in
                    Text(brand.namePrefix)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Elegant Paired Fallback (when no USDZ exists for this model yet)

private struct CameraHardwareFallbackView: View {
    let camera: PairedCamera
    let state: CameraConnectionState
    let accentTint: Color

    var body: some View {
        VStack(spacing: 14) {
            rangefinderSilhouette
                .frame(width: 176, height: 112)
                .opacity(state == .paused || state == .disconnected ? 0.62 : 1.0)
                .animation(.easeInOut(duration: 0.25), value: state)

            HStack(spacing: 6) {
                Text(camera.brand.namePrefix)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(CameraAssetCatalog.modelTitle(for: camera))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Bespoke minimal rangefinder camera body schematic in vector SwiftUI.
    private var rangefinderSilhouette: some View {
        ZStack {
            // Top mechanical dials + shutter button
            HStack(alignment: .bottom, spacing: 0) {
                // Film sim / left dial
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.primary.opacity(0.22))
                    .frame(width: 18, height: 6)
                    .padding(.leading, 22)

                Spacer()

                // Hot shoe
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: 24, height: 4)

                Spacer()

                // Shutter & exposure dials
                HStack(alignment: .bottom, spacing: 7) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.24))
                        .frame(width: 18, height: 7)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.32))
                        .frame(width: 12, height: 5)
                }
                .padding(.trailing, 18)
            }
            .offset(y: -48)

            // Main camera body
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.kokoSurface)
                .frame(width: 164, height: 92)
                .overlay(
                    // Machined top plate band
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 24)
                        Rectangle()
                            .fill(Color.kokoHairline)
                            .frame(height: 0.75)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.kokoHairline, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 14, y: 8)

            // Offset rangefinder EVF window + status LED on top plate
            HStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 20, height: 13)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.kokoHairline, lineWidth: 0.75)
                    )
                    .padding(.leading, 22)

                Spacer()

                // Live camera status LED
                Circle()
                    .fill(accentTint)
                    .frame(width: 5, height: 5)
                    .shadow(color: accentTint.opacity(state == .ready ? 0.8 : 0.2), radius: 4)
                    .padding(.trailing, 24)
            }
            .offset(y: -33)

            // Concentric prime lens barrel (offset slightly toward center-right)
            ZStack {
                Circle()
                    .fill(Color.kokoCanvas)
                    .frame(width: 68, height: 68)
                    .overlay(
                        Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1.5)
                    )

                Circle()
                    .strokeBorder(Color.kokoHairline, lineWidth: 1)
                    .frame(width: 54, height: 54)

                // Multi-coated optical element
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                accentTint.opacity(state == .ready ? 0.28 : 0.10),
                                Color.primary.opacity(0.09),
                                Color.kokoCanvas,
                            ],
                            center: UnitPoint(x: 0.36, y: 0.34),
                            startRadius: 2,
                            endRadius: 22
                        )
                    )
                    .frame(width: 40, height: 40)
                    .overlay(
                        Circle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
                    )

                // Subtle lens specular glint
                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 5, height: 5)
                    .offset(x: -7, y: -7)
            }
            .offset(x: 6, y: 8)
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

// MARK: - Viewfinder Corner Brackets

struct ViewfinderBrackets: View {
    var color: Color = Color.primary.opacity(0.16)
    var length: CGFloat = 12
    var lineWidth: CGFloat = 1.1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let l = length

            Path { p in
                p.move(to: CGPoint(x: 0, y: l))
                p.addLine(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: l, y: 0))

                p.move(to: CGPoint(x: w - l, y: 0))
                p.addLine(to: CGPoint(x: w, y: 0))
                p.addLine(to: CGPoint(x: w, y: l))

                p.move(to: CGPoint(x: 0, y: h - l))
                p.addLine(to: CGPoint(x: 0, y: h))
                p.addLine(to: CGPoint(x: l, y: h))

                p.move(to: CGPoint(x: w - l, y: h))
                p.addLine(to: CGPoint(x: w, y: h))
                p.addLine(to: CGPoint(x: w, y: h - l))
            }
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .square, lineJoin: .miter))
        }
    }
}
