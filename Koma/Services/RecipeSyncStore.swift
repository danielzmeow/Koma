//
//  RecipeSyncStore.swift
//  Koma
//
//  Local source-of-truth store for cross-device recipe sync.
//  Tracks stable UUIDs, per-field modification timestamps (recipe vs. note),
//  deterministic starter & legacy migration IDs, cover image files, and
//  CloudKit system fields for optimistic-concurrency conflict resolution.
//

import CryptoKit
import Foundation
import FujiKit

nonisolated enum RecipeCloudAccountProblem: Equatable, Sendable {
    case noAccount
    case restricted
    case temporarilyUnavailable
    case notConfigured
    case couldNotDetermine
}

nonisolated enum RecipeSyncStatus: Equatable, Sendable {
    case disabled
    case idle
    case syncing
    case synced(Date)
    case accountUnavailable(RecipeCloudAccountProblem)
    case error(String)

    var isSyncing: Bool {
        if case .syncing = self { return true }
        return false
    }

    var isWarning: Bool {
        switch self {
        case .accountUnavailable, .error:
            return true
        case .disabled, .idle, .syncing, .synced:
            return false
        }
    }

    var shortStatusText: String {
        switch self {
        case .disabled:
            return String(localized: "Off")
        case .idle:
            return String(localized: "iCloud")
        case .syncing:
            return String(localized: "Syncing…")
        case .synced:
            return String(localized: "Synced")
        case .accountUnavailable(.noAccount):
            return String(localized: "Sign in to iCloud")
        case .accountUnavailable:
            return String(localized: "iCloud Unavailable")
        case .error(let message):
            return message
        }
    }

    var symbolName: String {
        switch self {
        case .disabled:
            return "icloud.slash"
        case .idle:
            return "icloud"
        case .syncing:
            return "arrow.clockwise.icloud"
        case .synced:
            return "checkmark.icloud"
        case .accountUnavailable, .error:
            return "exclamationmark.icloud"
        }
    }
}

nonisolated struct SyncedRecipeEntry: Identifiable, Equatable, Sendable {
    var id: UUID
    var recipe: Recipe
    var note: RecipeNote
    var sortOrder: Double
    var createdAt: Date
    var recipeModifiedAt: Date
    var noteModifiedAt: Date
    var isUntouchedStarter: Bool
    /// Archived CKRecord system fields (`CKRecord.encodeSystemFields(with:)`).
    var systemFields: Data?

    var latestModifiedAt: Date {
        max(recipeModifiedAt, noteModifiedAt)
    }
}

nonisolated struct RecipeSyncMutation: Equatable, Sendable {
    var savedIDs: [UUID] = []
    var deletedIDs: [UUID] = []

    var isEmpty: Bool {
        savedIDs.isEmpty && deletedIDs.isEmpty
    }
}

/// Persisted JSON envelope for `.recipe-sync-store.json`.
/// Cover JPEG bytes live in `.recipe-covers/<uuid>.jpg` so metadata stays small and fast.
private nonisolated struct PersistedSyncStore: Codable {
    static let currentVersion = 1

    struct PersistedEntry: Codable {
        var id: UUID
        var recipe: Recipe
        var favorite: Bool
        var category: String
        var hasCover: Bool
        var sortOrder: Double
        var createdAt: Date
        var recipeModifiedAt: Date
        var noteModifiedAt: Date
        var isUntouchedStarter: Bool
        var systemFields: Data?
    }

    var version: Int = currentVersion
    var hasSyncedWithCloud: Bool = false
    var pendingUploadIDs: [UUID] = []
    var pendingDeleteIDs: [UUID] = []
    var entries: [PersistedEntry] = []
}

@MainActor
final class RecipeSyncStore {
    let directory: URL
    private let starterRecipes: [Recipe]
    private(set) var entries: [SyncedRecipeEntry] = []
    private(set) var hasSyncedWithCloud = false
    private(set) var pendingUploadIDs: Set<UUID> = []
    private(set) var pendingDeleteIDs: Set<UUID> = []

    var syncStoreURL: URL {
        directory.appendingPathComponent(".recipe-sync-store.json")
    }

    var engineStateURL: URL {
        directory.appendingPathComponent(".recipe-sync-engine-state.bin")
    }

