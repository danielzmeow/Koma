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
    /// SHA-256 hex of the cover image last known to match CloudKit (used to avoid re-uploading unchanged CKAssets).
    var uploadedCoverHash: String? = nil

    var latestModifiedAt: Date {
        max(recipeModifiedAt, noteModifiedAt)
    }
}

nonisolated struct RecipeSyncMutation: Equatable, Sendable {
    var savedIDs: [UUID] = []
    var deletedIDs: [UUID] = []
    /// Record IDs whose pending `.deleteRecord` in CKSyncEngine must be cancelled because a newer remote edit won.
    var cancelledDeleteIDs: [UUID] = []

    var isEmpty: Bool {
        savedIDs.isEmpty && deletedIDs.isEmpty && cancelledDeleteIDs.isEmpty
    }
}

nonisolated struct DeletedRecipeSnapshot: Sendable {
    let index: Int
    let entry: SyncedRecipeEntry
    let coverData: Data?
}

nonisolated struct SavedCloudRecord: Sendable {
    let id: UUID
    let systemFields: Data
    let recipeModifiedAt: Date?
    let noteModifiedAt: Date?
    let uploadedCoverHash: String?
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
        var uploadedCoverHash: String?
    }

    var version: Int = currentVersion
    var hasSyncedWithCloud: Bool = false
    var pendingUploadIDs: [UUID] = []
    var pendingDeleteIDs: [UUID] = []
    var pendingDeleteDates: [String: Date]?
    var entries: [PersistedEntry] = []
}

@MainActor
final class RecipeSyncStore {
    nonisolated static let epochZero = Date(timeIntervalSince1970: 0)

    let directory: URL
    private let starterRecipes: [Recipe]
    private(set) var entries: [SyncedRecipeEntry] = []
    private(set) var hasSyncedWithCloud = false
    private(set) var pendingUploadIDs: Set<UUID> = []
    private(set) var pendingDeleteDates: [UUID: Date] = [:]

    var pendingDeleteIDs: Set<UUID> {
        Set(pendingDeleteDates.keys)
    }

    var syncStoreURL: URL {
        directory.appendingPathComponent(".recipe-sync-store.json")
    }

    var engineStateURL: URL {
        directory.appendingPathComponent(".recipe-sync-engine-state.bin")
    }

    var coversDirectoryURL: URL {
        directory.appendingPathComponent(".recipe-covers", isDirectory: true)
    }

