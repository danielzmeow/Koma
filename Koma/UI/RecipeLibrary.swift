import SwiftUI
import PhotosUI
import FujiKit
import UniformTypeIdentifiers

/// Compact overflow menu (`⋯`) for secondary recipe actions so recipe cards stay uncluttered.
struct RecipeActionMenu: View {
    @ObservedObject var studio: CameraStudioService
    let recipe: Recipe
    var compact: Bool = false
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
                .font(.system(size: compact ? 13 : 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, compact ? 13 : 16)
                .padding(.trailing, compact ? 11 : 14)
                .frame(width: compact ? 38 : 44, height: compact ? 38 : 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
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
