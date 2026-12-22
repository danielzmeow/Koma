//
//  AppIconPickerView.swift
//  Koma
//
//  Native App Icon switcher supporting Koma's three layered Icon Composer
//  Liquid Glass icons: Optical Brightline (default), Emulsion Deck, and Koma Frame.
//

import SwiftUI
import UIKit

enum KomaAppIcon: String, CaseIterable, Identifiable {
    case brightline
    case emulsion
    case frame

    var id: String { rawValue }

    /// Alternate icon name registered in `CFBundleAlternateIcons` (`nil` = primary `AppIcon`).
    var alternateIconName: String? {
        switch self {
        case .brightline: return nil
        case .emulsion: return "AppIconEmulsion"
        case .frame: return "AppIconFrame"
        }
    }

    var previewAssetName: String {
        switch self {
        case .brightline: return "IconPreviewBrightline"
        case .emulsion: return "IconPreviewEmulsion"
        case .frame: return "IconPreviewFrame"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .brightline: return "Optical Brightline"
        case .emulsion: return "Emulsion Deck"
        case .frame: return "Koma Frame"
        }
    }

    static var current: KomaAppIcon {
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.alternateIconName == name } ?? .brightline
    }
}

struct AppIconPickerView: View {
    @State private var activeIcon: KomaAppIcon = .current
    @State private var isUpdating = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                ForEach(KomaAppIcon.allCases) { option in
                    let selected = option == activeIcon
                    Button {
                        select(option)
                    } label: {
                        HStack(spacing: 14) {
                            Image(option.previewAssetName)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(1, contentMode: .fit)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .strokeBorder(Color.komaHairline, lineWidth: 0.75)
                                )
                                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)

                            Text(option.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)

                            Spacer(minLength: 8)

                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.komaActive)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdating)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(KomaBackground())
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            activeIcon = .current
        }
        .alert("Could Not Change Icon", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func select(_ option: KomaAppIcon) {
        guard option != activeIcon else { return }
        guard UIApplication.shared.supportsAlternateIcons else { return }

        isUpdating = true
        UIApplication.shared.setAlternateIconName(option.alternateIconName) { error in
            Task { @MainActor in
                isUpdating = false
                if let error {
                    errorMessage = error.localizedDescription
                } else {
                    activeIcon = option
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            }
        }
    }
}
