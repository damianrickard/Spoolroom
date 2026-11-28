import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct PageIntroduction: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.largeTitle.bold())
            Text(detail).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PageError: Identifiable {
    let id = UUID()
    let text: String
    init(_ error: Error) { text = error.localizedDescription }
}

private func pageDate(_ day: String) -> String {
    let style = Date.ISO8601FormatStyle().year().month().day()
    guard let date = try? style.parse(day) else { return day }
    var display = Date.FormatStyle(date: .abbreviated, time: .omitted)
    display.timeZone = TimeZone(secondsFromGMT: 0)!
    return display.format(date)
}

private func pageWeight(_ grams: Int) -> String {
    if grams < 1000 { return "\(grams.formatted()) g" }
    let amount = (Double(grams) / 1000).formatted(.number.precision(.fractionLength(0...3)))
    return "\(amount) kg"
}

struct UsageHistoryView: View {
    @ObservedObject var store: InventoryStore
    @State private var query = ""
    @State private var undo: Usage?
    @State private var error: PageError?

    private var entries: [Usage] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.data.usage.filter { item in
            term.isEmpty || [item.project, item.name, item.brand, item.material, item.date].contains {
                $0.localizedCaseInsensitiveContains(term)
            }
        }.sorted { $0.date > $1.date }
    }

    private func undoReason(_ item: Usage) -> String? {
        guard let filament = store.data.products.first(where: { $0.id == item.product }),
              let spool = filament.rolls.first(where: { $0.id == item.roll }) else {
            return "The original roll was removed."
        }
        if item.adjusted == true { return "The roll was manually adjusted after this print." }
        if item.grams > spool.capacity - spool.left { return "Returning this filament would exceed the roll’s capacity." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageIntroduction(title: "Usage history", detail: "Prints, material use, and estimated filament costs.")
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search by print, color, brand, material, or date", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(9)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(.quaternary) }

            let visible = entries
            if visible.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No prints logged yet" : "No matching prints",
                    systemImage: query.isEmpty ? "clock" : "magnifyingglass",
                    description: Text(query.isEmpty ? "Select a roll in Inventory and choose Log usage after a print." : "Try another search."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(visible) {
                    TableColumn("Print") { item in
                        VStack(alignment: .leading) {
                            Text(item.project.isEmpty ? "Untitled print" : item.project).lineLimit(1)
                            Text(pageDate(item.date)).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }
                    TableColumn("Filament") { item in
                        VStack(alignment: .leading) {
                            Text(item.name).lineLimit(1)
                            Text("\(item.brand) · \(item.material)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    TableColumn("Used") { item in Text(pageWeight(item.grams)).monospacedDigit() }
                        .width(min: 55, ideal: 80)
                    TableColumn("Est. cost") { item in
                        if let cents = item.costCents {
                            Text((Double(cents) / 100).formatted(.currency(code: "USD"))).monospacedDigit()
                        } else { Text("—").foregroundStyle(.secondary) }
                    }.width(min: 60, ideal: 75)
                    TableColumn("Correction") { item in
                        let reason = undoReason(item)
                        Button("Undo…") { undo = item }.disabled(reason != nil)
                            .help(reason ?? "Undo this print and return its grams to the original roll.")
                    }.width(min: 70, ideal: 90)
                }
                Text("\(visible.count) \(visible.count == 1 ? "print" : "prints") · \(pageWeight(visible.reduce(0) { $0 + $1.grams })) used")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .confirmationDialog("Undo this print?", isPresented: Binding(
            get: { undo != nil }, set: { if !$0 { undo = nil } }), titleVisibility: .visible, presenting: undo) { item in
            Button("Undo usage", role: .destructive) {
                do { try store.undoUsage(id: item.id) } catch { self.error = PageError(error) }
                undo = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Remove this log entry and return \(pageWeight(item.grams)) to the original roll of \(item.name)?")
        }
        .alert(item: $error) { Alert(title: Text("Couldn’t undo usage"), message: Text($0.text)) }
    }
}

private struct ShoppingThumbnail: View {
    let filament: Filament
    var body: some View {
        Group {
            if let bytes = filament.photo, let image = NSImage(data: bytes) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                let rgb = Int(filament.hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x999999
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255))
                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(.quaternary) }
                    .padding(4)
            }
        }
        .frame(width: 44, height: 40)
        .accessibilityHidden(true)
    }
}

struct ShoppingView: View {
    @ObservedObject var store: InventoryStore
    var onAction: (Filament, RollAction) -> Void

    private var items: [Filament] {
        store.data.products.filter { $0.low || $0.wanted > 0 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                PageIntroduction(title: "Shopping list", detail: "Plan purchases and receive new rolls into your inventory.")
                Menu {
                    ForEach(store.data.products) { item in
                        Button("\(item.brand) · \(item.material) · \(item.name)") { onAction(item, .shopping) }
                    }
                } label: { Label("Add to list", systemImage: "plus") }
                .fixedSize()
                .disabled(store.data.products.isEmpty)
            }
            if items.isEmpty {
                ContentUnavailableView("Shopping list is empty", systemImage: "cart",
                    description: Text("Filaments appear here at their low-stock threshold. Use Add to list to plan a purchase."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items) { item in
                    HStack(spacing: 12) {
                        ShoppingThumbnail(filament: item)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(.headline)
                            Text("\(item.brand) · \(item.material)").foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(item.low ? (item.liveCount == 0 ? "Out of stock" : "Low stock") : "Planned purchase")
                                .foregroundStyle(item.low ? Color.orange : Color.secondary)
                            Text("\(pageWeight(item.remaining)) on hand").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Buy \(max(1, item.wanted))") { onAction(item, .shopping) }
                            .help("Edit the number of rolls to buy")
                        Button("Receive…") { onAction(item, .restock) }.buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 5)
                }
                .listStyle(.inset)
                Text("\(items.reduce(0) { $0 + max(1, $1.wanted) }) rolls to buy")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(24)
    }
}

private struct ImportPreview: Identifiable {
    let id = UUID()
    let bytes: Data
    let name: String
    let incoming: InventoryData
    let original: InventoryData
}

private struct FileActionCard<Controls: View>: View {
    let title: String
    let text: String
    let icon: String
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2).foregroundStyle(Color.accentColor)
                .frame(width: 35, height: 32)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                controls().padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(17)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(.quaternary) }
    }
}

struct BackupsView: View {
    @ObservedObject var store: InventoryStore
    @ObservedObject var sync: CloudSync
    @State private var review: ImportPreview?
    @State private var error: PageError?
    @State private var result = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageIntroduction(title: "Data & backups", detail: "Save your collection, restore a backup, or export a spreadsheet.")
                FileActionCard(title: "iCloud sync", text: "Share your inventory and photos with your iPhone and iPad.", icon: "icloud") {
                    SyncControls(sync: sync)
                }
                FileActionCard(title: "Back up inventory", text: "Includes filament details, product photos, individual rolls, shopping quantities, and print history.", icon: "square.and.arrow.up") {
                    Button("Save backup…") { saveFile("backup", type: .json) { try store.exportBackup() } }
                }
                FileActionCard(title: "Restore a backup", text: "Import a native Spoolroom backup or a JSON backup exported from the earlier browser app.", icon: "square.and.arrow.down") {
                    Button("Choose backup…", action: chooseBackup)
                }
                FileActionCard(title: "Export spreadsheets", text: "Export one inventory row per spool, or export prints with filament usage and estimated cost.", icon: "tablecells") {
                    HStack {
                        Button("Inventory CSV…") { saveFile("inventory", type: .commaSeparatedText) { store.csv(history: false) } }
                        Button("Usage CSV…") { saveFile("usage", type: .commaSeparatedText) { store.csv(history: true) } }
                    }
                }
                if !result.isEmpty { Label(result, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .sheet(item: $review) { preview in
            VStack(alignment: .leading, spacing: 16) {
                Text("Restore this backup?").font(.title2.bold())
                Text(preview.name).font(.headline).lineLimit(2)
                Text(sync.enabled ? "Restoring replaces this inventory. The changes will sync to your other devices." : "Restoring replaces the inventory and photos currently on this Mac.")
                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 8) {
                    GridRow { Text("Records"); Text("Current"); Text("Backup") }.bold()
                    Divider()
                    GridRow { Text("Filaments"); Text(store.data.products.count.formatted()); Text(preview.incoming.products.count.formatted()) }
                    GridRow { Text("Rolls"); Text(rollCount(store.data)); Text(rollCount(preview.incoming)) }
                    GridRow { Text("Product photos"); Text(photoCount(store.data)); Text(photoCount(preview.incoming)) }
                    GridRow { Text("Prints"); Text(store.data.usage.count.formatted()); Text(preview.incoming.usage.count.formatted()) }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { review = nil }.keyboardShortcut(.cancelAction)
                    Button("Replace inventory", role: .destructive) {
                        do {
                            guard store.data == preview.original else { throw InventoryError("The inventory changed after you opened the preview. Choose the backup again.") }
                            try store.restoreBackup(preview.bytes)
                            result = "Restored \(preview.name)."
                        } catch { self.error = PageError(error) }
                        review = nil
                    }
                }
            }
            .padding(24).frame(width: 440)
        }
        .alert(item: $error) { Alert(title: Text("Couldn’t complete file operation"), message: Text($0.text)) }
    }

    private func rollCount(_ inventory: InventoryData) -> String {
        inventory.products.reduce(0) { $0 + $1.rolls.count }.formatted()
    }

    private func photoCount(_ inventory: InventoryData) -> String {
        inventory.products.filter { $0.photo != nil }.count.formatted()
    }

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Spoolroom backup"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            let incoming = try store.previewBackup(bytes)
            result = ""
            review = ImportPreview(bytes: bytes, name: url.lastPathComponent, incoming: incoming, original: store.data)
        } catch { self.error = PageError(error) }
    }

    private func saveFile(_ suffix: String, type: UTType, contents: () throws -> Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let date = String(Date().ISO8601Format().prefix(10))
        panel.nameFieldStringValue = "Spoolroom-\(suffix)-\(date).\(type == .json ? "json" : "csv")"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try contents().write(to: url, options: .atomic)
            result = "Saved \(url.lastPathComponent)."
        } catch { self.error = PageError(error) }
    }
}
