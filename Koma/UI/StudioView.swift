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
                            }.komaCard(cornerRadius: 20, padding: 18)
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
                        KomaTagPill(
                            text: String(localized: "\(studio.cameraSlots.count) slots"),
                            color: .komaActive,
                            monospaced: true
                        )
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
        .komaCard(cornerRadius: 22, padding: 14)
    }

    private var rootConnectHeadline: String {
        if studio.isConnectingUSB { return String(localized: "Searching…") }
        if studio.isUSBConnected {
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
            .komaCard(cornerRadius: 24, padding: 16)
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
                            .overlay(Circle().strokeBorder(Color.komaHairline, lineWidth: 0.75))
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
            .komaCard(cornerRadius: 22, padding: 15)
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
            .komaCard(cornerRadius: 22, padding: 15)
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
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.komaHairline, lineWidth: 0.75)
                            )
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
        .komaCard(cornerRadius: 24, padding: 15)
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

private struct RecipesWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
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
                        .padding(.vertical, 7)
                        .komaGlassCapsule(tint: favorites ? .red : nil, interactive: true)
                }
                .buttonStyle(.plain)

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
                        .padding(.vertical, 7)
                        .komaGlassCapsule(interactive: true)
                }

                Spacer()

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
                }
                .buttonStyle(.plain)
                .accessibilityLabel(compactGrid ? String(localized: "Single Column") : String(localized: "Two Columns"))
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
                        HStack {
                            Text("FILM RECIPES")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .tracking(1.2)
                                .foregroundStyle(.secondary)
                            Spacer()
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
                            let columns = compactGrid
                                ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                                : [GridItem(.flexible())]
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(visibleRecipes, id: \.self) { recipe in
                                    filmRecipeCard(recipe, isCompact: compactGrid)
                                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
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
                .padding(.bottom, 110)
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
        .onChange(of: studio.lastSlotReports.count) { _, _ in
            showLatestWriteToast()
        }
        .onChange(of: studio.slotStatusMessage) { _, msg in
            if msg != nil, !studio.lastSlotReports.isEmpty, !studio.isWorkingOnSlots {
                showLatestWriteToast()
            }
        }
        .onDisappear { toastDismissTask?.cancel() }
        .navigationTitle("C1–C7 Recipes")
        .searchable(text: $query, prompt: "Recipe, film or category")
        .sheet(item: $change) { SlotReview(studio: studio, change: $0) }
        .navigationBarTitleDisplayMode(.inline)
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
            return studio.isUsingDemoUSB
                ? String(localized: "Demo X100VI Connected")
                : String(localized: "USB-C Camera Linked")
        }
        return String(localized: "USB-C Recipe Link")
    }

    private var usbLinkSubtitle: String {
        if studio.isConnectingUSB { return String(localized: "Set camera to USB RAW CONV. mode") }
        if studio.isUSBConnected { return String(localized: "\(studio.cameraSlots.count) slots synced") }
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
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.055),
                        .init(color: .black, location: 0.945),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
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
        HStack(spacing: 10) {
            Image(systemName: rep.isConfirmed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(rep.isConfirmed ? Color.komaActive : Color.komaWaiting)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    KomaTagPill(text: "C\(rep.slot)", color: rep.isConfirmed ? .komaActive : .komaWaiting, monospaced: true)
                    Text(rep.name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                switch rep.verdict {
                case .confirmed:
                    Text("Read-back verified").font(.caption2).foregroundStyle(.secondary)
                case .partial(let notes):
                    Text(notes.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                case .failed(let reason):
                    Text(reason).font(.caption2).foregroundStyle(Color.komaAlert).lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.komaSurface, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder((rep.isConfirmed ? Color.komaActive : Color.komaWaiting).opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }

    private func filmRecipeCard(_ recipe: Recipe, isCompact: Bool) -> some View {
        let swatch = FilmEmulsionStyle.swatch(for: recipe.filmSim)
        let note = studio.notes[recipe] ?? RecipeNote()
        let wbShort = "R\(recipe.wbShiftR >= 0 ? "+\(recipe.wbShiftR)" : "\(recipe.wbShiftR)") B\(recipe.wbShiftB >= 0 ? "+\(recipe.wbShiftB)" : "\(recipe.wbShiftB)")"
        let toneShort = "H\(Self.signedHalf(recipe.highlight)) S\(Self.signedHalf(recipe.shadow))"

        return VStack(alignment: .leading, spacing: 0) {
            if let data = note.cover, let image = UIImage(data: data) {
                Color.clear.frame(height: isCompact ? 76 : 112).overlay {
                    Image(uiImage: image).resizable().scaledToFill()
                }
                .clipped()
            }

            VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
                // Row 1: Title + favorite heart + ⋯ menu (center-aligned on one row)
                HStack(alignment: .center, spacing: 6) {
                    Text(recipe.name)
                        .font(.system(size: isCompact ? 15.5 : 17.5, weight: .bold, design: .serif))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if note.favorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.pink)
                    }

                    Spacer(minLength: 4)

                    RecipeActionMenu(
                        studio: studio,
                        recipe: recipe,
                        onEdit: { editingRecipe = EditingRecipeItem(recipe: recipe) },
                        onDelete: {
                            withAnimation(.smooth(duration: 0.28)) {
                                studio.deleteRecipe(recipe)
                            }
                        }
                    )
                }

                // Row 2: Tags
                if isCompact {
                    VStack(alignment: .leading, spacing: 6) {
                        KomaTagPill(text: recipe.filmSim.rawValue, color: swatch.color)
                        HStack(spacing: 6) {
                            KomaTagPill(text: recipe.dynamicRange.rawValue, color: .secondary, monospaced: true)
                            if !note.category.isEmpty {
                                KomaTagPill(text: note.category, color: .indigo)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        KomaTagPill(text: recipe.filmSim.rawValue, color: swatch.color)
                        KomaTagPill(text: recipe.dynamicRange.rawValue, color: .secondary, monospaced: true)
                        if !note.category.isEmpty {
                            KomaTagPill(text: note.category, color: .indigo, icon: "tag.fill")
                        }
                    }

                    if !recipe.why.isEmpty {
                        Text(recipe.why)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                // Row 3: Specs
                if isCompact {
                    HStack(spacing: 0) {
                        VStack(spacing: 2) {
                            Text("WB")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(wbShort)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 4)

                        Rectangle()
                            .fill(Color.komaHairline)
                            .frame(width: 1, height: 22)

                        VStack(spacing: 2) {
                            Text("TONE")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(toneShort)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 4)
                    }
                    .padding(.vertical, 5)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    KomaTelemetryWell(cells: [
                        .init(label: "WB SHIFT", value: wbShort),
                        .init(label: "TONE", value: toneShort),
                        .init(label: "GRAIN", value: recipe.grain == .off ? String(localized: "Off") : recipe.grain.rawValue.replacingOccurrences(of: " ", with: "·")),
                    ])
                }

                // Row 4: Action controls
                HStack(spacing: 8) {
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
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: isCompact ? 34 : 38)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .opacity(!studio.isUSBConnected || studio.isWorkingOnSlots ? 0.38 : 1)
                    }
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

                    Button {
                        studio.applyLiveLook(recipe)
                    } label: {
                        Group {
                            if isCompact {
                                Image(systemName: "dial.medium")
                                    .frame(width: 36, height: 34)
                            } else {
                                Label("Try Live", systemImage: "dial.medium")
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .opacity(!studio.isUSBConnected || studio.isWorkingOnSlots ? 0.40 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)
                    .accessibilityLabel(String(localized: "Try Live"))
                }
            }
            .padding(isCompact ? 11 : 14)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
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

private struct RawLabWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingRAFPicker = false
    @State private var selectedRawRecipeIndex = 0
    @State private var rawExposureEV: Double = 0
    @State private var rawFullResolution = false
    @State private var rawSaveToPhotos = true

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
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
                            .disabled(studio.isRawConvBusy)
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
                                .disabled(studio.isRawConvBusy)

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
                                                .padding(.vertical, 8)
                                                .background(Color.komaSurface, in: Capsule())
                                                .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    if studio.loadedRAFResult != nil, !studio.recipes.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("RENDER RECIPE")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .tracking(1.2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("Recipe", selection: $selectedRawRecipeIndex) {
                                    ForEach(Array(studio.recipes.enumerated()), id: \.offset) { idx, recipe in
                                        Text("\(recipe.name) · \(recipe.filmSim.rawValue)").tag(idx)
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
                                    Text(String(format: "%+.2f EV", rawExposureEV))
                                        .font(.caption.weight(.bold).monospacedDigit())
                                }
                                Slider(value: $rawExposureEV, in: -2.0...3.0, step: 0.333)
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
                                let safeIndex = min(selectedRawRecipeIndex, studio.recipes.count - 1)
                                studio.renderLoadedRAF(
                                    recipe: studio.recipes[safeIndex],
                                    exposureEV: rawExposureEV,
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
                            .disabled(studio.isRawConvBusy)
                        }
                        .komaCard(cornerRadius: 22, padding: 16)
                    }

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
                                        .padding(9)
                                        .background(Color.komaSubtleFill, in: Circle())
                                }
                            }
                        }
                        .komaCard(cornerRadius: 20, padding: 14)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 110)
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
}

// MARK: - 3. Film Stats Workspace (LookCounts)

private struct FilmStatsWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingLooksFolderPicker = false

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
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
                            .disabled(studio.isScanningLooks)
                        }

                        if let err = studio.lookError {
                            Text(err).font(.caption).foregroundStyle(Color.komaAlert)
                        }
                    }
                    .komaCard(cornerRadius: 22, padding: 16)

                    if let counts = studio.lookCounts {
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

                            if !counts.days.isEmpty {
                                Divider().overlay(Color.komaHairline)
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
                        .komaCard(cornerRadius: 22, padding: 16)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 110)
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
}

// MARK: - 4. BLE Settings Backup & .dat Inspector Workspace

private struct BackupWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingDatFilePicker = false

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        ZStack {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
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
                        }

                        if let status = studio.bleBackupStatus {
                            Text(status).font(.caption.weight(.medium)).foregroundStyle(Color.komaActive)
                        }
                        if let err = studio.bleBackupError {
                            Text(err).font(.caption).foregroundStyle(Color.komaAlert)
                        }
                    }
                    .komaCard(cornerRadius: 22, padding: 16)

                    if let probe = studio.inspectedProbe {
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
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                    ShareLink(item: item.url) {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.caption.weight(.semibold))
                                            .padding(8)
                                            .background(Color.komaSubtleFill, in: Circle())
                                    }
                                }
                                .komaCard(cornerRadius: 16, padding: 12)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 110)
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
}

