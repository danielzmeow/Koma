import SceneKit
import UIKit

/// Soft ground contact for the orthographic camera. Only the silhouette changes
/// during a drag, so the mesh samples and blended patches are built just once.
nonisolated final class CameraGroundShadow: NSObject, SCNSceneRendererDelegate {
    private let body: SCNNode
    private let samples: [SIMD4<Float>]
    private let patches: [SCNNode]
    private var previous: simd_float4x4?
    private var heights: [Float]
    private static let spacing: Float = 6
    private static let center = 15

    @MainActor
    init(body: SCNNode, root: SCNNode) {
        self.body = body
        samples = body.childNodes.flatMap { Self.surfacePoints($0, relativeTo: body) }
        let plane = SCNPlane(width: 42, height: 30)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = Self.falloff
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        plane.firstMaterial = material
        patches = (-Self.center...Self.center).map { index in
            let patch = SCNNode(geometry: plane)
            patch.position = SCNVector3(Float(index) * Self.spacing, 0, -150)
            patch.opacity = 0
            root.addChildNode(patch)
            return patch
        }
        heights = Array(repeating: 0, count: patches.count)
        super.init()
        update(body.simdWorldTransform)
    }

    func renderer(_ renderer: SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
        update(body.presentation.simdWorldTransform)
    }

    private func update(_ transform: simd_float4x4) {
        if let previous, simd_equal(previous, transform) { return }
        previous = transform
        for i in heights.indices { heights[i] = .infinity }
        var bottom = Float.infinity
        for sample in samples {
            let point = transform * sample
            bottom = min(bottom, point.y)
            let index = Int((point.x / Self.spacing).rounded()) + Self.center
            if heights.indices.contains(index) { heights[index] = min(heights[index], point.y) }
        }
        guard bottom.isFinite else { return }
        // Orthographic projection has no visible ground depth. Place the ground
        // just below the lowest point and soften the shadow under raised edges.
        for (i, patch) in patches.enumerated() {
            let height = heights[i] - bottom
            patch.position.y = bottom - 5
            patch.opacity = CGFloat(0.095 * exp(-height / 26))
        }
    }

    private static func surfacePoints(_ node: SCNNode, relativeTo body: SCNNode) -> [SIMD4<Float>] {
        guard let geometry = node.geometry else { return [] }
        let (lo, hi) = geometry.boundingBox
        let size = SIMD3<Float>(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z)
        // Ignore individual knurls, fasteners and reflections.
        guard size.max() >= 12 else { return [] }
        var result: [SIMD4<Float>] = []
        func sample(_ point: SIMD3<Float>) {
            result.append(SIMD4(node.simdConvertPosition(point, to: body), 1))
        }
        if let cylinder = geometry as? SCNCylinder {
            let radius = Float(cylinder.radius)
            for i in 0..<48 {
                let angle = Float(i) * .pi / 24
                for y in [lo.y, hi.y] { sample([radius * cos(angle), y, radius * sin(angle)]) }
            }
        } else {
            // Sample the twelve edges so long, flat faces cast a continuous shadow.
            let origin = SIMD3<Float>(lo.x, lo.y, lo.z)
            for axis in 0..<3 {
                let steps = max(1, Int(ceil(size[axis] / 3)))
                for corner in 0..<4 {
                    var point = origin
                    for bit in 0..<2 where corner & (1 << bit) != 0 {
                        let side = (axis + bit + 1) % 3
                        point[side] += size[side]
                    }
                    for step in 0...steps {
                        point[axis] = origin[axis] + size[axis] * Float(step) / Float(steps)
                        sample(point)
                    }
                }
            }
        }
        return result
    }

    @MainActor private static let falloff = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { renderer in
        let colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0.48).cgColor,
                      UIColor.black.withAlphaComponent(0).cgColor]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: colors as CFArray, locations: [0, 0.4, 1]) else { return }
        let center = CGPoint(x: 24, y: 24)
        renderer.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                              endCenter: center, endRadius: 24, options: [])
    }
}
