//
//  TransferView.swift
//  Koma
//
//  Unified Fujifilm photo & video transfer workspace powered by FujiKit:
//   - Camera Wi-Fi (BLE wake over Koma's shared GATT link → NEHotspotConfiguration → ReadOnlyPTP)
//   - USB-C Card Reader (ImageCaptureCore, supports .RAF + .JPG + .MOV)
//   - External SD Card / Files Folder (FolderSource)
//   - Apple Photos Fujifilm Archive (PhotoLibrarySource)
//  Plus local day-grouped library with Film Simulation badges and full EXIF/MakerNote inspector.
//

import FujiKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TransferView: View {
    @EnvironmentObject private var model: AppModel

    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""
    @State private var showingFolderPicker = false
    @State private var revealWifiPassword = false
    @State private var inspectedPhoto: ImportedPhoto?

    private var transfer: PhotoTransferService { model.transfer }
    private var bleReady: Bool { model.camera.state == .ready }

    var body: some View {
        NavigationStack {
            ZStack {
                KomaBackground()

                ScrollView {
                    VStack(spacing: 18) {
                        routePicker
                        routeControlCard

                        if let prompt = transfer.cameraPrompt {
                            promptBanner(prompt)
                        }

                        if let err = transfer.lastError {
                            errorBanner(err)
                        }

                        if transfer.isImporting || transfer.statusMessage != nil {
                            statusProgressCard
                        }

                        if transfer.wifiPhase.isConnected && !transfer.remoteItems.isEmpty {
                            remoteGallerySection
                        }

                        importedLibrarySection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("Transfer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if transfer.wifiPhase.isConnected || transfer.wifiPhase.isBusy {
                        Button("Disconnect", role: .destructive) {
                            transfer.disconnectCamera()
                        }
                        .font(.subheadline.weight(.semibold))
                    } else {
                        Button {
                            transfer.reloadLibrary()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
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
            .sheet(isPresented: $showingManualWifiSheet) {
                manualWifiSheet
            }
            .sheet(item: $inspectedPhoto) { photo in
                ImportedPhotoDetailSheet(photo: photo)
            }
        }
    }

    // MARK: - Route Picker

    private var routePicker: some View {
        Picker("Import Route", selection: Binding(
            get: { transfer.selectedRoute },
            set: { transfer.selectedRoute = $0 }
        )) {
            ForEach(TransferRouteOption.allCases) { route in
                Text(route.rawValue).tag(route)
            }
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Route Control Card

    @ViewBuilder
    private var routeControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: transfer.selectedRoute.symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(transfer.selectedRoute.rawValue)
                        .font(.headline)
                    Text(transfer.selectedRoute.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if case .connected(_, _, let battery) = transfer.wifiPhase, let battery {
                    Label("\(battery)", systemImage: "battery.75")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            switch transfer.selectedRoute {
            case .wifi:
                wifiControls
            case .usb:
                usbControls
            case .folder:
                folderControls
            case .photos:
                photosControls
            }

            Divider().overlay(Color.komaHairline)

            sharedFilterControls
        }
        .komaCard(cornerRadius: 20, padding: 16)
    }

    private var wifiControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(bleReady ? Color.komaActive : Color.komaWaiting)
                    .frame(width: 7, height: 7)
                Text(bleReady
                     ? "Shared Koma BLE link ready — will wake camera Wi-Fi without disconnecting GPS"
                     : "Camera BLE not ready — wake camera Wi-Fi manually or connect Bluetooth first")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let creds = transfer.wifiCredentials {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AP: \(creds.ssid)")
                            .font(.caption.weight(.semibold).monospaced())
                        if !creds.password.isEmpty {
                            Text(revealWifiPassword ? creds.password : String(repeating: "•", count: min(creds.password.count, 12)))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Open network")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !creds.password.isEmpty {
                        Button(revealWifiPassword ? "Hide" : "Show") {
                            revealWifiPassword.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        Button {
                            UIPasteboard.general.string = creds.password
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                        }
                    }
                }
                .padding(10)
                .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }

            HStack(spacing: 10) {
                Button {
                    model.startWifiTransfer(skipBLEWake: false)
                } label: {
                    HStack(spacing: 6) {
                        if transfer.wifiPhase.isBusy {
                            ProgressView().tint(Color.komaPrimaryButtonFg)
                        } else {
                            Image(systemName: "wifi")
                        }
                        Text(transfer.wifiPhase.isConnected ? "Refresh Gallery" : "Wake & Connect")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!bleReady || transfer.wifiPhase.isBusy)

                Button {
                    showingManualWifiSheet = true
                } label: {
                    Text("Manual")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Picker("Wi-Fi Size", selection: Binding(
                get: { transfer.photoSize },
                set: { transfer.updatePhotoSize($0) }
            )) {
                Text("Original JPEG").tag(PhotoSize.original)
                Text("Resized (Fast)").tag(PhotoSize.resized)
            }
            .pickerStyle(.segmented)
        }
    }

    private var usbControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect your camera via USB-C and set CONNECTION MODE → USB CARD READER to browse and download full .RAF RAWs and JPEGs.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                transfer.connectUSB()
            } label: {
                HStack(spacing: 6) {
                    if transfer.wifiPhase.isBusy {
                        ProgressView().tint(Color.komaPrimaryButtonFg)
                    } else {
                        Image(systemName: "cable.connector")
                    }
                    Text(transfer.wifiPhase.isConnected ? "Reload USB-C Card" : "Connect USB-C Camera")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(transfer.wifiPhase.isBusy)
        }
    }

    private var folderControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick an SD card (via USB-C card reader) or any folder in Files to import RAW + JPEG with automatic deduplication and EXIF film-simulation tagging.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                showingFolderPicker = true
            } label: {
                Label("Choose SD Card / Folder", systemImage: "folder.badge.plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(transfer.isImporting)
        }
    }

    private var photosControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            let modelHint = model.camera.reportedModel ?? model.camera.pairedCamera?.name ?? "X100VI"
            Text("Scans your Apple Photos library for Fujifilm originals (\(CameraAssetCatalog.modelTitle(forCameraNamed: modelHint))) and archives them into Koma with manifest tracking.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                transfer.importFromPhotosLibrary(cameraModel: modelHint)
            } label: {
                Label("Scan Apple Photos", systemImage: "photo.on.rectangle.angled")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(transfer.isImporting)
        }
    }

    private var sharedFilterControls: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Fetch Limit")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Last 10") { transfer.lastCountLimit = 10 }
                    Button("Last 30") { transfer.lastCountLimit = 30 }
                    Button("Last 100") { transfer.lastCountLimit = 100 }
                    Button("All Photos") { transfer.lastCountLimit = nil }
                } label: {
                    HStack(spacing: 4) {
                        Text(transfer.lastCountLimit.map { "Last \($0)" } ?? "All")
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.komaSubtleFill, in: Capsule())
                }
            }

            HStack(spacing: 12) {
                Toggle("Movies", isOn: Binding(
                    get: { transfer.includeMovies },
                    set: { transfer.includeMovies = $0 }
                ))
                    .font(.caption.weight(.medium))
                    .tint(.green)

                if transfer.selectedRoute != .wifi {
                    Toggle("RAW (.RAF)", isOn: Binding(
                        get: { transfer.includeRAW },
                        set: { transfer.includeRAW = $0 }
                    ))
                        .font(.caption.weight(.medium))
                        .tint(.green)
                }
            }
        }
    }

    // MARK: - Banners & Progress

    private func promptBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.viewfinder")
                .foregroundStyle(Color.komaWaiting)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(14)
        .background(Color.komaWaiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.komaWaiting.opacity(0.35), lineWidth: 1)
        )
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.komaAlert)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(14)
        .background(Color.komaAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.komaAlert.opacity(0.3), lineWidth: 1)
        )
    }

    private var statusProgressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if transfer.isImporting {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(transfer.currentFileLabel ?? transfer.statusMessage ?? "")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                if transfer.isImporting {
                    Button("Cancel") {
                        transfer.cancelActiveOperation()
                    }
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

    // MARK: - Live Remote Camera Gallery Grid

    private var remoteGallerySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("On Camera (\(transfer.remoteItems.count))")
                    .font(.headline)
                Spacer()
                Button(transfer.selectedItemIDs.count == transfer.remoteItems.count ? "Clear" : "Select All") {
                    if transfer.selectedItemIDs.count == transfer.remoteItems.count {
                        transfer.clearSelection()
                    } else {
                        transfer.selectAllRemote()
                    }
                }
                .font(.caption.weight(.semibold))
            }

            HStack(spacing: 10) {
                Button {
                    transfer.downloadSelected()
                } label: {
                    Label("Import Selected (\(transfer.selectedItemIDs.count))", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                }
                .buttonStyle(.plain)
                .disabled(transfer.selectedItemIDs.isEmpty || transfer.isImporting)

                Button {
                    transfer.downloadAllRemote()
                } label: {
                    Text("Import All")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.komaHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(transfer.isImporting)
            }

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(transfer.remoteItems) { item in
                    RemoteThumbCell(
                        item: item,
                        thumbData: transfer.thumbnails[item.id],
                        isSelected: transfer.selectedItemIDs.contains(item.id)
                    )
                    .onAppear {
                        transfer.loadThumbnailIfNeeded(for: item)
                    }
                    .onTapGesture {
                        transfer.toggleSelection(item)
                    }
                }
            }
        }
    }

    // MARK: - Local Imported Library

    private var importedLibrarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Koma Library")
                    .font(.headline)
                Spacer()
                let total = transfer.importedDays.reduce(0) { $0 + $1.photos.count }
                Text("\(total) files")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if transfer.importedDays.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.stack")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No transferred photos yet")
                        .font(.subheadline.weight(.semibold))
                    Text("Connect via camera Wi-Fi, USB-C, or pick an SD card folder above. Imported photos appear here with decoded Fujifilm film simulations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .komaCard(cornerRadius: 20, padding: 18)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
                ForEach(transfer.importedDays) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(group.day)
                                .font(.caption.weight(.bold).monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(group.photos.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }

                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(group.photos) { photo in
                                ImportedPhotoCell(photo: photo)
                                    .onTapGesture {
                                        inspectedPhoto = photo
                                    }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Manual Wi-Fi Sheet

    private var manualWifiSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Camera Wi-Fi SSID (optional if already joined)", text: $manualSSID)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("WPA2 Password (leave blank for open AP)", text: $manualPassword)
                } header: {
                    Text("Direct Wi-Fi Connect")
                } footer: {
                    Text("Leave SSID blank if your iPhone is already connected to the camera's Wi-Fi network in iOS Settings.")
                }

                Section {
                    Button("Connect to Camera Gallery") {
                        showingManualWifiSheet = false
                        model.startWifiTransfer(
                            skipBLEWake: true,
                            manualSSID: manualSSID.isEmpty ? nil : manualSSID,
                            manualPassword: manualPassword
                        )
                    }
                    .font(.headline)
                }
            }
            .navigationTitle("Manual Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingManualWifiSheet = false }
                }
            }
        }
    }
}

