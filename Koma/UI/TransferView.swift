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
    @EnvironmentObject private var model: AppModel

    @State private var showingOptionsSheet = false
    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""
    @State private var showingFolderPicker = false
    @State private var revealWifiPassword = false
    @State private var inspectedPhoto: ImportedPhoto?
    @State private var selectedFilmFilter: String? = nil

    private var transfer: PhotoTransferService { model.transfer }
    private var bleReady: Bool { model.camera.state == .ready }

    private var cameraDisplayModel: String {
        if let reported = model.camera.reportedModel, !reported.isEmpty {
            return CameraAssetCatalog.modelTitle(forCameraNamed: reported)
        }
        if let paired = model.camera.pairedCamera {
            return CameraAssetCatalog.modelTitle(for: paired)
        }
        return "Fujifilm"
    }

    private var availableFilmFilters: [String] {
        var counts: [String: Int] = [:]
        for frame in transfer.frames {
            if let label = frame.film {
                counts[label, default: 0] += 1
            }
        }
        return counts.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            return a.key < b.key
        }.map(\.key)
    }

    private var filteredFrames: [LocalFrame] {
        guard let filter = selectedFilmFilter else { return transfer.frames }
        return transfer.frames.filter { $0.film == filter }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if #unavailable(iOS 26.0) {
                            cameraStrip
                        }

                        optionsSummaryRow
                        if let result = transfer.resultText {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(result).font(.subheadline.monospacedDigit())
                                if let retry = transfer.retryFailed {
                                    Button("Retry Failed", action: retry).disabled(transfer.isImporting)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .komaCard(cornerRadius: 16, padding: 14)
                        }

                        if let creds = transfer.wifiCredentials {
                            wifiCredentialsBar(creds)
                        }

                        if let prompt = transfer.cameraPrompt {
                            promptBanner(prompt)
                        }

                        if transfer.wifiPhase.isConnected {
                            remoteGallerySection
                        }

                        if !transfer.frames.isEmpty {
                            emulsionFilterBar
                        }

                        gallerySection
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 120)
                    .animation(.smooth(duration: 0.3), value: transfer.frames.count)
                    .animation(.smooth(duration: 0.3), value: transfer.wifiPhase.isConnected)
                }
            }
            .komaNavTitle("Transfer")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                                transfer.selectedRoute = .usb
                                transfer.connectUSB()
                            }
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
                            let modelHint = model.camera.reportedModel ?? model.camera.pairedCamera?.name ?? "X100VI"
                            transfer.importFromPhotosLibrary(cameraModel: modelHint)
                        } label: {
                            Label("Photos Library", systemImage: "photo.on.rectangle")
                        }

                        Divider()

                        Button {
                            showingManualWifiSheet = true
                        } label: {
                            Label("Manual Wi-Fi…", systemImage: "wifi")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(String(localized: "Import Sources"))

                    Button {
                        showingOptionsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel(String(localized: "Transfer Options"))
                }
            }
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let folder = urls.first {
                transfer.importFromFolder(folder)
            }
        }
        .sheet(isPresented: $showingOptionsSheet) {
            transferOptionsSheet
        }
        .sheet(isPresented: $showingManualWifiSheet) {
            manualWifiSheet
        }
        .sheet(item: $inspectedPhoto) { photo in
            ImportedPhotoDetailSheet(photo: photo)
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

    // MARK: - Transfer Summary

    private var optionsSummaryRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                summaryFields(inRow: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2), spacing: 12) {
                summaryFields(inRow: false)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func summaryFields(inRow: Bool) -> some View {
        summaryField("Pull Limit", transfer.lastCountLimit.map { String(localized: "Last \($0)") } ?? String(localized: "All"))
        if inRow { Spacer(minLength: 14) }
        summaryField("Wi-Fi Quality", transfer.photoSize == .original ? String(localized: "Original") : String(localized: "Resized"))
        if inRow { Spacer(minLength: 14) }
        summaryField("Extra Files", extraFileTypes)
        if inRow { Spacer(minLength: 14) }
        summaryField("Auto-Save", transfer.autoSaveToPhotos ? String(localized: "Photos") : String(localized: "Off"))
    }

    private var extraFileTypes: String {
        switch (transfer.includeRAW, transfer.includeMovies) {
        case (true, true): "RAW + MOV"
        case (true, false): "RAW"
        case (false, true): "MOV"
        case (false, false): String(localized: "None")
        }
    }

    private func summaryField(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Compact Camera Pull Strip

    private var cameraStrip: some View {
        HStack(spacing: 12) {
            stripLeadingIndicator

            VStack(alignment: .leading, spacing: 2) {
                Text(stripHeadline)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let stripSubtitle {
                    Text(stripSubtitle)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            stripTrailingAction
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .bottom) {
            if transfer.isImporting {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.komaActive)
                        .frame(width: max(12, geo.size.width * transfer.downloadProgress), height: 2.5)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var stripLeadingIndicator: some View {
        ZStack {
            if transfer.isImporting {
                ProgressView()
                    .controlSize(.mini)
            } else {
                switch transfer.wifiPhase {
                case .connectingUSB:
                    Image(systemName: "cable.connector")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.komaWaiting)
                        .symbolEffect(.pulse, isActive: true)
                case .wakingBLE, .joiningWifi, .connectingPTP:
                    Image(systemName: "wifi")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.komaWaiting)
                        .symbolEffect(.pulse, isActive: true)
                default:
                    Circle()
                        .fill(stripDotColor)
                        .frame(width: 8, height: 8)
                }
            }
        }
        .frame(width: 18, height: 18)
    }

    private var stripSubtitle: String? {
        if transfer.isImporting {
            return transfer.currentFileLabel ?? transfer.statusMessage ?? String(localized: "Importing…")
        }
        switch transfer.wifiPhase {
        case .connectingUSB:
            return String(localized: "USB CARD READER mode")
        case .wakingBLE:
            return String(localized: "BLE handshake")
        case .joiningWifi:
            return String(localized: "Camera hotspot")
        case .connectingPTP:
            return String(localized: "PTP/IP session")
        default:
            if let status = transfer.statusMessage, !status.isEmpty {
                return status
            }
            return nil
        }
    }

    private var stripDotColor: Color {
        if transfer.wifiPhase.isConnected || bleReady { return Color.komaActive }
        if transfer.wifiPhase.isBusy || transfer.isImporting { return Color.komaWaiting }
        return Color.secondary.opacity(0.45)
    }

    private var stripHeadline: String {
        if transfer.isImporting {
            return String(localized: "Importing…")
        }
        switch transfer.wifiPhase {
        case .connected(let camName, let count, let battery):
            let clean = CameraAssetCatalog.modelTitle(forCameraNamed: camName)
            if let battery {
                let pct = (Double(battery) / 100.0).formatted(.percent.precision(.fractionLength(0)))
                return "\(clean) · \(count) · \(pct)"
            }
            return String(localized: "\(clean) · \(count) items")
        case .wakingBLE:
            return String(localized: "\(cameraDisplayModel) · Waking Wi-Fi…")
        case .joiningWifi(let ssid):
            return String(localized: "Joining \(ssid)…")
        case .connectingPTP:
            return String(localized: "Opening Gallery…")
        case .connectingUSB:
            return String(localized: "Waiting for USB-C…")
        case .failed:
            return String(localized: "\(cameraDisplayModel) · Retry")
        case .idle:
            return bleReady
                ? String(localized: "\(cameraDisplayModel) · Wi-Fi Ready")
                : String(localized: "\(cameraDisplayModel) · Offline")
        }
    }

    @ViewBuilder
    private var stripTrailingAction: some View {
        if transfer.isImporting {
            Button {
                transfer.cancelActiveOperation()
            } label: {
                Text("Stop")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Color.komaAlert.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        } else if transfer.wifiPhase.isConnected {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    transfer.disconnectCamera()
                }
            } label: {
                Text("End")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Color.komaAlert.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.komaAlert.opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        } else if transfer.wifiPhase.isBusy {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    transfer.disconnectCamera()
                }
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Stop")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.komaSubtleFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        } else if bleReady {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    transfer.selectedRoute = .wifi
                    model.startWifiTransfer(skipBLEWake: false)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11.5, weight: .bold))
                    Text("Pull")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Color.komaPrimaryButtonFg)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color.komaPrimaryButtonBg, in: Capsule())
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        } else {
            Button {
                showingManualWifiSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wifi")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Join")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color.komaSubtleFill, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }

    // MARK: - Emulsion Filter Chips

    private var emulsionFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            KomaGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    filterChip(title: String(localized: "All \(transfer.frames.count)"), dotColor: nil, isSelected: selectedFilmFilter == nil) {
                        withAnimation(.snappy(duration: 0.22)) { selectedFilmFilter = nil }
                    }

                    ForEach(availableFilmFilters, id: \.self) { sim in
                        let sw = FilmEmulsionStyle.swatch(forLabel: sim)
                        filterChip(title: sim, dotColor: sw.color, isSelected: selectedFilmFilter == sim) {
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedFilmFilter = (selectedFilmFilter == sim) ? nil : sim
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(title: String, dotColor: Color?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.komaPrimaryButtonFg : Color.primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .modifier(FilterChipSurfaceModifier(isSelected: isSelected))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2-Column Leica Gallery Grid

    private var gallerySection: some View {
        Group {
            if transfer.frames.isEmpty {
                emptyGalleryCard
            } else if filteredFrames.isEmpty {
                VStack(spacing: 8) {
                    Text("No frames match \(selectedFilmFilter ?? "")")
                        .font(.subheadline.weight(.semibold))
                    Button("Show All Frames") {
                        selectedFilmFilter = nil
                    }
                    .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .komaCard(cornerRadius: 22, padding: 16)
            } else {
                let columns = [
                    GridItem(.flexible(), spacing: 11),
                    GridItem(.flexible(), spacing: 11),
                ]
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(filteredFrames) { frame in
                        GalleryFrameCard(photo: frame.primary)
                            .onTapGesture { inspectedPhoto = frame.primary }
                            .overlay(alignment: .topLeading) {
                                if let raw = frame.raw {
                                    Button(frame.primary.kind == .heif ? "RAW + HEIF" : "RAW + JPEG") { inspectedPhoto = raw }
                                        .font(.caption2.bold()).buttonStyle(.borderedProminent).padding(6)
                                }
                            }
                    }
                }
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

            Menu {
                Button {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                        transfer.selectedRoute = .usb
                        transfer.connectUSB()
                    }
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
                    let modelHint = model.camera.reportedModel ?? model.camera.pairedCamera?.name ?? "X100VI"
                    transfer.importFromPhotosLibrary(cameraModel: modelHint)
                } label: {
                    Label("Photos Library", systemImage: "photo.on.rectangle")
                }

                Divider()

                Button {
                    showingManualWifiSheet = true
                } label: {
                    Label("Manual Wi-Fi…", systemImage: "wifi")
                }
            } label: {
                Label("Import Frames", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .komaCard(cornerRadius: 24, padding: 20)
    }

    // MARK: - Live Remote Camera Grid (Active Session)

    private var remoteGallerySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("ON CAMERA")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                Text("\(transfer.remoteFrames.count)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.komaActive)
                Spacer()
                Button(transfer.selectedItemIDs.count == transfer.remoteItems.count ? String(localized: "Clear") : String(localized: "Select All")) {
                    if transfer.selectedItemIDs.count == transfer.remoteItems.count {
                        transfer.clearSelection()
                    } else {
                        transfer.selectAllRemote()
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(transfer.isImporting || transfer.remoteItems.isEmpty)
            }

            HStack(spacing: 10) {
                Button {
                    transfer.downloadSelected()
                } label: {
                    Label("Import (\(transfer.selectedItemIDs.count))", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .opacity(transfer.selectedItemIDs.isEmpty || transfer.isImporting ? 0.45 : 1)
                }
                .buttonStyle(.plain)
                .disabled(transfer.selectedItemIDs.isEmpty || transfer.isImporting)

                Button {
                    transfer.importNew(todayOnly: false)
                } label: {
                    Text("Import New")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.komaHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(transfer.isImporting)
            }

            Button {
                transfer.importNew(todayOnly: true)
            } label: {
                Label("Today’s Shots", systemImage: "calendar")
            }
            .disabled(transfer.isImporting)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(transfer.remoteFrames) { frame in
                    let item = frame.primary
                    RemoteThumbCell(
                        item: item,
                        thumbData: transfer.thumbnails[item.id],
                        isSelected: transfer.selectedItemIDs.contains(item.id)
                    )
                    .onAppear { transfer.loadThumbnailIfNeeded(for: item) }
                    .allowsHitTesting(!transfer.isImporting)
                    .overlay(alignment: .bottomLeading) {
                        if frame.raw != nil {
                            Text(item.kind == .heif ? "RAW + HEIF" : "RAW + JPEG").font(.caption2.bold()).padding(4)
                                .background(.thinMaterial, in: Capsule()).padding(4)
                        }
                    }
                    .onTapGesture {
                        let selected = transfer.selectedItemIDs.contains(item.id)
                        transfer.toggleSelection(item)
                        if let raw = frame.raw, transfer.selectedItemIDs.contains(raw.id) == selected {
                            transfer.toggleSelection(raw)
                        }
                    }
                }
            }
        }
        .komaCard(cornerRadius: 22, padding: 14)
    }

    // MARK: - Contextual Banners

    private func wifiCredentialsBar(_ creds: CameraWifiCredentials) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.komaActive)
            VStack(alignment: .leading, spacing: 1) {
                Text(creds.ssid)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text(creds.password.isEmpty
                     ? String(localized: "Open Camera AP")
                     : (revealWifiPassword ? creds.password : String(repeating: "•", count: min(creds.password.count, 14))))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !creds.password.isEmpty {
                Button(revealWifiPassword ? String(localized: "Hide") : String(localized: "Reveal")) {
                    revealWifiPassword.toggle()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

                Button {
                    UIPasteboard.general.string = creds.password
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(7)
                        .background(Color.komaSubtleFill, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .komaGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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

    private var progressBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if transfer.isImporting {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(Color.komaActive).frame(width: 6.5, height: 6.5)
                }
                Text(transfer.currentFileLabel ?? transfer.statusMessage ?? "")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(2)
                Spacer()
                if transfer.isImporting {
                    Button("Cancel") { transfer.cancelActiveOperation() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.komaAlert)
                }
            }
            if transfer.isImporting {
                ProgressView(value: transfer.downloadProgress)
                    .tint(Color.komaActive)
            }
        }
        .komaCard(cornerRadius: 16, padding: 14)
    }

    // MARK: - Transfer Options Sheet (Clean native menu rows, zero nested capsules)

    private var transferOptionsSheet: some View {
        NavigationStack {
            Form {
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
            .navigationTitle("Transfer Options")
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
                        model.startWifiTransfer(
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

// MARK: - 2-Column Leica Frame Card

private struct GalleryFrameCard: View {
    let photo: ImportedPhoto
    @State private var preview: UIImage?

    private var stemName: String {
        (photo.fileName as NSString).deletingPathExtension
    }

    private var exifCaption: String {
        if let exif = photo.exif {
            var parts: [String] = []
            if let exp = exif.exposureTime, exp > 0 {
                parts.append(exp < 1 ? "1/\(Int((1 / exp).rounded()))" : String(format: "%.1fs", exp))
            }
            if let f = exif.fNumber {
                let formatted = f.truncatingRemainder(dividingBy: 1) == 0
                    ? String(format: "f/%.0f", f)
                    : String(format: "f/%.1f", f)
                parts.append(formatted)
            }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        return ByteCountFormatter.string(fromByteCount: Int64(photo.fileSize), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    if let preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(Color.komaSurface)
                            .overlay {
                                Image(systemName: photo.kind == .movie ? "video.fill" : "photo")
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .aspectRatio(4 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.komaHairline, lineWidth: 0.75)
                )

                if let sim = photo.filmSimulationLabel {
                    let sw = FilmEmulsionStyle.swatch(forLabel: sim)
                    HStack(spacing: 4) {
                        Circle().fill(sw.color).frame(width: 5.5, height: 5.5)
                        Text(sw.code)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(7)
                } else if photo.kind == .raw {
                    Text("RAF")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3.5)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .padding(7)
                }
            }

            HStack(spacing: 4) {
                Text(stemName)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(exifCaption)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .task(id: photo.id) {
            guard preview == nil else { return }
            let url = photo.thumbnailURL ?? photo.url
            let kind = photo.kind
            preview = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                if kind == .raw, let range = ExifReader.rafEmbeddedJPEG(data) {
                    return UIImage(data: data.subdata(in: range))
                }
                return UIImage(data: data)
            }.value
        }
    }
}

// MARK: - Remote Camera Thumbnail Cell

private struct RemoteThumbCell: View {
    let item: ImportItem
    let thumbData: Data?
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GeometryReader { geo in
                if let thumbData, let image = UIImage(data: thumbData) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color.komaSubtleFill)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: item.kind == .movie ? "video.fill" : "photo")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(item.name)
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            .padding(4)
                        }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.komaActive : Color.komaHairline, lineWidth: isSelected ? 2 : 0.75)
            )

            if item.kind == .raw || item.kind == .movie {
                Text(item.kind == .raw ? "RAF" : "MOV")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isSelected ? Color.komaActive : Color.white.opacity(0.85))
                .shadow(color: .black.opacity(0.45), radius: 2)
                .padding(6)
        }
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
                        .komaCard(cornerRadius: 20, padding: 14)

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
                                    Label(savedBanner ? String(localized: "Saved") : String(localized: "Save to Photos"), systemImage: savedBanner ? "checkmark" : "square.and.arrow.down")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 48)
                                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .foregroundStyle(Color.komaPrimaryButtonFg)
                                }
                                .buttonStyle(.plain)
                            }

                            ShareLink(item: photo.url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.komaHairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }

                        Button(role: .destructive) {
                            model.transfer.deleteImportedPhoto(photo)
                            dismiss()
                        } label: {
                            Label("Delete from Koma", systemImage: "trash")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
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
        .komaCard(cornerRadius: 20, padding: 14)
    }
}

private struct FilterChipSurfaceModifier: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content
                .background(Color.komaPrimaryButtonBg, in: Capsule())
        } else {
            content
                .komaGlassCapsule(interactive: true)
        }
    }
}
