//
//  MacStudioView.swift
//  KomaMac
//
//  Native macOS Studio workspaces sharing one USB RAW CONV. session:
//   - MacRecipesView: C1–C7 hardware rack, uncluttered recipe cards & Recipe Inspector
//   - MacRawLabView: Unified toolbar, darkroom split workbench & pure render controls
//   - MacFilmStatsView: Auto-scanned Koma Library film simulation analytics
//

import AppKit
import FujiKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. Recipes Workspace

private struct EditingRecipeItem: Identifiable {
    let id = UUID()
    let recipe: Recipe
}

struct MacRecipesView: View {
    @ObservedObject var studio: CameraStudioService
    @Bindable var commands: MacAppCommandsState
    let onRequestStudioConnect: () -> Void

    @State private var showingNewRecipe = false
    @State private var editingRecipe: EditingRecipeItem?
    @State private var selectedRecipe: Recipe?
    @State private var showingImportPicker = false
    @State private var showingExporter = false
    @State private var exportDocument = RecipeDocument([])
    @State private var exportFilename = "recipes"
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var selectedEmulsion: FilmSimulation? = nil
    @State private var selectedCategory: String? = nil
    @State private var change: SlotChange?
    @State private var inspectedSlot: SlotFields?
    @State private var coverTarget: Recipe?
    @State private var categoryTarget: Recipe?
    @State private var categoryDraft = ""
    @State private var showingCategoryEditor = false

    private var availableEmulsions: [FilmSimulation] {
        Array(Set(studio.recipes.map(\.filmSim))).sorted { $0.rawValue < $1.rawValue }
    }

    private var categories: [String] {
        Set(studio.notes.values.map(\.category).filter { !$0.isEmpty }).sorted()
    }

    private var visibleRecipes: [Recipe] {
        studio.recipes.filter { recipe in
            let note = studio.notes[recipe] ?? RecipeNote()
            let matchesFavorite = !favoritesOnly || note.favorite
            let matchesEmulsion = selectedEmulsion == nil || recipe.filmSim == selectedEmulsion
            let matchesCategory = selectedCategory == nil || selectedCategory == note.category
            let matchesSearch = searchText.isEmpty || [recipe.name, recipe.filmSim.rawValue, note.category, recipe.why]
                .contains { $0.localizedCaseInsensitiveContains(searchText) }
            return matchesFavorite && matchesEmulsion && matchesCategory && matchesSearch
        }
    }

    private var inspectedRecipe: Recipe? {
        if let selectedRecipe, studio.recipes.contains(selectedRecipe) {
            return selectedRecipe
        }
        return visibleRecipes.first ?? studio.recipes.first
    }

    private var recipesSubtitle: String {
        if let activity = studio.activeUSBActivity {
            return activity.shortLabel
        }
        if let badge = studio.sharedUSBBadgeLabel {
            return badge
        }
        return String(localized: "\(studio.recipes.count) recipes")
    }

