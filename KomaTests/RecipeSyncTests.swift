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
}
