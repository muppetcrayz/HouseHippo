import Foundation
import CoreData
import CloudKit
import Combine
import CryptoKit

/// One SQLite row per task or preference. Core Data handles the offline change log,
/// CloudKit merges/deletions, and the owner's private and participant's shared stores.
@MainActor final class CloudStore: ObservableObject {
    static let shared = CloudStore(directory: HouseHippoRuntime.storeDirectory,
                                   cloudEnabled: !HouseHippoRuntime.isUITesting,
                                   defaults: HouseHippoRuntime.defaults,
                                   legacyDefaults: HouseHippoRuntime.isUITesting ? nil : UserDefaults(suiteName: "com.sageturner.HouseHippo"))
    static let containerID = "iCloud.com.danturner.HouseHippo"
    let container: NSPersistentCloudKitContainer
    @Published private(set) var status = "Connecting to iCloud…"
    @Published private(set) var lastSync: Date?
    @Published private(set) var revision = 0
    private(set) var loadError: Error?
    private(set) var cloudEnabled: Bool
    private var migrating = false
    private var migrationRows: [String: [NSManagedObject]] = [:]
    private var migrationHome: NSManagedObject?
    private var activeEvents: Set<UUID> = []
    private var activeImports: Set<UUID> = []
    private var completedImports = 0
    private var remoteRefresh: Task<Void, Never>?
    private var hasPendingRemoteChanges = false
    private var syncErrors: [String: String] = [:]
    private var observers: [NSObjectProtocol] = []
    private let defaults: UserDefaults
    private let legacyDefaults: UserDefaults?
    private var context: NSManagedObjectContext { container.viewContext }
    private var privateStore: NSPersistentStore? { container.persistentStoreCoordinator.persistentStores.first { $0.url?.lastPathComponent == "Private.sqlite" } }
    private var sharedStore: NSPersistentStore? { container.persistentStoreCoordinator.persistentStores.first { $0.url?.lastPathComponent == "Shared.sqlite" } }

