//
//  RecipeCloudSyncService.swift
//  Koma
//
//  Cross-platform CloudKit sync for film recipes, favorites, categories, and
//  cover images using CKSyncEngine in a shared private container
//  (`iCloud.net.danielz.Koma`) across iOS, iPadOS, and macOS.
//

import CloudKit
import Foundation
import FujiKit
#if os(macOS)
import Security
#endif

@MainActor
protocol RecipeCloudSyncing: AnyObject {
    var status: RecipeSyncStatus { get }
    var onStatusChange: ((RecipeSyncStatus) -> Void)? { get set }
    var onStoreChanged: (() -> Void)? { get set }
    var onLog: ((String) -> Void)? { get set }

    func start()
    func stop()
    func enqueue(mutation: RecipeSyncMutation)
    func syncNow()
    func handleForegroundActivation()
}

// MARK: - CKRecord Serialization

nonisolated enum RecipeCloudRecordCodec {
    static let containerIdentifier = "iCloud.net.danielz.Koma"
    static let zoneID = CKRecordZone.ID(zoneName: "RecipesZone", ownerName: CKCurrentUserDefaultName)
    static let recordType = "RecipeEntry"

    private enum Field {
        static let schemaVersion = "schemaVersion"
        static let recipeJSON = "recipeJSON"
        static let favorite = "favorite"
        static let category = "category"
        static let coverAsset = "coverAsset"
        static let coverHash = "coverHash"
        static let sortOrder = "sortOrder"
        static let createdAt = "createdAt"
        static let recipeModifiedAt = "recipeModifiedAt"
        static let noteModifiedAt = "noteModifiedAt"
    }

    static func recordID(for id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
    }

    static func uuid(from recordID: CKRecord.ID) -> UUID? {
        UUID(uuidString: recordID.recordName)
    }

    static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func decodeRecordFromSystemFields(_ data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    static func makeRecord(from entry: SyncedRecipeEntry, coverFileURL: URL?) -> CKRecord {
        let expectedID = recordID(for: entry.id)
        let record: CKRecord
        if let systemFields = entry.systemFields,
           let restored = decodeRecordFromSystemFields(systemFields),
           restored.recordID == expectedID,
           restored.recordType == recordType {
            record = restored
        } else {
            record = CKRecord(recordType: recordType, recordID: expectedID)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let jsonData = try? encoder.encode(entry.recipe) {
            record[Field.recipeJSON] = jsonData as CKRecordValue
        }

        record[Field.schemaVersion] = 1 as CKRecordValue
        record[Field.favorite] = (entry.note.favorite ? 1 : 0) as CKRecordValue
        record[Field.category] = entry.note.category as CKRecordValue
        record[Field.coverHash] = RecipeSyncStore.sha256Hex(entry.note.cover) as CKRecordValue
        record[Field.coverAsset] = coverFileURL.map { CKAsset(fileURL: $0) }
        record[Field.sortOrder] = entry.sortOrder as CKRecordValue
        record[Field.createdAt] = entry.createdAt as CKRecordValue
        record[Field.recipeModifiedAt] = entry.recipeModifiedAt as CKRecordValue
        record[Field.noteModifiedAt] = entry.noteModifiedAt as CKRecordValue
        return record
    }

    static func decodeEntry(from record: CKRecord) -> SyncedRecipeEntry? {
        guard record.recordType == recordType,
              let id = uuid(from: record.recordID),
              let recipeData = record[Field.recipeJSON] as? Data,
              let recipe = try? JSONDecoder().decode(Recipe.self, from: recipeData) else {
            return nil
        }

        let favorite = ((record[Field.favorite] as? Int64) ?? 0) != 0
        let category = (record[Field.category] as? String) ?? ""
        let coverData: Data? = {
            guard let asset = record[Field.coverAsset] as? CKAsset,
                  let fileURL = asset.fileURL else { return nil }
            return try? Data(contentsOf: fileURL)
        }()

        let fallbackDate = record.modificationDate ?? record.creationDate ?? Date(timeIntervalSince1970: 0)
        let sortOrder = (record[Field.sortOrder] as? Double) ?? 0
        let createdAt = (record[Field.createdAt] as? Date) ?? record.creationDate ?? fallbackDate
        let recipeModifiedAt = (record[Field.recipeModifiedAt] as? Date) ?? fallbackDate
        let noteModifiedAt = (record[Field.noteModifiedAt] as? Date) ?? Date(timeIntervalSince1970: 0)

        return SyncedRecipeEntry(
            id: id,
            recipe: recipe,
            note: RecipeNote(favorite: favorite, category: category, cover: coverData),
            sortOrder: sortOrder,
            createdAt: createdAt,
            recipeModifiedAt: recipeModifiedAt,
            noteModifiedAt: noteModifiedAt,
            isUntouchedStarter: false,
            systemFields: encodeSystemFields(of: record)
        )
    }
}

// MARK: - CKSyncEngine Coordinator

@MainActor
final class CloudKitRecipeSyncService: RecipeCloudSyncing {
    private let store: RecipeSyncStore
    private let containerIdentifier: String

    private(set) var status: RecipeSyncStatus = .idle {
        didSet {
            if status != oldValue {
                onStatusChange?(status)
            }
        }
    }

    var onStatusChange: ((RecipeSyncStatus) -> Void)?
    var onStoreChanged: (() -> Void)?
    var onLog: ((String) -> Void)?

    private var container: CKContainer?
    private var syncEngine: CKSyncEngine?
    private var delegateProxy: EngineDelegateProxy?
    private var startTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var accountObserver: NSObjectProtocol?

    private var isStarted = false
    private var activeOperations = 0
    private var isSyncTaskRunning = false
    private var syncTaskGeneration: UInt64 = 0
    private var lastSyncedAt: Date?
    private var lastForegroundSyncAt: Date?
    private var hadErrorInCurrentCycle = false

    init(
        store: RecipeSyncStore,
        containerIdentifier: String = RecipeCloudRecordCodec.containerIdentifier
    ) {
        self.store = store
        self.containerIdentifier = containerIdentifier
    }

    deinit {
        if let accountObserver {
            NotificationCenter.default.removeObserver(accountObserver)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        guard Self.canInitializeCloudKit(containerIdentifier: containerIdentifier) else {
            status = .accountUnavailable(.notConfigured)
            return
        }

        observeAccountChanges()
        bootEngine(triggerExplicitSync: true)
    }

    func stop() {
        isStarted = false
        startTask?.cancel()
        startTask = nil
        syncTask?.cancel()
        syncTask = nil
        if let accountObserver {
            NotificationCenter.default.removeObserver(accountObserver)
            self.accountObserver = nil
        }
        syncEngine = nil
        delegateProxy = nil
        container = nil
        activeOperations = 0
        isSyncTaskRunning = false
        status = .disabled
    }

    func enqueue(mutation: RecipeSyncMutation) {
        guard !mutation.isEmpty, let syncEngine else { return }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        changes.reserveCapacity(mutation.savedIDs.count + mutation.deletedIDs.count)
        for id in mutation.savedIDs {
            changes.append(.saveRecord(RecipeCloudRecordCodec.recordID(for: id)))
        }
        for id in mutation.deletedIDs {
            changes.append(.deleteRecord(RecipeCloudRecordCodec.recordID(for: id)))
        }
        syncEngine.state.add(pendingRecordZoneChanges: changes)
    }

    func syncNow() {
        guard isStarted else { return }
        guard Self.canInitializeCloudKit(containerIdentifier: containerIdentifier) else {
            status = .accountUnavailable(.notConfigured)
            return
        }

        if syncEngine == nil {
            bootEngine(triggerExplicitSync: true)
            return
        }

        triggerFetchAndSend()
    }

    func handleForegroundActivation() {
        guard isStarted else { return }
        if case .accountUnavailable = status {
            syncNow()
            return
        }
        if let last = lastForegroundSyncAt, Date().timeIntervalSince(last) < 15 {
            return
        }
        lastForegroundSyncAt = Date()
        syncNow()
    }

    // MARK: - Engine Bootstrapping

    private func observeAccountChanges() {
        guard accountObserver == nil else { return }
        accountObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.bootEngine(triggerExplicitSync: true)
            }
        }
    }

    private func bootEngine(triggerExplicitSync: Bool) {
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            let ckContainer = self.container ?? CKContainer(identifier: self.containerIdentifier)
            self.container = ckContainer

            let accountStatus: CKAccountStatus
            do {
                accountStatus = try await ckContainer.accountStatus()
            } catch {
                guard !Task.isCancelled, self.isStarted else { return }
                self.status = .error(Self.conciseErrorMessage(for: error))
                self.onLog?("iCloud account check failed: \(error.localizedDescription)")
                return
            }

            guard !Task.isCancelled, self.isStarted else { return }

            switch accountStatus {
            case .available:
                self.initializeSyncEngineIfNeeded(using: ckContainer)
                if triggerExplicitSync {
                    self.triggerFetchAndSend()
                }
            case .noAccount:
                self.syncEngine = nil
                self.delegateProxy = nil
                self.status = .accountUnavailable(.noAccount)
            case .restricted:
                self.syncEngine = nil
                self.delegateProxy = nil
                self.status = .accountUnavailable(.restricted)
            case .temporarilyUnavailable:
                self.status = .accountUnavailable(.temporarilyUnavailable)
            case .couldNotDetermine:
                self.status = .accountUnavailable(.couldNotDetermine)
            @unknown default:
                self.status = .accountUnavailable(.couldNotDetermine)
            }
        }
    }

    private func initializeSyncEngineIfNeeded(using container: CKContainer) {
        guard syncEngine == nil else { return }

        let savedState = loadEngineState()
        let proxy = EngineDelegateProxy(service: self)
        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: proxy
        )
        let engine = CKSyncEngine(config)
        self.delegateProxy = proxy
        self.syncEngine = engine

        if savedState == nil {
            engine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
            ])
        }

        enqueueStoredPendingChanges(into: engine)
        onLog?("iCloud recipe sync engine started")
    }

    private func enqueueStoredPendingChanges(into engine: CKSyncEngine) {
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for id in store.pendingUploadIDs {
            changes.append(.saveRecord(RecipeCloudRecordCodec.recordID(for: id)))
        }
        for id in store.pendingDeleteIDs {
            changes.append(.deleteRecord(RecipeCloudRecordCodec.recordID(for: id)))
        }
        if !changes.isEmpty {
            engine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    private func triggerFetchAndSend() {
        guard let syncEngine else { return }
        syncTask?.cancel()
        syncTaskGeneration &+= 1
        let generation = syncTaskGeneration
        hadErrorInCurrentCycle = false
        isSyncTaskRunning = true
        status = .syncing

        // Run in a detached task so we never inherit CKSyncEngine's delegate @TaskLocal context.
        syncTask = Task.detached(priority: .utility) { [weak self, syncEngine] in
            do {
                try await syncEngine.fetchChanges()
                try Task.checkCancellation()
                let hasPending = !syncEngine.state.pendingRecordZoneChanges.isEmpty
                    || !syncEngine.state.pendingDatabaseChanges.isEmpty
                if hasPending {
                    try await syncEngine.sendChanges()
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard let self, self.syncTaskGeneration == generation else { return }
                    self.isSyncTaskRunning = false
                    guard self.isStarted, !self.hadErrorInCurrentCycle else { return }
                    let now = Date()
                    self.lastSyncedAt = now
                    self.status = .synced(now)
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.syncTaskGeneration == generation else { return }
                    self.isSyncTaskRunning = false
                }
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.syncTaskGeneration == generation else { return }
                    self.isSyncTaskRunning = false
                    guard self.isStarted else { return }
                    self.handleSyncError(error)
                }
            }
        }
    }

    // MARK: - CKSyncEngine Event Handling

    fileprivate func handleEngineEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let update):
            saveEngineState(update.stateSerialization)

        case .accountChange(let change):
            handleAccountChange(change, syncEngine: syncEngine)

        case .fetchedDatabaseChanges(let fetched):
            handleFetchedDatabaseChanges(fetched, syncEngine: syncEngine)

        case .fetchedRecordZoneChanges(let fetched):
            handleFetchedRecordZoneChanges(fetched, syncEngine: syncEngine)

        case .sentDatabaseChanges(let sent):
            for failed in sent.failedZoneSaves {
                onLog?("iCloud zone save failed: \(failed.error.localizedDescription)")
                hadErrorInCurrentCycle = true
                handleSyncError(failed.error)
            }

        case .sentRecordZoneChanges(let sent):
            handleSentRecordZoneChanges(sent, syncEngine: syncEngine)

        case .willFetchChanges, .willSendChanges:
            activeOperations += 1
            if activeOperations == 1 {
                hadErrorInCurrentCycle = false
                status = .syncing
            }

        case .didFetchChanges, .didSendChanges:
            activeOperations = max(0, activeOperations - 1)
            if activeOperations == 0, isStarted, !hadErrorInCurrentCycle {
                let now = Date()
                lastSyncedAt = now
                status = .synced(now)
            }

        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    fileprivate func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let pendingChanges = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pendingChanges.isEmpty else { return nil }

        var recordsByID: [CKRecord.ID: CKRecord] = [:]
        var missingSaveChanges: [CKSyncEngine.PendingRecordZoneChange] = []

        for change in pendingChanges {
            if case .saveRecord(let recordID) = change {
                if let id = RecipeCloudRecordCodec.uuid(from: recordID),
                   let entry = store.entry(id: id) {
                    let coverURL = store.ensureCoverFile(for: id)
                    recordsByID[recordID] = RecipeCloudRecordCodec.makeRecord(from: entry, coverFileURL: coverURL)
                } else {
                    missingSaveChanges.append(change)
                }
            }
        }

        if !missingSaveChanges.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: missingSaveChanges)
        }

        let snapshot = recordsByID
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pendingChanges) { recordID in
            snapshot[recordID]
        }
    }

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange, syncEngine: CKSyncEngine) {
        switch change.changeType {
        case .signIn:
            if store.hasSyncedWithCloud {
                let queued = store.clearAllCloudMetadata(requeueLocalEntries: true)
                removeEngineStateFile()
                syncEngine.state.add(pendingDatabaseChanges: [
                    .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
                ])
                if !queued.isEmpty {
                    syncEngine.state.add(pendingRecordZoneChanges: queued.map {
                        .saveRecord(RecipeCloudRecordCodec.recordID(for: $0))
                    })
                }
            } else {
                syncEngine.state.add(pendingDatabaseChanges: [
                    .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
                ])
                enqueueStoredPendingChanges(into: syncEngine)
            }
            if !isSyncTaskRunning {
                triggerFetchAndSend()
            }

        case .signOut:
            _ = store.clearAllCloudMetadata(requeueLocalEntries: false)
            removeEngineStateFile()
            status = .accountUnavailable(.noAccount)

        case .switchAccounts:
            let queued = store.clearAllCloudMetadata(requeueLocalEntries: true)
            removeEngineStateFile()
            syncEngine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
            ])
            if !queued.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: queued.map {
                    .saveRecord(RecipeCloudRecordCodec.recordID(for: $0))
                })
            }
            triggerFetchAndSend()

        @unknown default:
            break
        }
    }

    private func handleFetchedDatabaseChanges(
        _ fetched: CKSyncEngine.Event.FetchedDatabaseChanges,
        syncEngine: CKSyncEngine
    ) {
        let zoneWasDeleted = fetched.deletions.contains { $0.zoneID == RecipeCloudRecordCodec.zoneID }
        guard zoneWasDeleted else { return }

        let queued = store.clearAllCloudMetadata(requeueLocalEntries: true)
        syncEngine.state.add(pendingDatabaseChanges: [
            .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
        ])
        if !queued.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: queued.map {
                .saveRecord(RecipeCloudRecordCodec.recordID(for: $0))
            })
        }
        onLog?("iCloud Recipes zone reset; re-syncing local recipes")
    }

    private func handleFetchedRecordZoneChanges(
        _ fetched: CKSyncEngine.Event.FetchedRecordZoneChanges,
        syncEngine: CKSyncEngine
    ) {
        let decodedEntries: [SyncedRecipeEntry] = fetched.modifications.compactMap { mod in
            RecipeCloudRecordCodec.decodeEntry(from: mod.record)
        }
        let deletedIDs: [UUID] = fetched.deletions.compactMap { deletion in
            guard deletion.recordType == RecipeCloudRecordCodec.recordType else { return nil }
            return RecipeCloudRecordCodec.uuid(from: deletion.recordID)
        }

        guard !decodedEntries.isEmpty || !deletedIDs.isEmpty else { return }

        let pushBack = store.applyRemoteChanges(fetched: decodedEntries, deletedIDs: deletedIDs)
        if !pushBack.isEmpty {
            enqueue(mutation: pushBack)
        }
        onStoreChanged?()
        onLog?("iCloud fetched \(decodedEntries.count) recipe(s), \(deletedIDs.count) deletion(s)")
    }

    private func handleSentRecordZoneChanges(
        _ sent: CKSyncEngine.Event.SentRecordZoneChanges,
        syncEngine: CKSyncEngine
    ) {
        var didMutateStore = false

        for saved in sent.savedRecords {
            if let id = RecipeCloudRecordCodec.uuid(from: saved.recordID) {
                store.didSaveToCloud(id: id, systemFields: RecipeCloudRecordCodec.encodeSystemFields(of: saved))
            }
        }

        for deletedRecordID in sent.deletedRecordIDs {
            if let id = RecipeCloudRecordCodec.uuid(from: deletedRecordID) {
                store.didDeleteFromCloud(id: id)
            }
        }

        var retryChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        var needsZoneSave = false

        for failed in sent.failedRecordSaves {
            let recordID = failed.record.recordID
            switch failed.error.code {
            case .serverRecordChanged:
                if let serverRecord = failed.error.serverRecord,
                   let serverEntry = RecipeCloudRecordCodec.decodeEntry(from: serverRecord) {
                    let mutation = store.resolveServerConflict(id: serverEntry.id, serverEntry: serverEntry)
                    didMutateStore = true
                    for id in mutation.savedIDs {
                        retryChanges.append(.saveRecord(RecipeCloudRecordCodec.recordID(for: id)))
                    }
                }

            case .zoneNotFound:
                needsZoneSave = true
                if let id = RecipeCloudRecordCodec.uuid(from: recordID) {
                    store.clearSystemFields(for: id)
                }
                retryChanges.append(.saveRecord(recordID))

            case .unknownItem:
                if let id = RecipeCloudRecordCodec.uuid(from: recordID) {
                    store.clearSystemFields(for: id)
                    retryChanges.append(.saveRecord(recordID))
                }

            case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                hadErrorInCurrentCycle = true
                handleSyncError(failed.error)

            default:
                hadErrorInCurrentCycle = true
                handleSyncError(failed.error)
            }
        }

        if needsZoneSave {
            syncEngine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: RecipeCloudRecordCodec.zoneID))
            ])
        }
        if !retryChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: retryChanges)
        }
        if didMutateStore {
            onStoreChanged?()
        }
    }

    private func handleSyncError(_ error: Error) {
        if let ckError = error as? CKError, ckError.code == .notAuthenticated {
            status = .accountUnavailable(.noAccount)
        } else {
            status = .error(Self.conciseErrorMessage(for: error))
        }
        onLog?("iCloud sync error: \(error.localizedDescription)")
    }

    // MARK: - Engine State Persistence

    private func loadEngineState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: store.engineStateURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func saveEngineState(_ serialization: CKSyncEngine.State.Serialization) {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(serialization) {
            try? data.write(to: store.engineStateURL, options: .atomic)
        }
    }

    private func removeEngineStateFile() {
        try? FileManager.default.removeItem(at: store.engineStateURL)
    }

    // MARK: - Safety & Formatting

    private static func canInitializeCloudKit(containerIdentifier: String) -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let raw = SecTaskCopyValueForEntitlement(
                task,
                "com.apple.developer.icloud-container-identifiers" as CFString,
                nil
              ),
              let containers = raw as? [String] else {
            return false
        }
        return containers.contains(containerIdentifier)
        #else
        return true
        #endif
    }

    private static func conciseErrorMessage(for error: Error) -> String {
        guard let ckError = error as? CKError else {
            return error.localizedDescription
        }
        switch ckError.code {
        case .networkUnavailable, .networkFailure:
            return String(localized: "Offline")
        case .notAuthenticated:
            return String(localized: "Sign in to iCloud")
        case .quotaExceeded:
            return String(localized: "iCloud Storage Full")
        case .serviceUnavailable, .zoneBusy, .requestRateLimited:
            return String(localized: "iCloud Busy")
        default:
            return String(localized: "Sync Failed")
        }
    }
}

// MARK: - Nonisolated CKSyncEngineDelegate Bridge

private nonisolated final class EngineDelegateProxy: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    private weak var service: CloudKitRecipeSyncService?

    init(service: CloudKitRecipeSyncService) {
        self.service = service
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await MainActor.run {
            service?.handleEngineEvent(event, syncEngine: syncEngine)
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await service?.nextRecordZoneChangeBatch(context, syncEngine: syncEngine)
    }
}
