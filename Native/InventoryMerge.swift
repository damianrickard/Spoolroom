import Foundation

/// Reconciles two inventories against the last snapshot acknowledged by this device.
/// IDs, rather than color names or array indices, identify physical rolls and print events.
enum InventoryMerge {
    struct Conflict: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func combine(base: InventoryData, local: InventoryData, remote: InventoryData) throws -> InventoryData {
        // Also prevents duplicate IDs from reaching Dictionary(uniqueKeysWithValues:).
        // Image decoding is done at the persistence and download boundaries.
        for snapshot in [base, local, remote] {
            try snapshot.validate(checkPhotos: false)
        }
        if local == remote || remote == base { return local }
        if local == base { return remote }

        let usage = try records(base.usage, local.usage, remote.usage, label: "a print entry") { original, here, there in
            try value(original, here, there, field: "a print entry")
        }
        let baseLogs = Ledger(base.usage), localLogs = Ledger(local.usage)
        let remoteLogs = Ledger(remote.usage), mergedLogs = Ledger(usage)
        // A restored backup can change history without changing the final weight.
        // Do not accept a roll deletion over a concurrent edit to its print history.
        let localRolls = Set(local.products.flatMap { $0.rolls.map(\.id) })
        let remoteRolls = Set(remote.products.flatMap { $0.rolls.map(\.id) })
        for product in base.products {
            for roll in product.rolls {
                let localDeleted = !localRolls.contains(roll.id)
                let remoteDeleted = !remoteRolls.contains(roll.id)
                guard localDeleted != remoteDeleted else { continue }
                let survivingLogs = localDeleted ? remoteLogs[roll.id] : localLogs[roll.id]
                if survivingLogs != baseLogs[roll.id] {
                    throw Conflict(reason: "A roll of \(product.name) was removed on one device while its print history changed on the other.")
                }
            }
        }
        var products = try records(base.products, local.products, remote.products, label: "a filament") { original, here, there in
            var result = original
            let field = "\(original.brand) \(original.name)"
            func attribute<T: Equatable>(_ key: WritableKeyPath<Filament, T>, _ title: String) throws {
                result[keyPath: key] = try value(original[keyPath: key], here[keyPath: key], there[keyPath: key],
                                                  field: "\(field)’s \(title)")
            }

            try attribute(\.name, "color name")
            try attribute(\.brand, "brand")
            try attribute(\.material, "material")
            try attribute(\.hex, "swatch")
            try attribute(\.variant, "product line")
            try attribute(\.location, "location")
            try attribute(\.notes, "notes")
            try attribute(\.diameter, "diameter")
            try attribute(\.capacity, "default roll weight")
            try attribute(\.price, "price")
            try attribute(\.threshold, "stock threshold")
            // An imported image and its attribution must travel together.
            let picture = try value(Photo(original), Photo(here), Photo(there), field: "\(field)’s photo")
            result.photo = picture.bytes
            result.photoSource = picture.source
            result.wanted = try shoppingQuantity(original, here, there)

            result.rolls = try records(original.rolls, here.rolls, there.rolls, label: "a roll of \(field)") { old, left, right in
                let label = "a roll of \(field)"
                var roll = old
                roll.location = try value(old.location, left.location, right.location, field: "\(label)’s location")
                let balance = try rollBalance(Balance(old), Balance(left), Balance(right),
                                              baseLogs: baseLogs[old.id], localLogs: localLogs[old.id],
                                              remoteLogs: remoteLogs[old.id], mergedLogs: mergedLogs[old.id],
                                              label: label)
                roll.capacity = balance.capacity
                roll.left = balance.left
                roll.opened = balance.opened
                return roll
            }
            return result
        }
        let links = try mergeBarcodeMatches(base, local, remote)
        for index in products.indices {
            products[index].barcodeCapacities = links[products[index].id]
        }
        // New prints go ahead of older acknowledged prints with the same date.
        let existing = Set(base.usage.map(\.id))
        let ordered = usage.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            return !existing.contains(a.id) && existing.contains(b.id)
        }
        let result = InventoryData(products: products, usage: ordered)
        do {
            try result.validate(checkPhotos: false)
        } catch {
            // The individual snapshots passed validation. A collision introduced
            // by combining them needs a choice between those two snapshots.
            throw Conflict(reason: error.localizedDescription)
        }
        return result
    }

    // Filament and roll size form a single barcode match. Reconciling per
    // product would silently accept a reassignment over a concurrent unlink.
    private static func mergeBarcodeMatches(_ base: InventoryData, _ local: InventoryData, _ remote: InventoryData) throws -> [String: [String: Int]] {
        func index(_ snapshot: InventoryData) -> [String: BarcodeMatch] {
            var matches: [String: BarcodeMatch] = [:]
            for product in snapshot.products {
                for (key, grams) in product.barcodeCapacities ?? [:] {
                    matches[key] = BarcodeMatch(productID: product.id, capacity: grams)
                }
            }
            return matches
        }
        let before = index(base), here = index(local), there = index(remote)
        var byProduct: [String: [String: Int]] = [:]
        for key in Set(before.keys).union(here.keys).union(there.keys) {
            if let match = try value(before[key], here[key], there[key], field: "the match for barcode \(key)") {
                byProduct[match.productID, default: [:]][key] = match.capacity
            }
        }
        return byProduct
    }

    private struct Photo: Equatable {
        let bytes: Data?
        let source: String?
        init(_ item: Filament) { bytes = item.photo; source = item.photoSource }
    }

    private struct Balance: Equatable {
        var capacity: Int
        var left: Int
        var opened: Bool
        init(_ roll: Roll) { capacity = roll.capacity; left = roll.left; opened = roll.opened }
    }

    private typealias Events = [String: Usage]
    private struct Ledger {
        private var entries: [String: Events] = [:]
        init(_ usage: [Usage]) {
            for entry in usage { entries[entry.roll, default: [:]][entry.id] = entry }
        }
        subscript(_ id: String) -> Events { entries[id] ?? [:] }
    }

    private static func value<T: Equatable>(_ base: T, _ local: T, _ remote: T, field: String) throws -> T {
        if local == remote || remote == base { return local }
        if local == base { return remote }
        throw Conflict(reason: "Both devices changed \(field).")
    }

    private static func records<T: Identifiable & Equatable>(
        _ base: [T], _ local: [T], _ remote: [T], label: String,
        merge: (T, T, T) throws -> T
    ) throws -> [T] where T.ID == String {
        func indexed(_ values: [T]) -> [String: T] {
            Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
        }
        let b = indexed(base), l = indexed(local), r = indexed(remote)
        let ids = remote.map(\.id) + local.map(\.id).filter { r[$0] == nil }
        return try ids.compactMap { id in
            if let prior = b[id], let here = l[id], let there = r[id] {
                // Even equal roll weights may result from two distinct prints.
                return try merge(prior, here, there)
            }
            return try value(b[id], l[id], r[id], field: label)
        }
    }

    private static func shoppingQuantity(_ base: Filament, _ local: Filament, _ remote: Filament) throws -> Int {
        let existing = Set(base.rolls.map(\.id))
        let here = Set(local.rolls.map(\.id)).subtracting(existing)
        let there = Set(remote.rolls.map(\.id)).subtracting(existing)
        let localReceipt = !here.isEmpty && local.wanted == max(0, base.wanted - here.count)
        let remoteReceipt = !there.isEmpty && remote.wanted == max(0, base.wanted - there.count)
        if localReceipt && remoteReceipt {
            return max(0, base.wanted - here.union(there).count)
        }
        if localReceipt && local.wanted != base.wanted && remote.wanted != base.wanted && !remoteReceipt ||
            remoteReceipt && remote.wanted != base.wanted && local.wanted != base.wanted && !localReceipt {
            throw Conflict(reason: "One device received rolls of \(base.name) while the other changed the shopping quantity.")
        }
        return try value(base.wanted, local.wanted, remote.wanted, field: "\(base.name)’s shopping quantity")
    }

    private static func rollBalance(
        _ base: Balance, _ local: Balance, _ remote: Balance,
        baseLogs: Events, localLogs: Events, remoteLogs: Events, mergedLogs: Events, label: String
    ) throws -> Balance {
        if local == remote && localLogs == remoteLogs { return local }
        if local == base && localLogs == baseLogs { return remote }
        if remote == base && remoteLogs == baseLogs { return local }

        // A logged print or an undo has an identifiable delta. Manual weight and
        // condition changes have no event IDs, so combining them here would guess.
        func replay(_ events: Events) -> Balance? {
            var result = base
            var returnedSealed = false
            var consumed = false
            for (id, previous) in baseLogs {
                if let current = events[id] {
                    guard previous == current else { return nil }
                } else {
                    guard previous.adjusted != true else { return nil }
                    result.left += previous.grams
                    if previous.wasSealed == true { returnedSealed = true }
                }
            }
            for (id, next) in events where baseLogs[id] == nil {
                guard next.adjusted != true else { return nil }
                result.left -= next.grams
                consumed = true
            }
            guard (0...result.capacity).contains(result.left) else { return nil }
            if result.left < result.capacity || consumed { result.opened = true }
            else if returnedSealed { result.opened = false }
            return result
        }
        guard replay(localLogs) == local, replay(remoteLogs) == remote,
              let result = replay(mergedLogs) else {
            throw Conflict(reason: "The two edits to \(label) cannot be reconciled within its recorded weight. Review the local and iCloud inventories.")
        }
        return result
    }
}
