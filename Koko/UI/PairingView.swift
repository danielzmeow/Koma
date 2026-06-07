//
//  PairingView.swift
//  Koko
//
//  Scans for nearby Fujifilm cameras and lets the user pair one. This is the
//  only screen that requires interaction — afterwards everything is automatic.
//

import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                KokoBackground()
                content
            }
            .navigationTitle("Pair a Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { model.beginPairing() }
            .onDisappear { model.endPairing() }
            .onChange(of: model.camera.pairedCamera) { newValue in
                if newValue != nil { dismiss() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.camera.discoveredCameras.isEmpty {
            VStack(spacing: 16) {
                ProgressView()
                Text("Searching for cameras…")
                    .font(.headline)
                Text("Make sure your camera's Bluetooth is on and it is in pairing/registration mode.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(model.camera.discoveredCameras) { camera in
                        Button {
                            model.pair(with: camera)
                        } label: {
                            HStack {
                                Image(systemName: camera.brand.symbolName)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(camera.displayName).font(.headline)
                                    Text(camera.brand.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                signalIcon(camera.rssi)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(cornerRadius: 18)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
        }
    }

    private func signalIcon(_ rssi: Int) -> some View {
        let strength: String
        switch rssi {
        case ..<(-85): strength = "cellularbars"
        default: strength = "cellularbars"
        }
        return Image(systemName: strength)
            .foregroundStyle(.secondary)
            .font(.caption)
    }
}
