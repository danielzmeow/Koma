//
//  ActivityView.swift
//  Koko
//
//  The "Activity" tab: a live feed of connection + geotag events. Handy on real
//  hardware to confirm the handshake and coordinate pushes.
//

import SwiftUI

struct ActivityView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            ZStack {
                KokoBackground()
                content
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.large)
        }
        .preferredColorScheme(.dark)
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
                Text("Connection and geotag events will appear here.")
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
                            .foregroundStyle(.white.opacity(0.85))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                        Divider().overlay(Color.kokoHairline)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
        }
    }
}
