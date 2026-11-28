import Foundation
import CloudKit
import CryptoKit

@MainActor
private final class TestCloud: InventoryCloudTransport {
    var user = "alice"
    var inventory: InventoryData?
    var tag: Int = 0
    var nonce: String?
    var saveHook: (() throws -> Void)?
    var lostAck = false
    var writes = 0
    func accountID() async throws -> String { user }
    func fetch(knownTag: String?) async throws -> CloudInventoryRevision {
        let current = inventory == nil ? nil : String(tag)
        return CloudInventoryRevision(tag: current, inventory: current == knownTag ? nil : inventory, operationID: nonce)
    }
    func save(_ value: InventoryData, replacing revision: CloudInventoryRevision, operationID: String) async throws -> String {
        let f = saveHook; saveHook = nil; try f?()
        guard revision.tag == (inventory == nil ? nil : String(tag)) else { throw CKError(.serverRecordChanged) }
        writes += 1; inventory = value; tag += 1; nonce = operationID
        if lostAck { lostAck = false; throw CKError(.networkFailure) }
        return String(tag)
    }
    func remote(_ edit: (inout InventoryData) -> Void) {
        var next = inventory!; edit(&next); inventory = next; tag += 1; nonce = UUID().uuidString
    }
}

@main struct CloudSyncTests {
    static func testLegacyBarcodeRoundTrip(in directory: URL) throws {
        var blue = Filament(name: "Blue", brand: "Test", rolls: [Roll()])
        blue.barcodeCapacities = ["00036000291452": 750]
        let record = CKRecord(recordType: "SpoolroomInventory")
        let file = directory.appendingPathComponent("links.json")
        try CloudBarcodeLinks.attach(from: InventoryData(products: [blue]), to: record, file: file)

        // A build 3 client edits the base inventory without decoding the new keys.
        var oldClientCopy = blue
        oldClientCopy.barcodeCapacities = nil
        oldClientCopy.location = "Cabinet"
        var updated = InventoryData(products: [oldClientCopy])
        try CloudBarcodeLinks.restore(from: record, into: &updated)
        precondition(updated.products[0].location == "Cabinet")
        precondition(updated.products[0].barcodeCapacities == blue.barcodeCapacities)

        updated.products.removeAll()
        try CloudBarcodeLinks.restore(from: record, into: &updated)
        precondition(updated.products.isEmpty)
        try CloudBarcodeLinks.attach(from: updated, to: record, file: file)
        precondition(record[CloudBarcodeLinks.field] == nil)
        print("Barcode links survive legacy stock edits and respect filament deletion.")
    }