// MARK: - Thumbnail Cells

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
                        .fill(Color.komaSurface)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: item.kind == .movie ? "video.fill" : "photo")
                                    .foregroundStyle(.secondary)
                                Text(item.name)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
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

            // Kind badge
            if item.kind == .raw || item.kind == .movie {
                Text(item.kind == .raw ? "RAW" : "MOV")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSelected ? Color.komaActive : Color.white.opacity(0.85))
                .shadow(color: .black.opacity(0.45), radius: 2)
                .padding(6)
        }
    }
}

private struct ImportedPhotoCell: View {
    let photo: ImportedPhoto
    @State private var preview: UIImage?

    var body: some View {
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
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.komaHairline, lineWidth: 0.75)
            )

            if let sim = photo.filmSimulationLabel {
                Text(sim)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(4)
            } else if photo.kind == .raw {
                Text("RAF")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .padding(4)
            }
        }
        .task(id: photo.id) {
            guard preview == nil else { return }
            let url = photo.thumbnailURL ?? photo.url
            let kind = photo.kind
            let img = await Task.detached(priority: .utility) { () -> UIImage? in
                if let data = try? Data(contentsOf: url) {
                    if kind == .raw, let range = ExifReader.rafEmbeddedJPEG(data) {
                        return UIImage(data: data.subdata(in: range))
                    }
                    return UIImage(data: data)
                }
                return nil
            }.value
            preview = img
        }
    }
}

