//
//  SupportedDevicesView.swift
//  Koma
//
//  Fujifilm X & GFX camera catalog.
//

import SwiftUI

struct SupportedDevicesView: View {
    var body: some View {
        Form {
            Section {
                Text("Koma is built exclusively for Fujifilm X and GFX cameras — combining background BLE GPS geotagging, Wi-Fi & USB-C photo transfer, EXIF film-simulation analytics, BLE settings backups, and USB-C recipe & RAW conversion tools.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(SupportedDevices.all) { entry in
                Section {
                    ForEach(entry.models, id: \.self) { model in
                        Label(model, systemImage: "camera")
                    }
                } header: {
                    Text("Fujifilm — \(entry.family)")
                } footer: {
                    Text(entry.note)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(KomaBackground())
        .navigationTitle("Supported Cameras")
    }
}