    var coversDirectoryURL: URL {
        directory.appendingPathComponent(".recipe-covers", isDirectory: true)
    }

    var legacyRecipesURL: URL {
        directory.appendingPathComponent("recipes.json")
    }

    var legacyNotesURL: URL {
        directory.appendingPathComponent(".recipe-notes.json")
    }

    var recipes: [Recipe] {
        entries.map(\.recipe)
    }

    var notes: [Recipe: RecipeNote] {
        var result: [Recipe: RecipeNote] = [:]
        for entry in entries {
            if entry.note.favorite || !entry.note.category.isEmpty || entry.note.cover != nil {
                if result[entry.recipe] == nil {
                    result[entry.recipe] = entry.note
                }
            }
        }
        return result
    }

    init(directory: URL, starterRecipes: [Recipe]) {
        self.directory = directory
        self.starterRecipes = starterRecipes
        loadOrMigrate()
    }

    // MARK: - Lookup & Cover Files

    func entry(id: UUID) -> SyncedRecipeEntry? {
        entries.first { $0.id == id }
    }

    func coverFileURL(for id: UUID) -> URL {
        coversDirectoryURL.appendingPathComponent("\(id.uuidString).jpg")
    }

    /// Ensures the cover file on disk matches `entry.note.cover` and returns its URL if present.
    func ensureCoverFile(for id: UUID) -> URL? {
        guard let entry = entry(id: id), let data = entry.note.cover, !data.isEmpty else {
            return nil
        }
        let url = coverFileURL(for: id)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: coversDirectoryURL, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    func allSyncableIDs() -> [UUID] {
        entries.filter { !$0.isUntouchedStarter }.map(\.id)
    }

    // MARK: - Local Mutations

    @discardableResult
    func add(_ recipe: Recipe, now: Date = .now) -> RecipeSyncMutation {
        var mutation = promoteUntouchedStartersIfNeeded()
        let nextOrder = (entries.map(\.sortOrder).min() ?? 1.0) - 1.0
        let entry = SyncedRecipeEntry(
            id: UUID(),
            recipe: recipe,
            note: RecipeNote(),
            sortOrder: nextOrder,
            createdAt: now,
            recipeModifiedAt: now,
            noteModifiedAt: .distantPast,
            isUntouchedStarter: false,
            systemFields: nil
        )
        entries.insert(entry, at: 0)
        sortEntries()
        markPendingSave(entry.id, into: &mutation)
        persist()
        return mutation
    }

    @discardableResult
    func update(_ old: Recipe, with updated: Recipe, now: Date = .now) -> RecipeSyncMutation {
        guard let idx = entries.firstIndex(where: { $0.recipe == old }) else {
            return RecipeSyncMutation()
        }
        var mutation = promoteUntouchedStartersIfNeeded()
        entries[idx].recipe = updated
        entries[idx].recipeModifiedAt = now
        entries[idx].isUntouchedStarter = false
        let id = entries[idx].id
        markPendingSave(id, into: &mutation)
        persist()
        return mutation
    }

    @discardableResult
    func delete(_ recipe: Recipe) -> RecipeSyncMutation {
        let matchingIndices = entries.indices.filter { entries[$0].recipe == recipe }
        guard !matchingIndices.isEmpty else { return RecipeSyncMutation() }
        return delete(at: IndexSet(matchingIndices))
    }

    @discardableResult
    func delete(at offsets: IndexSet) -> RecipeSyncMutation {
        guard !offsets.isEmpty else { return RecipeSyncMutation() }
        var mutation = RecipeSyncMutation()
        var removedIDs: [UUID] = []

        for index in offsets.sorted(by: >) where entries.indices.contains(index) {
            let removed = entries.remove(at: index)
            removedIDs.append(removed.id)
            removeCoverFile(for: removed.id)
        }

        // Promote remaining untouched starters so another fresh device sees the user's deletion
        // rather than keeping the deleted starter recipe.
        let promoted = promoteUntouchedStartersIfNeeded()
        mutation.savedIDs.append(contentsOf: promoted.savedIDs)

        for id in removedIDs {
            pendingUploadIDs.remove(id)
            pendingDeleteIDs.insert(id)
            mutation.deletedIDs.append(id)
        }

        persist()
        return mutation
    }

    @discardableResult
    func duplicate(_ recipe: Recipe, now: Date = .now) -> RecipeSyncMutation {
        var mutation = promoteUntouchedStartersIfNeeded()
        let copy = Recipe(
            name: "\(recipe.name) Copy",
            filmSim: recipe.filmSim,
            grain: recipe.grain,
            colorChrome: recipe.colorChrome,
            colorChromeFxBlue: recipe.colorChromeFxBlue,
            whiteBalance: recipe.whiteBalance,
            kelvin: recipe.kelvin,
            wbShiftR: recipe.wbShiftR,
            wbShiftB: recipe.wbShiftB,
            dynamicRange: recipe.dynamicRange,
            highlight: recipe.highlight,
            shadow: recipe.shadow,
            color: recipe.color,
            sharpness: recipe.sharpness,
            noiseReduction: recipe.noiseReduction,
            clarity: recipe.clarity,
            why: recipe.why
        )

        let order: Double
        if let idx = entries.firstIndex(where: { $0.recipe == recipe }) {
            if idx + 1 < entries.count {
                order = (entries[idx].sortOrder + entries[idx + 1].sortOrder) / 2.0
            } else {
                order = entries[idx].sortOrder + 1.0
            }
        } else {
            order = (entries.map(\.sortOrder).min() ?? 1.0) - 1.0
        }

        let entry = SyncedRecipeEntry(
            id: UUID(),
            recipe: copy,
            note: RecipeNote(),
            sortOrder: order,
            createdAt: now,
            recipeModifiedAt: now,
            noteModifiedAt: .distantPast,
            isUntouchedStarter: false,
            systemFields: nil
        )
        entries.append(entry)
        sortEntries()
        markPendingSave(entry.id, into: &mutation)
        persist()
        return mutation
    }

    @discardableResult
    func saveNote(_ note: RecipeNote, for recipe: Recipe, now: Date = .now) -> RecipeSyncMutation {
        guard let idx = entries.firstIndex(where: { $0.recipe == recipe }) else {
            return RecipeSyncMutation()
        }
        var mutation = promoteUntouchedStartersIfNeeded()
        entries[idx].note = note
        entries[idx].noteModifiedAt = now
        entries[idx].isUntouchedStarter = false
        let id = entries[idx].id
        writeOrRemoveCoverFile(note.cover, for: id)
        markPendingSave(id, into: &mutation)
        persist()
        return mutation
    }

    @discardableResult
    func importRecipes(_ list: [Recipe], now: Date = .now) -> RecipeSyncMutation {
        guard !list.isEmpty else { return RecipeSyncMutation() }
        var mutation = promoteUntouchedStartersIfNeeded()
        let baseOrder = (entries.map(\.sortOrder).min() ?? 1.0) - Double(list.count)

        for (offset, recipe) in list.enumerated() {
            let entry = SyncedRecipeEntry(
                id: UUID(),
                recipe: recipe,
                note: RecipeNote(),
                sortOrder: baseOrder + Double(offset),
                createdAt: now,
                recipeModifiedAt: now,
                noteModifiedAt: .distantPast,
                isUntouchedStarter: false,
                systemFields: nil
            )
            entries.append(entry)
            markPendingSave(entry.id, into: &mutation)
        }

        sortEntries()
        persist()
        return mutation
    }

    // MARK: - Remote Merge & Conflict Resolution

    /// Applies fetched remote records and remote deletions.
    /// Returns any local record IDs that must be pushed back to CloudKit because local
    /// had a newer recipe or note modification than the incoming server record.
    @discardableResult
    func applyRemoteChanges(
        fetched: [SyncedRecipeEntry],
        deletedIDs: [UUID]
    ) -> RecipeSyncMutation {
        var pushBack = RecipeSyncMutation()
        let fetchedIDs = Set(fetched.map(\.id))

        // On the very first cloud fetch for a fresh install that still has untouched starter
        // recipes, drop any untouched starter absent from the populated cloud library so
        // previously deleted starters are not resurrected.
        if !hasSyncedWithCloud, !fetched.isEmpty {
            let staleStarters = entries.filter { $0.isUntouchedStarter && !fetchedIDs.contains($0.id) }
            for stale in staleStarters {
                removeCoverFile(for: stale.id)
                pendingUploadIDs.remove(stale.id)
            }
            entries.removeAll { $0.isUntouchedStarter && !fetchedIDs.contains($0.id) }
        }

        if !fetched.isEmpty || !deletedIDs.isEmpty {
            hasSyncedWithCloud = true
        }

        for remote in fetched {
            pendingDeleteIDs.remove(remote.id)
            if let idx = entries.firstIndex(where: { $0.id == remote.id }) {
                let (merged, needsUpload) = Self.merge(local: entries[idx], remote: remote)
                entries[idx] = merged
                writeOrRemoveCoverFile(merged.note.cover, for: merged.id)
                if needsUpload {
                    markPendingSave(merged.id, into: &pushBack)
                } else {
                    pendingUploadIDs.remove(merged.id)
                }
            } else {
                var inserted = remote
                inserted.isUntouchedStarter = false
                entries.append(inserted)
                writeOrRemoveCoverFile(inserted.note.cover, for: inserted.id)
                pendingUploadIDs.remove(inserted.id)
            }
        }

        for deletedID in deletedIDs {
            entries.removeAll { $0.id == deletedID }
            removeCoverFile(for: deletedID)
            pendingUploadIDs.remove(deletedID)
            pendingDeleteIDs.remove(deletedID)
        }

        sortEntries()
        persist()
        return pushBack
    }

    /// Resolves a CloudKit `.serverRecordChanged` conflict by merging local and server state
    /// field-by-field (`recipeModifiedAt` vs `noteModifiedAt`) and adopting the server's change tag.
    @discardableResult
    func resolveServerConflict(id: UUID, serverEntry: SyncedRecipeEntry) -> RecipeSyncMutation {
        var mutation = RecipeSyncMutation()
        guard let idx = entries.firstIndex(where: { $0.id == id }) else {
            var inserted = serverEntry
            inserted.isUntouchedStarter = false
            entries.append(inserted)
            writeOrRemoveCoverFile(inserted.note.cover, for: inserted.id)
            sortEntries()
            persist()
            return mutation
        }

        let (merged, needsUpload) = Self.merge(local: entries[idx], remote: serverEntry)
        entries[idx] = merged
        writeOrRemoveCoverFile(merged.note.cover, for: merged.id)
        if needsUpload {
            markPendingSave(id, into: &mutation)
        } else {
            pendingUploadIDs.remove(id)
        }
        sortEntries()
        persist()
        return mutation
    }

    func didSaveToCloud(id: UUID, systemFields: Data) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].systemFields = systemFields
            entries[idx].isUntouchedStarter = false
        }
        pendingUploadIDs.remove(id)
        hasSyncedWithCloud = true
        persist()
    }

    func didDeleteFromCloud(id: UUID) {
        pendingDeleteIDs.remove(id)
        hasSyncedWithCloud = true
        persist()
    }

    func clearSystemFields(for id: UUID) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].systemFields = nil
        }
        persist()
    }

    /// Clears CloudKit change tags and sync tokens (e.g. on iCloud sign-out, account switch, or zone purge)
    /// while preserving all local recipes safely on device.
    @discardableResult
    func clearAllCloudMetadata(requeueLocalEntries: Bool) -> [UUID] {
        for idx in entries.indices {
            entries[idx].systemFields = nil
        }
        hasSyncedWithCloud = false
        pendingDeleteIDs.removeAll()
        pendingUploadIDs.removeAll()

        var queued: [UUID] = []
        if requeueLocalEntries {
            for entry in entries where !entry.isUntouchedStarter {
                pendingUploadIDs.insert(entry.id)
                queued.append(entry.id)
            }
        }
        persist()
        return queued
    }

    // MARK: - Merge Policy

    nonisolated static func merge(
        local: SyncedRecipeEntry,
        remote: SyncedRecipeEntry
    ) -> (merged: SyncedRecipeEntry, needsUpload: Bool) {
        let useLocalRecipe = !local.isUntouchedStarter && local.recipeModifiedAt > remote.recipeModifiedAt
        let useLocalNote = !local.isUntouchedStarter && local.noteModifiedAt > remote.noteModifiedAt

        let chosenRecipe = useLocalRecipe ? local.recipe : remote.recipe
        let chosenRecipeDate = useLocalRecipe ? local.recipeModifiedAt : remote.recipeModifiedAt

        let chosenNote = useLocalNote ? local.note : remote.note
        let chosenNoteDate = useLocalNote ? local.noteModifiedAt : remote.noteModifiedAt

        let useLocalOrder = !local.isUntouchedStarter && local.latestModifiedAt > remote.latestModifiedAt
        let chosenOrder = useLocalOrder ? local.sortOrder : remote.sortOrder

        let merged = SyncedRecipeEntry(
            id: remote.id,
            recipe: chosenRecipe,
            note: chosenNote,
            sortOrder: chosenOrder,
            createdAt: min(local.createdAt, remote.createdAt),
            recipeModifiedAt: chosenRecipeDate,
            noteModifiedAt: chosenNoteDate,
            isUntouchedStarter: false,
            systemFields: remote.systemFields
        )

        let differsFromRemote =
            merged.recipe != remote.recipe ||
            merged.note != remote.note ||
            merged.sortOrder != remote.sortOrder

        return (merged, differsFromRemote)
    }

    // MARK: - Deterministic Identity & Hashing

    /// Generates a stable RFC 4122 v5-shaped UUID from canonical recipe JSON so starter
    /// recipes and identical legacy recipes deduplicate automatically across devices.
    nonisolated static func deterministicUUID(for recipe: Recipe, occurrence: Int = 0) -> UUID {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payload = Data("koma.recipe.v1:".utf8)
        if let json = try? encoder.encode(recipe) {
            payload.append(json)
        } else {
            payload.append(Data(recipe.name.utf8))
        }
        if occurrence > 0 {
            payload.append(Data("#\(occurrence)".utf8))
        }
        var bytes = Array(SHA256.hash(data: payload).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    nonisolated static func sha256Hex(_ data: Data?) -> String {
        guard let data, !data.isEmpty else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Loading & Legacy Migration

    private func loadOrMigrate() {
        let fm = FileManager.default

        if let data = try? Data(contentsOf: syncStoreURL),
           let stored = try? JSONDecoder().decode(PersistedSyncStore.self, from: data) {
            hasSyncedWithCloud = stored.hasSyncedWithCloud
            pendingUploadIDs = Set(stored.pendingUploadIDs)
            pendingDeleteIDs = Set(stored.pendingDeleteIDs)
            entries = stored.entries.map { item in
                let cover = item.hasCover ? (try? Data(contentsOf: coverFileURL(for: item.id))) : nil
                return SyncedRecipeEntry(
                    id: item.id,
                    recipe: item.recipe,
                    note: RecipeNote(favorite: item.favorite, category: item.category, cover: cover),
                    sortOrder: item.sortOrder,
                    createdAt: item.createdAt,
                    recipeModifiedAt: item.recipeModifiedAt,
                    noteModifiedAt: item.noteModifiedAt,
                    isUntouchedStarter: item.isUntouchedStarter,
                    systemFields: item.systemFields
                )
            }
            sortEntries()
            return
        }

        // Legacy migration: existing `recipes.json` and/or `.recipe-notes.json` on disk.
        let legacyRecipes: [Recipe]? = {
            guard fm.fileExists(atPath: legacyRecipesURL.path),
                  let data = try? Data(contentsOf: legacyRecipesURL),
                  let decoded = try? JSONDecoder().decode([Recipe].self, from: data),
                  !decoded.isEmpty else { return nil }
            return decoded
        }()

        let legacyNotes: [Recipe: RecipeNote] = {
            guard let data = try? Data(contentsOf: legacyNotesURL),
                  let decoded = try? JSONDecoder().decode([Recipe: RecipeNote].self, from: data) else {
                return [:]
            }
            return decoded
        }()

        if let legacyRecipes {
            let fileDate = (try? legacyRecipesURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            let notesDate = (try? legacyNotesURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? fileDate
            let starterSet = Set(starterRecipes)
            var occurrences: [Recipe: Int] = [:]

            entries = legacyRecipes.enumerated().map { index, recipe in
                let count = occurrences[recipe, default: 0]
                occurrences[recipe] = count + 1
                let id = Self.deterministicUUID(for: recipe, occurrence: count)
                let note = count == 0 ? (legacyNotes[recipe] ?? RecipeNote()) : RecipeNote()
                let hasNote = note.favorite || !note.category.isEmpty || note.cover != nil
                let isUnmodifiedStarter = count == 0 && starterSet.contains(recipe)

                writeOrRemoveCoverFile(note.cover, for: id)
                pendingUploadIDs.insert(id)

                return SyncedRecipeEntry(
                    id: id,
                    recipe: recipe,
                    note: note,
                    sortOrder: Double(index),
                    createdAt: fileDate,
                    recipeModifiedAt: isUnmodifiedStarter ? Date(timeIntervalSince1970: 0) : fileDate,
                    noteModifiedAt: hasNote ? notesDate : Date(timeIntervalSince1970: 0),
                    isUntouchedStarter: false,
                    systemFields: nil
                )
            }
            sortEntries()
            persist()
            return
        }

        // Fresh install (or only legacy notes exist on starter recipes).
        let now = Date()
        entries = starterRecipes.enumerated().map { index, recipe in
            let id = Self.deterministicUUID(for: recipe, occurrence: 0)
            let note = legacyNotes[recipe] ?? RecipeNote()
            let hasNote = note.favorite || !note.category.isEmpty || note.cover != nil
            if hasNote {
                writeOrRemoveCoverFile(note.cover, for: id)
                pendingUploadIDs.insert(id)
            }
            return SyncedRecipeEntry(
                id: id,
                recipe: recipe,
                note: note,
                sortOrder: Double(index),
                createdAt: Date(timeIntervalSince1970: 0),
                recipeModifiedAt: Date(timeIntervalSince1970: 0),
                noteModifiedAt: hasNote ? now : Date(timeIntervalSince1970: 0),
                isUntouchedStarter: !hasNote,
                systemFields: nil
            )
        }
        if !legacyNotes.isEmpty {
            _ = promoteUntouchedStartersIfNeeded()
            persist()
        }
    }

    // MARK: - Persistence Helpers

    private func promoteUntouchedStartersIfNeeded() -> RecipeSyncMutation {
        var mutation = RecipeSyncMutation()
        for idx in entries.indices where entries[idx].isUntouchedStarter {
            entries[idx].isUntouchedStarter = false
            markPendingSave(entries[idx].id, into: &mutation)
        }
        return mutation
    }

    private func markPendingSave(_ id: UUID, into mutation: inout RecipeSyncMutation) {
        pendingDeleteIDs.remove(id)
        pendingUploadIDs.insert(id)
        if !mutation.savedIDs.contains(id) {
            mutation.savedIDs.append(id)
        }
    }

    private func sortEntries() {
        entries.sort { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func writeOrRemoveCoverFile(_ data: Data?, for id: UUID) {
        let url = coverFileURL(for: id)
        if let data, !data.isEmpty {
            try? FileManager.default.createDirectory(at: coversDirectoryURL, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func removeCoverFile(for id: UUID) {
        try? FileManager.default.removeItem(at: coverFileURL(for: id))
    }

    func persist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let payload = PersistedSyncStore(
            version: PersistedSyncStore.currentVersion,
            hasSyncedWithCloud: hasSyncedWithCloud,
            pendingUploadIDs: Array(pendingUploadIDs),
            pendingDeleteIDs: Array(pendingDeleteIDs),
            entries: entries.map { entry in
                PersistedSyncStore.PersistedEntry(
                    id: entry.id,
                    recipe: entry.recipe,
                    favorite: entry.note.favorite,
                    category: entry.note.category,
                    hasCover: !(entry.note.cover?.isEmpty ?? true),
                    sortOrder: entry.sortOrder,
                    createdAt: entry.createdAt,
                    recipeModifiedAt: entry.recipeModifiedAt,
                    noteModifiedAt: entry.noteModifiedAt,
                    isUntouchedStarter: entry.isUntouchedStarter,
                    systemFields: entry.systemFields
                )
            }
        )

        let storeEncoder = JSONEncoder()
        storeEncoder.outputFormatting = [.sortedKeys]
        if let storeData = try? storeEncoder.encode(payload) {
            try? storeData.write(to: syncStoreURL, options: .atomic)
        }

        // Maintain backward-compatible mirrors for `recipes.json` and `.recipe-notes.json`.
        let legacyEncoder = JSONEncoder()
        legacyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let recipesData = try? legacyEncoder.encode(recipes) {
            try? recipesData.write(to: legacyRecipesURL, options: .atomic)
        }
        if let notesData = try? JSONEncoder().encode(notes) {
            try? notesData.write(to: legacyNotesURL, options: .atomic)
        }
    }
}