// MARK: - Imported Photo EXIF & Film Simulation Inspector Sheet

private struct ImportedPhotoDetailSheet: View {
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

                        // Film simulation hero pill + filename
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if let sim = photo.filmSimulationLabel {
                                    Text(sim)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Color.komaPrimaryButtonFg)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.komaPrimaryButtonBg, in: Capsule())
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
                            if let cam = photo.cameraModel {
                                Text(cam)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .komaCard(cornerRadius: 18, padding: 14)

                        if let exif = photo.exif {
                            exifCard(exif)
                        }

                        HStack(spacing: 10) {
                            if photo.kind != .raw {
                                Button {
                                    Task {
                                        try? await model.transfer.saveToPhotosLibrary(url: photo.url, kind: photo.kind)
                                        savedBanner = true
                                    }
                                } label: {
                                    Label(savedBanner ? "Saved" : "Save to Photos", systemImage: savedBanner ? "checkmark" : "square.and.arrow.down")
                                }
                                .buttonStyle(PrimaryButtonStyle())
                            }

                            ShareLink(item: photo.url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(GlassButtonStyle(prominent: false))
                        }

                        Button(role: .destructive) {
                            model.transfer.deleteImportedPhoto(photo)
                            dismiss()
                        } label: {
                            Label("Delete from Koma Library", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Photo Telemetry")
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

    private func exifCard(_ exif: ExifInfo) -> some View {
        let rows: [(String, String)] = {
            var list: [(String, String)] = []
            if let t = exif.captured { list.append(("Captured", t.iso)) }
            if let exp = exif.exposureTime {
                let text = exp < 1 ? "1/\(Int((1 / exp).rounded()))s" : String(format: "%.1fs", exp)
                list.append(("Shutter", text))
            }
            if let f = exif.fNumber { list.append(("Aperture", String(format: "f/%.1f", f))) }
            if let iso = exif.iso { list.append(("ISO", "\(iso)")) }
            if let w = exif.pixelWidth, let h = exif.pixelHeight { list.append(("Dimensions", "\(w) × \(h)")) }

            if let fuji = exif.fuji {
                if let dr = fuji.dynamicRange { list.append(("Dynamic Range", "DR\(dr)")) }
                if let wb = fuji.whiteBalance {
                    let shift = fuji.wbShift.map { " (R\($0.red >= 0 ? "+\($0.red)" : "\($0.red)") B\($0.blue >= 0 ? "+\($0.blue)" : "\($0.blue)"))" } ?? ""
                    list.append(("White Balance", wb + shift))
                }
                if let hi = fuji.highlight { list.append(("Highlight", String(format: "%+.1f", hi))) }
                if let sh = fuji.shadow { list.append(("Shadow", String(format: "%+.1f", sh))) }
                if let g = fuji.grainStrength {
                    list.append(("Grain", g + (fuji.grainSize.map { " · \($0)" } ?? "")))
                }
                if let cc = fuji.colorChrome { list.append(("Color Chrome", cc)) }
                if let ccb = fuji.colorChromeFXBlue { list.append(("FX Blue", ccb)) }
                if let cl = fuji.clarity { list.append(("Clarity", "\(cl >= 0 ? "+\(cl)" : "\(cl)")")) }
                if let shType = fuji.shutterUsed { list.append(("Shutter Type", shType)) }
                if let af = fuji.focusModeDetail { list.append(("Focus", af)) }
            }
            return list
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Text("Fujifilm EXIF & Recipe")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack {
                    Text(row.0)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(row.1)
                        .font(.caption.weight(.semibold).monospaced())
                        .foregroundStyle(.primary)
                }
                if idx < rows.count - 1 {
                    Divider().overlay(Color.komaHairline)
                }
            }
        }
        .komaCard(cornerRadius: 18, padding: 14)
    }
}
