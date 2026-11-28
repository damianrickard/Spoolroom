import Foundation

@main
enum InventoryStoreTests {
    @MainActor
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = InventoryStore(directory: directory)
        let original = Roll(capacity: 1000, left: 1000)
        let product = Filament(name: "Orange", brand: "SUNLU", price: 20, rolls: [original])
        try store.change { $0.products.append(product) }

        try store.logUsage(productID: product.id, rollID: original.id, grams: 100, project: "First print")
        try store.change { $0.products[0].capacity = 500 }
        try store.logUsage(productID: product.id, rollID: original.id, grams: 100, project: "Second print")
        try store.restock(productID: product.id, count: 1, capacity: 500)
        let smaller = store.data.products[0].rolls[1]
        try store.logUsage(productID: product.id, rollID: smaller.id, grams: 100, project: "Smaller roll")

        let reloaded = InventoryStore(directory: directory)
        guard reloaded.data.usage.map(\.costCents) == [400, 200, 200] else {
            throw InventoryError("Each print’s cost must use the capacity of its own roll.")
        }
        try barcodeReceipts(store: reloaded, product: product, directory: directory)
        print("Inventory store regressions passed.")
    }

    @MainActor
    private static func barcodeReceipts(store: InventoryStore, product: Filament, directory: URL) throws {
        let gtin = "00036000291452"
        for value in ["036000291452", "0036000291452", gtin] {
            precondition(SpoolBarcode.canonical(value) == gtin)
        }
        precondition(SpoolBarcode.canonical("12345670") == "00000012345670")
        for invalid in ["12345678", "00000000", "03600A291452", "1234567", "１２３４５６７０"] {
            precondition(SpoolBarcode.canonical(invalid) == nil)
        }
        for (compact, full) in [("04252614","042100005264"), ("01234531","012300000451"),
                                ("01234543","012340000053"), ("01234558","012345000058")] {
            precondition(SpoolBarcode.expandedUPCE(compact) == "00" + full)
        }
        precondition(SpoolBarcode.expandedUPCE("04252619") == nil)
        precondition(SpoolBarcode.vendorCode("SUNLU-PETG/Blk") == "sku:SUNLU-PETG/Blk")
        precondition(SpoolBarcode.canonical("sku: Black ") == "sku: Black ")
        precondition(SpoolBarcode.vendorCode("036000291452") != gtin)
        precondition(SpoolBarcode.vendorCode("bad\u{0}SKU") == nil)

        // Old inventories lack barcodeCapacities entirely.
        precondition(store.data.products[0].barcodeCapacities == nil)
        try store.restock(productID: product.id, count: 4, capacity: 1000, barcode: "036000291452")
        try store.restock(productID: product.id, count: 1, capacity: 1000, barcode: "0036000291452")
        try store.restock(productID: product.id, count: 1, capacity: 500, barcode: "sku:SUNLU-Half")
        let owner = store.data.product(forBarcode: "036000291452")
        precondition(owner?.barcodeCapacities == [gtin: 1000, "sku:SUNLU-Half": 500])
        precondition(owner?.rolls.suffix(6).map(\.capacity) == [1000, 1000, 1000, 1000, 1000, 500])
        precondition(owner?.capacity == 500)

        let other = Filament(name: "Blue", brand: "SUNLU")
        try store.change { $0.products.append(other) }
        let before = store.data
        for (id, weight) in [(other.id, 1000), (product.id, 2000)] {
            var failed = false
            do { try store.restock(productID: id, count: 1, capacity: weight, barcode: gtin) }
            catch is InventoryError { failed = true }
            precondition(failed && store.data == before)
        }
        let backup = try store.exportBackup()
        let restored = try store.previewBackup(backup)
        precondition(restored == before && InventoryStore(directory: directory).data == before)

        let original = BarcodeMatch(productID: product.id, capacity: 1000)
        let corrected = BarcodeMatch(productID: product.id, capacity: 750)
        let moved = BarcodeMatch(productID: other.id, capacity: 750)
        try store.updateBarcodeMatch("036000291452", expected: original, replacement: corrected)
        var expected = before
        expected.products[0].barcodeCapacities?[gtin] = 750
        precondition(store.data == expected)

        func mustReject(_ old: BarcodeMatch, _ new: BarcodeMatch?) throws {
            do { try store.updateBarcodeMatch(gtin, expected: old, replacement: new) }
            catch is InventoryError {
                precondition(store.data == expected && InventoryStore(directory: directory).data == expected)
                return
            }
            throw InventoryError("A stale or invalid barcode correction was accepted.")
        }
        try mustReject(original, nil)
        try mustReject(corrected, BarcodeMatch(productID: "missing", capacity: 750))
        try mustReject(corrected, BarcodeMatch(productID: other.id, capacity: 0))

        try store.updateBarcodeMatch(gtin, expected: corrected, replacement: moved)
        expected.products[0].barcodeCapacities?.removeValue(forKey: gtin)
        expected.products[1].barcodeCapacities = [gtin: 750]
        precondition(store.data == expected && InventoryStore(directory: directory).data == expected)
        try mustReject(corrected, nil)
        try store.restock(productID: other.id, count: 1, capacity: 750, barcode: gtin)
        let newRoll = store.data.products[1].rolls[0]
        precondition(newRoll.capacity == 750 && newRoll.left == 750)
        expected.products[1].rolls.append(newRoll)
        try store.updateBarcodeMatch(gtin, expected: moved, replacement: nil)
        expected.products[1].barcodeCapacities = nil
        precondition(store.data == expected && InventoryStore(directory: directory).data == expected)
        precondition(store.data.product(forBarcode: gtin) == nil)
    }
}
