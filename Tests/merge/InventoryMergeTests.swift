import Foundation

// Compile along with Native/Model.swift and Native/InventoryMerge.swift.
@main
enum InventoryMergeTests {
    static func main() throws {
        let roll = Roll(id: "main-roll", capacity: 1000, left: 1000, opened: false)
        let item = Filament(id: "main", name: "Signal Orange", brand: "SUNLU", material: "PETG", wanted: 8, rolls: [roll])
        let base = InventoryData(products: [item])

        func expect(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try condition() else { throw InventoryError("Regression: \(label)") }
        }
        func conflict(_ label: String, _ body: () throws -> Void) throws {
            do { try body() }
            catch is InventoryMerge.Conflict { return }
            throw InventoryError("Expected a conflict: \(label)")
        }
        func merge(_ l: InventoryData, _ r: InventoryData, ancestor: InventoryData = base) throws -> InventoryData {
            try InventoryMerge.combine(base: ancestor, local: l, remote: r)
        }
        func printUsage(_ from: InventoryData, id: String, grams: Int, index: Int = 0) -> InventoryData {
            var next = from
            let item = next.products[0], r = item.rolls[index]
            next.products[0].rolls[index].left -= grams
            next.products[0].rolls[index].opened = true
            next.usage.insert(Usage(id: id, product: item.id, roll: r.id, name: item.name, brand: item.brand,
                                    material: item.material, hex: item.hex, grams: grams, date: "2026-11-27",
                                    project: "Plate 1", wasSealed: !r.opened), at: 0)
            return next
        }
        let a = printUsage(base, id: "print-A", grams: 120)
        let b = printUsage(base, id: "print-B", grams: 120)
        let combined = try merge(a, b)
        try expect(combined.products[0].remaining == 760, "same reported weights are two independent prints")
        try expect(Set(combined.usage.map(\.id)) == ["print-A", "print-B"], "both history records survive")
        try expect(try merge(a, combined) == combined, "replay following an interrupted local checkpoint")
        try expect(try merge(combined, b).products[0].remaining == 760, "retry from the opposing device")
        try expect(try merge(a, a) == a, "duplicate delivery preserves quantity")
        try conflict("combined usage exceeds remaining filament") {
            _ = try merge(printUsage(base, id: "C", grams: 700), printUsage(base, id: "D", grams: 450))
        }

        // A local manual adjustment that happens to match the remote print weight
        // cannot safely be combined with that print.
        var adjusted = a
        adjusted.usage.removeAll()
        try conflict("manual change vs same net print weight") { _ = try merge(adjusted, b) }

        var metadata = a
        metadata.products[0].notes = "Dry before printing"
        metadata.products[0].rolls[0].location = "AMS A2"
        var edited = b
        edited.products[0].name = "Traffic Orange"
        let composite = try merge(metadata, edited)
        try expect(composite.products[0].name == "Traffic Orange" && composite.products[0].notes == "Dry before printing", "different filament fields")
        try expect(composite.products[0].rolls[0].location == "AMS A2" && composite.products[0].remaining == 760, "location and distinct usage")
        try conflict("two edits to the same metadata field") {
            var other = metadata
            other.products[0].notes = "Different setting"
            _ = try merge(metadata, other)
        }
        try conflict("remove a remotely edited filament") { _ = try merge(InventoryData(), edited) }
        try expect(try merge(InventoryData(), base).products.isEmpty, "uncontested deletion")
        var restored = a
        restored.usage[0].project = "Name corrected in a backup"
        var removed = a
        removed.products.removeAll()
        try conflict("device removed a roll while a restored backup changed its history") {
            _ = try merge(removed, restored, ancestor: a)
        }

        var other = base
        other.products[0].id = "ocean"
        other.products[0].name = "Ocean"
        other.products[0].rolls[0].id = "second-roll"
        let initial = try merge(base, other, ancestor: InventoryData())
        try expect(Set(initial.products.map(\.id)) == ["main","ocean"], "existing independent device inventories on first sync")
        try expect(try merge(InventoryData(), a, ancestor: InventoryData()) == a, "empty installation downloads all records")

        var firstPurchase = base
        firstPurchase.products[0].rolls.append(Roll(id: "received-1"))
        firstPurchase.products[0].wanted -= 1
        var secondPurchase = base
        secondPurchase.products[0].rolls.append(Roll(id: "received-2"))
        secondPurchase.products[0].wanted -= 1
        let receipt = try merge(firstPurchase, secondPurchase)
        try expect(receipt.products[0].rolls.count == 3 && receipt.products[0].wanted == 6, "both purchases decrease the shopping list")
        try expect(try merge(firstPurchase, receipt).products[0].wanted == 6, "receipt retry does not reduce quantity twice")
        var shopping = base
        shopping.products[0].wanted = 7
        try conflict("planned purchase edit coinciding with an equal receipt quantity") { _ = try merge(firstPurchase, shopping) }

        // Independent package aliases join, while a code can only identify one
        // filament and spool weight once both copies have been combined.
        let retail = "00036000291452", sku = "sku:PETG-Orange"
        try firstPurchase.products[0].linkBarcode(retail, capacity: 1000)
        try secondPurchase.products[0].linkBarcode(sku, capacity: 500)
        let linked = try merge(firstPurchase, secondPurchase)
        try expect(linked.products[0].barcodeCapacities == [retail: 1000, sku: 500], "independent barcode links survive sync")
        try expect(linked.products[0].rolls.count == 3, "both scanned receipts survive sync")
        var wrongSize = secondPurchase
        try wrongSize.products[0].linkBarcode(retail, capacity: 500)
        try conflict("one barcode mapped to different roll weights") { _ = try merge(firstPurchase, wrongSize) }
        var wrongProduct = base
        var blue = Filament(name: "Blue", brand: "SUNLU")
        try blue.linkBarcode(retail, capacity: 1000)
        wrongProduct.products.append(blue)
        try conflict("one barcode mapped to different products") { _ = try merge(firstPurchase, wrongProduct) }

        var knownMatch = base
        try knownMatch.products[0].linkBarcode(retail, capacity: 1000)
        knownMatch.products.append(Filament(name: "Blue", brand: "SUNLU"))
        var unlinked = knownMatch
        unlinked.products[0].barcodeCapacities = nil
        var relinked = unlinked
        try relinked.products[1].linkBarcode(retail, capacity: 750)
        let concurrentPrint = printUsage(knownMatch, id: "orange-print", grams: 10)
        let afterMove = try merge(relinked, concurrentPrint, ancestor: knownMatch)
        try expect(afterMove.products[1].barcodeCapacities == [retail:750] &&
                   afterMove.products[0].barcodeCapacities == nil &&
                   afterMove.usage == concurrentPrint.usage && afterMove.products[0].rolls == concurrentPrint.products[0].rolls,
                   "moving a barcode preserves a concurrent print on its original filament")
        try conflict("removing a match while another device reassigns it") {
            _ = try merge(unlinked, relinked, ancestor: knownMatch)
        }
        try conflict("reassigning a match while another device corrects its weight") {
            var resized = knownMatch
            resized.products[0].barcodeCapacities = [retail:500]
            _ = try merge(relinked, resized, ancestor: knownMatch)
        }

        var undone = a
        undone.usage.removeAll()
        undone.products[0].rolls[0] = roll
        let parallelPrint = printUsage(a, id: "replacement", grams: 75)
        let corrected = try merge(undone, parallelPrint, ancestor: a)
        try expect(corrected.products[0].remaining == 925 && corrected.usage.map(\.id) == ["replacement"], "one device undoes a print while another logs a new print")

        var marked = a
        marked.products[0].rolls[0].left = 975
        marked.usage[0].adjusted = true
        try conflict("roll adjustment vs remote undo") { _ = try merge(marked, undone, ancestor: a) }

        let knownImage = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAOcAZGYAAAAASUVORK5CYII=")!
        var picture = base
        picture.products[0].photo = knownImage
        picture.products[0].photoSource = "https://example.com/orange"
        var relocated = base
        relocated.products[0].location = "Dry box B"
        let movedPhoto = try merge(picture, relocated)
        try expect(movedPhoto.products[0].photo == knownImage && movedPhoto.products[0].photoSource == picture.products[0].photoSource && movedPhoto.products[0].location == "Dry box B", "photo survives unrelated metadata edit")
        try movedPhoto.validate()

        // Persist local and merged snapshots independently, simulating a lost
        // acknowledgement between a successful cloud write and device restart.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("spoolroom-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let localFile = scratch.appendingPathComponent("device.json"), remoteFile = scratch.appendingPathComponent("cloud.json")
        try JSONEncoder().encode(a).write(to: localFile, options: .atomic)
        try JSONEncoder().encode(combined).write(to: remoteFile, options: .atomic)
        let reloaded = try JSONDecoder().decode(InventoryData.self, from: Data(contentsOf: localFile))
        let received = try JSONDecoder().decode(InventoryData.self, from: Data(contentsOf: remoteFile))
        try expect(try merge(reloaded, received) == received, "restart after successful cloud write")

        // A malformed duplicate ID must produce an error, never a crashing dictionary initializer.
        var malformed = base
        malformed.products.append(item)
        do {
            _ = try merge(malformed, base)
            throw InventoryError("Regression: duplicate IDs accepted")
        } catch let error as InventoryError {
            guard error.message.contains("unique") else { throw error }
        }
        print("Inventory merge regressions passed.")
    }
}
