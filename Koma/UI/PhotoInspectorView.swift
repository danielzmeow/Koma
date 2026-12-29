//
//  PhotoInspectorView.swift
//  Koma
//
//  Shared cross-platform photo formatting helpers, ImageIO cover-image
//  resizer, and inspector content view for macOS, iPadOS, and iOS.
//

import Foundation
import FujiKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Shared Formatting Helpers

nonisolated enum PhotoFormatting {
    private static let isoDayParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let displayDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    private static let displayDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func displayCameraName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return nil }
        for prefix in ["FUJIFILM", "Fujifilm"] where result.uppercased().hasPrefix(prefix.uppercased() + " ") {
            result = String(result.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        return result.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }

    static func formattedDayTitle(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "Today") }
        if cal.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return displayDayFormatter.string(from: date)
    }

    static func formattedDayTitle(_ rawDay: String) -> String {
        guard let date = isoDayParser.date(from: rawDay) else { return rawDay }
        return formattedDayTitle(date)
    }

    static func formattedDateTime(_ date: Date) -> String {
        displayDateTimeFormatter.string(from: date)
    }

    static func formattedCaptureTime(_ capture: CaptureTime) -> String {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = capture.year
        components.month = capture.month
        components.day = capture.day
        components.hour = capture.hour
        components.minute = capture.minute
        components.second = capture.second
        if let date = components.date {
            return displayDateTimeFormatter.string(from: date)
        }
        return String(format: "%04d-%02d-%02d %02d:%02d", capture.year, capture.month, capture.day, capture.hour, capture.minute)
    }

    static func formattedFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func shutterDisplay(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        if seconds < 1 {
            return "1/\(Int((1 / seconds).rounded()))s"
        }
        return String(format: "%.1fs", seconds)
    }

    static func apertureDisplay(_ fNumber: Double?) -> String {
        guard let fNumber else { return "—" }
        return fNumber.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "f/%.0f", fNumber)
            : String(format: "f/%.1f", fNumber)
    }

    static func isoDisplay(_ iso: Int?) -> String {
        guard let iso else { return "—" }
        return "\(iso)"
    }

    static func formattedFocalLength(_ mm: Double?) -> String? {
        guard let mm, mm > 0 else { return nil }
        return mm.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f mm", mm)
            : String(format: "%.1f mm", mm)
    }

    static func evDisplay(thirds: Int) -> String {
        if thirds == 0 { return "0.0 EV" }
        let value = Double(thirds) / 3.0
        return String(format: "%+.1f EV", value)
    }

    static func signedHalf(_ value: Int) -> String {
        if value > 0 { return "+\(value)" }
        return "\(value)"
    }

    @MainActor
    static func recipeRows(for frame: LocalFrame) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        let exif = frame.primary.exif ?? frame.raw?.exif
        let fuji = exif?.fuji

        if let film = frame.film {
            rows.append((String(localized: "Film Simulation"), film))
        }
        guard let fuji else { return rows }

        if let dr = fuji.dynamicRange {
            rows.append((String(localized: "Dynamic Range"), "DR\(dr)"))
        }
        if let wb = fuji.whiteBalance {
            let shift = fuji.wbShift.map { " (R\(signedHalf($0.red)) B\(signedHalf($0.blue)))" } ?? ""
            rows.append((String(localized: "White Balance"), wb + shift))
        }
        if let grain = fuji.grainStrength {
            let size = fuji.grainSize.map { " · \($0)" } ?? ""
            rows.append((String(localized: "Grain"), grain + size))
        }
        if let cc = fuji.colorChrome {
            rows.append((String(localized: "Color Chrome"), cc))
        }
        if let fxBlue = fuji.colorChromeFXBlue {
            rows.append((String(localized: "Color Chrome FX Blue"), fxBlue))
        }
        if let highlight = fuji.highlight {
            rows.append((String(localized: "Highlight"), String(format: "%+.1f", highlight)))
        }
        if let shadow = fuji.shadow {
            rows.append((String(localized: "Shadow"), String(format: "%+.1f", shadow)))
        }
        if let clarity = fuji.clarity {
            rows.append((String(localized: "Clarity"), signedHalf(clarity)))
        }
        if let shutter = fuji.shutterUsed {
            rows.append((String(localized: "Shutter Type"), shutter))
        }
        if let quality = fuji.quality {
            rows.append((String(localized: "Quality"), quality))
        }
        if let drive = fuji.drive {
            rows.append((String(localized: "Drive"), drive))
        }
        if let focus = fuji.focusModeDetail ?? fuji.focusMode {
            rows.append((String(localized: "Focus Mode"), focus))
        }
        return rows
    }

    @MainActor
    static func recipeSummaryText(for frame: LocalFrame) -> String {
        let photo = frame.primary
        let exif = photo.exif ?? frame.raw?.exif
        var lines: [String] = [photo.fileName]

        if let model = displayCameraName(photo.cameraModel ?? frame.raw?.cameraModel) {
            lines.append("Camera: \(model)")
        }
        if let captured = frame.capture {
            lines.append("Captured: \(formattedCaptureTime(captured))")
        }

        var exposure: [String] = []
        if let shutter = exif?.exposureTime { exposure.append(shutterDisplay(shutter)) }
        if let aperture = exif?.fNumber { exposure.append(apertureDisplay(aperture)) }
        if let iso = exif?.iso { exposure.append("ISO \(isoDisplay(iso))") }
        if let focal = formattedFocalLength(photo.metadata.focalLength ?? frame.raw?.metadata.focalLength) {
            exposure.append(focal)
        }
        if !exposure.isEmpty {
            lines.append("Exposure: \(exposure.joined(separator: " · "))")
        }

        let recipe = recipeRows(for: frame)
        if !recipe.isEmpty {
            lines.append("")
            for row in recipe {
                lines.append("\(row.label): \(row.value)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Cross-Platform Cover Image Resizer

nonisolated enum CoverImageProcessor {
    static func prepareCoverData(from url: URL, maxPixelSize: Int = 960) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return encodeThumbnailJPEG(from: source, maxPixelSize: maxPixelSize)
    }

    static func prepareCoverData(from data: Data, maxPixelSize: Int = 960) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return encodeThumbnailJPEG(from: source, maxPixelSize: maxPixelSize)
    }

    private static func encodeThumbnailJPEG(from source: CGImageSource, maxPixelSize: Int) -> Data? {
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let destOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.84,
        ]
        CGImageDestinationAddImage(destination, cgImage, destOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}

// MARK: - Shared Inspector Content

struct PhotoInspectorContent: View {
    let frame: LocalFrame
    var onQuickLook: (() -> Void)? = nil
    var onOpenInRawLab: (() -> Void)? = nil
    var onRevealInFinder: (() -> Void)? = nil
    var onSaveToPhotos: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var isSavingToPhotos: Bool = false

    @State private var previewImage: KomaImage?
    @State private var isLoadingPreview = false
    @State private var copiedSummary = false
    @State private var copiedResetTask: Task<Void, Never>?

    init(
        frame: LocalFrame,
        onQuickLook: (() -> Void)? = nil,
        onOpenInRawLab: (() -> Void)? = nil,
        onRevealInFinder: (() -> Void)? = nil,
        onSaveToPhotos: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        isSavingToPhotos: Bool = false
    ) {
        self.frame = frame
        self.onQuickLook = onQuickLook
        self.onOpenInRawLab = onOpenInRawLab
        self.onRevealInFinder = onRevealInFinder
        self.onSaveToPhotos = onSaveToPhotos
        self.onDelete = onDelete
        self.isSavingToPhotos = isSavingToPhotos
        let photoID = frame.primary.id
        let cached = KomaThumbnailCache.shared.image(forKey: "inspector:\(photoID)")
            ?? KomaThumbnailCache.shared.image(forKey: "grid:\(photoID)")
        _previewImage = State(initialValue: cached)
    }

    private var photo: ImportedPhoto { frame.primary }
    private var exif: ExifInfo? { photo.exif ?? frame.raw?.exif }

    private var stemName: String {
        (photo.fileName as NSString).deletingPathExtension
    }

    private var formatBadge: String {
        if frame.raw != nil {
            return photo.kind == .heif ? "RAW+H" : "RAW+J"
        }
        switch photo.kind {
        case .raw: return "RAF"
        case .heif: return "HEIF"
        case .jpeg: return "JPEG"
        case .movie: return "MOV"
        default: return photo.kind.rawValue.uppercased()
        }
    }

    private var recipeRows: [(label: String, value: String)] {
        PhotoFormatting.recipeRows(for: frame)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                photoStage
                identityHeader
                exposureSection
                if !recipeRows.isEmpty {
                    recipeSection
                }
                fileDetailsSection
                actionsSection
            }
            .padding(16)
        }
        .scrollContentBackground(.hidden)
        .task(id: photo.id) {
            await loadPreview()
        }
        .onDisappear {
            copiedResetTask?.cancel()
            copiedResetTask = nil
            copiedSummary = false
        }
    }

    // MARK: - Photo Stage

    private var photoStage: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let stageContent = Color.black.opacity(0.88)
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 240)
            .overlay {
                if let previewImage {
                    Image(komaImage: previewImage)
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                } else if photo.kind == .movie {
                    VStack(spacing: 8) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                        Text("Video preview unavailable")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(24)
                } else if isLoadingPreview {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.komaHairline, lineWidth: 1)
            }
        .overlay(alignment: .topLeading) {
            Text(formatBadge)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.95))
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                }
                .padding(9)
                .allowsHitTesting(false)
        }

        return Group {
            if let onQuickLook {
                Button(action: onQuickLook) {
                    stageContent
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(6)
                                .background(Color.black.opacity(0.55), in: Circle())
                                .padding(9)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open preview")
            } else {
                stageContent
            }
        }
    }

    // MARK: - Identity Header

    private var identityHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if let film = frame.film {
                    let swatch = FilmEmulsionStyle.swatch(forLabel: film)
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(swatch.color)
                            .frame(width: 3, height: 11)
                        Text(swatch.code)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.komaSubtleFill, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 0.75))
                }

                #if os(macOS)
                Text(stemName)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)
                #else
                Text(stemName)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                #endif
            }

            let subtitleParts: [String] = [
                PhotoFormatting.displayCameraName(photo.cameraModel ?? frame.raw?.cameraModel),
                frame.capture.map(PhotoFormatting.formattedCaptureTime),
            ].compactMap { $0 }

            if !subtitleParts.isEmpty {
                Text(subtitleParts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Exposure Telemetry

    private var exposureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            KomaTelemetryWell(cells: [
                .init(label: "SHUTTER", value: PhotoFormatting.shutterDisplay(exif?.exposureTime)),
                .init(label: "APERTURE", value: PhotoFormatting.apertureDisplay(exif?.fNumber)),
                .init(label: "ISO", value: PhotoFormatting.isoDisplay(exif?.iso)),
            ])

            if let focal = PhotoFormatting.formattedFocalLength(photo.metadata.focalLength ?? frame.raw?.metadata.focalLength) {
                HStack(spacing: 5) {
                    Image(systemName: "camera.aperture")
                        .font(.caption2)
                    Text(focal)
                        .font(.caption.monospacedDigit())
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            }
        }
    }

    // MARK: - Recipe / MakerNote Section

    private var recipeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Film Recipe")
            keyValueGroup(recipeRows)
        }
    }

    // MARK: - File Details Section

    private var fileDetailsSection: some View {
        var rows: [(String, String)] = [
            (String(localized: "Format"), formatBadge),
            (String(localized: "File Name"), photo.fileName),
            (String(localized: "File Size"), PhotoFormatting.formattedFileSize(Int64(photo.fileSize))),
        ]
        if let width = exif?.pixelWidth, let height = exif?.pixelHeight, width > 0, height > 0 {
            rows.append((String(localized: "Dimensions"), "\(width) × \(height)"))
        }
        if let raw = frame.raw {
            rows.append((String(localized: "Paired RAW"), raw.fileName))
            rows.append((String(localized: "RAW Size"), PhotoFormatting.formattedFileSize(Int64(raw.fileSize))))
        }
        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader("File")
            keyValueGroup(rows)
        }
    }

    // MARK: - Actions

    private var actionsSection: some View {
        VStack(spacing: 8) {
            if let onOpenInRawLab {
                Button(action: onOpenInRawLab) {
                    Label("Open in RAW Lab", systemImage: "camera.aperture")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                copyRecipeSummary()
            } label: {
                Label(
                    copiedSummary ? String(localized: "Copied") : String(localized: "Copy EXIF & Recipe"),
                    systemImage: copiedSummary ? "checkmark" : "doc.on.doc"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            ShareLink(item: photo.url) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            if let onRevealInFinder {
                Button(action: onRevealInFinder) {
                    Label("Reveal in Finder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            if let onSaveToPhotos {
                Button(action: onSaveToPhotos) {
                    HStack(spacing: 6) {
                        if isSavingToPhotos {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text(isSavingToPhotos ? String(localized: "Saving…") : String(localized: "Save to Photos"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isSavingToPhotos)
            }

            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Subviews

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    private func keyValueGroup(_ rows: [(label: String, value: String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)

                if idx < rows.count - 1 {
                    Divider()
                        .overlay(Color.komaHairline)
                        .padding(.leading, 12)
                }
            }
        }
        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        }
    }

    // MARK: - Helpers

    private func copyRecipeSummary() {
        let text = PhotoFormatting.recipeSummaryText(for: frame)
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        withAnimation(.easeOut(duration: 0.16)) {
            copiedSummary = true
        }
        copiedResetTask?.cancel()
        copiedResetTask = Task {
            try? await Task.sleep(for: KomaTiming.copyFeedbackDuration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                copiedSummary = false
            }
        }
    }

    private func loadPreview() async {
        guard photo.kind != .movie else {
            previewImage = nil
            return
        }
        let inspectorKey = "inspector:\(photo.id)"
        if let cached = KomaThumbnailCache.shared.image(forKey: inspectorKey) {
            previewImage = cached
            return
        }
        if let gridCached = KomaThumbnailCache.shared.image(forKey: "grid:\(photo.id)") {
            previewImage = gridCached
        } else {
            previewImage = nil
            isLoadingPreview = true
        }
        defer { isLoadingPreview = false }
        let url = photo.url
        let fallbackURL = photo.thumbnailURL
        let kind = photo.kind

        let decoded = await Task.detached(priority: .userInitiated) { () -> KomaImage? in
            if let image = Self.downsampledImage(from: url, maxPixelSize: 1400) {
                return image
            }
            if kind == .raw, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let range = ExifReader.rafEmbeddedJPEG(data) {
                let jpegData = data.subdata(in: range)
                if let image = Self.downsampledImage(from: jpegData, maxPixelSize: 1400) {
                    return image
                }
            }
            if let fallbackURL {
                return Self.downsampledImage(from: fallbackURL, maxPixelSize: 1400)
            }
            return nil
        }.value
        guard !Task.isCancelled else { return }
        if let decoded {
            KomaThumbnailCache.shared.setImage(decoded, forKey: inspectorKey)
            previewImage = decoded
        }
    }

    nonisolated private static func downsampledImage(from url: URL, maxPixelSize: Int) -> KomaImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    nonisolated private static func downsampledImage(from data: Data, maxPixelSize: Int) -> KomaImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    nonisolated private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> KomaImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        #if canImport(UIKit)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }
}
