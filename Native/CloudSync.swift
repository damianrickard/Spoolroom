import CloudKit
import Combine
import CryptoKit
import Foundation

// The data payload lives in a CKAsset so large spool photos do not consume the
// record's inline field budget. The server change tag guards the whole transaction.
struct CloudInventoryRevision {
    var tag: String?
    var inventory: InventoryData?
    var operationID: String?
    var record: CKRecord?
}

protocol InventoryCloudTransport {
    func accountID() async throws -> String
    func fetch(knownTag: String?) async throws -> CloudInventoryRevision
    func save(_ inventory: InventoryData, replacing: CloudInventoryRevision, operationID: String) async throws -> String
}

// Build 3 rewrites the inventory attachment when a Mac user edits a spool.
// Keep barcode associations in their own field of the same change-tagged
// record, so those writes can still update stock without discarding links.
enum CloudBarcodeLinks {
    static let field = "barcodeLinks"
    private typealias Links = [String: [String: Int]]

    static func attach(from inventory: InventoryData, to record: CKRecord, file: URL) throws {
        var links: Links = [:]
        for product in inventory.products {
            if let codes = product.barcodeCapacities, !codes.isEmpty { links[product.id] = codes }
        }
        if links.isEmpty {
            record[field] = nil
        } else {
            try JSONEncoder().encode(links).write(to: file, options: .atomic)
            record[field] = CKAsset(fileURL: file)
        }
    }

    static func restore(from record: CKRecord, into inventory: inout InventoryData) throws {
        guard let fieldValue = record[field] else { return }
        guard let file = (fieldValue as? CKAsset)?.fileURL else {
            throw InventoryError("iCloud could not read the saved barcode matches. Try syncing again.")
        }
        let links = try JSONDecoder().decode(Links.self, from: Data(contentsOf: file))
        for index in inventory.products.indices {
            inventory.products[index].barcodeCapacities = links[inventory.products[index].id]
        }
    }
}

private struct PrivateCloudDatabase: InventoryCloudTransport {
    let identifier: String
    private var container: CKContainer { CKContainer(identifier: identifier) }
    private let recordID = CKRecord.ID(recordName: "workshop-v1")

    func accountID() async throws -> String {
        let status = try await container.accountStatus()
        guard status == .available else {
            switch status {
            case .noAccount: throw InventoryError("Sign in to iCloud in Settings to sync this workshop.")
            case .restricted: throw InventoryError("iCloud access is restricted on this device.")
            default: throw InventoryError("Your iCloud account is temporarily unavailable. Your changes are saved on this device.")
            }
        }
        return try await container.userRecordID().recordName
    }

    func fetch(knownTag: String?) async throws -> CloudInventoryRevision {
        let db = container.privateCloudDatabase
        do {
            let metadata = try await db.records(for: [recordID], desiredKeys: ["formatVersion", "operationID"])
            guard let result = metadata[recordID] else { throw InventoryError("iCloud returned no record status.") }
            let header = try result.get()
            guard (header["formatVersion"] as? NSNumber)?.intValue == 1 else {
                throw InventoryError("This iCloud inventory needs a newer version of Spoolroom.")
            }
            if let knownTag, header.recordChangeTag == knownTag {
                return CloudInventoryRevision(tag: knownTag, operationID: header["operationID"] as? String, record: header)
            }
            let record = try await db.record(for: recordID)
            guard (record["formatVersion"] as? NSNumber)?.intValue == 1,
                  let tag = record.recordChangeTag,
                  let file = (record["snapshot"] as? CKAsset)?.fileURL else {
                throw InventoryError("The iCloud record has an unreadable inventory attachment.")
            }
            var data = try JSONDecoder().decode(InventoryData.self, from: Data(contentsOf: file))
            try CloudBarcodeLinks.restore(from: record, into: &data)
            try data.validate()
            return CloudInventoryRevision(tag: tag, inventory: data, operationID: record["operationID"] as? String, record: record)
        } catch let error as CKError where error.code == .unknownItem {
            return CloudInventoryRevision()
        }
    }

