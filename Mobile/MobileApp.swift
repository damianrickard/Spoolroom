import SwiftUI

@main
@MainActor
struct SpoolroomMobileApp: App {
    @StateObject private var store: InventoryStore
    @StateObject private var sync: CloudSync
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let inventory = InventoryStore()
        _store = StateObject(wrappedValue: inventory)
        _sync = StateObject(wrappedValue: CloudSync(store: inventory))
    }

    var body: some Scene {
        WindowGroup {
            MobileWorkspace(store: store, sync: sync)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            sync.setActive(phase == .active)
        }
    }
}

enum ShelfSheet: Identifiable {
    case add
    case scan
    case edit(Filament)
    case roll(Filament, MobileRollAction)
    case chooseShopping

    var id: String {
        switch self {
        case .add: return "add"
        case .scan: return "scan"
        case .edit(let p): return "edit-" + p.id
        case .roll(let p, _): return "roll-" + p.id
        case .chooseShopping: return "choose-shopping"
        }
    }
}

private struct MobileWorkspace: View {
    @ObservedObject var store: InventoryStore
    @ObservedObject var sync: CloudSync
    @State private var sheet: ShelfSheet?
    @State private var shoppingPickerSelection: String?

    var body: some View {
        TabView {
            NavigationStack {
                MobileInventory(store: store, present: present)
                    .navigationDestination(for: String.self) { id in detail(id) }
            }
            .tabItem { Label("Inventory", systemImage: "square.grid.2x2") }
            NavigationStack {
                MobileHistory(store: store)
                    .navigationDestination(for: String.self) { id in detail(id) }
            }
            .tabItem { Label("Usage", systemImage: "clock") }
            NavigationStack {
                MobileShopping(store: store, present: present)
                    .navigationDestination(for: String.self) { id in detail(id) }
            }
            .tabItem { Label("Shopping", systemImage: "cart") }
            NavigationStack { MobileSettings(store: store, sync: sync) }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Color.mobileFern)
        .sheet(item: $sheet, onDismiss: {
            if let id = shoppingPickerSelection {
                shoppingPickerSelection = nil
                if let product = store.data.products.first(where: { $0.id == id }) {
                    sheet = .roll(product, .shopping)
                }
            }
        }) { route in
            switch route {
            case .add:
                MobileFilamentEditor(product: nil, store: store)
            case .scan:
                MobileBarcodeScanner(store: store)
            case .edit(let product):
                MobileFilamentEditor(product: product, store: store)
            case .roll(let product, let action):
                MobileRollSheet(action: action, product: product, store: store)
            case .chooseShopping:
                ShoppingPicker(store: store) { id in
                    shoppingPickerSelection = id
                    sheet = nil
                }
            }
        }
        .alert("Inventory", isPresented: Binding(
            get: { store.problem != nil },
            set: { if !$0 { store.problem = nil } }
        )) { Button("OK") { store.problem = nil } } message: { Text(store.problem ?? "") }
    }

    private func present(_ route: ShelfSheet) { sheet = route }

    private func detail(_ id: String) -> some View {
        MobileFilamentDetail(store: store, id: id, present: present)
    }
}

extension Color {
    static let mobileFern = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.54, green: 0.82, blue: 0.66, alpha: 1)
            : UIColor(red: 0.12, green: 0.41, blue: 0.29, alpha: 1)
    })
}
