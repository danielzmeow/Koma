import SceneKit
import UIKit

/// Dimensions follow the original 168-point front elevations. +Z faces the viewer.
final class CameraBodyScene: NSObject {
    let scene = SCNScene()
    private(set) var shadow: CameraGroundShadow?
    let tilt = SCNNode()
    let body = SCNNode()
    let indicator = SCNMaterial()
    private let pro: Bool
    private let darkTrim: Bool
    private(set) var lamp = SCNNode()
    var wasLive: Bool?
    let feedback = UISelectionFeedbackGenerator()

    private let silver = finish(0xced1d7, shine: 0.55)
    private let steel = finish(0x858993, shine: 0.45)
    private let graphite = finish(0x383a41, shine: 0.26)
    private let leather = finish(0x23242a, shine: 0.08)
    private let rubber = finish(0x16171b, shine: 0.09)
    private let black = finish(0x08090c, shine: 0.04)
    private let red = finish(0xca2931, shine: 0.22)
    private let glass = finish(0x173550, shine: 0.35)

    // Leave room for the long edge of the body when viewed from above at a side angle.
    static func viewportHeight(interactive: Bool) -> CGFloat { interactive ? 268 : 160 }

    init(style: CameraBodyStyle, finish: String, interactive: Bool, showShadow: Bool) {
        darkTrim = finish == "automatic" ? style == .pentaprism : finish == "black"
        pro = style == .pentaprism
        super.init()
        tilt.eulerAngles.x = 0.13
        body.eulerAngles.y = 0.32
        tilt.addChildNode(body)
        scene.rootNode.addChildNode(tilt)
        chassis()
        controls()
        lens()
        back()
        if showShadow { shadow = CameraGroundShadow(body: body, root: scene.rootNode) }

        let eye = SCNNode()
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = Self.viewportHeight(interactive: interactive) / 2
        camera.zFar = 600
        eye.camera = camera
        eye.position = SCNVector3(0, pro ? 5 : 1, 300)
        scene.rootNode.addChildNode(eye)
        light(.ambient, 560, 0, 0)
        light(.directional, 650, -0.65, -0.55)
        light(.directional, 850, -0.45, 2.1)
    }

    private func light(_ type: SCNLight.LightType, _ intensity: CGFloat, _ pitch: Float, _ yaw: Float) {
        let node = SCNNode()
        let light = SCNLight()
        light.type = type
        light.intensity = intensity
        node.light = light
        node.eulerAngles = SCNVector3(pitch, yaw, 0)
        scene.rootNode.addChildNode(node)
    }

