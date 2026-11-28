import Foundation

/// Read-only package and material data published by the OpenPrintTag community.
/// https://github.com/OpenPrintTag/openprinttag-database
actor BarcodeCatalog {
    struct Match: Equatable {
        let brand: String
        let name: String
        let material: String?
        let colorName: String?
        let colorHex: String?
        let weightGrams: Int?
        let diameterMM: Double?
    }

    private struct Package: Equatable {
        let brand: String
        let material: String
        let weight: Int?
        let diameter: Double?
    }

    private static let shared = BarcodeCatalog()
    private static let baseURL = URL(string: "https://database.openprinttag.org/api/")!
    private let read: (URL, Int) async throws -> Data
    private var packages: [String: Package] = [:]
    private var refreshed: Date?

    init(read: @escaping (URL, Int) async throws -> Data = BarcodeCatalog.download) {
        self.read = read
    }

    static func lookup(_ barcode: String) async throws -> Match? {
        try await shared.match(for: barcode)
    }

    func match(for barcode: String) async throws -> Match? {
        guard let key = SpoolBarcode.canonical(barcode), !key.hasPrefix("sku:") else { return nil }
        if refreshed.map({ Date().timeIntervalSince($0) >= 86_400 }) ?? true {
            let url = Self.baseURL.appendingPathComponent("packages.json")
            let data = try await read(url, 32 * 1024 * 1024)
            try Task.checkCancellation()
            packages = try Self.packageIndex(data)
            refreshed = Date()
        }
        guard let package = packages[key] else { return nil }
        let brands = Self.baseURL.appendingPathComponent("brands")
        let materialURL = brands.appendingPathComponent(package.brand)
            .appendingPathComponent("materials").appendingPathComponent(package.material + ".json")
        let brandURL = brands.appendingPathComponent(package.brand + ".json")
        async let brandData = read(brandURL, 256 * 1024)
        async let materialData = read(materialURL, 256 * 1024)
        let (brand, material) = try await (Self.object(brandData), Self.object(materialData))
        try Task.checkCancellation()
        guard brand["slug"] as? String == package.brand, material["slug"] as? String == package.material,
              let brandName = Self.label(brand["name"]), let name = Self.label(material["name"]) else {
            throw InventoryError("OpenPrintTag returned incomplete filament details.")
        }
        guard material["class"] as? String == "FFF" else { return nil }
        let type = Self.label(material["type"])
        // Preserve the complete product name when a material line or finish is present.
        var colorName: String?
        if let type, name.lowercased().hasPrefix(type.lowercased() + " ") {
            colorName = Self.label(String(name.dropFirst(type.count + 1)))
        }
        let primary = material["primary_color"] as? [String: Any]
        let rgba = primary?["color_rgba"] as? String ?? ""
        let hex: String? = [7, 9].contains(rgba.utf8.count) && rgba.hasPrefix("#") &&
            rgba.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            ? String(rgba.prefix(7)) : nil
        return Match(brand: brandName, name: name, material: type, colorName: colorName, colorHex: hex,
                     weightGrams: package.weight, diameterMM: package.diameter)
    }

    private static func packageIndex(_ data: Data) throws -> [String: Package] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], !rows.isEmpty else {
            throw InventoryError("OpenPrintTag returned an unreadable package catalog.")
        }
        var index: [String: Package] = [:]
        var ambiguous = Set<String>()
        for row in rows {
            guard row["class"] as? String == "FFF", let gtin = catalogKey(row["gtin"]),
                  let brand = slug(row["brandId"]), let material = slug((row["material"] as? [String: Any])?["slug"]) else { continue }
            let grams = row["nominal_netto_full_weight"] as? Double
            let diameter = row["filament_diameter"] as? Double
            let package = Package(brand: brand, material: material,
                                  weight: grams.flatMap { (1...100_000).contains($0) ? Int($0.rounded()) : nil },
                                  diameter: diameter.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil })
            if let other = index[gtin], other != package { ambiguous.insert(gtin) }
            index[gtin] = package
        }
        for gtin in ambiguous { index.removeValue(forKey: gtin) }
        return index
    }

    private static func catalogKey(_ value: Any?) -> String? {
        // YAML exports some codes as numbers, so restore any leading zeroes before validation.
        let digits = (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
        guard (1...14).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return SpoolBarcode.canonical(String(repeating: "0", count: 14 - digits.utf8.count) + digits)
    }

    private static func slug(_ value: Any?) -> String? {
        guard let value = value as? String, (1...255).contains(value.utf8.count),
              value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return value
    }

    private static func label(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let label = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...200).contains(label.count) ? label : nil
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InventoryError("OpenPrintTag returned unreadable filament details.")
        }
        return result
    }

    static func download(_ url: URL, limit: Int) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20)
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
            throw InventoryError("OpenPrintTag’s catalog is unavailable. You can still link or enter this filament.")
        }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }
}
