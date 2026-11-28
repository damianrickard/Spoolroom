import Foundation

private actor CatalogServer {
    var requests: [String] = []
    var conflictingCode = false

    func enableConflict() { conflictingCode = true }

    func read(_ url: URL, limit: Int) throws -> Data {
        guard url.host == "database.openprinttag.org" else { throw InventoryError("Unexpected catalog host") }
        requests.append(url.path)
        let body: String
        switch url.path {
        case "/api/packages.json":
            // Selected fields from OpenPrintTag's published Prusament and Polymaker packages.
            let conflicting = conflictingCode ? """
            ,{"class":"FFF","gtin":"8594173675292","brandId":"prusament","material":{"slug":"another-color"}}
            """ : ""
            body = """
            [{"class":"FFF","gtin":8594173675292,"brandId":"prusament","material":{"slug":"prusament-pla-prusa-orange"},
              "nominal_netto_full_weight":1000,"filament_diameter":1.75},
             {"class":"FFF","gtin":"6938936709978","brandId":"polymaker","material":{"slug":"polymaker-asa-red"},
              "nominal_netto_full_weight":1000,"filament_diameter":1.75},
             {"class":"FFF","brandId":"polymaker","material":{"slug":"polymaker-asa-teal"}}\(conflicting)]
            """
        case "/api/brands/prusament.json":
            body = #"{"name":"Prusament","slug":"prusament"}"#
        case "/api/brands/prusament/materials/prusament-pla-prusa-orange.json":
            body = ##"{"name":"PLA Prusa Orange","class":"FFF","type":"PLA","slug":"prusament-pla-prusa-orange","primary_color":{"color_rgba":"#ff7041ff"}}"##
        case "/api/brands/polymaker.json":
            body = #"{"name":"Polymaker","slug":"polymaker"}"#
        case "/api/brands/polymaker/materials/polymaker-asa-red.json":
            body = ##"{"name":"ASA Red","class":"FFF","type":"ASA","slug":"polymaker-asa-red","primary_color":{"color_rgba":"#d82b1cff"}}"##
        default:
            throw InventoryError("Unexpected catalog URL \(url)")
        }
        let data = Data(body.utf8)
        precondition(data.count < limit)
        return data
    }
}

@main enum BarcodeCatalogTests {
    static func main() async throws {
        let server = CatalogServer()
        let catalog = BarcodeCatalog { try await server.read($0, limit: $1) }
        let manufacturerSKU = try await catalog.match(for: "sku:SUNLU-101")
        let noRequests = await server.requests.isEmpty
        precondition(manufacturerSKU == nil && noRequests)

        let orange = try await catalog.match(for: "8594173675292")
        precondition(orange == BarcodeCatalog.Match(brand: "Prusament", name: "PLA Prusa Orange", material: "PLA",
                                                     colorName: "Prusa Orange", colorHex: "#ff7041", weightGrams: 1000, diameterMM: 1.75))
        let red = try await catalog.match(for: "06938936709978")
        precondition(red?.colorName == "Red" && red?.brand == "Polymaker" && red?.material == "ASA")
        let unknown = try await catalog.match(for: "04006381333931")
        let indexRequests = await server.requests.filter { $0 == "/api/packages.json" }.count
        precondition(unknown == nil && indexRequests == 1)

        await server.enableConflict()
        let ambiguous = BarcodeCatalog { try await server.read($0, limit: $1) }
        let result = try await ambiguous.match(for: "8594173675292")
        precondition(result == nil)

        let unavailable = BarcodeCatalog { _, _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await unavailable.match(for: "8594173675292")
            preconditionFailure("Offline requests should be distinguishable from an unknown product")
        } catch let error as URLError {
            precondition(error.code == .notConnectedToInternet)
        }
        print("Barcode catalog regressions passed.")
    }
}
