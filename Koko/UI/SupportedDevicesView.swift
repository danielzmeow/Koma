//
//  SupportedDevicesView.swift
//  Koko
//
//  A read-only, brand-grouped list of the cameras Koko can geotag. Driven by
//  the SupportedDevices catalog so it always matches what the app supports.
//

import SwiftUI

struct SupportedDevicesView: View {
    var body: some View {
        Form {
            Section {
                Text("Koko feeds your phone's GPS to these cameras over Bluetooth so every photo is geotagged. Any model in the same family with Bluetooth location tagging should also work.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(SupportedDevices.all) { entry in
                Section {
                    ForEach(entry.models, id: \.self) { model in
                        Label {
                            Text(model)
                        } icon: {
                            Image(systemName: entry.brand.symbolName)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("\(entry.brand.displayName) — \(entry.family)")
                } footer: {
                    Text(entry.note)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(KokoBackground())
        .navigationTitle("Supported Cameras")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }
}
