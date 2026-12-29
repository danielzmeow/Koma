import CloudKit
import Foundation
import FujiKit
import Testing
@testable import Koma

@MainActor
private final class MockRecipeCloudSync: RecipeCloudSyncing {
    var status: RecipeSyncStatus = .idle {
        didSet { onStatusChange?(status) }
    }
    var onStatusChange: ((RecipeSyncStatus) -> Void)?
    var onStoreChanged: (() -> Void)?
    var onLog: ((String) -> Void)?

    var startCount = 0
    var stopCount = 0
    var syncNowCount = 0
    var foregroundCount = 0
    var enqueuedMutations: [RecipeSyncMutation] = []

    func start() {
        startCount += 1
        status = .synced(Date())
    }

    func stop() {
        stopCount += 1
        status = .disabled
    }

    func enqueue(mutation: RecipeSyncMutation) {
        enqueuedMutations.append(mutation)
    }

    func syncNow() {
        syncNowCount += 1
        status = .synced(Date())
    }

    func handleForegroundActivation() {
        foregroundCount += 1
    }
}

@MainActor
@Suite(.serialized)
struct RecipeSyncTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KomaRecipeSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "KomaRecipeSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func freshInstallAdoptsRemoteLibraryWithoutResurrectingDeletedStarters() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let starters = CameraStudioService.starterRecipes
        let store = RecipeSyncStore(directory: dir, starterRecipes: starters)
        #expect(store.entries.count == starters.count)
        #expect(store.pendingUploadIDs.isEmpty)
        #expect(store.entries.allSatisfy { $0.isUntouchedStarter })

        // Simulate remote library where starter 0 was edited, starter 3 was deleted, and a custom recipe was added.
        let editedStarter0ID = RecipeSyncStore.deterministicUUID(for: starters[0])
        var editedStarter0 = starters[0]
        editedStarter0.highlight = -1.5

        let customRecipe = Recipe(name: "Portra 400", filmSim: .classicChrome, highlight: -1.0, shadow: 0.5)
        let customID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)

        let remoteEntries = [
            SyncedRecipeEntry(
                id: customID,
                recipe: customRecipe,
                note: RecipeNote(favorite: true, category: "Portrait", cover: Data([0xFF, 0xD8, 0xFF])),
                sortOrder: -1,
                createdAt: t1,
                recipeModifiedAt: t1,
                noteModifiedAt: t1,
                isUntouchedStarter: false,
                systemFields: nil
            ),
            SyncedRecipeEntry(
                id: editedStarter0ID,
                recipe: editedStarter0,
                note: RecipeNote(),
                sortOrder: 0,
                createdAt: Date(timeIntervalSince1970: 0),
                recipeModifiedAt: t1,
                noteModifiedAt: Date(timeIntervalSince1970: 0),
                isUntouchedStarter: false,
                systemFields: nil
            ),
            SyncedRecipeEntry(
                id: RecipeSyncStore.deterministicUUID(for: starters[1]),
                recipe: starters[1],
                note: RecipeNote(),
                sortOrder: 1,
                createdAt: Date(timeIntervalSince1970: 0),
                recipeModifiedAt: Date(timeIntervalSince1970: 0),
                noteModifiedAt: Date(timeIntervalSince1970: 0),
                isUntouchedStarter: false,
                systemFields: nil
            ),
        ]

        let pushBack = store.applyRemoteChanges(fetched: remoteEntries, deletedIDs: [])
        #expect(pushBack.isEmpty)
        #expect(store.recipes.count == 3)
        #expect(store.recipes[0] == customRecipe)
        #expect(store.recipes[1].highlight == -1.5)
        #expect(!store.recipes.contains(starters[3]))
        #expect(store.notes[customRecipe]?.favorite == true)
        #expect(store.notes[customRecipe]?.category == "Portrait")
        #expect(store.notes[customRecipe]?.cover == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test func legacyMigrationUsesDeterministicIDsAndPreservesNotesAndCovers() throws {
        let dirA = try makeTempDir()
        let dirB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let sharedRecipe = Recipe(name: "Kodak Gold", filmSim: .classicChrome, wbShiftR: 3, wbShiftB: -4)
        let coverBytes = Data([0xFF, 0xD8, 0x01, 0x02, 0x03])
        let legacyRecipes = [sharedRecipe, CameraStudioService.starterRecipes[0]]
        let legacyNotes: [Recipe: RecipeNote] = [
            sharedRecipe: RecipeNote(favorite: true, category: "Daylight", cover: coverBytes)
        ]

        let encoder = JSONEncoder()
        for dir in [dirA, dirB] {
            try encoder.encode(legacyRecipes).write(to: dir.appendingPathComponent("recipes.json"))
            try encoder.encode(legacyNotes).write(to: dir.appendingPathComponent(".recipe-notes.json"))
        }

        let storeA = RecipeSyncStore(directory: dirA, starterRecipes: CameraStudioService.starterRecipes)
        let storeB = RecipeSyncStore(directory: dirB, starterRecipes: CameraStudioService.starterRecipes)

        #expect(storeA.entries.map(\.id) == storeB.entries.map(\.id))
        #expect(storeA.pendingUploadIDs.count == 2)
        #expect(storeA.notes[sharedRecipe]?.cover == coverBytes)

        // Reloading from `.recipe-sync-store.json` restores cover from `.recipe-covers/`.
        let reloaded = RecipeSyncStore(directory: dirA, starterRecipes: CameraStudioService.starterRecipes)
        #expect(reloaded.entries.map(\.id) == storeA.entries.map(\.id))
        #expect(reloaded.notes[sharedRecipe]?.cover == coverBytes)
        #expect(reloaded.notes[sharedRecipe]?.favorite == true)
    }

    @Test func conflictResolutionMergesRecipeAndNoteIndependently() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let baseRecipe = Recipe(name: "CineStill", filmSim: .classicNeg, highlight: 0, shadow: 0)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        _ = store.add(baseRecipe, now: t0)
        let id = try #require(store.entries.first(where: { $0.recipe == baseRecipe })?.id)

        // Local edits note (favorite + cover) at t2 (newer note), while server edited recipe parameters at t1 (newer recipe).
        let localCover = Data([0xAA, 0xBB, 0xCC])
        _ = store.saveNote(RecipeNote(favorite: true, category: "Night", cover: localCover), for: baseRecipe, now: t2)

        var serverRecipe = baseRecipe
        serverRecipe.shadow = 2.0
        let serverEntry = SyncedRecipeEntry(
            id: id,
            recipe: serverRecipe,
            note: RecipeNote(favorite: false, category: "Old", cover: nil),
            sortOrder: 0,
            createdAt: t0,
            recipeModifiedAt: t1,
            noteModifiedAt: t0,
            isUntouchedStarter: false,
            systemFields: Data("server-tag".utf8)
        )

        let pushBack = store.resolveServerConflict(id: id, serverEntry: serverEntry)
        #expect(pushBack.savedIDs == [id])

        let merged = try #require(store.entry(id: id))
        #expect(merged.recipe.shadow == 2.0)
        #expect(merged.note.favorite == true)
        #expect(merged.note.category == "Night")
        #expect(merged.note.cover == localCover)
        #expect(merged.systemFields == Data("server-tag".utf8))
    }

    @Test func cloudRecordCodecRoundTripsEntryAndCoverAsset() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let id = UUID()
        let coverBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x10, 0x20, 0x30])
        let coverURL = dir.appendingPathComponent("cover.jpg")
        try coverBytes.write(to: coverURL)

        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let recipeMod = Date(timeIntervalSince1970: 1_700_000_050)
        let noteMod = Date(timeIntervalSince1970: 1_700_000_090)
        let entry = SyncedRecipeEntry(
            id: id,
            recipe: Recipe(name: "Nostalgic Neg", filmSim: .nostalgicNeg, color: 2, clarity: -1),
            note: RecipeNote(favorite: true, category: "Travel", cover: coverBytes),
            sortOrder: 3.5,
            createdAt: created,
            recipeModifiedAt: recipeMod,
            noteModifiedAt: noteMod,
            isUntouchedStarter: false,
            systemFields: nil
        )

        let record = RecipeCloudRecordCodec.makeRecord(from: entry, coverFileURL: coverURL)
        let decoded = try #require(RecipeCloudRecordCodec.decodeEntry(from: record))

        #expect(decoded.id == entry.id)
        #expect(decoded.recipe == entry.recipe)
        #expect(decoded.note.favorite == true)
        #expect(decoded.note.category == "Travel")
        #expect(decoded.note.cover == coverBytes)
        #expect(decoded.sortOrder == 3.5)
        #expect(decoded.createdAt == created)
        #expect(decoded.recipeModifiedAt == recipeMod)
        #expect(decoded.noteModifiedAt == noteMod)
        #expect(decoded.systemFields != nil)
    }

    @Test func cameraStudioServiceSyncsMutationsToggleAndRemoteUpdates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = makeDefaults()
        let mockSync = MockRecipeCloudSync()
        let studio = CameraStudioService(
            recipeDirectory: dir,
            defaults: defaults,
            cloudSyncFactory: { _ in mockSync }
        )

        #expect(studio.isICloudSyncEnabled == true)
        #expect(mockSync.startCount == 1)

        let newRecipe = Recipe(name: "Velvia Forest", filmSim: .velvia, color: 3)
        studio.addRecipe(newRecipe)
        #expect(studio.recipes.first == newRecipe)
        #expect(mockSync.enqueuedMutations.count == 1)
        #expect(!mockSync.enqueuedMutations[0].savedIDs.isEmpty)

        let cover = Data([0x01, 0x02, 0x03, 0x04])
        studio.saveNote(RecipeNote(favorite: true, category: "Nature", cover: cover), for: newRecipe)
        #expect(studio.notes[newRecipe]?.favorite == true)
        #expect(mockSync.enqueuedMutations.count == 2)

        // Simulate remote deletion of the new recipe.
        let newID = try #require(studio.recipeSyncStore.entries.first(where: { $0.recipe == newRecipe })?.id)
        studio.recipeSyncStore.applyRemoteChanges(fetched: [], deletedIDs: [newID])
        mockSync.onStoreChanged?()
        #expect(!studio.recipes.contains(newRecipe))
        #expect(studio.notes[newRecipe] == nil)

        // Disabling iCloud sync stops the engine and suppresses future uploads while keeping local edits.
        studio.setICloudSyncEnabled(false)
        #expect(studio.isICloudSyncEnabled == false)
        #expect(studio.recipeSyncStatus == .disabled)
        #expect(mockSync.stopCount == 1)

        let mutationCountBeforeOff = mockSync.enqueuedMutations.count
        studio.addRecipe(Recipe(name: "Local Only", filmSim: .provia))
        #expect(mockSync.enqueuedMutations.count == mutationCountBeforeOff)

        // Re-enabling starts sync again.
        studio.setICloudSyncEnabled(true)
        #expect(studio.isICloudSyncEnabled == true)
        #expect(mockSync.startCount == 2)
    }

    @Test func accountChangeClearsCloudMetadataWithoutLosingLocalRecipes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let custom = Recipe(name: "Keep Me", filmSim: .acros)
        _ = store.add(custom)
        let id = try #require(store.entries.first(where: { $0.recipe == custom })?.id)
        store.didSaveToCloud(id: id, systemFields: Data("tag".utf8))
        #expect(store.entry(id: id)?.systemFields != nil)

        let requeued = store.clearAllCloudMetadata(requeueLocalEntries: true)
        #expect(store.recipes.contains(custom))
        #expect(store.entry(id: id)?.systemFields == nil)
        #expect(requeued.contains(id))
    }

    @Test func offlineDeleteHonorsTimestampsAndCancelsStaleCloudDeletes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let r1 = Recipe(name: "Offline Delete Wins", filmSim: .classicChrome)
        let r2 = Recipe(name: "Newer Remote Wins", filmSim: .classicNeg)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        _ = store.add(r1, now: t0)
        _ = store.add(r2, now: t0)
        let id1 = try #require(store.entries.first(where: { $0.recipe == r1 })?.id)
        let id2 = try #require(store.entries.first(where: { $0.recipe == r2 })?.id)

        // Delete both offline at t2.
        _ = store.delete(r1, now: t2)
        _ = store.delete(r2, now: t2)
        #expect(store.pendingDeleteIDs.contains(id1))
        #expect(store.pendingDeleteIDs.contains(id2))

        // Remote has an older edit for r1 (t1 < t2) and a newer edit for r2 (t3 > t2).
        var r1Older = r1
        r1Older.highlight = -1.0
        var r2Newer = r2
        r2Newer.shadow = 1.5

        let pushBack = store.applyRemoteChanges(
            fetched: [
                SyncedRecipeEntry(
                    id: id1,
                    recipe: r1Older,
                    note: RecipeNote(),
                    sortOrder: 0,
                    createdAt: t0,
                    recipeModifiedAt: t1,
                    noteModifiedAt: RecipeSyncStore.epochZero,
                    isUntouchedStarter: false,
                    systemFields: Data("tag1".utf8)
                ),
                SyncedRecipeEntry(
                    id: id2,
                    recipe: r2Newer,
                    note: RecipeNote(),
                    sortOrder: 0,
                    createdAt: t0,
                    recipeModifiedAt: t3,
                    noteModifiedAt: RecipeSyncStore.epochZero,
                    isUntouchedStarter: false,
                    systemFields: Data("tag2".utf8)
                ),
            ],
            deletedIDs: []
        )

        // r1 stays deleted locally and remains queued for CloudKit deletion.
        #expect(store.entry(id: id1) == nil)
        #expect(store.pendingDeleteIDs.contains(id1))
        #expect(!pushBack.cancelledDeleteIDs.contains(id1))

        // r2 is restored from newer remote edit and its queued CloudKit deletion is cancelled.
        #expect(store.entry(id: id2)?.recipe.shadow == 1.5)
        #expect(!store.pendingDeleteIDs.contains(id2))
        #expect(pushBack.cancelledDeleteIDs == [id2])

        // Verify pendingDeleteDates survives reload from disk.
        let reloaded = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        #expect(reloaded.pendingDeleteIDs.contains(id1))
        #expect(!reloaded.pendingDeleteIDs.contains(id2))
    }

    @Test func signOutThenSignInRequeuesLocalEntriesWithoutQueueingUntouchedStarters() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Fresh store: untouched starters should not be queued by requeueUnsyncedLocalEntries.
        let fresh = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        #expect(fresh.requeueUnsyncedLocalEntries().isEmpty)

        // Add a user recipe, sync it, then simulate signOut (clears cloud metadata + pendingUploadIDs).
        let custom = Recipe(name: "SignOut Safe", filmSim: .nostalgicNeg)
        _ = fresh.add(custom)
        let customID = try #require(fresh.entries.first(where: { $0.recipe == custom })?.id)
        fresh.didSaveToCloud(id: customID, systemFields: Data("tag".utf8))
        _ = fresh.clearAllCloudMetadata(requeueLocalEntries: false)
        #expect(fresh.hasSyncedWithCloud == false)
        #expect(fresh.pendingUploadIDs.isEmpty)

        // Subsequent signIn requeues all local non-starter entries.
        let requeued = fresh.requeueUnsyncedLocalEntries()
        #expect(requeued.contains(customID))
        #expect(fresh.pendingUploadIDs.contains(customID))
    }

    @Test func inFlightUploadCompletionPreservesNewerLocalEditDirtyFlag() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let base = Recipe(name: "Mid-Upload Edit", filmSim: .provia, color: 0)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        _ = store.add(base, now: t1)
        let id = try #require(store.entries.first(where: { $0.recipe == base })?.id)
        #expect(store.entry(id: id)?.noteModifiedAt == RecipeSyncStore.epochZero)

        // User edits recipe again at t2 while t1 upload is still in flight.
        var edited = base
        edited.color = 2
        _ = store.update(base, with: edited, now: t2)

        // t1 upload finishes: systemFields should advance, but pendingUploadIDs must stay dirty for t2.
        store.didSaveToCloud([
            SavedCloudRecord(
                id: id,
                systemFields: Data("tag-v1".utf8),
                recipeModifiedAt: t1,
                noteModifiedAt: RecipeSyncStore.epochZero,
                uploadedCoverHash: ""
            )
        ])
        #expect(store.entry(id: id)?.systemFields == Data("tag-v1".utf8))
        #expect(store.pendingUploadIDs.contains(id))

        // Once t2 upload finishes, pendingUploadIDs clears.
        store.didSaveToCloud([
            SavedCloudRecord(
                id: id,
                systemFields: Data("tag-v2".utf8),
                recipeModifiedAt: t2,
                noteModifiedAt: RecipeSyncStore.epochZero,
                uploadedCoverHash: ""
            )
        ])
        #expect(store.entry(id: id)?.systemFields == Data("tag-v2".utf8))
        #expect(!store.pendingUploadIDs.contains(id))
    }

    @Test func unchangedCoverSkipsAssetReuploadAndStagesImmutableSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let recipe = Recipe(name: "Cover Test", filmSim: .velvia)
        let coverV1 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22])
        let coverV2 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x33, 0x44])
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)

        _ = store.add(recipe, now: t1)
        _ = store.saveNote(RecipeNote(favorite: true, category: "Street", cover: coverV1), for: recipe, now: t1)
        let id = try #require(store.entries.first(where: { $0.recipe == recipe })?.id)

        // Stage cover v1 and build initial record.
        let stagedV1 = try #require(store.stageCoverFileForUpload(for: id))
        #expect(FileManager.default.fileExists(atPath: stagedV1.path))

        // Replacing or removing the live cover does not break the staged upload file.
        _ = store.saveNote(RecipeNote(favorite: true, category: "Street", cover: nil), for: recipe, now: t1)
        #expect(FileManager.default.fileExists(atPath: stagedV1.path))
        #expect((try Data(contentsOf: stagedV1)) == coverV1)

        // Restore v1, create a server record, and simulate saved systemFields + uploadedCoverHash.
        _ = store.saveNote(RecipeNote(favorite: true, category: "Street", cover: coverV1), for: recipe, now: t1)
        let initialEntry = try #require(store.entry(id: id))
        let uploadedRecord = RecipeCloudRecordCodec.makeRecord(from: initialEntry, coverFileURL: stagedV1)
        let savedMeta = try #require(RecipeCloudRecordCodec.savedRecordMetadata(from: uploadedRecord))
        store.didSaveToCloud([savedMeta])

        // Staged file was cleaned up after cloud save.
        #expect(!FileManager.default.fileExists(atPath: stagedV1.path))

        // Next record with unchanged cover skips attaching a new CKAsset.
        let syncedEntry = try #require(store.entry(id: id))
        var stagedCalled = false
        let unchangedRecord = RecipeCloudRecordCodec.makeRecord(from: syncedEntry) {
            stagedCalled = true
            return store.stageCoverFileForUpload(for: id)
        }
        #expect(stagedCalled == false)
        #expect(unchangedRecord["coverAsset"] == nil)

        // Changing the cover triggers re-attaching CKAsset.
        _ = store.saveNote(RecipeNote(favorite: true, category: "Street", cover: coverV2), for: recipe, now: t1.addingTimeInterval(10))
        let changedEntry = try #require(store.entry(id: id))
        let changedRecord = RecipeCloudRecordCodec.makeRecord(from: changedEntry) {
            stagedCalled = true
            return store.stageCoverFileForUpload(for: id)
        }
        #expect(stagedCalled == true)
        #expect(changedRecord["coverAsset"] is CKAsset)
    }

    @Test func deleteAndRestorePreservesIdentityIndexNoteAndCover() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeSyncStore(directory: dir, starterRecipes: CameraStudioService.starterRecipes)
        let r0 = Recipe(name: "First", filmSim: .provia)
        let target = Recipe(name: "Undo Me", filmSim: .classicChrome, highlight: -1.0, shadow: 1.5)
        let r2 = Recipe(name: "Last", filmSim: .acros)
        let coverBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xDE, 0xAD, 0xBE, 0xEF])
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)

        _ = store.add(r2, now: t0)
        _ = store.add(target, now: t0)
        _ = store.add(r0, now: t0)
        _ = store.saveNote(RecipeNote(favorite: true, category: "Street", cover: coverBytes), for: target, now: t0)

        let originalIndex = try #require(store.entries.firstIndex(where: { $0.recipe == target }))
        let originalID = store.entries[originalIndex].id

        let (deleteMutation, snapshotOptional) = store.deleteReturningSnapshot(target, now: t1)
        let snapshot = try #require(snapshotOptional)
        #expect(deleteMutation.deletedIDs == [originalID])
        #expect(store.entry(id: originalID) == nil)
        #expect(store.pendingDeleteDates[originalID] == t1)
        #expect(!FileManager.default.fileExists(atPath: store.coverFileURL(for: originalID).path))

        let restoreMutation = store.restore(snapshot, now: t2)
        #expect(restoreMutation.savedIDs == [originalID])
        #expect(restoreMutation.cancelledDeleteIDs == [originalID])
        #expect(store.pendingDeleteDates[originalID] == nil)
        #expect(store.pendingUploadIDs.contains(originalID))

        let restoredIndex = try #require(store.entries.firstIndex(where: { $0.id == originalID }))
        let restored = store.entries[restoredIndex]
        #expect(restoredIndex == originalIndex)
        #expect(restored.id == originalID)
        #expect(restored.recipe == target)
        #expect(restored.note.favorite == true)
        #expect(restored.note.category == "Street")
        #expect(restored.note.cover == coverBytes)
        #expect(restored.recipeModifiedAt == t2)
        #expect(restored.noteModifiedAt == t2)
        #expect((try Data(contentsOf: store.coverFileURL(for: originalID))) == coverBytes)

        // Ensure sortOrder invariant holds even when a new recipe is inserted before restoring.
        let rExtra = Recipe(name: "Added During Undo Window", filmSim: .velvia)
        let (_, extraSnapOpt) = store.deleteReturningSnapshot(r2, now: t2)
        let extraSnap = try #require(extraSnapOpt)
        _ = store.add(rExtra, now: t2.addingTimeInterval(1))
        _ = store.restore(extraSnap, now: t2.addingTimeInterval(2))
        let orders = store.entries.map(\.sortOrder)
        #expect(orders == orders.sorted())
    }
}
