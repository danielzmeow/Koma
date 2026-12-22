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
    @ObservedObject var transfer: PhotoTransferService
    @State private var year: String?
    @State private var month: String?

    var body: some View {
        let frames = transfer.frames.filter { $0.primary.kind != .movie }
        let years = Set(frames.map { String($0.primary.day.prefix(4)) }.filter { Int($0) != nil }).sorted(by: >)
        let annual = year.map { y in frames.filter { $0.primary.day.hasPrefix(y) } } ?? frames
        let months = JournalBucket.groups(annual) { String($0.primary.day.prefix(7)) }.sorted { $0.id > $1.id }
        let selected = month.map { m in annual.filter { $0.primary.day.hasPrefix(m) } } ?? annual
        let days = JournalBucket.groups(selected) { $0.primary.day }.sorted { $0.id > $1.id }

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
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(months) { bucket in
                                Button {
                                    month = month == bucket.id ? nil : bucket.id
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(bucket.id).font(.caption.monospacedDigit())
                                        Text("\(bucket.count)").font(.title3.bold())
                                        Capsule().fill(month == bucket.id ? Color.komaActive : Color.secondary.opacity(0.35))
                                            .frame(width: 70, height: 4)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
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
        .safeAreaPadding(.bottom, 90)
        .navigationTitle("Photo Journal")
        .navigationBarTitleDisplayMode(.inline)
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
    let day: JournalBucket
    var body: some View {
        List {
            JournalOverview(frames: day.frames)
            JournalTimeline(frames: day.frames)
        }.safeAreaPadding(.bottom, 90).navigationTitle(day.id).navigationBarTitleDisplayMode(.inline)
    }
}

private struct JournalTimeline: View {
    let frames: [LocalFrame]
    @State private var selected: ImportedPhoto?

    var body: some View {
        Section("Timeline") {
            ForEach(frames.sorted { ($0.capture?.iso ?? $0.primary.day, $0.id) < ($1.capture?.iso ?? $1.primary.day, $1.id) }) { frame in
                Button { selected = frame.primary } label: {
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
                }.buttonStyle(.plain)
            }
        }
        .sheet(item: $selected) { ImportedPhotoDetailSheet(photo: $0) }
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
