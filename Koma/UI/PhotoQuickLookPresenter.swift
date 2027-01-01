//
//  PhotoQuickLookPresenter.swift
//  Koma
//
//  Native iOS QLPreviewController presentation with multi-photo paging,
//  zoom transition from/to the stage photo, and index sync back on dismiss.
//

import AVFoundation
import FujiKit
import QuickLook
import SwiftUI
import UIKit

final class PhotoQuickLookItem: NSObject, QLPreviewItem {
    let photoID: String
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(photoID: String, url: URL, title: String) {
        self.photoID = photoID
        self.previewItemURL = url
        self.previewItemTitle = title
    }
}

struct PhotoQuickLookAnchor: UIViewControllerRepresentable {
    let photos: [ImportedPhoto]
    let currentIndex: Int
    @Binding var isPresented: Bool
    var horizontalInset: CGFloat = 18
    var expectedStageHeight: (String) -> CGFloat? = { _ in nil }
    var onSyncPhotoID: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> AnchorViewController {
        let vc = AnchorViewController()
        vc.view.backgroundColor = .clear
        vc.view.isUserInteractionEnabled = false
        context.coordinator.anchorVC = vc
        return vc
    }

    func updateUIViewController(_ uiViewController: AnchorViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.anchorVC = uiViewController

        if isPresented {
            coordinator.presentIfNeeded()
        } else {
            coordinator.dismissIfNeeded()
        }
    }

    final class AnchorViewController: UIViewController {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        var parent: PhotoQuickLookAnchor
        weak var anchorVC: AnchorViewController?
        private weak var previewController: QLPreviewController?
        private var presentedPhotos: [ImportedPhoto] = []
        private var itemCache: [String: PhotoQuickLookItem] = [:]

        init(parent: PhotoQuickLookAnchor) {
            self.parent = parent
        }

        func presentIfNeeded() {
            guard previewController == nil else { return }
            guard let anchorVC, !parent.photos.isEmpty else {
                resetPresentationBinding()
                return
            }

            let root = anchorVC.view.window?.rootViewController ?? anchorVC
            let presenter = topPresenter(from: root)
            guard !(presenter is QLPreviewController), !presenter.isBeingDismissed else {
                return
            }

            presentedPhotos = parent.photos
            itemCache.removeAll(keepingCapacity: true)

            let controller = QLPreviewController()
            controller.dataSource = self
            controller.delegate = self
            let clampedIndex = min(max(parent.currentIndex, 0), max(presentedPhotos.count - 1, 0))
            controller.currentPreviewItemIndex = clampedIndex

            previewController = controller
            presenter.present(controller, animated: true)
        }

        func dismissIfNeeded() {
            guard let controller = previewController, !controller.isBeingDismissed else { return }
            controller.dismiss(animated: true)
        }

        private func topPresenter(from vc: UIViewController) -> UIViewController {
            var current = vc
            while let presented = current.presentedViewController, !presented.isBeingDismissed {
                current = presented
            }
            return current
        }

        private func resetPresentationBinding() {
            if parent.isPresented {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isPresented = false
                }
            }
        }

        private func syncCurrentPhoto(from controller: QLPreviewController) {
            let idx = controller.currentPreviewItemIndex
            guard presentedPhotos.indices.contains(idx) else { return }
            parent.onSyncPhotoID(presentedPhotos[idx].id)
        }

        private func previewItem(for photo: ImportedPhoto) -> PhotoQuickLookItem {
            if let cached = itemCache[photo.id] {
                return cached
            }

            let directItem = PhotoQuickLookItem(photoID: photo.id, url: photo.url, title: photo.fileName)
            if QLPreviewController.canPreview(directItem) {
                itemCache[photo.id] = directItem
                return directItem
            }

            if photo.kind == .raw, let extracted = Self.extractEmbeddedJPEGToTemp(from: photo) {
                let item = PhotoQuickLookItem(photoID: photo.id, url: extracted, title: photo.fileName)
                itemCache[photo.id] = item
                return item
            }

            if let thumbURL = photo.thumbnailURL {
                let item = PhotoQuickLookItem(photoID: photo.id, url: thumbURL, title: photo.fileName)
                itemCache[photo.id] = item
                return item
            }

            itemCache[photo.id] = directItem
            return directItem
        }

