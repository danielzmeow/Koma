//
//  TransferView.swift
//  Koma
//
//  Proposal B · Gallery-First Leica Minimalist Flow:
//  Clean header with USB / Import Sources / Transfer Options controls,
//  read-only transfer summary, emulsion filter chips,
//  and 2-column 4:3 frame gallery with EXIF captions and full telemetry inspector.
//

import FujiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TransferView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var camera: GeotagCameraService

    @State private var showingPairingSheet = false
    @State private var showingOptionsSheet = false
    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""
    @State private var showingFolderPicker = false
    @State private var inspectedPhoto: ImportedPhoto?
    @State private var inspectedFrameID: String?
    @State private var isInspectorPresented = false
    @State private var selectedFilmFilter: String? = nil
    @State private var showingCameraGallery = false
    @State private var activeResultToast: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var visibleCameraPrompt: String?
    @State private var promptDelayTask: Task<Void, Never>?


    @State private var photosToDelete: [ImportedPhoto] = []
    @State private var confirmingPhotoDeletion = false
    @State private var showingSaveConfirmation = false
    @State private var confirmingDisconnect = false

    private var isSelectingPhotos: Bool {
        transfer.isSelectingLocal
    }

    private var selectedPhotoIDs: Set<String> {
        transfer.selectedLocalIDs
    }

    private var isSavingPhotos: Bool {
        transfer.isSavingLocal
    }

    private var selectedFrames: [LocalFrame] {
        transfer.selectedLocalFrames
    }

    private var canOfferPairing: Bool {
        camera.pairedCamera == nil
            && !transfer.isImporting
            && !transfer.wifiPhase.isBusy
            && !transfer.wifiPhase.isConnected
    }

    private var bleReady: Bool { camera.state == .ready }
    private var canWakeWifi: Bool { camera.canWakeWifi }
    private var canImportFromWifi: Bool {
        !transfer.isImporting && !transfer.wifiPhase.isBusy && (transfer.isWifiConnected || canWakeWifi)
    }

    private var cameraDisplayModel: String {
        if let reported = camera.reportedModel, !reported.isEmpty {
            return CameraAssetCatalog.modelTitle(forCameraNamed: reported)
        }
        if let paired = camera.pairedCamera {
            return CameraAssetCatalog.modelTitle(for: paired)
        }
        return "Fujifilm"
    }

    private var availableFilmFilters: [String] {
        Set(transfer.frames.compactMap(\.film)).sorted()
    }

    private var filteredFrames: [LocalFrame] {
        guard let filter = selectedFilmFilter else { return transfer.frames }
        return transfer.frames.filter { $0.film == filter }
    }

    private struct DayFrameSection: Identifiable {
        let day: String
        let frames: [LocalFrame]
        var id: String { day }
    }

    private var groupedFilteredDays: [DayFrameSection] {
        var order: [String] = []
        var buckets: [String: [LocalFrame]] = [:]
        for frame in filteredFrames {
            let day = frame.primary.day
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(frame)
        }
        return order.map { DayFrameSection(day: $0, frames: buckets[$0] ?? []) }
    }

    private var visibleFrameIDs: Set<String> {
        Set(filteredFrames.map(\.id))
    }

    private var allVisibleSelected: Bool {
        !filteredFrames.isEmpty && visibleFrameIDs.isSubset(of: selectedPhotoIDs)
    }

    private func enterSelectionMode(preselecting id: String? = nil) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.34, dampingFraction: 0.84)) {
            transfer.isSelectingLocal = true
            if let id {
                transfer.selectedLocalIDs = [id]
            }
        }
    }

    private func exitSelectionMode() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.86)) {
            transfer.isSelectingLocal = false
            transfer.selectedLocalIDs.removeAll()
        }
    }

    private func toggleSelectAllVisible() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.78)) {
            if allVisibleSelected {
                transfer.selectedLocalIDs.subtract(visibleFrameIDs)
            } else {
                transfer.selectedLocalIDs.formUnion(visibleFrameIDs)
            }
        }
    }

    private func toggleSelectDay(_ section: DayFrameSection) {
        let ids = Set(section.frames.map(\.id))
        let allDaySelected = !ids.isEmpty && ids.isSubset(of: selectedPhotoIDs)
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.78)) {
            if allDaySelected {
                transfer.selectedLocalIDs.subtract(ids)
            } else {
                transfer.selectedLocalIDs.formUnion(ids)
            }
        }
    }

    private static let isoDayParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let displayDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    private func formattedDayTitle(_ rawDay: String) -> String {
        guard let date = Self.isoDayParser.date(from: rawDay) else { return rawDay }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "Today") }
        if cal.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return Self.displayDayFormatter.string(from: date)
    }

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var inspectedFrame: LocalFrame? {
        guard let inspectedFrameID else { return nil }
        return transfer.frames.first { $0.id == inspectedFrameID }
    }

    var body: some View {
        Group {
            if isInSplitView {
                transferContent
            } else {
                NavigationStack {
                    transferContent
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.34, dampingFraction: 0.86), value: isSelectingPhotos)
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let folder = urls.first {
                transfer.importFromFolder(folder)
            }
        }
        .sheet(isPresented: $showingCameraGallery) {
            onCameraGallerySheet
        }
        .sheet(isPresented: Binding(
            get: { !isPad && showingPairingSheet },
            set: { showingPairingSheet = $0 }
        )) {
            PairingView()
        }
        .sheet(isPresented: $showingOptionsSheet) {
            transferOptionsSheet
        }
        .sheet(isPresented: Binding(
            get: { !isPad && showingManualWifiSheet },
            set: { showingManualWifiSheet = $0 }
        )) {
            manualWifiSheet
        }
        .sheet(item: $inspectedPhoto) { photo in
            ImportedPhotoDetailSheet(photo: photo)
        }
        .alert("Delete from Koma?", isPresented: $confirmingPhotoDeletion) {
            Button("Cancel", role: .cancel) { photosToDelete = [] }
            Button("Delete", role: .destructive) {
                let photos = photosToDelete
                photosToDelete = []
                Task { await transfer.deleteImportedPhotos(photos) }
                exitSelectionMode()
            }
        } message: {
            Text("This removes the selected files from Koma.")
        }
        .alert("Saved to Photos", isPresented: $showingSaveConfirmation) {
            Button("OK", role: .cancel) {}
        }
        .alert(
            String(localized: "Transfer"),
            isPresented: Binding(
                get: { transfer.lastError != nil },
                set: { if !$0 { transfer.lastError = nil } }
            ),
            presenting: transfer.lastError
        ) { _ in
            Button("OK", role: .cancel) {
                transfer.lastError = nil
            }
        } message: { err in
            Text(err)
        }
    }

    private var transferContent: some View {
        ZStack(alignment: .bottom) {
            KomaBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if isPad {
                        iPadLibrarySourcesCard
                    } else {
                        cameraImportEntry
                    }

                    if !transfer.frames.isEmpty {
                        emulsionFilterBar
                    }

                    gallerySection
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, isInSplitView ? 28 : 128)
            }

            if #unavailable(iOS 26.0), isSelectingPhotos, !isRegularWidth {
                localSelectionBar
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            transfer.onSaveSelectedLocal = {
                let exportable = transfer.selectedLocalFrames.map(\.primary).filter(\.canSaveToPhotos)
                savePhotos(exportable)
            }
            transfer.onDeleteSelectedLocal = {
                confirmDeletion(of: transfer.selectedLocalFrames)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let prompt = visibleCameraPrompt, !showingCameraGallery {
                    floatingPromptPill(prompt)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let toast = activeResultToast, !showingCameraGallery {
                    resultToast(toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { dismissResultToast() }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: activeResultToast != nil)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: visibleCameraPrompt != nil)
        }
        .onChange(of: transfer.wifiPhase.isConnected) { _, connected in
            showingCameraGallery = connected
        }
        .onChange(of: transfer.cameraPrompt) { _, newPrompt in
            scheduleCameraPrompt(newPrompt)
        }
        .onChange(of: transfer.resultText) { _, newValue in
            guard let newValue, !newValue.isEmpty else { return }
            showResultToast(newValue)
        }
        .onDisappear {
            toastDismissTask?.cancel()
            promptDelayTask?.cancel()
        }
        .onChange(of: transfer.frames.map(\.id)) { _, ids in
            transfer.selectedLocalIDs.formIntersection(ids)
            if let inspectedFrameID, !ids.contains(inspectedFrameID) {
                self.inspectedFrameID = nil
            }
            if ids.isEmpty {
                transfer.isSelectingLocal = false
                if isRegularWidth { isInspectorPresented = false }
            }
        }
        .onChange(of: selectedFilmFilter) { _, _ in
            if isSelectingPhotos {
                transfer.selectedLocalIDs.formIntersection(visibleFrameIDs)
            }
        }
        .inspector(isPresented: Binding(
            get: { isRegularWidth && isInspectorPresented },
            set: { isInspectorPresented = $0 }
        )) {
            transferInspectorPane
                .inspectorColumnWidth(min: 300, ideal: 340, max: 400)
        }
        .komaNavTitle {
            if isSelectingPhotos {
                Text(
                    selectedFrames.isEmpty
                        ? String(localized: "Select Photos")
                        : String(localized: "\(selectedFrames.count) Selected")
                )
                .font(.system(size: 21, weight: .bold))
                .tracking(-0.3)
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.primary)
            } else {
                Text(isPad ? String(localized: "Library") : String(localized: "Transfer"))
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(.primary)
            }
        }
        .toolbar {
            if isSelectingPhotos {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isRegularWidth {
                        let exportable = selectedFrames.map(\.primary).filter(\.canSaveToPhotos)
                        let shareURLs = selectedFrames.map(\.primary.url)
                        let canSave = !exportable.isEmpty && !isSavingPhotos
                        let canAct = !selectedFrames.isEmpty && !isSavingPhotos

                        Button {
                            savePhotos(exportable)
                        } label: {
                            Label("Save", systemImage: "square.and.arrow.down")
                        }
                        .disabled(!canSave)

                        ShareLink(items: shareURLs) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .disabled(!canAct)

                        Button(role: .destructive) {
                            confirmDeletion(of: selectedFrames)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .disabled(!canAct)
                    }

                    Button {
                        toggleSelectAllVisible()
                    } label: {
                        Image(systemName: allVisibleSelected ? "checklist.unchecked" : "checklist.checked")
                    }
                    .accessibilityLabel(allVisibleSelected ? String(localized: "Deselect All") : String(localized: "Select All"))
                    .disabled(filteredFrames.isEmpty || isSavingPhotos)

                    Button {
                        exitSelectionMode()
                    } label: {
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("Done")
                    .disabled(isSavingPhotos)
                }
            } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        importSourceMenuItems
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Import Sources")
                    .disabled(transfer.isImporting || transfer.wifiPhase.isBusy)

                    Button {
                        showingOptionsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel(isPad ? String(localized: "Library Options") : String(localized: "Transfer Options"))

                    Button {
                        enterSelectionMode()
                    } label: {
                        Image(systemName: "checkmark.circle")
                    }
                    .accessibilityLabel("Select Photos")
                    .disabled(isSavingPhotos || transfer.frames.isEmpty)

                    if isRegularWidth {
                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Image(systemName: "sidebar.trailing")
                        }
                        .accessibilityLabel(isInspectorPresented ? String(localized: "Hide Inspector") : String(localized: "Show Inspector"))
                        .keyboardShortcut("i", modifiers: [.command, .option])
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var transferInspectorPane: some View {
        if let frame = inspectedFrame {
            PhotoInspectorContent(
                frame: frame,
                onSaveToPhotos: frame.primary.canSaveToPhotos ? {
                    savePhotos([frame.primary])
                } : nil,
                onDelete: {
                    confirmDeletion(of: [frame])
                },
                isSavingToPhotos: isSavingPhotos
            )
            .id(frame.id)
        } else {
            ContentUnavailableView(
                "No Photo Selected",
                systemImage: "photo",
                description: Text("Select a frame to inspect EXIF, film recipe, and file details.")
            )
        }
    }

    // MARK: - iPad Library Sources Card

    private var iPadLibrarySourcesCard: some View {
        let disabled = isSelectingPhotos || transfer.isImporting || transfer.wifiPhase.isBusy
        return VStack(spacing: 10) {
            if transfer.wifiPhase == .connectingUSB {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    Text(transfer.statusMessage ?? String(localized: "Waiting for USB-C card reader…"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        transfer.cancelActiveOperation()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.komaAlert)
                    .frame(minHeight: 44)
                }
            } else if isRegularWidth {
                HStack(spacing: 10) {
                    iPadPhotosLibraryButton(disabled: disabled)
                        .layoutPriority(1)

                    iPadFolderImportButton(disabled: disabled)

                    iPadUSBImportButton(disabled: disabled)

                    Spacer(minLength: 4)

                    iPadQuickOptionsButton(disabled: isSelectingPhotos)
                }
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        iPadPhotosLibraryButton(disabled: disabled, expand: true)
                        iPadQuickOptionsButton(disabled: isSelectingPhotos)
                    }
                    HStack(spacing: 8) {
                        iPadFolderImportButton(disabled: disabled, expand: true)
                        iPadUSBImportButton(disabled: disabled, expand: true)
                    }
                }
            }
        }
        .komaCard(cornerRadius: 20, padding: 12, bordered: true)
        .opacity(isSelectingPhotos ? 0.44 : 1)
        .scaleEffect(isSelectingPhotos ? 0.985 : 1)
    }

    private func iPadPhotosLibraryButton(disabled: Bool, expand: Bool = false) -> some View {
        Button {
            transfer.selectedRoute = .photos
            transfer.importFromPhotosLibrary()
        } label: {
            Label("Read Photos Library", systemImage: "photo.on.rectangle.angled")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(Color.komaPrimaryButtonFg)
                .padding(.horizontal, 16)
                .frame(maxWidth: expand ? .infinity : nil)
                .frame(minHeight: 44)
                .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    private func iPadFolderImportButton(disabled: Bool, expand: Bool = false) -> some View {
        Button {
            transfer.selectedRoute = .folder
            showingFolderPicker = true
        } label: {
            Label("Import Folder", systemImage: "folder")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(maxWidth: expand ? .infinity : nil)
                .frame(minHeight: 44)
                .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    private func iPadUSBImportButton(disabled: Bool, expand: Bool = false) -> some View {
        Button {
            transfer.selectedRoute = .usb
            transfer.connectUSB()
        } label: {
            Label("USB-C Card", systemImage: "cable.connector")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(maxWidth: expand ? .infinity : nil)
                .frame(minHeight: 44)
                .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    private func iPadQuickOptionsButton(disabled: Bool) -> some View {
        Button {
            showingOptionsSheet = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(disabled)
        .accessibilityLabel(String(localized: "Library Options"))
    }

    // MARK: - Camera Import & Compact Options Dock

    private var cameraImportEntry: some View {
        let disabled = isSelectingPhotos || transfer.wifiPhase.isBusy
            || (transfer.isImporting && !transfer.wifiPhase.isConnected)
        let hasModelBadge = camera.pairedCamera != nil || transfer.wifiPhase.isConnected
            || (camera.reportedModel.map { !$0.isEmpty } ?? false)
        return Group {
            if isRegularWidth {
                HStack(spacing: 16) {
                    cameraImportPrimaryZone(disabled: disabled, hasModelBadge: hasModelBadge)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(Color.komaHairline)
                        .frame(width: 1, height: 40)

                    cameraImportOptionsZone
                        .frame(maxWidth: 360)
                }
            } else {
                VStack(spacing: 11) {
                    cameraImportPrimaryZone(disabled: disabled, hasModelBadge: hasModelBadge)
                    Divider().overlay(Color.komaHairline)
                    cameraImportOptionsZone
                }
            }
        }
        .komaCard(cornerRadius: 20, padding: 14, bordered: true)
        .opacity(isSelectingPhotos ? 0.44 : (disabled ? 0.65 : 1))
        .scaleEffect(isSelectingPhotos ? 0.985 : 1)
    }

    private func cameraImportPrimaryZone(disabled: Bool, hasModelBadge: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                if transfer.wifiPhase.isConnected {
                    showingCameraGallery = true
                } else if canWakeWifi {
                    transfer.selectedRoute = .wifi
                    AppModel.shared.startWifiTransfer(skipBLEWake: false)
                } else {
                    showingManualWifiSheet = true
                }
            } label: {
                HStack(spacing: 12) {
                    CameraHardwareVisual(
                        style: CameraAssetCatalog.bodyStyle(forCameraNamed: connectedCameraTitle),
                        isLive: canWakeWifi || transfer.wifiPhase.isConnected,
                        scale: 0.23,
                        showShadow: false,
                        interactive: false,
                        searching: transfer.wifiPhase.isBusy
                    )
                    .frame(width: 48, height: 40)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text("Import from Camera")
                                .font(.headline)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if hasModelBadge {
                                Text(connectedCameraTitle)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .lineLimit(1)
                            }
                        }
                        Text(cameraImportStatus)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(cameraImportStatusColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !transfer.wifiPhase.isBusy {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .disabled(disabled)

            if transfer.wifiPhase.isBusy {
                Button("Cancel") { transfer.cancelActiveOperation() }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
        }
    }

    private var cameraImportOptionsZone: some View {
        Button {
            showingOptionsSheet = true
        } label: {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        optionsSpecChip(
                            transfer.lastCountLimit.map { String(localized: "Last \($0)") } ?? String(localized: "All")
                        )
                        optionsSpecChip(
                            transfer.photoSize == .original ? String(localized: "Original") : String(localized: "Resized")
                        )
                        if let extra = extraFileTypesCompact {
                            optionsSpecChip(extra)
                        }
                        if transfer.autoSaveToPhotos {
                            optionsSpecChip(String(localized: "Auto-Save"))
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .komaHorizontalScrollFade(edgeFraction: 0.04)
                .allowsHitTesting(false)

                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(isSelectingPhotos)
        .accessibilityLabel("Transfer Options")
    }

    private func optionsSpecChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 4)
            .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .lineLimit(1)
    }

    private var extraFileTypesCompact: String? {
        switch (transfer.includeRAW, transfer.includeMovies) {
        case (true, true): "RAW + MOV"
        case (true, false): "RAW"
        case (false, true): "MOV"
        case (false, false): nil
        }
    }

    private var cameraImportStatusColor: Color {
        if transfer.wifiPhase.isConnected || canWakeWifi { return Color.komaActive }
        return .secondary
    }

    private var cameraImportStatus: String {
        if transfer.wifiPhase.isConnected { return String(localized: "Connected") }
        if transfer.wifiPhase.isBusy {
            return transfer.statusMessage ?? String(localized: "Connecting to Camera…")
        }
        return canWakeWifi ? String(localized: "Bluetooth ready") : String(localized: "Connect over Wi-Fi")
    }

    // MARK: - Emulsion Filter Chips

    private var emulsionFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterChip(title: String(localized: "All \(transfer.frames.count)"), stripeColor: nil, isSelected: selectedFilmFilter == nil) {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.82)) {
                        selectedFilmFilter = nil
                    }
                }

                ForEach(availableFilmFilters, id: \.self) { sim in
                    let swatch = FilmEmulsionStyle.swatch(forLabel: sim)
                    filterChip(title: sim, stripeColor: swatch.color, isSelected: selectedFilmFilter == sim) {
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.82)) {
                            selectedFilmFilter = selectedFilmFilter == sim ? nil : sim
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
        .komaHorizontalScrollFade()
        .padding(.horizontal, -20)
    }

    private func filterChip(title: String, stripeColor: Color?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let stripeColor {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(stripeColor)
                        .frame(width: 3, height: 10)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.komaPrimaryButtonFg : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(isSelected ? Color.komaPrimaryButtonBg : Color.komaSurface, in: Capsule())
            .overlay {
                if !isSelected {
                    Capsule().strokeBorder(Color.komaHairline)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Date-Grouped 2-Column Leica Gallery Grid

    private var gallerySection: some View {
        Group {
            if transfer.frames.isEmpty {
                emptyGalleryCard
            } else if filteredFrames.isEmpty {
                VStack(spacing: 8) {
                    Text("No frames match \(selectedFilmFilter ?? "")")
                        .font(.subheadline.weight(.semibold))
                    Button("Show All Frames") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedFilmFilter = nil
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .komaCard(cornerRadius: 22, padding: 16, bordered: false)
            } else {
                let columns = isRegularWidth
                    ? [GridItem(.adaptive(minimum: 195, maximum: 260), spacing: 14)]
                    : [
                        GridItem(.flexible(), spacing: 11),
                        GridItem(.flexible(), spacing: 11),
                    ]
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(groupedFilteredDays) { section in
                        let sectionIDs = Set(section.frames.map(\.id))
                        let allDaySelected = !sectionIDs.isEmpty && sectionIDs.isSubset(of: selectedPhotoIDs)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(formattedDayTitle(section.day))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)

                                Spacer()

                                if isSelectingPhotos {
                                    Button {
                                        toggleSelectDay(section)
                                    } label: {
                                        Text(allDaySelected ? String(localized: "Deselect Day") : String(localized: "Select Day"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.blue)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isSavingPhotos)
                                    .transition(.opacity)
                                } else {
                                    Text("\(section.frames.count)")
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, 2)

                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(section.frames) { frame in
                                    localFrameCard(frame)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func localFrameCard(_ frame: LocalFrame) -> some View {
        let selected = selectedPhotoIDs.contains(frame.id)
        let isInspected = isRegularWidth && isInspectorPresented && inspectedFrameID == frame.id
        return Button {
            if isSelectingPhotos {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.68)) {
                    if selected {
                        transfer.selectedLocalIDs.remove(frame.id)
                    } else {
                        transfer.selectedLocalIDs.insert(frame.id)
                    }
                }
            } else if isRegularWidth {
                inspectedFrameID = frame.id
                withAnimation(.easeInOut(duration: 0.2)) {
                    isInspectorPresented = true
                }
            } else {
                inspectedPhoto = frame.primary
            }
        } label: {
            GalleryFrameCard(
                photo: frame.primary,
                pairedRaw: frame.raw,
                isSelecting: isSelectingPhotos,
                isSelected: selected,
                onInspectRaw: { raw in
                    if isRegularWidth {
                        inspectedFrameID = frame.id
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isInspectorPresented = true
                        }
                    } else {
                        inspectedPhoto = raw
                    }
                }
            )
            .overlay {
                if isInspected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GalleryCardPressStyle())
        .hoverEffect(.highlight)
        .draggable(frame.primary.url)
        .sensoryFeedback(.selection, trigger: selected)
        .accessibilityLabel(frame.primary.fileName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if !isSelectingPhotos {
                Button("Select", systemImage: "checkmark.circle") {
                    enterSelectionMode(preselecting: frame.id)
                }
                if frame.primary.canSaveToPhotos {
                    Button("Save to Photos", systemImage: "square.and.arrow.down") {
                        savePhotos([frame.primary])
                    }
                }
                Button("Delete from Koma", systemImage: "trash", role: .destructive) {
                    confirmDeletion(of: [frame])
                }
            }
        }
        .disabled(isSavingPhotos)
    }

    private var localSelectionBar: some View {
        let exportable = selectedFrames.map(\.primary).filter(\.canSaveToPhotos)
        let shareURLs = selectedFrames.map(\.primary.url)
        let canSave = !exportable.isEmpty && !isSavingPhotos
        let canAct = !selectedFrames.isEmpty && !isSavingPhotos
        let buttonHeight: CGFloat = 44
        return VStack(spacing: 8) {
            if !selectedFrames.isEmpty && exportable.isEmpty {
                Text("RAW files stay in Koma.")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .komaGlassCapsule(interactive: false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            HStack(spacing: 10) {
                Button {
                    savePhotos(exportable)
                } label: {
                    Label(
                        exportable.isEmpty
                            ? String(localized: "Save to Photos")
                            : String(localized: "Save \(exportable.count) to Photos"),
                        systemImage: "square.and.arrow.down"
                    )
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: buttonHeight)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                    .opacity(canSave ? 1 : 0.32)
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityValue(Text("\(selectedFrames.count) selected"))

                ShareLink(items: shareURLs) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canAct ? Color.primary : Color.secondary)
                        .frame(width: buttonHeight, height: buttonHeight)
                        .background(Color.komaSubtleFill, in: Circle())
                        .overlay { Circle().strokeBorder(Color.komaHairline) }
                        .opacity(canAct ? 1 : 0.35)
                }
                .buttonStyle(.plain)
                .disabled(!canAct)
                .accessibilityLabel("Share")

                Button {
                    confirmDeletion(of: selectedFrames)
                } label: {
                    Label("Delete from Koma", systemImage: "trash")
                        .labelStyle(.iconOnly)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canAct ? Color.komaAlert : Color.secondary)
                        .frame(width: buttonHeight, height: buttonHeight)
                        .background(Color.komaSubtleFill, in: Circle())
                        .overlay { Circle().strokeBorder(Color.komaHairline) }
                        .opacity(canAct ? 1 : 0.35)
                }
                .buttonStyle(.plain)
                .disabled(!canAct)
            }
            .padding(7)
            .komaGlassCapsule(interactive: false)
            .shadow(color: Color.black.opacity(0.12), radius: 18, y: 8)
        }
        .padding(.horizontal, 20)
        .animation(.smooth(duration: 0.2), value: selectedFrames.count)
    }

    private func confirmDeletion(of frames: [LocalFrame]) {
        photosToDelete = frames.flatMap { [$0.primary] + [$0.raw].compactMap { $0 } }
        confirmingPhotoDeletion = true
    }

    private func savePhotos(_ photos: [ImportedPhoto]) {
        guard !photos.isEmpty, !transfer.isSavingLocal else { return }
        transfer.isSavingLocal = true
        Task {
            defer { transfer.isSavingLocal = false }
            do {
                try await transfer.saveToPhotosLibrary(photos)
                exitSelectionMode()
                showingSaveConfirmation = true
            } catch {
                transfer.lastError = (error as? ImportError)?.description ?? error.localizedDescription
            }
        }
    }

    private var emptyGalleryCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 58, height: 58)
                .komaGlassCircle(interactive: false)

            Text("No Frames Yet")
                .font(.headline)
                .foregroundStyle(.primary)

            if isPad {
                Text("Scan Fujifilm photos from your Photos Library, a folder, or a USB-C card reader.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)

                HStack(spacing: 10) {
                    iPadPhotosLibraryButton(disabled: transfer.isImporting || transfer.wifiPhase.isBusy)

                    Menu {
                        importSourceMenuItems
                    } label: {
                        Label("More Sources", systemImage: "plus")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .disabled(transfer.isImporting || transfer.wifiPhase.isBusy)
                }
            } else {
                Menu {
                    importSourceMenuItems
                } label: {
                    Label("Import Sources", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(transfer.isImporting || transfer.wifiPhase.isBusy)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .komaCard(cornerRadius: 24, padding: 20, bordered: false)
    }

    @ViewBuilder
    private var importSourceMenuItems: some View {
        if isPad {
            Button {
                transfer.selectedRoute = .photos
                transfer.importFromPhotosLibrary()
            } label: {
                Label("Photos Library", systemImage: "photo.on.rectangle.angled")
            }

            Button {
                transfer.selectedRoute = .folder
                showingFolderPicker = true
            } label: {
                Label("Folder / SD Card", systemImage: "folder")
            }

            Button {
                transfer.selectedRoute = .usb
                transfer.connectUSB()
            } label: {
                Label("USB-C Card Reader", systemImage: "cable.connector")
            }
        } else {
            Button {
                if transfer.isWifiConnected {
                    showingCameraGallery = true
                } else if canWakeWifi {
                    transfer.selectedRoute = .wifi
                    AppModel.shared.startWifiTransfer(skipBLEWake: false)
                }
            } label: {
                Label("Import from Wi-Fi", systemImage: "wifi")
            }
            .disabled(!canImportFromWifi)

            Button {
                transfer.selectedRoute = .usb
                transfer.connectUSB()
            } label: {
                Label("USB-C (RAW + JPEG)", systemImage: "cable.connector")
            }

            Button {
                transfer.selectedRoute = .folder
                showingFolderPicker = true
            } label: {
                Label("Folder / SD Card", systemImage: "folder")
            }

            Button {
                transfer.selectedRoute = .photos
                let modelHint = camera.reportedModel ?? camera.pairedCamera?.name ?? "X100VI"
                transfer.importFromPhotosLibrary(cameraModel: modelHint)
            } label: {
                Label("Photos Library", systemImage: "photo.on.rectangle")
            }

            Divider()

            if canOfferPairing {
                Button {
                    showingPairingSheet = true
                } label: {
                    Label("Pair", systemImage: "link")
                }
            }

            Button {
                showingManualWifiSheet = true
            } label: {
                Label("Manual Wi-Fi…", systemImage: "wifi.circle")
            }
        }
    }

    // MARK: - Camera Gallery

    private var connectedCameraTitle: String {
        if case .connected(let name, _) = transfer.wifiPhase {
            return CameraAssetCatalog.modelTitle(forCameraNamed: name)
        }
        return cameraDisplayModel
    }

    private var onCameraGallerySheet: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                KomaBackground()

                if transfer.remoteFrames.isEmpty {
                    ContentUnavailableView("No Transferable Photos", systemImage: "photo.on.rectangle.angled")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Select the photos you want to import.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            cameraPhotoGrid
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 96)
                    }
                }

                cameraImportBar
                    .padding(.bottom, 10)
            }
            .navigationTitle(connectedCameraTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingCameraGallery = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    let allSelected = !transfer.remoteItems.isEmpty && transfer.selectedItemIDs.count == transfer.remoteItems.count
                    Button(allSelected ? String(localized: "Clear") : String(localized: "Select All")) {
                        if allSelected {
                            transfer.clearSelection()
                        } else {
                            transfer.selectAllRemote()
                        }
                    }
                    .disabled(transfer.isImporting || transfer.remoteItems.isEmpty)
                }
            }
            .alert("Transfer", isPresented: transferErrorPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(transfer.lastError ?? "")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var cameraPhotoGrid: some View {
        let columns = isRegularWidth
            ? [GridItem(.adaptive(minimum: 135, maximum: 175), spacing: 8)]
            : Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return LazyVGrid(columns: columns, spacing: isRegularWidth ? 8 : 6) {
            ForEach(transfer.remoteFrames) { frame in
                let item = frame.primary
                let selected = transfer.selectedItemIDs.contains(item.id)
                Button {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.68)) {
                        transfer.toggleSelection(item)
                        if let raw = frame.raw, transfer.selectedItemIDs.contains(raw.id) == selected {
                            transfer.toggleSelection(raw)
                        }
                    }
                } label: {
                    RemoteThumbCell(
                        item: item,
                        hasPairedRaw: frame.raw != nil,
                        thumbImage: transfer.thumbnailImages[item.id],
                        isSelected: selected
                    )
                }
                .buttonStyle(GalleryCardPressStyle())
                .sensoryFeedback(.selection, trigger: selected)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onAppear { transfer.loadThumbnailIfNeeded(for: item) }
                .disabled(transfer.isImporting)
            }
        }
    }

    private var cameraImportBar: some View {
        let count = transfer.remoteFrames.count { transfer.selectedItemIDs.contains($0.id) }
        let importDisabled = count == 0 || transfer.isImporting
        let importNewDisabled = transfer.isImporting || transfer.remoteItems.isEmpty

        return VStack(spacing: 8) {
            CameraImportProgress(transfer: transfer)

            if !transfer.isImporting, let result = transfer.resultText {
                HStack(spacing: 10) {
                    Text(result)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let retry = transfer.retryFailed {
                        Button("Retry Failed", action: retry)
                            .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .komaGlassCapsule(interactive: false)
            }

            HStack(spacing: 10) {
                Button {
                    transfer.downloadSelected()
                } label: {
                    Label(
                        count == 0 ? String(localized: "Import") : String(localized: "Import (\(count))"),
                        systemImage: "arrow.down.circle"
                    )
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                    .opacity(importDisabled ? 0.32 : 1)
                }
                .buttonStyle(.plain)
                .disabled(importDisabled)

                Button {
                    transfer.importNew(todayOnly: false)
                } label: {
                    Text("Import New")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.komaSubtleFill, in: Capsule())
                        .overlay { Capsule().strokeBorder(Color.komaHairline) }
                        .opacity(importNewDisabled ? 0.35 : 1)
                }
                .buttonStyle(.plain)
                .disabled(importNewDisabled)
            }
            .padding(7)
            .komaGlassCapsule(interactive: false)
            .shadow(color: Color.black.opacity(0.12), radius: 18, y: 8)
        }
        .padding(.horizontal, 20)
    }

    private var transferErrorPresented: Binding<Bool> {
        Binding(
            get: { transfer.lastError != nil },
            set: { if !$0 { transfer.lastError = nil } }
        )
    }

    // MARK: - Floating Toasts & Debounced Camera Prompt

    private func scheduleCameraPrompt(_ prompt: String?) {
        promptDelayTask?.cancel()
        promptDelayTask = nil
        guard let prompt, !prompt.isEmpty else {
            withAnimation(.smooth(duration: 0.22)) {
                visibleCameraPrompt = nil
            }
            return
        }
        // Only surface camera confirmation prompts if the camera actually waits
        // for user input (> 1.5s), avoiding 200ms transient flashes during fast handshakes.
        promptDelayTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if transfer.cameraPrompt == prompt {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        visibleCameraPrompt = prompt
                    }
                }
            }
        }
    }

    private func showResultToast(_ message: String) {
        toastDismissTask?.cancel()
        let keepLonger = transfer.retryFailed != nil
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            activeResultToast = message
        }
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(keepLonger ? 6.0 : 2.8))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissResultToast() }
        }
    }

    private func dismissResultToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        withAnimation(.smooth(duration: 0.24)) {
            activeResultToast = nil
        }
    }

    private func resultToast(_ message: String) -> some View {
        let hasRetry = transfer.retryFailed != nil
        return HStack(spacing: 8) {
            Image(systemName: hasRetry ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasRetry ? Color.komaWaiting : Color.komaActive)

            Text(message)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.komaPrimaryButtonFg)
                .lineLimit(2)

            if let retry = transfer.retryFailed {
                Button("Retry") {
                    dismissResultToast()
                    retry()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.komaPrimaryButtonBg)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.komaPrimaryButtonFg, in: Capsule())
                .buttonStyle(.plain)
                .disabled(transfer.isImporting)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.komaPrimaryButtonBg, in: Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 6)
    }

    private func floatingPromptPill(_ text: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "camera.viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.komaWaiting)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .background(Color.komaSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.komaWaiting.opacity(0.4), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
    }

    private func promptBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.komaWaiting)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(14)
        .komaGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Color.komaWaiting)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Color.komaAlert)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(14)
        .komaGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Color.komaAlert)
    }

    // MARK: - Transfer Options Sheet (Clean native menu rows, zero nested capsules)

    private var transferOptionsSheet: some View {
        NavigationStack {
            Form {
                if isPad {
                    Section("Library Import") {
                        Picker("Scan Limit", selection: Binding(
                            get: { transfer.lastCountLimit ?? 0 },
                            set: { transfer.lastCountLimit = ($0 == 0) ? nil : $0 }
                        )) {
                            Text("Last 30").tag(30)
                            Text("Last 100").tag(100)
                            Text("All").tag(0)
                        }
                        .pickerStyle(.menu)
                    }
                } else {
                    if #unavailable(iOS 26.0), transfer.wifiPhase.isConnected {
                        Section("Camera Connection") {
                            Button("Disconnect Camera", role: .destructive) {
                                confirmingDisconnect = true
                            }
                            .disabled(transfer.isImporting)
                        }
                    }

                    Section("Transfer") {
                        Picker("Pull Limit", selection: Binding(
                            get: { transfer.lastCountLimit ?? 0 },
                            set: { transfer.lastCountLimit = ($0 == 0) ? nil : $0 }
                        )) {
                            Text("Last 10").tag(10)
                            Text("Last 30").tag(30)
                            Text("Last 100").tag(100)
                            Text("All").tag(0)
                        }
                        .pickerStyle(.menu)

                        Picker("Wi-Fi Quality", selection: Binding(
                            get: { transfer.photoSize },
                            set: { transfer.updatePhotoSize($0) }
                        )) {
                            Text("Original").tag(PhotoSize.original)
                            Text("Resized").tag(PhotoSize.resized)
                        }
                        .pickerStyle(.menu)
                    }
                }

                Section("Files") {
                    Toggle("Include RAW", isOn: Binding(
                        get: { transfer.includeRAW },
                        set: { transfer.includeRAW = $0 }
                    ))
                    .tint(.green)

                    Toggle("Include Movies", isOn: Binding(
                        get: { transfer.includeMovies },
                        set: { transfer.includeMovies = $0 }
                    ))
                    .tint(.green)

                    Toggle("Auto-Save to Photos", isOn: Binding(
                        get: { transfer.autoSaveToPhotos },
                        set: { transfer.autoSaveToPhotos = $0 }
                    ))
                    .tint(.green)
                }
            }
            .scrollContentBackground(.hidden)
            .background(KomaBackground())
            .navigationTitle(isPad ? String(localized: "Library Options") : String(localized: "Transfer Options"))
            .alert("Disconnect Camera?", isPresented: $confirmingDisconnect) {
                Button("Cancel", role: .cancel) {}
                Button("Disconnect Camera", role: .destructive) { transfer.disconnectCamera() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingOptionsSheet = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Manual Wi-Fi Sheet

    private var manualWifiSheet: some View {
        NavigationStack {
            Form {
                Section("Camera Wi-Fi") {
                    TextField("SSID (optional if joined)", text: $manualSSID)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("Password (optional)", text: $manualPassword)
                }

                Section {
                    Button("Connect") {
                        showingManualWifiSheet = false
                        transfer.selectedRoute = .wifi
                        AppModel.shared.startWifiTransfer(
                            skipBLEWake: true,
                            manualSSID: manualSSID.isEmpty ? nil : manualSSID,
                            manualPassword: manualPassword
                        )
                    }
                    .font(.headline)
                }
            }
            .scrollContentBackground(.hidden)
            .background(KomaBackground())
            .navigationTitle("Manual Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingManualWifiSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Photo Telemetry Sheet

struct ImportedPhotoDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let photo: ImportedPhoto

    @State private var fullImage: UIImage?
    @State private var savedBanner = false

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let fullImage {
                            Image(uiImage: fullImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.komaSurface)
                                .frame(height: 220)
                                .overlay { ProgressView() }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                if let sim = photo.filmSimulationLabel {
                                    let sw = FilmEmulsionStyle.swatch(forLabel: sim)
                                    HStack(spacing: 6) {
                                        Circle().fill(sw.color).frame(width: 7, height: 7)
                                        Text(sim)
                                            .font(.caption.weight(.bold))
                                    }
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.komaSubtleFill, in: Capsule())
                                }
                                Text(photo.kind.rawValue.uppercased())
                                    .font(.caption2.weight(.semibold).monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.komaSubtleFill, in: Capsule())
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(photo.fileSize), countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Text(photo.fileName)
                                .font(.headline.monospaced())

                            if let point = photo.metadata.coordinate {
                                Label(String(format: "%.5f°, %.5f°", point.latitude, point.longitude),
                                      systemImage: "location.fill").foregroundStyle(Color.komaActive)
                            } else if photo.kind != .movie {
                                Label(photo.metadata.readable ? String(localized: "No GPS in EXIF") : String(localized: "GPS unavailable"),
                                      systemImage: "location.slash").foregroundStyle(.secondary)
                            }
                            if let exif = photo.exif {
                                KomaTelemetryWell(cells: [
                                    .init(label: "SHUTTER", value: exif.exposureTime.map { $0 < 1 ? "1/\(Int((1 / $0).rounded()))s" : String(format: "%.1fs", $0) } ?? "—"),
                                    .init(label: "APERTURE", value: exif.fNumber.map { String(format: "f/%.1f", $0) } ?? "—"),
                                    .init(label: "ISO", value: exif.iso.map { "\($0)" } ?? "—"),
                                ])
                            }
                        }
                        .komaCard(cornerRadius: 20, padding: 14, bordered: false)

                        if let exif = photo.exif, let fuji = exif.fuji {
                            fujiMakerNoteCard(fuji)
                        }

                        HStack(spacing: 10) {
                            if photo.kind != .raw {
                                Button {
                                    Task {
                                        try? await model.transfer.saveToPhotosLibrary(url: photo.url, kind: photo.kind)
                                        savedBanner = true
                                    }
                                } label: {
                                    Label(
                                        savedBanner ? String(localized: "Saved") : String(localized: "Save"),
                                        systemImage: savedBanner ? "checkmark" : "square.and.arrow.down"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(Color.komaPrimaryButtonFg)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(savedBanner ? String(localized: "Saved") : String(localized: "Save to Photos"))
                            }

                            Button(role: .destructive) {
                                Task {
                                    await model.transfer.deleteImportedPhotos([photo])
                                    dismiss()
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(Color.komaAlert)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Delete from Koma"))

                            ShareLink(item: photo.url) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 48, height: 48)
                                    .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Share"))
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Frame Telemetry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                let url = photo.url
                let kind = photo.kind
                fullImage = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    if kind == .raw, let range = ExifReader.rafEmbeddedJPEG(data) {
                        return UIImage(data: data.subdata(in: range))
                    }
                    return UIImage(data: data)
                }.value
            }
        }
    }

    private func fujiMakerNoteCard(_ fuji: FujiMakerNote) -> some View {
        let rows: [(LocalizedStringKey, String)] = {
            var list: [(LocalizedStringKey, String)] = []
            if let dr = fuji.dynamicRange { list.append(("Dynamic Range", "DR\(dr)")) }
            if let wb = fuji.whiteBalance {
                let shift = fuji.wbShift.map { " (R\($0.red >= 0 ? "+\($0.red)" : "\($0.red)") B\($0.blue >= 0 ? "+\($0.blue)" : "\($0.blue)"))" } ?? ""
                list.append(("White Balance", wb + shift))
            }
            if let hi = fuji.highlight { list.append(("Highlight", String(format: "%+.1f", hi))) }
            if let sh = fuji.shadow { list.append(("Shadow", String(format: "%+.1f", sh))) }
            if let g = fuji.grainStrength { list.append(("Grain", g + (fuji.grainSize.map { " · \($0)" } ?? ""))) }
            if let cc = fuji.colorChrome { list.append(("Color Chrome", cc)) }
            if let ccb = fuji.colorChromeFXBlue { list.append(("FX Blue", ccb)) }
            if let cl = fuji.clarity { list.append(("Clarity", "\(cl >= 0 ? "+\(cl)" : "\(cl)")")) }
            if let st = fuji.shutterUsed { list.append(("Shutter Type", st)) }
            return list
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Text("RECIPE TELEMETRY")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(1.0)
                .foregroundStyle(.secondary)

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack {
                    Text(row.0)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(row.1)
                        .font(.caption.weight(.semibold).monospaced())
                }
                if idx < rows.count - 1 {
                    Divider().overlay(Color.komaHairline)
                }
            }
        }
        .komaCard(cornerRadius: 20, padding: 14, bordered: false)
    }
}
