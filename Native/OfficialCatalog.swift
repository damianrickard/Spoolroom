import Foundation

struct CatalogPhoto: Identifiable {
    let title: String
    let imageURL: URL
    let pageURL: URL
    var id: String { imageURL.absoluteString }
}

/// Public product and variant information from each manufacturer's US storefront.
enum OfficialCatalog {
    private struct Shop {
        let host: String
        let aliases: [String]
        var root: URL { URL(string: "https://" + host)! }
    }

    private static let shops = [
        Shop(host: "store.sunlu.com", aliases: ["sunlu"]),
        Shop(host: "shop.polymaker.com", aliases: ["polymaker", "panchroma", "fiberon"]),
        Shop(host: "bambulab-us.myshopify.com", aliases: ["bambu", "bambulab", "bambulabs"]),
        Shop(host: "overture3d.com", aliases: ["overture", "overture3d"]),
        Shop(host: "us.esun3dstore.com", aliases: ["esun", "esun3d"])
    ]

    private enum CatalogError: LocalizedError {
        case unsupported, emptyQuery, unavailable, oversized
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Paste this manufacturer's product link to find photos."
            case .emptyQuery: return "Enter the material and color name first."
            case .unavailable: return "The store could not return its catalog. Try a manufacturer product link."
            case .oversized: return "The store returned too much data. Try a specific product link."
            }
        }
    }

    private struct ProductSuggestion {
        let handle: String
        let photo: CatalogPhoto?
    }

    private struct RankedPhoto {
        var score: Int
        var photo: CatalogPhoto
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().replacingOccurrences(of: "grey", with: "gray")
            .replacingOccurrences(of: "pet-g", with: "petg")
            .replacingOccurrences(of: "+", with: " plus ")
    }

    private static func words(_ text: String) -> Set<String> {
        Set(normalized(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    private static func shop(for brand: String) -> Shop? {
        let name = normalized(brand).filter { $0.isLetter || $0.isNumber }
        return shops.first { $0.aliases.contains(name) }
    }

    static func supports(brand: String) -> Bool { shop(for: brand) != nil }

    private static func webURL(_ value: Any?, base: URL) -> URL? {
        guard let value = value as? String, !value.isEmpty,
              let url = URL(string: value, relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    private static func imageURL(_ entry: [String: Any], relativeTo page: URL) -> URL? {
        let featured = entry["featured_image"] as? [String: Any]
        let media = entry["featured_media"] as? [String: Any]
        let preview = media?["preview_image"] as? [String: Any]
        for value in [featured?["src"], featured?["url"], entry["featured_image"],
                      preview?["src"], entry["image"]] {
            if let url = webURL(value, base: page) { return url }
        }
        return nil
    }

    private static func safeHandle(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 250 &&
        value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func suggestions(for query: String, shop: Shop, session: URLSession) async throws -> [ProductSuggestion] {
        let endpoint = shop.root.appendingPathComponent("search/suggest.json")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "resources[type]", value: "product"),
            URLQueryItem(name: "resources[limit]", value: "8"),
            URLQueryItem(name: "resources[options][fields]", value: "title,product_type,variants.title,variants.sku"),
            URLQueryItem(name: "resources[options][unavailable_products]", value: "last")
        ]
        let json = try await requestJSON(components.url!, session: session)
        guard let resources = json["resources"] as? [String: Any],
              let results = resources["results"] as? [String: Any],
              let products = results["products"] as? [[String: Any]] else { throw CatalogError.unavailable }

        return products.compactMap { info in
            guard let handle = info["handle"] as? String, safeHandle(handle) else { return nil }
            let page = shop.root.appendingPathComponent("products/" + handle)
            let title = info["title"] as? String ?? handle
            let fallback = imageURL(info, relativeTo: page).map {
                CatalogPhoto(title: "Product photo · " + title, imageURL: $0, pageURL: page)
            }
            return ProductSuggestion(handle: handle, photo: fallback)
        }
    }

    private static func requestJSON(_ url: URL, session: URLSession) async throws -> [String: Any] {
        let data = try await requestData(url, accept: "application/json", session: session)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CatalogError.unavailable
        }
        return json
    }

    private static func requestData(_ url: URL, accept: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            bytes.task.cancel()
            throw CatalogError.unavailable
        }
        let limit = 3_000_000
        guard response.expectedContentLength <= limit else {
            bytes.task.cancel()
            throw CatalogError.oversized
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw CatalogError.oversized
            }
            data.append(byte)
        }
        return data
    }

    // Some storefronts disable predictive search but serve a regular product search page.
    private static func searchPage(material: String, shop: Shop, session: URLSession) async throws -> [ProductSuggestion] {
        var components = URLComponents(url: shop.root.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: material), URLQueryItem(name: "type", value: "product")]
        let data = try await requestData(components.url!, accept: "text/html", session: session)
        var html = String(decoding: data, as: UTF8.self)
        if let main = html.range(of: "<main", options: .caseInsensitive) {
            html = String(html[main.lowerBound...])
        }
        let pattern = #"(?i)href\s*=\s*["'][^"'<>]*?/products/([^"'/?#<>]+)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let text = html as NSString
        let links = regex.matches(in: html, range: NSRange(location: 0, length: text.length))
        var seen = Set<String>()
        let handles = links.compactMap { result -> String? in
            let handle = text.substring(with: result.range(at: 1))
            return safeHandle(handle) && seen.insert(handle).inserted ? handle : nil
        }
        // Links for featured products and accessories can appear on search pages.
        let requested = words(material)
        return handles.filter { requested.isSubset(of: words($0)) }.prefix(8).map {
            ProductSuggestion(handle: $0, photo: nil)
        }
    }

    private static func photos(in product: [String: Any], page: URL, material: String, color: String) -> [RankedPhoto] {
        guard let title = product["title"] as? String else { return [] }
        let productWords = words(title + " " + page.lastPathComponent)
        let materialWords = words(material)
        let colorWords = words(color)
        var options: [RankedPhoto] = []
        for variant in product["variants"] as? [[String: Any]] ?? [] {
            let label = variant["title"] as? String ?? ""
            let variantWords = words(label)
            let allWords = productWords.union(variantWords)
            guard materialWords.isSubset(of: allWords), colorWords.isSubset(of: allWords),
                  let image = imageURL(variant, relativeTo: page),
                  let identifier = variant["id"] as? NSNumber else { continue }
            let optionsText = variant["options"] as? [String] ?? label.components(separatedBy: " / ")
            let exactOption = optionsText.contains { words($0) == colorWords }
            var score = 100
            if exactOption { score += 30 }
            if variantWords.contains("spool") { score += 6 }
            if variantWords.contains("usa") { score += 3 }
            var link = URLComponents(url: page, resolvingAgainstBaseURL: false)!
            link.queryItems = [URLQueryItem(name: "variant", value: identifier.stringValue)]
            let photo = CatalogPhoto(title: title + " · " + label, imageURL: image, pageURL: link.url!)
            options.append(RankedPhoto(score: score, photo: photo))
        }
        if options.isEmpty, materialWords.isSubset(of: productWords),
           let image = imageURL(product, relativeTo: page) {
            let photo = CatalogPhoto(title: "Product photo · " + title, imageURL: image, pageURL: page)
            options.append(RankedPhoto(score: colorWords.isSubset(of: productWords) ? 25 : 0, photo: photo))
        }
        return options
    }

    static func search(brand: String, material: String, color: String) async throws -> [CatalogPhoto] {
        guard let shop = shop(for: brand) else { throw CatalogError.unsupported }
        guard !words(material).isEmpty, !words(color).isEmpty else { throw CatalogError.emptyQuery }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var hits: [ProductSuggestion] = []
        do {
            hits = try await suggestions(for: material + " " + color, shop: shop, session: session)
            if hits.isEmpty {
                hits = try await suggestions(for: material, shop: shop, session: session)
            }
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .cancelled].contains(error.code) {
            throw error
        } catch {
            try Task.checkCancellation()
        }
        if hits.isEmpty {
            hits = try await searchPage(material: material, shop: shop, session: session)
        }
        try Task.checkCancellation()
        let possible = await withTaskGroup(of: [RankedPhoto].self, returning: [RankedPhoto].self) { group in
            for item in hits.prefix(8) {
                group.addTask {
                    let page = shop.root.appendingPathComponent("products/" + item.handle)
                    do {
                        let product = try await requestJSON(page.appendingPathExtension("js"), session: session)
                        return photos(in: product, page: page, material: material, color: color)
                    } catch {
                        guard !Task.isCancelled else { return [] }
                        let productLabel = item.photo?.title ?? item.handle.replacingOccurrences(of: "-", with: " ")
                        guard words(material).isSubset(of: words(productLabel + " " + item.handle)) else { return [] }
                        if let data = try? await requestData(page, accept: "text/html", session: session) {
                            let html = String(decoding: data, as: UTF8.self)
                            let pictures = ManufacturerImages.productHTML(html, page: page, color: color)
                            let matches = pictures.filter { words(color).isSubset(of: words($0.title)) }
                            if !matches.isEmpty {
                                return matches.prefix(4).map {
                                    RankedPhoto(score: 75, photo: CatalogPhoto(title: $0.title, imageURL: $0.imageURL, pageURL: $0.pageURL))
                                }
                            }
                            if let first = ManufacturerImages.ranked(pictures).first {
                                return [RankedPhoto(score: -1, photo: CatalogPhoto(title: "Product photo · " + item.handle, imageURL: first.imageURL, pageURL: page))]
                            }
                        }
                        return item.photo.map { [RankedPhoto(score: -1, photo: $0)] } ?? []
                    }
                }
            }
            var results: [RankedPhoto] = []
            for await batch in group { results.append(contentsOf: batch) }
            return results
        }
        try Task.checkCancellation()
        let sorted = possible.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.photo.title < $1.photo.title
        }
        var seen: Set<URL> = []
        return Array(sorted.compactMap { seen.insert($0.photo.imageURL).inserted ? $0.photo : nil }.prefix(12))
    }
}
