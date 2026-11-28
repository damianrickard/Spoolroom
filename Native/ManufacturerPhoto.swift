import SwiftUI
#if os(macOS)
import AppKit
#endif
import ImageIO
import UniformTypeIdentifiers

/// A product page may include several colors. Keep the source alongside each option
/// and leave the final choice to the person holding the spool.
struct ManufacturerPicture: Identifiable {
    let imageURL: URL
    let pageURL: URL
    var title: String
    var priority: Int = 0
    var localImage: Data? = nil
    var id: String { imageURL.absoluteString }
}

enum ManufacturerPhotoError: LocalizedError {
    case invalidURL, noPictures, invalidImage, tooLarge, badResponse(Int)
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Enter a complete http or https product page or image address."
        case .noPictures: return "No product photos were found. Try the image’s direct address, or choose a saved photo."
        case .invalidImage: return "This file could not be opened as a photo. Choose a JPEG, PNG, HEIC, WebP, or another supported image format."
        case .tooLarge: return "The download exceeds 16 MB. Choose a smaller product image."
        case .badResponse(let status): return "The manufacturer returned HTTP \(status). Try a direct image address or a saved photo."
        }
    }
}

enum ManufacturerImages {
    static let sizeLimit = 16 * 1024 * 1024
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 28
        config.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: config)
    }()

    static func webURL(_ value: String, relativeTo base: URL? = nil) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func fetch(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        guard webURL(url.absoluteString) != nil else { throw ManufacturerPhotoError.invalidURL }
        let (stream, response) = try await session.bytes(from: url)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw ManufacturerPhotoError.invalidURL }
        guard (200...299).contains(http.statusCode) else { throw ManufacturerPhotoError.badResponse(http.statusCode) }
        guard http.expectedContentLength <= sizeLimit else { throw ManufacturerPhotoError.tooLarge }
        var bytes = Data()
        if http.expectedContentLength > 0 { bytes.reserveCapacity(Int(http.expectedContentLength)) }
        for try await byte in stream {
            if bytes.count % 32768 == 0 { try Task.checkCancellation() }
            guard bytes.count < sizeLimit else { throw ManufacturerPhotoError.tooLarge }
            bytes.append(byte)
        }
        return (bytes, http)
    }

    /// Decode once and keep a bounded local image. Transcoding drops source metadata.
    static func compactImage(_ data: Data) throws -> Data {
        guard data.count <= sizeLimit else { throw ManufacturerPhotoError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 800,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ManufacturerPhotoError.invalidImage }
        let alpha = [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
        let type: UTType = alpha ? .png : .jpeg
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { throw ManufacturerPhotoError.invalidImage }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ManufacturerPhotoError.invalidImage }
        return output as Data
    }

    static func image(_ candidate: ManufacturerPicture) async throws -> Data {
        if let data = candidate.localImage { return data }
        let (data, _) = try await fetch(candidate.imageURL)
        try Task.checkCancellation()
        return try compactImage(data)
    }

    static func pictures(at url: URL, color: String) async throws -> [ManufacturerPicture] {
        let (bytes, response) = try await fetch(url)
        let page = response.url ?? url
        if let image = try? compactImage(bytes) {
            return [ManufacturerPicture(imageURL: page, pageURL: page, title: "Linked image", localImage: image)]
        }
        var items = [ManufacturerPicture]()
        if let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
            items += productJSON(json, page: page, color: color)
        } else if let html = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) {
            items += productHTML(html, page: page, color: color)
            let parts = page.pathComponents
            if let i = parts.lastIndex(of: "products"), parts.indices.contains(i+1) {
                // Shopify exposes per-variant images in the Ajax product representation.
                var ajax = URLComponents(url:page, resolvingAgainstBaseURL:false)
                let prefix = parts[1..<i].prefix { $0 != "collections" }
                ajax?.path = "/" + (Array(prefix) + ["products", parts[i+1] + ".js"]).joined(separator:"/")
                ajax?.query = nil; ajax?.fragment = nil
                if let ajaxURL = ajax?.url,
                   let (productData, _) = try? await fetch(ajaxURL),
                   let json = try? JSONSerialization.jsonObject(with:productData) as? [String: Any] {
                    items += productJSON(json, page:page, color:color)
                }
            }
        }
        try Task.checkCancellation()
        let result = ranked(items)
        guard !result.isEmpty else { throw ManufacturerPhotoError.noPictures }
        return result
    }

    static func ranked(_ items: [ManufacturerPicture]) -> [ManufacturerPicture] {
        var seen = Set<String>()
        let sorted = items.enumerated().sorted { a, b in
            a.element.priority == b.element.priority ? a.offset < b.offset : a.element.priority > b.element.priority
        }
        var results = [ManufacturerPicture]()
        for (_, candidate) in sorted where seen.insert(candidate.id).inserted {
            results.append(candidate)
            if results.count == 16 { break }
        }
        return results
    }

    private static func text(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func imageStrings(_ value: Any?) -> [String] {
        if let s = value as? String { return [s] }
        if let list = value as? [Any] { return list.flatMap { imageStrings($0) } }
        if let dict = value as? [String: Any] {
            for key in ["src", "url", "contentUrl", "originalSrc"] {
                if let s = dict[key] as? String { return [s] }
            }
        }
        return []
    }

    private static func matchScore(_ color: String, _ label: String) -> Int {
        let words = color.lowercased().split { !$0.isLetter && !$0.isNumber }
        let terms = label.lowercased().split { !$0.isLetter && !$0.isNumber }
        return !words.isEmpty && words.allSatisfy(terms.contains) ? 100 : 0
    }

    static func productJSON(_ json: [String:Any], page: URL, color: String) -> [ManufacturerPicture] {
        let product = (json["product"] as? [String:Any]) ?? json
        var result = [ManufacturerPicture]()
        let selected = URLComponents(url:page, resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "variant" }?.value
        let gallery = product["images"] as? [Any] ?? []
        let variants = product["variants"] as? [[String:Any]] ?? []
        for variant in variants {
            let variantID = text(variant["id"])
            let label = text(variant["title"]) ?? (variant["options"] as? [String])?.joined(separator:" / ") ?? "Product variant"
            var imageList = imageStrings(variant["featured_image"]) + imageStrings(variant["image"])
            if let id = text(variant["image_id"]), imageList.isEmpty {
                imageList = gallery.compactMap { $0 as? [String:Any] }.filter { text($0["id"]) == id }.flatMap { imageStrings($0) }
            }
            var attribution = URLComponents(url:page, resolvingAgainstBaseURL:false)
            if let id = variantID {
                var query = (attribution?.queryItems ?? []).filter { $0.name != "variant" }
                query.append(URLQueryItem(name:"variant", value:id)); attribution?.queryItems = query
            }
            for address in imageList {
                guard let url = webURL(address, relativeTo:page) else { continue }
                let score = 30 + matchScore(color,label) + ((selected != nil && selected == variantID) ? 200 : 0)
                result.append(ManufacturerPicture(imageURL:url, pageURL:attribution?.url ?? page, title:label, priority:score))
            }
        }
        for image in gallery {
            let alt = (image as? [String:Any])?["alt"] as? String
            for address in imageStrings(image) {
                guard let url = webURL(address, relativeTo:page) else { continue }
                let score = matchScore(color, (alt ?? "") + " " + url.deletingPathExtension().lastPathComponent)
                result.append(ManufacturerPicture(imageURL:url, pageURL:page, title:alt ?? "Product gallery", priority:score))
            }
        }
        return result
    }

    private static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern:pattern, options:[.caseInsensitive,.dotMatchesLineSeparators]) else { return [] }
        let s = text as NSString
        return re.matches(in:text, range:NSRange(location:0,length:s.length)).map { hit in
            (0..<hit.numberOfRanges).map { i in
                let range = hit.range(at:i)
                return range.location == NSNotFound ? "" : s.substring(with:range)
            }
        }
    }

    private static func attributes(_ tag: String) -> [String:String] {
        var out = [String:String]()
        for m in matches(#"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, tag) {
            if let value = m[2...4].first(where:{ !$0.isEmpty }) {
                out[m[1].lowercased()] = value.replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:"&#38;",with:"&")
            }
        }
        return out
    }

    static func productHTML(_ html: String, page: URL, color: String) -> [ManufacturerPicture] {
        var items = [ManufacturerPicture]()
        func add(_ value: Any?, label: String, score: Int) {
            for address in imageStrings(value) {
                if let url = webURL(address, relativeTo:page) {
                    items.append(ManufacturerPicture(imageURL:url, pageURL:page, title:label, priority:score))
                }
            }
        }
        for m in matches(#"<meta\b[^>]+>"#, html) {
            let a = attributes(m[0])
            let key = (a["property"] ?? a["name"] ?? "").lowercased()
            if ["og:image", "og:image:url", "og:image:secure_url", "twitter:image", "twitter:image:src"].contains(key) {
                add(a["content"],label:"Product page photo",score:20)
            }
        }
        for m in matches(#"<img\b[^>]+>"#, html) {
            let a = attributes(m[0])
            guard let alt = a["alt"], matchScore(color, alt) > 0,
                  !alt.localizedCaseInsensitiveContains("logo") else { continue }
            let address = a["data-src"] ?? a["data-original"] ?? a["src"]
            if let address, webURL(address, relativeTo:page) != nil {
                add(address, label:alt, score:100)
            }
        }
        func linkedData(_ value: Any) {
            if let arr = value as? [Any] { arr.forEach(linkedData); return }
            guard let obj = value as? [String:Any] else { return }
            let types = (obj["@type"] as? [String]) ?? [obj["@type"] as? String ?? ""]
            if types.contains(where:{ $0.lowercased().hasSuffix("product") || $0.lowercased().hasSuffix("productgroup") }) {
                let name = [text(obj["name"]),text(obj["color"])].compactMap { $0 }.joined(separator:" · ")
                add(obj["image"],label:name.isEmpty ? "Product gallery" : name,score:25 + matchScore(color,name))
            }
            for key in ["@graph", "hasVariant", "mainEntity", "itemListElement", "item"] {
                if let nested = obj[key] { linkedData(nested) }
            }
        }
        for m in matches(#"<script\b([^>]*)>(.*?)</script\s*>"#, html) {
            let a = attributes(m[1])
            let type = (a["type"] ?? "").lowercased()
            guard type.contains("json"), let data = m[2].data(using:.utf8),
                  let json = try? JSONSerialization.jsonObject(with:data) else {continue}
            if type.contains("ld+json") { linkedData(json) }
            else if let product = json as? [String:Any], product["variants"] != nil || product["product"] != nil {
                items += productJSON(product,page:page,color:color)
            }
        }
        return items
    }

    static func importedFile(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount:sizeLimit + 1) ?? Data()
        return try compactImage(bytes)
    }
}

