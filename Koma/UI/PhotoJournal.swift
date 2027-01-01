import SwiftUI
import MapKit
import ImageIO
import FujiKit

private struct JournalBucket: Identifiable {
    let id: String
    let frames: [LocalFrame]
    var count: Int { frames.count }

    static func groups(_ frames: [LocalFrame], by key: (LocalFrame) -> String?) -> [Self] {
        Dictionary(grouping: frames, by: key).compactMap { key, values in
            key.map { Self(id: $0, frames: values) }
        }
        .sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
    }
}

struct PhotoJournal: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @ObservedObject var transfer: PhotoTransferService
    @State private var year: String?
    @State private var month: String?
    @State private var inspectedFrame: LocalFrame?
    @State private var isInspectorPresented = false

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        let frames = transfer.frames.filter { $0.primary.kind != .movie }
        let years = Set(frames.map { String($0.primary.day.prefix(4)) }.filter { Int($0) != nil }).sorted(by: >)
        let annual = year.map { y in frames.filter { $0.primary.day.hasPrefix(y) } } ?? frames
        let months = JournalBucket.groups(annual) { String($0.primary.day.prefix(7)) }.sorted { $0.id > $1.id }
        let selected = month.map { m in annual.filter { $0.primary.day.hasPrefix(m) } } ?? annual
        let days = JournalBucket.groups(selected) { $0.primary.day }.sorted { $0.id > $1.id }

        Group {
            if isRegularWidth {
                regularDashboard(
                    frames: frames,
                    years: years,
                    months: months,
                    selected: selected,
                    days: days
                )
            } else {
                compactList(
                    frames: frames,
                    years: years,
                    months: months,
                    selected: selected,
                    days: days
                )
            }
        }
        .navigationTitle("Photo Journal")
        .navigationBarTitleDisplayMode(.inline)
        .inspector(isPresented: Binding(
            get: { isRegularWidth && isInspectorPresented },
            set: { isInspectorPresented = $0 }
        )) {
            if let frame = inspectedFrame {
                PhotoInspectorContent(frame: frame)
                    .id(frame.id)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 400)
            } else {
                ContentUnavailableView(
                    "No Photo Selected",
                    systemImage: "photo",
                    description: Text("Select a photo from a shooting day or map pin to inspect details.")
                )
                .inspectorColumnWidth(min: 300, ideal: 340, max: 400)
            }
        }
    }

    private func compactList(
        frames: [LocalFrame],
        years: [String],
        months: [JournalBucket],
        selected: [LocalFrame],
        days: [JournalBucket]
    ) -> some View {
        List {
            if frames.isEmpty {
                ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                       description: Text("Import photos in Transfer to build your journal."))
            } else {
                Section {
                    Picker("Year in Review", selection: $year) {
                        Text("All years").tag(String?.none)
                        ForEach(years, id: \.self) { Text($0).tag(Optional($0)) }
                    }.onChange(of: year) { month = nil }
                    monthStrip(months: months)
                }
                JournalOverview(frames: selected).id(month ?? year ?? "all")
                Section("Shooting days") {
                    ForEach(days) { day in
                        NavigationLink {
                            ShootingDay(day: day)
                        } label: {
                            HStack {
                                JournalThumbnail(photo: day.frames[0].primary)
                                VStack(alignment: .leading) {
                                    Text(day.id).font(.headline)
                                    Text("\(day.count) frames").foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                    }
                }
            }
        }
        .safeAreaPadding(.bottom, isInSplitView ? 0 : 90)
    }

    @ViewBuilder
    private func regularDashboard(
        frames: [LocalFrame],
        years: [String],
        months: [JournalBucket],
        selected: [LocalFrame],
        days: [JournalBucket]
    ) -> some View {
        ZStack {
            KomaBackground()

            if frames.isEmpty {
                ContentUnavailableView(
                    "No photos yet",
                    systemImage: "photo.on.rectangle",
                    description: Text("Import photos in Transfer to build your journal.")
                )
            } else {
                let places = JournalBucket.groups(selected) { frame in
                    frame.point.map { String(format: "%.3f, %.3f", $0.latitude, $0.longitude) }
                }
                let tagged = places.reduce(0) { $0 + $1.count }

                ScrollView(showsIndicators: false) {
                    HStack(alignment: .top, spacing: 20) {
                        // Left column: Map + Period selector + Habits & Film simulations
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text("PERIOD")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .tracking(1.2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("Year in Review", selection: $year) {
                                        Text("All years").tag(String?.none)
                                        ForEach(years, id: \.self) { Text($0).tag(Optional($0)) }
                                    }
                                    .pickerStyle(.menu)
                                    .onChange(of: year) { month = nil }
                                }
                                monthStrip(months: months)
                            }
                            .komaCard(cornerRadius: 22, padding: 16)

                            JournalMapCard(places: places) { frame in
                                inspectedFrame = frame
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isInspectorPresented = true
                                }
                            }
                            .id(month ?? year ?? "all")

                            JournalHabitsCard(frames: selected)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Right column: Summary stats + Shooting days list
                        VStack(alignment: .leading, spacing: 16) {
                            KomaTelemetryWell(cells: [
                                .init(label: "FRAMES", value: "\(selected.count)"),
                                .init(label: "GPS EXIF", value: "\(tagged)"),
                                .init(label: "DAYS", value: "\(days.count)"),
                            ])
                            .komaCard(cornerRadius: 22, padding: 12)

                            VStack(alignment: .leading, spacing: 12) {
                                Text("SHOOTING DAYS")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .tracking(1.2)
                                    .foregroundStyle(.secondary)

                                LazyVStack(spacing: 10) {
                                    ForEach(days) { day in
                                        NavigationLink {
                                            ShootingDay(day: day)
                                        } label: {
                                            HStack(spacing: 12) {
                                                JournalThumbnail(photo: day.frames[0].primary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(day.id)
                                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                                        .foregroundStyle(.primary)
                                                    Text("\(day.count) frames")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            .padding(10)
                                            .frame(minHeight: 44)
                                            .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .hoverEffect(.highlight)
                                    }
                                }
                            }
                            .komaCard(cornerRadius: 22, padding: 16)
                        }
                        .frame(minWidth: 290, maxWidth: 360)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, isInSplitView ? 28 : 96)
                }
            }
        }
    }

    private func monthStrip(months: [JournalBucket]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(months) { bucket in
                    Button {
                        month = month == bucket.id ? nil : bucket.id
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bucket.id).font(.caption.monospacedDigit())
                            Text("\(bucket.count)").font(.title3.bold())
                            Capsule()
                                .fill(month == bucket.id ? Color.komaActive : Color.secondary.opacity(0.35))
                                .frame(width: 70, height: 4)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
        }
    }
}

private struct JournalMapCard: View {
    let places: [JournalBucket]
    var onSelectFrame: (LocalFrame) -> Void
    @State private var place: JournalBucket?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if places.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "map")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("No geotagged frames in this period")
                        .font(.subheadline.weight(.semibold))
                    Text("Only GPS embedded in imported files is used.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 280)
            } else {
                Map {
                    ForEach(places) { area in
                        if let point = area.frames.first?.point {
                            Annotation(area.id, coordinate: point) {
                                Button { place = area } label: {
                                    JournalThumbnail(photo: area.frames[0].primary)
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
                                        .shadow(radius: 3)
                                        .overlay(alignment: .topTrailing) {
                                            Text("\(area.count)").font(.caption2.bold()).padding(4)
                                                .background(.regularMaterial, in: Capsule()).offset(x: 6, y: -6)
                                        }
                                }
                                .buttonStyle(.plain)
                                .hoverEffect(.highlight)
                            }
                            .annotationTitles(.hidden)
                        }
                    }
                }
                .frame(minHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .sheet(item: $place) { bucket in
                    NavigationStack {
                        List {
                            JournalTimeline(frames: bucket.frames) { frame in
                                place = nil
                                onSelectFrame(frame)
                            }
                        }
                        .navigationTitle(bucket.id)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { place = nil } }
                    }
                }

                Text("Only GPS embedded in imported files is used. Nearby frames are grouped to three decimal places.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .komaCard(cornerRadius: 22, padding: 14)
    }
}

private struct JournalHabitsCard: View {
    let frames: [LocalFrame]

    var body: some View {
        let films = JournalBucket.groups(frames) { $0.film }
        let focals = JournalBucket.groups(frames) {
            ($0.primary.metadata.focalLength ?? $0.raw?.metadata.focalLength).map { String(format: "%g mm", $0) }
        }
        let apertures = JournalBucket.groups(frames) {
            ($0.primary.exif?.fNumber ?? $0.primary.metadata.aperture).map { String(format: "ƒ/%g", $0) }
        }
        let hours = JournalBucket.groups(frames) {
            $0.hour.map { String(format: "%02d:00", $0) }
        }

        VStack(alignment: .leading, spacing: 14) {
            Text("SHOOTING HABITS")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(.secondary)

            KomaTelemetryWell(cells: [
                .init(label: "FOCAL", value: focals.first?.id ?? "—"),
                .init(label: "APERTURE", value: apertures.first?.id ?? "—"),
                .init(label: "PEAK HOUR", value: hours.first?.id ?? "—"),
            ])

            Divider().overlay(Color.komaHairline)

            Text("FILM SIMULATIONS")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(.secondary)

            if films.isEmpty {
                Text("No film simulation recorded")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(films) { film in
                    let share = Double(film.count) / Double(max(frames.count, 1))
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(film.id, value: "\(film.count) · \(share.formatted(.percent))")
                            .font(.subheadline)
                        ProgressView(value: share)
                            .tint(FilmEmulsionStyle.swatch(forLabel: film.id).color)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaCard(cornerRadius: 22, padding: 16)
    }
}

private struct JournalOverview: View {
    let frames: [LocalFrame]
    @State private var place: JournalBucket?

    var body: some View {
        let places = JournalBucket.groups(frames) { frame in
            frame.point.map { String(format: "%.3f, %.3f", $0.latitude, $0.longitude) }
        }
        let tagged = places.reduce(0) { $0 + $1.count }
        Section {
            LabeledContent("Frames", value: "\(frames.count)")
            LabeledContent("GPS in EXIF", value: "\(tagged) / \(frames.count)")
            if !places.isEmpty {
                Map {
                    ForEach(places) { area in
                        if let point = area.frames.first?.point {
                            Annotation(area.id, coordinate: point) {
                                Button { place = area } label: {
                                    JournalThumbnail(photo: area.frames[0].primary)
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
                                        .shadow(radius: 3)
                                        .overlay(alignment: .topTrailing) {
                                            Text("\(area.count)").font(.caption2.bold()).padding(4)
                                                .background(.regularMaterial, in: Capsule()).offset(x: 6, y: -6)
                                        }
                                }.buttonStyle(.plain)
                            }.annotationTitles(.hidden)
                        }
                    }
                }
                .frame(height: 224)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .sheet(item: $place) { bucket in
                    NavigationStack {
                        List { JournalTimeline(frames: bucket.frames) }
                            .navigationTitle(bucket.id)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { Button("Done") { place = nil } }
                    }
                }
            }
        } footer: {
            Text("Only GPS embedded in imported files is used. Nearby frames are grouped to three decimal places.")
        }
        Section("Shooting habits") {
            ranking("Focal length", groups: JournalBucket.groups(frames) {
                ($0.primary.metadata.focalLength ?? $0.raw?.metadata.focalLength).map { String(format: "%g mm", $0) }
            })
            ranking("Aperture", groups: JournalBucket.groups(frames) {
                ($0.primary.exif?.fNumber ?? $0.primary.metadata.aperture).map { String(format: "ƒ/%g", $0) }
            })
            ranking("Time of day", groups: JournalBucket.groups(frames) {
                $0.hour.map { String(format: "%02d:00", $0) }
            })
        }
        Section("Film simulations") {
            let films = JournalBucket.groups(frames) { $0.film }
            if films.isEmpty { Text("No film simulation recorded").foregroundStyle(.secondary) }
            ForEach(films) { film in
                let share = Double(film.count) / Double(max(frames.count, 1))
                VStack(alignment: .leading) {
                    LabeledContent(film.id, value: "\(film.count) · \(share.formatted(.percent))")
                    ProgressView(value: share).tint(FilmEmulsionStyle.swatch(forLabel: film.id).color)
                }
            }
        }
    }

    private func ranking(_ title: LocalizedStringKey, groups: [JournalBucket]) -> some View {
        DisclosureGroup {
            ForEach(groups) { row in LabeledContent(row.id, value: "\(row.count)") }
        } label: {
            LabeledContent(title, value: groups.first?.id ?? "—")
        }.disabled(groups.isEmpty)
    }
}

private struct ShootingDay: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    let day: JournalBucket
    @State private var inspectedFrame: LocalFrame?
    @State private var isInspectorPresented = false

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        List {
            JournalOverview(frames: day.frames)
            JournalTimeline(frames: day.frames, onSelectFrame: isRegularWidth ? { frame in
                inspectedFrame = frame
                withAnimation(.easeInOut(duration: 0.2)) {
                    isInspectorPresented = true
                }
            } : nil)
        }
        .safeAreaPadding(.bottom, isInSplitView ? 0 : 90)
        .navigationTitle(day.id)
        .navigationBarTitleDisplayMode(.inline)
        .inspector(isPresented: Binding(
            get: { isRegularWidth && isInspectorPresented },
            set: { isInspectorPresented = $0 }
        )) {
            if let frame = inspectedFrame {
                PhotoInspectorContent(frame: frame)
                    .id(frame.id)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 400)
            } else {
                ContentUnavailableView("No Photo Selected", systemImage: "photo")
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 400)
            }
        }
    }
}

private struct JournalTimeline: View {
    let frames: [LocalFrame]
    var onSelectFrame: ((LocalFrame) -> Void)? = nil
    @State private var selected: ImportedPhoto?

    private var sortedFrames: [LocalFrame] {
        frames.sorted { ($0.capture?.iso ?? $0.primary.day, $0.id) < ($1.capture?.iso ?? $1.primary.day, $1.id) }
    }

    var body: some View {
        let ordered = sortedFrames
        Section("Timeline") {
            ForEach(ordered) { frame in
                Button {
                    if let onSelectFrame {
                        onSelectFrame(frame)
                    } else {
                        selected = frame.primary
                    }
                } label: {
                    HStack {
                        JournalThumbnail(photo: frame.primary)
                        VStack(alignment: .leading) {
                            Text(frame.primary.fileName).font(.subheadline.bold())
                            Text(frame.film ?? frame.primary.day).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if frame.point != nil { Image(systemName: "location.fill").font(.caption2).foregroundStyle(Color.komaActive) }
                        if let time = frame.capture {
                            Text(String(format: "%02d:%02d", time.hour, time.minute)).font(.caption.monospacedDigit())
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
        }
        .sheet(item: $selected) { photo in
            ImportedPhotoDetailSheet(
                photos: ordered.map(\.primary),
                initialPhoto: photo
            )
        }
    }
}

private struct JournalThumbnail: View {
    let photo: ImportedPhoto
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: photo.id) {
            let url = photo.thumbnailURL ?? photo.url
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                ] as CFDictionary)
            }.value
            if !Task.isCancelled { image = result }
        }
    }
}
