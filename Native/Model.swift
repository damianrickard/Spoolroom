import Foundation
import ImageIO

struct InventoryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum SpoolBarcode {
    /// GTINs are numeric identifiers. Keep leading zeros and compare all retail formats at 14 digits.
    static func canonical(_ input: String) -> String? {
        if input.hasPrefix("sku:") { return vendorCode(String(input.dropFirst(4))) }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.utf8
        guard [8, 12, 13, 14].contains(digits.count),
              digits.allSatisfy({ (48...57).contains($0) }), digits.contains(where: { $0 != 48 }) else { return nil }
        let sum = digits.reversed().enumerated().reduce(0) { total, entry in
            total + Int(entry.element - 48) * (entry.offset.isMultiple(of: 2) ? 1 : 3)
        }
        guard sum.isMultiple(of: 10) else { return nil }
        return String(repeating: "0", count: 14 - digits.count) + value
    }

    /// Linear manufacturer SKUs may be case sensitive and use the same digits as a GTIN.
    static func vendorCode(_ input: String) -> String? {
        let bytes = input.utf8
        guard (1...128).contains(bytes.count), bytes.contains(where: { $0 != 32 }),
              bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return "sku:" + input
    }

    /// UPC-E and EAN-8 are both eight digits. Only use this decoder for the UPC-E symbology.
    static func expandedUPCE(_ input: String) -> String? {
        let digits = Array(input.utf8)
        guard digits.count == 8, digits[0] == 48 || digits[0] == 49,
              digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let parts: [String]
        func group(_ range: ClosedRange<Int>) -> String { String(decoding: digits[range], as: UTF8.self) }
        switch digits[6] {
        case 48...50: parts = [group(0...2), group(6...6), "0000", group(3...5)]
        case 51:      parts = [group(0...3), "00000", group(4...5)]
        case 52:      parts = [group(0...4), "00000", group(5...5)]
        default:      parts = [group(0...5), "0000", group(6...6)]
        }
        return canonical(parts.joined() + group(7...7))
    }
}

struct BarcodeMatch: Equatable {
    let productID: String
    let capacity: Int
}

struct Roll: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var capacity = 1000
    var left = 1000
    var opened = false
    var location: String?
}

struct Filament: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var name = ""
    var brand = ""
    var material = "PLA"
    var hex = "#92A989"
    var variant = ""
    var location = ""
    var notes = ""
    var diameter = 1.75
    var capacity = 1000
    var price = 0.0
    var threshold = 200
    var wanted = 0
    var rolls: [Roll] = []
    var photo: Data?
    var photoSource: String?
    // Absent in older inventories. A package barcode remembers its own spool size.
    var barcodeCapacities: [String: Int]?

    mutating func linkBarcode(_ barcode: String, capacity: Int) throws {
        guard let key = SpoolBarcode.canonical(barcode), (1...100_000).contains(capacity) else {
            throw InventoryError("Enter a valid package barcode and roll weight.")
        }
        var links = barcodeCapacities ?? [:]
        if let saved = links[key], saved != capacity {
            throw InventoryError("This barcode is already linked to a \(saved) g roll. Scan it again to review the saved match.")
        }
        links[key] = capacity
        barcodeCapacities = links
    }

    var remaining: Int { rolls.reduce(0) { $0 + $1.left } }
    var liveCount: Int { rolls.filter { $0.left > 0 }.count }
    var low: Bool { remaining <= threshold }
}

struct Usage: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var product: String
    var roll: String
    var name: String
    var brand: String
    var material: String
    var hex: String
    var grams: Int
    var date: String
    var project: String
    var costCents: Int?
    var wasSealed: Bool?
    var adjusted: Bool?
}

struct InventoryData: Codable, Equatable {
    var version = 1
    var products: [Filament] = []
    var usage: [Usage] = []