    private static func finish(_ rgb: Int, shine: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = UIColor(red: CGFloat(rgb >> 16) / 255,
                                           green: CGFloat((rgb >> 8) & 255) / 255,
                                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        material.specular.contents = UIColor(white: shine, alpha: 1)
        material.shininess = 0.35
        return material
    }

    @discardableResult
    private func add(_ shape: SCNGeometry, _ material: SCNMaterial,
                     _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNNode {
        shape.firstMaterial = material
        let node = SCNNode(geometry: shape)
        node.position = SCNVector3(x, y, z)
        body.addChildNode(node)
        return node
    }

    @discardableResult
    private func box(_ material: SCNMaterial, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat,
                     _ width: CGFloat, _ height: CGFloat, _ depth: CGFloat, _ radius: CGFloat) -> SCNNode {
        let shape = SCNBox(width: width, height: height, length: depth, chamferRadius: radius)
        shape.chamferSegmentCount = 4
        return add(shape, material, x, y, z)
    }

    @discardableResult
    private func drum(_ material: SCNMaterial, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat,
                      _ radius: CGFloat, _ depth: CGFloat, vertical: Bool = false) -> SCNNode {
        let shape = SCNCylinder(radius: radius, height: depth)
        shape.radialSegmentCount = radius > 15 ? 80 : 32
        let node = add(shape, material, x, y, z)
        if !vertical { node.eulerAngles.x = .pi / 2 }
        return node
    }

    private func chassis() {
        let trim = darkTrim ? graphite : silver
        box(leather, 0, -10, 0, 168, 72, 38, 4)
        box(leather, 0, -11, 0, 166, 74, 37, 2)
        box(trim, 0, pro ? 32 : 34.5, 0, 168.4, pro ? 20 : 25, 39, 4)
        box(rubber, 0, 22, 0, 167, 1.4, 38.5, 0.6)
        box(darkTrim ? rubber : silver, 0, pro ? -47 : -44.25, 0, 167, 5.5, 39, 2)
        box(rubber, -66, pro ? -5 : -10, 20, pro ? 30 : 24, pro ? 76 : 61,
            pro ? 31 : 16, pro ? 9 : 6)
        for side: CGFloat in [-1, 1] {
            box(darkTrim ? steel : silver, side * 85, 15, 0, 8, 11, 7, 3)
            drum(black, side * 86, 15, 0, 2, 7.2)
        }
        let ledX: CGFloat = pro ? -43 : -55
        drum(black, ledX, 32, 20, 3.8, 2)
        indicator.diffuse.contents = UIColor.black
        lamp = drum(indicator, ledX, 32, 21, 2.75, 1)
        drum(steel, pro ? 54 : -32, -22, 20, 3, 3)
        if pro {
            box(graphite, -66, 20, 35, 16, 5, 3, 1.4)
            for x in stride(from: -72, through: -60, by: 2) {
                box(black, CGFloat(x), 20, 36.5, 0.8, 4, 0.6, 0)
            }
        } else {
            box(black, 62, 34, 20, 21, 13, 3, 1.4)
            box(glass, 62, 34, 21.5, 16, 9, 1, 0.5)
            box(steel, 58, 36, 22.1, 5, 1, 0.3, 0.1)
        }
    }

    private func controls() {
        if pro {
            let path = UIBezierPath()
            path.move(to: CGPoint(x: -34, y: 38))
            path.addLine(to: CGPoint(x: -19, y: 61))
            path.addLine(to: CGPoint(x: 19, y: 61))
            path.addLine(to: CGPoint(x: 34, y: 38))
            path.close()
            let hood = SCNShape(path: path, extrusionDepth: 45)
            hood.chamferRadius = 1.5
            add(hood, darkTrim ? graphite : silver, 6, 0, 2)
            box(rubber, 6, 48, 25, 16, 2, 1, 0.4)
            dial(51, 42, 9)
            dial(71, 42, 6)
        } else {
            dial(-71, 47, 6.5)
            dial(-32, 47, 9.5)
            dial(61, 47, 10)
        }
        let shutter: CGFloat = pro ? -65 : -52
        let top: CGFloat = pro ? 42 : 47
        drum(steel, shutter, top + 1, 9, 7, 4, vertical: true)
        drum(pro ? rubber : red, shutter, top + 4, 9, 5, 3, vertical: true)
        let shoe: CGFloat = pro ? 61 : 47
        box(black, 6, shoe + 1, 0, 26, 3, 19, 1)
        for x: CGFloat in [-5, 17] {
            box(darkTrim ? steel : silver, x, shoe + 3, 0, 4, 2, 19, 0.8)
        }
    }

    private func dial(_ x: CGFloat, _ base: CGFloat, _ radius: CGFloat) {
        drum(rubber, x, base + 3, 0, radius, 6, vertical: true)
        drum(darkTrim ? graphite : silver, x, base + 6, 0, radius, 1.5, vertical: true)
        for i in 0..<24 {
            let angle = CGFloat(i) * .pi / 12
            box(darkTrim ? graphite : steel, x + radius * sin(angle), base + 3,
                radius * cos(angle), 1, 4.5, 1, 0.3)
        }
    }

    private func lens() {
        let x: CGFloat = pro ? 6 : 10
        let y: CGFloat = pro ? -8 : -4
        let r: CGFloat = pro ? 39 : 37
        drum(black, x, y, 20, r + 1, 4)
        drum(silver, x, y, 23, r, 4)
        drum(red, x, y + r - 2, 25, 1.3, 1)
        drum(rubber, x, y, 34, r - 4, 19)
        drum(graphite, x, y, 30, r - 3.5, 1.5)
        for i in 0..<96 {
            let angle = CGFloat(i) * .pi / 48
            box(leather, x + (r - 4) * sin(angle), y + (r - 4) * cos(angle),
                37, 1.2, 1.2, 9, 0.3).eulerAngles.z = -Float(angle)
        }
        drum(graphite, x, y, 44, r - 4, 2)
        drum(black, x, y, 46, r - 5, 3)
        drum(graphite, x, y, 48, 27, 2)
        drum(rubber, x, y, 49, 25, 2)
        drum(black, x, y, 50, 23, 2)
        add(SCNSphere(radius: 19), glass, x, y, 51).scale.z = 0.17
        drum(Self.finish(0x0c1827, shine: 0.14), x, y, 54, 15, 1)
        drum(black, x, y, 55, 7.5, 1)
        box(silver, x - 8, y + 8, 55, 9, 3.5, 2, 1).eulerAngles.z = 0.66
        drum(Self.finish(0x48b1c8, shine: 0.3), x + 7, y - 8, 55, 1.5, 1)
    }

    private func back() {
        box(black, 15, -10, -20, 109, 65, 6, 3)
        box(Self.finish(0x19212d, shine: 0.5), 15, -10, -23, 101, 57, 1, 0.5)
        let x: CGFloat = pro ? 6 : 60
        box(rubber, x, 36, -21, 33, 20, 10, 4)
        box(glass, x, 36, -26, 21, 13, 2, 1)
        drum(graphite, -59, -12, -20, 13, 4)
        drum(black, -59, -12, -22, 7, 2)
        for x: CGFloat in [-70, -49] {
            drum(rubber, x, 12, -20, 5, 3)
        }
    }
}
