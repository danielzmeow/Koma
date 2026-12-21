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
    private static let canvasSize = CGSize(width: 26, height: 26)
    private static let designGrid: CGFloat = 24.0
    private static let strokeWidth: CGFloat = 1.85

    // MARK: - Public Template Images

    static let cameraOutline: UIImage = render { ctx in
        configureStroke(ctx)

        // Rounded squircle camera frame
        let frame = UIBezierPath(roundedRect: CGRect(x: 3, y: 5, width: 18, height: 14), cornerRadius: 4.5)
        ctx.addPath(frame.cgPath)
        ctx.strokePath()

        // Centered optical lens ring
        let lens = UIBezierPath(ovalIn: CGRect(x: 12 - 3.4, y: 12 - 3.4, width: 6.8, height: 6.8))
        ctx.addPath(lens.cgPath)
        ctx.strokePath()

        // Subtle viewfinder / flash dot
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fillEllipse(in: CGRect(x: 17.2 - 0.85, y: 8.5 - 0.85, width: 1.7, height: 1.7))
    }

    static let cameraFill: UIImage = render { ctx in
        ctx.setFillColor(UIColor.black.cgColor)

        // Outer solid body with even-odd negative-space cutouts for lens ring & flash dot
        let combined = UIBezierPath(roundedRect: CGRect(x: 2.8, y: 4.8, width: 18.4, height: 14.4), cornerRadius: 4.7)
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 3.85, y: 12 - 3.85, width: 7.7, height: 7.7)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 1.95, y: 12 - 1.95, width: 3.9, height: 3.9)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 17.2 - 1.0, y: 8.5 - 1.0, width: 2.0, height: 2.0)))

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

        // Top slider track (thumb centered at x = 11.2, r = 2.65)
        let topY: CGFloat = 8.2
        ctx.move(to: CGPoint(x: 3.8, y: topY))
        ctx.addLine(to: CGPoint(x: 8.55, y: topY))
        ctx.move(to: CGPoint(x: 13.85, y: topY))
        ctx.addLine(to: CGPoint(x: 20.2, y: topY))

        // Bottom slider track (thumb centered at x = 14.8, r = 2.65)
        let botY: CGFloat = 15.8
        ctx.move(to: CGPoint(x: 3.8, y: botY))
        ctx.addLine(to: CGPoint(x: 12.15, y: botY))
        ctx.move(to: CGPoint(x: 17.45, y: botY))
        ctx.addLine(to: CGPoint(x: 20.2, y: botY))
        ctx.strokePath()

        let topThumb = UIBezierPath(ovalIn: CGRect(x: 11.2 - 2.65, y: topY - 2.65, width: 5.3, height: 5.3))
        let botThumb = UIBezierPath(ovalIn: CGRect(x: 14.8 - 2.65, y: botY - 2.65, width: 5.3, height: 5.3))
        ctx.addPath(topThumb.cgPath)
        ctx.addPath(botThumb.cgPath)
        ctx.strokePath()
    }

    static let settingsFill: UIImage = render { ctx in
        let topY: CGFloat = 8.2
        let botY: CGFloat = 15.8
        let trackH: CGFloat = 2.3

        // Full muted background tracks
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.32).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.4, y: topY - trackH / 2, width: 17.2, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.4, y: botY - trackH / 2, width: 17.2, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.fillPath()

        // Solid active track segments + bold solid thumbs
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.4, y: topY - trackH / 2, width: 7.8, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.4, y: botY - trackH / 2, width: 11.4, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.fillPath()

        let thumbR: CGFloat = 3.35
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
