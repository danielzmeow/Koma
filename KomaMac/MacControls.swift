//
//  MacControls.swift
//  KomaMac
//
//  Archival Contact Sheet palette, i18n-safe New York + Menlo vintage
//  typography, shared macOS controls, contact-sheet frame cards, and
//  RAF filmstrip thumbnails used across KomaMac.
//

import AppKit
import FujiKit
import ImageIO
import SwiftUI

// MARK: - Unified Motion Curve

enum KomaMacMotion {
    static let tabSwitch: Animation = .easeInOut(duration: 0.18)
    static let panel: Animation = .snappy(duration: 0.24, extraBounce: 0)
    static let filter: Animation = .snappy(duration: 0.22, extraBounce: 0)
    static let micro: Animation = .easeOut(duration: 0.14)
}

// MARK: - Vintage Typography (New York + Menlo, i18n-safe)

enum KomaMacFont {
    /// New York serif for Latin/digits with automatic macOS system CJK serif fallback
    /// (Songti SC / Hiragino Mincho / AppleMyungjo).
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    /// Menlo monospaced for viewfinder telemetry, filenames, slot tags, and counts.
    /// Automatically cascades to PingFang / Hiragino on macOS for mixed CJK strings.
    static func mono(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Menlo-Bold" : "Menlo", size: size)
    }

    static let sectionTitle: Font = display(15.5, weight: .semibold)
    static let cardTitle: Font = display(17, weight: .semibold)
    static let kpiValue: Font = display(26, weight: .semibold)
    static let slotTitle: Font = display(13.5, weight: .semibold)
}

// MARK: - Archival Light-Table & Darkroom Palette

extension Color {
    /// Warm archival sidebar surface in Light mode; deep studio rail in Dark mode.
    static let komaMacSidebar = komaAdaptive(
        light: NSColor(srgbRed: 0.941, green: 0.933, blue: 0.910, alpha: 1),
        dark: NSColor(srgbRed: 0.086, green: 0.090, blue: 0.100, alpha: 1)
    )

    /// Warm archival light-table canvas in Light mode; calibrated darkroom charcoal in Dark mode.
    static let komaMacCanvas = komaAdaptive(
        light: NSColor(srgbRed: 0.961, green: 0.953, blue: 0.933, alpha: 1),
        dark: NSColor(srgbRed: 0.067, green: 0.071, blue: 0.078, alpha: 1)
    )

    /// Crisp warm-paper mat surface for cards, contact frames, and control panels.
    static let komaMacPaper = komaAdaptive(
        light: NSColor(srgbRed: 0.988, green: 0.984, blue: 0.973, alpha: 1),
        dark: NSColor(srgbRed: 0.110, green: 0.114, blue: 0.125, alpha: 1)
    )

    /// Subtle raised surface for bars and recessed telemetry wells.
    static let komaMacWell = komaAdaptive(
        light: NSColor(srgbRed: 0.078, green: 0.078, blue: 0.075, alpha: 0.045),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.055)
    )
}

// MARK: - Matte Ink Primary & Subtle Paper Button Styles