    func save(_ inventory: InventoryData, replacing revision: CloudInventoryRevision, operationID: String) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Spoolroom-\(UUID().uuidString).json")
        let linksFile = file.deletingPathExtension().appendingPathExtension("barcodes.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: linksFile)
        }
        try JSONEncoder().encode(inventory).write(to: file, options: .atomic)
        let record = revision.record ?? CKRecord(recordType: "SpoolroomInventory", recordID: recordID)
        try CloudBarcodeLinks.attach(from: inventory, to: record, file: linksFile)
        record["formatVersion"] = NSNumber(value: 1)
        record["snapshot"] = CKAsset(fileURL: file)
        record["operationID"] = operationID as CKRecordValue
        let response = try await container.privateCloudDatabase.modifyRecords(
            saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
        )
        guard let result = response.saveResults[recordID], let tag = try result.get().recordChangeTag else {
            throw InventoryError("iCloud did not confirm that the inventory was saved.")
        }
        return tag
    }
}

@MainActor
final class CloudSync: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var status = "iCloud sync is off."
    @Published private(set) var lastSync: Date?
    @Published private(set) var hasConflict = false
    @Published private(set) var conflictSummary = ""

    static var isConfigured: Bool {
        #if SPOOLROOM_ICLOUD
        true
        #else
        false
        #endif
    }

    private struct Install: Codable {
        let beforeDigest: Data
        let after: InventoryData
    }

    private struct Upload: Codable {
        let id: String
        let inventory: InventoryData
    }

    private struct Checkpoint: Codable {
        var account: String?
        var tag: String?
        var base = InventoryData()
        var install: Install?
        var upload: Upload?
        var completed: Date?
    }

    private struct Conflict {
        let local: InventoryData
        let remote: InventoryData
        let tag: String?
    }

    private struct Choice {
        let conflict: Conflict
        let keepLocal: Bool
    }

    private let store: InventoryStore
    private let transport: InventoryCloudTransport?
    private let folder: URL
    private var checkpoint: Checkpoint
    private var checkpointError: String?
    private var conflict: Conflict?
    private var choice: Choice?
    private var observation = Set<AnyCancellable>()
    private var running: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var active = false
    private var rerun = false
    private var failures = 0
    private var generation = UUID()

    convenience init(store: InventoryStore) {
        #if SPOOLROOM_ICLOUD
        // Only create CKContainer when this target was built with the capability.
        let identifier = Bundle.main.object(forInfoDictionaryKey: "SpoolroomCloudContainer") as? String
            ?? "iCloud.com.damianrickard.spoolroom"
        self.init(store: store, transport: PrivateCloudDatabase(identifier: identifier))
        #else
        self.init(store: store, transport: nil)
        #endif
    }

    init(store: InventoryStore, transport: InventoryCloudTransport?) {
        self.store = store
        self.transport = transport
        folder = store.syncDirectory.appendingPathComponent("CloudSync", isDirectory: true)
        checkpoint = Checkpoint()
        let stateFile = folder.appendingPathComponent("checkpoint.json")
        do {
            if FileManager.default.fileExists(atPath: stateFile.path) {
                checkpoint = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: stateFile))
            }
            let preference = folder.appendingPathComponent("enabled")
            enabled = transport != nil && FileManager.default.fileExists(atPath: preference.path)
            lastSync = checkpoint.completed
            if enabled { status = "Waiting to sync with iCloud." }
            else if transport == nil { status = "To use iCloud, run the iCloud-enabled build signed with your Apple Developer team." }
        } catch {
            checkpointError = "The local iCloud checkpoint could not be read. Your inventory is preserved. \(error.localizedDescription)"
            status = checkpointError!
        }

        store.$data.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.localDidChange() }
        }.store(in: &observation)
        NotificationCenter.default.publisher(for: .CKAccountChanged).sink { [weak self] _ in
            Task { @MainActor in self?.accountChanged() }
        }.store(in: &observation)
    }

    func setEnabled(_ newValue: Bool) {
        guard newValue != enabled else { return }
        if newValue && transport == nil { return }
        if let error = checkpointError { status = error; return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let preference = folder.appendingPathComponent("enabled")
            if newValue { try Data().write(to: preference, options: .atomic) }
            else if FileManager.default.fileExists(atPath: preference.path) { try FileManager.default.removeItem(at: preference) }
        } catch { status = error.localizedDescription; return }
        enabled = newValue
        if enabled {
            failures = 0
            syncNow()
        } else {
            invalidateTasks()
            clearConflict()
            status = "iCloud sync is off. Your inventory is saved on this device."
        }
    }

    func setActive(_ active: Bool) {
        let changed = self.active != active
        self.active = active
        if active && changed && enabled { syncNow() }
        if !active { timer?.cancel(); timer = nil }
    }

    func syncNow() {
        guard enabled, transport != nil, checkpointError == nil else { return }
        guard running == nil else { rerun = true; return }
        timer?.cancel()
        let ticket = generation
        isBusy = true
        status = "Checking iCloud…"
        running = Task { [weak self] in await self?.run(ticket: ticket) }
    }

    func resolveConflict(keepLocal: Bool) {
        guard let conflict, !isBusy else { return }
        choice = Choice(conflict: conflict, keepLocal: keepLocal)
        syncNow()
    }

    private func invalidateTasks() {
        generation = UUID()
        timer?.cancel()
        running?.cancel()
        running = nil
        rerun = false
        isBusy = false
        choice = nil
    }

    private func localDidChange() {
        guard enabled, active else { return }
        if isBusy { rerun = true }
        else { schedule(in: 1) }
    }

    private func accountChanged() {
        guard enabled else { return }
        invalidateTasks()
        clearConflict()
        if active { syncNow() }
        else { status = "Waiting to check the iCloud account." }
    }

    private func schedule(in seconds: TimeInterval) {
        guard active, enabled else { return }
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(min(max(0, seconds), 86_400) * 1_000_000_000)) }
            catch { return }
            self?.syncNow()
        }
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == generation && enabled else { throw CancellationError() }
    }

    private func persist(_ next: Checkpoint) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: folder.appendingPathComponent("checkpoint.json"), options: .atomic)
        checkpoint = next
    }

    private func digest(_ inventory: InventoryData) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(inventory)))
    }

    // Journal installation of a merged snapshot across two atomic files. On
    // restart we can determine which half completed without replaying roll usage.
    @discardableResult
    private func recoverInstall() throws -> Bool {
        guard let entry = checkpoint.install else { return true }
        if store.data != entry.after {
            guard try digest(store.data) == entry.beforeDigest else {
                return false
            }
            try store.applySynced(entry.after)
        }
        var next = checkpoint
        next.install = nil
        try persist(next)
        return true
    }

    private func install(_ merged: InventoryData, remote: InventoryData, tag: String?) throws {
        var next = checkpoint
        next.base = remote
        next.tag = tag
        next.upload = nil
        next.install = nil
        if store.data != merged {
            next.install = Install(beforeDigest: try digest(store.data), after: merged)
            try persist(next)
            try recoverInstall()
        } else if checkpoint.tag != tag || checkpoint.base != remote || checkpoint.upload != nil || checkpoint.install != nil {
            try persist(next)
        }
    }

    private func clearConflict() {
        conflict = nil
        hasConflict = false
        conflictSummary = ""
    }

    private func presentConflict(local: InventoryData, remote: InventoryData, tag: String?, reason: String) {
        conflict = Conflict(local: local, remote: remote, tag: tag)
        hasConflict = true
        conflictSummary = "\(reason) This device: \(local.products.count) filaments, \(local.usage.count) prints. iCloud: \(remote.products.count) filaments, \(remote.usage.count) prints. Choosing a copy replaces the entire inventory on the other side."
        status = "Review the conflicting inventories."
    }

    private func archiveConflict(_ value: Conflict) throws {
        let dest = folder.appendingPathComponent("Recovered inventories", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        struct Backup: Encodable {
            let format = "Spoolroom"
            let version = 1
            let inventory: InventoryData
        }
        for (name, inventory) in [("This device", value.local), ("iCloud", value.remote)] {
            let bytes = try JSONEncoder().encode(Backup(inventory: inventory))
            try bytes.write(to: dest.appendingPathComponent(name + ".json"), options: .atomic)
        }
    }

    var recoveryDirectory: URL { folder.appendingPathComponent("Recovered inventories", isDirectory: true) }

    private func run(ticket: UUID) async {
        var delay: TimeInterval = 60
        do {
            guard let transport else { throw CancellationError() }
            guard store.syncReadable else { throw InventoryError("Restore the local inventory before syncing with iCloud.") }
            let user = try await transport.accountID()
            try check(ticket)
            if let previous = checkpoint.account, previous != user {
                throw InventoryError("This workshop belongs to a different iCloud account. Sign back in to the account first used for this inventory.")
            }
            if checkpoint.account == nil {
                var next = checkpoint
                next.account = user
                try persist(next)
            }
            try recoverInstall()
            try await exchange(transport, account: user, ticket: ticket)
            try check(ticket)
            failures = 0
        } catch {
            guard ticket == generation && !Task.isCancelled else { return }
            choice = nil
            failures = min(8, failures + 1)
            let cloud = error as? CKError
            delay = max(cloud?.retryAfterSeconds ?? 0, min(300, pow(2, Double(failures))))
            if cloud?.code == .serverRecordChanged || cloud?.code == .unknownItem {
                status = "iCloud changed during sync. Checking the latest inventory."
                rerun = true
            } else {
                status = "Sync paused. \(error.localizedDescription)"
                rerun = false
            }
        }
        guard ticket == generation else { return }
        running = nil
        isBusy = false
        if rerun {
            rerun = false
            schedule(in: 1)
        } else if !hasConflict {
            schedule(in: delay)
        }
    }

    private func exchange(_ transport: InventoryCloudTransport, account: String, ticket: UUID) async throws {
        let revision = try await transport.fetch(knownTag: checkpoint.tag)
        try check(ticket)
        let remote = revision.inventory ?? (revision.tag == nil ? InventoryData() : checkpoint.base)
        // The account may have switched while an attachment was downloading.
        guard try await transport.accountID() == account else { throw InventoryError("iCloud account changed during sync. Try again with the original account.") }
        try check(ticket)

        // A process may quit after the server accepts a write but before its
        // receipt reaches disk. Recognize our mutation before merging later edits.
        if let upload = checkpoint.upload, revision.tag != nil,
           revision.operationID == upload.id || remote == upload.inventory {
            var next = checkpoint
            next.base = remote
            next.tag = revision.tag
            next.upload = nil
            try persist(next)
        }

        let local = store.data
        let selected = choice
        choice = nil
        let merged: InventoryData
        let newRemote = revision.tag != checkpoint.tag
        if let selected, selected.conflict.tag == revision.tag, selected.conflict.local == local, selected.conflict.remote == remote {
            try archiveConflict(selected.conflict)
            merged = selected.keepLocal ? local : remote
        } else if checkpoint.install != nil {
            presentConflict(local: local, remote: remote, tag: revision.tag, reason: "This device changed while completing an interrupted sync.")
            return
        } else if checkpoint.tag != nil && revision.tag == nil && local != InventoryData() {
            presentConflict(local: local, remote: remote, tag: nil, reason: "The previously synced inventory was removed from iCloud.")
            return
        } else {
            do {
                merged = try InventoryMerge.combine(base: checkpoint.base, local: local, remote: remote)
                if let upload = checkpoint.upload, newRemote {
                    // A later writer may have replaced our operation ID after the
                    // server accepted a save whose receipt never reached us.
                    // Only merge automatically if both possible histories agree.
                    let afterUpload = try InventoryMerge.combine(base: upload.inventory, local: local, remote: remote)
                    guard afterUpload == merged else {
                        throw InventoryMerge.Conflict(reason: "iCloud changed after an upload whose receipt was interrupted. Review both copies before continuing.")
                    }
                }
            } catch let error as InventoryMerge.Conflict {
                presentConflict(local: local, remote: remote, tag: revision.tag, reason: error.localizedDescription)
                return
            }
        }
        clearConflict()
        try install(merged, remote: remote, tag: revision.tag)
        if merged != remote {
            var next = checkpoint
            let upload = Upload(id: UUID().uuidString, inventory: merged)
            next.upload = upload
            try persist(next)
            let tag: String
            do {
                tag = try await transport.save(merged, replacing: revision, operationID: upload.id)
            } catch let error as CKError where error.code == .serverRecordChanged {
                // A failed change-tag check definitively rejected this write.
                // Future retries can merge from the last confirmed snapshot.
                try check(ticket)
                next.upload = nil
                try persist(next)
                throw error
            }
            try check(ticket)
            next.base = merged
            next.tag = tag
            next.upload = nil
            next.completed = Date()
            try persist(next)
        } else if checkpoint.completed == nil || newRemote {
            // Save the initial successful exchange. Clean polling avoids rewriting photo bytes.
            var next = checkpoint
            next.completed = Date()
            try persist(next)
        }
        lastSync = Date()
        status = store.data == merged ? "Up to date with iCloud." : "Local changes are waiting to sync."
    }
}
