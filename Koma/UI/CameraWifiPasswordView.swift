//
//  CameraWifiPasswordView.swift
//  Koma
//
//  Dedicated Settings page displaying the camera Wi-Fi hotspot SSID and password.
//

import FujiKit
import SwiftUI
import UIKit

struct CameraWifiPasswordView: View {
    @ObservedObject var transfer: PhotoTransferService

    @State private var revealPassword = false
    @State private var copiedField: CopiedField?
    @State private var copiedResetTask: Task<Void, Never>?

    private enum CopiedField {
        case ssid
        case password
    }

    var body: some View {
        Group {
            if let creds = transfer.activeOrLastWifiCredentials {
                Form {
                    Section {
                        LabeledContent("Network") {
                            HStack(spacing: 8) {
                                Text(creds.ssid)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)

                                Button {
                                    copy(creds.ssid, field: .ssid)
                                } label: {
                                    Image(systemName: copiedField == .ssid ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(copiedField == .ssid ? Color.komaActive : Color.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(copiedField == .ssid ? String(localized: "Copied") : String(localized: "Copy"))
                            }
                        }

                        LabeledContent("Password") {
                            if creds.password.isEmpty {
                                Text("Open Camera AP")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(revealPassword ? creds.password : String(repeating: "•", count: min(creds.password.count, 14)))
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }

                        LabeledContent("Visibility") {
                            Text(creds.hidden ? String(localized: "Hidden") : String(localized: "Visible"))
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(transfer.wifiCredentials != nil ? String(localized: "Active Camera Hotspot") : String(localized: "Last Camera Hotspot"))
                    } footer: {
                        Text("Use these credentials to join the camera hotspot manually in Settings if automatic connection fails.")
                    }

                    if !creds.password.isEmpty {
                        Section {
                            Button {
                                revealPassword.toggle()
                            } label: {
                                Label(
                                    revealPassword ? String(localized: "Hide Password") : String(localized: "Show Password"),
                                    systemImage: revealPassword ? "eye.slash" : "eye"
                                )
                            }

                            Button {
                                copy(creds.password, field: .password)
                            } label: {
                                Label(
                                    copiedField == .password ? String(localized: "Copied") : String(localized: "Copy Password"),
                                    systemImage: copiedField == .password ? "checkmark" : "doc.on.doc"
                                )
                            }
                        }
                    }

                    if transfer.wifiCredentials == nil {
                        Section {
                            Button("Clear Credentials", role: .destructive) {
                                revealPassword = false
                                transfer.clearLastWifiCredentials()
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(KomaBackground())
            } else {
                ZStack {
                    KomaBackground()

                    VStack(spacing: 10) {
                        Image(systemName: "wifi")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No Wi-Fi Credentials Yet")
                            .font(.headline)
                        Text("Wake camera Wi-Fi from Transfer to view the camera hotspot name and password here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(40)
                }
            }
        }
        .navigationTitle("Camera Wi-Fi")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: transfer.activeOrLastWifiCredentials) {
            revealPassword = false
        }
        .onDisappear {
            copiedResetTask?.cancel()
            copiedResetTask = nil
            copiedField = nil
        }
    }

    private func copy(_ value: String, field: CopiedField) {
        UIPasteboard.general.string = value
        copiedField = field
        copiedResetTask?.cancel()
        copiedResetTask = Task {
            try? await Task.sleep(for: KomaTiming.copyFeedbackDuration)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if copiedField == field {
                    copiedField = nil
                }
            }
        }
    }
}
