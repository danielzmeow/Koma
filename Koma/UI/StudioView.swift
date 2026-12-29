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
                    .disabled(studio.isUSBBusy)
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
                    .disabled(studio.isUSBBusy)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }

            if let activity = studio.activeUSBActivity {
                Text(activity.shortLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.komaWaiting)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if (studio.isConnectingUSB || studio.isWorkingOnSlots), let msg = studio.slotStatusMessage {
                Text(msg)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.komaWaiting)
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

                                            if studio.isUSBConnected && !studio.isUSBBusy {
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
                                                deleteRecipeWithUndo(recipe)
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
        .navigationTitle(isInSplitView ? String(localized: "Recipes") : String(localized: "C1–C7 Recipes"))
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
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    withAnimation(.smooth(duration: 0.28)) {
                        studio.importRecipes(from: url)
                    }
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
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
                    .disabled(studio.isUSBBusy)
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
                        .disabled(studio.isUSBBusy)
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
                    .disabled(studio.isUSBBusy)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }

            if studio.isRawConvBusy && !studio.isWorkingOnSlots {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(studio.activeUSBActivity?.shortLabel ?? String(localized: "Busy in RAW Lab…"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.komaWaiting)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if (studio.isConnectingUSB || studio.isWorkingOnSlots), let msg = studio.slotStatusMessage {
                Text(msg)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.komaWaiting)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private var usbLinkHeadline: String {
        if studio.isConnectingUSB { return String(localized: "Searching for USB-C Camera…") }
        if studio.isUSBConnected {
            if let badge = studio.sharedUSBBadgeLabel { return badge }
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
                        .disabled(!studio.isUSBConnected || studio.isUSBBusy)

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

    private func deleteRecipeWithUndo(_ recipe: Recipe) {
        let studio = self.studio
        let snapshot = withAnimation(.smooth(duration: 0.28)) {
            studio.deleteRecipeWithUndo(recipe)
        }
        guard let snapshot else { return }
        KomaNoticeCenter.shared.showUndo(
            String(localized: "Deleted \"\(recipe.name)\"")
        ) {
            withAnimation(.smooth(duration: 0.28)) {
                studio.restoreDeletedRecipe(snapshot)
            }
        }
    }

    private func filmRecipeCard(_ recipe: Recipe, isCompact: Bool) -> some View {
        let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
        let note = studio.notes[recipe] ?? RecipeNote()
        let wbShort = "R\(recipe.wbShiftR >= 0 ? "+\(recipe.wbShiftR)" : "\(recipe.wbShiftR)") B\(recipe.wbShiftB >= 0 ? "+\(recipe.wbShiftB)" : "\(recipe.wbShiftB)")"
        let toneShort = "H\(Self.signedHalf(recipe.highlight)) S\(Self.signedHalf(recipe.shadow))"
        let canPushToCamera = studio.isUSBConnected && !studio.isUSBBusy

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
                            .foregroundStyle(Color.red)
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
                        deleteRecipeWithUndo(recipe)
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
    @State private var selectedRawRecipes: [Recipe] = []
    @State private var rawExposureThirds: Int = 0
    @State private var rawFullResolution = false
    @State private var rawSaveToPhotos = true

    private var studio: CameraStudioService { model.studio }

    private var activeRawRecipes: [Recipe] {
        let valid = selectedRawRecipes.filter { studio.recipes.contains($0) }
        if !valid.isEmpty { return valid }
        if let first = studio.recipes.first { return [first] }
        return []
    }

    private func isRecipeSelected(_ recipe: Recipe) -> Bool {
        activeRawRecipes.contains(recipe)
    }

    private func toggleRecipe(_ recipe: Recipe) {
        var current = activeRawRecipes
        if let idx = current.firstIndex(of: recipe) {
            guard current.count > 1 else { return }
            current.remove(at: idx)
        } else {
            current.append(recipe)
        }
        selectedRawRecipes = current
    }

    private var evSliderBinding: Binding<Double> {
        Binding(
            get: { Double(rawExposureThirds) },
            set: { rawExposureThirds = Int($0.rounded()) }
        )
    }

    private var renderButtonTitle: String {
        let count = activeRawRecipes.count
        if studio.rawConvCameraInfo == nil {
            return String(localized: "Connect Camera to Render")
        }
        if count > 1 {
            return String(localized: "Render \(count) Recipes (1 Upload)")
        }
        if let model = studio.rawConvCameraInfo?.model, !model.isEmpty {
            return String(localized: "Render on \(model)")
        }
        return String(localized: "Render on X-Processor")
    }

    private var canStartRender: Bool {
        studio.rawConvCameraInfo != nil
            && !studio.isUSBBusy
            && !studio.isInspectingSelectedRAF
            && studio.selectedRAF?.isValidRAF == true
            && studio.selectedRAFModelMismatch == nil
            && !activeRawRecipes.isEmpty
    }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                Group {
                    if horizontalSizeClass == .regular {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 16) {
                                selectedRAFPreviewCard
                                libraryRAFStrip
                                if !studio.renderedOutputs.isEmpty {
                                    rawRenderedOutputsList
                                }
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
                            selectedRAFPreviewCard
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
                .animation(.smooth(duration: 0.28), value: studio.selectedRAF)
                .animation(.smooth(duration: 0.28), value: studio.rawConvStatus)
                .animation(.smooth(duration: 0.28), value: studio.rawConvNotice)
                .animation(.smooth(duration: 0.28), value: studio.rawConvError)
                .animation(.smooth(duration: 0.28), value: studio.isRenderingRaw)
            }
        }
        .navigationTitle("RAW Lab")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if selectedRawRecipes.isEmpty, let first = studio.recipes.first {
                selectedRawRecipes = [first]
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
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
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
                    Text(rawConnectionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let badge = studio.sharedUSBBadgeLabel, !studio.isUsingDemoUSB {
                    KomaTagPill(text: badge, color: .komaActive, monospaced: true)
                }
            }

            KomaTelemetryWell(cells: [
                .init(label: "01 LINK", value: studio.rawConvCameraInfo != nil ? String(localized: "Ready") : "USB-C"),
                .init(label: "02 RAF", value: studio.selectedRAF?.fileName ?? String(localized: "None")),
                .init(label: "03 OUT", value: rawFullResolution ? String(localized: "Full") : String(localized: "Preview")),
            ])

            HStack(spacing: 10) {
                Button {
                    showingRAFPicker = true
                } label: {
                    Label(
                        studio.selectedRAF == nil ? String(localized: "Select .RAF") : String(localized: "Change .RAF"),
                        systemImage: "doc.badge.plus"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        studio.selectedRAF == nil ? Color.komaPrimaryButtonBg : Color.komaSubtleFill,
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .foregroundStyle(studio.selectedRAF == nil ? Color.komaPrimaryButtonFg : Color.primary)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(studio.isRenderingRaw)

                if studio.isConnectingRawConv {
                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            studio.cancelRawConverterConnect()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Cancel")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.komaAlert)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                } else if studio.rawConvCameraInfo == nil {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) {
                            studio.connectRawConverter()
                        }
                    } label: {
                        Label("Connect", systemImage: "cable.connector")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .background(
                                studio.isUsingDemoUSB ? Color.komaSubtleFill : Color.komaPrimaryButtonBg,
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .foregroundStyle(studio.isUsingDemoUSB ? Color.secondary : Color.komaPrimaryButtonFg)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(studio.isUSBBusy || studio.isUsingDemoUSB)
                } else {
                    Button {
                        Task { await studio.disconnectRawConverter() }
                    } label: {
                        Text("End")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.komaAlert)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(studio.isUSBBusy)
                }
            }

            if studio.isUsingDemoUSB {
                Text("Exit Demo Mode in Settings to connect a USB-C camera.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if studio.isWorkingOnSlots && !studio.isRawConvBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(studio.activeUSBActivity?.shortLabel ?? String(localized: "Busy in Recipes…"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.komaWaiting)
                }
            } else if (studio.isConnectingRawConv || studio.isRawConvBusy), let status = studio.rawConvStatus {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.komaWaiting)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let notice = studio.rawConvNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(Color.komaWaiting)
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.komaWaiting.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private var rawConnectionSubtitle: String {
        if let info = studio.rawConvCameraInfo {
            return "\(info.model) · fw \(info.firmware)"
        }
        if studio.isConnectingRawConv {
            return String(localized: "Waiting for USB RAW CONV. mode…")
        }
        return String(localized: "Pick a .RAF anytime · Connect USB-C to render")
    }

    @ViewBuilder
    private var selectedRAFPreviewCard: some View {
        if let raf = studio.selectedRAF {
            VStack(alignment: .leading, spacing: 10) {
                if let preview = studio.selectedRAFPreview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.richtext")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(raf.fileName)
                                .font(.subheadline.weight(.semibold))
                            Text(raf.formattedSize)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }

                HStack(spacing: 8) {
                    Text(raf.fileName)
                        .font(.caption.weight(.bold).monospaced())
                        .lineLimit(1)
                    Spacer()
                    if let camModel = raf.cameraModel {
                        KomaTagPill(
                            text: camModel,
                            color: studio.selectedRAFModelMismatch == nil ? .secondary : .komaWaiting,
                            monospaced: true
                        )
                    }
                    KomaTagPill(text: raf.formattedSize, color: .secondary, monospaced: true)
                    if !studio.isRenderingRaw {
                        Button {
                            studio.clearSelectedRAF()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear selected RAF")
                    }
                }

                if !raf.isValidRAF {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.komaWaiting)
                        Text("This file does not have a valid Fujifilm .RAF header.")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else if let mismatch = studio.selectedRAFModelMismatch {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.komaWaiting)
                        Text("Shot on \(mismatch.rafModel), connected camera is \(mismatch.cameraModel). Cameras only convert their own model's .RAF files.")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }
            .komaCard(cornerRadius: 20, padding: 14)
        } else if horizontalSizeClass == .regular && studio.renderedOutputs.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
                    .background(Color.komaSubtleFill, in: Circle())
                Text("X-Processor Preview")
                    .font(.headline)
                Text("Select a .RAF file from Files or your Koma Library to inspect it offline, then connect USB-C to render one or more film recipes.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, minHeight: 280)
            .komaCard(cornerRadius: 22, padding: 24)
        }
    }

    @ViewBuilder
    private var libraryRAFStrip: some View {
        let localRAFs = model.transfer.importedDays.flatMap(\.photos).filter { $0.kind == .raw }
        if !localRAFs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("LIBRARY RAFS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(localRAFs.prefix(20)) { raf in
                            let isSelected = studio.selectedRAF?.url == raf.url
                            Button {
                                studio.selectRAF(url: raf.url, securityScoped: false)
                            } label: {
                                HStack(spacing: 6) {
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(Color.komaPrimaryButtonFg)
                                    }
                                    Text(raf.fileName)
                                        .font(.caption.weight(.semibold).monospaced())
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 40)
                                .foregroundStyle(isSelected ? Color.komaPrimaryButtonFg : Color.primary)
                                .background(
                                    isSelected ? Color.komaPrimaryButtonBg : Color.komaSurface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(isSelected ? Color.clear : Color.komaHairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .disabled(studio.isRenderingRaw)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rawRenderControlsCard: some View {
        if studio.selectedRAF != nil, !studio.recipes.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("LOOK BRACKET")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(
                        activeRawRecipes.count > 1
                            ? String(localized: "\(activeRawRecipes.count) recipes · 1 upload")
                            : String(localized: "Tap more to bracket")
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(studio.recipes, id: \.self) { recipe in
                            let selected = isRecipeSelected(recipe)
                            let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    toggleRecipe(recipe)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(swatch.color)
                                        .frame(width: 8, height: 8)
                                    Text(recipe.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                }
                                .padding(.horizontal, 11)
                                .frame(height: 36)
                                .foregroundStyle(selected ? Color.komaPrimaryButtonFg : Color.primary)
                                .background(
                                    selected ? Color.komaPrimaryButtonBg : Color.komaSubtleFill,
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(studio.isRenderingRaw)
                        }
                    }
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
                        .disabled(studio.isRenderingRaw)
                }

                HStack(spacing: 12) {
                    Toggle("Full Size", isOn: $rawFullResolution)
                        .font(.caption.weight(.medium))
                        .tint(.green)
                        .disabled(studio.isRenderingRaw)
                    Toggle("Save to Photos", isOn: $rawSaveToPhotos)
                        .font(.caption.weight(.medium))
                        .tint(.green)
                        .disabled(studio.isRenderingRaw)
                }

                if studio.isRenderingRaw {
                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(studio.rawRenderPhase?.label ?? String(localized: "Rendering…"))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .padding(.horizontal, 12)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                        Button {
                            studio.cancelRawRender()
                        } label: {
                            Text("Cancel")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.komaAlert)
                                .padding(.horizontal, 16)
                                .frame(height: 46)
                                .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                    }
                } else {
                    Button {
                        studio.renderSelectedRAF(
                            recipes: activeRawRecipes,
                            exposureEV: Double(rawExposureThirds) / 3.0,
                            fullResolution: rawFullResolution,
                            saveToPhotos: rawSaveToPhotos
                        )
                    } label: {
                        Text(renderButtonTitle)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                canStartRender ? Color.komaPrimaryButtonBg : Color.komaSubtleFill,
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .foregroundStyle(canStartRender ? Color.komaPrimaryButtonFg : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(!canStartRender)
                }
            }
            .komaCard(cornerRadius: 22, padding: 16)
        }
    }

    private var rawRenderedOutputsList: some View {
        ForEach(studio.renderedOutputs) { output in
            RawRenderedOutputCard(
                output: output,
                originalPreview: studio.previewImage(forRAFURL: output.sourceRAFURL)
            )
        }
    }
}

private struct RawRenderedOutputCard: View {
    let output: RenderedRawOutput
    let originalPreview: UIImage?
    @GestureState private var isHoldingOriginal = false

    private var evBadgeText: String? {
        guard abs(output.exposureEV) > 0.01 else { return nil }
        return String(format: "%+.1f EV", output.exposureEV)
    }

    private var holdCompareGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.22, maximumDistance: 20)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isHoldingOriginal) { value, state, _ in
                switch value {
                case .second(true, _):
                    state = true
                default:
                    state = false
                }
            }
    }

    var body: some View {
        let showingOriginal = isHoldingOriginal && originalPreview != nil
        VStack(alignment: .leading, spacing: 10) {
            if let renderedImg = output.previewImage {
                let displayedImage = (showingOriginal ? originalPreview : nil) ?? renderedImg
                ZStack(alignment: .topLeading) {
                    Image(uiImage: displayedImage)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if showingOriginal {
                        Text("ORIGINAL")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(10)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.12), value: showingOriginal)
                .simultaneousGesture(holdCompareGesture)
            }

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(output.recipeName)
                        .font(.subheadline.weight(.bold))
                    HStack(spacing: 6) {
                        KomaTagPill(
                            text: output.fullResolution ? String(localized: "Full") : String(localized: "Preview"),
                            color: .secondary,
                            monospaced: true
                        )
                        if let ev = evBadgeText {
                            KomaTagPill(text: ev, color: .komaWaiting, monospaced: true)
                        }
                        KomaTagPill(
                            text: String(format: "%.2fs", output.totalMs / 1000),
                            color: .secondary,
                            monospaced: true
                        )
                        if output.cleanupUnconfirmed {
                            KomaTagPill(text: String(localized: "Saved · Reconnect"), color: .komaWaiting)
                        }
                    }
                    if originalPreview != nil {
                        Text("Hold image to compare original")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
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
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    studio.analyzeFolder(url, securityScoped: true)
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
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
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    studio.inspectSettingsFile(at: url, securityScoped: true)
                }
            case .failure(let error):
                KomaNoticeCenter.shared.showError(error.localizedDescription)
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

            if studio.isBackingUpBLE, let status = studio.bleBackupStatus {
                Text(status).font(.caption.weight(.medium)).foregroundStyle(Color.komaWaiting)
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
