//
//  TransferComponents.swift
//  Koma
//
//  Shared transfer gallery components. Used by the iOS Transfer tab and the
//  macOS USB / SD card app, with KomaImage bridging UIImage and NSImage.
//

import FujiKit
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct CameraImportProgress: View {
    @ObservedObject var transfer: PhotoTransferService
    var embedded: Bool = false
    @State private var visibleSince: ContinuousClock.Instant?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if visibleSince != nil {
                HStack {
                    Text(transfer.currentFileLabel ?? String(localized: "Importing…"))
                        .font(.footnote.monospacedDigit())
                        .lineLimit(1)
                    Spacer()
                    Button("Stop") { transfer.cancelActiveOperation() }
                        .font(.footnote.weight(.semibold))
                        .disabled(!transfer.isImporting)
                }
                .opacity(transfer.isImporting ? 1 : 0)
                .accessibilityHidden(!transfer.isImporting)

                ProgressView(value: transfer.downloadProgress)
                    .tint(Color.komaActive)
            }
        }
        .padding(embedded || visibleSince == nil ? 0 : 12)
        .background {
            if !embedded, visibleSince != nil {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.regularMaterial)
            }
        }
        .task(id: transfer.isImporting) {
            if transfer.isImporting {
                guard visibleSince == nil else { return }
                // Let quick imports finish before showing any progress UI.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, transfer.isImporting else { return }
                visibleSince = .now
            } else if let visibleSince {
                // Keep the bar readable when an import finishes just after it appears.
                try? await ContinuousClock().sleep(until: visibleSince.advanced(by: .milliseconds(500)))
                guard !Task.isCancelled, !transfer.isImporting else { return }
                self.visibleSince = nil
            }
        }
    }
}

// MARK: - Photos.app Selection Indicator & Press Style

struct GalleryCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.968 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct PhotosSelectionCheckBadge: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor)
            Circle()
                .strokeBorder(Color.white, lineWidth: 1.75)
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: 23, height: 23)
        .shadow(color: Color.black.opacity(0.28), radius: 4, y: 2)
        .scaleEffect(isSelected ? 1 : 0.45)
        .opacity(isSelected ? 1 : 0)
        .allowsHitTesting(false)
    }
}

// MARK: - Shared In-Memory Thumbnail Cache

final class KomaThumbnailCache: @unchecked Sendable {
    static let shared = KomaThumbnailCache()

    private let cache: NSCache<NSString, KomaImage> = {
        let c = NSCache<NSString, KomaImage>()
        c.countLimit = 400
        return c
    }()

    func image(forKey key: String) -> KomaImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: KomaImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

// MARK: - 2-Column Leica Frame Card

struct GalleryFrameCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let photo: ImportedPhoto
    let pairedRaw: ImportedPhoto?
    let isSelecting: Bool
    let isSelected: Bool
    var onInspectRaw: ((ImportedPhoto) -> Void)? = nil

    @State private var preview: KomaImage?

    init(
        photo: ImportedPhoto,
        pairedRaw: ImportedPhoto?,
        isSelecting: Bool,
        isSelected: Bool,
        onInspectRaw: ((ImportedPhoto) -> Void)? = nil
    ) {
        self.photo = photo
        self.pairedRaw = pairedRaw
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onInspectRaw = onInspectRaw
        _preview = State(initialValue: KomaThumbnailCache.shared.image(forKey: "grid:\(photo.id)"))
    }

    private var stemName: String {
        (photo.fileName as NSString).deletingPathExtension
    }

