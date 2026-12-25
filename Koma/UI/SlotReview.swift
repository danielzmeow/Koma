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
        let canApply = studio.isUSBConnected && !studio.isWorkingOnSlots && !diff.identical && !diff.slots.isEmpty

        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("Review Changes")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                reviewSections(diff: diff)
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480, height: 460)
        #else
        NavigationStack {
            List {
                reviewSections(diff: diff)
            }
            .navigationTitle("Review Changes")
            .navigationBarTitleDisplayMode(.inline)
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
                    .disabled(!canApply)
                }
            }
        }
        .presentationSizing(.form)
        #endif
    }

    @ViewBuilder
    private func reviewSections(diff: PairwiseSlotDiff) -> some View {
        Section {
            Label("Current slots will be backed up before writing.", systemImage: "externaldrive.badge.timemachine")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        if case .restore(let backup) = change.operation {
            Section("Restore backup") {
                LabeledContent("Camera", value: backup.model)
                LabeledContent("Timestamp") {
                    Text(backup.at)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }

        ForEach(diff.slots, id: \.slot) { slot in
            Section("C\(slot.slot) · \(slot.beforeName) → \(slot.afterName)") {
                if slot.identical {
                    Text("No changes")
                        .foregroundStyle(.secondary)
                }
                ForEach(slot.changes, id: \.field) { field in
                    LabeledContent(field.field.replacingOccurrences(of: "_", with: " ").capitalized) {
                        Text("\(field.before) → \(field.after)")
                            .monospacedDigit()
                    }
                }
            }
        }
    }
}
