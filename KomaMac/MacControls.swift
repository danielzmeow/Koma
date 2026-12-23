//
//  MacControls.swift
//  KomaMac
//
//  Shared HIG-native macOS controls, section headers, status indicators, and
//  Finder actions used across the KomaMac windows.
//

import AppKit
import SwiftUI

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
            .frame(height: 28)
            .background(
                backgroundStyle,
                in: Capsule()
            )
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
        return Color.komaSurface
    }

    private var borderColor: Color {
        if isFocused { return Color.accentColor }
        if isSelected { return Color.clear }
        return isHovered ? Color.primary.opacity(0.22) : Color.komaHairline
    }
}

struct MacStatusLED: View {
    let tint: Color
    let label: String
    var isBusy: Bool = false

    var body: some View {
        HStack(spacing: 7) {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
            }
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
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
                .font(.headline)
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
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
