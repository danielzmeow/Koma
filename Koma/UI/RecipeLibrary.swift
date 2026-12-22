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

struct RecipeTools: View {
    @ObservedObject var studio: CameraStudioService
    let recipe: Recipe
    @State private var picking: PhotosPickerItem?
    @State private var category = ""
    @State private var editing = false
    @State private var exporting = false
    @State private var error: String?
    private var note: RecipeNote { studio.notes[recipe] ?? RecipeNote() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data = note.cover, let image = UIImage(data: data) {
                Color.clear.frame(height: 122).overlay {
                    Image(uiImage: image).resizable().scaledToFill()
                }.clipShape(RoundedRectangle(cornerRadius: 12))
            }
            HStack(spacing: 18) {
                Button {
                    var updated = note
                    updated.favorite.toggle()
                    studio.saveNote(updated, for: recipe)
                } label: {
                    Image(systemName: note.favorite ? "heart.fill" : "heart")
                        .foregroundStyle(note.favorite ? Color.red : .secondary)
                }.accessibilityLabel("Favorite")
                Button {
                    category = note.category
                    editing = true
                } label: {
                    Label(note.category.isEmpty ? String(localized: "Category") : note.category, systemImage: "tag")
                        .lineLimit(1)
                }
                Spacer()
                PhotosPicker(selection: $picking, matching: .images) {
                    Image(systemName: "photo.badge.plus")
                }.accessibilityLabel("Choose cover")
                if note.cover != nil {
                    Button {
                        var updated = note
                        updated.cover = nil
                        studio.saveNote(updated, for: recipe)
                    } label: { Image(systemName: "photo.badge.minus") }.accessibilityLabel("Remove cover")
                }
                Button { exporting = true } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Export recipe")
            }.font(.subheadline).foregroundStyle(.secondary).buttonStyle(.plain)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .alert("Category", isPresented: $editing) {
            TextField("Category", text: $category)
            Button("Save") {
                var updated = note
                updated.category = category.trimmingCharacters(in: .whitespacesAndNewlines)
                studio.saveNote(updated, for: recipe)
            }
            Button("Cancel", role: .cancel) {}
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
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .fileExporter(isPresented: $exporting, document: RecipeDocument([recipe]), contentType: .json,
                      defaultFilename: recipe.name) { result in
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
                Section {
                    Button {
                        studio.apply(change)
                        dismiss()
                    } label: {
                        if case .restore = change.operation { Text("Restore Backup") }
                        else { Text("Write to Camera") }
                    }
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots || diff.identical || diff.slots.isEmpty)
                } footer: {
                    Text("Current slots will be backed up before writing.")
                }
            }
            .navigationTitle("Review Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
