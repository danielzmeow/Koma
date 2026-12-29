//
//  MacOptionsView.swift
//  KomaMac
//
//  Native macOS Settings scene for App Icon selection, import preferences,
//  library location, and manifest history maintenance.
//

import AppKit
import SwiftUI

// MARK: - macOS App Icon Switcher

enum MacAppIcon: String, CaseIterable, Identifiable {
    case brightline
    case emulsion
    case frame

    private static let defaultsKey = "KomaMac.selectedAppIcon"

    var id: String { rawValue }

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

    static var saved: MacAppIcon {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let icon = MacAppIcon(rawValue: raw) else {
            return .brightline
        }
        return icon
    }

    @MainActor
    static func applySaved() {
        apply(saved)
    }

    @MainActor
    static func select(_ icon: MacAppIcon) {
        UserDefaults.standard.set(icon.rawValue, forKey: defaultsKey)
        apply(icon)
    }

    @MainActor
    static func apply(_ icon: MacAppIcon) {
        if icon == .brightline {
            NSApplication.shared.applicationIconImage = nil
            return
        }
        guard let source = NSImage(named: icon.previewAssetName) else { return }
        NSApplication.shared.applicationIconImage = makeDockIcon(from: source)
    }

    /// Renders a 512×512 macOS Dock icon with standard squircle inset & soft shadow
    /// so alternate icons match native macOS Dock icon proportions.
    private static func makeDockIcon(from source: NSImage) -> NSImage {
        let canvas: CGFloat = 512
        let inset: CGFloat = 50
        let iconRect = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)
        let cornerRadius: CGFloat = iconRect.width * 0.2237

        let result = NSImage(size: NSSize(width: canvas, height: canvas))
        result.lockFocus()
        defer { result.unlockFocus() }

        NSGraphicsContext.current?.imageInterpolation = .high

        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowBlurRadius = 18
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.set()

        let clipPath = NSBezierPath(roundedRect: iconRect, xRadius: cornerRadius, yRadius: cornerRadius)
        NSColor.clear.setFill()
        clipPath.fill()

        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        source.draw(
            in: iconRect,
            from: NSRect(origin: .zero, size: source.size),
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        return result
    }
}

typealias MacOptionsView = MacSettingsView

struct MacSettingsView: View {
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var studio: CameraStudioService
    @State private var selectedIcon: MacAppIcon = .saved
    @State private var confirmingClearHistory = false
    @State private var libraryReloaded = false
    @State private var reloadFeedbackTask: Task<Void, Never>?
    @State private var maintenanceFeedback: String?
    @State private var maintenanceFeedbackTask: Task<Void, Never>?

