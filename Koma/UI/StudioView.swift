//
//  StudioView.swift
//  Koma
//
//  The "Studio" tab housing the full FujiKit creative & camera-management suite:
//   1. Recipes (C1–C7 USB-C slot read/write with backup + read-back verification, Live Look C0)
//   2. RAW Conv (USB-C in-camera X-Processor RAW rendering via FujiRawConverter)
//   3. Looks (LookCounts film simulation analytics on Koma library or SD card folder)
//   4. Backup (BLE settings backup over Koma's shared GATT link + .dat probe/inspector)
//

import FujiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum StudioSection: String, CaseIterable, Identifiable {
    case recipes = "Recipes"
    case rawConv = "RAW Conv"
    case looks = "Looks"
    case backup = "Backup"

    var id: String { rawValue }
}

struct StudioView: View {
    @EnvironmentObject private var model: AppModel
    @State private var section: StudioSection = .recipes

    // Sheets & pickers
    @State private var showingNewRecipeSheet = false
    @State private var showingRecipeImportPicker = false
    @State private var showingRAFPicker = false
    @State private var showingLooksFolderPicker = false
    @State private var showingDatFilePicker = false

    // RAW Conv options
    @State private var selectedRawRecipeIndex = 0
    @State private var rawExposureEV: Double = 0
    @State private var rawFullResolution = false
    @State private var rawSaveToPhotos = true

    private var studio: CameraStudioService { model.studio }

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

                ScrollView {
                    VStack(spacing: 18) {
                        Picker("Studio Tool", selection: $section) {
                            ForEach(StudioSection.allCases) { sec in
                                Text(sec.rawValue).tag(sec)
                            }
                        }
                        .pickerStyle(.segmented)

                        switch section {
                        case .recipes:
                            recipesSection
                        case .rawConv:
                            rawConvSection
                        case .looks:
                            looksSection
                        case .backup:
                            backupSection
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("Studio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if section == .recipes {
                        Menu {
                            Button {
                                showingNewRecipeSheet = true
                            } label: {
                                Label("New Recipe", systemImage: "plus")
                            }
                            Button {
                                showingRecipeImportPicker = true
                            } label: {
                                Label("Import Recipe JSON", systemImage: "square.and.arrow.down")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
            .sheet(isPresented: $showingNewRecipeSheet) {
                NewRecipeSheet { recipe in
                    studio.addRecipe(recipe)
                }
            }
            .fileImporter(
                isPresented: $showingRecipeImportPicker,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    studio.importRecipes(from: url)
                }
            }
            .fileImporter(
                isPresented: $showingRAFPicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    studio.loadRAFForConversion(url: url, securityScoped: true)
                }
            }
            .fileImporter(
                isPresented: $showingLooksFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    studio.analyzeFolder(url, securityScoped: true)
                }
            }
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

    // MARK: - 1. Recipes (C1–C7 USB-C + Live Look)

    private var recipesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // USB-C Connection Card
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("USB-C Recipe Link")
                            .font(.headline)
                        Text(studio.isUSBConnected
                             ? "Connected (\(studio.usbLinkState.description))\(studio.isUsingMockUSB ? " · Mock" : "")"
                             : "Set camera to USB RAW CONV./BACKUP RESTORE")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Circle()
                        .fill(studio.isUSBConnected ? Color.komaActive : Color.secondary.opacity(0.4))
                        .frame(width: 9, height: 9)
                }

                HStack(spacing: 10) {
                    if studio.isUSBConnected {
                        Button("Disconnect USB") {
                            Task { await studio.disconnectUSBRecipes() }
                        }
                        .buttonStyle(GlassButtonStyle(prominent: false))
                    } else {
                        Button {
                            studio.connectUSBRecipes(useMock: false)
                        } label: {
                            Label("Connect USB-C", systemImage: "cable.connector")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(studio.isWorkingOnSlots)

                        Button("Mock") {
                            studio.connectUSBRecipes(useMock: true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .buttonStyle(.plain)
                        .disabled(studio.isWorkingOnSlots)
                    }
                }

                if studio.lastLiveSnapshot != nil {
                    Button {
                        studio.undoLiveLook()
                    } label: {
                        Label("Undo Live Look (Restore C0)", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.komaWaiting.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if let msg = studio.slotStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(Color.komaActive)
                }
                if let err = studio.slotError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(Color.komaAlert)
                }
            }
            .komaCard(cornerRadius: 20, padding: 16)

            // Current Camera C1-C7 Slots
            if !studio.cameraSlots.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Camera Slots (C1–C\(studio.cameraSlots.count))")
                            .font(.headline)
                        Spacer()
                        if let backupURL = studio.lastSlotBackupURL {
                            ShareLink(item: backupURL) {
                                Label("Backup JSON", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }

                    ForEach(studio.cameraSlots, id: \.slot) { snap in
                        let fields = SlotFields(snapshot: snap)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("C\(fields.slot)")
                                    .font(.caption.weight(.bold).monospaced())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.komaSubtleFill, in: Capsule())
                                Text(fields.name.isEmpty ? "Unnamed" : fields.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(fields.filmSim)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(fields.dynamicRange) · \(fields.whiteBalance) R\(fields.wbShiftR) B\(fields.wbShiftB) · H\(String(format: "%+.1f", fields.highlight)) S\(String(format: "%+.1f", fields.shadow)) · Grain \(fields.grain)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .komaCard(cornerRadius: 14, padding: 12)
                    }
                }
            }

            // Recent Write Verification Verdicts
            if !studio.lastSlotReports.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Verification Read-Back")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(studio.lastSlotReports.prefix(5).enumerated()), id: \.offset) { _, rep in
                        HStack {
                            Image(systemName: rep.isConfirmed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(rep.isConfirmed ? Color.komaActive : Color.komaWaiting)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("C\(rep.slot) · \(rep.name)")
                                    .font(.caption.weight(.semibold))
                                switch rep.verdict {
                                case .confirmed:
                                    Text("Confirmed — every property read back identical")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                case .partial(let notes):
                                    Text(notes.joined(separator: " · "))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                case .failed(let reason):
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(Color.komaAlert)
                                }
                            }
                            Spacer()
                        }
                        .komaCard(cornerRadius: 14, padding: 12)
                    }
                }
            }

            // Recipe Library
            VStack(alignment: .leading, spacing: 10) {
                Text("Recipe Library (\(studio.recipes.count))")
                    .font(.headline)

                ForEach(Array(studio.recipes.enumerated()), id: \.offset) { _, recipe in
                    recipeCard(recipe)
                }
            }
        }
    }

