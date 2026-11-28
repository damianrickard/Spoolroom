import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ImportedSpoolPhoto: Transferable {
    let bytes: Data

    // Read the provider's temporary file inside its callback, before Photos releases it.
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try ImportedSpoolPhoto(bytes: ManufacturerImages.importedFile(file.file))
        }
    }
}

private struct MobilePhotoChoices: Identifiable {
    let id = UUID()
    let pictures: [ManufacturerPicture]
}

private enum PhotoImportResult {
    case attachment(Data)
    case choices([ManufacturerPicture])
}

struct MobilePhotoEditor: View {
    @Binding var data: Data?
    @Binding var source: String?
    let brand: String
    let material: String
    let colorName: String

    @State private var librarySelection: PhotosPickerItem?
    @State private var showFiles = false
    @State private var showLink = false
    @State private var address = ""
    @State private var choices: MobilePhotoChoices?
    @State private var message: String?
    @State private var currentTask: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var isWorking = false

    private var hasManufacturer: Bool { OfficialCatalog.supports(brand: brand) }
    private var hasSearchTerms: Bool {
        !material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !colorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 165)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Selected filament photo")
            }

            if hasManufacturer {
                Button(action: searchStore) { Label("Find manufacturer photos", systemImage: "magnifyingglass") }
                    .disabled(!hasSearchTerms)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { importButtons }
                VStack(alignment: .leading, spacing: 14) { importButtons }
            }
            if showLink {
                TextField("Manufacturer page or image URL", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(previewLink)
                Button("Preview link", action: previewLink)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if isWorking {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading photos…").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", action: cancel)
                }
            } else if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if let source, let page = ManufacturerImages.webURL(source), let host = page.host {
                Link("Photo source · \(host)", destination: page).font(.footnote)
            }
            if data != nil {
                Button("Remove photo", role: .destructive) {
                    cancel()
                    data = nil
                    source = nil
                    message = nil
                }
            }
        }
        .buttonStyle(.borderless)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                start { .attachment(try await Self.importFile(url)) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription }
            }
        }
        .onChange(of: librarySelection) { _, selected in
            guard let selected else { return }
            librarySelection = nil
            start {
                guard let photo = try await selected.loadTransferable(type: ImportedSpoolPhoto.self) else {
                    throw ManufacturerPhotoError.invalidImage
                }
                return .attachment(photo.bytes)
            }
        }
        .onChange(of: brand) { _, _ in resetLookup() }
        .onChange(of: material) { _, _ in resetLookup() }
        .onChange(of: colorName) { _, _ in resetLookup() }
        .onDisappear { cancel() }
        .sheet(item: $choices) { result in
            NavigationStack {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148))], alignment: .leading, spacing: 16) {
                        ForEach(result.pictures) { picture in
                            MobilePhotoCandidate(picture: picture) { bytes in
                                data = bytes
                                source = picture.pageURL.absoluteString
                                choices = nil
                            }
                        }
                    }.padding()
                }
                .navigationTitle("Choose a spool photo")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { choices = nil }
                    }
                }
            }
        }
    }

    @ViewBuilder private var importButtons: some View {
        PhotosPicker(selection: $librarySelection, matching: .images) {
            Label("Photos", systemImage: "photo")
        }
        Button { showFiles = true } label: { Label("Files", systemImage: "folder") }
        Button { showLink.toggle() } label: { Label("Product link", systemImage: "link") }
    }

    private nonisolated static func importFile(_ url: URL) async throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try ManufacturerImages.importedFile(url)
    }

    private func resetLookup() {
        cancel()
        choices = nil
        message = nil
    }

    private func cancel() {
        requestID = UUID()
        currentTask?.cancel()
        currentTask = nil
        isWorking = false
    }

    private func start(_ fetch: @escaping () async throws -> PhotoImportResult) {
        cancel()
        let id = requestID
        choices = nil
        message = nil
        isWorking = true
        currentTask = Task { @MainActor in
            defer { if requestID == id { isWorking = false; currentTask = nil } }
            do {
                let result = try await fetch()
                try Task.checkCancellation()
                guard requestID == id else { return }
                switch result {
                case .attachment(let bytes):
                    data = bytes
                    source = nil
                case .choices(let pictures):
                    guard !pictures.isEmpty else { throw ManufacturerPhotoError.noPictures }
                    choices = MobilePhotoChoices(pictures: pictures)
                }
            } catch {
                if !Task.isCancelled && requestID == id { message = error.localizedDescription }
            }
        }
    }

    private func previewLink() {
        guard let url = ManufacturerImages.webURL(address) else {
            cancel()
            message = ManufacturerPhotoError.invalidURL.localizedDescription
            return
        }
        let color = colorName
        start { .choices(try await ManufacturerImages.pictures(at: url, color: color)) }
    }

    private func searchStore() {
        let (brand, material, color) = (brand, material, colorName)
        start {
            let hits = try await OfficialCatalog.search(brand: brand, material: material, color: color)
            let pictures = hits.map { ManufacturerPicture(imageURL: $0.imageURL, pageURL: $0.pageURL, title: $0.title) }
            return .choices(ManufacturerImages.ranked(pictures))
        }
    }
}

private struct MobilePhotoCandidate: View {
    let picture: ManufacturerPicture
    let select: (Data) -> Void
    @State private var imageBytes: Data?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.white)
                if let imageBytes, let image = UIImage(data: imageBytes) {
                    Image(uiImage: image).resizable().scaledToFit().padding(6)
                } else if failure == nil {
                    ProgressView()
                } else {
                    Image(systemName: "photo").foregroundStyle(.gray)
                }
            }
            .frame(height: 116)
            .accessibilityLabel(picture.title)
            Text(picture.title).font(.subheadline.weight(.medium))
            if let host = picture.pageURL.host {
                Link(host, destination: picture.pageURL).font(.caption)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
                Button("Retry preview") { retry += 1 }
            } else {
                Button("Use photo") { if let imageBytes { select(imageBytes) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(imageBytes == nil)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .task(id: retry) {
            failure = nil
            do {
                let bytes = try await ManufacturerImages.image(picture)
                try Task.checkCancellation()
                imageBytes = bytes
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
