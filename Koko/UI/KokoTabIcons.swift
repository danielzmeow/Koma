//
//  KokoTabIcons.swift
//  Koko
//
//  Custom hand-drawn 24×24 vector Tab Bar icons (Proposal B · Optical Minimal),
//  rendered as crisp template UIImages with matched Outline (unselected) and
//  Fill (selected) pairs for iOS's native Liquid Glass UITabBarController.
//

import UIKit

enum KokoTabIcons {
    private static let canvasSize = CGSize(width: 30, height: 30)
    private static let designGrid: CGFloat = 24.0
    private static let strokeWidth: CGFloat = 1.8

    // MARK: - Public Template Images

    static let cameraOutline: UIImage = render { ctx in
        configureStroke(ctx)

        // Taller rounded squircle camera frame balanced optically with Activity & Settings
        let frame = UIBezierPath(roundedRect: CGRect(x: 2.2, y: 3.9, width: 19.6, height: 16.2), cornerRadius: 4.8)
        ctx.addPath(frame.cgPath)
        ctx.strokePath()

        // Centered optical lens ring
        let lens = UIBezierPath(ovalIn: CGRect(x: 12 - 3.85, y: 12 - 3.85, width: 7.7, height: 7.7))
        ctx.addPath(lens.cgPath)
        ctx.strokePath()

        // Subtle viewfinder / flash dot
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fillEllipse(in: CGRect(x: 17.7 - 0.9, y: 7.7 - 0.9, width: 1.8, height: 1.8))
    }

    static let cameraFill: UIImage = render { ctx in
        ctx.setFillColor(UIColor.black.cgColor)

        // Outer solid body with even-odd negative-space cutouts for lens ring & flash dot
        let combined = UIBezierPath(roundedRect: CGRect(x: 2.0, y: 3.7, width: 20.0, height: 16.6), cornerRadius: 5.0)
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 4.3, y: 12 - 4.3, width: 8.6, height: 8.6)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 2.15, y: 12 - 2.15, width: 4.3, height: 4.3)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 17.7 - 1.05, y: 7.7 - 1.05, width: 2.1, height: 2.1)))

        ctx.addPath(combined.cgPath)
        ctx.fillPath(using: .evenOdd)
    }

    /// Activity card with 3 lines strictly centered vertically around y = 12.0
    /// (outer rect y: 3.5...20.5 → center 12.0; lines at 8.4, 12.0, 15.6).
    static let activityOutline: UIImage = render { ctx in
        configureStroke(ctx)

        let card = UIBezierPath(roundedRect: CGRect(x: 4, y: 3.5, width: 16, height: 17), cornerRadius: 4.2)
        ctx.addPath(card.cgPath)
        ctx.strokePath()

        let lines: [(CGFloat, CGFloat, CGFloat)] = [
            (8.3, 15.7, 8.4),
            (8.3, 15.7, 12.0),
            (8.3, 12.7, 15.6),
        ]
        for (x1, x2, y) in lines {
            ctx.move(to: CGPoint(x: x1, y: y))
            ctx.addLine(to: CGPoint(x: x2, y: y))
        }
        ctx.strokePath()
    }

    static let activityFill: UIImage = render { ctx in
        ctx.setFillColor(UIColor.black.cgColor)

        let combined = UIBezierPath(roundedRect: CGRect(x: 3.8, y: 3.3, width: 16.4, height: 17.4), cornerRadius: 4.4)
        let lineH: CGFloat = 1.9
        let halfH = lineH / 2
        let cutouts: [(CGFloat, CGFloat, CGFloat)] = [
            (7.5, 9.0, 8.4),
            (7.5, 9.0, 12.0),
            (7.5, 5.8, 15.6),
        ]
        for (x, w, centerY) in cutouts {
            let pill = UIBezierPath(
                roundedRect: CGRect(x: x, y: centerY - halfH, width: w, height: lineH),
                cornerRadius: halfH
            )
            combined.append(pill)
        }

        ctx.addPath(combined.cgPath)
        ctx.fillPath(using: .evenOdd)
    }

    static let settingsOutline: UIImage = render { ctx in
        configureStroke(ctx)

        let topY: CGFloat = 7.8
        ctx.move(to: CGPoint(x: 3.4, y: topY))
        ctx.addLine(to: CGPoint(x: 8.35, y: topY))
        ctx.move(to: CGPoint(x: 14.05, y: topY))
        ctx.addLine(to: CGPoint(x: 20.6, y: topY))

        let botY: CGFloat = 16.2
        ctx.move(to: CGPoint(x: 3.4, y: botY))
        ctx.addLine(to: CGPoint(x: 11.95, y: botY))
        ctx.move(to: CGPoint(x: 17.65, y: botY))
        ctx.addLine(to: CGPoint(x: 20.6, y: botY))
        ctx.strokePath()

        let topThumb = UIBezierPath(ovalIn: CGRect(x: 11.2 - 2.85, y: topY - 2.85, width: 5.7, height: 5.7))
        let botThumb = UIBezierPath(ovalIn: CGRect(x: 14.8 - 2.85, y: botY - 2.85, width: 5.7, height: 5.7))
        ctx.addPath(topThumb.cgPath)
        ctx.addPath(botThumb.cgPath)
        ctx.strokePath()
    }

    static let settingsFill: UIImage = render { ctx in
        let topY: CGFloat = 7.8
        let botY: CGFloat = 16.2
        let trackH: CGFloat = 2.4

        // Full muted background tracks
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.32).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: topY - trackH / 2, width: 18.0, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: botY - trackH / 2, width: 18.0, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.fillPath()

        // Solid active track segments + bold solid thumbs
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: topY - trackH / 2, width: 8.2, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: botY - trackH / 2, width: 11.8, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.fillPath()

        let thumbR: CGFloat = 3.55
        ctx.fillEllipse(in: CGRect(x: 11.2 - thumbR, y: topY - thumbR, width: thumbR * 2, height: thumbR * 2))
        ctx.fillEllipse(in: CGRect(x: 14.8 - thumbR, y: botY - thumbR, width: thumbR * 2, height: thumbR * 2))
    }

    // MARK: - CoreGraphics Renderer

    private static func configureStroke(_ ctx: CGContext) {
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
    }

    private static func render(_ draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let image = renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            let scaleX = canvasSize.width / designGrid
            let scaleY = canvasSize.height / designGrid
            ctx.scaleBy(x: scaleX, y: scaleY)
            draw(ctx)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