// MARK: - New / Edit Recipe Sheet

private struct RecipeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: Recipe?
    let onSave: (Recipe) -> Void

    @State private var name: String
    @State private var filmSim: FilmSimulation
    @State private var grain: Grain
    @State private var colorChrome: Effect
    @State private var colorChromeFxBlue: Effect
    @State private var whiteBalance: WhiteBalance
    @State private var kelvin: Int
    @State private var wbShiftR: Int
    @State private var wbShiftB: Int
    @State private var dynamicRange: DynamicRange
    @State private var highlight: Double
    @State private var shadow: Double
    @State private var color: Int
    @State private var sharpness: Int
    @State private var noiseReduction: Int
    @State private var clarity: Int
    @State private var why: String

    init(existing: Recipe? = nil, onSave: @escaping (Recipe) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "Custom Chrome")
        _filmSim = State(initialValue: existing?.filmSim ?? .classicChrome)
        _grain = State(initialValue: existing?.grain ?? .weakSmall)
        _colorChrome = State(initialValue: existing?.colorChrome ?? .weak)
        _colorChromeFxBlue = State(initialValue: existing?.colorChromeFxBlue ?? .off)
        _whiteBalance = State(initialValue: existing?.whiteBalance ?? .daylight)
        _kelvin = State(initialValue: (existing?.kelvin ?? 0) > 0 ? (existing?.kelvin ?? 5600) : 5600)
        _wbShiftR = State(initialValue: existing?.wbShiftR ?? 2)
        _wbShiftB = State(initialValue: existing?.wbShiftB ?? -2)
        _dynamicRange = State(initialValue: existing?.dynamicRange ?? .dr200)
        _highlight = State(initialValue: existing?.highlight ?? -0.5)
        _shadow = State(initialValue: existing?.shadow ?? 1.0)
        _color = State(initialValue: existing?.color ?? 1)
        _sharpness = State(initialValue: existing?.sharpness ?? 0)
        _noiseReduction = State(initialValue: existing?.noiseReduction ?? -4)
        _clarity = State(initialValue: existing?.clarity ?? 0)
        _why = State(initialValue: existing?.why ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Recipe Name", text: $name)
                    TextField("Short Note (optional)", text: $why)
                }

                Section("Film & Texture") {
                    Picker("Film Simulation", selection: $filmSim) {
                        ForEach(FilmSimulation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Dynamic Range", selection: $dynamicRange) {
                        ForEach(DynamicRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Grain", selection: $grain) {
                        ForEach(Grain.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Color Chrome", selection: $colorChrome) {
                        ForEach(Effect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Color Chrome FX Blue", selection: $colorChromeFxBlue) {
                        ForEach(Effect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }

                Section("White Balance") {
                    Picker("Mode", selection: $whiteBalance) {
                        ForEach(WhiteBalance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if whiteBalance == .kelvin {
                        Stepper("Kelvin: \(kelvin)K", value: $kelvin, in: 2500...10000, step: 100)
                    }
                    Stepper("Shift R: \(wbShiftR)", value: $wbShiftR, in: -9...9)
                    Stepper("Shift B: \(wbShiftB)", value: $wbShiftB, in: -9...9)
                }

                Section("Tone & Detail") {
                    Stepper("Highlight: \(String(format: "%+.1f", highlight))", value: $highlight, in: -2...4, step: 0.5)
                    Stepper("Shadow: \(String(format: "%+.1f", shadow))", value: $shadow, in: -2...4, step: 0.5)
                    Stepper("Color: \(color)", value: $color, in: -4...4)
                    Stepper("Sharpness: \(sharpness)", value: $sharpness, in: -4...4)
                    Stepper("Noise Reduction: \(noiseReduction)", value: $noiseReduction, in: -4...4)
                    Stepper("Clarity: \(clarity)", value: $clarity, in: -5...5)
                }
            }
            .navigationTitle(existing == nil ? String(localized: "New Recipe") : String(localized: "Edit Recipe"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let recipe = Recipe(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Untitled") : name,
                            filmSim: filmSim,
                            grain: grain,
                            colorChrome: colorChrome,
                            colorChromeFxBlue: colorChromeFxBlue,
                            whiteBalance: whiteBalance,
                            kelvin: whiteBalance == .kelvin ? kelvin : 0,
                            wbShiftR: wbShiftR,
                            wbShiftB: wbShiftB,
                            dynamicRange: dynamicRange,
                            highlight: highlight,
                            shadow: shadow,
                            color: color,
                            sharpness: sharpness,
                            noiseReduction: noiseReduction,
                            clarity: clarity,
                            why: why
                        )
                        onSave(recipe)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
