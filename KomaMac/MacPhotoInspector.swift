//
//  MacPhotoInspector.swift
//  KomaMac
//
//  Distraction-free resizable darkroom lightbox opened by double-clicking a
//  frame or pressing Space / Return. Exposure & recipe metadata lives in the
//  shared native trailing PhotoInspectorContent pane.
//

import AppKit
import FujiKit
import ImageIO
import SwiftUI

struct MacPhotoLightbox: View {
    let frame: LocalFrame
    @Environment(\.dismiss) private var dismiss

    @State private var previewImage: KomaImage?
    @State private var isLoading = false

    private var photo: ImportedPhoto { frame.primary }
    private var exif: ExifInfo? { photo.exif ?? frame.raw?.exif }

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

    var body: some View {
        VStack(spacing: 0) {
            previewCanvas
            Divider().overlay(Color.white.opacity(0.1))
            bottomBar
        }
        .background(Color(white: 0.06))
        .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 680)
        .task(id: photo.id) {
            await loadHighResPreview()
        }
    }

    private var previewCanvas: some View {
        ZStack {
            Color(white: 0.05)

            if let previewImage {
                Image(komaImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .padding(20)
            } else if photo.kind == .movie {
                VStack(spacing: 10) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Text("Video preview unavailable")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if isLoading {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                if let film = frame.film {
                    let swatch = FilmEmulsionStyle.swatch(forLabel: film)
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(swatch.color)
                            .frame(width: 3, height: 11)
                        Text(film)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }

                Text(photo.fileName)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)

                Text(formatBadge)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            Spacer(minLength: 12)

            if exif != nil {
                HStack(spacing: 10) {
                    Text(PhotoFormatting.shutterDisplay(exif?.exposureTime))
                    Text(PhotoFormatting.apertureDisplay(exif?.fNumber))
                    Text("ISO \(PhotoFormatting.isoDisplay(exif?.iso))")
                    if let focal = PhotoFormatting.formattedFocalLength(photo.metadata.focalLength ?? frame.raw?.metadata.focalLength) {
                        Text(focal)
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                ShareLink(item: photo.url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .help("Share")

                Button {
                    MacLibraryActions.reveal([photo.url])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
            .environment(\.colorScheme, .dark)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(white: 0.09))
    }

    private func loadHighResPreview() async {
        guard photo.kind != .movie else {
            previewImage = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        let url = photo.url
        let fallbackURL = photo.thumbnailURL
        let kind = photo.kind

        previewImage = await Task.detached(priority: .userInitiated) { () -> KomaImage? in
            if let image = Self.downsampledImage(from: url, maxPixelSize: 2200) {
                return image
            }
            if kind == .raw,
               let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let range = ExifReader.rafEmbeddedJPEG(data) {
                let jpegData = data.subdata(in: range)
                if let image = Self.downsampledImage(from: jpegData, maxPixelSize: 2200) {
                    return image
                }
            }
            if let fallbackURL {
                return Self.downsampledImage(from: fallbackURL, maxPixelSize: 1600)
            }
            return nil
        }.value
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
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