struct KomaMacInkButtonStyle: ButtonStyle {
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(Color.komaPrimaryButtonFg)
            .padding(.horizontal, compact ? 10 : 13)
            .frame(minHeight: compact ? 28 : 32)
            .background(
                Color.komaPrimaryButtonBg.opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.35),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct KomaMacSubtleButtonStyle: ButtonStyle {
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(Color.primary.opacity(isEnabled ? 1.0 : 0.45))
            .padding(.horizontal, compact ? 10 : 12)
            .frame(minHeight: compact ? 28 : 32)
            .background(
                Color.komaMacPaper.opacity(configuration.isPressed ? 0.72 : 1.0),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.komaHairline, lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Optical Minimal Sidebar Vector Icons (matching iOS KomaTabIcons)

enum KomaMacIconKind {
    case transfer
    case recipes
    case rawLab
    case filmStats
    case usbCamera
    case sdCard
    case photosLibrary
}

struct KomaMacIcon: View {
    let kind: KomaMacIconKind
    var isSelected: Bool = false
    var size: CGFloat = 17

    var body: some View {
        Image(nsImage: KomaMacIconRenderer.image(for: kind, filled: isSelected))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

@MainActor
private enum KomaMacIconRenderer {
    private static let designGrid: CGFloat = 24.0
    private static let strokeWidth: CGFloat = 1.85
    private static var cache: [String: NSImage] = [:]

    static func image(for kind: KomaMacIconKind, filled: Bool) -> NSImage {
        let key = "\(kind)-\(filled)"
        if let existing = cache[key] { return existing }
        let rendered = render { ctx in
            switch kind {
            case .transfer:
                drawTransfer(ctx, filled: filled)
            case .recipes:
                drawRecipes(ctx, filled: filled)
            case .rawLab:
                drawRawLab(ctx, filled: filled)
            case .filmStats:
                drawFilmStats(ctx, filled: filled)
            case .usbCamera:
                drawCamera(ctx, filled: filled)
            case .sdCard:
                drawSDCard(ctx)
            case .photosLibrary:
                drawPhotosLibrary(ctx)
            }
        }
        cache[key] = rendered
        return rendered
    }

    private static func configureStroke(_ ctx: CGContext) {
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
    }

    /// 1. Transfer: Circle + downward arrow (exact port of iOS KomaTabIcons.transfer)
    private static func drawTransfer(_ ctx: CGContext, filled: Bool) {
        if filled {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: 2.5, y: 2.5, width: 19.0, height: 19.0))
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(2.1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: 12.0, y: 7.6))
            ctx.addLine(to: CGPoint(x: 12.0, y: 16.0))
            ctx.move(to: CGPoint(x: 8.5, y: 12.7))
            ctx.addLine(to: CGPoint(x: 12.0, y: 16.2))
            ctx.addLine(to: CGPoint(x: 15.5, y: 12.7))
            ctx.strokePath()
            ctx.restoreGState()
        } else {
            configureStroke(ctx)
            ctx.strokeEllipse(in: CGRect(x: 2.7, y: 2.7, width: 18.6, height: 18.6))
            ctx.move(to: CGPoint(x: 12.0, y: 7.7))
            ctx.addLine(to: CGPoint(x: 12.0, y: 15.9))
            ctx.move(to: CGPoint(x: 8.6, y: 12.7))
            ctx.addLine(to: CGPoint(x: 12.0, y: 16.1))
            ctx.addLine(to: CGPoint(x: 15.4, y: 12.7))
            ctx.strokePath()
        }
    }

    /// 2. Recipes: 35mm Koma film strip (exact port of iOS KomaTabIcons.studio)
    private static func drawRecipes(_ ctx: CGContext, filled: Bool) {
        if filled {
            ctx.setFillColor(NSColor.black.cgColor)
            let outer = CGPath(roundedRect: CGRect(x: 2.8, y: 3.9, width: 18.4, height: 16.2), cornerWidth: 4.4, cornerHeight: 4.4, transform: nil)
            ctx.addPath(outer)
            ctx.fillPath()
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.setFillColor(NSColor.black.cgColor)
            for y in [6.4, 11.0, 15.6] {
                ctx.addPath(CGPath(roundedRect: CGRect(x: 4.5, y: y, width: 1.9, height: 1.9), cornerWidth: 0.55, cornerHeight: 0.55, transform: nil))
                ctx.addPath(CGPath(roundedRect: CGRect(x: 17.6, y: y, width: 1.9, height: 1.9), cornerWidth: 0.55, cornerHeight: 0.55, transform: nil))
            }
            ctx.addPath(CGPath(roundedRect: CGRect(x: 8.3, y: 6.0, width: 7.4, height: 4.9), cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 8.3, y: 13.1, width: 7.4, height: 4.9), cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
        } else {
            configureStroke(ctx)
            let strip = CGPath(roundedRect: CGRect(x: 3.0, y: 4.1, width: 18.0, height: 15.8), cornerWidth: 4.2, cornerHeight: 4.2, transform: nil)
            ctx.addPath(strip)
            ctx.strokePath()
            ctx.move(to: CGPoint(x: 7.4, y: 4.2))
            ctx.addLine(to: CGPoint(x: 7.4, y: 19.8))
            ctx.move(to: CGPoint(x: 16.6, y: 4.2))
            ctx.addLine(to: CGPoint(x: 16.6, y: 19.8))
            ctx.move(to: CGPoint(x: 7.4, y: 12.0))
            ctx.addLine(to: CGPoint(x: 16.6, y: 12.0))
            ctx.strokePath()
        }
    }

    /// 3. RAW Lab: Optical lens ring with concentric shutter pupil
    private static func drawRawLab(_ ctx: CGContext, filled: Bool) {
        if filled {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: 2.5, y: 2.5, width: 19.0, height: 19.0))
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.9)
            ctx.strokeEllipse(in: CGRect(x: 7.2, y: 7.2, width: 9.6, height: 9.6))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: 10.6, y: 10.6, width: 2.8, height: 2.8))
            ctx.restoreGState()
        } else {
            configureStroke(ctx)
            ctx.strokeEllipse(in: CGRect(x: 2.7, y: 2.7, width: 18.6, height: 18.6))
            ctx.strokeEllipse(in: CGRect(x: 7.6, y: 7.6, width: 8.8, height: 8.8))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: 10.8, y: 10.8, width: 2.4, height: 2.4))
        }
    }

    /// 4. Film Stats: 3-bar film density meter
    private static func drawFilmStats(_ ctx: CGContext, filled: Bool) {
        let bars = [
            CGRect(x: 3.4, y: 12.2, width: 4.2, height: 7.8),
            CGRect(x: 9.9, y: 4.2, width: 4.2, height: 15.8),
            CGRect(x: 16.4, y: 8.4, width: 4.2, height: 11.6),
        ]
        if filled {
            ctx.setFillColor(NSColor.black.cgColor)
            for rect in bars {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1.4, cornerHeight: 1.4, transform: nil))
            }
            ctx.fillPath()
        } else {
            configureStroke(ctx)
            for rect in bars {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            }
            ctx.strokePath()
        }
    }

    /// 5. USB-C Camera: Exact port of iOS KomaTabIcons.camera
    private static func drawCamera(_ ctx: CGContext, filled: Bool) {
        if filled {
            ctx.setFillColor(NSColor.black.cgColor)
            let path = CGMutablePath()
            path.addRoundedRect(in: CGRect(x: 2.0, y: 3.7, width: 20.0, height: 16.6), cornerWidth: 5.0, cornerHeight: 5.0)
            path.addEllipse(in: CGRect(x: 12 - 4.3, y: 12 - 4.3, width: 8.6, height: 8.6))
            path.addEllipse(in: CGRect(x: 12 - 2.15, y: 12 - 2.15, width: 4.3, height: 4.3))
            path.addEllipse(in: CGRect(x: 17.7 - 1.05, y: 7.7 - 1.05, width: 2.1, height: 2.1))
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            configureStroke(ctx)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 2.2, y: 3.9, width: 19.6, height: 16.2), cornerWidth: 4.8, cornerHeight: 4.8, transform: nil))
            ctx.strokePath()
            ctx.strokeEllipse(in: CGRect(x: 12 - 3.85, y: 12 - 3.85, width: 7.7, height: 7.7))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: 17.7 - 0.9, y: 7.7 - 0.9, width: 1.8, height: 1.8))
        }
    }

    /// 6. SD Card / Folder: Beveled SD card silhouette
    private static func drawSDCard(_ ctx: CGContext) {
        configureStroke(ctx)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 6.2, y: 3.2))
        p.addLine(to: CGPoint(x: 14.5, y: 3.2))
        p.addLine(to: CGPoint(x: 18.8, y: 7.5))
        p.addLine(to: CGPoint(x: 18.8, y: 19.0))
        p.addQuadCurve(to: CGPoint(x: 17.0, y: 20.8), control: CGPoint(x: 18.8, y: 20.8))
        p.addLine(to: CGPoint(x: 7.0, y: 20.8))
        p.addQuadCurve(to: CGPoint(x: 5.2, y: 19.0), control: CGPoint(x: 5.2, y: 20.8))
        p.addLine(to: CGPoint(x: 5.2, y: 5.0))
        p.addQuadCurve(to: CGPoint(x: 6.2, y: 3.2), control: CGPoint(x: 5.2, y: 3.2))
        ctx.addPath(p)
        ctx.strokePath()

        for x in [8.8, 11.6, 14.4] {
            ctx.move(to: CGPoint(x: x, y: 6.5))
            ctx.addLine(to: CGPoint(x: x, y: 9.6))
        }
        ctx.strokePath()
    }

    /// 7. Photos Library: Rounded contact frame with horizon
    private static func drawPhotosLibrary(_ ctx: CGContext) {
        configureStroke(ctx)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 3.0, y: 4.0, width: 18.0, height: 16.0), cornerWidth: 4.0, cornerHeight: 4.0, transform: nil))
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 4.0, y: 16.2))
        ctx.addLine(to: CGPoint(x: 9.2, y: 11.4))
        ctx.addLine(to: CGPoint(x: 13.6, y: 15.2))
        ctx.addLine(to: CGPoint(x: 16.4, y: 12.6))
        ctx.addLine(to: CGPoint(x: 20.0, y: 16.0))
        ctx.strokePath()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillEllipse(in: CGRect(x: 14.6, y: 7.2, width: 2.3, height: 2.3))
    }

    private static func render(_ draw: @escaping (CGContext) -> Void) -> NSImage {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / designGrid, y: rect.height / designGrid)
            draw(ctx)
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct KomaMacPaperCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 10
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(Color.komaMacPaper, in: shape)
            .overlay {
                shape.strokeBorder(Color.komaHairline, lineWidth: 1)
            }
    }
}

