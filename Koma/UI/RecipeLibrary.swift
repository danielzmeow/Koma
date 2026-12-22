import SwiftUI
import PhotosUI
import FujiKit
import UniformTypeIdentifiers

struct RecipeNote: Codable {
    var favorite = false
    var category = ""
    var cover: Data?
}

struct RecipeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let recipes: [Recipe]

    init(_ recipes: [Recipe]) { self.recipes = recipes }

    init(configuration: ReadConfiguration) throws {
        recipes = try JSONDecoder().decode([Recipe].self, from: configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try FileWrapper(regularFileWithContents: encoder.encode(recipes))
    }
}

/// Compact overflow menu (`⋯`) for secondary recipe actions so recipe cards stay uncluttered.
struct RecipeActionMenu: View {
    @ObservedObject var studio: CameraStudioService
    let recipe: Recipe
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var picking: PhotosPickerItem?
    @State private var showingPhotoPicker = false
    @State private var category = ""
    @State private var editingCategory = false
    @State private var exporting = false
    @State private var error: String?

    private var note: RecipeNote { studio.notes[recipe] ?? RecipeNote() }

    var body: some View {
        Menu {
            Button(action: onEdit) {
                Label("Edit Recipe", systemImage: "pencil")
            }

            Button {
                var updated = note
                updated.favorite.toggle()
                studio.saveNote(updated, for: recipe)
            } label: {
                Label(
                    note.favorite ? String(localized: "Remove Favorite") : String(localized: "Favorite"),
                    systemImage: note.favorite ? "heart.slash" : "heart"
                )
            }

            Button {
                category = note.category
                editingCategory = true
            } label: {
                Label(
                    note.category.isEmpty ? String(localized: "Add Category") : String(localized: "Edit Category"),
                    systemImage: "tag"
                )
            }

            Button {
                showingPhotoPicker = true
            } label: {
                Label(
                    note.cover == nil ? String(localized: "Add Cover Photo") : String(localized: "Change Cover Photo"),
                    systemImage: "photo"
                )
            }

            if note.cover != nil {
                Button {
                    var updated = note
                    updated.cover = nil
                    studio.saveNote(updated, for: recipe)
                } label: {
                    Label("Remove Cover", systemImage: "photo.badge.minus")
                }
            }

            Divider()

            Button {
                withAnimation(.smooth(duration: 0.28)) {
                    studio.duplicateRecipe(recipe)
                }
            } label: {
                Label("Duplicate", systemImage: "doc.on.doc")
            }

            Button {
                exporting = true
            } label: {
                Label("Export JSON", systemImage: "square.and.arrow.up")
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("Delete Recipe", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .komaGlassCircle(interactive: true)
                .contentShape(Circle())
        }
        .accessibilityLabel(String(localized: "Recipe Actions"))
        .photosPicker(isPresented: $showingPhotoPicker, selection: $picking, matching: .images)
        .alert("Category", isPresented: $editingCategory) {
            TextField("Category", text: $category)
            Button("Save") {
                var updated = note
                updated.category = category.trimmingCharacters(in: .whitespacesAndNewlines)
                studio.saveNote(updated, for: recipe)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            String(localized: "Recipe Error"),
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            if let error { Text(error) }
        }
        .task(id: picking) {
            guard let picking else { return }
            do {
                guard let data = try await picking.loadTransferable(type: Data.self),
                      let image = UIImage(data: data),
                      let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 800, height: 800)),
                      let cover = thumbnail.jpegData(compressionQuality: 0.82) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try Task.checkCancellation()
                var updated = note
                updated.cover = cover
                studio.saveNote(updated, for: recipe)
                error = nil
                self.picking = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .fileExporter(
            isPresented: $exporting,
            document: RecipeDocument([recipe]),
            contentType: .json,
            defaultFilename: recipe.name
        ) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
    }
}

struct SlotChange: Identifiable {
    enum Operation {
        case write(Recipe, Int)
        case restore(SlotBackup)
    }
    let id = UUID()
    let operation: Operation

    var targets: [SlotFields] {
        switch operation {
        case .write(let recipe, let slot): [SlotFields(slot: slot, recipe: recipe)]
        case .restore(let backup): backup.slots.map(SlotFields.init(snapshot:))
        }
    }
}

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
                    Button {
                        studio.apply(change)
                        dismiss()
                    } label: {
                        HStack {
                            Spacer()
                            if case .restore = change.operation {
                                Label("Restore Backup", systemImage: "arrow.counterclockwise")
                            } else {
                                Label("Write to Camera", systemImage: "square.and.arrow.down")
                            }
                            Spacer()
                        }
                        .font(.headline)
                    }
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots || diff.identical || diff.slots.isEmpty)
                } footer: {
                    Text("Current slots will be backed up before writing.")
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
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
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots || diff.identical || diff.slots.isEmpty)
                }
            }
        }
    }
}
