import Foundation
import ImageIO

struct InventoryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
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
        func insert(_ id: String) throws {
            guard Self.requiredText(id), identifiers.insert(id).inserted else {
                throw InventoryError("Each filament, roll, and usage entry needs a unique identifier.")
            }
        }
        for p in products {
            try insert(p.id)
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