extension View {
    func komaMacPaperCard(cornerRadius: CGFloat = 10, padding: CGFloat = 14) -> some View {
        modifier(KomaMacPaperCardModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

// MARK: - Filter Chips, Status LED & Section Header

struct MacEmulsionFilterChip: View {
    let title: String
    var stripeColor: Color? = nil
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let stripeColor {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(stripeColor)
                        .frame(width: 3, height: 11)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.komaPrimaryButtonFg : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 27)
            .background(backgroundStyle, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: isFocused ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .animation(.snappy(duration: 0.18), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var backgroundStyle: Color {
        if isSelected { return Color.komaPrimaryButtonBg }
        if isHovered { return Color.komaSubtleFill.opacity(1.6) }
        return Color.komaMacPaper
    }

    private var borderColor: Color {
        if isFocused { return Color.accentColor }
        if isSelected { return Color.clear }
        return isHovered ? Color.primary.opacity(0.22) : Color.komaHairline
    }
}

enum MacModeTagTone {
    case neutral
    case studio
    case reader
    case ink
}

struct MacModeTag: View {
    let text: String
    var tone: MacModeTagTone = .neutral

    var body: some View {
        Text(text)
            .font(KomaMacFont.mono(9.5, bold: true))
            .tracking(0.4)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .lineLimit(1)
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return .secondary
        case .studio: return Color.komaActive
        case .reader: return Color.komaWaiting
        case .ink: return Color.komaPrimaryButtonFg
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return Color.komaMacWell
        case .studio: return Color.komaActive.opacity(0.12)
        case .reader: return Color.komaWaiting.opacity(0.13)
        case .ink: return Color.komaPrimaryButtonBg
        }
    }
}

struct MacSectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: LocalizedStringKey,
        subtitle: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(KomaMacFont.sectionTitle)
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(KomaMacFont.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension MacSectionHeader where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Contact Sheet Frame Card (Option A)

struct MacContactSheetCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let photo: ImportedPhoto
    let pairedRaw: ImportedPhoto?
    let isSelected: Bool
    let isFocused: Bool

    @State private var preview: KomaImage?
    @State private var isHovered = false

    init(
        photo: ImportedPhoto,
        pairedRaw: ImportedPhoto?,
        isSelected: Bool,
        isFocused: Bool
    ) {
        self.photo = photo
        self.pairedRaw = pairedRaw
        self.isSelected = isSelected
        self.isFocused = isFocused
        _preview = State(initialValue: KomaThumbnailCache.shared.image(forKey: "grid:\(photo.id)"))
    }

    private var stemName: String {
        (photo.fileName as NSString).deletingPathExtension
    }

    private var formatBadge: String? {
        if pairedRaw != nil {
            return photo.kind == .heif ? "RAW+H" : "RAW+J"
        }
        switch photo.kind {
        case .raw: return "RAF"
        case .movie: return "MOV"
        default: return nil
        }
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let imageShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color.komaMacWell
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        if let preview {
                            Image(komaImage: preview)
                                .resizable()
                                .scaledToFill()
                                .transition(.opacity)
                        } else {
                            Image(systemName: photo.kind == .movie ? "video.fill" : "photo")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .clipped()

                if isSelected {
                    Color.white
                        .opacity(colorScheme == .dark ? 0.10 : 0.16)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(imageShape)
            .overlay(alignment: .topTrailing) {
                if let badge = formatBadge {
                    Text(badge)
                        .font(KomaMacFont.mono(9.5, bold: true))
                        .foregroundStyle(.white.opacity(0.94))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                PhotosSelectionCheckBadge(isSelected: isSelected)
                    .padding(6)
            }

            HStack(alignment: .center, spacing: 6) {
                if let sim = photo.filmSimulationLabel {
                    let sw = FilmEmulsionStyle.swatch(forLabel: sim)
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(sw.color)
                            .frame(width: 3, height: 11)
                        Text(sim)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                } else {
                    Text(photo.kind.rawValue.uppercased())
                        .font(KomaMacFont.mono(10, bold: true))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Text(stemName)
                    .font(KomaMacFont.mono(10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .padding(7)
        .padding(.bottom, 2)
        .background(Color.komaMacPaper, in: cardShape)
        .overlay {
            cardShape.strokeBorder(borderColor, lineWidth: isSelected || isFocused ? 2 : 1)
        }
        .scaleEffect(isHovered ? 1.008 : 1)
        .animation(KomaMacMotion.micro, value: isHovered)
        .animation(KomaMacMotion.micro, value: isSelected)
        .animation(KomaMacMotion.micro, value: preview != nil)
        .onHover { hovering in
            isHovered = hovering
        }
        .task(id: photo.id) {
            await loadGridThumbnail()
        }
    }

    private var borderColor: Color {
        if isFocused { return Color.komaPrimaryButtonBg }
        if isSelected { return Color.komaPrimaryButtonBg.opacity(0.85) }
        if isHovered { return Color.primary.opacity(0.24) }
        return Color.komaHairline
    }

    private func loadGridThumbnail() async {
        let cacheKey = "grid:\(photo.id)"
        if let cached = KomaThumbnailCache.shared.image(forKey: cacheKey) {
            preview = cached
            return
        }
        let thumbnailURL = photo.thumbnailURL
        let fileURL = photo.url
        let kind = photo.kind

        let decoded = await Task.detached(priority: .utility) { () -> KomaImage? in
            if let thumbnailURL, let img = Self.downsample(url: thumbnailURL, maxPixelSize: 640) {
                return img
            }
            if kind == .raw,
               let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
               let range = ExifReader.rafEmbeddedJPEG(data) {
                let jpegData = data.subdata(in: range)
                if let img = Self.downsample(data: jpegData, maxPixelSize: 640) {
                    return img
                }
            }
            return Self.downsample(url: fileURL, maxPixelSize: 640)
        }.value

        guard !Task.isCancelled, let decoded else { return }
        KomaThumbnailCache.shared.setImage(decoded, forKey: cacheKey)
        preview = decoded
    }

    nonisolated private static func downsample(url: URL, maxPixelSize: Int) -> KomaImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return nil }
        return decode(src, maxPixelSize: maxPixelSize)
    }

    nonisolated private static func downsample(data: Data, maxPixelSize: Int) -> KomaImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        return decode(src, maxPixelSize: maxPixelSize)
    }

    nonisolated private static func decode(_ src: CGImageSource, maxPixelSize: Int) -> KomaImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - RAW Lab Thumbnail Filmstrip Cell

struct MacRAFThumbnailCell: View {
    let raf: ImportedPhoto
    let isActive: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var thumb: KomaImage?

    init(raf: ImportedPhoto, isActive: Bool, isDisabled: Bool, action: @escaping () -> Void) {
        self.raf = raf
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.action = action
        _thumb = State(initialValue: KomaThumbnailCache.shared.image(forKey: "rafstrip:\(raf.id)")
            ?? KomaThumbnailCache.shared.image(forKey: "grid:\(raf.id)"))
    }

    private var stemName: String {
        (raf.fileName as NSString).deletingPathExtension
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Color.black.opacity(0.75)
                    if let thumb {
                        Image(komaImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(width: 84, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isActive ? Color.accentColor : Color.komaHairline, lineWidth: isActive ? 2 : 1)
                }

                Text(stemName)
                    .font(KomaMacFont.mono(9.5, bold: isActive))
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(width: 84)
            }
        }
        .buttonStyle(.plain)
        .opacity(isDisabled ? 0.55 : 1)
        .disabled(isDisabled)
        .task(id: raf.id) {
            await loadThumb()
        }
    }

    private func loadThumb() async {
        let key = "rafstrip:\(raf.id)"
        if let cached = KomaThumbnailCache.shared.image(forKey: key) {
            thumb = cached
            return
        }
        let fileURL = raf.url
        let thumbURL = raf.thumbnailURL
        let decoded = await Task.detached(priority: .utility) { () -> KomaImage? in
            if let thumbURL {
                let opts = [kCGImageSourceShouldCache: false] as CFDictionary
                if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts) {
                    let tOpts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240,
                    ]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, tOpts as CFDictionary) {
                        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            }
            if let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
               let range = ExifReader.rafEmbeddedJPEG(data) {
                let jpegData = data.subdata(in: range)
                let opts = [kCGImageSourceShouldCache: false] as CFDictionary
                if let src = CGImageSourceCreateWithData(jpegData as CFData, opts) {
                    let tOpts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240,
                    ]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, tOpts as CFDictionary) {
                        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            }
            return nil
        }.value

        guard !Task.isCancelled, let decoded else { return }
        KomaThumbnailCache.shared.setImage(decoded, forKey: key)
        thumb = decoded
    }
}

// MARK: - Flicker-Free Resizable Trailing Inspector

/// Hosts a resizable trailing inspector pane inside the detail column without
/// invoking SwiftUI's `.inspector(isPresented:)`, avoiding AppKit's macOS 26
/// `NSTrackingSeparatorToolbarItem` overflow-chevron jump during toggle animations.
struct MacTrailingInspectorLayout<Content: View, Inspector: View>: View {
    let isPresented: Bool
    let minWidth: CGFloat
    let idealWidth: CGFloat
    let maxWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @ViewBuilder let inspector: () -> Inspector

    @State private var width: CGFloat
    @State private var dragStartWidth: CGFloat?
    @State private var isHoveringDivider = false

    init(
        isPresented: Bool,
        minWidth: CGFloat = 300,
        idealWidth: CGFloat = 340,
        maxWidth: CGFloat = 420,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder inspector: @escaping () -> Inspector
    ) {
        self.isPresented = isPresented
        self.minWidth = minWidth
        self.idealWidth = idealWidth
        self.maxWidth = maxWidth
        self.content = content
        self.inspector = inspector
        _width = State(initialValue: idealWidth)
    }

    var body: some View {
        HStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isPresented {
                Color.komaHairline
                    .frame(width: 1)
                    .overlay {
                        Color.clear
                            .frame(width: 7)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                guard hovering != isHoveringDivider else { return }
                                isHoveringDivider = hovering
                                if hovering {
                                    NSCursor.resizeLeftRight.push()
                                } else {
                                    NSCursor.pop()
                                }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { value in
                                        let start = dragStartWidth ?? width
                                        if dragStartWidth == nil {
                                            dragStartWidth = start
                                        }
                                        width = min(maxWidth, max(minWidth, start - value.translation.width))
                                    }
                                    .onEnded { _ in
                                        dragStartWidth = nil
                                    }
                            )
                    }
                    .onDisappear {
                        if isHoveringDivider {
                            isHoveringDivider = false
                            NSCursor.pop()
                        }
                    }
                    .zIndex(2)

                inspector()
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .transition(.move(edge: .trailing))
            }
        }
        .clipped()
        .animation(KomaMacMotion.panel, value: isPresented)
    }
}

// MARK: - Finder & Pasteboard Actions

enum MacLibraryActions {
    @MainActor
    static func revealRoot() {
        let url = PhotoTransferService.libraryRoot
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    static func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @MainActor
    static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
