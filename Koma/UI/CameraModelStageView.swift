import SceneKit
import SwiftUI

struct CameraModelStageView: View {
    @EnvironmentObject private var model: AppModel
    let pairedCamera: PairedCamera?
    let state: CameraConnectionState
    let accentTint: Color

    private var battery: Int? {
        if let percent = model.camera.batteryPercent { return percent }
        if case let .connected(_, _, value?) = model.transfer.wifiPhase, value <= 100 { return Int(value) }
        return nil
    }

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

                CameraHardwareVisual(
                    style: CameraAssetCatalog.bodyStyle(for: camera),
                    accentTint: accentTint,
                    isLive: state == .ready,
                    isInactive: state == .paused || state == .disconnected,
                    interactive: true,
                    searching: [.connecting, .handshaking, .searching].contains(state)
                )
                if let battery {
                    let batteryText = (Double(battery) / 100.0).formatted(.percent.precision(.fractionLength(0)))
                    Label(batteryText, systemImage: "battery.\(Int((Double(battery) / 25).rounded()) * 25)percent")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            } else {
                CameraHardwareVisual(
                    style: .rangefinder,
                    accentTint: Color(white: 0.55),
                    isLive: false,
                    isInactive: false,
                    scale: 1.0,
                    interactive: true
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: pairedCamera == nil ? 168 : 148)
    }
}

struct CameraHardwareVisual: View {
    @Environment(\.colorScheme) private var colorScheme

    var style: CameraBodyStyle = .rangefinder
    var accentTint: Color = .komaActive
    var isLive: Bool = true
    var isInactive: Bool = false
    var scale: CGFloat = 0.92
    var showShadow: Bool = true
    var interactive = false
    var searching = false
    @AppStorage("cameraFinish") private var finish = "automatic"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            // Subtle studio backlight halo in Dark Mode so matte-black pentaprism bodies separate crisply
            if isDark && showShadow && (finish == "black" || (finish == "automatic" && style == .pentaprism)) {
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

            CameraSceneView(style: style, led: isLive || searching ? UIColor(accentTint) : .darkGray,
                            interactive: interactive, showShadow: showShadow, finish: finish, live: isLive,
                            pulse: searching && !reduceMotion, reduceMotion: reduceMotion)
                .id("\(style)-\(finish)")
                .frame(width: (showShadow ? 222 : 190) * scale, height: CameraBodyScene.viewportHeight(interactive: interactive) * scale)
                .opacity(isInactive ? 0.72 : 1)
                .saturation(isInactive ? 0.65 : 1)
                .animation(.easeInOut(duration: 0.25), value: isInactive)
        }
        .frame(width: 178 * scale, height: (style == .pentaprism ? 124 : 112) * scale)
    }
}

private struct CameraSceneView: UIViewRepresentable {
    let style: CameraBodyStyle
    let led: UIColor
    let interactive: Bool
    let showShadow: Bool
    let finish: String
    let live: Bool
    let pulse: Bool
    let reduceMotion: Bool

    func makeCoordinator() -> CameraBodyScene {
        CameraBodyScene(style: style, finish: finish, interactive: interactive, showShadow: showShadow)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.delegate = context.coordinator.shadow
        view.scene = context.coordinator.scene
        view.isUserInteractionEnabled = interactive
        if interactive {
            let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(CameraBodyScene.rotate(_:)))
            view.addGestureRecognizer(pan)
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(CameraBodyScene.resetAngle))
            tap.numberOfTapsRequired = 2
            view.addGestureRecognizer(tap)
        }
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let model = context.coordinator
        model.indicator.emission.contents = led.resolvedColor(with: view.traitCollection)
        if pulse && !model.lamp.hasActions {
            model.lamp.runAction(.repeatForever(.sequence([
                .fadeOpacity(to: 0.15, duration: 0.85), .fadeIn(duration: 0.85)
            ])))
        } else if !pulse && model.lamp.hasActions {
            model.lamp.removeAllActions()
            model.lamp.opacity = 1
        }
        if interactive && live && model.wasLive == false && !reduceMotion {
            let turn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.45, usesShortestUnitArc: true)
            turn.timingMode = .easeInEaseOut
            model.body.removeAllActions()
            model.body.runAction(turn)
        }
        model.wasLive = live
    }
}

extension CameraBodyScene {
    @objc func resetAngle() {
        // The showcase pitch and the user's horizontal rotation live on separate nodes.
        for node in [tilt, body] {
            node.removeAllActions()
            if UIAccessibility.isReduceMotionEnabled {
                node.eulerAngles = SCNVector3(0, 0, 0)
            } else {
                let action = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.42, usesShortestUnitArc: true)
                action.timingMode = .easeInEaseOut
                node.runAction(action)
            }
        }
    }

    @objc func rotate(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            tilt.removeAllActions()
            body.removeAllActions()
            feedback.prepare()
        }
        let delta = pan.translation(in: pan.view)
        let sensitivity: Float = 0.018
        let yaw = body.eulerAngles.y
        let pitch = tilt.eulerAngles.x
        let nextYaw = yaw + Float(delta.x) * sensitivity
        let nextPitch = min(.pi / 2, max(-.pi / 2, pitch + Float(delta.y) * sensitivity))
        body.eulerAngles.y = nextYaw
        tilt.eulerAngles.x = nextPitch
        pan.setTranslation(.zero, in: pan.view)

        let step = Float.pi / 6
        if (yaw / step).rounded() != (nextYaw / step).rounded()
            || (pitch / step).rounded() != (nextPitch / step).rounded() {
            feedback.selectionChanged()
        }
    }
}
