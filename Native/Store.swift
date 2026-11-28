import Combine
import CryptoKit
import Darwin
import Foundation

private struct InventoryBackup: Codable {
    let format: String
    let version: Int
    let inventory: InventoryData
}

@MainActor
final class InventoryStore: ObservableObject {
    @Published private(set) var data = InventoryData()
    @Published var problem: String?
    private let directory: URL
    private var inventoryURL: URL { directory.appendingPathComponent("inventory.json") }
    private var lastDigest: SHA256.Digest?
    private var loadFailed = false

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Spoolroom", isDirectory: true)
        do {
            if let bytes = try currentBytes() {
                lastDigest = SHA256.hash(data: bytes)
                data = try decodeInventory(bytes)
            }
        } catch {
            loadFailed = true
            problem = "Spoolroom could not open the saved inventory. The original file is preserved at \(inventoryURL.path). Restore a backup to recover. \(error.localizedDescription)"
        }
    }

    var syncDirectory: URL { directory.appendingPathComponent("iCloud", isDirectory: true) }
    var syncReadable: Bool { !loadFailed }

    func applySynced(_ inventory: InventoryData) throws {
        guard syncReadable else {
            throw InventoryError("Restore the local inventory before syncing with iCloud.")
        }
        try inventory.validate()
        if inventory != data { try save(inventory, restoring: false) }
    }

    private func currentBytes() throws -> Data? {
        do {
            return try Data(contentsOf: inventoryURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func decodeInventory(_ bytes: Data) throws -> InventoryData {
        let result = try JSONDecoder().decode(InventoryData.self, from: bytes)
        try result.validate()
        return result
    }

    func change(_ body: (inout InventoryData) throws -> Void) throws {
        guard !loadFailed else { throw InventoryError("Restore a backup before changing this inventory. The original file has been preserved.") }
        var next = data
        try body(&next)
        try next.validate(checkPhotos: false)
        let existing = Dictionary(uniqueKeysWithValues: data.products.map { ($0.id, $0.photo) })
        for p in next.products {
            if let photo = p.photo, photo != existing[p.id] ?? nil { try InventoryData.validatePhoto(photo) }
        }
        try save(next, restoring: false)
    }

    private func save(_ next: InventoryData, restoring: Bool) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockURL = directory.appendingPathComponent("inventory.lock")
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { flock(fd, LOCK_UN) }

        let current = try currentBytes()
        let digest = current.map { SHA256.hash(data: $0) }
        if digest != lastDigest {
            lastDigest = digest
            do {
                data = try current.map(decodeInventory) ?? InventoryData()
                loadFailed = false
            } catch {
                loadFailed = true
                problem = "The saved inventory changed outside Spoolroom and could not be loaded. Restore a backup to recover."
                throw InventoryError(problem!)
            }
            throw InventoryError("Another copy of Spoolroom changed this inventory. The latest inventory is now open. Review the changes and try again.")
        }

        if restoring && loadFailed, let current {
            let recoveryURL = directory.appendingPathComponent("Inventory-unreadable-\(UUID().uuidString).json")
            try current.write(to: recoveryURL, options: .withoutOverwriting)
        }
        let bytes = try JSONEncoder().encode(next)
        try bytes.write(to: inventoryURL, options: .atomic)
        lastDigest = SHA256.hash(data: bytes)
        loadFailed = false
        problem = nil
        data = next
    }

    func exportBackup() throws -> Data {
        guard !loadFailed else { throw InventoryError("The current inventory could not be loaded. Its original file is still available in Application Support/Spoolroom.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(InventoryBackup(format: "Spoolroom", version: 1, inventory: data))
    }

    func previewBackup(_ bytes: Data) throws -> InventoryData {
        let wrapper: InventoryBackup
        do {
            wrapper = try JSONDecoder().decode(InventoryBackup.self, from: bytes)
        } catch {
            throw InventoryError("Choose a Spoolroom JSON backup that contains an inventory and usage history.")
        }
        guard wrapper.format == "Spoolroom", wrapper.version == 1 else {
            throw InventoryError("This file is not a supported Spoolroom backup.")
        }
        try wrapper.inventory.validate()
        return wrapper.inventory
    }

    func restoreBackup(_ bytes: Data) throws {
        try save(previewBackup(bytes), restoring: true)
    }

    func csv(history: Bool) -> Data { data.csv(history: history) }

    func logUsage(productID: String, rollID: String, grams: Int, project: String, date: Date = Date()) throws {
        try change { draft in
            let (p, r) = try draft.indices(productID: productID, rollID: rollID)
            let product = draft.products[p]
            let roll = product.rolls[r]
            guard grams > 0, grams <= roll.left else {
                throw InventoryError("Enter between 1 and \(roll.left) grams for this roll.")
            }
            guard InventoryData.dayString(date) <= InventoryData.dayString(Date()) else {
                throw InventoryError("Choose today or an earlier print date.")
            }
            let cents = product.price > 0 ? Int((Double(grams) * product.price * 100 / Double(roll.capacity)).rounded()) : nil
            let entry = Usage(product: productID, roll: rollID, name: product.name, brand: product.brand,
                              material: product.material, hex: product.hex, grams: grams,
                              date: InventoryData.dayString(date), project: project.trimmingCharacters(in: .whitespacesAndNewlines),
                              costCents: cents, wasSealed: !roll.opened)
            draft.products[p].rolls[r].left -= grams
            draft.products[p].rolls[r].opened = true
            draft.usage.insert(entry, at: 0)
        }
    }

    func undoUsage(id: String) throws {
        try change { draft in
            guard let i = draft.usage.firstIndex(where: { $0.id == id }) else {
                throw InventoryError("This usage entry has already been removed.")
            }
            let u = draft.usage[i]
            let (p, r) = try draft.indices(productID: u.product, rollID: u.roll)
            let roll = draft.products[p].rolls[r]
            guard u.adjusted != true, roll.left + u.grams <= roll.capacity else {
                throw InventoryError("This roll was adjusted after the print. Its recorded weight cannot be restored automatically.")
            }
            draft.products[p].rolls[r].left += u.grams
            if u.wasSealed == true && roll.left + u.grams == roll.capacity {
                draft.products[p].rolls[r].opened = false
            }
            draft.usage.remove(at: i)
        }
    }

    func adjustRoll(productID: String, rollID: String, remaining: Int, opened: Bool, location: String?) throws {
        try change { draft in
            let (p, r) = try draft.indices(productID: productID, rollID: rollID)
            let roll = draft.products[p].rolls[r]
            guard (0...roll.capacity).contains(remaining), opened || remaining == roll.capacity else {
                throw InventoryError("Enter a weight within this roll’s capacity. A sealed roll must be full.")
            }
            if roll.left != remaining || roll.opened != opened {
                for i in draft.usage.indices where draft.usage[i].roll == rollID {
                    draft.usage[i].adjusted = true
                }
            }
            draft.products[p].rolls[r].left = remaining
            draft.products[p].rolls[r].opened = opened
            let trimmed = location?.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.products[p].rolls[r].location = trimmed == "" ? nil : trimmed
        }
    }

    func updateBarcodeMatch(_ barcode: String, expected: BarcodeMatch, replacement: BarcodeMatch?) throws {
        guard let key = SpoolBarcode.canonical(barcode) else { throw InventoryError("Enter a valid package barcode.") }
        try change { draft in
            guard let source = draft.products.firstIndex(where: { $0.id == expected.productID }),
                  draft.products[source].barcodeCapacities?[key] == expected.capacity else {
                throw InventoryError("This barcode match changed. Close the editor and review its current match.")
            }
            draft.products[source].barcodeCapacities?.removeValue(forKey: key)
            if draft.products[source].barcodeCapacities?.isEmpty == true {
                draft.products[source].barcodeCapacities = nil
            }
            if let replacement {
                guard let target = draft.products.firstIndex(where: { $0.id == replacement.productID }) else {
                    throw InventoryError("The selected filament is no longer in the inventory.")
                }
                try draft.products[target].linkBarcode(key, capacity: replacement.capacity)
            }
        }
    }

    func restock(productID: String, count: Int, capacity: Int, barcode: String? = nil) throws {
        guard (1...999).contains(count), (1...100_000).contains(capacity) else {
            throw InventoryError("Enter 1 to 999 rolls and a capacity between 1 and 100,000 grams.")
        }
        try change { draft in
            guard let p = draft.products.firstIndex(where: { $0.id == productID }) else {
                throw InventoryError("This filament is no longer in the inventory.")
            }
            if let barcode {
                try draft.products[p].linkBarcode(barcode, capacity: capacity)
            }
            draft.products[p].rolls.append(contentsOf: (0..<count).map { _ in Roll(capacity: capacity, left: capacity) })
            draft.products[p].wanted = max(0, draft.products[p].wanted - count)
        }
    }
}
