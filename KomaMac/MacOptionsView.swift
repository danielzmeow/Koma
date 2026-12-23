//
//  MacOptionsView.swift
//  KomaMac
//
//  Native macOS Settings scene for import preferences, library location,
//  and manifest history maintenance.
//

import SwiftUI

typealias MacOptionsView = MacSettingsView

struct MacSettingsView: View {
    @ObservedObject var transfer: PhotoTransferService
    @State private var confirmingClearHistory = false
    @State private var statusMessage: String?

    var body: some View {
        Form {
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

            Section("Library") {
                LabeledContent("Folder") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Koma Library")
                            .fontWeight(.medium)
                        Text(PhotoTransferService.libraryRoot.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }

                HStack {
                    Button("Reveal in Finder") {
                        MacLibraryActions.revealRoot()
                    }
                    .buttonStyle(.bordered)

                    Button("Reload Library") {
                        transfer.reloadLibrary()
                        statusMessage = String(localized: "Library reloaded.")
                    }
                    .buttonStyle(.bordered)
                }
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
                    .buttonStyle(.bordered)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(Color.komaActive)
                }
            } header: {
                Text("Maintenance")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog(
            "Clear Imported History?",
            isPresented: $confirmingClearHistory,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                clearImportedHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Koma's import manifests inside Koma Library so files can be imported again. Your photo files will not be deleted.")
        }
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
                statusMessage = count == 0
                    ? String(localized: "No import history found.")
                    : String(localized: "Cleared import history for \(count) day folder(s).")
            }
        }
    }
}