    private func matchingCameraSlot(for recipe: Recipe) -> Int? {
        let target = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return nil }
        for snap in studio.cameraSlots {
            let fields = SlotFields(snapshot: snap)
            if fields.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target {
                return fields.slot
            }
        }
        return nil
    }

    var body: some View {
        MacTrailingInspectorLayout(
            isPresented: commands.isRecipeInspectorPresented,
            minWidth: 300,
            idealWidth: 332,
            maxWidth: 400
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !studio.cameraSlots.isEmpty {
                        cameraSlotsSection
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    filterBar

                    if visibleRecipes.isEmpty {
                        emptyRecipesView
                            .transition(.opacity)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 250, maximum: 330), spacing: 14)],
                            spacing: 14
                        ) {
                            ForEach(visibleRecipes, id: \.self) { recipe in
                                recipeCard(recipe)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .animation(KomaMacMotion.panel, value: studio.isConnectingUSB)
                .animation(KomaMacMotion.panel, value: studio.isUSBConnected)
                .animation(KomaMacMotion.panel, value: studio.cameraSlots.count)
                .animation(KomaMacMotion.filter, value: visibleRecipes)
                .animation(KomaMacMotion.filter, value: favoritesOnly)
            }
            .scrollContentBackground(.hidden)
            .background(Color.komaMacCanvas)
        } inspector: {
            recipeInspectorPane
        }
        .navigationTitle("Recipes")
        .navigationSubtitle(recipesSubtitle)
        .searchable(
            text: $searchText,
            placement: .toolbar,
            prompt: "Search recipes or film simulation"
        )
        .toolbar { toolbarContent }
        .onAppear {
            if selectedRecipe == nil {
                selectedRecipe = studio.recipes.first
            }
            if commands.pendingNewRecipe {
                commands.pendingNewRecipe = false
                showingNewRecipe = true
            }
        }
        .onChange(of: commands.pendingNewRecipe) { _, pending in
            guard pending else { return }
            commands.pendingNewRecipe = false
            showingNewRecipe = true
        }
        .sheet(isPresented: $showingNewRecipe) {
            RecipeEditorSheet { recipe in
                studio.addRecipe(recipe)
                selectedRecipe = recipe
            }
        }
        .sheet(item: $editingRecipe) { item in
            RecipeEditorSheet(existing: item.recipe) { updated in
                studio.updateRecipe(item.recipe, with: updated)
                selectedRecipe = updated
            }
        }
        .sheet(item: $change) { pending in
            SlotReview(studio: studio, change: pending)
        }
        .sheet(isPresented: $showingCategoryEditor) {
            categoryEditorSheet
        }
        .fileImporter(
            isPresented: $showingImportPicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { studio.importRecipes(from: url) }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: Binding(
                get: { coverTarget != nil },
                set: { if !$0 { coverTarget = nil } }
            ),
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            guard let recipe = coverTarget else { return }
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let cover = CoverImageProcessor.prepareCoverData(from: url) {
                    var updated = studio.notes[recipe] ?? RecipeNote()
                    updated.cover = cover
                    studio.saveNote(updated, for: recipe)
                } else {
                    KomaNoticeCenter.shared.showError(String(localized: "Unable to read the selected cover image."))
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
            }
            coverTarget = nil
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: exportFilename
        ) { result in
            if case .failure(let error) = result {
                KomaNoticeCenter.shared.showError(error.localizedDescription)
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if studio.isUSBConnected && studio.lastLiveSnapshot != nil {
                Button {
                    studio.undoLiveLook()
                } label: {
                    Label("Undo C0", systemImage: "arrow.uturn.backward")
                }
                .help("Restore previous live C0 camera settings")
                .disabled(studio.isUSBBusy)
            }

            Button {
                showingImportPicker = true
            } label: {
                Label("Import JSON", systemImage: "square.and.arrow.down")
            }
            .help("Import recipes from a JSON file")

            Button {
                showingNewRecipe = true
            } label: {
                Label("New Recipe", systemImage: "plus")
            }
            .help("Create a new film recipe (⌘N)")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                commands.isRecipeInspectorPresented.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Toggle Recipe Inspector (⌥⌘I)")
        }
    }

    // MARK: - Recipe Inspector (Full 12 Parameters + Studio Push Actions)

    @ViewBuilder
    private var recipeInspectorPane: some View {
        ZStack {
            if let recipe = inspectedRecipe {
                recipeInspectorContent(recipe)
                    .id(recipe)
            } else {
                ContentUnavailableView(
                    "No Recipe Selected",
                    systemImage: "slider.horizontal.3",
                    description: Text("Select a recipe card to inspect its Fujifilm parameters or write it to C1–C7.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id("empty")
            }
        }
        .background(Color.komaMacPaper)
    }

    private func recipeInspectorContent(_ recipe: Recipe) -> some View {
        let note = studio.notes[recipe] ?? RecipeNote()
        let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
        let canPush = studio.isUSBConnected && !studio.isUSBBusy
        let slotNum = matchingCameraSlot(for: recipe)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let data = note.cover, let image = KomaImage(data: data) {
                    Image(komaImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 140)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(swatch.code)
                            .font(KomaMacFont.mono(10, bold: true))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(swatch.color, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                        Text(recipe.filmSim.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Spacer()

                        if let slotNum {
                            MacModeTag(text: "ON C\(slotNum)", tone: .studio)
                        }

                        Button {
                            var updated = note
                            updated.favorite.toggle()
                            studio.saveNote(updated, for: recipe)
                        } label: {
                            Image(systemName: note.favorite ? "heart.fill" : "heart")
                                .foregroundStyle(note.favorite ? Color.red : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(note.favorite ? "Remove Favorite" : "Favorite")
                    }

                    Text(recipe.name)
                        .font(KomaMacFont.display(20, weight: .semibold))
                        .foregroundStyle(.primary)

                    if !note.category.isEmpty {
                        KomaTagPill(text: note.category, color: .accentColor, icon: "tag.fill")
                    }

                    if !recipe.why.isEmpty {
                        Text(recipe.why)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider().overlay(Color.komaHairline)

                VStack(alignment: .leading, spacing: 8) {
                    Text("PARAMETERS")
                        .font(KomaMacFont.mono(9.5, bold: true))
                        .foregroundStyle(.tertiary)

                    VStack(spacing: 0) {
                        inspectorRow("Film Simulation", recipe.filmSim.rawValue)
                        inspectorDivider
                        inspectorRow("Dynamic Range", recipe.dynamicRange.rawValue)
                        inspectorDivider
                        inspectorRow("White Balance", whiteBalanceLabel(recipe))
                        inspectorDivider
                        inspectorRow("WB Shift", "R\(PhotoFormatting.signedHalf(recipe.wbShiftR)) B\(PhotoFormatting.signedHalf(recipe.wbShiftB))")
                        inspectorDivider
                        inspectorRow("Grain Effect", recipe.grain.rawValue)
                        inspectorDivider
                        inspectorRow("Color Chrome", recipe.colorChrome.rawValue)
                        inspectorDivider
                        inspectorRow("Chrome FX Blue", recipe.colorChromeFxBlue.rawValue)
                        inspectorDivider
                        inspectorRow("Highlight / Shadow", "H\(Self.signedHalf(recipe.highlight)) / S\(Self.signedHalf(recipe.shadow))")
                        inspectorDivider
                        inspectorRow("Color / Sharpness", "\(Self.signedHalf(Double(recipe.color))) / \(Self.signedHalf(Double(recipe.sharpness)))")
                        inspectorDivider
                        inspectorRow("High ISO NR / Clarity", "\(PhotoFormatting.signedHalf(recipe.noiseReduction)) / \(Self.signedHalf(Double(recipe.clarity)))")
                    }
                    .background(Color.komaMacCanvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.komaHairline, lineWidth: 1)
                    }
                }

                Divider().overlay(Color.komaHairline)

                if studio.isUSBConnected {
                    VStack(spacing: 8) {
                        ZStack {
                            Label("Load into C1–C7", systemImage: "square.and.arrow.down.on.square")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.komaPrimaryButtonFg)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .background(
                                    Color.komaPrimaryButtonBg.opacity(canPush ? 1.0 : 0.35),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .allowsHitTesting(false)

                            Menu {
                                ForEach(1...7, id: \.self) { slot in
                                    Button("Load into C\(slot)") {
                                        change = SlotChange(operation: .write(recipe, slot))
                                    }
                                }
                            } label: {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .opacity(0.015)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .disabled(!canPush)

                        Button {
                            studio.applyLiveLook(recipe)
                        } label: {
                            Label("Try Live (C0)", systemImage: "dial.medium")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(KomaMacSubtleButtonStyle())
                        .disabled(!canPush)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect your camera in USB RAW CONV. mode to load onto C1–C7 or preview live.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            onRequestStudioConnect()
                        } label: {
                            Label("Connect RAW Conv.", systemImage: "cable.connector")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(KomaMacInkButtonStyle(compact: true))
                        .disabled(studio.isUSBBusy)
                    }
                    .padding(10)
                    .background(Color.komaMacWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                HStack(spacing: 8) {
                    Button {
                        editingRecipe = EditingRecipeItem(recipe: recipe)
                    } label: {
                        Label("Edit…", systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))

                    Button {
                        exportDocument = RecipeDocument([recipe])
                        exportFilename = recipe.name
                        showingExporter = true
                    } label: {
                        Label("Export JSON", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                }
            }
            .padding(16)
        }
    }

    private var inspectorDivider: some View {
        Divider()
            .overlay(Color.komaHairline)
            .padding(.leading, 12)
    }

    private func inspectorRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }

    private func whiteBalanceLabel(_ recipe: Recipe) -> String {
        if recipe.whiteBalance == .kelvin, recipe.kelvin > 0 {
            return "\(recipe.whiteBalance.rawValue) (\(recipe.kelvin)K)"
        }
        return recipe.whiteBalance.rawValue
    }

    // MARK: - Hardware Slot Rack (C1–C7 + C0 live)

    private var cameraSlotsSection: some View {
        let rackSubtitle = studio.usbCameraDisplayLabel.map { "\($0) · C1–C7" } ?? String(localized: "C1–C7 hardware rack")
        return VStack(alignment: .leading, spacing: 10) {
            MacSectionHeader("Camera Slots", subtitle: rackSubtitle) {
                if let backupURL = studio.lastSlotBackupURL {
                    Menu {
                        Button {
                            if let backup = studio.latestBackup() {
                                change = SlotChange(operation: .restore(backup))
                            }
                        } label: {
                            Label("Restore Backup to Camera", systemImage: "arrow.counterclockwise")
                        }
                        .disabled(!studio.isUSBConnected || studio.isUSBBusy)

                        Button {
                            MacLibraryActions.reveal([backupURL])
                        } label: {
                            Label("Show Backup in Finder", systemImage: "folder")
                        }

                        ShareLink(item: backupURL) {
                            Label("Export Backup File", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Label("Backup", systemImage: "clock.arrow.circlepath")
                    }
                    .controlSize(.small)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if let live = studio.lastLiveSnapshot {
                        liveSlotCard(live)
                    }

                    ForEach(studio.cameraSlots, id: \.slot) { snap in
                        let fields = SlotFields(snapshot: snap)
                        let verified = studio.lastSlotReports.first(where: { $0.slot == fields.slot })?.isConfirmed ?? false
                        slotCard(fields, verified: verified)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func liveSlotCard(_ snapshot: LiveSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                KomaTagPill(text: "C0", color: .komaWaiting, monospaced: true)
                Spacer()
                Text("Live")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.komaWaiting)
            }
            Text("Temporary look")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Text(snapshot.values.count == 1
                 ? String(localized: "1 property")
                 : String(localized: "\(snapshot.values.count) properties"))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Undo C0") {
                studio.undoLiveLook()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(studio.isUSBBusy)
        }
        .frame(width: 156, alignment: .leading)
        .padding(11)
        .background(Color.komaMacPaper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.komaWaiting.opacity(0.45), lineWidth: 1)
        }
    }

    private func slotCard(_ fields: SlotFields, verified: Bool) -> some View {
        let swatch = FilmEmulsionStyle.swatch(forLabel: fields.filmSim)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("C\(fields.slot)")
                    .font(KomaMacFont.mono(10, bold: true))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                if verified {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.komaActive)
                        .help("Read-back verified")
                }
                Spacer()
                Text(fields.dynamicRange)
                    .font(KomaMacFont.mono(10))
                    .foregroundStyle(.secondary)
            }

            Text(fields.name.isEmpty ? String(localized: "Unnamed") : fields.name)
                .font(KomaMacFont.slotTitle)
                .lineLimit(1)

            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(swatch.color)
                    .frame(width: 3, height: 10)
                Text(fields.filmSim)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text("R\(PhotoFormatting.signedHalf(fields.wbShiftR)) B\(PhotoFormatting.signedHalf(fields.wbShiftB))")
                .font(KomaMacFont.mono(10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(width: 162, alignment: .leading)
        .padding(11)
        .background(Color.komaMacPaper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(verified ? Color.komaActive.opacity(0.45) : Color.komaHairline, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            inspectedSlot = fields
        }
        .popover(isPresented: Binding(
            get: { inspectedSlot?.slot == fields.slot },
            set: { if !$0 { inspectedSlot = nil } }
        )) {
            slotDetailPopover(fields)
        }
        .contextMenu {
            Button("Inspect Slot") {
                inspectedSlot = fields
            }
            if let backupURL = studio.lastSlotBackupURL {
                Button("Show Backup in Finder") {
                    MacLibraryActions.reveal([backupURL])
                }
            }
        }
    }

    private func slotDetailPopover(_ fields: SlotFields) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("C\(fields.slot) · \(fields.name.isEmpty ? String(localized: "Unnamed") : fields.name)")
                    .font(.headline)
                Spacer()
            }
            Divider()
            VStack(spacing: 6) {
                popoverRow("Film", fields.filmSim)
                popoverRow("Dynamic Range", fields.dynamicRange)
                popoverRow("White Balance", fields.kelvin.map { "\(fields.whiteBalance) (\($0)K)" } ?? fields.whiteBalance)
                popoverRow("WB Shift", "R\(PhotoFormatting.signedHalf(fields.wbShiftR)) B\(PhotoFormatting.signedHalf(fields.wbShiftB))")
                popoverRow("Grain", fields.grain)
                popoverRow("Color Chrome", fields.colorChrome)
                popoverRow("FX Blue", fields.colorChromeFxBlue)
                popoverRow("Highlight / Shadow", "H\(Self.signedHalf(fields.highlight)) / S\(Self.signedHalf(fields.shadow))")
                popoverRow("Color / Sharpness", "\(Self.signedHalf(fields.color)) / \(Self.signedHalf(fields.sharpness))")
                popoverRow("NR / Clarity", "\(PhotoFormatting.signedHalf(fields.noiseReduction)) / \(Self.signedHalf(fields.clarity))")
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 280)
    }

    private func popoverRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    MacEmulsionFilterChip(
                        title: String(localized: "All \(studio.recipes.count)"),
                        isSelected: selectedEmulsion == nil
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedEmulsion = nil
                        }
                    }

                    ForEach(availableEmulsions, id: \.self) { sim in
                        let swatch = FilmEmulsionStyle.swatch(for: sim)
                        MacEmulsionFilterChip(
                            title: sim.rawValue,
                            stripeColor: swatch.color,
                            isSelected: selectedEmulsion == sim
                        ) {
                            withAnimation(.snappy(duration: 0.18)) {
                                selectedEmulsion = selectedEmulsion == sim ? nil : sim
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            Divider()
                .frame(height: 18)

            Toggle(isOn: $favoritesOnly) {
                Label("Favorites", systemImage: favoritesOnly ? "heart.fill" : "heart")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.button)
            .tint(Color.red)

            if !categories.isEmpty {
                Menu {
                    Button("All Categories") { selectedCategory = nil }
                    Divider()
                    ForEach(categories, id: \.self) { name in
                        Button(name) { selectedCategory = name }
                    }
                } label: {
                    Label(selectedCategory ?? String(localized: "Category"), systemImage: "tag")
                        .font(.caption.weight(.medium))
                }
                .fixedSize()
            }
        }
    }

    // MARK: - Uncluttered Recipe Cards

    private var emptyRecipesView: some View {
        ContentUnavailableView {
            Label(
                studio.recipes.isEmpty ? "No Recipes Yet" : "No Matching Recipes",
                systemImage: "slider.horizontal.3"
            )
        } description: {
            Text(studio.recipes.isEmpty
                 ? "Create a Fujifilm recipe or import a JSON collection to load onto C1–C7."
                 : "Try clearing your search or emulsion filters.")
        } actions: {
            if studio.recipes.isEmpty {
                Button("New Recipe") { showingNewRecipe = true }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Clear Filters") {
                    searchText = ""
                    favoritesOnly = false
                    selectedEmulsion = nil
                    selectedCategory = nil
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .komaCard(cornerRadius: 12, padding: 20, bordered: true)
    }

    private func recipeCard(_ recipe: Recipe) -> some View {
        let note = studio.notes[recipe] ?? RecipeNote()
        let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
        let wbShort = "R\(PhotoFormatting.signedHalf(recipe.wbShiftR)) B\(PhotoFormatting.signedHalf(recipe.wbShiftB))"
        let toneShort = "H\(Self.signedHalf(recipe.highlight)) S\(Self.signedHalf(recipe.shadow))"
        let isSelected = inspectedRecipe == recipe
        let slotNum = matchingCameraSlot(for: recipe)

        return VStack(alignment: .leading, spacing: 0) {
            if let data = note.cover, let image = KomaImage(data: data) {
                Image(komaImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 100)
                    .frame(maxWidth: .infinity)
                    .clipped()
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 7) {
                    Text(swatch.code)
                        .font(KomaMacFont.mono(10, bold: true))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(swatch.color, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Text(recipe.filmSim.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(recipe.dynamicRange.rawValue)
                        .font(KomaMacFont.mono(10))
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 4)

                    if let slotNum {
                        MacModeTag(text: "C\(slotNum)", tone: .studio)
                    }

                    if note.favorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.red)
                    }

                    recipeActionMenu(recipe, note: note)
                }

                Text(recipe.name)
                    .font(KomaMacFont.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !note.category.isEmpty {
                    KomaTagPill(text: note.category, color: .accentColor, icon: "tag.fill")
                }

                if !recipe.why.isEmpty {
                    Text(recipe.why)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                KomaTelemetryWell(cells: [
                    .init(label: "WB SHIFT", value: wbShort),
                    .init(label: "TONE", value: toneShort),
                    .init(
                        label: "GRAIN",
                        value: recipe.grain == .off
                            ? String(localized: "Off")
                            : recipe.grain.rawValue.replacingOccurrences(of: " ", with: "·")
                    ),
                ])
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, minHeight: 164, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.komaMacPaper)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.komaPrimaryButtonBg : Color.komaHairline,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            selectedRecipe = recipe
            if NSApp.currentEvent?.clickCount == 2 {
                editingRecipe = EditingRecipeItem(recipe: recipe)
            }
        }
        .contextMenu {
            recipeMenuItems(recipe, note: note)
        }
    }

    private func recipeActionMenu(_ recipe: Recipe, note: RecipeNote) -> some View {
        Menu {
            recipeMenuItems(recipe, note: note)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Recipe Actions")
    }

    @ViewBuilder
    private func recipeMenuItems(_ recipe: Recipe, note: RecipeNote) -> some View {
        Button {
            selectedRecipe = recipe
            commands.isRecipeInspectorPresented = true
        } label: {
            Label("Inspect", systemImage: "sidebar.trailing")
        }

        Button {
            editingRecipe = EditingRecipeItem(recipe: recipe)
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        Menu("Load into C1–C7…") {
            ForEach(1...7, id: \.self) { slot in
                Button("C\(slot)") {
                    change = SlotChange(operation: .write(recipe, slot))
                }
            }
        }
        .disabled(!studio.isUSBConnected || studio.isUSBBusy)

        Button {
            studio.applyLiveLook(recipe)
        } label: {
            Label("Try Live (C0)", systemImage: "dial.medium")
        }
        .disabled(!studio.isUSBConnected || studio.isUSBBusy)

        Divider()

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
            categoryDraft = note.category
            categoryTarget = recipe
            showingCategoryEditor = true
        } label: {
            Label(
                note.category.isEmpty ? String(localized: "Add Category") : String(localized: "Edit Category"),
                systemImage: "tag"
            )
        }

        Button {
            coverTarget = recipe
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
            studio.duplicateRecipe(recipe)
        } label: {
            Label("Duplicate", systemImage: "doc.on.doc")
        }

        Button {
            exportDocument = RecipeDocument([recipe])
            exportFilename = recipe.name
            showingExporter = true
        } label: {
            Label("Export JSON", systemImage: "square.and.arrow.up")
        }

        Divider()

        Button(role: .destructive) {
            let studio = self.studio
            let wasSelected = (selectedRecipe == recipe)
            guard let snapshot = studio.deleteRecipeWithUndo(recipe) else { return }
            if wasSelected {
                selectedRecipe = studio.recipes.first
            }
            KomaNoticeCenter.shared.showUndo(
                String(localized: "Deleted \"\(recipe.name)\"")
            ) {
                studio.restoreDeletedRecipe(snapshot)
            }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private var categoryEditorSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Category")
                .font(.headline)
            TextField("Category", text: $categoryDraft)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") {
                    categoryTarget = nil
                    showingCategoryEditor = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let recipe = categoryTarget {
                        var updated = studio.notes[recipe] ?? RecipeNote()
                        updated.category = categoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        studio.saveNote(updated, for: recipe)
                    }
                    categoryTarget = nil
                    showingCategoryEditor = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private static func signedHalf(_ value: Double) -> String {
        let formatted = value.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", abs(value))
            : String(format: "%.1f", abs(value))
        if value > 0 { return "+\(formatted)" }
        if value < 0 { return "-\(formatted)" }
        return "0"
    }
}

// MARK: - 2. RAW Lab Workspace

struct MacRawLabView: View {
    @ObservedObject var studio: CameraStudioService
    @ObservedObject var transfer: PhotoTransferService
    @Bindable var commands: MacAppCommandsState
    let onRequestStudioConnect: () -> Void

    private enum CanvasMode: String, CaseIterable, Identifiable {
        case raf = "RAF Source"
        case split = "Split"
        case rendered = "Rendered"
        var id: String { rawValue }
    }

    @State private var showingRAFPicker = false
    @State private var selectedRecipes: [Recipe] = []
    @State private var evThirds: Int = 0
    @State private var fullResolution = false
    @State private var canvasMode: CanvasMode = .raf
    @State private var splitPosition: CGFloat = 0.5
    @State private var selectedOutputID: UUID?
    @State private var isDropTargeted = false

    private var libraryRAFs: [ImportedPhoto] {
        transfer.importedDays.flatMap(\.photos).filter { $0.kind == .raw }
    }

    private var activeRecipes: [Recipe] {
        let valid = selectedRecipes.filter { studio.recipes.contains($0) }
        if !valid.isEmpty { return valid }
        if let first = studio.recipes.first { return [first] }
        return []
    }

    private func isRecipeSelected(_ recipe: Recipe) -> Bool {
        activeRecipes.contains(recipe)
    }

    private func toggleRecipe(_ recipe: Recipe) {
        var current = activeRecipes
        if let idx = current.firstIndex(of: recipe) {
            guard current.count > 1 else { return }
            current.remove(at: idx)
        } else {
            current.append(recipe)
        }
        selectedRecipes = current
    }

    private var activeOutput: RenderedRawOutput? {
        if let id = selectedOutputID, let found = studio.renderedOutputs.first(where: { $0.id == id }) {
            return found
        }
        return studio.renderedOutputs.first
    }

    private var currentSourcePreview: KomaImage? {
        guard let output = activeOutput else {
            return studio.selectedRAFPreview
        }
        if let cached = studio.previewImage(forRAFURL: output.sourceRAFURL) {
            return cached
        }
        if output.sourceRAFURL == studio.selectedRAF?.url {
            return studio.selectedRAFPreview
        }
        return nil
    }

    private var canSplitCompare: Bool {
        activeOutput != nil && currentSourcePreview != nil
    }

    private var renderButtonTitle: String {
        let count = activeRecipes.count
        if count > 1 {
            return String(localized: "Render \(count) Recipes (1 Upload)")
        }
        if let info = studio.rawConvCameraInfo {
            let model = PhotoFormatting.displayCameraName(info.model) ?? info.model
            return String(localized: "Render on \(model)")
        }
        return String(localized: "Render on Camera")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            leftWorkbenchColumn
            rightControlPanel
                .frame(width: 320)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(Color.komaMacCanvas)
        .navigationTitle("RAW Lab")
        .navigationSubtitle(rawLabSubtitle)
        .toolbar { toolbarContent }
        .onAppear {
            if selectedRecipes.isEmpty, let first = studio.recipes.first {
                selectedRecipes = [first]
            }
            consumePendingRawLabURL()
        }
        .onChange(of: commands.pendingRawLabURL) { _, _ in
            consumePendingRawLabURL()
        }
        .onChange(of: studio.renderedOutputs.first?.id) { _, newID in
            guard let newID else { return }
            selectedOutputID = newID
            if canvasMode != .split || currentSourcePreview == nil {
                canvasMode = .rendered
            }
        }
        .onChange(of: canSplitCompare) { _, canSplit in
            if !canSplit, canvasMode == .split {
                canvasMode = activeOutput != nil ? .rendered : .raf
            }
        }
        .onChange(of: studio.selectedRAF?.url) { _, newURL in
            if newURL != nil {
                canvasMode = .raf
            }
        }
        .fileImporter(
            isPresented: $showingRAFPicker,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    studio.selectRAF(url: url, securityScoped: true)
                    canvasMode = .raf
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
            }
        }
    }

    // MARK: - Consistent Toolbar

    private var rawLabSubtitle: String {
        if let activity = studio.activeUSBActivity {
            return activity.shortLabel
        }
        if let info = studio.rawConvCameraInfo {
            let model = PhotoFormatting.displayCameraName(info.model) ?? info.model
            return String(localized: "Shared USB · \(model)")
        }
        if studio.isConnectingRawConv {
            return String(localized: "Connecting USB RAW CONV.…")
        }
        return String(localized: "Offline .RAF Preview · USB-C X-Processor")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showingRAFPicker = true
            } label: {
                Label("Load .RAF…", systemImage: "doc.badge.plus")
            }
            .help("Choose a .RAF file from Finder")
            .disabled(studio.isRenderingRaw)

            if let output = activeOutput {
                Button {
                    saveRenderedToLibrary(output)
                } label: {
                    Label("Save to Library", systemImage: "square.and.arrow.down.on.square")
                }
                .help("Save rendered image into Koma Library")

                Button {
                    MacLibraryActions.reveal([output.fileURL])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .help("Reveal rendered image in Finder")

                ShareLink(item: output.fileURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    // MARK: - Left Column (Preview Canvas + RAF Filmstrip)

    private var leftWorkbenchColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            previewCanvas
            libraryRAFStrip
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var previewCanvas: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Canvas", selection: $canvasMode) {
                    Text("RAF Source").tag(CanvasMode.raf)
                    if canSplitCompare {
                        Text("Split").tag(CanvasMode.split)
                    }
                    if activeOutput != nil {
                        Text("Rendered").tag(CanvasMode.rendered)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: canSplitCompare ? 264 : (activeOutput != nil ? 192 : 110))
                .disabled(activeOutput == nil)

                Spacer()

                if canvasMode == .rendered, let output = activeOutput {
                    Text(String(format: "%@ · %.2fs", output.recipeName, output.totalMs / 1000))
                        .font(KomaMacFont.mono(11))
                        .foregroundStyle(.white.opacity(0.78))
                } else if let raf = studio.selectedRAF {
                    HStack(spacing: 8) {
                        Text(raf.fileName)
                            .font(KomaMacFont.mono(11))
                            .foregroundStyle(.white.opacity(0.85))
                        if let camModel = raf.cameraModel {
                            Text(camModel)
                                .font(KomaMacFont.mono(10, bold: true))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        Text(raf.formattedSize)
                            .font(KomaMacFont.mono(10))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(white: 0.1))

            ZStack {
                Color(white: 0.05)

                if canvasMode == .split,
                   let output = activeOutput,
                   let rendered = output.previewImage,
                   let source = currentSourcePreview {
                    splitComparisonCanvas(source: source, rendered: rendered)
                        .padding(18)
                        .transition(.opacity)
                } else if (canvasMode == .rendered || canvasMode == .split),
                          let output = activeOutput,
                          let image = output.previewImage {
                    Image(komaImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .id(output.id)
                        .transition(.opacity)
                } else if let preview = studio.selectedRAFPreview {
                    Image(komaImage: preview)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .transition(.opacity)
                } else {
                    ContentUnavailableView {
                        Label(
                            studio.selectedRAF == nil ? "Drop or Load a .RAF File" : studio.selectedRAF!.fileName,
                            systemImage: "camera.aperture"
                        )
                    } description: {
                        Text(studio.selectedRAF == nil
                             ? "Choose a .RAF from the filmstrip, toolbar, or drop one onto this canvas anytime — even before connecting USB-C."
                             : "Embedded preview unavailable for this .RAF. Connect USB RAW CONV. to render on camera.")
                    }
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
                }

                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .background(Color.accentColor.opacity(0.08))
                        .padding(10)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
            .animation(KomaMacMotion.tabSwitch, value: canvasMode)
            .animation(KomaMacMotion.tabSwitch, value: selectedOutputID)
            .animation(KomaMacMotion.micro, value: studio.selectedRAFPreview != nil)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !studio.isRenderingRaw else { return false }
            guard let url = urls.first else { return false }
            guard url.pathExtension.lowercased() == "raf" else {
                KomaNoticeCenter.shared.showWarning(String(localized: "Only Fujifilm .RAF files can be loaded into RAW Lab."))
                return false
            }
            studio.selectRAF(url: url, securityScoped: false)
            canvasMode = .raf
            return true
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.14)) {
                isDropTargeted = targeted
            }
        }
    }

    private var libraryRAFStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSectionHeader(
                "Library .RAF Files",
                subtitle: libraryRAFs.isEmpty ? nil : String(localized: "\(libraryRAFs.count) available")
            )

            if libraryRAFs.isEmpty {
                Text("No .RAF files found in Koma Library. Import RAW frames or drop a .RAF onto the canvas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 10) {
                        ForEach(libraryRAFs) { raf in
                            let isActive = studio.selectedRAF?.url == raf.url
                            MacRAFThumbnailCell(
                                raf: raf,
                                isActive: isActive,
                                isDisabled: studio.isRenderingRaw
                            ) {
                                studio.selectRAF(url: raf.url, securityScoped: false)
                                canvasMode = .raf
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 82)
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 12)
    }

    // MARK: - Right Control Panel (Pure Render Controls + Render History)

    private var rightControlPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if studio.rawConvCameraInfo == nil {
                    studioLinkPromptCard
                }

                renderSettingsPanel

                if !studio.renderedOutputs.isEmpty {
                    renderHistoryPanel
                }
            }
        }
    }

    private var studioLinkPromptCard: some View {
        let isConnecting = studio.isConnectingUSB || studio.isConnectingRawConv

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("X-Processor")
                    .font(KomaMacFont.sectionTitle)
                Spacer()
                MacModeTag(
                    text: isConnecting ? "SEARCHING" : "USB RAW CONV.",
                    tone: isConnecting ? .reader : .neutral
                )
            }

            if let notice = studio.rawConvNotice {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(Color.komaWaiting)
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.komaWaiting.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let raf = studio.selectedRAF {
                Text("\(raf.fileName) is ready. Connect RAW Conv. to render on your camera's X-Processor.")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Connect RAW Conv. to upload and render .RAF files on your camera's X-Processor. Shared with Recipes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                onRequestStudioConnect()
            } label: {
                Label(
                    isConnecting ? String(localized: "Connecting…") : String(localized: "Connect RAW Conv."),
                    systemImage: "cable.connector"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(KomaMacInkButtonStyle(compact: true))
            .disabled(studio.isUSBBusy || isConnecting)
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 14)
    }

    private var renderSettingsPanel: some View {
        let canRender = studio.rawConvCameraInfo != nil
            && !studio.isInspectingSelectedRAF
            && studio.selectedRAF?.isValidRAF == true
            && studio.selectedRAFModelMismatch == nil
            && !activeRecipes.isEmpty
            && !studio.isUSBBusy

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Render Controls")
                    .font(KomaMacFont.sectionTitle)
                Spacer()
                if let badge = studio.sharedUSBBadgeLabel, !studio.isUsingDemoUSB {
                    MacModeTag(text: badge, tone: .studio)
                } else {
                    MacModeTag(text: "ON-CAMERA", tone: .neutral)
                }
            }

            if studio.isWorkingOnSlots && !studio.isRawConvBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(studio.activeUSBActivity?.shortLabel ?? String(localized: "Busy in Recipes…"))
                        .font(KomaMacFont.mono(10.5))
                        .foregroundStyle(Color.komaWaiting)
                }
            } else if let status = studio.rawConvStatus, studio.rawConvCameraInfo != nil {
                Text(status)
                    .font(KomaMacFont.mono(10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let raf = studio.selectedRAF, !raf.isValidRAF {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.komaWaiting)
                    Text("Not a valid Fujifilm .RAF file.")
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let mismatch = studio.selectedRAFModelMismatch {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.komaWaiting)
                    Text("Shot on \(mismatch.rafModel), connected camera is \(mismatch.cameraModel). Cameras only convert their own model's .RAF files.")
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Look Bracket")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(
                        activeRecipes.count > 1
                            ? String(localized: "\(activeRecipes.count) selected · 1 upload")
                            : String(localized: "Select 1 or more")
                    )
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }

                if studio.recipes.isEmpty {
                    Text("Create a recipe in Recipes to render on camera.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(studio.recipes, id: \.self) { recipe in
                            let selected = isRecipeSelected(recipe)
                            let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
                            Button {
                                withAnimation(.snappy(duration: 0.16)) {
                                    toggleRecipe(recipe)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(swatch.color)
                                        .frame(width: 3, height: 14)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(recipe.name)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(recipe.filmSim.rawValue)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(selected ? Color.komaActive : Color.secondary.opacity(0.45))
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Color.komaMacWell : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.komaActive.opacity(0.35) : Color.komaHairline,
                                            lineWidth: 1
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(studio.isRenderingRaw)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Exposure Compensation")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(PhotoFormatting.evDisplay(thirds: evThirds))
                        .font(KomaMacFont.mono(11, bold: true))
                    if evThirds != 0 {
                        Button("Reset") {
                            evThirds = 0
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(studio.isRenderingRaw)
                    }
                }

                Slider(
                    value: Binding(
                        get: { Double(evThirds) },
                        set: { evThirds = Int($0.rounded()) }
                    ),
                    in: -6...9,
                    step: 1
                )
                .disabled(studio.isRenderingRaw)

                HStack {
                    Text("-2.0 EV")
                    Spacer()
                    Text("0.0")
                    Spacer()
                    Text("+3.0 EV")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            }

            Divider()

            Toggle("Full Resolution Output", isOn: $fullResolution)
                .toggleStyle(.switch)
                .font(.subheadline)
                .disabled(studio.isRenderingRaw)

            if studio.isRenderingRaw {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(studio.rawRenderPhase?.label ?? String(localized: "Rendering…"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.komaMacWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button(role: .destructive) {
                        studio.cancelRawRender()
                    } label: {
                        Label("Cancel Render", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                }
            } else {
                Button {
                    let exposureEV = Double(evThirds) / 3.0
                    studio.renderSelectedRAF(
                        recipes: activeRecipes,
                        exposureEV: exposureEV,
                        fullResolution: fullResolution,
                        saveToPhotos: false
                    )
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                        Text(renderButtonTitle)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(KomaMacInkButtonStyle())
                .disabled(!canRender)
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 14)
    }

    private var renderHistoryPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            MacSectionHeader("Render History", subtitle: "\(studio.renderedOutputs.count)")

            VStack(spacing: 6) {
                ForEach(studio.renderedOutputs) { output in
                    let isSelected = activeOutput?.id == output.id
                    Button {
                        selectedOutputID = output.id
                        canvasMode = .rendered
                    } label: {
                        HStack(spacing: 9) {
                            if let thumb = output.thumbnailImage ?? output.previewImage {
                                Image(komaImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 40, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(output.recipeName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 5) {
                                    Text(String(format: "%.2fs", output.totalMs / 1000))
                                    Text("·")
                                    Text(output.fullResolution ? "Full" : "Preview")
                                    if abs(output.exposureEV) > 0.01 {
                                        Text("·")
                                        Text(String(format: "%+.1f EV", output.exposureEV))
                                    }
                                }
                                .font(KomaMacFont.mono(9.5))
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isSelected {
                                MacModeTag(text: "ACTIVE", tone: .studio)
                            }
                        }
                        .padding(7)
                        .background(
                            isSelected ? Color.komaMacWell : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 14)
    }

    // MARK: - Split Comparison & Helpers

    private func splitComparisonCanvas(source: KomaImage, rendered: KomaImage) -> some View {
        GeometryReader { geo in
            let dividerX = max(24, min(geo.size.width - 24, geo.size.width * splitPosition))
            ZStack {
                Image(komaImage: rendered)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                Image(komaImage: source)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: dividerX)
                    }

                Rectangle()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 2)
                    .position(x: dividerX, y: geo.size.height / 2)
                    .shadow(color: .black.opacity(0.45), radius: 3)

                HStack {
                    Text("RAF")
                        .font(KomaMacFont.mono(10, bold: true))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Spacer()
                    Text("RENDERED")
                        .font(KomaMacFont.mono(10, bold: true))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .padding(10)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        splitPosition = max(0.08, min(0.92, value.location.x / max(1, geo.size.width)))
                    }
            )
        }
    }

    private func consumePendingRawLabURL() {
        guard let url = commands.pendingRawLabURL else { return }
        commands.pendingRawLabURL = nil
        studio.selectRAF(url: url, securityScoped: false)
        canvasMode = .raf
    }

    private func saveRenderedToLibrary(_ output: RenderedRawOutput) {
        let source = output.fileURL
        let root = PhotoTransferService.libraryRoot
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let dayName = dayFormatter.string(from: Date())
        let dayFolder = root.appendingPathComponent(dayName, isDirectory: true)

        Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: dayFolder, withIntermediateDirectories: true)
                let stem = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                var dest = dayFolder.appendingPathComponent(source.lastPathComponent)
                var suffix = 2
                while fm.fileExists(atPath: dest.path) {
                    let name = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                    dest = dayFolder.appendingPathComponent(name)
                    suffix += 1
                }
                try fm.copyItem(at: source, to: dest)
                let fileName = dest.lastPathComponent
                await MainActor.run {
                    transfer.reloadLibrary()
                    KomaNoticeCenter.shared.showSuccess(String(localized: "Saved \(fileName) to Library"))
                }
            } catch {
                await MainActor.run {
                    KomaNoticeCenter.shared.showError(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - 3. Film Stats Workspace (Auto-Scans Koma Library)

struct MacFilmStatsView: View {
    @ObservedObject var studio: CameraStudioService
    @ObservedObject var transfer: PhotoTransferService

    @State private var showingFolderPicker = false
    @State private var customFolderName: String? = nil
    @State private var customFolderURL: URL? = nil

    private var filmStatsSubtitle: String {
        if studio.isScanningLooks {
            return String(localized: "Scanning Fujifilm metadata…")
        }
        if let customFolderName {
            return customFolderName
        }
        if let counts = studio.lookCounts, counts.frames > 0 {
            return String(localized: "Koma Library · \(counts.frames) frames")
        }
        return String(localized: "Koma Library")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if studio.isScanningLooks {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Scanning frames for Fujifilm film simulation metadata…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .komaMacPaperCard(cornerRadius: 11, padding: 16)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let counts = studio.lookCounts, counts.frames > 0 {
                    resultsView(counts)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if !studio.isScanningLooks {
                    VStack(spacing: 14) {
                        KomaMacIcon(kind: .filmStats, size: 34)
                            .foregroundStyle(.secondary.opacity(0.65))

                        VStack(spacing: 6) {
                            Text("No Film Stats Yet")
                                .font(KomaMacFont.display(18, weight: .semibold))
                                .foregroundStyle(.primary)

                            Text("Import Fujifilm photos into Koma Library, or pick any SD card / folder to inspect film simulation usage.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 420)
                        }

                        HStack(spacing: 10) {
                            Button("Scan Folder…") {
                                showingFolderPicker = true
                            }
                            .buttonStyle(KomaMacInkButtonStyle())

                            if !transfer.frames.isEmpty {
                                Button("Scan Library") {
                                    customFolderName = nil
                                    customFolderURL = nil
                                    studio.analyzeKomaLibrary()
                                }
                                .buttonStyle(KomaMacSubtleButtonStyle())
                            }
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .komaMacPaperCard(cornerRadius: 11, padding: 28)
                }
            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .center)
            .animation(KomaMacMotion.panel, value: studio.isScanningLooks)
            .animation(KomaMacMotion.panel, value: studio.lookCounts?.frames)
        }
        .scrollContentBackground(.hidden)
        .background(Color.komaMacCanvas)
        .navigationTitle("Film Stats")
        .navigationSubtitle(filmStatsSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if customFolderName != nil {
                    Button {
                        customFolderName = nil
                        customFolderURL = nil
                        studio.analyzeKomaLibrary()
                    } label: {
                        Label("Back to Library", systemImage: "photo.stack")
                    }
                    .disabled(studio.isScanningLooks)
                }

                Button {
                    showingFolderPicker = true
                } label: {
                    Label("Scan Folder…", systemImage: "folder")
                }
                .disabled(studio.isScanningLooks)

                Button {
                    if let folder = customFolderURL {
                        studio.analyzeFolder(folder, securityScoped: true)
                    } else {
                        studio.analyzeKomaLibrary()
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(studio.isScanningLooks)
            }
        }
        .onAppear {
            if customFolderName == nil, !studio.isScanningLooks, !transfer.frames.isEmpty {
                if studio.lookCounts == nil || studio.lookCounts?.frames != transfer.frames.count {
                    studio.analyzeKomaLibrary()
                }
            }
        }
        .onChange(of: transfer.frames.count) { _, newCount in
            if customFolderName == nil, newCount > 0, !studio.isScanningLooks {
                studio.analyzeKomaLibrary()
            }
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    customFolderName = url.lastPathComponent
                    customFolderURL = url
                    studio.analyzeFolder(url, securityScoped: true)
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
            }
        }
    }

    private func resultsView(_ counts: LookCounts) -> some View {
        let topFilm = counts.filmSimulations.first?.filmSimulation ?? "—"
        return VStack(alignment: .leading, spacing: 18) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 180), spacing: 12)],
                spacing: 12
            ) {
                archivalKPICard(label: "TOTAL FRAMES", value: "\(counts.frames)")
                archivalKPICard(label: "SHOOTING DAYS", value: "\(counts.shootingDays)")
                archivalKPICard(label: "TOP EMULSION", value: topFilm, compact: true)
                archivalKPICard(label: "FILES READ", value: "\(counts.filesRead)")
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    emulsionBreakdownCard(counts)
                        .frame(maxWidth: .infinity)
                    if !counts.days.isEmpty {
                        byDayLogCard(counts)
                            .frame(width: 380)
                    }
                }
                .frame(minWidth: 780)

                VStack(alignment: .leading, spacing: 16) {
                    emulsionBreakdownCard(counts)
                    if !counts.days.isEmpty {
                        byDayLogCard(counts)
                    }
                }
            }
        }
    }

    private func archivalKPICard(label: LocalizedStringKey, value: String, compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(KomaMacFont.mono(10, bold: true))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(compact ? KomaMacFont.display(20, weight: .semibold) : KomaMacFont.kpiValue)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaMacPaperCard(cornerRadius: 10, padding: 14)
    }

    private func emulsionBreakdownCard(_ counts: LookCounts) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            MacSectionHeader("Film Simulations")

            if counts.filmSimulations.isEmpty {
                Text("No Fujifilm frames with simulation metadata found.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                let maxShot = max(1, counts.filmSimulations.map(\.shot).max() ?? 1)
                let totalShots = max(1, counts.filmSimulations.reduce(0) { $0 + $1.shot })
                VStack(spacing: 12) {
                    ForEach(counts.filmSimulations, id: \.filmSimulation) { row in
                        emulsionBarRow(row, maxShot: maxShot, totalShots: totalShots)
                    }
                }
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 18)
    }

    private func byDayLogCard(_ counts: LookCounts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MacSectionHeader("By Day", subtitle: String(localized: "\(counts.days.count) days"))

            VStack(spacing: 0) {
                ForEach(Array(counts.days.reversed().enumerated()), id: \.element.day) { idx, day in
                    HStack(alignment: .center, spacing: 12) {
                        Text(PhotoFormatting.formattedDayTitle(day.day))
                            .font(KomaMacFont.display(13.5, weight: .semibold))
                            .frame(minWidth: 78, alignment: .leading)

                        Text("\(day.shot)")
                            .font(KomaMacFont.mono(11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)

                        FlowFilmPills(rows: day.filmSimulations)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 9)

                    if idx < counts.days.count - 1 {
                        Divider().overlay(Color.komaHairline)
                    }
                }
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 18)
    }

    private func emulsionBarRow(_ row: LookCounts.Row, maxShot: Int, totalShots: Int) -> some View {
        let swatch = FilmEmulsionStyle.swatch(forLabel: row.filmSimulation)
        let fraction = CGFloat(row.shot) / CGFloat(maxShot)
        let percentage = Int((Double(row.shot) / Double(totalShots) * 100).rounded())

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(swatch.color)
                    .frame(width: 3, height: 11)
                Text(row.filmSimulation)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let days = row.days {
                    Text(days == 1 ? String(localized: "1 day") : String(localized: "\(days) days"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Text("\(row.shot)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 36, alignment: .trailing)
                Text("\(percentage)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.komaSubtleFill)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(swatch.color)
                        .frame(width: row.shot > 0 ? max(2, geo.size.width * fraction) : 0)
                }
            }
            .frame(height: 8)
        }
    }
}

private struct FlowFilmPills: View {
    let rows: [LookCounts.Row]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(rows, id: \.filmSimulation) { item in
                    let swatch = FilmEmulsionStyle.swatch(forLabel: item.filmSimulation)
                    KomaTagPill(
                        text: "\(item.filmSimulation) \(item.shot)",
                        color: swatch.color
                    )
                }
            }
        }
    }
}
