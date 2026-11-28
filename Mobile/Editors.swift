import SwiftUI
import UIKit

private func whole(_ text: String, _ range: ClosedRange<Int>, _ name: String) throws -> Int {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), range.contains(value) else {
        throw InventoryError("Enter a whole number from \(range.lowerBound) to \(range.upperBound) for \(name).")
    }
    return value
}

private func decimal(_ text: String, _ range: ClosedRange<Double>, _ name: String) throws -> Double {
    let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
    guard let value = Double(normalized), value.isFinite, range.contains(value) else {
        throw InventoryError("Enter a value from \(range.lowerBound.formatted()) to \(range.upperBound.formatted()) for \(name).")
    }
    return value
}

private func swatch(_ hex: String) -> Color {
    let rgb = Int(hex.dropFirst(), radix: 16) ?? 0x92A989
    return Color(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                 green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
}

private struct EntryField: View {
    let title: String
    @Binding var value: String
    var placeholder = ""
    var keyboard: UIKeyboardType = .default
    var suggestions: [String] = []
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Text(title)
            if !size.isAccessibilitySize { Spacer(minLength: 4) }
            HStack {
                TextField(title, text: $value, prompt: Text(placeholder))
                    .keyboardType(keyboard)
                    .multilineTextAlignment(size.isAccessibilitySize ? .leading : .trailing)
                    .accessibilityLabel(title)
                if !suggestions.isEmpty {
                    Menu {
                        ForEach(suggestions, id: \.self) { option in
                            Button(option) { value = option }
                        }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .accessibilityLabel("Suggested \(title.lowercased())")
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SaveError: ViewModifier {
    @Binding var message: String?
    func body(content: Content) -> some View {
        content.alert("Couldn’t save changes", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}

struct MobileFilamentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store: InventoryStore
    @State private var original: Filament?
    @State private var draft: Filament
    @State private var quantity = "1"
    @State private var capacity: String
    @State private var firstOpen = false
    @State private var firstLeft: String
    @State private var diameter: String
    @State private var price: String
    @State private var packPricing = false
    @State private var threshold: String
    @State private var failure: String?
    @State private var saved = false
    private let scannedBarcode: String?
    private let onSaved: (() -> Void)?

    init(product: Filament?, store: InventoryStore, newDraft: Filament? = nil,
         scannedBarcode: String? = nil, onSaved: (() -> Void)? = nil) {
        self.store = store
        self.scannedBarcode = scannedBarcode
        self.onSaved = onSaved
        let value = product ?? newDraft ?? Filament()
        _original = State(initialValue: product)
        _draft = State(initialValue: value)
        _capacity = State(initialValue: String(value.capacity))
        _firstLeft = State(initialValue: String(value.capacity))
        _diameter = State(initialValue: String(value.diameter))
        _price = State(initialValue: value.price == 0 ? "" : String(value.price))
        _threshold = State(initialValue: String(value.threshold))
    }

    private var brands: [String] {
        Array(Set(["Bambu Lab", "SUNLU", "Polymaker", "Overture", "eSUN", "Prusament"] + store.data.products.map(\.brand))).sorted()
    }

    private var materials: [String] {
        Array(Set(["PLA", "PETG", "ABS", "ASA", "TPU", "PA", "PC", "PVA", "HIPS"] + store.data.products.map(\.material))).sorted()
    }

    private var saveTitle: String {
        guard scannedBarcode != nil else { return "Save" }
        guard let count = Int(quantity), (1...999).contains(count) else { return "Add rolls" }
        return count == 1 ? "Add 1 roll" : "Add \(count) rolls"
    }

    private var color: Binding<Color> {
        Binding(get: { swatch(draft.hex) }, set: { selected in
            let components = selected.resolve(in: EnvironmentValues())
            func channel(_ value: Float) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
            draft.hex = String(format: "#%02X%02X%02X", channel(components.red), channel(components.green), channel(components.blue))
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Filament") {
                    if let scannedBarcode {
                        LabeledContent("Barcode", value: SpoolScan.display(scannedBarcode))
                    }
                    EntryField(title: "Brand", value: $draft.brand, placeholder: "SUNLU", suggestions: brands)
                    EntryField(title: "Material", value: $draft.material, placeholder: "PETG", suggestions: materials)
                    EntryField(title: "Color name", value: $draft.name, placeholder: "Sage Green")
                    ColorPicker("Color swatch", selection: color, supportsOpacity: false)
                    EntryField(title: "Line or finish", value: $draft.variant, placeholder: "Matte, HF, Silk…")
                }
                Section("Product photo") {
                    MobilePhotoEditor(data: $draft.photo, source: $draft.photoSource,
                                      brand: draft.brand, material: draft.material, colorName: draft.name)
                }
                rolls
                details
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(original == nil ? "Add filament" : "Edit filament")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle, action: save)
                        .disabled(saved)
                }
            }
            .modifier(SaveError(message: $failure))
        }
    }

    private var rolls: some View {
        Section("Rolls") {
            if original == nil {
                EntryField(title: "Number of rolls", value: $quantity, keyboard: .numberPad)
            }
            EntryField(title: original == nil ? "Full roll weight (g)" : "New roll weight (g)",
                       value: $capacity, keyboard: .numberPad)
            EntryField(title: "Storage location", value: $draft.location, placeholder: "Dry box A")
            if original == nil {
                Toggle("First roll is already open", isOn: $firstOpen)
                    .onChange(of: firstOpen) { _, opened in if opened { firstLeft = capacity } }
                if firstOpen {
                    EntryField(title: "First roll remaining (g)", value: $firstLeft, keyboard: .numberPad)
                }
            }
        }
    }

    @ViewBuilder private var details: some View {
        Section("Purchase") {
            if original == nil {
                Picker("Price applies to", selection: $packPricing) {
                    Text("One roll").tag(false)
                    Text("All rolls").tag(true)
                }
            }
            EntryField(title: packPricing ? "Pack price ($)" : "Price per roll ($)", value: $price,
                       placeholder: "Optional", keyboard: .decimalPad)
        }
        Section("Settings") {
            EntryField(title: "Diameter (mm)", value: $diameter, keyboard: .decimalPad)
            EntryField(title: "Low-stock threshold (g)", value: $threshold, keyboard: .numberPad)
        }
        Section("Notes") {
            TextField("Print settings, drying notes, or supplier", text: $draft.notes, axis: .vertical)
                .lineLimit(2...8)
        }
    }

    private func save() {
        guard !saved else { return }
        do {
            var item = draft
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.brand = item.brand.trimmingCharacters(in: .whitespacesAndNewlines)
            item.material = item.material.trimmingCharacters(in: .whitespacesAndNewlines)
            item.variant = item.variant.trimmingCharacters(in: .whitespacesAndNewlines)
            item.location = item.location.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.name.isEmpty, !item.brand.isEmpty, !item.material.isEmpty else {
                throw InventoryError("Enter a brand, material, and color name.")
            }
            item.brand = brands.first { $0.caseInsensitiveCompare(item.brand) == .orderedSame } ?? item.brand
            item.material = materials.first { $0.caseInsensitiveCompare(item.material) == .orderedSame } ?? item.material
            item.capacity = try whole(capacity, 1...100_000, "full roll weight")
            item.threshold = try whole(threshold, 0...1_000_000, "the low-stock threshold")
            item.diameter = try decimal(diameter, 0.01...10, "filament diameter")
            let count = original == nil ? try whole(quantity, 1...999, "the number of rolls") : 1
            let amount = price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : try decimal(price, 0...100_000, "the purchase price")
            item.price = packPricing ? amount / Double(count) : amount
            if original == nil {
                if let scannedBarcode { try item.linkBarcode(scannedBarcode, capacity: item.capacity) }
                let openWeight = firstOpen ? try whole(firstLeft, 0...item.capacity, "the remaining filament") : item.capacity
                item.rolls = (0..<count).map { index in
                    let open = index == 0 && firstOpen
                    return Roll(capacity: item.capacity, left: open ? openWeight : item.capacity, opened: open)
                }
            }
            try store.change { inventory in
                if let original {
                    guard let index = inventory.products.firstIndex(where: { $0.id == original.id }) else {
                        throw InventoryError("This filament was removed on another device.")
                    }
                    inventory.products[index] = try applyingEdits(from: original, draft: item, to: inventory.products[index])
                } else {
                    inventory.products.append(item)
                }
            }
            saved = true
            onSaved?()
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    /// Only fields the user changed belong to this form; incoming roll counts,
    /// usage and independently edited metadata stay with the current inventory.
    private func applyingEdits(from original: Filament, draft: Filament, to current: Filament) throws -> Filament {
        var updated = current
        func copy<T: Equatable>(_ field: WritableKeyPath<Filament, T>, _ label: String) throws {
            let old = original[keyPath: field]
            let edited = draft[keyPath: field]
            guard edited != old else { return }
            guard current[keyPath: field] == old || current[keyPath: field] == edited else {
                throw InventoryError("The \(label) changed on another device. Reopen this filament to review the latest value.")
            }
            updated[keyPath: field] = edited
        }
        try copy(\.name, "color name")
        try copy(\.brand, "brand")
        try copy(\.material, "material")
        try copy(\.hex, "color swatch")
        try copy(\.variant, "product line")
        try copy(\.location, "location")
        try copy(\.capacity, "roll weight")
        try copy(\.threshold, "stock threshold")
        try copy(\.price, "price")
        try copy(\.diameter, "diameter")
        try copy(\.notes, "notes")
        if original.photo != draft.photo || original.photoSource != draft.photoSource {
            let unchanged = current.photo == original.photo && current.photoSource == original.photoSource
            let alreadyApplied = current.photo == draft.photo && current.photoSource == draft.photoSource
            guard unchanged || alreadyApplied else {
                throw InventoryError("The product photo changed on another device. Reopen this filament to review it.")
            }
            updated.photo = draft.photo
            updated.photoSource = draft.photoSource
        }
        return updated
    }
}

enum MobileRollAction: Hashable, Identifiable {
    case usage(String?)
    case restock
    case adjust(String)
    case shopping

    var id: Self { self }

    var title: String {
        switch self {
        case .usage: return "Log print usage"
        case .restock: return "Receive rolls"
        case .adjust: return "Adjust roll"
        case .shopping: return "Shopping quantity"
        }
    }
}

private enum RollCondition: String, CaseIterable {
    case sealed = "Sealed", open = "Open", empty = "Empty"
}

struct MobileRollSheet: View {
    let action: MobileRollAction
    @ObservedObject private var store: InventoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var original: Filament
    @State private var rollID: String
    @State private var condition: RollCondition
    @State private var grams: String
    @State private var quantity: String
    @State private var capacity: String
    @State private var location: String
    @State private var project = ""
    @State private var date = Date()
    @State private var failure: String?

    init(action: MobileRollAction, product: Filament, store: InventoryStore) {
        self.action = action
        self.store = store
        _original = State(initialValue: product)
        let roll: Roll?
        switch action {
        case .usage(let id):
            let available = product.rolls.filter { $0.left > 0 }
            roll = available.first { $0.id == id } ?? available.first { $0.opened } ?? available.first
        case .adjust(let id):
            roll = product.rolls.first { $0.id == id }
        case .restock, .shopping:
            roll = nil
        }
        _rollID = State(initialValue: roll?.id ?? "")
        _grams = State(initialValue: {
            if case .adjust = action { return roll.map { String($0.left) } ?? "" }
            return ""
        }())
        let initialCondition: RollCondition = roll?.left == 0 ? .empty : roll?.opened == true ? .open : .sealed
        _condition = State(initialValue: initialCondition)
        _quantity = State(initialValue: String(max(1, product.wanted)))
        _capacity = State(initialValue: String(product.capacity))
        _location = State(initialValue: roll?.location ?? "")
    }

    private var liveProduct: Filament? { store.data.products.first { $0.id == original.id } }

    var body: some View {
        NavigationStack {
            Form {
                if let product = liveProduct {
                    Section {
                        HStack(spacing: 10) {
                            Circle().fill(swatch(product.hex)).frame(width: 18, height: 18)
                                .overlay(Circle().stroke(.secondary.opacity(0.3)))
                            VStack(alignment: .leading) {
                                Text(product.name).font(.headline)
                                Text("\(product.brand) · \(product.material)").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    controls(product)
                } else {
                    Text("This filament was removed from your inventory.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(action.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(liveProduct == nil) }
            }
            .modifier(SaveError(message: $failure))
        }
    }

    @ViewBuilder private func controls(_ product: Filament) -> some View {
        switch action {
        case .usage:
            Section("Print") {
                Picker("Roll", selection: $rollID) {
                    if !product.rolls.contains(where: { $0.id == rollID && $0.left > 0 }) {
                        Text("Choose a roll").tag(rollID)
                    }
                    ForEach(Array(product.rolls.enumerated()).filter { $0.element.left > 0 }, id: \.element.id) { index, roll in
                        Text("Roll \(index + 1) · \(roll.left) g").tag(roll.id)
                    }
                }
                EntryField(title: "Filament used (g)", value: $grams, keyboard: .numberPad)
                EntryField(title: "Project", value: $project, placeholder: "Optional")
                DatePicker("Print date", selection: $date, in: ...Date(), displayedComponents: .date)
            }
        case .restock:
            Section("Purchase received") {
                EntryField(title: "Number of new rolls", value: $quantity, keyboard: .numberPad)
                EntryField(title: "Weight per roll (g)", value: $capacity, keyboard: .numberPad)
            }
        case .adjust:
            if let index = product.rolls.firstIndex(where: { $0.id == rollID }) {
                let roll = product.rolls[index]
                Section("Roll \(index + 1)") {
                    LabeledContent("Full roll weight", value: "\(roll.capacity) g")
                    Picker("Condition", selection: $condition) {
                        ForEach(RollCondition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if condition == .open {
                        EntryField(title: "Remaining filament (g)", value: $grams, keyboard: .numberPad)
                    }
                    EntryField(title: "Location", value: $location, placeholder: product.location.isEmpty ? "Use filament location" : product.location)
                }
            } else { Text("This roll was removed from your inventory.") }
        case .shopping:
            Section {
                EntryField(title: "Rolls to buy", value: $quantity, keyboard: .numberPad)
            } footer: {
                Text("Set to zero to clear a planned purchase. Low-stock filaments also appear on your shopping list.")
            }
        }
    }

    private func save() {
        do {
            guard let product = liveProduct else { throw InventoryError("This filament has been removed.") }
            switch action {
            case .usage:
                guard let roll = product.rolls.first(where: { $0.id == rollID && $0.left > 0 }) else {
                    throw InventoryError("Choose a roll with filament remaining.")
                }
                let used = try whole(grams, 1...roll.left, "filament used")
                try store.logUsage(productID: product.id, rollID: roll.id, grams: used, project: project, date: date)
            case .adjust:
                guard let roll = product.rolls.first(where: { $0.id == rollID }),
                      let previous = original.rolls.first(where: { $0.id == rollID }) else {
                    throw InventoryError("This roll was removed from your inventory.")
                }
                guard roll == previous else {
                    throw InventoryError("The roll changed on another device. Reopen it to check its latest weight and location.")
                }
                let remaining: Int
                switch condition {
                case .sealed: remaining = roll.capacity
                case .empty: remaining = 0
                case .open: remaining = try whole(grams, 1...roll.capacity, "remaining filament")
                }
                try store.adjustRoll(productID: product.id, rollID: rollID, remaining: remaining, opened: condition != .sealed, location: location)
            case .restock:
                try store.restock(productID: product.id, count: whole(quantity, 1...999, "the number of rolls"),
                                  capacity: whole(capacity, 1...100_000, "weight per roll"))
            case .shopping:
                let count = try whole(quantity, 0...999, "rolls to buy")
                try store.change { inventory in
                    guard let index = inventory.products.firstIndex(where: { $0.id == product.id }) else {
                        throw InventoryError("This filament was removed from your inventory.")
                    }
                    guard inventory.products[index].wanted == original.wanted || inventory.products[index].wanted == count else {
                        throw InventoryError("The shopping quantity changed on another device. Reopen it to review the latest quantity.")
                    }
                    inventory.products[index].wanted = count
                }
            }
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
