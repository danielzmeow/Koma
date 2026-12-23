//
//  FilmEmulsionStyle.swift
//  Koma
//
//  Subtle Fujifilm film-stock color swatches and short monospaced stock codes
//  shared across Transfer photo badges, Studio recipe cards, and LookCounts bars.
//

import FujiKit
import SwiftUI

enum FilmEmulsionStyle {
    struct Swatch {
        let code: String
        let color: Color
    }

    static func swatch(for sim: FilmSimulation) -> Swatch {
        switch sim {
        case .classicChrome:
            return Swatch(code: "CC", color: Color(red: 0.38, green: 0.56, blue: 0.62))
        case .classicNeg:
            return Swatch(code: "NC", color: Color(red: 0.76, green: 0.34, blue: 0.28))
        case .realaAce:
            return Swatch(code: "RA", color: Color(red: 0.25, green: 0.58, blue: 0.44))
        case .nostalgicNeg:
            return Swatch(code: "NN", color: Color(red: 0.80, green: 0.55, blue: 0.24))
        case .provia:
            return Swatch(code: "STD", color: Color(red: 0.26, green: 0.52, blue: 0.74))
        case .velvia:
            return Swatch(code: "V", color: Color(red: 0.68, green: 0.26, blue: 0.56))
        case .astia:
            return Swatch(code: "S", color: Color(red: 0.82, green: 0.46, blue: 0.44))
        case .proNegHi:
            return Swatch(code: "NH", color: Color(red: 0.54, green: 0.48, blue: 0.68))
        case .proNegStd:
            return Swatch(code: "NS", color: Color(red: 0.50, green: 0.54, blue: 0.64))
        case .eterna:
            return Swatch(code: "E", color: Color(red: 0.28, green: 0.48, blue: 0.46))
        case .eternaBleachBypass:
            return Swatch(code: "EB", color: Color(red: 0.48, green: 0.50, blue: 0.46))
        case .acros, .acrosYe, .acrosR, .acrosG:
            return Swatch(code: "AC", color: Color(white: 0.52))
        case .monochrome, .monochromeYe, .monochromeR, .monochromeG:
            return Swatch(code: "B", color: Color(white: 0.44))
        case .sepia:
            return Swatch(code: "SEP", color: Color(red: 0.62, green: 0.48, blue: 0.34))
        }
    }

    static func swatch(forLabel label: String) -> Swatch {
        if let sim = FilmSimulation(rawValue: label) {
            return swatch(for: sim)
        }
        return Swatch(code: "FS", color: .secondary)
    }
}

/// Shared 3-cell monospaced instrument telemetry well matching HomeView's LAT | LON | ALT grid.
struct KomaTelemetryWell: View {
    struct Cell: Identifiable {
        let id = UUID()
        let label: LocalizedStringKey
        let value: String
    }

    let cells: [Cell]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.element.id) { idx, cell in
                VStack(spacing: 3) {
                    Text(cell.label)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text(cell.value)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)

                if idx < cells.count - 1 {
                    Rectangle()
                        .fill(Color.komaHairline)
                        .frame(width: 1, height: 28)
                }
            }
        }
        .padding(.vertical, 10)
        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Tactile custom horizontal pill selector replacing generic segmented Picker chrome.
struct KomaPillSelector<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var symbol: ((Option) -> String?)? = nil

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = symbol?(option) {
                            Image(systemName: icon)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(title(option))
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(isSelected ? Color.komaPrimaryButtonFg : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 6)
                    .background(
                        isSelected ? AnyShapeStyle(Color.komaPrimaryButtonBg) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        )
    }
}

#if os(iOS)
/// Unified left-aligned title sitting on the exact same horizontal row as
/// right-side native toolbar items across all 4 Koma tabs on compact iPhone.
/// Inside a regular-width split view on iPad, defers to standard navigation title
/// placement so it never competes with the sidebar toggle.
struct KomaLeadingNavTitleModifier<LeadingContent: View>: ViewModifier {
    @Environment(\.komaIsInSplitView) private var isInSplitView
    let standardTitle: LocalizedStringKey?
    @ViewBuilder let leading: () -> LeadingContent

    func body(content: Content) -> some View {
        if isInSplitView {
            if let standardTitle {
                content
                    .navigationTitle(standardTitle)
                    .toolbarTitleDisplayMode(.inline)
            } else {
                content
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            leading()
                                .fixedSize()
                        }
                    }
            }
        } else {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarLeading) {
                            leading()
                                .fixedSize()
                        }
                        .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarLeading) {
                            leading()
                                .fixedSize()
                        }
                    }
                }
        }
    }
}

extension View {
    func komaNavTitle(_ title: LocalizedStringKey) -> some View {
        modifier(KomaLeadingNavTitleModifier(standardTitle: title) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(.primary)
        })
    }

    func komaNavTitle<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        modifier(KomaLeadingNavTitleModifier(standardTitle: nil, leading: content))
    }
}

#endif
