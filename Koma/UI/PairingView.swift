//
//  PairingView.swift
//  Koma
//
//  Scans for nearby Fujifilm X / GFX bodies and pairs over BLE.
//

import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var pulseA = false
    @State private var pulseB = false
    @State private var dialAngle: Double = 0
    @State private var cameraFloat = false

    private var cameras: [DiscoveredCamera] { model.camera.discoveredCameras }
    private var radarTint: Color { cameras.isEmpty ? .komaWaiting : .komaActive }

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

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
            .navigationTitle("Pair Fujifilm Camera")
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
            .onChange(of: model.camera.pairedCamera) { _, newValue in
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
        withAnimation(.linear(duration: 32).repeatForever(autoreverses: false)) {
            dialAngle = 360
        }
        withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
            cameraFloat = true
        }
    }

    private var radarHeader: some View {
        VStack(spacing: 14) {
            ZStack {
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

                Circle()
                    .strokeBorder(radarTint.opacity(pulseA ? 0.0 : 0.42), lineWidth: 1.5)
                    .frame(width: pulseA ? 184 : 76, height: pulseA ? 184 : 76)

                Circle()
                    .strokeBorder(radarTint.opacity(pulseB ? 0.0 : 0.34), lineWidth: 1.25)
                    .frame(width: pulseB ? 184 : 76, height: pulseB ? 184 : 76)

                Circle()
                    .stroke(
                        Color.primary.opacity(0.14),
                        style: StrokeStyle(lineWidth: 2.5, dash: [1.2, 6.2])
                    )
                    .frame(width: 146, height: 146)
                    .rotationEffect(.degrees(dialAngle))

                Circle()
                    .strokeBorder(Color.komaHairline, lineWidth: 1)
                    .frame(width: 138, height: 138)

                CameraHardwareVisual(
                    style: cameras.first.map { CameraAssetCatalog.bodyStyle(for: $0) } ?? .rangefinder,
                    accentTint: radarTint,
                    isLive: !cameras.isEmpty,
                    isInactive: false,
                    scale: 0.66,
                    showShadow: true
                )
                .offset(y: cameraFloat ? -3 : 3)
            }
            .frame(height: 176)

            HStack(spacing: 8) {
                BluetoothGlyph(size: 11)
                    .foregroundStyle(radarTint)
                Text(cameras.isEmpty ? "Searching Nearby…" : "\(cameras.count) Nearby")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.komaSurface, in: Capsule())
            .overlay(
                Capsule().strokeBorder(radarTint.opacity(0.32), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var discoveredSection: some View {
        if cameras.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("Scanning for Fujifilm bodies…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .komaCard(cornerRadius: 22, padding: 14)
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
        let bodyStyle = CameraAssetCatalog.bodyStyle(for: camera)
        let modelTitle = CameraAssetCatalog.modelTitle(forCameraNamed: camera.name)

        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? AnyShapeStyle(
                                RadialGradient(
                                    colors: [
                                        Color.white.opacity(0.20),
                                        Color.white.opacity(0.08),
                                    ],
                                    center: .center,
                                    startRadius: 4,
                                    endRadius: 34
                                )
                            )
                            : AnyShapeStyle(Color.komaSubtleFill)
                    )
                    .frame(width: 60, height: 48)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.komaHairline,
                                lineWidth: 0.75
                            )
                    )

                CameraHardwareVisual(
                    style: bodyStyle,
                    accentTint: .komaActive,
                    isLive: true,
                    isInactive: false,
                    scale: 0.27,
                    showShadow: false
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    BrandWordmarkView(size: 10.5)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                        .fixedSize()

                    Text(modelTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                HStack(spacing: 5) {
                    BluetoothGlyph(size: 9.5)
                        .foregroundStyle(.secondary)
                    if camera.fujifilmVariant != .basic {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.komaActive)
                    }
                    Text(camera.fujifilmVariant == .basic ? "Basic BLE" : "Secure BLE")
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
        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        )
    }

    private var pairingGuideCard: some View {
        let steps: [LocalizedStringKey] = [
            "Open NETWORK/USB SETTING → Bluetooth/SMARTPHONE SETTING on your Fujifilm camera.",
            "Select PAIRING (or PAIRING REGISTRATION on older firmware) and confirm the iOS prompt.",
            "Turn on Geotagging & set RESIZE IMAGE FOR SMARTPHONE to OFF for full-resolution Wi-Fi transfers.",
        ]

        return VStack(alignment: .leading, spacing: 14) {
            Label("Fujifilm Pairing Guide", systemImage: "book.closed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color.komaSubtleFill, in: Circle())
                        Text(step)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }
}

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
        case 4: return .komaActive
        case 3: return .primary
        case 2: return .komaWaiting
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