    var stagedCoversDirectoryURL: URL {
        coversDirectoryURL.appendingPathComponent(".upload-staging", isDirectory: true)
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

    /// Creates an immutable content-addressed snapshot of the cover file for CloudKit upload so
    /// subsequent cover edits or deletions cannot invalidate an in-flight `CKAsset`.
    func stageCoverFileForUpload(for id: UUID) -> URL? {
        guard let entry = entry(id: id), let data = entry.note.cover, !data.isEmpty else {
            return nil
        }
        let hash = Self.sha256Hex(data)
        let stagedURL = stagedCoversDirectoryURL.appendingPathComponent("\(id.uuidString)-\(hash.prefix(16)).jpg")
        let fm = FileManager.default
        if !fm.fileExists(atPath: stagedURL.path) {
            try? fm.createDirectory(at: stagedCoversDirectoryURL, withIntermediateDirectories: true)
            try? data.write(to: stagedURL, options: .atomic)
        }
        return stagedURL
    }

    /// Removes staged upload snapshots for a given record ID once its upload finishes or is cancelled.
    func cleanupStagedCovers(for id: UUID) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: stagedCoversDirectoryURL,
            includingPropertiesForKeys: nil
        ) else { return }
        let prefix = "\(id.uuidString)-"
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            try? fm.removeItem(at: file)
        }
    }

    func allSyncableIDs() -> [UUID] {
        entries.filter { !$0.isUntouchedStarter }.map(\.id)
    }

    /// Requeues any non-starter local entries that do not yet have CloudKit system fields
    /// (for example, after signing out of iCloud and later signing back in).
    @discardableResult
    func requeueUnsyncedLocalEntries() -> [UUID] {
        var queued: [UUID] = []
        for entry in entries where !entry.isUntouchedStarter && entry.systemFields == nil {
            pendingUploadIDs.insert(entry.id)
            queued.append(entry.id)
        }
        if !queued.isEmpty {
            persist(updateLegacyMirrors: false)
        }
        return queued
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
            noteModifiedAt: Self.epochZero,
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
    func delete(_ recipe: Recipe, now: Date = .now) -> RecipeSyncMutation {
        let matchingIndices = entries.indices.filter { entries[$0].recipe == recipe }
        guard !matchingIndices.isEmpty else { return RecipeSyncMutation() }
        return delete(at: IndexSet(matchingIndices), now: now)
    }

    func deleteReturningSnapshot(
        _ recipe: Recipe,
        now: Date = .now
    ) -> (mutation: RecipeSyncMutation, snapshot: DeletedRecipeSnapshot?) {
        guard let index = entries.firstIndex(where: { $0.recipe == recipe }) else {
            return (RecipeSyncMutation(), nil)
        }
        let entry = entries[index]
        let coverData = entry.note.cover ?? (try? Data(contentsOf: coverFileURL(for: entry.id)))
        let normalizedCover = (coverData?.isEmpty == false) ? coverData : nil
        let snapshot = DeletedRecipeSnapshot(index: index, entry: entry, coverData: normalizedCover)
        let mutation = delete(at: IndexSet(integer: index), now: now)
        return (mutation, snapshot)
    }

    @discardableResult
    func restore(_ snapshot: DeletedRecipeSnapshot, now: Date = .now) -> RecipeSyncMutation {
        guard !entries.contains(where: { $0.id == snapshot.entry.id }) else {
            return RecipeSyncMutation()
        }

        let id = snapshot.entry.id
        var restored = snapshot.entry
        restored.isUntouchedStarter = false
        restored.note.cover = (snapshot.coverData?.isEmpty == false) ? snapshot.coverData : nil
        restored.recipeModifiedAt = max(restored.recipeModifiedAt, now)
        let hasNote = restored.note.favorite || !restored.note.category.isEmpty || restored.note.cover != nil
        if hasNote {
            restored.noteModifiedAt = max(restored.noteModifiedAt, now)
        }

        writeOrRemoveCoverFile(restored.note.cover, for: id)
        pendingDeleteDates.removeValue(forKey: id)
        pendingUploadIDs.insert(id)

        let insertionIndex = min(max(snapshot.index, 0), entries.count)
        entries.insert(restored, at: insertionIndex)
        sortEntries()
        persist()
        return RecipeSyncMutation(savedIDs: [id], deletedIDs: [], cancelledDeleteIDs: [id])
    }

    @discardableResult
    func delete(at offsets: IndexSet, now: Date = .now) -> RecipeSyncMutation {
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
            pendingDeleteDates[id] = now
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
            noteModifiedAt: Self.epochZero,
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
        var normalized = note
        if let cover = normalized.cover, cover.isEmpty {
            normalized.cover = nil
        }
        entries[idx].note = normalized
        entries[idx].noteModifiedAt = now
        entries[idx].isUntouchedStarter = false
        let id = entries[idx].id
        writeOrRemoveCoverFile(normalized.cover, for: id)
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
                noteModifiedAt: Self.epochZero,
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
            if let deletedAt = pendingDeleteDates[remote.id] {
                if deletedAt >= remote.latestModifiedAt {
                    // Local deletion is newer than or equal to the incoming server revision:
                    // keep the local deletion pending so sendChanges() deletes it on CloudKit.
                    continue
                } else {
                    // Remote modification is strictly newer than the offline deletion:
                    // restore the remote entry and cancel the queued CloudKit deletion.
                    pendingDeleteDates.removeValue(forKey: remote.id)
                    if !pushBack.cancelledDeleteIDs.contains(remote.id) {
                        pushBack.cancelledDeleteIDs.append(remote.id)
                    }
                }
            }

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
                if let cover = inserted.note.cover, cover.isEmpty {
                    inserted.note.cover = nil
                }
                if inserted.uploadedCoverHash == nil {
                    inserted.uploadedCoverHash = Self.sha256Hex(inserted.note.cover)
                }
                entries.append(inserted)
                writeOrRemoveCoverFile(inserted.note.cover, for: inserted.id)
                pendingUploadIDs.remove(inserted.id)
            }
        }

        for deletedID in deletedIDs {
            entries.removeAll { $0.id == deletedID }
            removeCoverFile(for: deletedID)
            cleanupStagedCovers(for: deletedID)
            pendingUploadIDs.remove(deletedID)
            pendingDeleteDates.removeValue(forKey: deletedID)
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
            if inserted.uploadedCoverHash == nil {
                inserted.uploadedCoverHash = Self.sha256Hex(inserted.note.cover)
            }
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
        didSaveToCloud([
            SavedCloudRecord(
                id: id,
                systemFields: systemFields,
                recipeModifiedAt: nil,
                noteModifiedAt: nil,
                uploadedCoverHash: nil
            )
        ])
    }

    /// Batch-applies completed CloudKit record saves with a single metadata-only disk write.
    /// Keeps `pendingUploadIDs` dirty if the entry was modified again locally while the upload was in flight.
    func didSaveToCloud(_ savedRecords: [SavedCloudRecord]) {
        guard !savedRecords.isEmpty else { return }
        let tolerance: TimeInterval = 0.002

        for item in savedRecords {
            cleanupStagedCovers(for: item.id)
            if let idx = entries.firstIndex(where: { $0.id == item.id }) {
                entries[idx].systemFields = item.systemFields
                entries[idx].isUntouchedStarter = false
                if let hash = item.uploadedCoverHash {
                    entries[idx].uploadedCoverHash = hash
                }

                let localNewerRecipe = item.recipeModifiedAt.map {
                    entries[idx].recipeModifiedAt.timeIntervalSince($0) > tolerance
                } ?? false
                let localNewerNote = item.noteModifiedAt.map {
                    entries[idx].noteModifiedAt.timeIntervalSince($0) > tolerance
                } ?? false

                if !localNewerRecipe && !localNewerNote {
                    pendingUploadIDs.remove(item.id)
                }
            } else {
                pendingUploadIDs.remove(item.id)
            }
        }
        hasSyncedWithCloud = true
        persist(updateLegacyMirrors: false)
    }

    func didDeleteFromCloud(id: UUID) {
        didDeleteFromCloud(ids: [id])
    }

    /// Batch-applies completed CloudKit record deletions with a single metadata-only disk write.
    func didDeleteFromCloud(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            pendingDeleteDates.removeValue(forKey: id)
            cleanupStagedCovers(for: id)
        }
        hasSyncedWithCloud = true
        persist(updateLegacyMirrors: false)
    }

    func clearSystemFields(for id: UUID) {
        clearSystemFields(for: [id])
    }

    func clearSystemFields(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        for idx in entries.indices where idSet.contains(entries[idx].id) {
            entries[idx].systemFields = nil
            entries[idx].uploadedCoverHash = nil
        }
        persist(updateLegacyMirrors: false)
    }

    /// Clears CloudKit change tags and sync tokens (e.g. on iCloud sign-out, account switch, or zone purge)
    /// while preserving all local recipes safely on device.
    @discardableResult
    func clearAllCloudMetadata(requeueLocalEntries: Bool) -> [UUID] {
        for idx in entries.indices {
            entries[idx].systemFields = nil
            entries[idx].uploadedCoverHash = nil
        }
        hasSyncedWithCloud = false
        pendingDeleteDates.removeAll()
        pendingUploadIDs.removeAll()

        var queued: [UUID] = []
        if requeueLocalEntries {
            for entry in entries where !entry.isUntouchedStarter {
                pendingUploadIDs.insert(entry.id)
                queued.append(entry.id)
            }
        }
        persist(updateLegacyMirrors: false)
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

        let remoteCoverHash = remote.uploadedCoverHash ?? Self.sha256Hex(remote.note.cover)
        let merged = SyncedRecipeEntry(
            id: remote.id,
            recipe: chosenRecipe,
            note: chosenNote,
            sortOrder: chosenOrder,
            createdAt: min(local.createdAt, remote.createdAt),
            recipeModifiedAt: chosenRecipeDate,
            noteModifiedAt: chosenNoteDate,
            isUntouchedStarter: false,
            systemFields: remote.systemFields,
            uploadedCoverHash: remoteCoverHash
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
            var loadedDeleteDates: [UUID: Date] = [:]
            for id in stored.pendingDeleteIDs {
                loadedDeleteDates[id] = Self.epochZero
            }
            if let rawDates = stored.pendingDeleteDates {
                for (key, date) in rawDates {
                    if let id = UUID(uuidString: key) {
                        loadedDeleteDates[id] = date
                    }
                }
            }
            pendingDeleteDates = loadedDeleteDates
            entries = stored.entries.map { item in
                let rawCover = item.hasCover ? (try? Data(contentsOf: coverFileURL(for: item.id))) : nil
                let cover = (rawCover?.isEmpty == false) ? rawCover : nil
                return SyncedRecipeEntry(
                    id: item.id,
                    recipe: item.recipe,
                    note: RecipeNote(favorite: item.favorite, category: item.category, cover: cover),
                    sortOrder: item.sortOrder,
                    createdAt: item.createdAt,
                    recipeModifiedAt: item.recipeModifiedAt,
                    noteModifiedAt: max(item.noteModifiedAt, Self.epochZero),
                    isUntouchedStarter: item.isUntouchedStarter,
                    systemFields: item.systemFields,
                    uploadedCoverHash: item.uploadedCoverHash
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
        pendingDeleteDates.removeValue(forKey: id)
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

    func persist(updateLegacyMirrors: Bool = true) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let serializedDeleteDates = Dictionary(
            uniqueKeysWithValues: pendingDeleteDates.map { ($0.key.uuidString, $0.value) }
        )

        let payload = PersistedSyncStore(
            version: PersistedSyncStore.currentVersion,
            hasSyncedWithCloud: hasSyncedWithCloud,
            pendingUploadIDs: Array(pendingUploadIDs),
            pendingDeleteIDs: Array(pendingDeleteDates.keys),
            pendingDeleteDates: serializedDeleteDates.isEmpty ? nil : serializedDeleteDates,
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
                    systemFields: entry.systemFields,
                    uploadedCoverHash: entry.uploadedCoverHash
                )
            }
        )

        let storeEncoder = JSONEncoder()
        storeEncoder.outputFormatting = [.sortedKeys]
        if let storeData = try? storeEncoder.encode(payload) {
            try? storeData.write(to: syncStoreURL, options: .atomic)
        }

        guard updateLegacyMirrors else { return }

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