#if os(macOS)
private struct PictureOptions: Identifiable {
    var id = UUID()
    let options: [ManufacturerPicture]
}

struct PhotoEditor: View {
    @Binding var data: Data?
    @Binding var source: String?
    let brand: String
    let material: String
    let colorName: String
    @State private var address = ""
    @State private var manualURL = false
    @State private var options: PictureOptions?
    @State private var message: String?
    @State private var busy = false
    @State private var request: Task<Void, Never>?
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Group {
                    if let data, let image = NSImage(data:data) {
                        Image(nsImage:image).resizable().scaledToFit()
                    } else {
                        Image(systemName:"photo").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width:112,height:100)
                .background(.background.secondary, in:RoundedRectangle(cornerRadius:7))
                .accessibilityLabel(data == nil ? "No filament photo" : "Selected filament photo")
                VStack(alignment:.leading, spacing:7) {
                    HStack {
                        Button("Find manufacturer photos", systemImage:"magnifyingglass") { searchCatalog() }
                            .disabled(!OfficialCatalog.supports(brand:brand) || colorName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    HStack {
                        Button("Paste link…") { manualURL.toggle() }
                        Button("Choose file…") { chooseFile() }
                        if data != nil { Button("Remove") { cancel(); data = nil; source = nil; message = nil } }
                    }
                }
            }
            if !OfficialCatalog.supports(brand:brand) {
                Text("Paste a manufacturer product or image link, or choose a photo from your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if manualURL {
                HStack {
                    TextField("Manufacturer product page or image URL", text:$address)
                        .textFieldStyle(.roundedBorder)
                    Button("Preview") { previewLink() }
                        .disabled(address.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
            if let url = source.flatMap({ ManufacturerImages.webURL($0) }), let host = url.host {
                Link("Photo source · \(host)", destination:url).font(.caption)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .buttonStyle(.bordered)
        .onDisappear { cancel() }
        .onChange(of:brand) { _, _ in resetResults() }
        .onChange(of:material) { _, _ in resetResults() }
        .onChange(of:colorName) { _, _ in resetResults() }
        .sheet(item:$options) { group in
            ManufacturerPicturePicker(options:group.options) { choice, bytes in
                data = bytes
                source = choice.pageURL.absoluteString
                options = nil
            }
        }
    }

    private func resetResults() {
        cancel()
        options = nil
        message = nil
    }

    private func cancel() {
        request?.cancel()
        request = nil
        requestID = UUID()
        busy = false
    }

    private func start(_ work: @escaping () async throws -> [ManufacturerPicture]) {
        cancel()
        message = nil
        options = nil
        busy = true
        let identifier = requestID
        request = Task { @MainActor in
            defer { if requestID == identifier { busy = false } }
            do {
                let hits = try await work()
                try Task.checkCancellation()
                guard requestID == identifier else { return }
                guard !hits.isEmpty else { throw ManufacturerPhotoError.noPictures }
                options = PictureOptions(options:hits)
            } catch {
                guard !Task.isCancelled, requestID == identifier else { return }
                message = error.localizedDescription
            }
        }
    }

    private func searchCatalog() {
        let (brand, material, color) = (brand,material,colorName)
        start {
            let found = try await OfficialCatalog.search(brand:brand, material:material, color:color)
            return ManufacturerImages.ranked(found.map {
                ManufacturerPicture(imageURL:$0.imageURL, pageURL:$0.pageURL, title:$0.title)
            })
        }
    }

    private func previewLink() {
        guard let url = ManufacturerImages.webURL(address) else {
            cancel(); message = ManufacturerPhotoError.invalidURL.localizedDescription; return
        }
        let color = colorName
        start { try await ManufacturerImages.pictures(at:url, color:color) }
    }

    private func chooseFile() {
        let picker = NSOpenPanel()
        picker.title = "Choose a filament photo"
        picker.allowedContentTypes = [.image]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        cancel()
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            data = try ManufacturerImages.importedFile(url)
            source = nil
            message = nil
        } catch { message = error.localizedDescription }
    }
}

private struct ManufacturerPicturePicker: View {
    @Environment(\.dismiss) private var dismiss
    let options: [ManufacturerPicture]
    let choose: (ManufacturerPicture,Data) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Choose a filament photo").font(.title2.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Check the spool and shade against the manufacturer’s photo.")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:150,maximum:215),spacing:12)],alignment:.leading,spacing:12) {
                    ForEach(options) { option in
                        ManufacturerPictureCard(option:option,choose:choose)
                    }
                }
                .padding(2)
            }
        }
        .padding(20)
        .frame(minWidth:530,idealWidth:610,minHeight:360,idealHeight:450)
    }
}

