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
        print("Inventory store regressions passed.")
    }
}
