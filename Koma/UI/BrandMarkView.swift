//
//  BrandMarkView.swift
//  Koma
//
//  Renders the cropped FUJIFILM wordmark asset.
//

import SwiftUI

struct BrandWordmarkView: View {
    var size: CGFloat = 12

    var body: some View {
        Image("BrandLogoFujifilm")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(height: size)
            .foregroundStyle(.primary)
            .accessibilityLabel("Fujifilm")
    }
}
