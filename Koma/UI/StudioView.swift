//
//  StudioView.swift
//  Koma
//
//  Proposal B · Bento 4-Card Camera Lab:
//  Root Bento dashboard showcasing all four FujiKit studio capabilities at a glance
//  (C1–C7 Custom Slots, X-Processor RAW Lab, Film Stats breakdown, BLE Settings Backup),
//  pushing cleanly into focused workspaces via NavigationStack.
//

import FujiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum StudioDestination: Hashable {
    case journal
    case recipes
    case rawLab
    case filmStats
    case backup
}

struct StudioView: View {
    @EnvironmentObject private var model: AppModel
    @State private var path: [StudioDestination] = []

    private var studio: CameraStudioService { model.studio }
    private var bleReady: Bool { model.camera.state == .ready }

    private var cameraLabel: String {
        if let reported = model.camera.reportedModel, !reported.isEmpty {
            return CameraAssetCatalog.modelTitle(forCameraNamed: reported)
        }
        if let paired = model.camera.pairedCamera {
            return CameraAssetCatalog.modelTitle(for: paired)
        }
        return "Fujifilm"
    }

    private var totalStatsFrames: Int {
        if let counts = studio.lookCounts { return counts.frames }
        return model.transfer.frames.count
    }

    private var topEmulsionBars: [(color: Color, fraction: CGFloat)] {
        if let counts = studio.lookCounts, !counts.filmSimulations.isEmpty {
            let maxShot = max(1, counts.filmSimulations.map(\.shot).max() ?? 1)
            return counts.filmSimulations.prefix(3).map { row in
                (
                    color: FilmEmulsionStyle.swatch(forLabel: row.filmSimulation).color,
                    fraction: max(0.14, CGFloat(row.shot) / CGFloat(maxShot))
                )
            }
        }
        let photos = model.transfer.frames.map(\.primary)
        var tally: [String: Int] = [:]
        for p in photos {
            if let sim = p.filmSimulationLabel { tally[sim, default: 0] += 1 }
        }
        if !tally.isEmpty {
            let sorted = tally.sorted { $0.value > $1.value }.prefix(3)
            let maxVal = max(1, sorted.first?.value ?? 1)
            return sorted.map { item in
                (
                    color: FilmEmulsionStyle.swatch(forLabel: item.key).color,
                    fraction: max(0.14, CGFloat(item.value) / CGFloat(maxVal))
                )
            }
        }
        return [
            (FilmEmulsionStyle.swatch(for: .classicChrome).color.opacity(0.45), 0.78),
            (FilmEmulsionStyle.swatch(for: .classicNeg).color.opacity(0.45), 0.54),
            (FilmEmulsionStyle.swatch(for: .acros).color.opacity(0.45), 0.34),
        ]
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                KomaBackground()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        studioConnectionCard

                        recipesBentoCard

                        HStack(spacing: 12) {
                            rawLabBentoCard
                            filmStatsBentoCard
                        }

                        Button { path.append(.journal) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "map.fill").foregroundStyle(Color.komaActive)
                                Text("Photo Journal").font(.headline)
                                Spacer()
                                Text("\(model.transfer.frames.count)").monospacedDigit().foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                            }.komaCard(cornerRadius: 20, padding: 18, bordered: false)
                        }.buttonStyle(.plain)
                        backupBentoCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 110)
                    .animation(.smooth(duration: 0.32), value: studio.isUSBConnected)
                    .animation(.smooth(duration: 0.32), value: studio.isConnectingUSB)
                    .animation(.smooth(duration: 0.28), value: studio.slotStatusMessage)
                    .animation(.smooth(duration: 0.28), value: studio.slotError)
                    .animation(.smooth(duration: 0.32), value: studio.cameraSlots.count)
                    .animation(.smooth(duration: 0.32), value: studio.recipes.count)
                    .animation(.smooth(duration: 0.32), value: studio.isBackingUpBLE)
                }
            }
            .komaNavTitle("Studio")
            .toolbar {
                if #unavailable(iOS 26.0) {
                    ToolbarItem(placement: .topBarTrailing) {
                        studioStatusPill
                    }
                }
            }
            .navigationDestination(for: StudioDestination.self) { dest in
                switch dest {
                case .journal:
                    PhotoJournal(transfer: model.transfer)
                case .recipes:
                    RecipesWorkspaceView()
                case .rawLab:
                    RawLabWorkspaceView()
                case .filmStats:
                    FilmStatsWorkspaceView()
                case .backup:
                    BackupWorkspaceView()
                }
            }
        }
    }

    // MARK: - Toolbar Status Pill

    private var studioStatusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill((bleReady || studio.isUSBConnected) ? Color.komaActive : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text(headerPillLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var headerPillLabel: String {
        if studio.isUSBConnected { return "\(cameraLabel) · USB" }
        if bleReady { return "\(cameraLabel) · BLE" }
        return String(localized: "Offline")
    }

    // MARK: - Root USB-C Connection Card

    private var studioConnectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            (studio.isUSBConnected ? Color.komaActive : (studio.isConnectingUSB ? Color.komaWaiting : Color.secondary))
                                .opacity(0.14)
                        )
                        .frame(width: 40, height: 40)

                    if studio.isConnectingUSB {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.komaWaiting)
                    } else {
                        Image(systemName: studio.isUSBConnected ? "cable.connector" : "cable.connector.horizontal")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(studio.isUSBConnected ? Color.komaActive : .primary)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(rootConnectHeadline)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(.numericText())

                    if studio.isUSBConnected {
                        HStack(spacing: 6) {
                            KomaTagPill(
                                text: String(localized: "\(studio.cameraSlots.count) slots"),
                                color: .komaActive,
                                monospaced: true
                            )
                            if let fw = studio.usbCameraFirmware {
                                KomaTagPill(
                                    text: "fw \(fw)",
                                    color: studio.usbWriteStatus == .verified ? .secondary : .komaWaiting,
                                    monospaced: true
                                )
                            }
                        }
                    } else {
                        Text("USB RAW CONV. mode")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if studio.isConnectingUSB {
                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            studio.cancelUSBRecipeConnect()
                        }
                    } label: {
                        Text("Cancel")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Color.komaAlert.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else if studio.isUSBConnected {
                    Button {
                        Task { await studio.disconnectUSBRecipes() }
                    } label: {
                        Text("Disconnect")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Color.komaAlert.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(studio.isWorkingOnSlots)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) {
                            studio.connectUSBRecipes()
                        }
                    } label: {
                        Text("Connect")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.komaPrimaryButtonFg)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(Color.komaPrimaryButtonBg, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(studio.isWorkingOnSlots)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }

            if let err = studio.slotError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.komaAlert)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaCard(cornerRadius: 22, padding: 14, bordered: false)
    }

    private var rootConnectHeadline: String {
        if studio.isConnectingUSB { return String(localized: "Searching…") }
        if studio.isUSBConnected {
            if let model = studio.usbCameraModel { return model }
            return studio.isUsingDemoUSB
                ? String(localized: "Demo X100VI")
                : String(localized: "USB-C Camera")
        }
        return String(localized: "Camera Link")
    }

    // MARK: - Bento 1: Full-Width C1–C7 Custom Slots

    private var recipesBentoCard: some View {
        Button {
            path.append(.recipes)
        } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("C1–C7 Custom Slots")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 6) {
                            KomaTagPill(
                                text: String(localized: "\(studio.recipes.count) recipes"),
                                color: .orange,
                                icon: "film"
                            )
                            if studio.isUSBConnected {
                                KomaTagPill(
                                    text: String(localized: "\(studio.cameraSlots.count) synced"),
                                    color: .komaActive,
                                    icon: "checkmark.circle.fill"
                                )
                            }
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }

                // 7-slot C1–C7 indicator strip
                HStack(spacing: 6) {
                    ForEach(1...7, id: \.self) { slot in
                        let dotColor = slotDotColor(for: slot)
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(dotColor)
                                .frame(width: 16, height: 4)
                            Text("C\(slot)")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(dotColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .komaCard(cornerRadius: 24, padding: 16, bordered: false)
        }
        .buttonStyle(BentoCardPressStyle())
    }

    private func slotDotColor(for slot: Int) -> Color {
        if let snap = studio.cameraSlots.first(where: { $0.slot == slot }) {
            let fields = SlotFields(snapshot: snap)
            return FilmEmulsionStyle.swatch(forLabel: fields.filmSim).color
        }
        if slot - 1 < studio.recipes.count {
            return FilmEmulsionStyle.swatch(for: studio.recipes[slot - 1].filmSim).color
        }
        return Color.secondary.opacity(0.32)
    }

    // MARK: - Bento 2: Square RAW Lab Card

    private var rawLabBentoCard: some View {
        Button {
            path.append(.rawLab)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    ZStack {
                        Circle()
                            .fill(Color.komaSubtleFill)
                            .frame(width: 38, height: 38)
                        Image(systemName: "cpu")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                    }

                    Spacer()

                    KomaTagPill(
                        text: studio.rawConvCameraInfo != nil ? String(localized: "LIVE") : "USB-C",
                        color: studio.rawConvCameraInfo != nil ? .komaActive : .secondary,
                        monospaced: true
                    )
                }

                Spacer(minLength: 20)

                VStack(alignment: .leading, spacing: 4) {
                    Text("RAW Lab")
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(.primary)
                    Text(studio.loadedRAFName ?? "X-Processor .RAF")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 166, alignment: .leading)
            .komaCard(cornerRadius: 22, padding: 15, bordered: false)
        }
        .buttonStyle(BentoCardPressStyle())
    }

    // MARK: - Bento 3: Square Film Stats Card

    private var filmStatsBentoCard: some View {
        Button {
            path.append(.filmStats)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text("LOOKS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.0)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(totalStatsFrames) FR")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(totalStatsFrames > 0 ? Color.komaActive : Color.secondary)
                }

                Spacer(minLength: 14)

                VStack(spacing: 6) {
                    ForEach(Array(topEmulsionBars.enumerated()), id: \.offset) { _, bar in
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color.komaSubtleFill)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(bar.color)
                                    .frame(width: max(8, geo.size.width * bar.fraction))
                            }
                        }
                        .frame(height: 6)
                    }
                }

                Spacer(minLength: 16)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Film Stats")
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("Film simulations")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 166, alignment: .leading)
            .komaCard(cornerRadius: 22, padding: 15, bordered: false)
        }
        .buttonStyle(BentoCardPressStyle())
    }

    // MARK: - Bento 4: Full-Width BLE Settings Backup Card

    private var backupBentoCard: some View {
        HStack(spacing: 12) {
            Button {
                path.append(.backup)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.komaSubtleFill)
                            .frame(width: 42, height: 42)
                        Image(systemName: "externaldrive")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("BLE Settings Backup")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(backupSubtitle)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if bleReady {
                Button {
                    model.startBLESettingsBackup()
                } label: {
                    Group {
                        if studio.isBackingUpBLE {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Color.komaPrimaryButtonFg)
                        } else {
                            Text("Backup")
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(studio.isBackingUpBLE)
            } else {
                Button {
                    path.append(.backup)
                } label: {
                    Text("Open")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .komaGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .komaCard(cornerRadius: 24, padding: 15, bordered: false)
    }

    private var backupSubtitle: String {
        if studio.isBackingUpBLE {
            return String(localized: "Downloading · \(studio.bleBackupBytes / 1024) KB…")
        }
        if let latest = studio.savedBackups.first {
            let ck = latest.probe.checksumStored != nil ? String(localized: "Checksum OK") : String(localized: "Saved")
            return "\(latest.size / 1024) KB · \(ck)"
        }
        return String(localized: ".dat via BLE")
    }
}

private struct BentoCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - 1. Recipes Workspace (C1–C7 & Live C0)

private struct EditingRecipeItem: Identifiable {
    let id = UUID()
    let recipe: Recipe
}

struct RecipesWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @State private var showingNewRecipeSheet = false
    @State private var editingRecipe: EditingRecipeItem?
    @State private var showingRecipeImportPicker = false
    @State private var query = ""
    @State private var favorites = false
    @State private var category: String?
    @State private var change: SlotChange?
    @State private var activeToastReport: SlotReport?
    @State private var toastDismissTask: Task<Void, Never>?
    @AppStorage("recipesCompactGrid") private var compactGrid = true

    private var visibleRecipes: [Recipe] {
        studio.recipes.filter { recipe in
            let note = studio.notes[recipe] ?? RecipeNote()
            return (!favorites || note.favorite) && (category == nil || category == note.category)
                && (query.isEmpty || [recipe.name, recipe.filmSim.rawValue, note.category, recipe.why]
                    .contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    private var recipeFilters: some View {
        KomaGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.24)) { favorites.toggle() }
                } label: {
                    Label("Favorites", systemImage: favorites ? "heart.fill" : "heart")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(favorites ? Color.red : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .komaGlassCapsule(tint: favorites ? .red : nil, interactive: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)

                Menu {
                    Button("All categories") {
                        withAnimation(.snappy(duration: 0.24)) { category = nil }
                    }
                    ForEach(Set(studio.notes.values.map(\.category).filter { !$0.isEmpty }).sorted(), id: \.self) { name in
                        Button(name) {
                            withAnimation(.snappy(duration: 0.24)) { category = name }
                        }
                    }
                } label: {
                    Label(category ?? String(localized: "All Categories"), systemImage: "line.3.horizontal.decrease")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .komaGlassCapsule(interactive: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .hoverEffect(.highlight)

                Spacer()

                if horizontalSizeClass != .regular {
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            compactGrid.toggle()
                        }
                    } label: {
                        Image(systemName: compactGrid ? "rectangle.grid.1x2" : "square.grid.2x2")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 30)
                            .komaGlassCapsule(interactive: true)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(compactGrid ? String(localized: "Single Column") : String(localized: "Two Columns"))
                }
            }
        }
    }

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    // USB-C Hardware Link Card
                    usbLinkCard

                    // C1–C7 Live Camera Slots Strip
                    if !studio.cameraSlots.isEmpty {
                        cameraSlotsSection
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // Film Recipes Header + Filters + 2-Column Grid
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 8) {
                            Text("FILM RECIPES")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .tracking(1.2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if studio.isICloudSyncEnabled {
                                Button {
                                    studio.syncRecipesNow()
                                } label: {
                                    HStack(spacing: 4) {
                                        if studio.recipeSyncStatus.isSyncing {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else {
                                            Image(systemName: studio.recipeSyncStatus.symbolName)
                                                .font(.system(size: 10.5, weight: .semibold))
                                        }
                                        Text(studio.recipeSyncStatus.shortStatusText)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .foregroundStyle(studio.recipeSyncStatus.isWarning ? Color.komaWaiting : .secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(studio.recipeSyncStatus.isSyncing)
                            }
                            Text("\(visibleRecipes.count)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .contentTransition(.numericText())
                        }

                        recipeFilters

                        if visibleRecipes.isEmpty {
                            Text("No matching recipes")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 28)
                        } else {
                            let isRegular = horizontalSizeClass == .regular
                            let columns = isRegular
                                ? [GridItem(.adaptive(minimum: 250, maximum: 330), spacing: 14)]
                                : (compactGrid
                                    ? [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)]
                                    : [GridItem(.flexible())])
                            LazyVGrid(columns: columns, spacing: isRegular ? 14 : 11) {
                                ForEach(visibleRecipes, id: \.self) { recipe in
                                    filmRecipeCard(recipe, isCompact: isRegular ? false : compactGrid)
                                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
                                        .hoverEffect(.highlight)
                                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                                        .onTapGesture {
                                            editingRecipe = EditingRecipeItem(recipe: recipe)
                                        }
                                        .contextMenu {
                                            Button {
                                                editingRecipe = EditingRecipeItem(recipe: recipe)
                                            } label: {
                                                Label("Edit Recipe", systemImage: "pencil")
                                            }

                                            let isFav = studio.notes[recipe]?.favorite == true
                                            Button {
                                                var updated = studio.notes[recipe] ?? RecipeNote()
                                                updated.favorite.toggle()
                                                withAnimation(.snappy(duration: 0.22)) {
                                                    studio.saveNote(updated, for: recipe)
                                                }
                                            } label: {
                                                Label(
                                                    isFav ? String(localized: "Remove Favorite") : String(localized: "Favorite"),
                                                    systemImage: isFav ? "heart.slash" : "heart"
                                                )
                                            }

                                            Button {
                                                withAnimation(.smooth(duration: 0.28)) {
                                                    studio.duplicateRecipe(recipe)
                                                }
                                            } label: {
                                                Label("Duplicate", systemImage: "doc.on.doc")
                                            }

                                            if studio.isUSBConnected && !studio.isWorkingOnSlots {
                                                Divider()
                                                Menu {
                                                    ForEach(1...7, id: \.self) { slot in
                                                        Button("Load into C\(slot)") {
                                                            change = SlotChange(operation: .write(recipe, slot))
                                                        }
                                                    }
                                                } label: {
                                                    Label("Load into C1–C7", systemImage: "square.and.arrow.down.on.square")
                                                }

                                                Button {
                                                    studio.applyLiveLook(recipe)
                                                } label: {
                                                    Label("Try Live (C0)", systemImage: "dial.medium")
                                                }
                                            }

                                            Divider()

                                            Button(role: .destructive) {
                                                withAnimation(.smooth(duration: 0.28)) {
                                                    studio.deleteRecipe(recipe)
                                                }
                                            } label: {
                                                Label("Delete Recipe", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, isInSplitView ? 28 : 110)
            }
            .animation(.smooth(duration: 0.32), value: studio.isUSBConnected)
            .animation(.smooth(duration: 0.32), value: studio.isConnectingUSB)
            .animation(.smooth(duration: 0.28), value: studio.slotStatusMessage)
            .animation(.smooth(duration: 0.28), value: studio.slotError)
            .animation(.smooth(duration: 0.32), value: studio.cameraSlots.count)
            .animation(.smooth(duration: 0.28), value: visibleRecipes.count)
            .animation(.spring(response: 0.38, dampingFraction: 0.85), value: compactGrid)
        }
        .overlay(alignment: .top) {
            if let rep = activeToastReport {
                writeResultToast(rep)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { dismissToast() }
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: activeToastReport != nil)
        .onChange(of: studio.lastSlotReportEventID) { _, eventID in
            if eventID != nil {
                showLatestWriteToast()
            }
        }
        .onDisappear { toastDismissTask?.cancel() }
        .navigationTitle("C1–C7 Recipes")
        .searchable(text: $query, prompt: "Recipe, film or category")
        .sheet(item: $change) { SlotReview(studio: studio, change: $0) }
        .navigationBarTitleDisplayMode(.inline)
        .background {
            Button("New Recipe") { showingNewRecipeSheet = true }
                .keyboardShortcut("n", modifiers: .command)
                .labelsHidden()
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showingNewRecipeSheet = true } label: {
                        Label("New Recipe", systemImage: "plus")
                    }
                    Button { showingRecipeImportPicker = true } label: {
                        Label("Import JSON", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
        }
        .sheet(isPresented: $showingNewRecipeSheet) {
            RecipeEditorSheet { recipe in
                withAnimation(.smooth(duration: 0.28)) {
                    studio.addRecipe(recipe)
                }
            }
        }
        .sheet(item: $editingRecipe) { item in
            RecipeEditorSheet(existing: item.recipe) { updated in
                withAnimation(.smooth(duration: 0.28)) {
                    studio.updateRecipe(item.recipe, with: updated)
                }
            }
        }
        .fileImporter(
            isPresented: $showingRecipeImportPicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                withAnimation(.smooth(duration: 0.28)) {
                    studio.importRecipes(from: url)
                }
            }
        }
    }

    private var usbLinkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    if studio.isConnectingUSB {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Circle()
                            .fill(studio.isUSBConnected ? Color.komaActive : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                    }
                }
                .frame(width: 14, height: 14)

                VStack(alignment: .leading, spacing: 1) {
                    Text(usbLinkHeadline)
                        .font(.subheadline.weight(.semibold))
                        .contentTransition(.numericText())
                    Text(usbLinkSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer()
            }

            HStack(spacing: 10) {
                if studio.isConnectingUSB {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Connecting…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            studio.cancelUSBRecipeConnect()
                        }
                    } label: {
                        Text("Cancel")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                } else if studio.isUSBConnected {
                    Button {
                        Task {
                            await studio.disconnectUSBRecipes()
                        }
                    } label: {
                        Text("Disconnect")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(studio.isWorkingOnSlots)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))

                    if studio.lastLiveSnapshot != nil {
                        Button {
                            withAnimation(.smooth(duration: 0.28)) {
                                studio.undoLiveLook()
                            }
                        } label: {
                            Label("Undo C0", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.komaWaiting)
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                    }
                } else {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) {
                            studio.connectUSBRecipes()
                        }
                    } label: {
                        Label("Connect USB-C", systemImage: "cable.connector")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Color.komaPrimaryButtonFg)
                    }
                    .buttonStyle(.plain)
                    .disabled(studio.isWorkingOnSlots)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }

            if let msg = studio.slotStatusMessage {
                Text(msg)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(studio.isConnectingUSB ? Color.komaWaiting : Color.komaActive)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let err = studio.slotError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.komaAlert)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private var usbLinkHeadline: String {
        if studio.isConnectingUSB { return String(localized: "Searching for USB-C Camera…") }
        if studio.isUSBConnected {
            if let model = studio.usbCameraModel { return model }
            return studio.isUsingDemoUSB
                ? String(localized: "Demo X100VI Connected")
                : String(localized: "USB-C Camera Linked")
        }
        return String(localized: "USB-C Recipe Link")
    }

    private var usbLinkSubtitle: String {
        if studio.isConnectingUSB { return String(localized: "Set camera to USB RAW CONV. mode") }
        if studio.isUSBConnected {
            if let fw = studio.usbCameraFirmware {
                return String(localized: "fw \(fw) · \(studio.cameraSlots.count) slots synced")
            }
            return String(localized: "\(studio.cameraSlots.count) slots synced")
        }
        return String(localized: "USB RAW CONV. mode")
    }

    private var cameraSlotsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CAMERA SLOTS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                Spacer()
                if let backupURL = studio.lastSlotBackupURL {
                    Menu {
                        Button {
                            if let backup = studio.latestBackup() {
                                change = SlotChange(operation: .restore(backup))
                            }
                        } label: {
                            Label("Restore to Camera", systemImage: "arrow.counterclockwise")
                        }
                        .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

                        ShareLink(item: backupURL) {
                            Label("Export Backup File", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Label("Backup", systemImage: "clock.arrow.circlepath")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.komaSubtleFill, in: Capsule())
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(studio.cameraSlots, id: \.slot) { snap in
                        let fields = SlotFields(snapshot: snap)
                        let sw = FilmEmulsionStyle.swatch(forLabel: fields.filmSim)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("C\(fields.slot)")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color.komaPrimaryButtonFg)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                                Spacer()
                                KomaTagPill(text: fields.dynamicRange, color: .secondary, monospaced: true)
                            }
                            Text(fields.name.isEmpty ? String(localized: "Unnamed") : fields.name)
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                            KomaTagPill(text: fields.filmSim, color: sw.color)
                            Text("R\(fields.wbShiftR) B\(fields.wbShiftB)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        .frame(width: 146, alignment: .leading)
                        .padding(12)
                        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.komaHairline, lineWidth: 1)
                        )
                        .hoverEffect(.highlight)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .komaHorizontalScrollFade()
            .padding(.horizontal, -20)
        }
    }

    private func showLatestWriteToast() {
        guard let latest = studio.lastSlotReports.first else { return }
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.84)) {
            activeToastReport = latest
        }
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissToast() }
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        withAnimation(.smooth(duration: 0.28)) {
            activeToastReport = nil
        }
    }

    private func writeResultToast(_ rep: SlotReport) -> some View {
        let fill: Color = rep.isConfirmed
            ? Color(red: 0.11, green: 0.60, blue: 0.34)
            : Color(red: 0.80, green: 0.47, blue: 0.06)

        return HStack(spacing: 10) {
            Image(systemName: rep.isConfirmed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text("C\(rep.slot)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.20), in: Capsule())
                    Text(rep.name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                switch rep.verdict {
                case .confirmed:
                    Text("Read-back verified")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.88))
                case .partial(let notes):
                    Text(notes.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(1)
                case .failed(let reason):
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(fill, in: Capsule())
        .shadow(color: .black.opacity(0.20), radius: 14, y: 6)
    }

    private func filmRecipeCard(_ recipe: Recipe, isCompact: Bool) -> some View {
        let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
        let note = studio.notes[recipe] ?? RecipeNote()
        let wbShort = "R\(recipe.wbShiftR >= 0 ? "+\(recipe.wbShiftR)" : "\(recipe.wbShiftR)") B\(recipe.wbShiftB >= 0 ? "+\(recipe.wbShiftB)" : "\(recipe.wbShiftB)")"
        let toneShort = "H\(Self.signedHalf(recipe.highlight)) S\(Self.signedHalf(recipe.shadow))"
        let canPushToCamera = studio.isUSBConnected && !studio.isWorkingOnSlots

        return VStack(alignment: .leading, spacing: 0) {
            if let data = note.cover, let image = UIImage(data: data) {
                Color.clear.frame(height: isCompact ? 68 : 112).overlay {
                    Image(uiImage: image).resizable().scaledToFill()
                }
                .clipped()
            }

            VStack(alignment: .leading, spacing: 0) {
                // Row 1: Title-first 2-line serif header (top-right ⋯ lives in overlay so it never inflates spacing)
                Text(recipe.name)
                    .font(.system(size: isCompact ? 15 : 17.5, weight: .bold, design: .serif))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: isCompact ? 37 : nil, alignment: .topLeading)
                    .padding(.trailing, isCompact ? 24 : 30)

                // Row 2: Tightly bonded film simulation + DR + favorite (5pt below title)
                HStack(spacing: 5) {
                    Text(recipe.filmSim.rawValue)
                        .font(.system(size: isCompact ? 11 : 12.5, weight: .semibold))
                        .foregroundStyle(swatch.color)
                        .lineLimit(1)

                    Text(recipe.dynamicRange.rawValue)
                        .font(.system(size: isCompact ? 9.5 : 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isCompact ? .tertiary : .secondary)
                        .lineLimit(1)

                    if !isCompact, !note.category.isEmpty {
                        KomaTagPill(text: note.category, color: .indigo, icon: "tag.fill")
                    }

                    Spacer(minLength: 2)

                    if note.favorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: isCompact ? 10 : 11, weight: .semibold))
                            .foregroundStyle(.pink)
                    }
                }
                .padding(.top, isCompact ? 5 : 6)

                if isCompact, !note.category.isEmpty {
                    Text(note.category)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.indigo)
                        .lineLimit(1)
                        .padding(.top, 3)
                }

                if !isCompact, !recipe.why.isEmpty {
                    Text(recipe.why)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.top, 6)
                }

                Spacer(minLength: isCompact ? 8 : 10)

                // Row 3: Specs
                if isCompact {
                    VStack(spacing: 0) {
                        Divider()
                            .overlay(Color.komaHairline)
                        HStack(spacing: 4) {
                            Text(wbShort)
                            Spacer(minLength: 4)
                            Text(toneShort)
                        }
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 7)
                    }
                } else {
                    KomaTelemetryWell(cells: [
                        .init(label: "WB SHIFT", value: wbShort),
                        .init(label: "TONE", value: toneShort),
                        .init(label: "GRAIN", value: recipe.grain == .off ? String(localized: "Off") : recipe.grain.rawValue.replacingOccurrences(of: " ", with: "·")),
                    ])
                }

                // Row 4: Action controls
                HStack(spacing: isCompact ? 5 : 8) {
                    Menu {
                        ForEach(1...7, id: \.self) { slot in
                            Button("Load into C\(slot)") {
                                change = SlotChange(operation: .write(recipe, slot))
                            }
                        }
                    } label: {
                        Group {
                            if isCompact {
                                Text("Load")
                            } else {
                                Label("Load C1–C7", systemImage: "square.and.arrow.down.on.square")
                            }
                        }
                        .font(.system(size: isCompact ? 11.5 : 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: isCompact ? 32 : 40)
                        .background(
                            canPushToCamera ? Color.komaPrimaryButtonBg : Color.komaSubtleFill,
                            in: RoundedRectangle(cornerRadius: isCompact ? 8 : 10, style: .continuous)
                        )
                        .foregroundStyle(canPushToCamera ? Color.komaPrimaryButtonFg : Color.secondary.opacity(0.65))
                    }
                    .hoverEffect(.highlight)
                    .disabled(!canPushToCamera)

                    Button {
                        studio.applyLiveLook(recipe)
                    } label: {
                        Group {
                            if isCompact {
                                Image(systemName: "dial.medium")
                                    .frame(width: 34, height: 32)
                            } else {
                                Label("Try Live", systemImage: "dial.medium")
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                            }
                        }
                        .font(.system(size: isCompact ? 12 : 13, weight: .semibold))
                        .foregroundStyle(canPushToCamera ? Color.primary : Color.secondary.opacity(0.65))
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: isCompact ? 8 : 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(!canPushToCamera)
                    .accessibilityLabel(String(localized: "Try Live"))
                }
                .padding(.top, isCompact ? 8 : 10)
            }
            .padding(.top, isCompact ? 11 : 14)
            .padding(.bottom, isCompact ? 10 : 14)
            .padding(.leading, isCompact ? 17 : 21)
            .padding(.trailing, isCompact ? 11 : 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(swatch.color)
                    .frame(width: isCompact ? 3.5 : 4)
                    .padding(.vertical, isCompact ? 11 : 14)
                    .padding(.leading, isCompact ? 7 : 9)
            }
            .overlay(alignment: .topTrailing) {
                RecipeActionMenu(
                    studio: studio,
                    recipe: recipe,
                    compact: isCompact,
                    onEdit: { editingRecipe = EditingRecipeItem(recipe: recipe) },
                    onDelete: {
                        withAnimation(.smooth(duration: 0.28)) {
                            studio.deleteRecipe(recipe)
                        }
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: isCompact ? 18 : 20, style: .continuous))
        .komaCard(cornerRadius: isCompact ? 18 : 20, padding: 0)
    }

    private static func signedHalf(_ v: Double) -> String {
        let formatted = v.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", abs(v))
            : String(format: "%.1f", abs(v))
        if v > 0 { return "+\(formatted)" }
        if v < 0 { return "-\(formatted)" }
        return "0"
    }
}

// MARK: - 2. RAW Lab Workspace (USB-C X-Processor)

struct RawLabWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @State private var showingRAFPicker = false
    @State private var selectedRawRecipe: Recipe?
    @State private var rawExposureThirds: Int = 0
    @State private var rawFullResolution = false
    @State private var rawSaveToPhotos = true

    private var studio: CameraStudioService { model.studio }

    private var activeRawRecipe: Recipe? {
        if let selectedRawRecipe, studio.recipes.contains(selectedRawRecipe) {
            return selectedRawRecipe
        }
        return studio.recipes.first
    }

    private var recipeSelectionBinding: Binding<Recipe?> {
        Binding(
            get: { activeRawRecipe },
            set: { selectedRawRecipe = $0 }
        )
    }

    private var evSliderBinding: Binding<Double> {
        Binding(
            get: { Double(rawExposureThirds) },
            set: { rawExposureThirds = Int($0.rounded()) }
        )
    }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                Group {
                    if horizontalSizeClass == .regular {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 16) {
                                rawPreviewColumn
                                libraryRAFStrip
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 16) {
                                rawConnectionCard
                                rawRenderControlsCard
                            }
                            .frame(minWidth: 320, maxWidth: 400)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            rawConnectionCard
                            libraryRAFStrip
                            rawRenderControlsCard
                            rawRenderedOutputsList
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, isInSplitView ? 28 : 110)
                .animation(.smooth(duration: 0.3), value: studio.isConnectingRawConv)
                .animation(.smooth(duration: 0.3), value: studio.rawConvCameraInfo != nil)
                .animation(.smooth(duration: 0.28), value: studio.rawConvStatus)
                .animation(.smooth(duration: 0.28), value: studio.rawConvError)
            }
        }
        .navigationTitle("RAW Lab")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingRAFPicker,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                studio.loadRAFForConversion(url: url, securityScoped: true)
            }
        }
    }

    private var rawConnectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.komaSubtleFill)
                        .frame(width: 44, height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 0.75))
                    Image(systemName: "cpu")
                        .font(.system(size: 18, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("X-Processor RAW Lab")
                        .font(.system(size: 16.5, weight: .bold))
                    Text(studio.rawConvCameraInfo.map { "\($0.model) · fw \($0.firmware)" } ?? "USB-C X-Processor")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            KomaTelemetryWell(cells: [
                .init(label: "01 LINK", value: studio.rawConvCameraInfo != nil ? String(localized: "Ready") : "USB-C"),
                .init(label: "02 RAF", value: studio.loadedRAFName ?? String(localized: "None")),
                .init(label: "03 OUT", value: rawFullResolution ? String(localized: "Full") : String(localized: "Preview")),
            ])

            if studio.isConnectingRawConv {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Connecting…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .komaGlassSurface(in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            studio.cancelRawConverterConnect()
                        }
                    } label: {
                        Text("Cancel")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .padding(.horizontal, 18)
                            .frame(height: 46)
                            .komaGlassSurface(
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous),
                                tint: Color.komaAlert,
                                interactive: true
                            )
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if studio.rawConvCameraInfo == nil {
                Button {
                    withAnimation(.smooth(duration: 0.3)) {
                        studio.connectRawConverter()
                    }
                } label: {
                    Label("Connect USB-C (RAW CONV.)", systemImage: "cable.connector")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(studio.isUSBBusy)
            } else {
                HStack(spacing: 10) {
                    Button {
                        showingRAFPicker = true
                    } label: {
                        Label(studio.loadedRAFName == nil ? String(localized: "Load .RAF File") : String(localized: "Change .RAF"), systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .foregroundStyle(Color.komaPrimaryButtonFg)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(studio.isUSBBusy)

                    Button {
                        Task { await studio.disconnectRawConverter() }
                    } label: {
                        Text("End")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .frame(height: 46)
                            .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(studio.isUSBBusy)
                }
            }

            if let status = studio.rawConvStatus {
                Text(status)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(studio.isConnectingRawConv ? Color.komaWaiting : Color.komaActive)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let err = studio.rawConvError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.komaAlert)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    @ViewBuilder
    private var libraryRAFStrip: some View {
        let localRAFs = model.transfer.importedDays.flatMap(\.photos).filter { $0.kind == .raw }
        if studio.rawConvCameraInfo != nil && !localRAFs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("LIBRARY RAFS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(localRAFs.prefix(15)) { raf in
                            Button {
                                studio.loadRAFForConversion(url: raf.url, securityScoped: false)
                            } label: {
                                Text(raf.fileName)
                                    .font(.caption.weight(.semibold).monospaced())
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(Color.komaSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rawRenderControlsCard: some View {
        if studio.loadedRAFResult != nil, !studio.recipes.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("RENDER RECIPE")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Recipe", selection: recipeSelectionBinding) {
                        ForEach(studio.recipes, id: \.self) { recipe in
                            Text("\(recipe.name) · \(recipe.filmSim.rawValue)")
                                .tag(Optional(recipe))
                        }
                    }
                    .pickerStyle(.menu)
                }

                VStack(spacing: 6) {
                    HStack {
                        Text("EXPOSURE COMP")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(PhotoFormatting.evDisplay(thirds: rawExposureThirds))
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    Slider(value: evSliderBinding, in: -6...9, step: 1)
                        .tint(.primary)
                }

                HStack(spacing: 12) {
                    Toggle("Full Size", isOn: $rawFullResolution)
                        .font(.caption.weight(.medium))
                        .tint(.green)
                    Toggle("Save to Photos", isOn: $rawSaveToPhotos)
                        .font(.caption.weight(.medium))
                        .tint(.green)
                }

                Button {
                    guard let recipe = activeRawRecipe else { return }
                    studio.renderLoadedRAF(
                        recipe: recipe,
                        exposureEV: Double(rawExposureThirds) / 3.0,
                        fullResolution: rawFullResolution,
                        saveToPhotos: rawSaveToPhotos
                    )
                } label: {
                    ZStack {
                        Text("Render on X-Processor")
                            .font(.subheadline.weight(.semibold))
                            .opacity(studio.isRawConvBusy ? 0 : 1)
                        if studio.isRawConvBusy {
                            ProgressView().tint(Color.komaPrimaryButtonFg)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(studio.isRawConvBusy || activeRawRecipe == nil)
            }
            .komaCard(cornerRadius: 22, padding: 16)
        }
    }

    @ViewBuilder
    private var rawPreviewColumn: some View {
        if studio.renderedOutputs.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "wand.and.rays")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
                    .background(Color.komaSubtleFill, in: Circle())
                Text(studio.loadedRAFName ?? String(localized: "X-Processor Preview"))
                    .font(.headline)
                Text(
                    studio.loadedRAFResult != nil
                        ? String(localized: "Choose a film recipe and exposure compensation on the right, then render on your camera's X-Processor.")
                        : String(localized: "Connect a Fujifilm camera over USB-C and load a .RAF file to see rendered previews here.")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, minHeight: 340)
            .komaCard(cornerRadius: 22, padding: 24)
        } else {
            rawRenderedOutputsList
        }
    }

    private var rawRenderedOutputsList: some View {
        ForEach(studio.renderedOutputs) { output in
            VStack(alignment: .leading, spacing: 10) {
                if let img = UIImage(data: output.imageData) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(output.recipeName)
                            .font(.subheadline.weight(.bold))
                        Text("Rendered in \(output.totalMs / 1000, specifier: "%.2f")s")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: output.fileURL) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(Color.komaSubtleFill, in: Circle())
                    }
                    .hoverEffect(.highlight)
                }
            }
            .komaCard(cornerRadius: 20, padding: 14)
        }
    }
}

// MARK: - 3. Film Stats Workspace (LookCounts)

struct FilmStatsWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @State private var showingLooksFolderPicker = false

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                Group {
                    if horizontalSizeClass == .regular, let counts = studio.lookCounts, !counts.days.isEmpty {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 16) {
                                scanHeaderCard
                                emulsionBreakdownCard(counts: counts, includeDays: false)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            byDayCard(counts: counts)
                                .frame(minWidth: 300, maxWidth: 380)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            scanHeaderCard
                            if let counts = studio.lookCounts {
                                emulsionBreakdownCard(counts: counts, includeDays: true)
                            }
                        }
                        .frame(maxWidth: horizontalSizeClass == .regular ? 780 : .infinity)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, isInSplitView ? 28 : 110)
                .animation(.smooth(duration: 0.3), value: studio.isScanningLooks)
                .animation(.smooth(duration: 0.3), value: studio.lookCounts != nil)
            }
        }
        .navigationTitle("Film Stats")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingLooksFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                studio.analyzeFolder(url, securityScoped: true)
            }
        }
    }

    private var scanHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.komaSubtleFill)
                        .frame(width: 44, height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 0.75))
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 18, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Film Stock Breakdown")
                        .font(.system(size: 16.5, weight: .bold))
                    Text("By film simulation")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    studio.analyzeKomaLibrary()
                } label: {
                    ZStack {
                        Text("Scan Koma Roll")
                            .font(.subheadline.weight(.semibold))
                            .opacity(studio.isScanningLooks ? 0 : 1)
                        if studio.isScanningLooks {
                            ProgressView().tint(Color.komaPrimaryButtonFg)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(studio.isScanningLooks)

                Button {
                    showingLooksFolderPicker = true
                } label: {
                    Text("Folder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(studio.isScanningLooks)
            }

            if let err = studio.lookError {
                Text(err).font(.caption).foregroundStyle(Color.komaAlert)
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private func emulsionBreakdownCard(counts: LookCounts, includeDays: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            KomaTelemetryWell(cells: [
                .init(label: "FRAMES", value: "\(counts.frames)"),
                .init(label: "DAYS", value: "\(counts.shootingDays)"),
                .init(label: "FILES", value: "\(counts.filesRead)"),
            ])

            if counts.filmSimulations.isEmpty {
                Text("No Fujifilm frames with simulation metadata found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let maxShot = max(1, counts.filmSimulations.map(\.shot).max() ?? 1)
                VStack(spacing: 12) {
                    ForEach(counts.filmSimulations, id: \.filmSimulation) { row in
                        let sw = FilmEmulsionStyle.swatch(forLabel: row.filmSimulation)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                HStack(spacing: 6) {
                                    Circle().fill(sw.color).frame(width: 7, height: 7)
                                    Text(row.filmSimulation)
                                        .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                                Text("\(row.shot)\(row.days.map { " · \($0)d" } ?? "")")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.komaSubtleFill)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(sw.color)
                                        .frame(width: max(8, geo.size.width * CGFloat(row.shot) / CGFloat(maxShot)))
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }
            }

            if includeDays, !counts.days.isEmpty {
                Divider().overlay(Color.komaHairline)
                byDayRows(counts: counts)
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private func byDayCard(counts: LookCounts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            byDayRows(counts: counts)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaCard(cornerRadius: 22, padding: 16)
    }

    @ViewBuilder
    private func byDayRows(counts: LookCounts) -> some View {
        Text("BY DAY")
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(1.0)
            .foregroundStyle(.secondary)
        ForEach(counts.days.reversed(), id: \.day) { day in
            HStack(alignment: .top) {
                Text(day.day)
                    .font(.caption.weight(.bold).monospaced())
                Spacer()
                Text(day.filmSimulations.map { "\($0.filmSimulation) \($0.shot)" }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

// MARK: - 4. BLE Settings Backup & .dat Inspector Workspace

struct BackupWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @State private var showingDatFilePicker = false

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                Group {
                    if horizontalSizeClass == .regular {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 16) {
                                backupActionCard
                                savedBackupsSection
                            }
                            .frame(minWidth: 320, maxWidth: 420)

                            backupInspectorColumn
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            backupActionCard
                            if let probe = studio.inspectedProbe {
                                inspectedProbeCard(probe)
                            }
                            savedBackupsSection
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, isInSplitView ? 28 : 110)
                .animation(.smooth(duration: 0.3), value: studio.isBackingUpBLE)
                .animation(.smooth(duration: 0.3), value: studio.inspectedProbe != nil)
                .animation(.smooth(duration: 0.28), value: studio.bleBackupStatus)
            }
        }
        .navigationTitle("BLE Backup")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingDatFilePicker,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                studio.inspectSettingsFile(at: url, securityScoped: true)
            }
        }
    }

    private var backupActionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.komaSubtleFill)
                        .frame(width: 44, height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 0.75))
                    Image(systemName: "externaldrive.badge.checkmark")
                        .font(.system(size: 18, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("BLE Settings Backup")
                        .font(.system(size: 16.5, weight: .bold))
                    Text("BLE .dat snapshot")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    model.startBLESettingsBackup()
                } label: {
                    ZStack {
                        Text("Backup via BLE")
                            .font(.subheadline.weight(.semibold))
                            .opacity(studio.isBackingUpBLE ? 0 : 1)
                        if studio.isBackingUpBLE {
                            HStack(spacing: 6) {
                                ProgressView().tint(Color.komaPrimaryButtonFg)
                                Text("\(studio.bleBackupBytes / 1024) KB")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .opacity(model.camera.state != .ready || studio.isBackingUpBLE ? 0.45 : 1)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(model.camera.state != .ready || studio.isBackingUpBLE)

                Button {
                    showingDatFilePicker = true
                } label: {
                    Text("Open .dat")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }

            if let status = studio.bleBackupStatus {
                Text(status).font(.caption.weight(.medium)).foregroundStyle(Color.komaActive)
            }
            if let err = studio.bleBackupError {
                Text(err).font(.caption).foregroundStyle(Color.komaAlert)
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    @ViewBuilder
    private var backupInspectorColumn: some View {
        if let probe = studio.inspectedProbe {
            inspectedProbeCard(probe)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, height: 60)
                    .background(Color.komaSubtleFill, in: Circle())
                Text("Select a Backup to Inspect")
                    .font(.headline)
                Text("Choose a saved snapshot or open a .dat file to inspect checksums and C1–C7 slots.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, minHeight: 280)
            .komaCard(cornerRadius: 22, padding: 24)
        }
    }

    private func inspectedProbeCard(_ probe: FujiSettingsFile.Probe) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(studio.inspectedFileName ?? "backup.dat")
                    .font(.subheadline.weight(.bold).monospaced())
                Spacer()
                Text(probe.layout == nil ? String(localized: "READ-ONLY") : String(localized: "MAPPED"))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(probe.layout == nil ? Color.secondary : Color.komaActive)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.komaSubtleFill, in: Capsule())
            }

            KomaTelemetryWell(cells: [
                .init(label: "MODEL", value: probe.model.isEmpty ? "—" : probe.model),
                .init(label: "SIZE", value: "\(probe.size / 1024) KB"),
                .init(label: "CHECKSUM", value: probe.checksumStored.map { String(format: "0x%04X", $0) } ?? "—"),
            ])

            if !probe.records.isEmpty {
                VStack(spacing: 8) {
                    ForEach(probe.records, id: \.slot) { rec in
                        HStack {
                            Text("C\(rec.slot)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 26, alignment: .leading)
                            Text(rec.name?.isEmpty == false ? (rec.name ?? "") : String(localized: "(empty)"))
                                .font(.caption.weight(.semibold).monospaced())
                            Spacer()
                            if let decoded = studio.inspectedFile {
                                let look = decoded.look(slot: rec.slot)
                                if let sim = look.filmSimCode.flatMap(FilmSimulation.init(code:)) {
                                    Text(sim.rawValue)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(FilmEmulsionStyle.swatch(for: sim).color)
                                }
                            } else {
                                Image(systemName: rec.zeroPaddedASCII ? "checkmark.circle.fill" : "questionmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(rec.zeroPaddedASCII ? Color.komaActive : Color.secondary)
                            }
                        }
                    }
                }
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    @ViewBuilder
    private var savedBackupsSection: some View {
        if !studio.savedBackups.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("SAVED BACKUPS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)

                ForEach(studio.savedBackups) { item in
                    HStack {
                        Button {
                            studio.inspectSettingsFile(at: item.url, securityScoped: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.caption.weight(.bold).monospaced())
                                    .foregroundStyle(.primary)
                                Text("\(item.probe.model) · \(item.size / 1024) KB · \(item.date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        ShareLink(item: item.url) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .background(Color.komaSubtleFill, in: Circle())
                        }
                        .hoverEffect(.highlight)
                    }
                    .komaCard(cornerRadius: 16, padding: 12)
                }
            }
        }
    }
}