    init(directory: URL? = nil, cloudEnabled: Bool = true, defaults: UserDefaults = .standard, legacyDefaults: UserDefaults? = UserDefaults(suiteName: "com.sageturner.HouseHippo")) {
        self.defaults = defaults
        self.legacyDefaults = legacyDefaults
        self.cloudEnabled = cloudEnabled
        container = NSPersistentCloudKitContainer(name: "HouseHippo", managedObjectModel: Self.model())
        do {
            let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("HouseHippo", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            container.persistentStoreDescriptions = ["Private", "Shared"].map { name in
                let description = NSPersistentStoreDescription(url: base.appendingPathComponent(name + ".sqlite"))
                description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
                description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)
                if cloudEnabled {
                    let options = NSPersistentCloudKitContainerOptions(containerIdentifier: Self.containerID)
                    options.databaseScope = name == "Private" ? .private : .shared
                    description.cloudKitContainerOptions = options
                }
                return description
            }
            container.loadPersistentStores { [weak self] _, error in
                if let error { self?.loadError = error }
            }
            context.automaticallyMergesChangesFromParent = true
            context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            context.transactionAuthor = "HouseHippo"
            if let loadError { throw loadError }
            status = cloudEnabled ? "Waiting for iCloud…" : "Local storage · iCloud disabled for this build"
            try migrateLegacyData()
            try initializeHouseholdConfiguration()
        } catch { loadError = error; status = "Storage unavailable: " + error.localizedDescription }
        observers.append(NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: container.persistentStoreCoordinator, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // CloudKit metadata/export bookkeeping can also trigger this notification.
                // Batch notifications and let readers publish only actual data differences.
                self.queueRemoteRefresh()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: container, queue: .main) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return }
            Task { @MainActor in
                guard let self else { return }
                let operation = event.storeIdentifier + "." + String(event.type.rawValue)
                if event.endDate == nil {
                    self.activeEvents.insert(event.identifier)
                    if event.type == .import { self.activeImports.insert(event.identifier) }
                } else {
                    self.activeEvents.remove(event.identifier)
                    if event.type == .import {
                        self.activeImports.remove(event.identifier)
                        self.completedImports += 1
                        self.queueRemoteRefresh()
                    }
                    if let error = event.error {
                        let phase: String
                        switch event.type {
                        case .setup: phase = "Setup"
                        case .import: phase = "Download"
                        case .export: phase = "Upload"
                        @unknown default: phase = "Sync"
                        }
                        self.syncErrors[operation] = phase + ": " + Self.cloudErrorDescription(error)
                    }
                    else if event.succeeded {
                        self.syncErrors.removeValue(forKey: operation)
                        if event.type != .setup { self.lastSync = event.endDate }
                    }
                }
                if !self.syncErrors.isEmpty { self.status = "iCloud needs attention: " + Set(self.syncErrors.values).sorted().joined(separator: "\n") }
                else if !self.activeEvents.isEmpty { self.status = "Syncing with iCloud…" }
                else { self.status = self.lastSync == nil ? "iCloud connected · waiting for first sync" : "Up to date with iCloud" }
            }
        })
    }

    /// Waits while CloudKit downloads changes, such as during a background refresh.
    /// Returns once an import finishes, or after `grace` if no sync activity starts.
    func waitForImport(grace: Duration = .seconds(3), timeout: Duration = .seconds(25)) async {
        guard cloudEnabled, loadError == nil else { return }
        let startingImports = completedImports
        let clock = ContinuousClock()
        let graceEnd = clock.now + grace, deadline = clock.now + timeout
        while clock.now < deadline, !Task.isCancelled {
            let imported = completedImports > startingImports
            if imported && activeImports.isEmpty { return }
            if !imported && activeEvents.isEmpty && clock.now >= graceEnd { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func queueRemoteRefresh() {
        hasPendingRemoteChanges = true
        remoteRefresh?.cancel()
        remoteRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.activeImports.isEmpty, self.hasPendingRemoteChanges else { return }
            self.hasPendingRemoteChanges = false
            // Core Data merges imported changes; do not refault every object or write records back.
            self.revision += 1
        }
    }

    static func model() -> NSManagedObjectModel {
        func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
            let value = NSAttributeDescription(); value.name = name; value.attributeType = type; value.isOptional = true; return value
        }
        let home = NSEntityDescription(); home.name = "HHHousehold"; home.managedObjectClassName = "NSManagedObject"
        let entry = NSEntityDescription(); entry.name = "HHEntry"; entry.managedObjectClassName = "NSManagedObject"
        let children = NSRelationshipDescription(); children.name = "entries"; children.destinationEntity = entry; children.minCount = 0; children.maxCount = 0; children.isOptional = true; children.deleteRule = .cascadeDeleteRule
        let parent = NSRelationshipDescription(); parent.name = "household"; parent.destinationEntity = home; parent.minCount = 0; parent.maxCount = 1; parent.isOptional = true; parent.deleteRule = .nullifyDeleteRule
        children.inverseRelationship = parent; parent.inverseRelationship = children
        home.properties = [attribute("id", .stringAttributeType), attribute("createdAt", .dateAttributeType), children]
        entry.properties = [attribute("key", .stringAttributeType), attribute("data", .binaryDataAttributeType), attribute("modifiedAt", .dateAttributeType), parent]
        let model = NSManagedObjectModel(); model.entities = [home, entry]; model.versionIdentifiers = ["HouseHippoV1"]; return model
    }

    private func fetch(_ entity: String) throws -> [NSManagedObject] {
        if let loadError { throw loadError }
        return try context.fetch(NSFetchRequest<NSManagedObject>(entityName: entity))
    }
    private func entries(prefix: String) throws -> [NSManagedObject] {
        if let loadError { throw loadError }
        let request = NSFetchRequest<NSManagedObject>(entityName: "HHEntry")
        request.predicate = NSPredicate(format: "key BEGINSWITH %@", prefix)
        request.returnsObjectsAsFaults = false
        return try context.fetch(request)
    }
    private func rows(for key: String) throws -> [NSManagedObject] {
        if migrating { return migrationRows[key] ?? [] }
        if let loadError { throw loadError }
        let request = NSFetchRequest<NSManagedObject>(entityName: "HHEntry")
        request.predicate = key == HouseholdConfiguration.key
            ? NSPredicate(format: "key == %@ AND household == %@", key, try root())
            : NSPredicate(format: "key == %@", key)
        request.sortDescriptors = [NSSortDescriptor(key: "modifiedAt", ascending: false)]
        return try context.fetch(request)
    }
    private func root() throws -> NSManagedObject {
        if migrating, let migrationHome { return migrationHome }
        let homes = try fetch("HHHousehold").sorted { ($0.value(forKey: "createdAt") as? Date ?? .distantPast) < ($1.value(forKey: "createdAt") as? Date ?? .distantPast) }
        if let shared = homes.first(where: { $0.objectID.persistentStore == sharedStore }), sharedStore != nil { return shared }
        if let existing = homes.first { return existing }
        guard let store = privateStore else { throw CocoaError(.persistentStoreOperation) }
        let home = NSEntityDescription.insertNewObject(forEntityName: "HHHousehold", into: context)
        home.setValue(UUID().uuidString, forKey: "id"); home.setValue(Date(), forKey: "createdAt"); context.assign(home, to: store)
        return home
    }
    func read(_ key: String) throws -> Data? { try rows(for: key).first?.value(forKey: "data") as? Data }
    func put(_ data: Data, key: String) throws {
        // Do not replace a household snapshot: update only the individual entry that changed.
        let existing = try rows(for: key)
        let row: NSManagedObject
        if let first = existing.first { row = first }
        else {
            let home = try root()
            if migrating { migrationHome = home }
            row = NSEntityDescription.insertNewObject(forEntityName: "HHEntry", into: context)
            context.assign(row, to: home.objectID.persistentStore!)
            row.setValue(home, forKey: "household"); row.setValue(key, forKey: "key")
            if migrating { migrationRows[key] = [row] }
        }
        guard row.value(forKey: "data") as? Data != data else { return }
        row.setValue(data, forKey: "data"); row.setValue(Date(), forKey: "modifiedAt")
        if !migrating { try context.save(); revision += 1 }
    }
    func save(_ task: Reminder) throws {
        guard try read("retired.task." + task.id.uuidString) == nil else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(task), key: "task." + task.id.uuidString)
    }
    func saveAll(_ tasks: [Reminder]) throws {
        try beginBatch()
        defer { endBatch() }
        do { for task in tasks { try save(task) }; try context.save(); revision += 1 }
        catch { context.rollback(); throw error }
    }
    private func beginBatch() throws {
        let rows = try fetch("HHEntry").sorted { ($0.value(forKey: "modifiedAt") as? Date ?? .distantPast) > ($1.value(forKey: "modifiedAt") as? Date ?? .distantPast) }
        migrationRows = Dictionary(grouping: rows, by: { $0.value(forKey: "key") as? String ?? "" })
        migrating = true
    }
    private func endBatch() { migrating = false; migrationRows = [:]; migrationHome = nil }
    func delete(_ task: Reminder) throws {
        var deleted = task
        deleted.deletedAt = Date()
        try save(deleted)
    }
    /// A synced completion is removed locally, never sent to Reminders as a deletion.
    /// Keep only an ID marker so a stale device/import cannot resurrect the task payload.
    func retireCompletedTask(_ task: Reminder) throws {
        guard task.canRetireCompletion, !task.isNotification, task.deletedAt == nil else { return }
        do {
            let markerKey = "retired.task." + task.id.uuidString
            if try rows(for: markerKey).isEmpty {
                let home = try root()
                let marker = NSEntityDescription.insertNewObject(forEntityName: "HHEntry", into: context)
                context.assign(marker, to: home.objectID.persistentStore!)
                marker.setValue(home, forKey: "household")
                marker.setValue(markerKey, forKey: "key")
                marker.setValue(Data([1]), forKey: "data")
                marker.setValue(Date(), forKey: "modifiedAt")
            }
            for row in try rows(for: "task." + task.id.uuidString) { context.delete(row) }
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }
    func tasks(includeDeleted: Bool = false) throws -> [Reminder] {
        let retired = Set(try entries(prefix: "retired.task.").compactMap { $0.value(forKey: "key") as? String })
        var latest: [String: NSManagedObject] = [:]
        for row in try entries(prefix: "task.") {
            guard let key = row.value(forKey: "key") as? String, key.hasPrefix("task."), !retired.contains("retired." + key) else { continue }
            if let old = latest[key], (old.value(forKey: "modifiedAt") as? Date ?? .distantPast) >= (row.value(forKey: "modifiedAt") as? Date ?? .distantPast) { continue }
            latest[key] = row
        }
        let decoded: [Reminder] = try latest.values.compactMap { row in
            guard let data = row.value(forKey: "data") as? Data else { return nil }
            return try JSONDecoder().decode(Reminder.self, from: data)
        }
        return decoded.filter { includeDeleted || $0.deletedAt == nil }.sorted(by: Reminder.orderedBefore)
    }
    func notes(includeHidden: Bool = false) throws -> [HouseNote] {
        var latest: [String: NSManagedObject] = [:]
        for row in try entries(prefix: "note.") {
            guard let key = row.value(forKey: "key") as? String, key.hasPrefix("note.") else { continue }
            if let existing = latest[key], (existing.value(forKey: "modifiedAt") as? Date ?? .distantPast) >= (row.value(forKey: "modifiedAt") as? Date ?? .distantPast) { continue }
            latest[key] = row
        }
        let result: [HouseNote] = try latest.values.compactMap { row in
            guard let data = row.value(forKey: "data") as? Data else { return nil }
            return try JSONDecoder().decode(HouseNote.self, from: data)
        }
        return result.filter { includeHidden || ($0.archived != true && $0.deletedAt == nil) }.sorted {
            let order = $0.displayTitle.localizedStandardCompare($1.displayTitle)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func note(id: UUID) throws -> HouseNote? {
        guard let data = try read("note." + id.uuidString) else { return nil }
        return try JSONDecoder().decode(HouseNote.self, from: data)
    }
    func saveNote(_ note: HouseNote) throws {
        if let existing = try self.note(id: note.id), existing.deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 3, userInfo: [NSLocalizedDescriptionKey: "This note was deleted. Create a new note to save this text."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(note), key: "note." + note.id.uuidString)
    }
    static func appleNoteID(sourceID: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("Apple Notes\0" + sourceID).utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
    func importAppleNotes(_ records: [AppleNoteImportRecord]) throws -> AppleNoteImportResult {
        var result = AppleNoteImportResult()
        try beginBatch()
        defer { endBatch() }
        do {
            for record in records {
                guard record.canImport else { result.unreadable += 1; continue }
                let generation = try read("househippo.notebookImportGeneration").flatMap { String(data: $0, encoding: .utf8) }
                let id = Self.appleNoteID(sourceID: generation.map { record.id + "\0" + $0 } ?? record.id)
                // Include deleted/archived notes when checking duplicates: importing again must never resurrect or overwrite them.
                if try note(id: id) != nil { result.alreadyImported += 1; continue }
                var note = HouseNote(id: id, title: record.title, body: record.body)
                note.paragraphs = record.paragraphs
                note.appleNotesSourceID = record.id
                note.appleNotesOriginalHTML = record.html
                note.appleNotesFolder = record.folder
                note.appleNotesAttachmentCount = record.attachments
                try saveNote(note)
                result.imported += 1
                if record.attachments > 0 { result.withAttachments += 1 }
            }
            if context.hasChanges { try context.save(); revision += 1 }
            return result
        } catch { context.rollback(); throw error }
    }

    /// Keep tombstones so stale editors cannot restore cleared notes. A new import
    /// generation lets the user deliberately copy the same Apple sources again.
    func resetNotebook() throws {
        try beginBatch()
        defer { endBatch() }
        do {
            // Resolve legacy links before hiding their source notes.
            for var task in try tasks() where task.linkedNoteID != nil {
                try migrateTaskNote(&task)
                try save(task)
            }
            for var note in try notes(includeHidden: true) where note.deletedAt == nil {
                note.deletedAt = Date()
                note.archived = true
                try saveNote(note)
            }
            try put(Data(UUID().uuidString.utf8), key: "househippo.notebookImportGeneration")
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }

    func saveNoteFromApple(_ note: HouseNote) throws {
        // Used only by a resolved sync operation; can restore a deletion after the user chose Apple's version.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(note), key: "note." + note.id.uuidString)
    }

    func migrateTaskNote(_ task: inout Reminder) throws {
        // An explicit empty value is an intentional cleared note. Never refill it
        // from a recovery copy or from a later edit to an old shared note.
        if task.taskNote != nil {
            task.linkedNoteID = nil
            task.notesMigrationVersion = 3
            return
        }
        if let id = task.linkedNoteID {
            // CloudKit may deliver a task before its old note. Preserve the link
            // internally until its text arrives, rather than losing that text.
            guard let existing = try note(id: id) else { return }
            task.taskNote = existing.deletedAt == nil ? existing.body : ""
        } else {
            // Version 2 deliberately left imported Reminders notes unlinked.
            task.taskNote = task.notesMigrationVersion == nil ? task.notes : ""
        }
        task.linkedNoteID = nil
        task.notesMigrationVersion = 3
    }
    func deleteNote(id: UUID) throws {
        guard var note = try note(id: id), note.deletedAt == nil else { return }
        try beginBatch()
        defer { endBatch() }
        do {
            note.deletedAt = Date()
            note.archived = true
            try saveNote(note) // A retained tombstone prevents old migrations or stale editors from resurrecting it.
            for var task in try tasks() where task.linkedNoteID == id {
                task.linkedNoteID = nil
                task.notesMigrationVersion = 2
                try save(task)
            }
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }
    // Separate update entries preserve independent additions from different devices.
    private func waitingValues<T: Decodable>(_ type: T.Type, prefix: String) throws -> [T] {
        var latest: [String: NSManagedObject] = [:]
        for row in try entries(prefix: prefix) {
            guard let key = row.value(forKey: "key") as? String else { continue }
            if let old = latest[key], (old.value(forKey: "modifiedAt") as? Date ?? .distantPast) >= (row.value(forKey: "modifiedAt") as? Date ?? .distantPast) { continue }
            latest[key] = row
        }
        return try latest.values.compactMap {
            guard let data = $0.value(forKey: "data") as? Data else { return nil }
            return try JSONDecoder().decode(type, from: data)
        }
    }
    /// Every live Waiting For update, across records, for household search.
    func allWaitingUpdates() throws -> [WaitingUpdate] {
        try waitingValues(WaitingUpdate.self, prefix: "waiting.update.").filter { $0.deletedAt == nil }
    }
    /// Every live inventory record, across collections, for household search.
    func allInventoryRecords() throws -> [InventoryRecord] {
        try waitingValues(InventoryRecord.self, prefix: "inventory.record.").filter { $0.deletedAt == nil }
    }
    /// Every planned dinner with text, keyed by the calendar day in its storage key.
    func plannedDinners(calendar: Calendar = .current) throws -> [(date: Date, text: String)] {
        let prefix = "househippo.dinnerDate."
        var latest: [String: NSManagedObject] = [:]
        for row in try entries(prefix: prefix) {
            guard let key = row.value(forKey: "key") as? String else { continue }
            if let old = latest[key], (old.value(forKey: "modifiedAt") as? Date ?? .distantPast) >= (row.value(forKey: "modifiedAt") as? Date ?? .distantPast) { continue }
            latest[key] = row
        }
        return latest.compactMap { key, row in
            let parts = key.dropFirst(prefix.count).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  let data = row.value(forKey: "data") as? Data,
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (date, text)
        }.sorted { $0.date < $1.date }
    }
    func inboxCaptures() throws -> [InboxCapture] {
        try waitingValues(InboxCapture.self, prefix: "inbox.capture.").filter(\.isPending)
            .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
    }
    func saveInboxCapture(_ capture: InboxCapture) throws {
        let key = "inbox.capture." + capture.id.uuidString
        if let data = try read(key), !(try JSONDecoder().decode(InboxCapture.self, from: data)).isPending {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This inbox item has already been processed or deleted."])
        }
        guard !capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "Enter something to capture."])
        }
        try put(JSONEncoder().encode(capture), key: key)
    }
    func convertInboxCapture(_ original: InboxCapture, text: String, to destination: InboxCapture.Destination, owner: Reminder.Owner = .shared) throws {
        guard let data = try read("inbox.capture." + original.id.uuidString),
              let current = try? JSONDecoder().decode(InboxCapture.self, from: data), current.isPending, current == original else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This inbox item changed or was already processed. Reopen it and try again."])
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "Enter text before converting this item."])
        }
        let title = InboxCapture(text: value).title
        try beginBatch()
        defer { endBatch() }
        do {
            switch destination {
            case .task:
                var task = Reminder(id: original.id, title: title, message: "", date: Date(), frequency: .anytime)
                task.kind = .task; task.hasDueDate = false; task.owner = owner
                task.list = owner == .shared ? "One-off general tasks" : "One-off personal tasks"
                task.taskNote = value == title ? nil : value
                try save(task)
            case .note:
                try saveNote(HouseNote(id: original.id, title: title, body: value))
            case .grocery:
                try saveGrocery(GroceryItem(id: original.id, name: value))
            case .waiting:
                let record = WaitingRecord(id: original.id, title: title)
                try saveWaitingRecord(record)
                if value != title { try saveWaitingUpdate(WaitingUpdate(id: original.id, recordID: record.id, text: value)) }
            }
            var processed = current
            processed.text = value; processed.processedAt = Date()
            try saveInboxCapture(processed)
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }
    func checklists() throws -> [HouseholdChecklist] {
        try waitingValues(HouseholdChecklist.self, prefix: "checklist.")
            .filter { $0.deletedAt == nil }.sorted { $0.createdAt > $1.createdAt }
    }
    func saveChecklist(_ checklist: HouseholdChecklist) throws {
        let key = "checklist." + checklist.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(HouseholdChecklist.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This checklist was deleted."])
        }
        try put(JSONEncoder().encode(checklist), key: key)
    }
    func setChecklistItem(_ itemID: UUID, completed: Bool, checklistID: UUID) throws {
        guard var checklist = try checklists().first(where: { $0.id == checklistID }),
              !checklist.isTemplate, let index = checklist.items.firstIndex(where: { $0.id == itemID }) else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This checklist item is no longer available."])
        }
        checklist.items[index].completed = completed
        try saveChecklist(checklist)
    }
    func waitingRecords(includeResolved: Bool = false) throws -> [WaitingRecord] {
        try waitingValues(WaitingRecord.self, prefix: "waiting.record.").filter { $0.deletedAt == nil && (includeResolved || $0.resolvedAt == nil) }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func waitingUpdates(for id: UUID) throws -> [WaitingUpdate] {
        try waitingValues(WaitingUpdate.self, prefix: "waiting.update.").filter { $0.recordID == id && $0.deletedAt == nil }.sorted {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date
        }
    }
    /// Commit the destination and source tombstone together so a failed save cannot lose the task.
    func convertToWaitingFor(_ task: Reminder) throws {
        guard let current = try tasks().first(where: { $0.id == task.id }),
              current.isFlexibleTask, !current.completed, task.isFlexibleTask, !task.completed else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This flexible task is no longer available for conversion."])
        }
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "Enter a title before converting this task."])
        }
        try beginBatch()
        defer { endBatch() }
        do {
            var source = task
            try migrateTaskNote(&source)
            guard source.linkedNoteID == nil else {
                throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "The task’s notes have not downloaded yet. Try again once they are available."])
            }
            let record = WaitingRecord(id: source.id, title: title)
            try saveWaitingRecord(record)
            let text = (source.taskNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                try saveWaitingUpdate(WaitingUpdate(id: source.id, recordID: record.id, text: text, date: record.createdAt))
            }
            source.deletedAt = record.createdAt
            try save(source)
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }

    func saveWaitingRecord(_ record: WaitingRecord) throws {
        let key = "waiting.record." + record.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(WaitingRecord.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This Waiting For record was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(record), key: key)
    }
    func saveWaitingUpdate(_ update: WaitingUpdate) throws {
        guard let data = try read("waiting.record." + update.recordID.uuidString),
              try JSONDecoder().decode(WaitingRecord.self, from: data).deletedAt == nil else {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This Waiting For record is no longer available."])
        }
        let key = "waiting.update." + update.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(WaitingUpdate.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 7, userInfo: [NSLocalizedDescriptionKey: "This update was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(update), key: key)
    }

    func borrowedItems() throws -> [BorrowedItem] {
        try waitingValues(BorrowedItem.self, prefix: "borrowing.item.").filter { $0.deletedAt == nil }.sorted {
            let personOrder = $0.person.localizedStandardCompare($1.person)
            if personOrder != .orderedSame { return personOrder == .orderedAscending }
            let itemOrder = $0.item.localizedStandardCompare($1.item)
            return itemOrder == .orderedSame ? $0.id.uuidString < $1.id.uuidString : itemOrder == .orderedAscending
        }
    }
    func saveBorrowedItem(_ item: BorrowedItem) throws {
        let key = "borrowing.item." + item.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(BorrowedItem.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 8, userInfo: [NSLocalizedDescriptionKey: "This borrowing or lending record was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(item), key: key)
    }

    private func allMoneyEntries() throws -> [MoneyEntry] {
        MoneyEntry.ordered(try waitingValues(MoneyEntry.self, prefix: "borrowing.money.").filter { $0.deletedAt == nil })
    }
    func moneyEntries() throws -> [MoneyEntry] {
        try allMoneyEntries().filter { !$0.isPlannedPayment }
    }
    func budgetedMoneyPayments() throws -> [MoneyEntry] {
        try allMoneyEntries().filter { $0.budgetDay != nil }
    }
    func saveBudgetedMoneyPayment(_ payment: MoneyEntry, replacing original: MoneyEntry? = nil) throws {
        let entries = try allMoneyEntries()
        guard entries.first(where: { $0.id == payment.id }) == original else {
            throw NSError(domain: "HouseHippo", code: 1, userInfo: [NSLocalizedDescriptionKey: "This payment changed. Reopen it and try again."])
        }
        if payment.deletedAt == nil {
            let others = entries.filter { $0.person == payment.person && $0.id != payment.id }
            let balance = MoneyEntry.balance(others.filter { !$0.isPlannedPayment })
            let reserved = payment.isPlannedPayment
                ? MoneyEntry.balance(others.filter(\.isPlannedPayment)) : 0
            guard payment.cents > 0, balance < 0, payment.cents <= -balance - reserved else {
                throw NSError(domain: "HouseHippo", code: 1, userInfo: [NSLocalizedDescriptionKey: "This payment exceeds the available amount owed in Finances."])
            }
        }
        try saveMoneyEntry(payment)
    }
    func saveMoneyEntry(_ entry: MoneyEntry) throws {
        let key = "borrowing.money." + entry.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(MoneyEntry.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 8, userInfo: [NSLocalizedDescriptionKey: "This money entry was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(entry), key: key)
    }

    func debts() throws -> [Debt] {
        try waitingValues(Debt.self, prefix: "payment.debt.").sorted {
            if $0.balance != $1.balance { return $0.balance < $1.balance }
            let titleOrder = $0.title.localizedStandardCompare($1.title)
            return titleOrder == .orderedSame ? $0.id.uuidString < $1.id.uuidString : titleOrder == .orderedAscending
        }
    }
    func saveDebt(_ debt: Debt) throws {
        let key = "payment.debt." + debt.id.uuidString
        if let data = try read(key) {
            let current = try JSONDecoder().decode(Debt.self, from: data)
            guard debt.history.starts(with: current.history) else {
                throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This debt has a newer balance update. Close and reopen it before saving."])
            }
        }
        try put(JSONEncoder().encode(debt), key: key)
    }

    func paymentsDue() throws -> [PaymentDue] {
        try waitingValues(PaymentDue.self, prefix: "payment.due.").filter { $0.deletedAt == nil }.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
    func savePaymentDue(_ payment: PaymentDue) throws {
        let key = "payment.due." + payment.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(PaymentDue.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This payment was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(payment), key: key)
    }

    /// Track one occurrence independently of the recurring schedule.
    func setRecurringBillUnpaid(_ bill: RecurringBill, on date: Date, unpaid: Bool) throws {
        let day = MoneyEntry.dayString(date)
        let existing = try paymentsDue().first { $0.recurringBillID == bill.id && $0.day == day }
        guard existing != nil || unpaid else { return }
        var payment = existing ?? PaymentDue(recurringBillID: bill.id, title: bill.title, cents: bill.cents, day: day, notes: bill.notes)
        payment.paidAt = unpaid ? nil : Date()
        payment.explicitlyPaid = nil
        payment.paidBudgetStartDay = nil
        try savePaymentDue(payment)
    }

    func recurringBills(includeDeleted: Bool = false) throws -> [RecurringBill] {
        try waitingValues(RecurringBill.self, prefix: "payment.recurring.").filter { includeDeleted || $0.deletedAt == nil }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    func saveRecurringBill(_ bill: RecurringBill) throws {
        let key = "payment.recurring." + bill.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(RecurringBill.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This recurring bill was deleted."])
        }
        try put(JSONEncoder().encode(bill), key: key)
    }
    /// Save an import on Core Data's private queue as one transaction and one UI refresh.
    func importRecurringBills(_ bills: [RecurringBill]) async throws -> Int {
        if let loadError { throw loadError }
        guard !bills.isEmpty else { return 0 }
        let home = try root()
        if context.hasChanges { try context.save() }
        let homeID = home.objectID
        let background = container.newBackgroundContext()
        background.transactionAuthor = "HouseHippo"
        let inserted: [NSManagedObjectID] = try await background.perform {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "HHEntry")
                request.predicate = NSPredicate(format: "key BEGINSWITH %@", "payment.recurring.")
                let existing = try background.fetch(request)
                var known = Set<String>()
                for row in existing {
                    guard let data = row.value(forKey: "data") as? Data else { continue }
                    if let uid = try JSONDecoder().decode(RecurringBill.self, from: data).sourceUID { known.insert(uid) }
                }
                let home = try background.existingObject(with: homeID)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                var rows: [NSManagedObject] = []
                for bill in bills {
                    guard let uid = bill.sourceUID, !uid.isEmpty, bill.cents > 0, bill.deletedAt == nil else { throw CocoaError(.validationMissingMandatoryProperty) }
                    guard known.insert(uid).inserted else { continue }
                    let row = NSEntityDescription.insertNewObject(forEntityName: "HHEntry", into: background)
                    background.assign(row, to: home.objectID.persistentStore!)
                    row.setValue(home, forKey: "household")
                    row.setValue("payment.recurring." + bill.id.uuidString, forKey: "key")
                    row.setValue(try encoder.encode(bill), forKey: "data")
                    row.setValue(Date(), forKey: "modifiedAt")
                    rows.append(row)
                }
                if background.hasChanges { try background.save() }
                return rows.map(\.objectID)
            } catch { background.rollback(); throw error }
        }
        if !inserted.isEmpty {
            NSManagedObjectContext.mergeChanges(fromRemoteContextSave: [NSInsertedObjectsKey: inserted], into: [context])
            revision += 1
        }
        return inserted.count
    }

    private func initializeHouseholdConfiguration() throws {
        if try read(HouseholdConfiguration.key) == nil {
            // Existing rows identify an installed household; empty stores start neutral.
            let settings: HouseholdConfiguration = try fetch("HHEntry").isEmpty ? HouseholdConfiguration() : .legacy
            try saveHouseholdConfiguration(settings)
            if try paydayAnchor() == nil {
                try savePaydayAnchor(settings == .legacy ? "2026-11-27" : MoneyEntry.dayString(Date()))
                for row in try rows(for: "payment.payday") { row.setValue(Date.distantPast, forKey: "modifiedAt") }
            }
            // Bootstrap values must never outrank a real configuration arriving from a backup or iCloud.
            for row in try rows(for: HouseholdConfiguration.key) { row.setValue(Date.distantPast, forKey: "modifiedAt") }
            try context.save()
        }
        refreshHouseholdConfigurationCache()
    }
    func householdConfiguration() throws -> HouseholdConfiguration {
        let settings = try read(HouseholdConfiguration.key).map { try JSONDecoder().decode(HouseholdConfiguration.self, from: $0) } ?? HouseholdConfiguration()
        guard settings.isValid else { throw CocoaError(.validationInvalidDate) }
        return settings
    }
    func saveHouseholdConfiguration(_ settings: HouseholdConfiguration) throws {
        guard settings.isValid else {
            throw NSError(domain: "HouseHippo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Use distinct nonempty names, valid paycheck amounts, a budget end after its start, and at least one working day."])
        }
        try put(JSONEncoder().encode(settings), key: HouseholdConfiguration.key)
        refreshHouseholdConfigurationCache()
    }
    func refreshHouseholdConfigurationCache() {
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(householdConfiguration())
            if defaults.data(forKey: HouseholdConfiguration.cacheKey) != data { defaults.set(data, forKey: HouseholdConfiguration.cacheKey) }
        } catch { report(error) }
    }
    func newPayPeriodBudget(startDay: String) throws -> PayPeriodBudget {
        PayPeriodBudget(startDay: startDay, usesDefaultInvestment: true, usesDefaultSavings: true, usesDefaultAdditionalDebt: true)
            .applyingAllocationDefaults(try householdConfiguration())
    }

    func paydayAnchor() throws -> String? {
        try read("payment.payday").map { try JSONDecoder().decode(String.self, from: $0) }
    }
    func savePaydayAnchor(_ day: String) throws { try put(JSONEncoder().encode(day), key: "payment.payday") }

    func payPeriodDays() throws -> Int {
        let days = try read("payment.periodDays").map { try JSONDecoder().decode(Int.self, from: $0) } ?? 14
        return max(1, min(366, days))
    }
    func savePayPeriodDays(_ days: Int) throws {
        guard (1...366).contains(days) else { throw CocoaError(.validationNumberTooSmall) }
        try put(JSONEncoder().encode(days), key: "payment.periodDays")
    }

    func payScheduleChanges() throws -> [PayScheduleChange] {
        try read("payment.scheduleChanges").map { try JSONDecoder().decode([PayScheduleChange].self, from: $0) } ?? []
    }
    func savePayScheduleChange(_ change: PayScheduleChange) throws {
        guard (1...366).contains(change.days) else { throw CocoaError(.validationNumberTooSmall) }
        var changes = try payScheduleChanges().filter { $0.startDay != change.startDay }
        changes.append(change)
        try put(JSONEncoder().encode(changes.sorted { $0.startDay < $1.startDay }), key: "payment.scheduleChanges")
    }
    func deletePayScheduleChange(startDay: String) throws {
        let changes = try payScheduleChanges()
        let remaining = changes.filter { $0.startDay != startDay }
        guard remaining.count != changes.count else { return }
        try put(JSONEncoder().encode(remaining), key: "payment.scheduleChanges")
    }
    func savedPayPeriodBudgets() throws -> [PayPeriodBudget] {
        let budgets = try waitingValues(PayPeriodBudget.self, prefix: "payment.budget.")
        guard budgets.contains(where: \.usesAllocationDefaults) else { return budgets }
        let configuration = try householdConfiguration()
        return budgets.map { $0.applyingAllocationDefaults(configuration) }
    }

    func payPeriodBudget(startDay: String) throws -> PayPeriodBudget? {
        guard let data = try read("payment.budget." + startDay) else { return nil }
        let budget = try JSONDecoder().decode(PayPeriodBudget.self, from: data)
        guard budget.usesAllocationDefaults else { return budget }
        return budget.applyingAllocationDefaults(try householdConfiguration())
    }
    func savePayPeriodBudget(_ budget: PayPeriodBudget) throws {
        try put(JSONEncoder().encode(budget), key: "payment.budget." + budget.startDay)
    }

    func lastTimeEntries() throws -> [LastTimeEntry] {
        try waitingValues(LastTimeEntry.self, prefix: "lasttime.entry.").filter { $0.deletedAt == nil }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func saveLastTimeEntry(_ entry: LastTimeEntry) throws {
        let key = "lasttime.entry." + entry.id.uuidString
        if let data = try read(key), try JSONDecoder().decode(LastTimeEntry.self, from: data).deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 9, userInfo: [NSLocalizedDescriptionKey: "This Last Time entry was deleted."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(entry), key: key)
    }

    func inventoryCollections() throws -> [InventoryCollection] {
        try waitingValues(InventoryCollection.self, prefix: "inventory.collection.").filter { $0.deletedAt == nil }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func inventoryRecords(for id: UUID) throws -> [InventoryRecord] {
        let collection = try read("inventory.collection." + id.uuidString).map { try JSONDecoder().decode(InventoryCollection.self, from: $0) }
        return try waitingValues(InventoryRecord.self, prefix: "inventory.record.").filter { $0.collectionID == id && $0.deletedAt == nil }.sorted {
            let lhs = collection?.title(for: $0) ?? $0.displayTitle
            let rhs = collection?.title(for: $1) ?? $1.displayTitle
            let order = lhs.localizedStandardCompare(rhs)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func saveInventoryCollection(_ collection: InventoryCollection) throws {
        let key = "inventory.collection." + collection.id.uuidString
        if let data = try read(key) {
            let old = try JSONDecoder().decode(InventoryCollection.self, from: data)
            guard old.deletedAt == nil, old.fields == collection.fields else {
                throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This collection was deleted or its fields changed. Reopen Inventory before saving."])
            }
        }
        guard !collection.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              collection.titleFieldIndex == nil || collection.titleFieldIndex == -1 || collection.fields.indices.contains(collection.titleFieldIndex!),
              !collection.fields.isEmpty, collection.fields.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              Set(collection.fields.map { $0.lowercased() }).count == collection.fields.count else {
            throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "Name the collection and give each field a unique name."])
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(collection), key: key)
    }
    func saveInventoryRecord(_ record: InventoryRecord) throws {
        guard let data = try read("inventory.collection." + record.collectionID.uuidString) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let collection = try JSONDecoder().decode(InventoryCollection.self, from: data)
        guard collection.deletedAt == nil, collection.fields.count == record.values.count else {
            throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This collection is no longer available or its fields changed. Reopen Inventory before saving."])
        }
        let key = "inventory.record." + record.id.uuidString
        if let data = try read(key) {
            let old = try JSONDecoder().decode(InventoryRecord.self, from: data)
            guard old.deletedAt == nil, old.collectionID == record.collectionID else {
                throw NSError(domain: "HouseHippo", code: 10, userInfo: [NSLocalizedDescriptionKey: "This record was deleted or moved. Reopen Inventory before saving."])
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try put(encoder.encode(record), key: key)
    }
    func createInventory(_ collection: InventoryCollection, rows: [[String]]) throws {
        // Import all rows and their field definitions as one durable change.
        try beginBatch()
        defer { endBatch() }
        do {
            guard try read("inventory.collection." + collection.id.uuidString) == nil else { throw CocoaError(.validationMultipleErrors) }
            try saveInventoryCollection(collection)
            for values in rows { try saveInventoryRecord(InventoryRecord(collectionID: collection.id, values: values)) }
            try context.save(); revision += 1
        } catch { context.rollback(); throw error }
    }

    func groceries() throws -> [GroceryItem] {
        if let loadError { throw loadError }
        let request = NSFetchRequest<NSManagedObject>(entityName: "HHEntry")
        request.predicate = NSPredicate(format: "key BEGINSWITH %@", "grocery.")
        var latest: [String: NSManagedObject] = [:]
        for row in try context.fetch(request) {
            guard let key = row.value(forKey: "key") as? String, key.hasPrefix("grocery.") else { continue }
            if let old = latest[key], (old.value(forKey: "modifiedAt") as? Date ?? .distantPast) >= (row.value(forKey: "modifiedAt") as? Date ?? .distantPast) { continue }
            latest[key] = row
        }
        let items: [GroceryItem] = try latest.values.compactMap {
            guard let data = $0.value(forKey: "data") as? Data else { return nil }
            return try JSONDecoder().decode(GroceryItem.self, from: data)
        }
        return items.filter { $0.deletedAt == nil }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    private func groceryCategoryKey(for name: String) -> String {
        "groceryCategory." + GroceryCategory.normalizedName(name)
    }
    func saveGrocery(_ item: GroceryItem) throws {
        let key = "grocery." + item.id.uuidString
        let previous = try read(key).map { try JSONDecoder().decode(GroceryItem.self, from: $0) }
        if previous?.deletedAt != nil {
            throw NSError(domain: "HouseHippo", code: 4, userInfo: [NSLocalizedDescriptionKey: "This grocery item was deleted. Add a new item to put it back on the list."])
        }
        var saved = item
        let preferenceKey = groceryCategoryKey(for: item.name)
        let learnsCategory = item.deletedAt == nil && (
            previous?.categoryOverride != item.categoryOverride ||
            (previous != nil && previous?.name != item.name && item.categoryOverride != nil))
        if previous == nil, saved.categoryOverride == nil, let data = try read(preferenceKey) {
            saved.categoryOverride = try JSONDecoder().decode(GroceryCategory?.self, from: data)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // Keep the category preference and item in the same transaction.
        let ownsBatch = !migrating
        if ownsBatch { try beginBatch() }
        defer { if ownsBatch { endBatch() } }
        do {
            try put(encoder.encode(saved), key: key)
            if learnsCategory {
                try put(encoder.encode(item.categoryOverride), key: preferenceKey)
            }
            if ownsBatch { try context.save(); revision += 1 }
        } catch {
            if ownsBatch { context.rollback() }
            throw error
        }
    }
    func deleteGrocery(_ item: GroceryItem) throws {
        if let data = try read("grocery." + item.id.uuidString), try JSONDecoder().decode(GroceryItem.self, from: data).deletedAt != nil { return }
        var deleted = item; deleted.deletedAt = Date()
        try saveGrocery(deleted)
    }
    func clearCheckedGroceries() throws {
        let checked = try groceries().filter(\.checked)
        guard !checked.isEmpty else { return }
        try beginBatch()
        defer { endBatch() }
        do {
            let deletedAt = Date()
            for var item in checked {
                item.deletedAt = deletedAt
                try saveGrocery(item)
            }
            try context.save()
            revision += 1
        } catch { context.rollback(); throw error }
    }
    func migrateGroceryText() throws {
        let marker = "househippo.groceries.itemsMigration.v1"
        guard try read(marker) == nil, let data = try read("househippo.groceries"), let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
        try beginBatch()
        defer { endBatch() }
        do {
            for (index, line) in text.components(separatedBy: .newlines).enumerated() {
                guard let parsed = GroceryItem.legacyLine(line) else { continue }
                let bytes = Array(SHA256.hash(data: Data(("Grocery legacy\0" + String(index) + "\0" + line).utf8)).prefix(16))
                let id = UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
                if try read("grocery." + id.uuidString) == nil {
                    try saveGrocery(GroceryItem(id: id, name: parsed.name, checked: parsed.checked))
                }
            }
            try put(Data("1".utf8), key: marker)
            try context.save(); revision += 1
        } catch { context.rollback(); throw error }
    }

    func migrateMealDates(calendar: Calendar = .current) throws {
        let rows = try fetch("HHEntry").filter { ($0.value(forKey: "key") as? String)?.hasPrefix("househippo.dinner.") == true }
            .sorted { ($0.value(forKey: "modifiedAt") as? Date ?? .distantPast) > ($1.value(forKey: "modifiedAt") as? Date ?? .distantPast) }
        guard !rows.isEmpty else { return }
        try beginBatch()
        defer { endBatch() }
        do {
            for row in rows {
                guard let oldKey = row.value(forKey: "key") as? String,
                      let data = row.value(forKey: "data") as? Data else { continue }
                let parts = oldKey.split(separator: ".")
                guard parts.count == 4, let epoch = Double(parts[2]), let day = Int(parts[3]), (0..<7).contains(day),
                      let date = calendar.date(byAdding: .day, value: day, to: Date(timeIntervalSince1970: epoch)) else { continue }
                let key = MealWeek.storageKey(for: date, calendar: calendar)
                // Copy by actual date, not by position in the new Saturday week. Preserve newer date-based edits, including blanks.
                if try read(key) == nil { try put(data, key: key) }
            }
            if context.hasChanges { try context.save(); revision += 1 }
        } catch { context.rollback(); throw error }
    }

    func migrateLegacyNotebook() throws {
        let id = UUID(uuidString: "AA904DC3-3500-4B9D-B381-A454AF193F90")!
        guard try note(id: id) == nil,
              let data = try read("househippo.notes"),
              let body = String(data: data, encoding: .utf8),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try saveNote(HouseNote(id: id, title: "Notes", body: body))
    }

    private func migrateLegacyData() throws {
        // Keep the original defaults as a recovery copy; mark only after every row is durable.
        try beginBatch()
        defer { endBatch() }
        guard let store = privateStore else { throw CocoaError(.persistentStoreOperation) }
        var metadata = container.persistentStoreCoordinator.metadata(for: store)
        let domains = [defaults, legacyDefaults].compactMap { $0 }
        for (index, source) in domains.enumerated() {
            let marker = "househippo.sqliteMigration.v1.\(index)"
            guard metadata[marker] as? Bool != true else { continue }
            if let data = source.data(forKey: "reminders") {
                for task in try JSONDecoder().decode([Reminder].self, from: data) {
                    if try read("task." + task.id.uuidString) == nil { try save(task) }
                }
            }
            for key in ["househippo.notes", "househippo.groceries"] {
                if let text = source.string(forKey: key), !text.isEmpty, try read(key) == nil { try put(Data(text.utf8), key: key) }
            }
            if let data = source.data(forKey: "househippo.meals") {
                let weeks = try JSONDecoder().decode([String: [String]].self, from: data)
                for (week, dinners) in weeks {
                    for (day, dinner) in dinners.enumerated() {
                        let key = "househippo.dinner." + week + "." + String(day)
                        if try read(key) == nil { try put(Data(dinner.utf8), key: key) }
                    }
                }
            }
            if context.hasChanges { try context.save() }
            metadata[marker] = true
            container.persistentStoreCoordinator.setMetadata(metadata, for: store)
        }
    }
    struct Backup: Codable {
        let format: String
        let version: Int
        let entries: [Entry]
        struct Entry: Codable {
            let key: String
            let data: Data
            let modifiedAt: Date
        }
    }

    func exportBackup() throws -> Data {
        let rows = try fetch("HHEntry").sorted {
            ($0.value(forKey: "modifiedAt") as? Date ?? .distantPast) > ($1.value(forKey: "modifiedAt") as? Date ?? .distantPast)
        }
        var seen = Set<String>()
        let entries: [Backup.Entry] = rows.compactMap { row in
            guard let key = row.value(forKey: "key") as? String,
                  let data = row.value(forKey: "data") as? Data, seen.insert(key).inserted else { return nil }
            return Backup.Entry(key: key, data: data, modifiedAt: row.value(forKey: "modifiedAt") as? Date ?? .distantPast)
        }
        return try JSONEncoder().encode(Backup(format: "HouseHippo", version: 1, entries: entries))
    }

    /// A reviewed, snapshot-specific reconciliation. Unlike backup import, updates are
    /// allowed only when both task versions still match the inspected backup.
    struct TaskRepair: Codable {
        let format: String
        let version: Int
        let pairs: [Pair]
        struct Pair: Codable {
            let duplicate: Reminder
            let canonical: Reminder
            let merged: Reminder
        }
    }

    private func applyTaskRepair(_ repair: TaskRepair, originalData: Data) throws -> Int {
        func invalid(_ reason: String) -> NSError {
            NSError(domain: "HouseHippo", code: 6, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        guard repair.format == "HouseHippoTaskRepair", repair.version == 1,
              !repair.pairs.isEmpty,
              Set(repair.pairs.map { $0.duplicate.id }).count == repair.pairs.count,
              Set(repair.pairs.map { $0.canonical.id }).count == repair.pairs.count,
              Set(repair.pairs.map { $0.duplicate.id }).isDisjoint(with: Set(repair.pairs.map { $0.canonical.id })) else {
            throw invalid("This is not a supported task repair file.")
        }
        try beginBatch()
        defer { endBatch() }
        do {
            var pending: [TaskRepair.Pair] = []
            for pair in repair.pairs {
                let sameSource = pair.duplicate.sourceID.map { !$0.isEmpty && $0 == pair.canonical.sourceID } ?? false
                let sameExternal = pair.duplicate.appleReminderExternalID.map { !$0.isEmpty && $0 == pair.canonical.appleReminderExternalID } ?? false
                guard (sameSource || sameExternal), pair.merged.id == pair.canonical.id,
                      pair.duplicate.owner == pair.canonical.owner else {
                    throw invalid("A repair pair does not identify two copies of the same reminder.")
                }
                // Retirement is local to HouseHippo. Never mark the Apple reminder deleted.
                if try read("retired.task." + pair.duplicate.id.uuidString) != nil { continue }
                guard let duplicateData = try read("task." + pair.duplicate.id.uuidString),
                      let canonicalData = try read("task." + pair.canonical.id.uuidString),
                      try JSONDecoder().decode(Reminder.self, from: duplicateData) == pair.duplicate,
                      try JSONDecoder().decode(Reminder.self, from: canonicalData) == pair.canonical,
                      try read("retired.task." + pair.canonical.id.uuidString) == nil else {
                    throw invalid("Tasks have changed since this repair was prepared, or this is a different household. Export a new backup for review; no repair changes were applied.")
                }
                if let noteID = pair.merged.linkedNoteID {
                    guard let note = try note(id: noteID), note.deletedAt == nil else {
                        throw invalid("A note needed by this repair is unavailable. No repair changes were applied.")
                    }
                }
                pending.append(pair)
            }
            guard !pending.isEmpty else { return 0 }
            // Preserve the inspected versions and the repair plan as a recovery record.
            let digest = SHA256.hash(data: originalData).map { String(format: "%02x", $0) }.joined()
            try put(originalData, key: "repair.backup." + digest)
            for pair in pending {
                try save(pair.merged)
                // Keep the duplicate payload and notes for recovery; the marker hides it
                // and blocks stale saves without sending a deletion to Apple Reminders.
                try put(Data([1]), key: "retired.task." + pair.duplicate.id.uuidString)
            }
            try context.save(); revision += 1
            return pending.count
        } catch { context.rollback(); throw error }
    }

    /// Transfer content into fresh stores so CloudKit creates new production metadata.
    /// Existing destination keys always win, including deletions and cleared values.
    func importBackup(_ data: Data) throws -> Int {
        struct Header: Decodable { let format: String }
        if try JSONDecoder().decode(Header.self, from: data).format == "HouseHippoTaskRepair" {
            return try applyTaskRepair(JSONDecoder().decode(TaskRepair.self, from: data), originalData: data)
        }
        let backup = try JSONDecoder().decode(Backup.self, from: data)
        guard backup.format == "HouseHippo", backup.version == 1,
              Set(backup.entries.map(\.key)).count == backup.entries.count,
              backup.entries.allSatisfy({ !$0.key.isEmpty }) else {
            throw NSError(domain: "HouseHippo", code: 5, userInfo: [NSLocalizedDescriptionKey: "This is not a supported HouseHippo backup."])
        }
        try beginBatch()
        defer { endBatch() }
        do {
            var imported = 0
            // Honor source retirement markers regardless of their order in the file.
            let retired = Set(backup.entries.filter { $0.key.hasPrefix("retired.task.") }.map(\.key))
            for entry in backup.entries {
                let existing = try rows(for: entry.key)
                let bootstrap = [HouseholdConfiguration.key, "payment.payday"].contains(entry.key)
                    && existing.allSatisfy { ($0.value(forKey: "modifiedAt") as? Date) == Date.distantPast }
                guard existing.isEmpty || bootstrap else { continue }
                if bootstrap, existing.first?.value(forKey: "data") as? Data == entry.data { continue }
                if entry.key.hasPrefix("task.") {
                    let hasRetiredMarker = try !rows(for: "retired." + entry.key).isEmpty
                    if retired.contains("retired." + entry.key) || hasRetiredMarker { continue }
                }
                try put(entry.data, key: entry.key)
                migrationRows[entry.key]?.first?.setValue(max(entry.modifiedAt, Date(timeIntervalSince1970: 0)), forKey: "modifiedAt")
                imported += 1
            }
            if context.hasChanges { try context.save(); revision += 1 }
            return imported
        } catch { context.rollback(); throw error }
    }

    /// CloudKit partial failures wrap the actionable server error inside per-record errors.
    /// Show descriptions only; record IDs, payloads and recipient details stay out of the UI.
    static func cloudErrorDescription(_ error: Error) -> String {
        var details: Set<String> = []
        func collect(_ error: Error, depth: Int) {
            guard depth < 8 else { return }
            let ns = error as NSError
            let batchFailure = ns.domain == CKErrorDomain && ns.code == CKError.batchRequestFailed.rawValue
            if !batchFailure { details.insert(ns.localizedDescription) }
            for key in [NSLocalizedFailureReasonErrorKey, NSLocalizedRecoverySuggestionErrorKey, "ServerErrorDescription"] {
                if let text = ns.userInfo[key] as? String, !text.isEmpty { details.insert(text) }
            }
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { collect(underlying, depth: depth + 1) }
            if let partials = ns.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
                for child in partials.values { collect(child, depth: depth + 1) }
            }
        }
        collect(error, depth: 0)
        if details.contains(where: { $0.contains("cloudkit.share") && $0.contains("production schema") }) {
            return "Household sharing is unavailable because its iCloud sharing record type has not been deployed to production. The developer must update the CloudKit schema before invitation links can be created. Local changes remain saved on this device; cloud uploads may be waiting."
        }
        let result = details.sorted().joined(separator: "\n")
        return result.isEmpty ? error.localizedDescription : result
    }

    func report(_ error: Error) { status = "iCloud needs attention: " + Self.cloudErrorDescription(error) }
    var householdConnection: String {
        do {
            let homes = try fetch("HHHousehold")
            let joined = homes.filter { $0.objectID.persistentStore == sharedStore }
            if !joined.isEmpty { return "Joined household downloaded · \(joined.count) shared household(s)" }
            return "Using this account's household · no joined household downloaded"
        } catch { return "Household connection unavailable: " + error.localizedDescription }
    }

    func checkAccount() async {
        guard cloudEnabled, loadError == nil else { return }
        do {
            let account = try await CKContainer(identifier: Self.containerID).accountStatus()
            if account != .available { status = "Sign in to iCloud in system settings to sync. Local changes are saved on this device." }
        } catch { status = "iCloud needs attention: " + error.localizedDescription }
    }
    func prepareShare() async throws -> CKShare {
        guard cloudEnabled else { throw NSError(domain: "HouseHippo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Run a signed build with the HouseHippo iCloud entitlement to share."]) }
        let home = try root(); try context.save()
        let homeID = home.objectID
        let background = container.newBackgroundContext()
        let persistentContainer = container
        return try await withCheckedThrowingContinuation { continuation in
            background.perform {
                do {
                    if let existing = try persistentContainer.fetchShares(matching: [homeID])[homeID] {
                        continuation.resume(returning: existing)
                        return
                    }
                    let backgroundHome = try background.existingObject(with: homeID)
                    // share() can synchronously wait for Core Data's mirroring queue.
                    // Both the call and its managed object must belong to a background context.
                    persistentContainer.share([backgroundHome], to: nil) { _, share, _, error in
                        if let error { continuation.resume(throwing: error) }
                        else if let share { continuation.resume(returning: share) }
                        else { continuation.resume(throwing: CocoaError(.persistentStoreOperation)) }
                    }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func accept(_ metadata: CKShare.Metadata) async throws {
        guard let store = sharedStore else { throw CocoaError(.persistentStoreOperation) }
        guard metadata.containerIdentifier == Self.containerID else { throw CocoaError(.validationMissingMandatoryProperty) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            container.acceptShareInvitations(from: [metadata], into: store) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        status = "Household joined · downloading shared data…"; revision += 1
    }
}
