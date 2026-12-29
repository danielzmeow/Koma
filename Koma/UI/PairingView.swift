//
//  PairingView.swift
//  Koma
//
//  Scans for nearby Fujifilm X / GFX bodies and pairs over BLE.
//  Features an organic Apple Watch Breathe-inspired petal & spreading-particle
//  discovery halo around the camera stage.
//

import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    private var cameras: [DiscoveredCamera] { model.camera.discoveredCameras }
    private var hasCameras: Bool { !cameras.isEmpty }
    // Keep `cameras.isEmpty &&` so Simulator DEBUG mock camera discovery remains reachable;
    // on real hardware, Bluetooth off / unauthorized clears `discoveredCameras`.
    private var isBluetoothUnavailable: Bool {
        cameras.isEmpty && (model.camera.state == .bluetoothOff || model.camera.state == .unauthorized)
    }
    private var radarTint: Color {
        if isBluetoothUnavailable { return .komaAlert }
        return hasCameras ? .komaActive : .cyan
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 22) {
                        radarHeader
                        if let error = model.camera.connectionError, !model.camera.isConnectionErrorDismissed {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.komaAlert)
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button {
                                    model.camera.dismissConnectionError()
                                } label: {
                                    Text("Dismiss")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .komaCard(cornerRadius: 20, padding: 14)
                        }
                        if model.camera.isPairing {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .tint(Color.komaWaiting)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Connecting to camera…")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Confirm the pairing prompt on your camera or iPhone if shown.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .komaCard(cornerRadius: 20, padding: 16)
                        } else if cameras.isEmpty && model.camera.state == .bluetoothOff {
                            HStack(spacing: 12) {
                                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                                    .font(.title3)
                                    .foregroundStyle(Color.komaAlert)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Bluetooth Off")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Turn on Bluetooth in Control Center to connect")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                            .komaCard(cornerRadius: 20, padding: 16)
                        } else if cameras.isEmpty && model.camera.state == .unauthorized {
                            VStack(spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Color.komaAlert)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Bluetooth Blocked")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("Allow Bluetooth access for Koma in Settings")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                }

                                Button {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                                } label: {
                                    Text("Open Settings")
                                }
                                .buttonStyle(GlassButtonStyle(prominent: false))
                            }
                            .komaCard(cornerRadius: 20, padding: 16)
                        } else {
                            discoveredSection
                        }
                        pairingGuideCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .animation(.smooth(duration: 0.35), value: cameras.count)
                    .animation(.smooth(duration: 0.28), value: model.camera.isPairing)
                    .animation(.smooth(duration: 0.28), value: model.camera.connectionError)
                    .animation(.smooth(duration: 0.28), value: model.camera.state)
                }
            }
            .navigationTitle("Pair Fujifilm Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { model.beginPairing() }
            .onDisappear { model.endPairing() }
            .onChange(of: model.camera.pairedCamera) { _, newValue in
                if newValue != nil { dismiss() }
            }
        }
    }

    private var radarHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                BreatheDiscoveryHalo(
                    primaryColor: isBluetoothUnavailable
                        ? Color.komaAlert
                        : (hasCameras ? .komaActive : Color(red: 0.24, green: 0.72, blue: 0.88)),
                    secondaryColor: isBluetoothUnavailable
                        ? Color.komaAlert.opacity(0.45)
                        : (hasCameras ? .mint : Color(red: 0.36, green: 0.56, blue: 0.96)),
                    isFound: hasCameras,
                    isDark: colorScheme == .dark
                )
                .frame(width: 220, height: 220)
                .opacity(isBluetoothUnavailable ? 0.26 : 1)

                CameraHardwareVisual(
                    style: cameras.first.map { CameraAssetCatalog.bodyStyle(for: $0) } ?? .rangefinder,
                    accentTint: radarTint,
                    isLive: hasCameras,
                    isInactive: isBluetoothUnavailable,
                    scale: 0.66,
                    showShadow: true
                )
            }
            .frame(height: 196)

            HStack(spacing: 7) {
                if cameras.isEmpty && model.camera.state == .bluetoothOff {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.komaAlert)
                    Text("Bluetooth Off")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                } else if cameras.isEmpty && model.camera.state == .unauthorized {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.komaAlert)
                    Text("Bluetooth Blocked")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                } else {
                    BluetoothGlyph(size: 11)
                        .foregroundStyle(radarTint)
                    Text(cameras.isEmpty ? String(localized: "Searching Nearby…") : String(localized: "\(cameras.count) Nearby"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .komaGlassCapsule(tint: radarTint, interactive: false)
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func discoveredCameraRow(_ camera: DiscoveredCamera) -> some View {
        let bodyStyle = CameraAssetCatalog.bodyStyle(for: camera)
        let modelTitle = CameraAssetCatalog.modelTitle(forCameraNamed: camera.name)
        let isSecure = camera.fujifilmVariant != .basic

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

            VStack(alignment: .leading, spacing: 6) {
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

                KomaTagPill(
                    text: isSecure ? String(localized: "Secure BLE") : String(localized: "Basic BLE"),
                    color: isSecure ? .komaActive : .secondary,
                    icon: isSecure ? "lock.shield.fill" : "antenna.radiowaves.left.and.right"
                )
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                SignalBarsView(rssi: camera.rssi)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .komaCard(cornerRadius: 22, padding: 0)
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

            VStack(alignment: .leading, spacing: 10) {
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaCard(cornerRadius: 22, padding: 16)
    }
}

// MARK: - Apple Watch Breathe + Spreading Particles Discovery Halo

private struct BreatheDiscoveryHalo: View {
    let primaryColor: Color
    let secondaryColor: Color
    let isFound: Bool
    let isDark: Bool

    private let petalCount = 6
    private let particleCount = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let breath = (sin(t * 1.15) + 1.0) * 0.5 // 0...1 smooth inhale/exhale
            let petalOffset: CGFloat = isFound ? (14 + breath * 10) : (18 + breath * 22)
            let petalSize: CGFloat = isFound ? (74 + breath * 14) : (64 + breath * 26)
            let rotationDegrees = t * (isFound ? 8.0 : 14.0)

            ZStack {
                // Soft ambient core glow
                RadialGradient(
                    colors: [
                        primaryColor.opacity(isDark ? 0.24 : 0.16),
                        secondaryColor.opacity(isDark ? 0.08 : 0.05),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 10,
                    endRadius: 104
                )

                // Apple Watch Breathe-inspired translucent petals
                ZStack {
                    ForEach(0..<petalCount, id: \.self) { index in
                        let angle = Double(index) * (360.0 / Double(petalCount))
                        let color = index.isMultiple(of: 2) ? primaryColor : secondaryColor
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        color.opacity(isDark ? 0.34 : 0.22),
                                        color.opacity(isDark ? 0.08 : 0.05),
                                    ],
                                    center: .center,
                                    startRadius: 2,
                                    endRadius: petalSize * 0.55
                                )
                            )
                            .frame(width: petalSize, height: petalSize)
                            .offset(y: -petalOffset)
                            .rotationEffect(.degrees(angle))
                    }
                }
                .rotationEffect(.degrees(rotationDegrees))
                .blur(radius: 4)

                // Outward-spreading luminous particles
                Canvas { context, size in
                    let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    let goldenAngle = 2.399963229728653 // radians
                    let cycleDuration = isFound ? 4.2 : 2.8

                    for i in 0..<particleCount {
                        let phaseOffset = Double(i) / Double(particleCount)
                        let progress = ((t / cycleDuration) + phaseOffset).truncatingRemainder(dividingBy: 1.0)
                        let eased = 1.0 - pow(1.0 - progress, 2.1)
                        let radius = 30.0 + eased * (isFound ? 56.0 : 76.0)
                        let angle = Double(i) * goldenAngle + t * 0.18
                        let x = center.x + cos(angle) * radius
                        let y = center.y + sin(angle) * radius

                        // Smooth fade-in and fade-out envelope
                        let fadeIn = min(1.0, progress * 4.5)
                        let fadeOut = max(0.0, 1.0 - max(0.0, (progress - 0.55) / 0.45))
                        let alpha = fadeIn * fadeOut * (isDark ? 0.72 : 0.55)
                        let dotSize = (isFound ? 3.0 : 3.8) * (0.65 + 0.35 * (1.0 - progress))

                        let rect = CGRect(
                            x: x - dotSize * 0.5,
                            y: y - dotSize * 0.5,
                            width: dotSize,
                            height: dotSize
                        )
                        let tint = i.isMultiple(of: 2) ? primaryColor : secondaryColor
                        context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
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