private struct ManufacturerPictureCard: View {
    let option: ManufacturerPicture
    let choose: (ManufacturerPicture,Data) -> Void
    @State private var bytes: Data?
    @State private var error: String?
    @State private var attempt = 0
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            ZStack {
                RoundedRectangle(cornerRadius:6).fill(.white)
                if let bytes, let image = NSImage(data:bytes) {
                    Image(nsImage:image).resizable().scaledToFit().padding(4)
                } else if error == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName:"photo.badge.exclamationmark").foregroundStyle(.gray)
                }
            }
            .frame(height:110)
            .accessibilityLabel(option.title)
            Text(option.title).font(.callout.weight(.medium)).lineLimit(2).help(option.title)
            if let host = option.pageURL.host {
                Link(host, destination:option.pageURL).font(.caption).lineLimit(1)
            }
            if let error {
                Button("Retry preview") { attempt += 1 }.help(error)
            } else {
                Button("Use photo") { if let bytes { choose(option,bytes) } }.disabled(bytes == nil)
            }
        }
        .padding(9)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(.background.secondary,in:RoundedRectangle(cornerRadius:8))
        .task(id:attempt) {
            error = nil
            do {
                let result = try await ManufacturerImages.image(option)
                try Task.checkCancellation()
                bytes = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
#endif
