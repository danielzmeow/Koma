//
//  SlotReview.swift
//  Koma
//
//  Read-back diff confirmation before writing a recipe or restoring a backup
//  to a camera's C1–C7 slots. Shared by iOS and macOS.
//

import FujiKit
import SwiftUI

struct SlotReview: View {
    @ObservedObject var studio: CameraStudioService
    let change: SlotChange
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let diff = SlotDiff.compare(before: studio.cameraSlots.map(SlotFields.init(snapshot:)),
                                    after: change.targets, sourceA: "Camera", sourceB: "Proposed")
        NavigationStack {
            List {
                Section {
                    Label("Current slots will be backed up before writing.", systemImage: "externaldrive.badge.timemachine")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if case .restore(let backup) = change.operation {
                    Section("Restore backup") {
                        Text(backup.model)
                        Text(backup.at).font(.caption.monospacedDigit())
                    }
                }
                ForEach(diff.slots, id: \.slot) { slot in
                    Section("C\(slot.slot) · \(slot.beforeName) → \(slot.afterName)") {
                        if slot.identical { Text("No changes") }
                        ForEach(slot.changes, id: \.field) { field in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(field.field.replacingOccurrences(of: "_", with: " ").capitalized).font(.caption).foregroundStyle(.secondary)
                                Text("\(field.before) → \(field.after)")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Review Changes")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        studio.apply(change)
                        dismiss()
                    } label: {
                        if case .restore = change.operation {
                            Text("Restore")
                        } else {
                            Text("Write")
                        }
                    }
                    .fontWeight(.semibold)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots || diff.identical || diff.slots.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 380, idealHeight: 500)
        #endif
        .presentationSizing(.form)
    }
}
