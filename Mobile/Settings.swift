import SwiftUI
import UniformTypeIdentifiers

private struct InventoryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private struct BackupPreview: Identifiable {
    let id = UUID()
    let name: String
    let bytes: Data
    let inventory: InventoryData
    let original: InventoryData
}

struct MobileSettings: View {
    @ObservedObject var store: InventoryStore
    @ObservedObject var sync: CloudSync
    @State private var importerOpen = false
    @State private var exporterOpen = false
    @State private var document: InventoryDocument?
    @State private var exportType: UTType = .json
    @State private var filename = ""
    @State private var preview: BackupPreview?
    @State private var error: String?
    @State private var receipt = ""

    var body: some View {
        Form {
            Section("iCloud") { SyncControls(sync: sync).padding(.vertical, 4) }
            Section {
                Button { export(.json) } label: { Label("Save inventory backup", systemImage: "square.and.arrow.up") }
                Button { importerOpen = true } label: { Label("Restore from backup", systemImage: "square.and.arrow.down") }
            } header: { Text("Backups") } footer: {
                Text("A JSON backup includes your rolls, photos, shopping list, and print history.")
            }
            Section("Spreadsheets") {
                Button { export(.commaSeparatedText) } label: { Label("Export inventory CSV", systemImage: "tablecells") }
                Button { export(.commaSeparatedText, history: true) } label: { Label("Export usage CSV", systemImage: "list.bullet.rectangle") }
            }
            if !receipt.isEmpty { Label(receipt, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
        }
        .navigationTitle("Settings")
        .fileImporter(isPresented: $importerOpen, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                preview = try BackupPreview(name: url.lastPathComponent, bytes: bytes, inventory: store.previewBackup(bytes), original: store.data)
            } catch { show(error) }
        }
        .fileExporter(isPresented: $exporterOpen, document: document, contentType: exportType, defaultFilename: filename) { result in
            switch result {
            case .success(let url): receipt = "Saved \(url.lastPathComponent)."
            case .failure(let error): show(error)
            }
        }
        .sheet(item: $preview) { backup in
            NavigationStack {
                Form {
                    Section("Backup contents") {
                        LabeledContent("File", value: backup.name)
                        LabeledContent("Filaments", value: String(backup.inventory.products.count))
                        LabeledContent("Rolls", value: String(backup.inventory.products.reduce(0) { $0 + $1.rolls.count }))
                        LabeledContent("Prints", value: String(backup.inventory.usage.count))
                    }
                    Section {
                        Button("Replace inventory", role: .destructive) {
                            preview = nil
                            do {
                                guard store.data == backup.original else { throw InventoryError("The inventory changed while you were reviewing the backup. Open it again.") }
                                try store.restoreBackup(backup.bytes)
                                receipt = "Restored \(backup.name)."
                            } catch { show(error) }
                        }
                    } footer: {
                        Text(sync.enabled ? "This replaces the inventory on this device and syncs those changes to iCloud." : "This replaces the inventory and photos on this device.")
                    }
                }
                .navigationTitle("Restore backup?")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { preview = nil } } }
            }
        }
        .alert("File operation failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func show(_ failure: Error) {
        let ns = failure as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
        error = failure.localizedDescription
    }

    private func export(_ type: UTType, history: Bool = false) {
        do {
            let bytes = type == .json ? try store.exportBackup() : store.csv(history: history)
            let name = type == .json ? "backup" : (history ? "usage" : "inventory")
            filename = "Spoolroom-\(name)-\(InventoryData.dayString(Date()))"
            exportType = type
            document = InventoryDocument(bytes: bytes)
            exporterOpen = true
        } catch { show(error) }
    }
}