    private func recipeCard(_ recipe: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipe.name)
                        .font(.subheadline.weight(.bold))
                    Text(recipe.filmSim.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.komaActive)
                }
                Spacer()
                Text(recipe.dynamicRange.rawValue)
                    .font(.caption2.weight(.bold).monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.komaSubtleFill, in: Capsule())
            }

            if !recipe.why.isEmpty {
                Text(recipe.why)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("WB \(recipe.whiteBalance.rawValue) (R\(recipe.wbShiftR >= 0 ? "+\(recipe.wbShiftR)" : "\(recipe.wbShiftR)") B\(recipe.wbShiftB >= 0 ? "+\(recipe.wbShiftB)" : "\(recipe.wbShiftB)")) · H\(String(format: "%+.1f", recipe.highlight)) S\(String(format: "%+.1f", recipe.shadow)) · Color \(recipe.color) · Grain \(recipe.grain.rawValue)")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Menu {
                    ForEach(1...7, id: \.self) { slot in
                        Button("Write to C\(slot)") {
                            studio.writeRecipe(recipe, toSlot: slot)
                        }
                    }
                } label: {
                    Label("Load to C1–C7", systemImage: "square.and.arrow.down.on.square")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                }
                .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)

                Button {
                    studio.applyLiveLook(recipe)
                } label: {
                    Label("Try Live (C0)", systemImage: "dial.medium")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!studio.isUSBConnected || studio.isWorkingOnSlots)
            }
        }
        .komaCard(cornerRadius: 18, padding: 14)
    }

    // MARK: - 2. USB-C In-Camera RAW Conversion

    private var rawConvSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("In-Camera X-Processor RAW")
                            .font(.headline)
                        Text(studio.rawConvCameraInfo.map { "\($0.model) (fw \($0.firmware))" }
                             ?? "Send a .RAF + recipe over USB-C so the camera renders authentic JPEG")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Circle()
                        .fill(studio.rawConvCameraInfo != nil ? Color.komaActive : Color.secondary.opacity(0.4))
                        .frame(width: 9, height: 9)
                }

                if studio.rawConvCameraInfo == nil {
                    Button {
                        studio.connectRawConverter()
                    } label: {
                        Label("Connect USB-C (RAW CONV. Mode)", systemImage: "cpu")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(studio.isRawConvBusy)
                } else {
                    HStack(spacing: 10) {
                        Button {
                            showingRAFPicker = true
                        } label: {
                            Label(studio.loadedRAFName ?? "Pick .RAF File", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(studio.isRawConvBusy)

                        Button("Disconnect") {
                            Task { await studio.disconnectRawConverter() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 16)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .buttonStyle(.plain)
                    }
                }

                if let status = studio.rawConvStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(Color.komaActive)
                }
                if let err = studio.rawConvError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(Color.komaAlert)
                }
            }
            .komaCard(cornerRadius: 20, padding: 16)

            // Quick pick RAFs from Koma Library
            let localRAFs = model.transfer.importedDays.flatMap(\.photos).filter { $0.kind == .raw }
            if studio.rawConvCameraInfo != nil && !localRAFs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("RAFs in Koma Library")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(localRAFs.prefix(15)) { raf in
                                Button {
                                    studio.loadRAFForConversion(url: raf.url, securityScoped: false)
                                } label: {
                                    Text(raf.fileName)
                                        .font(.caption.monospaced())
                                        .padding(.horizontal, 10)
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
                VStack(alignment: .leading, spacing: 12) {
                    Text("Render Settings")
                        .font(.headline)

                    Picker("Recipe", selection: $selectedRawRecipeIndex) {
                        ForEach(Array(studio.recipes.enumerated()), id: \.offset) { idx, recipe in
                            Text("\(recipe.name) (\(recipe.filmSim.rawValue))").tag(idx)
                        }
                    }
                    .pickerStyle(.menu)

                    HStack {
                        Text("Exposure")
                            .font(.caption)
                        Spacer()
                        Text(String(format: "%+.2f EV", rawExposureEV))
                            .font(.caption.monospacedDigit())
                    }
                    Slider(value: $rawExposureEV, in: -2.0...3.0, step: 0.333)

                    Toggle("Full Resolution (D183 = 1)", isOn: $rawFullResolution)
                        .font(.caption)
                        .tint(.green)
                    Toggle("Save Render to Photos", isOn: $rawSaveToPhotos)
                        .font(.caption)
                        .tint(.green)

                    Button {
                        let safeIndex = min(selectedRawRecipeIndex, studio.recipes.count - 1)
                        studio.renderLoadedRAF(
                            recipe: studio.recipes[safeIndex],
                            exposureEV: rawExposureEV,
                            fullResolution: rawFullResolution,
                            saveToPhotos: rawSaveToPhotos
                        )
                    } label: {
                        HStack {
                            if studio.isRawConvBusy { ProgressView().tint(Color.komaPrimaryButtonFg) }
                            Text("Render on X-Processor")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(studio.isRawConvBusy)
                }
                .komaCard(cornerRadius: 20, padding: 16)
            }

            // Rendered outputs
            ForEach(studio.renderedOutputs) { output in
                VStack(alignment: .leading, spacing: 10) {
                    if let img = UIImage(data: output.imageData) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(output.recipeName)
                                .font(.subheadline.weight(.semibold))
                            Text(String(format: "%.2fs total", output.totalMs / 1000))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: output.fileURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
                .komaCard(cornerRadius: 18, padding: 14)
            }
        }
    }

    // MARK: - 3. Film Simulation Analytics (LookCounts)

    private var looksSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Film Simulation Analytics")
                    .font(.headline)
                Text("Reads Fujifilm EXIF MakerNotes (merging RAF+JPG pairs as 1 frame) across your Koma library or any SD card folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        studio.analyzeKomaLibrary()
                    } label: {
                        Label("Scan Koma Library", systemImage: "chart.bar.xaxis")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(studio.isScanningLooks)

                    Button("Pick Folder") {
                        showingLooksFolderPicker = true
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .buttonStyle(.plain)
                    .disabled(studio.isScanningLooks)
                }

                if let err = studio.lookError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(Color.komaAlert)
                }
            }
            .komaCard(cornerRadius: 20, padding: 16)

            if let counts = studio.lookCounts {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        statChip(title: "FRAMES", value: "\(counts.frames)")
                        statChip(title: "DAYS", value: "\(counts.shootingDays)")
                        statChip(title: "FILES", value: "\(counts.filesRead)")
                    }

                    if counts.filmSimulations.isEmpty {
                        Text("No Fujifilm frames with film-simulation metadata found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        let maxShot = max(1, counts.filmSimulations.map(\.shot).max() ?? 1)
                        VStack(spacing: 10) {
                            ForEach(counts.filmSimulations, id: \.filmSimulation) { row in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(row.filmSimulation)
                                            .font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text("\(row.shot) frames\(row.days.map { " · \($0)d" } ?? "")")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    GeometryReader { geo in
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(Color.komaActive)
                                            .frame(width: max(8, geo.size.width * CGFloat(row.shot) / CGFloat(maxShot)), height: 7)
                                    }
                                    .frame(height: 7)
                                }
                            }
                        }
                    }

                    if !counts.days.isEmpty {
                        Divider().overlay(Color.komaHairline)
                        Text("By Shooting Day")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(counts.days.reversed(), id: \.day) { day in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(day.day)
                                        .font(.caption.weight(.bold).monospaced())
                                    Spacer()
                                    Text("\(day.shot) frames")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(day.filmSimulations.map { "\($0.filmSimulation) \($0.shot)" }.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .komaCard(cornerRadius: 20, padding: 16)
            }
        }
    }

    private func statChip(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 4. BLE Settings Backup & .dat Inspector

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("BLE Camera Settings Backup")
                    .font(.headline)
                Text("Downloads the camera's full FUJIFILMX-BACKUP (.dat) directly over Koma's active Bluetooth link and probes C1–C7 slot records and checksums.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        model.startBLESettingsBackup()
                    } label: {
                        HStack(spacing: 6) {
                            if studio.isBackingUpBLE { ProgressView().tint(Color.komaPrimaryButtonFg) }
                            Text(studio.isBackingUpBLE ? "Backing Up (\(studio.bleBackupBytes / 1024) KB)…" : "Backup via BLE")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.camera.state != .ready || studio.isBackingUpBLE)

                    Button("Open .dat") {
                        showingDatFilePicker = true
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .buttonStyle(.plain)
                }

                if let status = studio.bleBackupStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(Color.komaActive)
                }
                if let err = studio.bleBackupError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(Color.komaAlert)
                }
            }
            .komaCard(cornerRadius: 20, padding: 16)

            if let probe = studio.inspectedProbe {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Settings Probe · \(studio.inspectedFileName ?? "backup.dat")")
                        .font(.headline)

                    VStack(spacing: 6) {
                        probeRow("Model", probe.model.isEmpty ? "Unknown" : probe.model)
                        probeRow("Version", probe.version)
                        probeRow("Size", "\(probe.size) bytes")
                        probeRow("Mapped Layout", probe.layout ?? "Read-only probe")
                        if let stored = probe.checksumStored, let k = probe.checksumConstant {
                            probeRow("Checksum", String(format: "0x%04X (K = 0x%04X)", stored, k))
                        }
                    }

                    if !probe.records.isEmpty {
                        Divider().overlay(Color.komaHairline)
                        Text("Detected Slot Names")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(probe.records, id: \.slot) { rec in
                            HStack {
                                Text("C\(rec.slot)")
                                    .font(.caption.weight(.bold).monospaced())
                                    .frame(width: 28, alignment: .leading)
                                Text(rec.name?.isEmpty == false ? (rec.name ?? "") : "(empty)")
                                    .font(.caption.monospaced())
                                Spacer()
                                Image(systemName: rec.zeroPaddedASCII ? "checkmark.circle.fill" : "questionmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(rec.zeroPaddedASCII ? Color.komaActive : Color.secondary)
                            }
                        }
                    }

                    if let decoded = studio.inspectedFile {
                        Divider().overlay(Color.komaHairline)
                        Text("Decoded C1–C7 Looks")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(1...7, id: \.self) { slot in
                            let look = decoded.look(slot: slot)
                            let sim = look.filmSimCode.flatMap(FilmSimulation.init(code:))?.rawValue ?? "Code \(look.filmSimCode ?? -1)"
                            HStack {
                                Text("C\(slot) \(decoded.name(slot: slot))")
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(sim) · H\(String(format: "%+.1f", look.highlight)) S\(String(format: "%+.1f", look.shadow))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .komaCard(cornerRadius: 20, padding: 16)
            }

            if !studio.savedBackups.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Saved Backups (\(studio.savedBackups.count))")
                        .font(.headline)

                    ForEach(studio.savedBackups) { item in
                        HStack {
                            Button {
                                studio.inspectSettingsFile(at: item.url, securityScoped: false)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.caption.weight(.semibold).monospaced())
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
                                    .font(.subheadline)
                            }
                        }
                        .komaCard(cornerRadius: 14, padding: 12)
                    }
                }
            }
        }
    }

    private func probeRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold).monospaced())
        }
    }
}

// MARK: - New Recipe Sheet

private struct NewRecipeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (Recipe) -> Void

    @State private var name = "Custom Chrome"
    @State private var filmSim: FilmSimulation = .classicChrome
    @State private var grain: Grain = .weakSmall
    @State private var colorChrome: Effect = .weak
    @State private var colorChromeFxBlue: Effect = .off
    @State private var whiteBalance: WhiteBalance = .daylight
    @State private var kelvin = 5600
    @State private var wbShiftR = 2
    @State private var wbShiftB = -2
    @State private var dynamicRange: DynamicRange = .dr200
    @State private var highlight: Double = -0.5
    @State private var shadow: Double = 1.0
    @State private var color = 1
    @State private var sharpness = 0
    @State private var noiseReduction = -4
    @State private var clarity = 0
    @State private var why = ""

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
            .navigationTitle("New Recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let recipe = Recipe(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : name,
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
