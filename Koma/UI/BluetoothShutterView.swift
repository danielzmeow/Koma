//
//  BluetoothShutterView.swift
//  Koma
//
//  Half-height Liquid Glass Bluetooth Remote Shutter control sheet (panel-b / medium-v2-a)
//  and HomeView concentric crimson shutter toolbar glyph (entry-a).
//

import SwiftUI
import UIKit

/// Concentric shutter glyph with a Fujifilm crimson center cap matching Koma's 3D X-E5 body.
struct ShutterToolbarIcon: View {
    var isEnabled: Bool = true
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(
                    isEnabled ? Color.primary : Color.secondary.opacity(0.42),
                    lineWidth: max(1.6, size * 0.09)
                )
                .frame(width: size, height: size)

            Circle()
                .fill(isEnabled ? Color.komaShutterRed : Color.secondary.opacity(0.35))
                .frame(width: size * 0.48, height: size * 0.48)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

struct BluetoothShutterSheet: View {
    @ObservedObject var shutter: BluetoothShutterService
    @Environment(\.dismiss) private var dismiss

    @GestureState private var isAFGestureActive = false
    @GestureState private var isShutterGestureActive = false
    @State private var bulbPulse = false

    private var isHoldShutterInteraction: Bool {
        shutter.mode == .shutter && shutter.selfTimer == .off
    }

    var body: some View {
        VStack(spacing: 0) {
            headerRow
                .padding(.top, 20)

            modePicker
                .padding(.top, 14)

            selfTimerBar
                .padding(.top, 12)

            statusCard
                .padding(.top, 16)

            Spacer(minLength: 14)

            controlDeck
                .padding(.bottom, 18)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if #unavailable(iOS 26.0) {
                Color.komaCanvas.ignoresSafeArea()
            }
        }
        .onDisappear {
            shutter.handleSheetDisappear()
        }
        .onChange(of: isAFGestureActive) { _, active in
            if active {
                if shutter.beginFocus() {
                    impact(.light)
                }
            } else {
                shutter.endFocus()
            }
        }
        .onChange(of: isShutterGestureActive) { _, active in
            guard isHoldShutterInteraction else { return }
            if active {
                if shutter.beginShutterTouch() {
                    impact(.medium)
                }
            } else {
                shutter.endShutterTouch()
            }
        }
        .onChange(of: shutter.isHoldingShutter) { _, holding in
            if holding {
                impact(.rigid)
            }
        }
        .onChange(of: shutter.phase) { oldPhase, newPhase in
            switch newPhase {
            case .countingDown:
                selectionHaptic()
            case .triggered:
                if case .countingDown = oldPhase {
                    impact(.medium)
                }
            case .bulbLocked:
                if case .countingDown = oldPhase {
                    impact(.heavy)
                }
            default:
                break
            }
        }
        .onChange(of: shutter.isBulbLocked) { _, locked in
            if locked {
                bulbPulse = false
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    bulbPulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    bulbPulse = false
                }
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(headerDotColor)
                .frame(width: 8, height: 8)
                .opacity(shutter.isBulbLocked && bulbPulse ? 0.35 : 1)

            Text("Remote Shutter")
                .font(.system(size: 18, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(.primary)

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .komaGlassCircle(interactive: !shutter.isBulbLocked)
            }
            .buttonStyle(.plain)
            .disabled(shutter.isBulbLocked)
            .opacity(shutter.isBulbLocked ? 0.35 : 1)
            .accessibilityLabel(String(localized: "Close"))
        }
    }

    private var headerDotColor: Color {
        if shutter.isBulbLocked { return .komaAlert }
        if shutter.isCountingDown || !shutter.isConnected { return .komaWaiting }
        return .komaActive
    }

    // MARK: - Mode Segmented Control

    private var modePicker: some View {
        Picker(
            selection: Binding(
                get: { shutter.mode },
                set: {
                    selectionHaptic()
                    shutter.selectMode($0)
                }
            )
        ) {
            Text("Shutter").tag(ShutterMode.shutter)
            Text("Bulb").tag(ShutterMode.bulb)
        } label: {
            Text("Remote Shutter")
        }
        .pickerStyle(.segmented)
        .disabled(shutter.isBusy)
        .opacity(shutter.isBusy ? 0.55 : 1)
    }