    @MainActor static func settle(_ sync: CloudSync) async {
        for _ in 0..<600 {
            if !sync.isBusy { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Sync stalled: \(sync.status)")
    }
    @MainActor static func check(_ sync: CloudSync) async {
        sync.syncNow(); await settle(sync)
    }
    @MainActor static func testBarcodeCorrections(in directory: URL) async throws {
        let phone = InventoryStore(directory: directory.appendingPathComponent("barcode-phone"))
        let mac = InventoryStore(directory: directory.appendingPathComponent("barcode-mac"))
        let cloud = TestCloud()
        let sender = CloudSync(store: phone, transport: cloud)
        let receiver = CloudSync(store: mac, transport: cloud)
        let code = "00036000291452"
        var blue = Filament(name: "Blue", brand: "Test", rolls: [Roll()])
        let green = Filament(name: "Green", brand: "Test", rolls: [Roll()])
        try blue.linkBarcode(code, capacity: 1000)
        try phone.change { $0.products = [blue, green] }
        sender.setEnabled(true); await settle(sender)
        receiver.setEnabled(true); await settle(receiver)

        let original = BarcodeMatch(productID: blue.id, capacity: 1000)
        let corrected = BarcodeMatch(productID: green.id, capacity: 750)
        try phone.updateBarcodeMatch(code, expected: original, replacement: corrected)
        try mac.logUsage(productID: blue.id, rollID: blue.rolls[0].id, grams: 20, project: "Test print")
        await check(receiver); await check(sender); await check(receiver)
        precondition(!sender.hasConflict && mac.data == phone.data)
        precondition(mac.data.product(forBarcode: code)?.id == green.id)
        precondition(mac.data.product(forBarcode: code)?.barcodeCapacities?[code] == 750)
        precondition(mac.data.products[0].remaining == 980 && mac.data.usage.count == 1)

        try phone.updateBarcodeMatch(code, expected: corrected, replacement: nil)
        await check(sender); await check(receiver)
        precondition(mac.data == phone.data && mac.data.product(forBarcode: code) == nil)
        precondition(mac.data.products.map { $0.rolls.count } == [1, 1] && mac.data.usage.count == 1)
        print("Reassigned and forgotten barcode matches sync alongside stock and print history.")
    }
    @MainActor static func testLostReceiptWithLaterCloudWrite(in dir: URL) async throws {
        let macDirectory = dir.appendingPathComponent("lost-receipt-mac")
        let macStore = InventoryStore(directory: macDirectory)
        let phoneStore = InventoryStore(directory: dir.appendingPathComponent("lost-receipt-phone"))
        let cloud = TestCloud()
        let mac = CloudSync(store: macStore, transport: cloud)
        let phone = CloudSync(store: phoneStore, transport: cloud)
        let green = Filament(name: "Green", brand: "Bambu", rolls: [Roll()])
        let red = Filament(name: "Red", brand: "Bambu", rolls: [Roll()])
        mac.setEnabled(true); await settle(mac)
        try macStore.change { $0.products.append(green) }
        cloud.lostAck = true
        await check(mac)
        precondition(cloud.inventory == macStore.data && mac.status.contains("paused"))
        try macStore.change { $0.products.removeAll { $0.id == green.id } }
        phone.setEnabled(true); await settle(phone)
        try phoneStore.change { $0.products.append(red) }
        await check(phone)
        let phoneCopy = phoneStore.data
        let writes = cloud.writes
        precondition(phoneCopy.products.count == 2 && cloud.inventory == phoneCopy)

        // The latest cloud record now identifies the phone's write, obscuring
        // whether the Mac's earlier upload was accepted. Keep both versions.
        await check(mac)
        precondition(mac.hasConflict && macStore.data.products.isEmpty)
        precondition(cloud.writes == writes && cloud.inventory == phoneCopy)
        let reopenedStore = InventoryStore(directory: macDirectory)
        let reopened = CloudSync(store: reopenedStore, transport: cloud)
        await check(reopened)
        precondition(reopened.hasConflict && reopenedStore.data.products.isEmpty)
        precondition(cloud.writes == writes && cloud.inventory == phoneCopy)
        reopened.resolveConflict(keepLocal: true); await settle(reopened)
        precondition(!reopened.hasConflict && cloud.inventory == reopenedStore.data && reopenedStore.data.products.isEmpty)
        await check(phone)
        precondition(phoneStore.data == reopenedStore.data)
        print("lost upload receipt followed by a deletion and another device's write preserves both copies for review")

        // If both possible histories give the same inventory, syncing is safe.
        try reopenedStore.change { $0.products.append(green) }
        cloud.lostAck = true
        await check(reopened)
        await check(phone)
        try phoneStore.change { $0.products.append(red) }
        await check(phone)
        let agreeingWrites = cloud.writes
        await check(reopened)
        precondition(!reopened.hasConflict && reopenedStore.data == phoneStore.data)
        precondition(reopenedStore.data.products.count == 2 && cloud.writes == agreeingWrites)
    }
    @MainActor static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try testLegacyBarcodeRoundTrip(in: dir)
        try await testBarcodeCorrections(in: dir)
        try await testLostReceiptWithLaterCloudWrite(in: dir)
        let a = InventoryStore(directory: dir.appendingPathComponent("a"))
        let b = InventoryStore(directory: dir.appendingPathComponent("b"))
        let cloud = TestCloud()
        let mac = CloudSync(store: a, transport: cloud)
        let phone = CloudSync(store: b, transport: cloud)
        var item = Filament(name: "Forest", brand: "Bambu", rolls: [Roll()])
        let roll = item.rolls[0].id
        try a.change { $0.products.append(item) }
        mac.setEnabled(true); await settle(mac)
        precondition(cloud.inventory == a.data && mac.lastSync != nil && cloud.writes == 1)
        phone.setEnabled(true); await settle(phone)
        precondition(a.data == b.data && cloud.writes == 1)
        try a.logUsage(productID: item.id, rollID: roll, grams: 53, project: "A")
        try b.logUsage(productID: item.id, rollID: roll, grams: 48, project: "B")
        await check(mac); await check(phone); await check(mac)
        precondition(a.data.products[0].remaining == 899 && a.data.usage.count == 2 && a.data == b.data)
        print("two-device bootstrap and disconnected print merging passed")
        try a.change { $0.products[0].name = "Green" }
        try b.change { $0.products[0].name = "Moss" }
        await check(mac); await check(phone)
        precondition(phone.hasConflict && b.data.products[0].name == "Moss")
        cloud.remote { $0.products[0].name = "Pine" }
        phone.resolveConflict(keepLocal: true); await settle(phone)
        precondition(phone.hasConflict && cloud.inventory!.products[0].name == "Pine")
        phone.resolveConflict(keepLocal: true); await settle(phone)
        precondition(!phone.hasConflict && cloud.inventory!.products[0].name == "Moss")
        let files = FileManager.default.enumerator(at: phone.recoveryDirectory, includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
        precondition(files.count == 2)
        for f in files { _ = try b.previewBackup(Data(contentsOf: f)) }
        await check(mac)
        print("conflicts revalidate the prompt and archive two importable backups")
        try a.change { $0.products[0].location = "Drybox" }
        cloud.saveHook = { try a.change { $0.products[0].notes = "While saving" } }
        await check(mac); precondition(a.data.products[0].notes == "While saving")
        await check(mac); precondition(cloud.inventory == a.data)
        try a.change { $0.products[0].location = "AMS" }
        cloud.saveHook = { cloud.remote { $0.products[0].price = 18 } }
        await check(mac); await check(mac)
        precondition(cloud.inventory?.products[0].price == 18 && cloud.inventory?.products[0].location == "AMS")
        print("concurrent edits and stale server writes recover")
        try a.change { $0.products[0].name = "Spruce" }; cloud.lostAck = true
        await check(mac)
        precondition(cloud.inventory!.products[0].name == "Spruce")
        try a.change { $0.products[0].name = "Spruce green" }
        let restarted = InventoryStore(directory: dir.appendingPathComponent("a"))
        let relaunch = CloudSync(store: restarted, transport: cloud)
        await check(relaunch)
        precondition(!relaunch.hasConflict && cloud.inventory!.products[0].name == "Spruce green")
        let snapshot = cloud.inventory
        cloud.user = "bob"
        try restarted.change { $0.products[0].name = "Secret" }
        await check(relaunch); precondition(cloud.inventory == snapshot && relaunch.status.contains("different iCloud account"))
        cloud.user = "alice"
        print("interrupted save acknowledgement, durable restart, account change isolation passed")
        await check(relaunch)
        cloud.inventory = nil; cloud.nonce = nil
        await check(relaunch); precondition(relaunch.hasConflict)
        relaunch.resolveConflict(keepLocal: false); await settle(relaunch)
        precondition(restarted.data.products.isEmpty && !relaunch.hasConflict && cloud.inventory == nil)
        print("remote inventory deletion requests confirmation")
        // Inject the on-disk journal as it would appear immediately before or after the atomic local save.
        for installed in [false,true] {
            let name = UUID().uuidString, c = InventoryStore(directory: dir.appendingPathComponent(name))
            item.name = "Before"
            try c.change { $0.products.append(item) }
            var after = c.data; after.products[0].name = "After"
            let f = TestCloud(); f.inventory = after; f.tag = 1
            let folder = c.syncDirectory.appendingPathComponent("CloudSync")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
            let hash = Data(SHA256.hash(data: try enc.encode(c.data)))
            let base = try JSONSerialization.jsonObject(with: enc.encode(after))
            let dict: [String:Any] = ["account":"alice","tag":"1","base":base,"install":["beforeDigest":hash.base64EncodedString(),"after":base]]
            try JSONSerialization.data(withJSONObject: dict).write(to: folder.appendingPathComponent("checkpoint.json"))
            if installed { try c.applySynced(after) }
            let sync = CloudSync(store:c,transport:f); sync.setEnabled(true); await settle(sync)
            precondition(c.data == after && !sync.hasConflict && f.writes == 0)
        }
        print("write-ahead recovery both before and after the local atomic save passed")
    }
}
