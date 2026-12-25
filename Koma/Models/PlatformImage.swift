//
//  PlatformImage.swift
//  Koma
//
//  A single image type shared by the iOS and macOS code paths.
//  On iOS this is UIImage; on macOS it is NSImage.
//

import SwiftUI

#if canImport(UIKit)
import UIKit
typealias KomaImage = UIImage
#else
import AppKit
typealias KomaImage = NSImage
#endif

extension Image {
    init(komaImage: KomaImage) {
        #if canImport(UIKit)
        self.init(uiImage: komaImage)
        #else
        self.init(nsImage: komaImage)
        #endif
    }
}