    private var exifTokens: [String] {
        if let exif = photo.exif {
            var parts: [String] = []
            if let exp = exif.exposureTime, exp > 0 {
                parts.append(exp < 1 ? "1/\(Int((1 / exp).rounded()))" : String(format: "%.1fs", exp))
            }
            if let f = exif.fNumber {
                let formatted = f.truncatingRemainder(dividingBy: 1) == 0
                    ? String(format: "f/%.0f", f)
                    : String(format: "f/%.1f", f)
                parts.append(formatted)
            }
            if !parts.isEmpty { return parts }
        }
        return [ByteCountFormatter.string(fromByteCount: Int64(photo.fileSize), countStyle: .file)]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.komaSurface
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if let preview {
                            Image(komaImage: preview)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: photo.kind == .movie ? "video.fill" : "photo")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .clipped()

                // Photos.app translucent selection wash
                Color.white
                    .opacity(isSelected ? (colorScheme == .dark ? 0.14 : 0.24) : 0)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.komaHairline, lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                if let raw = pairedRaw {
                    let badgeLabel = photo.kind == .heif ? "RAW+H" : "RAW+J"
                    if !isSelecting, let onInspectRaw {
                        rawMicroTag(badgeLabel)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .onTapGesture { onInspectRaw(raw) }
                            .padding(7)
                    } else {
                        rawMicroTag(badgeLabel)
                            .allowsHitTesting(false)
                            .padding(7)
                    }
                } else if photo.kind == .raw {
                    rawMicroTag("RAF")
                        .allowsHitTesting(false)
                        .padding(7)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let sim = photo.filmSimulationLabel {
                    let sw = FilmEmulsionStyle.swatch(forLabel: sim)
                    HStack(spacing: 4.5) {
                        RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                            .fill(sw.color)
                            .frame(width: 2.5, height: 9)
                        Text(sw.code)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(7)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                PhotosSelectionCheckBadge(isSelected: isSelected)
                    .padding(7)
            }

            HStack(spacing: 6) {
                Text(stemName)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    ForEach(Array(exifTokens.enumerated()), id: \.offset) { _, token in
                        Text(token)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .task(id: photo.id) {
            let cacheKey = "grid:\(photo.id)"
            if let cached = KomaThumbnailCache.shared.image(forKey: cacheKey) {
                preview = cached
                return
            }
            let thumbnailURL = photo.thumbnailURL
            let fileURL = photo.url
            let kind = photo.kind
            let decoded = await Task.detached(priority: .utility) { () -> KomaImage? in
                if let thumbnailURL {
                    return Self.downsampledImage(from: thumbnailURL, maxPixelSize: 640)
                }
                if let image = Self.downsampledImage(from: fileURL, maxPixelSize: 640) {
                    return image
                }
                if kind == .raw, let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
                   let range = ExifReader.rafEmbeddedJPEG(data) {
                    let jpegData = data.subdata(in: range)
                    return Self.downsampledImage(from: jpegData, maxPixelSize: 640)
                }
                return nil
            }.value
            if let decoded {
                KomaThumbnailCache.shared.setImage(decoded, forKey: cacheKey)
            }
            preview = decoded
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

    private func rawMicroTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.56), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
            }
    }
}

// MARK: - Remote Camera Thumbnail Cell

struct RemoteThumbCell: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: ImportItem
    let hasPairedRaw: Bool
    let thumbImage: KomaImage?
    let isSelected: Bool

    private var formatTag: String? {
        if hasPairedRaw { return item.kind == .heif ? "RAW+H" : "RAW+J" }
        if item.kind == .raw { return "RAF" }
        if item.kind == .movie { return "MOV" }
        return nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            Color.komaSubtleFill
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbImage {
                        Image(komaImage: thumbImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        VStack(spacing: 4) {
                            Image(systemName: item.kind == .movie ? "video.fill" : "photo")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(item.name)
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        .padding(4)
                    }
                }
                .clipped()

            Color.white
                .opacity(isSelected ? (colorScheme == .dark ? 0.14 : 0.24) : 0)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.komaHairline, lineWidth: 0.75)
        }
        .overlay(alignment: .topLeading) {
            if let formatTag {
                Text(formatTag)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.94))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2.5)
                    .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                    }
                    .padding(5)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            PhotosSelectionCheckBadge(isSelected: isSelected)
                .padding(6)
        }
    }
}