    func validate(checkPhotos: Bool = true) throws {
        guard version == 1 else { throw InventoryError("This inventory was saved in an unsupported format.") }
        var identifiers: Set<String> = []
        var barcodes: Set<String> = []
        func insert(_ id: String) throws {
            guard Self.requiredText(id), identifiers.insert(id).inserted else {
                throw InventoryError("Each filament, roll, and usage entry needs a unique identifier.")
            }
        }
        for p in products {
            try insert(p.id)
            for (key, capacity) in p.barcodeCapacities ?? [:] {
                guard SpoolBarcode.canonical(key) == key, (1...100_000).contains(capacity) else {
                    throw InventoryError("A barcode or its roll weight is invalid for \(p.name).")
                }
                guard barcodes.insert(key).inserted else {
                    throw InventoryError("The same package barcode is linked to more than one filament.")
                }
            }
            guard [p.name, p.brand, p.material].allSatisfy(Self.requiredText),
                  p.variant.count <= 200, p.location.count <= 200, p.notes.count <= 3000,
                  Self.validHex(p.hex) else {
                throw InventoryError("Enter a brand, material, and color name of up to 200 characters, and a six-digit color swatch.")
            }
            guard (1...100_000).contains(p.capacity), (0...1_000_000).contains(p.threshold),
                  (0...999).contains(p.wanted), (0...100_000).contains(p.price),
                  p.diameter > 0, p.diameter <= 10 else {
                throw InventoryError("Check the weight, price, diameter, and restock quantities for \(p.name).")
            }
            if let image = p.photo, checkPhotos { try Self.validatePhoto(image) }
            guard (p.photoSource?.utf8.count ?? 0) <= 32_768 else {
                throw InventoryError("The image source address is too long.")
            }
            for roll in p.rolls {
                try insert(roll.id)
                guard (1...100_000).contains(roll.capacity), (0...roll.capacity).contains(roll.left),
                      (roll.location?.count ?? 0) <= 200, roll.opened || roll.left == roll.capacity else {
                    throw InventoryError("A roll of \(p.name) has an invalid weight or condition.")
                }
            }
        }
        for entry in usage {
            try insert(entry.id)
            guard [entry.product, entry.roll, entry.name, entry.brand, entry.material].allSatisfy(Self.requiredText),
                  entry.project.count <= 200, Self.validHex(entry.hex), (1...100_000).contains(entry.grams),
                  (0...1_000_000_000_000).contains(entry.costCents ?? 0), Self.validDay(entry.date) else {
                throw InventoryError("A print history entry contains an invalid date, weight, or filament reference.")
            }
            // Product and roll snapshots remain useful after the original product is deleted.
        }
    }

    func product(forBarcode barcode: String) -> Filament? {
        guard let key = SpoolBarcode.canonical(barcode) else { return nil }
        return products.first { $0.barcodeCapacities?[key] != nil }
    }

    private static func requiredText(_ s: String) -> Bool {
        s.count <= 200 && !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func validHex(_ s: String) -> Bool {
        let utf8 = s.utf8
        return utf8.count == 7 && utf8.first == 35 && utf8.dropFirst().allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func dayString(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private static func validDay(_ value: String) -> Bool {
        let parts = value.split(separator: "-")
        guard value.utf8.count == 10, parts.count == 3, parts.map(\.count) == [4, 2, 2],
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year > 0 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let dateParts = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: dateParts) else { return false }
        let normalized = calendar.dateComponents([.year, .month, .day], from: date)
        return normalized.year == year && normalized.month == month && normalized.day == day
    }

    static func validatePhoto(_ bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let uti = CGImageSourceGetType(source),
              ["public.jpeg", "public.png", "public.heic", "public.heif", "org.webmproject.webp", "com.compuserve.gif", "public.tiff"].contains(uti as String),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height) else {
            throw InventoryError("Spool photos must be readable images up to 8 MB and 8192 pixels per side.")
        }
    }

    func indices(productID: String, rollID: String) throws -> (product: Int, roll: Int) {
        guard let p = products.firstIndex(where: { $0.id == productID }),
              let r = products[p].rolls.firstIndex(where: { $0.id == rollID }) else {
            throw InventoryError("The selected filament or roll is no longer in the inventory.")
        }
        return (p, r)
    }

    func csv(history: Bool) -> Data {
        var rows: [[String]] = []
        if history {
            rows.append(["Date", "Project", "Brand", "Material", "Color", "Color hex", "Filament ID", "Spool ID", "Used (g)", "Estimated cost (USD)"])
            for u in usage {
                rows.append([u.date, u.project, u.brand, u.material, u.name, u.hex, u.product, u.roll, String(u.grams), u.costCents.map { String(format: "%.2f", Double($0) / 100) } ?? ""])
            }
        } else {
            rows.append(["Brand", "Material", "Variant", "Color", "Color hex", "Diameter (mm)", "Location", "Filament ID", "Spool number", "Spool ID", "Status", "Spool size (g)", "Remaining (g)", "Price per roll (USD)", "Low-stock threshold (g)", "Planned purchase (spools)", "Notes", "Photo source"])
            for p in products {
                let prefix = [p.brand, p.material, p.variant, p.name, p.hex, String(p.diameter)]
                let suffix = [String(p.price), String(p.threshold), String(p.wanted), p.notes, p.photoSource ?? ""]
                if p.rolls.isEmpty {
                    rows.append(prefix + [p.location, p.id, "", "", "Out of stock", String(p.capacity), "0"] + suffix)
                }
                for (i, roll) in p.rolls.enumerated() {
                    let status = roll.left == 0 ? "Empty" : (roll.opened ? "Open" : "Sealed")
                    let location = roll.location.flatMap { $0.isEmpty ? nil : $0 } ?? p.location
                    rows.append(prefix + [location, p.id, String(i + 1), roll.id, status, String(roll.capacity), String(roll.left)] + suffix)
                }
            }
        }

        func quoted(_ value: String) -> String {
            var escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            if let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first, "=+-@".contains(first) {
                escaped = "'" + escaped
            }
            return "\"" + escaped + "\""
        }
        let text = rows.map { $0.map(quoted).joined(separator: ",") }.joined(separator: "\r\n")
        return Data(("\u{FEFF}" + text + "\r\n").utf8)
    }
}
