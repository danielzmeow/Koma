//
//  PairingView.swift
//  Koko
//
//  Scans for nearby supported cameras and lets the user pair one.
//  Features a live sonar scanning header, brand-aware device cards with
//  4-bar RSSI signal meters, and per-brand pairing instructions.
//

import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedGuideBrand: CameraBrand = .fujifilm
    @State private var radarPulse = false

    private var cameras: [DiscoveredCamera] { model.camera.discoveredCameras }

    var body: some View {
        NavigationStack {
            ZStack {
                KokoBackground()

                ScrollView {
                    VStack(spacing: 20) {
                        radarHeader
                        discoveredSection
                        pairingGuideCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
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
                withAnimation(.easeOut(duration: 2.2).repeatForever(autoreverses: false)) {
                    radarPulse = true
                }
            }
            .onDisappear { model.endPairing() }
            .onChange(of: model.camera.pairedCamera) { newValue in
                if newValue != nil { dismiss() }
            }
        }
    }

    // MARK: Radar Scanning Header

    private var radarHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                // Expanding sonar ring behind the tactile camera
                Circle()
                    .strokeBorder(Color.kokoActive.opacity(radarPulse ? 0.0 : 0.34), lineWidth: 1.5)
                    .frame(width: radarPulse ? 156 : 74, height: radarPulse ? 156 : 74)

                Circle()
                    .strokeBorder(Color.kokoHairline, lineWidth: 1)
                    .frame(width: 118, height: 118)

                CameraHardwareVisual(
                    accentTint: cameras.isEmpty ? .kokoWaiting : .kokoActive,
                    isLive: !cameras.isEmpty,
                    isInactive: false,
                    scale: 0.64,
                    showShadow: true
                )

                // Floating Bluetooth discovery badge anchored on top-right of the camera
                ZStack {
                    Circle()
                        .fill(Color.kokoSurface)
                        .frame(width: 28, height: 28)
                        .overlay(Circle().strokeBorder(Color.kokoHairline, lineWidth: 1))
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                    BluetoothGlyph(size: 12)
                        .foregroundStyle(cameras.isEmpty ? Color.kokoWaiting : Color.kokoActive)
                }
                .offset(x: 48, y: -30)
            }
            .frame(height: 132)

            Text(cameras.isEmpty ? "Searching Nearby…" : "\(cameras.count) Nearby")
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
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
            .kokoCard(cornerRadius: 18, padding: 14)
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

    private func discoveredCameraRow(_ camera: DiscoveredCamera) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.kokoSubtleFill)
                    .frame(width: 56, height: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.kokoHairline, lineWidth: 0.75)
                    )
                CameraHardwareVisual(
                    accentTint: .kokoActive,
                    isLive: true,
                    isInactive: false,
                    scale: 0.25,
                    showShadow: false
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(camera.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(camera.brand.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    HStack(spacing: 4) {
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
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                SignalBarsView(rssi: camera.rssi)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(Color.kokoSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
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

            // Brand switcher pills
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
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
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
        .kokoCard(cornerRadius: 20, padding: 16)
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
