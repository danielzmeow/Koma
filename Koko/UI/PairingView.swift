//
//  PairingView.swift
//  Koko
//
//  Scans for nearby supported cameras and lets the user pair one.
//  Features a rich animated optical-compass radar showcase, concentric-radius
//  camera cards with model-matched rangefinder / pentaprism hardware visuals,
//  4-bar RSSI signal meters, and per-brand pairing instructions.
//

import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedGuideBrand: CameraBrand = .fujifilm
    @State private var pulseA = false
    @State private var pulseB = false
    @State private var orbitAngle: Double = 0
    @State private var dialAngle: Double = 0
    @State private var cameraFloat = false

    private var cameras: [DiscoveredCamera] { model.camera.discoveredCameras }
    private var radarTint: Color { cameras.isEmpty ? .kokoWaiting : .kokoActive }

    var body: some View {
        NavigationStack {
            ZStack {
                KokoBackground()

                ScrollView {
                    VStack(spacing: 22) {
                        radarHeader
                        discoveredSection
                        pairingGuideCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("Pair a Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                model.beginPairing()
                startRadarAnimations()
            }
            .onDisappear { model.endPairing() }
            .onChange(of: model.camera.pairedCamera) { newValue in
                if newValue != nil { dismiss() }
            }
        }
    }

    private func startRadarAnimations() {
        withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false)) {
            pulseA = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
            withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false)) {
                pulseB = true
            }
        }
        withAnimation(.linear(duration: 8).repeatForever(autoreverses: false)) {
            orbitAngle = 360
        }
        withAnimation(.linear(duration: 32).repeatForever(autoreverses: false)) {
            dialAngle = 360
        }
        withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
            cameraFloat = true
        }
    }

    // MARK: Rich Optical-Compass Radar Header

    private var radarHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                // Soft luminous studio backdrop
                RadialGradient(
                    colors: [
                        radarTint.opacity(0.18),
                        radarTint.opacity(0.05),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 14,
                    endRadius: 96
                )
                .frame(width: 196, height: 196)

                // Dual staggered sonar pulse rings
                Circle()
                    .strokeBorder(radarTint.opacity(pulseA ? 0.0 : 0.42), lineWidth: 1.5)
                    .frame(width: pulseA ? 184 : 76, height: pulseA ? 184 : 76)

                Circle()
                    .strokeBorder(radarTint.opacity(pulseB ? 0.0 : 0.34), lineWidth: 1.25)
                    .frame(width: pulseB ? 184 : 76, height: pulseB ? 184 : 76)

                // Rotating precision optical degree-tick ring
                Circle()
                    .stroke(
                        Color.primary.opacity(0.14),
                        style: StrokeStyle(lineWidth: 2.5, dash: [1.2, 6.2])
                    )
                    .frame(width: 146, height: 146)
                    .rotationEffect(.degrees(dialAngle))

                // Rotating subtle angular radar sweep beam
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [
                                radarTint.opacity(0.22),
                                radarTint.opacity(0.04),
                                .clear,
                                .clear,
                            ],
                            center: .center
                        )
                    )
                    .frame(width: 138, height: 138)
                    .rotationEffect(.degrees(orbitAngle))

                // Inner precision orbit ring + glowing orbiting signal beacon
                Circle()
                    .strokeBorder(Color.kokoHairline, lineWidth: 1)
                    .frame(width: 138, height: 138)

                Circle()
                    .fill(radarTint)
                    .frame(width: 7, height: 7)
                    .shadow(color: radarTint.opacity(0.85), radius: 5)
                    .offset(y: -69)
                    .rotationEffect(.degrees(orbitAngle))

                // Floating tactile camera centerpiece (shows pentaprism or rangefinder based on first discovered body)
                CameraHardwareVisual(
                    style: cameras.first.map { CameraAssetCatalog.bodyStyle(for: $0) } ?? .rangefinder,
                    brand: cameras.first?.brand ?? .fujifilm,
                    accentTint: radarTint,
                    isLive: !cameras.isEmpty,
                    isInactive: false,
                    scale: 0.66,
                    showShadow: true
                )
                .offset(y: cameraFloat ? -3 : 3)
            }
            .frame(height: 176)

            // Crisp status + Bluetooth scanning pill below the camera (never overlapping the EVF)
            HStack(spacing: 8) {
                BluetoothGlyph(size: 11)
                    .foregroundStyle(radarTint)
                Text(cameras.isEmpty ? "Searching Nearby…" : "\(cameras.count) Nearby")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.kokoSurface, in: Capsule())
            .overlay(
                Capsule().strokeBorder(radarTint.opacity(0.32), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Discovered Cameras List

    @ViewBuilder
    private var discoveredSection: some View {
        if cameras.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("Scanning…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .kokoCard(cornerRadius: 22, padding: 14)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Nearby Cameras")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)

                VStack(spacing: 10) {
                    ForEach(cameras) { camera in
                        Button {
                            model.pair(with: camera)
                        } label: {
                            discoveredCameraRow(camera)
                        }
                        .buttonStyle(PairingRowPressStyle())
                    }
                }
            }
        }
    }

    /// Concentric-radius camera row: outer radius 22 − 10pt padding = inner radius 12.
    private func discoveredCameraRow(_ camera: DiscoveredCamera) -> some View {
        let bodyStyle = CameraAssetCatalog.bodyStyle(for: camera)
        let modelTitle = CameraAssetCatalog.modelTitle(for: PairedCamera(
            identifier: camera.id,
            name: camera.name,
            brand: camera.brand
        ))

        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.kokoSubtleFill)
                    .frame(width: 60, height: 48)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.kokoHairline, lineWidth: 0.75)
                    )

                CameraHardwareVisual(
                    style: bodyStyle,
                    brand: camera.brand,
                    accentTint: .kokoActive,
                    isLive: true,
                    isInactive: false,
                    scale: 0.27,
                    showShadow: false
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(camera.brand.namePrefix)
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)

                    Text(modelTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    BluetoothGlyph(size: 9.5)
                        .foregroundStyle(.secondary)
                    if camera.brand == .fujifilm && camera.fujifilmVariant != .basic {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.kokoActive)
                    }
                    Text(protocolLabel(for: camera))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                SignalBarsView(rssi: camera.rssi)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .background(Color.kokoSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.kokoHairline, lineWidth: 1)
        )
    }

    private func protocolLabel(for camera: DiscoveredCamera) -> String {
        switch camera.brand {
        case .fujifilm:
            return camera.fujifilmVariant == .basic ? "Basic BLE" : "Secure BLE"
        case .sony:
            return "Location Link"
        case .canon:
            return "Smart Device"
        }
    }

    // MARK: Per-Brand Pairing Guide

    private var pairingGuideCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Pairing Guide", systemImage: "book.closed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 6) {
                ForEach(CameraBrand.allCases) { brand in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedGuideBrand = brand
                        }
                    } label: {
                        Text(brand.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selectedGuideBrand == brand ? Color.kokoPrimaryButtonFg : Color.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                selectedGuideBrand == brand
                                    ? AnyShapeStyle(Color.kokoPrimaryButtonBg)
                                    : AnyShapeStyle(Color.kokoSubtleFill),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(guideSteps(for: selectedGuideBrand).enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color.kokoSubtleFill, in: Circle())
                        Text(step)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .kokoCard(cornerRadius: 22, padding: 16)
    }

    private func guideSteps(for brand: CameraBrand) -> [String] {
        switch brand {
        case .fujifilm:
            return [
                "Open Connection Setting → Bluetooth Settings on the camera.",
                "Select Pairing Registration and accept the iOS pairing prompt.",
                "Turn on Geotagging & Auto Image Transfer Location if available.",
            ]
        case .sony:
            return [
                "Open Network → Bluetooth → Pairing on your Alpha / ZV body.",
                "Enable Location Info. Link under Smartphone Connect.",
                "Keep the camera awake until Koko confirms connection.",
            ]
        case .canon:
            return [
                "Open Wireless Communication → Connect to Smartphone.",
                "Select Add a Device to Connect To over Bluetooth.",
                "Confirm the pairing prompt directly on the camera screen.",
            ]
        }
    }
}

// MARK: - Authentic 4-Bar RSSI Signal Strength Meter

private struct SignalBarsView: View {
    let rssi: Int

    private var activeBars: Int {
        switch rssi {
        case (-55)...: return 4
        case (-70)...(-56): return 3
        case (-84)...(-71): return 2
        default: return 1
        }
    }

    private var barTint: Color {
        switch activeBars {
        case 4: return .kokoActive
        case 3: return .primary
        case 2: return .kokoWaiting
        default: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(level <= activeBars ? barTint : Color.primary.opacity(0.14))
                    .frame(width: 3, height: CGFloat(4 + level * 3))
            }
        }
        .accessibilityLabel("Signal strength \(activeBars) of 4 bars")
    }
}

private struct PairingRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