    var body: some View {
        Form {
            Section("App Icon") {
                HStack(spacing: 12) {
                    ForEach(MacAppIcon.allCases) { option in
                        let isSelected = option == selectedIcon
                        Button {
                            withAnimation(KomaMacMotion.filter) {
                                selectedIcon = option
                            }
                            MacAppIcon.select(option)
                        } label: {
                            VStack(spacing: 8) {
                                Image(option.previewAssetName)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(1, contentMode: .fit)
                                    .frame(width: 60, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? Color.komaPrimaryButtonBg : Color.komaHairline,
                                                lineWidth: isSelected ? 2 : 0.75
                                            )
                                    }
                                    .shadow(color: .black.opacity(0.14), radius: 5, y: 2)

                                HStack(spacing: 4) {
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(Color.komaActive)
                                    }
                                    Text(option.title)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 6)
                            .background(
                                isSelected ? Color.komaMacWell : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                Picker("Import Limit", selection: Binding(
                    get: { transfer.lastCountLimit ?? 0 },
                    set: { transfer.lastCountLimit = ($0 == 0) ? nil : $0 }
                )) {
                    Text("Recent 30").tag(30)
                    Text("Recent 100").tag(100)
                    Text("All Photos").tag(0)
                }

                Toggle("Include RAW files", isOn: $transfer.includeRAW)
                Toggle("Include movies", isOn: $transfer.includeMovies)
            } header: {
                Text("Import & Transfer")
            } footer: {
                Text("Applies to Photos Library scans, camera listings, and folder imports. Choose All Photos to scan your entire Apple Photos Library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("iCloud") {
                if !CloudKitRecipeSyncService.supportsRecipeSync {
                    Label("Recipes are stored on this Mac. This build does not include iCloud sync.", systemImage: "icloud.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Toggle("Recipe Sync", isOn: Binding(
                        get: { studio.isICloudSyncEnabled },
                        set: { studio.setICloudSyncEnabled($0) }
                    ))

                    if studio.isICloudSyncEnabled {
                        HStack(spacing: 8) {
                            if studio.recipeSyncStatus.isSyncing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: studio.recipeSyncStatus.symbolName)
                                    .foregroundStyle(studio.recipeSyncStatus.isWarning ? Color.komaWaiting : Color.komaActive)
                            }
                            Text(studio.recipeSyncStatus.shortStatusText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Button("Sync Now") {
                                studio.syncRecipesNow()
                            }
                            .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                            .disabled(studio.recipeSyncStatus.isSyncing)
                        }
                    }
                }
            }

            Section("Library") {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Koma Library")
                            .fontWeight(.medium)
                        Text(displayLibraryPath)
                            .font(KomaMacFont.mono(11))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal in Finder") {
                        MacLibraryActions.revealRoot()
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))

                    Button("Reload") {
                        transfer.reloadLibrary()
                        showLibraryReloadedFeedback()
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))

                    if libraryReloaded {
                        Label("Reloaded", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.komaActive)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import History")
                            .fontWeight(.medium)
                        Text("Clears import manifests so previously transferred files can be re-imported without deleting photos.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button("Clear Imported History", role: .destructive) {
                        confirmingClearHistory = true
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                }

                if let maintenanceFeedback {
                    Text(maintenanceFeedback)
                        .font(.caption)
                        .foregroundStyle(Color.komaActive)
                        .transition(.opacity)
                }
            } header: {
                Text("Maintenance")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.komaMacCanvas)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            selectedIcon = .saved
        }
        .onDisappear {
            reloadFeedbackTask?.cancel()
            maintenanceFeedbackTask?.cancel()
        }
        .alert("Clear Imported History?", isPresented: $confirmingClearHistory) {
            Button("Clear History", role: .destructive) {
                clearImportedHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Koma's import manifests inside Koma Library so files can be imported again. Your photo files will not be deleted.")
        }
    }

    private var displayLibraryPath: String {
        let path = PhotoTransferService.libraryRoot.path
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let realHome = String(cString: dir)
            if path.hasPrefix(realHome) {
                return "~" + path.dropFirst(realHome.count)
            }
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func clearImportedHistory() {
        let root = PhotoTransferService.libraryRoot
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var removed = 0
            if let folders = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for folder in folders {
                    guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let manifest = folder.appendingPathComponent("manifest.json")
                    if fm.fileExists(atPath: manifest.path) {
                        try? fm.removeItem(at: manifest)
                        removed += 1
                    }
                }
            }
            let count = removed
            await MainActor.run {
                transfer.reloadLibrary()
                showMaintenanceFeedback(
                    count == 0
                        ? String(localized: "No import history found.")
                        : String(localized: "Cleared import history for \(count) day folder(s).")
                )
            }
        }
    }

    private func showLibraryReloadedFeedback() {
        reloadFeedbackTask?.cancel()
        withAnimation(KomaMacMotion.micro) {
            libraryReloaded = true
        }
        reloadFeedbackTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.8))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(KomaMacMotion.micro) {
                    libraryReloaded = false
                }
            }
        }
    }

    private func showMaintenanceFeedback(_ message: String) {
        maintenanceFeedbackTask?.cancel()
        withAnimation(KomaMacMotion.micro) {
            maintenanceFeedback = message
        }
        maintenanceFeedbackTask = Task {
            do {
                try await Task.sleep(for: .seconds(3.5))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(KomaMacMotion.micro) {
                    maintenanceFeedback = nil
                }
            }
        }
    }
}
