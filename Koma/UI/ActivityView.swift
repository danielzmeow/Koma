//
//  ActivityView.swift
//  Koma
//
//  Live diagnostic feed of BLE, geotag, Wi-Fi transfer, and Studio events.
//

import SwiftUI

struct ActivityView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            KomaBackground()
            content
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var content: some View {
        if model.logLines.isEmpty {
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
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.logLines.enumerated().reversed()), id: \.offset) { _, line in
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
