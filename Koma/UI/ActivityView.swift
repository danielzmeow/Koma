//
//  ActivityView.swift
//  Koma
//
//  Live diagnostic feed of BLE, geotag, Wi-Fi transfer, and Studio events.
//

import SwiftUI
import UIKit

struct ActivityView: View {
    @ObservedObject var logStore: ActivityLogStore
    @State private var copied = false
    @State private var copiedResetTask: Task<Void, Never>?

    private var exportPayload: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let ios = UIDevice.current.systemVersion
        let header = "# Koma \(version) (\(build)) · iOS \(ios) · \(ISO8601DateFormatter().string(from: Date()))"
        return ([header] + logStore.lines).joined(separator: "\n")
    }

    var body: some View {
        ZStack {
            KomaBackground()
            content
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = exportPayload
                    copied = true
                    copiedResetTask?.cancel()
                    copiedResetTask = Task {
                        try? await Task.sleep(for: KomaTiming.copyFeedbackDuration)
                        guard !Task.isCancelled else { return }
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(logStore.lines.isEmpty)
                .accessibilityLabel("Copy Activity Log")

                ShareLink(item: exportPayload) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(logStore.lines.isEmpty)
                .accessibilityLabel("Share Activity Log")

                Button(role: .destructive) {
                    let store = logStore
                    let snapshot = store.clearWithUndo()
                    guard !snapshot.isEmpty else { return }
                    KomaNoticeCenter.shared.showUndo(
                        String(localized: "Activity log cleared")
                    ) {
                        store.restore(snapshot)
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(logStore.lines.isEmpty)
                .accessibilityLabel("Clear Activity Log")
            }
        }
        .onDisappear {
            copiedResetTask?.cancel()
            copiedResetTask = nil
            copied = false
        }
    }

    @ViewBuilder
    private var content: some View {
        if logStore.lines.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No activity yet")
                    .font(.headline)
                Text("Bluetooth, geotag, Wi-Fi transfer, and Studio events will appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(40)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(logStore.lines.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.85))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                        Divider().overlay(Color.komaHairline)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
        }
    }
}
