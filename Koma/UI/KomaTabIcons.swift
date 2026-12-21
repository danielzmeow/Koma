//
//  KomaTabIcons.swift
//  Koma
//
//  Custom hand-drawn 24×24 vector Tab Bar icons (Optical Minimal), rendered as
//  crisp template UIImages with matched Outline & Fill pairs for iOS's native
//  UITabBarController: Camera, Transfer, Studio, Settings.
//

import UIKit

enum KomaTabIcons {
    private static let canvasSize = CGSize(width: 30, height: 30)
    private static let designGrid: CGFloat = 24.0
    private static let strokeWidth: CGFloat = 1.8

    // MARK: - 1. Camera

    static let cameraOutline: UIImage = render { ctx in
        configureStroke(ctx)
        let frame = UIBezierPath(roundedRect: CGRect(x: 2.2, y: 3.9, width: 19.6, height: 16.2), cornerRadius: 4.8)
        ctx.addPath(frame.cgPath)
        ctx.strokePath()

        let lens = UIBezierPath(ovalIn: CGRect(x: 12 - 3.85, y: 12 - 3.85, width: 7.7, height: 7.7))
        ctx.addPath(lens.cgPath)
        ctx.strokePath()

        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fillEllipse(in: CGRect(x: 17.7 - 0.9, y: 7.7 - 0.9, width: 1.8, height: 1.8))
    }

    static let cameraFill: UIImage = render { ctx in
        ctx.setFillColor(UIColor.black.cgColor)
        let combined = UIBezierPath(roundedRect: CGRect(x: 2.0, y: 3.7, width: 20.0, height: 16.6), cornerRadius: 5.0)
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 4.3, y: 12 - 4.3, width: 8.6, height: 8.6)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 12 - 2.15, y: 12 - 2.15, width: 4.3, height: 4.3)))
        combined.append(UIBezierPath(ovalIn: CGRect(x: 17.7 - 1.05, y: 7.7 - 1.05, width: 2.1, height: 2.1)))
        ctx.addPath(combined.cgPath)
        ctx.fillPath(using: .evenOdd)
    }

    // MARK: - 2. Transfer (Photo frame with crisp downward arrow)

    static let transferOutline: UIImage = render { ctx in
        configureStroke(ctx)
        let frame = UIBezierPath(roundedRect: CGRect(x: 3.0, y: 3.9, width: 18.0, height: 16.2), cornerRadius: 4.6)
        ctx.addPath(frame.cgPath)
        ctx.strokePath()

        // Centered downward arrow
        ctx.move(to: CGPoint(x: 12.0, y: 8.0))
        ctx.addLine(to: CGPoint(x: 12.0, y: 15.6))
        ctx.move(to: CGPoint(x: 8.8, y: 12.6))
        ctx.addLine(to: CGPoint(x: 12.0, y: 15.8))
        ctx.addLine(to: CGPoint(x: 15.2, y: 12.6))
        ctx.strokePath()
    }

    static let transferFill: UIImage = render { ctx in
        // Solid outer rounded squircle matching cameraFill optical weight
        ctx.setFillColor(UIColor.black.cgColor)
        let outer = UIBezierPath(roundedRect: CGRect(x: 2.8, y: 3.7, width: 18.4, height: 16.6), cornerRadius: 4.8)
        ctx.addPath(outer.cgPath)
        ctx.fillPath()

        // Punch out the exact same downward arrow cleanly with .clear blend mode
        // (avoids evenOdd self-intersection artifacts where shaft meets chevron).
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setLineWidth(2.05)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: CGPoint(x: 12.0, y: 7.9))
        ctx.addLine(to: CGPoint(x: 12.0, y: 15.7))
        ctx.move(to: CGPoint(x: 8.7, y: 12.6))
        ctx.addLine(to: CGPoint(x: 12.0, y: 15.9))
        ctx.addLine(to: CGPoint(x: 15.3, y: 12.6))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - 3. Studio (35mm Koma film strip)

    static let studioOutline: UIImage = render { ctx in
        configureStroke(ctx)
        let strip = UIBezierPath(roundedRect: CGRect(x: 3.0, y: 4.1, width: 18.0, height: 15.8), cornerRadius: 4.2)
        ctx.addPath(strip.cgPath)
        ctx.strokePath()

        // Sprocket rail lines
        ctx.move(to: CGPoint(x: 7.4, y: 4.2))
        ctx.addLine(to: CGPoint(x: 7.4, y: 19.8))
        ctx.move(to: CGPoint(x: 16.6, y: 4.2))
        ctx.addLine(to: CGPoint(x: 16.6, y: 19.8))
        ctx.strokePath()

        // Center frame divider
        ctx.move(to: CGPoint(x: 7.4, y: 12.0))
        ctx.addLine(to: CGPoint(x: 16.6, y: 12.0))
        ctx.strokePath()
    }

    static let studioFill: UIImage = render { ctx in
        ctx.setFillColor(UIColor.black.cgColor)
        let outer = UIBezierPath(roundedRect: CGRect(x: 2.8, y: 3.9, width: 18.4, height: 16.2), cornerRadius: 4.4)
        ctx.addPath(outer.cgPath)
        ctx.fillPath()

        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.setFillColor(UIColor.black.cgColor)

        // Clean symmetric sprocket holes
        for y in [6.4, 11.0, 15.6] {
            let leftHole = UIBezierPath(roundedRect: CGRect(x: 4.5, y: y, width: 1.9, height: 1.9), cornerRadius: 0.55)
            let rightHole = UIBezierPath(roundedRect: CGRect(x: 17.6, y: y, width: 1.9, height: 1.9), cornerRadius: 0.55)
            ctx.addPath(leftHole.cgPath)
            ctx.addPath(rightHole.cgPath)
        }
        // Two exposed film frames down the center
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 8.3, y: 6.0, width: 7.4, height: 4.9), cornerRadius: 1.0).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 8.3, y: 13.1, width: 7.4, height: 4.9), cornerRadius: 1.0).cgPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: - 4. Settings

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

        ctx.setFillColor(UIColor.black.withAlphaComponent(0.32).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: topY - trackH / 2, width: 18.0, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: 3.0, y: botY - trackH / 2, width: 18.0, height: trackH), cornerRadius: trackH / 2).cgPath)
        ctx.fillPath()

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
            ctx.scaleBy(x: canvasSize.width / designGrid, y: canvasSize.height / designGrid)
            draw(ctx)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