        private func cachedImage(for photoID: String) -> UIImage? {
            KomaThumbnailCache.shared.image(forKey: "detail:\(photoID)")
                ?? KomaThumbnailCache.shared.image(forKey: "grid:\(photoID)")
        }

        private static func extractEmbeddedJPEGToTemp(from photo: ImportedPhoto) -> URL? {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("koma-quicklook", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stem = (photo.fileName as NSString).deletingPathExtension
            let outURL = dir.appendingPathComponent("\(stem)-\(abs(photo.id.hashValue)).jpg")
            if FileManager.default.fileExists(atPath: outURL.path) {
                return outURL
            }
            guard let data = try? Data(contentsOf: photo.url, options: .mappedIfSafe),
                  let range = ExifReader.rafEmbeddedJPEG(data) else {
                return nil
            }
            let jpegData = data.subdata(in: range)
            do {
                try jpegData.write(to: outURL, options: .atomic)
                return outURL
            } catch {
                return nil
            }
        }

        // MARK: - QLPreviewControllerDataSource

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            presentedPhotos.count
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            guard presentedPhotos.indices.contains(index) else {
                let fallback = presentedPhotos.first
                return PhotoQuickLookItem(
                    photoID: fallback?.id ?? "",
                    url: fallback?.url ?? URL(fileURLWithPath: "/"),
                    title: fallback?.fileName ?? ""
                )
            }
            return previewItem(for: presentedPhotos[index])
        }

        // MARK: - QLPreviewControllerDelegate

        func previewControllerWillDismiss(_ controller: QLPreviewController) {
            syncCurrentPhoto(from: controller)
        }

        func previewControllerDidDismiss(_ controller: QLPreviewController) {
            syncCurrentPhoto(from: controller)
            previewController = nil
            presentedPhotos = []
            itemCache.removeAll()
            resetPresentationBinding()
        }

        func previewController(
            _ controller: QLPreviewController,
            frameFor item: any QLPreviewItem,
            inSourceView view: AutoreleasingUnsafeMutablePointer<UIView?>
        ) -> CGRect {
            guard let stageView = anchorVC?.view,
                  stageView.window != nil,
                  stageView.bounds.width > 1,
                  stageView.bounds.height > 1 else {
                return .zero
            }

            let targetWidth = stageView.bounds.width - parent.horizontalInset * 2
            let targetHeight: CGFloat
            if let qlItem = item as? PhotoQuickLookItem,
               let expected = parent.expectedStageHeight(qlItem.photoID),
               expected > 1 {
                targetHeight = expected
            } else {
                targetHeight = stageView.bounds.height
            }

            let targetRect = CGRect(
                x: parent.horizontalInset,
                y: 0,
                width: targetWidth,
                height: targetHeight
            )
            guard targetRect.width > 1, targetRect.height > 1 else {
                return .zero
            }

            view.pointee = stageView
            if let qlItem = item as? PhotoQuickLookItem,
               let image = cachedImage(for: qlItem.photoID),
               image.size.width > 0,
               image.size.height > 0 {
                return AVMakeRect(aspectRatio: image.size, insideRect: targetRect)
            }
            return targetRect
        }

        func previewController(
            _ controller: QLPreviewController,
            transitionImageFor item: any QLPreviewItem,
            contentRect: UnsafeMutablePointer<CGRect>
        ) -> UIImage? {
            guard let qlItem = item as? PhotoQuickLookItem,
                  let image = cachedImage(for: qlItem.photoID) else {
                return nil
            }
            contentRect.pointee = CGRect(origin: .zero, size: image.size)
            return image
        }
    }
}
