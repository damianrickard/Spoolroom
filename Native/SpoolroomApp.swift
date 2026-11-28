import AppKit
import SwiftUI

@main
struct SpoolroomApp: App {
    @StateObject private var store: InventoryStore
    @StateObject private var sync: CloudSync
    @Environment(\.scenePhase) private var phase

    init() {
        let store = InventoryStore()
        _store = StateObject(wrappedValue: store)
        _sync = StateObject(wrappedValue: CloudSync(store: store))
    }

    var body: some Scene {
        Window("Spoolroom", id: "workshop") {
            WorkshopWindow(store: store, sync: sync)
                .onChange(of: phase, initial: true) { _, phase in sync.setActive(phase == .active) }
        }
        .defaultSize(width: 1170, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Filament…") {
                    NotificationCenter.default.post(name: .addFilament, object: nil)
                }
                .keyboardShortcut("n")
            }
        }
    }
}

private extension Notification.Name {
    static let addFilament = Notification.Name("Spoolroom.AddFilament")
}

private enum WorkspacePage: String, CaseIterable, Identifiable {
    case inventory = "Inventory"
    case usage = "Usage history"
    case shopping = "Shopping list"
    case backups = "Data & backups"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .inventory: return "square.grid.2x2"
        case .usage: return "clock.arrow.circlepath"
        case .shopping: return "cart"
        case .backups: return "externaldrive"
        }
    }
}

private struct PresentedSheet: Identifiable {
    enum Screen {
        case editor(Filament?)
        case detail(String)
        case action(Filament, RollAction)
    }
    let id = UUID()
    let screen: Screen
}

private struct WorkshopWindow: View {
    @ObservedObject var store: InventoryStore
    @ObservedObject var sync: CloudSync
    @State private var page: WorkspacePage? = .inventory
    @State private var sheet: PresentedSheet?
    @State private var deleting: Filament?

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Section("Workshop") {
                    ForEach([WorkspacePage.inventory, .usage, .shopping]) { item in
                        Label(item.rawValue, systemImage: item.symbol).tag(item)
                    }
                }
                Section("Library") {
                    Label(WorkspacePage.backups.rawValue, systemImage: WorkspacePage.backups.symbol)
                        .tag(WorkspacePage.backups)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Spoolroom")
            .navigationSplitViewColumnWidth(min: 166, ideal: 188, max: 240)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Image(systemName: sync.enabled ? "icloud" : "internaldrive").foregroundStyle(.secondary)
                    Text(sync.enabled ? "iCloud sync on" : "On this Mac").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }.padding(16)
            }
        } detail: {
            Group {
                switch page ?? .inventory {
                case .inventory:
                    FilamentLibrary(store: store, add: add, details: detail, edit: edit, action: action)
                case .usage:
                    UsageHistoryView(store: store)
                case .shopping:
                    ShoppingView(store: store, onAction: action)
                case .backups:
                    BackupsView(store: store, sync: sync)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle((page ?? .inventory).rawValue)
        }
        .tint(Color(red: 0.18, green: 0.48, blue: 0.36))
        .frame(minWidth: 810, minHeight: 535)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: add) { Label("Add filament", systemImage: "plus") }
                    .help("Add a filament and its rolls (⌘N)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .addFilament)) { _ in if sheet == nil { add() } }
        .sheet(item: $sheet) { item in
            switch item.screen {
            case .editor(let product):
                FilamentEditor(product: product, store: store)
            case .action(let product, let operation):
                RollActionSheet(action: operation, product: product, store: store)
            case .detail(let id):
                if let product = store.data.products.first(where: { $0.id == id }) {
                    FilamentDetail(product: product, edit: { edit(product) }, action: { action(product, $0) },
                                   delete: { sheet = nil; deleting = product })
                }
            }
        }
        .alert("Delete filament?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { product in
            Button("Delete", role: .destructive) {
                do {
                    try store.change { inventory in
                        guard inventory.products.first(where: { $0.id == product.id }) == product else {
                            throw InventoryError("This filament changed. Review its current details before deleting.")
                        }
                        inventory.products.removeAll { $0.id == product.id }
                    }
                }
                catch { store.problem = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { product in
            Text("Remove \(product.brand) \(product.name) and its rolls? Its past prints will stay in your usage history.")
        }
        .alert("Spoolroom", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") { store.problem = nil }
        } message: { Text(store.problem ?? "") }
    }

    private func add() { sheet = PresentedSheet(screen: .editor(nil)) }
    private func edit(_ product: Filament) { sheet = PresentedSheet(screen: .editor(product)) }
    private func detail(_ product: Filament) { sheet = PresentedSheet(screen: .detail(product.id)) }
    private func action(_ product: Filament, _ operation: RollAction) {
        sheet = PresentedSheet(screen: .action(product, operation))
    }
}