    // MARK: - Self-Timer Pill Bar

    private var selfTimerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "timer")
                    .font(.system(size: 12, weight: .semibold))
                Text("Timer")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 4)

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                ForEach(ShutterSelfTimer.allCases) { option in
                    let selected = shutter.selfTimer == option
                    Button {
                        selectionHaptic()
                        shutter.selectSelfTimer(option)
                    } label: {
                        Text(timerChipTitle(option))
                            .font(.system(size: 12, weight: .semibold, design: option == .off ? .default : .rounded))
                            .monospacedDigit()
                            .foregroundStyle(selected ? Color.komaPrimaryButtonFg : Color.secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.komaPrimaryButtonBg : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .komaGlassCapsule(interactive: false)
        .disabled(shutter.isBusy)
        .opacity(shutter.isBusy ? 0.5 : 1)
    }

    private func timerChipTitle(_ option: ShutterSelfTimer) -> String {
        switch option {
        case .off: String(localized: "Off")
        case .twoSeconds: "2s"
        case .fiveSeconds: "5s"
        case .tenSeconds: "10s"
        }
    }

    // MARK: - Enlarged Central Status Card

    private var statusCard: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return VStack(spacing: 10) {
            statusCardContent
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .komaCard(cornerRadius: 22, padding: 18, bordered: false)
        .overlay {
            shape.strokeBorder(statusCardBorderColor, lineWidth: statusCardBorderWidth)
        }
        .animation(.easeInOut(duration: 0.18), value: statusAnimationKey)
    }

    @ViewBuilder
    private var statusCardContent: some View {
        switch shutter.phase {
        case .offline:
            KomaTagPill(
                text: String(localized: "Offline"),
                color: .komaWaiting,
                icon: "antenna.radiowaves.left.and.right.slash"
            )
            Text("Camera Offline")
                .font(.system(size: 24, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(.secondary)

        case .idle:
            if shutter.mode == .bulb {
                KomaTagPill(text: String(localized: "Bulb"), color: .komaActive)
                Text(verbatim: "00:00.0")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else if shutter.selfTimer != .off {
                KomaTagPill(text: String(localized: "Connected"), color: .komaActive)
                Text(verbatim: "\(shutter.selfTimer.rawValue)s")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                KomaTagPill(text: String(localized: "Connected"), color: .komaActive)
                Text("Ready")
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(.primary)
            }

        case .focusing:
            KomaTagPill(text: "AF", color: .komaActive, icon: "dot.viewfinder", monospaced: true)
            Text("Focusing")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(.primary)

        case .holdingShutter:
            KomaTagPill(text: "S2", color: .komaActive, icon: "camera.aperture", monospaced: true)
            Text("Holding")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(.primary)

        case .triggered:
            KomaTagPill(text: "S2", color: .komaActive, icon: "camera.aperture", monospaced: true)
            Text("Triggered")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(.primary)

        case .countingDown(let remaining):
            KomaTagPill(
                text: "\(shutter.selfTimer.rawValue)s",
                color: .komaWaiting,
                icon: "timer",
                monospaced: true
            )
            HStack(spacing: 16) {
                Text(verbatim: "\(remaining)")
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(.primary)

                Button {
                    impact(.light)
                    shutter.cancelCountdown()
                } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .komaGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }

        case .bulbLocked(let elapsed):
            KomaTagPill(text: "BULB", color: .komaAlert, icon: "lock.fill", monospaced: true)
            Text(verbatim: BluetoothShutterService.formatBulbElapsed(elapsed))
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.primary)
        }
    }

    private var statusCardBorderColor: Color {
        switch shutter.phase {
        case .bulbLocked: Color.komaAlert.opacity(0.42)
        case .countingDown, .offline: Color.komaWaiting.opacity(0.38)
        case .focusing, .holdingShutter, .triggered: Color.komaActive.opacity(0.38)
        case .idle: Color.komaHairline
        }
    }

    private var statusCardBorderWidth: CGFloat {
        switch shutter.phase {
        case .idle: 1
        default: 1.25
        }
    }

    private var statusAnimationKey: String {
        switch shutter.phase {
        case .offline: "offline"
        case .idle: "idle-\(shutter.mode.rawValue)-\(shutter.selfTimer.rawValue)"
        case .focusing: "focusing"
        case .holdingShutter: "holding"
        case .triggered: "triggered"
        case .countingDown(let r): "countdown-\(r)"
        case .bulbLocked: "bulb"
        }
    }

    // MARK: - Bottom Symmetric Liquid Glass Deck (medium-v2-a)

    private var controlDeck: some View {
        KomaGlassContainer(spacing: 16) {
            HStack(alignment: .center, spacing: 0) {
                afButton
                    .frame(maxWidth: .infinity)

                heroShutterButton
                    .fixedSize()

                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var afButton: some View {
        let interactive = shutter.canFocus || shutter.isFocusing

        return VStack(spacing: 3) {
            Image(systemName: "dot.viewfinder")
                .font(.system(size: 19, weight: .semibold))
            Text(verbatim: "AF")
                .font(.system(size: 11, weight: .bold, design: .rounded))
        }
        .foregroundStyle(shutter.isFocusing ? Color.komaActive : Color.primary)
        .frame(width: 68, height: 68)
        .komaGlassCircle(tint: shutter.isFocusing ? Color.komaActive : nil, interactive: interactive)
        .opacity(interactive ? 1 : 0.35)
        .scaleEffect(shutter.isFocusing ? 0.93 : 1)
        .animation(.easeOut(duration: 0.14), value: shutter.isFocusing)
        .contentShape(Circle())
        .allowsHitTesting(interactive)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isAFGestureActive) { _, state, _ in
                    state = true
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "AF"))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var heroShutterButton: some View {
        if isHoldShutterInteraction {
            heroShutterVisual(isPressed: shutter.isShutterTouchActive || shutter.isHoldingShutter)
                .contentShape(Circle())
                .allowsHitTesting(shutter.isConnected && !shutter.isFocusing)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isShutterGestureActive) { _, state, _ in
                            state = true
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Shutter"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    impact(.medium)
                    shutter.fireSingleShot()
                }
        } else {
            Button {
                impact(shutter.isBulbLocked ? .medium : (shutter.mode == .bulb && shutter.selfTimer == .off ? .heavy : .light))
                shutter.handleShutterTap()
            } label: {
                heroShutterVisual(isPressed: false)
            }
            .buttonStyle(ShutterCapPressStyle())
            .disabled(!shutter.isConnected || shutter.isFocusing)
            .accessibilityLabel(
                shutter.isBulbLocked
                    ? String(localized: "Bulb")
                    : (shutter.isCountingDown ? String(localized: "Cancel") : String(localized: "Shutter"))
            )
        }
    }

    private func heroShutterVisual(isPressed: Bool) -> some View {
        let enabled = shutter.isConnected && !shutter.isFocusing

        return ZStack {
            Circle()
                .fill(.clear)
                .frame(width: 108, height: 108)
                .komaGlassCircle(
                    tint: shutter.isBulbLocked ? Color.komaAlert : nil,
                    interactive: enabled
                )

            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.komaShutterRed, Color.komaShutterRedDeep],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.32), Color.black.opacity(0.18)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.5
                            )
                    }
                    .shadow(
                        color: Color.komaShutterRed.opacity(enabled ? 0.34 : 0),
                        radius: isPressed ? 6 : 12,
                        y: isPressed ? 2 : 5
                    )

                if shutter.isBulbLocked {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 24, height: 24)
                        .transition(.scale.combined(with: .opacity))
                } else if shutter.isCountingDown {
                    Image(systemName: "xmark")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 80, height: 80)
            .scaleEffect(isPressed ? 0.93 : 1)
            .opacity(enabled ? 1 : 0.38)
            .animation(.easeOut(duration: 0.14), value: isPressed)
            .animation(.easeInOut(duration: 0.18), value: shutter.isBulbLocked)
            .animation(.easeInOut(duration: 0.18), value: shutter.isCountingDown)
        }
    }

    // MARK: - Haptics

    private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    private func selectionHaptic() {
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }
}

private struct ShutterCapPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
