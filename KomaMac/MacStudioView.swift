//
//  MacStudioView.swift
//  KomaMac
//
//  Native macOS Studio workspaces for USB-C connected Fujifilm cameras:
//   - MacRecipesView: C1–C7 film recipes, live C0 look, slot read-back & backups
//   - MacRawLabView: Two-column X-Processor in-camera .RAF rendering workbench
//   - MacFilmStatsView: Film simulation analytics over Koma Library or any folder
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
    var commands: MacAppCommandsState

    @State private var showingNewRecipe = false
    @State private var editingRecipe: EditingRecipeItem?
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
    @State private var localError: String?
    @State private var activeToast: MacRecipeToast?
    @State private var toastDismissTask: Task<Void, Never>?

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

    private var subtitleText: String {
        let countText = studio.recipes.count == 1
            ? String(localized: "1 recipe")
            : String(localized: "\(studio.recipes.count) recipes")
        if studio.isConnectingUSB {
            return String(localized: "Connecting USB-C… · \(countText)")
        }
        if studio.isUSBConnected {
            let device = studio.usbCameraDisplayLabel ?? String(localized: "USB-C")
            return String(localized: "\(device) (\(studio.cameraSlots.count) slots) · \(countText)")
        }
        return countText
    }

    var body: some View {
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
                        columns: [GridItem(.adaptive(minimum: 260, maximum: 340), spacing: 14)],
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
        .overlay(alignment: .top) {
            if let toast = displayedToast {
                recipeToastPill(toast)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: displayedToast)
        .onChange(of: studio.lastSlotReportEventID) { _, eventID in
            guard eventID != nil, let report = studio.lastSlotReports.first else { return }
            presentToast(.report(report), autoDismissAfter: .seconds(3.5))
        }
        .onChange(of: studio.slotError) { _, error in
            guard let error else { return }
            presentToast(.error(error), autoDismissAfter: .seconds(6))
        }
        .onChange(of: studio.slotStatusMessage) { _, message in
            guard let message, !studio.isConnectingUSB, !studio.isWorkingOnSlots, studio.slotError == nil else { return }
            // Avoid double-toasting when a slot report toast is already handling the write verdict.
            if case .report = activeToast { return }
            presentToast(.info(message), autoDismissAfter: .seconds(3.0))
        }
        .onDisappear { toastDismissTask?.cancel() }
        .navigationTitle("Recipes")
        .searchable(
            text: $searchText,
            placement: .toolbar,
            prompt: "Search recipes or film simulation"
        )
        .toolbar { toolbarContent }
        .onAppear {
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
            }
        }
        .sheet(item: $editingRecipe) { item in
            RecipeEditorSheet(existing: item.recipe) { updated in
                studio.updateRecipe(item.recipe, with: updated)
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
                localError = error.localizedDescription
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
                    localError = String(localized: "Unable to read the selected cover image.")
                }
            case .failure(let error):
                localError = error.localizedDescription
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
                localError = error.localizedDescription
            }
        }
        .alert("Recipe Error", isPresented: Binding(
            get: { localError != nil },
            set: { if !$0 { localError = nil } }
        )) {
            Button("OK", role: .cancel) { localError = nil }
        } message: {
            Text(localError ?? "")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if studio.isICloudSyncEnabled {
            ToolbarItem(placement: .automatic) {
                Button {
                    studio.syncRecipesNow()
                } label: {
                    HStack(spacing: 5) {
                        if studio.recipeSyncStatus.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: studio.recipeSyncStatus.symbolName)
                                .foregroundStyle(studio.recipeSyncStatus.isWarning ? Color.komaWaiting : .secondary)
                        }
                        Text(studio.recipeSyncStatus.shortStatusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(studio.recipeSyncStatus.isWarning ? Color.komaWaiting : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .disabled(studio.recipeSyncStatus.isSyncing)
                .help(studio.recipeSyncStatus.shortStatusText)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if studio.isConnectingUSB {
                Button {
                    studio.cancelUSBRecipeConnect()
                } label: {
                    Label("Cancel", systemImage: "xmark")
                }
                .help("Cancel USB-C connection attempt")
            } else if studio.isUSBConnected {
                if studio.lastLiveSnapshot != nil {
                    Button {
                        studio.undoLiveLook()
                    } label: {
                        Label("Undo C0", systemImage: "arrow.uturn.backward")
                    }
                    .help("Restore previous live C0 camera settings")
                    .disabled(studio.isWorkingOnSlots)
                }

                Button {
                    Task { await studio.disconnectUSBRecipes() }
                } label: {
                    Label("Disconnect", systemImage: "cable.connector.slash")
                }
                .help("Disconnect USB-C camera")
                .disabled(studio.isWorkingOnSlots)
            } else {
                Button {
                    studio.connectUSBRecipes()
                } label: {
                    Label("Connect Camera", systemImage: "cable.connector")
                }
                .help("Connect a Fujifilm camera in USB RAW CONV. mode")
            }

            Button {
                showingImportPicker = true
            } label: {
                Label("Import JSON", systemImage: "square.and.arrow.down")
            }
            .help("Import recipes from a JSON file")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                showingNewRecipe = true
            } label: {
                Label("New Recipe", systemImage: "plus")
            }
            .help("Create a new film recipe (⌘N)")
        }
    }

    // MARK: - Floating Pill Toast (zero layout shift on VStack)

    private enum MacRecipeToast: Equatable {
        case busy(String, canCancel: Bool)
        case report(SlotReport)
        case info(String)
        case error(String)
    }

    private var displayedToast: MacRecipeToast? {
        if studio.isConnectingUSB {
            return .busy(
                studio.slotStatusMessage ?? String(localized: "Searching for camera in USB RAW CONV. mode…"),
                canCancel: true
            )
        }
        if studio.isWorkingOnSlots, let message = studio.slotStatusMessage {
            return .busy(message, canCancel: false)
        }
        return activeToast
    }

    private func presentToast(_ toast: MacRecipeToast, autoDismissAfter delay: Duration?) {
        toastDismissTask?.cancel()
        activeToast = toast
        guard let delay else { return }
        toastDismissTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissToast() }
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        if case .error = activeToast {
            studio.clearSlotError()
        }
        activeToast = nil
    }

    private func recipeToastPill(_ toast: MacRecipeToast) -> some View {
        let fill: Color
        switch toast {
        case .busy:
            fill = Color(red: 0.80, green: 0.47, blue: 0.06)
        case .report(let rep):
            fill = rep.isConfirmed
                ? Color(red: 0.11, green: 0.60, blue: 0.34)
                : Color(red: 0.80, green: 0.47, blue: 0.06)
        case .info:
            fill = Color(red: 0.11, green: 0.60, blue: 0.34)
        case .error:
            fill = Color(red: 0.80, green: 0.20, blue: 0.22)
        }

        return HStack(spacing: 8) {
            switch toast {
            case .busy(let message, let canCancel):
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if canCancel {
                    Button("Cancel") {
                        studio.cancelUSBRecipeConnect()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.20), in: Capsule())
                    .buttonStyle(.plain)
                }

            case .report(let rep):
                Image(systemName: rep.isConfirmed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                switch rep.verdict {
                case .confirmed:
                    Text(String(localized: "Saved \(rep.name) to C\(rep.slot)"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                case .partial(let notes):
                    Text(String(localized: "C\(rep.slot) \(rep.name): \(notes.first ?? "")"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                case .failed(let reason):
                    Text(String(localized: "C\(rep.slot) failed: \(reason)"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }

            case .info(let message):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

            case .error(let message):
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Button {
                    dismissToast()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(fill, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .contentShape(Capsule())
        .onTapGesture {
            if case .busy = toast { return }
            dismissToast()
        }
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
                        .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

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
            .disabled(studio.isWorkingOnSlots)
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
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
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
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .gridColumnAlignment(.trailing)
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
                Label("Favorites", systemImage: favoritesOnly ? "star.fill" : "star")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.button)
            .tint(Color.komaWaiting)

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

    // MARK: - Recipe Grid & Cards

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

                    if note.favorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.komaWaiting)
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

                let canPush = studio.isUSBConnected && !studio.isWorkingOnSlots
                HStack(spacing: 8) {
                    ZStack {
                        Label("Load C1–C7", systemImage: "square.and.arrow.down.on.square")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(Color.komaPrimaryButtonFg)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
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
                                .frame(height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .opacity(0.015)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .disabled(!canPush)

                    Button {
                        studio.applyLiveLook(recipe)
                    } label: {
                        Label("Try Live", systemImage: "dial.medium")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .disabled(!canPush)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.komaMacPaper)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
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
        .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

        Button {
            studio.applyLiveLook(recipe)
        } label: {
            Label("Try Live (C0)", systemImage: "dial.medium")
        }
        .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

        Divider()

        Button {
            var updated = note
            updated.favorite.toggle()
            studio.saveNote(updated, for: recipe)
        } label: {
            Label(
                note.favorite ? String(localized: "Remove Favorite") : String(localized: "Favorite"),
                systemImage: note.favorite ? "star.slash" : "star"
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
            studio.deleteRecipe(recipe)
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
    var commands: MacAppCommandsState

    private enum CanvasMode: String, CaseIterable, Identifiable {
        case raf = "RAF Source"
        case split = "Split"
        case rendered = "Rendered"
        var id: String { rawValue }
    }

    @State private var showingRAFPicker = false
    @State private var selectedRecipe: Recipe?
    @State private var evThirds: Int = 0
    @State private var fullResolution = false
    @State private var canvasMode: CanvasMode = .raf
    @State private var splitPosition: CGFloat = 0.5
    @State private var loadedRAFPreview: KomaImage?
    @State private var selectedOutputID: UUID?
    @State private var pickerError: String?
    @State private var isDropTargeted = false

    private var libraryRAFs: [ImportedPhoto] {
        transfer.importedDays.flatMap(\.photos).filter { $0.kind == .raw }
    }

    private var activeRecipe: Recipe? {
        if let selectedRecipe, studio.recipes.contains(selectedRecipe) {
            return selectedRecipe
        }
        return studio.recipes.first
    }

    private var activeOutput: RenderedRawOutput? {
        if let id = selectedOutputID, let found = studio.renderedOutputs.first(where: { $0.id == id }) {
            return found
        }
        return studio.renderedOutputs.first
    }

    private var subtitleText: String {
        if let info = studio.rawConvCameraInfo {
            return "\(info.model) · fw \(info.firmware)"
        }
        if studio.isConnectingRawConv {
            return String(localized: "Connecting in USB RAW CONV. mode…")
        }
        return String(localized: "In-camera X-Processor .RAF rendering")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            leftWorkbenchColumn
            rightControlPanel
                .frame(width: 340)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(Color.komaMacCanvas)
        .navigationTitle("RAW Lab")
        .onAppear {
            if selectedRecipe == nil {
                selectedRecipe = studio.recipes.first
            }
            consumePendingRawLabURL()
        }
        .onChange(of: commands.pendingRawLabURL) { _, _ in
            consumePendingRawLabURL()
        }
        .onChange(of: studio.renderedOutputs.first?.id) { _, newID in
            if let newID {
                selectedOutputID = newID
                canvasMode = .rendered
            }
        }
        .onChange(of: studio.loadedRAFName) { _, newName in
            guard let newName else {
                loadedRAFPreview = nil
                return
            }
            if let raf = libraryRAFs.first(where: { $0.fileName == newName }) {
                loadRAFPreview(from: raf.url)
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
                    loadExternalRAF(url, securityScoped: true)
                }
            case .failure(let error):
                pickerError = error.localizedDescription
            }
        }
        .alert("RAW Lab", isPresented: Binding(
            get: { pickerError != nil },
            set: { if !$0 { pickerError = nil } }
        )) {
            Button("OK", role: .cancel) { pickerError = nil }
        } message: {
            Text(pickerError ?? "")
        }
    }

    // MARK: - Left Column (Preview Canvas + RAF Filmstrip)

    private var leftWorkbenchColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            previewCanvas
            libraryRAFStrip
            if studio.renderedOutputs.count > 1 {
                renderedHistoryStrip
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var previewCanvas: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                Picker("Canvas", selection: $canvasMode) {
                    Text("RAF Source").tag(CanvasMode.raf)
                    Text("Split").tag(CanvasMode.split)
                        .disabled(activeOutput == nil || loadedRAFPreview == nil)
                    Text("Rendered").tag(CanvasMode.rendered)
                        .disabled(activeOutput == nil)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 264)
                .disabled(activeOutput == nil)

                Spacer()

                if canvasMode == .rendered, let output = activeOutput {
                    Text(String(format: "%@ · %.2fs", output.recipeName, output.totalMs / 1000))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))

                    Button {
                        MacLibraryActions.reveal([output.fileURL])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .help("Reveal rendered JPEG in Finder")
                    .environment(\.colorScheme, .dark)

                    ShareLink(item: output.fileURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .help("Share rendered JPEG")
                    .environment(\.colorScheme, .dark)
                } else if let name = studio.loadedRAFName {
                    Text(name)
                        .font(.caption.weight(.medium).monospaced())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(white: 0.1))

            // Darkroom mat
            ZStack {
                Color(white: 0.05)

                if canvasMode == .split,
                   let output = activeOutput,
                   let rendered = KomaImage(data: output.imageData),
                   let source = loadedRAFPreview {
                    splitComparisonCanvas(source: source, rendered: rendered)
                        .padding(18)
                        .transition(.opacity)
                } else if canvasMode == .rendered, let output = activeOutput, let image = KomaImage(data: output.imageData) {
                    Image(komaImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .id(output.id)
                        .transition(.opacity)
                } else if let preview = loadedRAFPreview {
                    Image(komaImage: preview)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .transition(.opacity)
                } else {
                    ContentUnavailableView {
                        Label(
                            studio.loadedRAFName == nil ? "Drop a .RAF File" : "RAF Loaded on Camera",
                            systemImage: "camera.aperture"
                        )
                    } description: {
                        Text(studio.rawConvCameraInfo == nil
                             ? "Connect your Fujifilm camera in USB RAW CONV. mode to load and render .RAF files."
                             : "Choose a .RAF from the filmstrip below or drop one onto this canvas.")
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
            .animation(KomaMacMotion.micro, value: loadedRAFPreview != nil)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            guard url.pathExtension.lowercased() == "raf" else {
                pickerError = String(localized: "Only Fujifilm .RAF files can be loaded into RAW Lab.")
                return false
            }
            guard studio.rawConvCameraInfo != nil else {
                pickerError = String(localized: "Connect your camera in USB RAW CONV. mode first.")
                return false
            }
            loadExternalRAF(url, securityScoped: false)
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
            ) {
                if libraryRAFs.count > 24 {
                    Text("Scroll for all \(libraryRAFs.count)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if libraryRAFs.isEmpty {
                Text("No .RAF files found in Koma Library. Import RAW frames or drop a .RAF onto the canvas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 10) {
                        ForEach(libraryRAFs) { raf in
                            let isActive = studio.loadedRAFName == raf.fileName
                            MacRAFThumbnailCell(
                                raf: raf,
                                isActive: isActive,
                                isDisabled: studio.rawConvCameraInfo == nil || studio.isRawConvBusy
                            ) {
                                studio.loadRAFForConversion(url: raf.url, securityScoped: false)
                                loadRAFPreview(from: raf.url)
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

    private var renderedHistoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(studio.renderedOutputs) { output in
                    let isSelected = activeOutput?.id == output.id && canvasMode == .rendered
                    Button {
                        selectedOutputID = output.id
                        canvasMode = .rendered
                    } label: {
                        HStack(spacing: 6) {
                            if let thumb = KomaImage(data: output.imageData) {
                                Image(komaImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 28, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(output.recipeName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text(String(format: "%.2fs", output.totalMs / 1000))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.14) : Color.komaSurface,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : Color.komaHairline, lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Right Control Panel

    private var rightControlPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                connectionPanel
                renderSettingsPanel
            }
        }
    }

    private var connectionPanel: some View {
        let connected = studio.rawConvCameraInfo != nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("X-Processor Link", systemImage: "cpu")
                    .font(KomaMacFont.sectionTitle)
                Spacer()
                KomaTagPill(
                    text: connected ? String(localized: "READY") : "USB RAW CONV.",
                    color: connected ? .komaActive : .secondary,
                    monospaced: true
                )
            }

            KomaTelemetryWell(cells: [
                .init(label: "MODE", value: connected ? String(localized: "Live") : "USB-C"),
                .init(label: "RAF", value: studio.loadedRAFName ?? String(localized: "None")),
                .init(label: "OUT", value: fullResolution ? String(localized: "Full") : String(localized: "Preview")),
            ])

            if studio.isConnectingRawConv {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Searching for camera…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        studio.cancelRawConverterConnect()
                    }
                    .buttonStyle(.bordered)
                }
            } else if !connected {
                Text("Set your camera to CONNECTION MODE › USB RAW CONV., then connect over USB-C.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    studio.connectRawConverter()
                } label: {
                    Label("Connect USB RAW CONV.", systemImage: "cable.connector")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(KomaMacInkButtonStyle())
                .disabled(studio.isRawConvBusy)
            } else {
                HStack(spacing: 8) {
                    Button {
                        showingRAFPicker = true
                    } label: {
                        Label(
                            studio.loadedRAFName == nil
                                ? String(localized: "Load .RAF…")
                                : String(localized: "Change .RAF…"),
                            systemImage: "doc.badge.plus"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KomaMacInkButtonStyle())
                    .disabled(studio.isRawConvBusy)

                    Button("Disconnect") {
                        Task { await studio.disconnectRawConverter() }
                    }
                    .buttonStyle(KomaMacSubtleButtonStyle())
                }
            }

            if let status = studio.rawConvStatus {
                MacStatusLED(
                    tint: studio.isConnectingRawConv ? .komaWaiting : .komaActive,
                    label: status,
                    isBusy: studio.isConnectingRawConv
                )
            }

            if let error = studio.rawConvError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.komaAlert)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 14)
        .animation(KomaMacMotion.panel, value: studio.isConnectingRawConv)
        .animation(KomaMacMotion.panel, value: studio.rawConvCameraInfo != nil)
    }

    private var renderSettingsPanel: some View {
        let canRender = studio.rawConvCameraInfo != nil
            && studio.loadedRAFResult != nil
            && activeRecipe != nil
            && !studio.isRawConvBusy

        return VStack(alignment: .leading, spacing: 14) {
            Text("Render Controls")
                .font(KomaMacFont.sectionTitle)

            VStack(alignment: .leading, spacing: 6) {
                Text("Recipe")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                if studio.recipes.isEmpty {
                    Text("Create a recipe in Recipes to render on camera.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    Picker("Recipe", selection: Binding<Recipe?>(
                        get: { activeRecipe },
                        set: { selectedRecipe = $0 }
                    )) {
                        ForEach(studio.recipes, id: \.self) { recipe in
                            Text("\(recipe.name) · \(recipe.filmSim.rawValue)")
                                .tag(Optional(recipe))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                        .font(.caption.weight(.semibold).monospacedDigit())
                    if evThirds != 0 {
                        Button("Reset") {
                            evThirds = 0
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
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

            Button {
                guard let recipe = activeRecipe else { return }
                let exposureEV = Double(evThirds) / 3.0
                studio.renderLoadedRAF(
                    recipe: recipe,
                    exposureEV: exposureEV,
                    fullResolution: fullResolution,
                    saveToPhotos: false
                )
            } label: {
                HStack(spacing: 8) {
                    if studio.isRawConvBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "wand.and.stars")
                    }
                    Text("Render on Camera")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(KomaMacInkButtonStyle())
            .disabled(!canRender)
        }
        .komaMacPaperCard(cornerRadius: 11, padding: 14)
        .animation(KomaMacMotion.panel, value: studio.isConnectingRawConv)
        .animation(KomaMacMotion.panel, value: studio.rawConvCameraInfo != nil)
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
        loadRAFPreview(from: url, securityScoped: false)
        canvasMode = .raf
        if studio.rawConvCameraInfo != nil && !studio.isRawConvBusy {
            studio.loadRAFForConversion(url: url, securityScoped: false)
        }
    }

    private func loadExternalRAF(_ url: URL, securityScoped: Bool) {
        studio.loadRAFForConversion(url: url, securityScoped: securityScoped)
        loadRAFPreview(from: url, securityScoped: securityScoped)
        canvasMode = .raf
    }

    private func loadRAFPreview(from url: URL, securityScoped: Bool = false) {
        Task.detached(priority: .userInitiated) {
            let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            var result: KomaImage?
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let range = ExifReader.rafEmbeddedJPEG(data) {
                let jpegData = data.subdata(in: range)
                let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
                if let src = CGImageSourceCreateWithData(jpegData as CFData, srcOpts) {
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1800,
                    ]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                        result = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            }
            let image = result
            await MainActor.run {
                loadedRAFPreview = image
            }
        }
    }
}

// MARK: - 3. Film Stats Workspace

struct MacFilmStatsView: View {
    @ObservedObject var studio: CameraStudioService
    @ObservedObject var transfer: PhotoTransferService

    @State private var showingFolderPicker = false
    @State private var pickerError: String?

    private var subtitleText: String {
        if studio.isScanningLooks {
            return String(localized: "Scanning Fujifilm EXIF metadata…")
        }
        if let counts = studio.lookCounts {
            return String(localized: "\(counts.frames) frames across \(counts.shootingDays) days")
        }
        return String(localized: "Film simulation breakdown from EXIF metadata")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let error = studio.lookError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.komaAlert)
                        .komaMacPaperCard(cornerRadius: 11, padding: 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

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

                if let counts = studio.lookCounts {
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

                            Text("Scan your Koma Library or any folder of Fujifilm photos to see which film simulations you shoot most.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 400)
                        }

                        HStack(spacing: 10) {
                            Button("Scan Library") {
                                studio.analyzeKomaLibrary()
                            }
                            .buttonStyle(KomaMacInkButtonStyle())

                            Button("Scan Folder…") {
                                showingFolderPicker = true
                            }
                            .buttonStyle(KomaMacSubtleButtonStyle())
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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingFolderPicker = true
                } label: {
                    Label("Scan Folder…", systemImage: "folder")
                }
                .disabled(studio.isScanningLooks)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    studio.analyzeKomaLibrary()
                } label: {
                    Label("Scan Library", systemImage: "photo.stack")
                }
                .disabled(studio.isScanningLooks)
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
                    studio.analyzeFolder(url, securityScoped: true)
                }
            case .failure(let error):
                pickerError = error.localizedDescription
            }
        }
        .alert("Film Stats", isPresented: Binding(
            get: { pickerError != nil },
            set: { if !$0 { pickerError = nil } }
        )) {
            Button("OK", role: .cancel) { pickerError = nil }
        } message: {
            Text(pickerError ?? "")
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
