//
//  BrandMarkView.swift
//  Koko
//
//  Renders the official cropped brand wordmark image assets (FUJIFILM, SONY, Canon).
//

import SwiftUI

struct BrandWordmarkView: View {
    let brand: CameraBrand
    var size: CGFloat = 12
    var coloredAccent: Bool = true

    private var assetName: String {
        switch brand {
        case .fujifilm: return "BrandLogoFujifilm"
        case .sony: return "BrandLogoSony"
        case .canon: return "BrandLogoCanon"
        }
    }

    private var renderedHeight: CGFloat {
        brand == .canon ? size * 1.08 : size
    }

    var body: some View {
        Image(assetName)
            .renderingMode(brand == .canon && coloredAccent ? .original : .template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(height: renderedHeight)
            .foregroundStyle(.primary)
            .accessibilityLabel(brand.displayName)
    }
}
