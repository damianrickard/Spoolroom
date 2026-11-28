import AppKit
import SwiftUI

private enum EditorIssue: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case let .invalid(message): return message
        }
    }
}

private func wholeNumber(_ text: String, in range: ClosedRange<Int>, label: String) throws -> Int {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), range.contains(value) else {
        throw EditorIssue.invalid("Enter a whole number from \(range.lowerBound) to \(range.upperBound) for \(label).")
    }
    return value
}

private func decimalNumber(_ text: String, in range: ClosedRange<Double>, label: String) throws -> Double {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = clean.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
    guard let value = Double(normalized), value.isFinite, range.contains(value) else {
        throw EditorIssue.invalid("Enter a value from \(range.lowerBound.formatted()) to \(range.upperBound.formatted()) for \(label).")
    }
    return value
}

private func editorColor(_ hex: String) -> Color {
    let number = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x7B9787
    return Color(.sRGB, red: Double((number >> 16) & 255) / 255,
                 green: Double((number >> 8) & 255) / 255, blue: Double(number & 255) / 255)
}

private func editorHex(_ color: Color) -> String? {
    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
}

private struct SheetHeader: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}

private struct SheetFooter: View {
    let label: String
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            Button(label, action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 13)
    }
}

private enum EditorSection: String, CaseIterable {
    case filament = "Filament"
    case photo = "Product photo"
    case details = "Details"
}

struct FilamentEditor: View {
    let product: Filament?
    @ObservedObject var store: InventoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Filament
    @State private var section: EditorSection = .filament
    @State private var quantity = "1"
    @State private var capacity: String
    @State private var diameter: String
    @State private var price: String
    @State private var threshold: String
    @State private var firstPartial = false
    @State private var firstWeight: String
    @State private var packPrice = false
    @State private var failure: String?

    init(product: Filament?, store: InventoryStore) {
        self.product = product
        self.store = store
        let initial = product ?? Filament()
        _draft = State(initialValue: initial)
        _capacity = State(initialValue: String(initial.capacity))
        _diameter = State(initialValue: String(initial.diameter))
        _price = State(initialValue: initial.price == 0 ? "" : String(initial.price))
        _threshold = State(initialValue: String(initial.threshold))
        _firstWeight = State(initialValue: String(initial.capacity))
    }

    private var materialOptions: [String] {
        Array(Set(["PLA", "PETG", "ABS", "ASA", "TPU", "PA", "PC", "PVA", "HIPS"] +
                  store.data.products.map(\.material))).sorted()
    }

    private var brandOptions: [String] {
        Array(Set(["Bambu Lab", "SUNLU", "Polymaker", "Overture", "eSUN", "Prusament"] +
                  store.data.products.map(\.brand))).sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: product == nil ? "Add filament" : "Edit filament",
                        subtitle: product.map { "\($0.brand) · \($0.name)" } ?? "New rolls will be added to your inventory.",
                        icon: "shippingbox")
            Picker("Section", selection: $section) {
                ForEach(EditorSection.allCases, id: \.self) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
            Divider()

            switch section {
            case .filament: identityForm
            case .details: detailForm
            case .photo:
                ScrollView {
                    PhotoEditor(data: $draft.photo, source: $draft.photoSource,
                                brand: draft.brand, material: draft.material, colorName: draft.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(22)
                }
            }
            Divider()
            SheetFooter(label: product == nil ? "Add filament" : "Save changes",
                        cancel: { dismiss() }, save: save)
        }
        .frame(width: 560, height: 550)
        .alert("Check the filament details", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    private var colorBinding: Binding<Color> {
        Binding(get: { editorColor(draft.hex) }, set: { if let hex = editorHex($0) { draft.hex = hex } })
    }

    @ViewBuilder
    private func suggestedField(_ title: String, value: Binding<String>, options: [String],
                                prompt: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 5) {
                TextField(title, text: value, prompt: Text(prompt))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                Menu {
                    ForEach(options, id: \.self) { option in Button(option) { value.wrappedValue = option } }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Choose \(title.lowercased())")
            }
        }
    }

    private var identityForm: some View {
        Form {
            Section {
                suggestedField("Brand", value: $draft.brand, options: brandOptions, prompt: "e.g. SUNLU")
                suggestedField("Material", value: $draft.material, options: materialOptions, prompt: "e.g. PETG")
                TextField("Product line or finish", text: $draft.variant, prompt: Text("e.g. Matte or PETG HF"))
                TextField("Color name", text: $draft.name, prompt: Text("Manufacturer’s color name"))
                ColorPicker("Color swatch", selection: colorBinding, supportsOpacity: false)
            }
            Section("Rolls") {
                if product == nil {
                    TextField("Number of rolls", text: $quantity)
                }
                TextField(product == nil ? "Full roll weight (g)" : "Default new roll weight (g)", text: $capacity)
                TextField("Storage location", text: $draft.location, prompt: Text("e.g. Dry box A"))
                if product == nil {
                    Toggle("First roll is already open", isOn: $firstPartial)
                        .onChange(of: firstPartial) { _, opened in
                            if opened { firstWeight = capacity }
                        }
                    if firstPartial {
                        TextField("First roll remaining (g)", text: $firstWeight)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var detailForm: some View {
        Form {
            Section("Print settings") {
                TextField("Diameter (mm)", text: $diameter)
                TextField("Low-stock threshold (g)", text: $threshold)
            }
            Section("Purchase") {
                if product == nil {
                    Picker("Price applies to", selection: $packPrice) {
                        Text("One roll").tag(false)
                        Text("All rolls in this purchase").tag(true)
                    }
                }
                TextField(packPrice ? "Total purchase price ($)" : "Price per roll ($)", text: $price,
                          prompt: Text("Optional"))
            }
            Section("Notes") {
                TextField("Notes", text: $draft.notes, prompt: Text("Print settings, drying notes, or supplier details"),
                          axis: .vertical)
                    .lineLimit(3...6)
                    .labelsHidden()
            }
        }
        .formStyle(.grouped)
    }

    private func save() {
        do {
            var item = draft
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.brand = item.brand.trimmingCharacters(in: .whitespacesAndNewlines)
            item.material = item.material.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.name.isEmpty, !item.brand.isEmpty, !item.material.isEmpty else {
                section = .filament
                throw EditorIssue.invalid("Enter the brand, material, and color name.")
            }
            if let knownMaterial = materialOptions.first(where: { $0.caseInsensitiveCompare(item.material) == .orderedSame }) {
                item.material = knownMaterial
            }
            if let knownBrand = brandOptions.first(where: { $0.caseInsensitiveCompare(item.brand) == .orderedSame }) {
                item.brand = knownBrand
            }
            item.location = item.location.trimmingCharacters(in: .whitespacesAndNewlines)
            item.variant = item.variant.trimmingCharacters(in: .whitespacesAndNewlines)
            var count = 1
            do {
                item.capacity = try wholeNumber(capacity, in: 1...100_000, label: "roll weight in grams")
                if product == nil {
                    count = try wholeNumber(quantity, in: 1...999, label: "number of rolls")
                    let remaining = firstPartial
                        ? try wholeNumber(firstWeight, in: 0...item.capacity, label: "first roll remaining")
                        : item.capacity
                    item.rolls = (0..<count).map { index in
                        let isOpen = firstPartial && index == 0
                        return Roll(capacity: item.capacity, left: isOpen ? remaining : item.capacity, opened: isOpen)
                    }
                }
            } catch {
                section = .filament
                throw error
            }
            do {
                item.diameter = try decimalNumber(diameter, in: 0.01...10, label: "diameter in millimeters")
                item.threshold = try wholeNumber(threshold, in: 0...1_000_000, label: "low-stock threshold")
                let amount = price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 :
                    try decimalNumber(price, in: 0...100_000, label: "purchase price")
                item.price = packPrice ? amount / Double(count) : amount
            } catch {
                section = .details
                throw error
            }
            try store.change { inventory in
                if let product {
                    guard let index = inventory.products.firstIndex(where: { $0.id == product.id }) else {
                        throw EditorIssue.invalid("This filament is no longer in the inventory.")
                    }
                    var original = product
                    original.rolls = inventory.products[index].rolls
                    original.wanted = inventory.products[index].wanted
                    guard original == inventory.products[index] else {
                        throw EditorIssue.invalid("This filament changed while you were editing. Reopen it to review the latest details.")
                    }
                    item.rolls = inventory.products[index].rolls
                    item.wanted = inventory.products[index].wanted
                    inventory.products[index] = item
                } else {
                    inventory.products.append(item)
                }
            }
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

enum RollAction: Hashable, Identifiable {
    case usage(String?)
    case adjust(String)
    case restock
    case shopping

    var id: Self { self }
}

private enum RollCondition: String, CaseIterable {
    case sealed = "Sealed"
    case open = "Open"
    case empty = "Empty"
}

struct RollActionSheet: View {
    let action: RollAction
    let product: Filament
    @ObservedObject var store: InventoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var rollID: String
    @State private var condition: RollCondition
    @State private var grams: String
    @State private var quantity: String
    @State private var capacity: String
    @State private var location: String
    @State private var project = ""
    @State private var date = Date()
    @State private var failure: String?

    init(action: RollAction, product: Filament, store: InventoryStore) {
        self.action = action
        self.product = product
        self.store = store
        let roll: Roll?
        switch action {
        case let .usage(id):
            let available = product.rolls.filter { $0.left > 0 }
            roll = available.first { $0.id == id } ?? available.first { $0.opened } ?? available.first
        case let .adjust(id):
            roll = product.rolls.first { $0.id == id }
        case .restock, .shopping:
            roll = nil
        }
        _rollID = State(initialValue: roll?.id ?? "")
        _condition = State(initialValue: roll?.left == 0 ? .empty : (roll?.opened == true ? .open : .sealed))
        if case .adjust = action { _grams = State(initialValue: roll.map { String($0.left) } ?? "") }
        else { _grams = State(initialValue: "") }
        _quantity = State(initialValue: String(max(1, product.wanted)))
        _capacity = State(initialValue: String(product.capacity))
        _location = State(initialValue: roll?.location ?? "")
    }

    private var title: String {
        switch action {
        case .usage: return "Log print usage"
        case .adjust: return "Adjust roll"
        case .restock: return "Receive rolls"
        case .shopping: return "Shopping quantity"
        }
    }

    private var saveTitle: String {
        switch action {
        case .usage: return "Log usage"
        case .adjust: return "Save adjustment"
        case .restock: return "Add rolls"
        case .shopping: return "Save quantity"
        }
    }

    private var icon: String {
        switch action {
        case .usage: return "printer"
        case .adjust: return "slider.horizontal.3"
        case .restock: return "shippingbox"
        case .shopping: return "cart"
        }
    }

    private var selectedRoll: Roll? { product.rolls.first { $0.id == rollID } }

    private var errorPresented: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: "\(product.brand) · \(product.material) · \(product.name)", icon: icon)
            Divider()
            Form {
                switch action {
                case .usage:
                    Section {
                        Picker("Roll", selection: $rollID) {
                            ForEach(Array(product.rolls.enumerated()).filter { $0.element.left > 0 }, id: \.element.id) { index, roll in
                                Text("Roll \(index + 1) · \(roll.left) g · \(roll.opened ? "Open" : "Sealed")")
                                    .tag(roll.id)
                            }
                        }
                        TextField("Filament used (g)", text: $grams)
                        TextField("Project", text: $project, prompt: Text("Optional"))
                        DatePicker("Print date", selection: $date, in: ...Date(), displayedComponents: .date)
                    }
                case .adjust:
                    Section {
                        if let index = product.rolls.firstIndex(where: { $0.id == rollID }),
                           let roll = selectedRoll {
                            LabeledContent("Roll", value: "\(index + 1) · \(roll.capacity) g capacity")
                            Picker("Condition", selection: $condition) {
                                ForEach(RollCondition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            if condition == .open { TextField("Remaining filament (g)", text: $grams) }
                            TextField("Roll location", text: $location,
                                      prompt: Text(product.location.isEmpty ? "Use filament location" : product.location))
                        } else { Text("This roll is unavailable.") }
                    }
                case .restock:
                    Section {
                        TextField("Rolls received", text: $quantity)
                        TextField("Weight per roll (g)", text: $capacity)
                    }
                case .shopping:
                    Section {
                        TextField("Rolls to buy", text: $quantity)
                    } footer: {
                        Text("Enter zero to clear a planned purchase. Low-stock filaments remain on the shopping list.")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            SheetFooter(label: saveTitle, cancel: { dismiss() }, save: save)
        }
        .frame(width: 450, height: 355)
        .alert("Couldn’t save the change", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func save() {
        do {
            switch action {
            case .usage:
                guard let roll = selectedRoll, roll.left > 0 else { throw EditorIssue.invalid("Choose a roll with filament remaining.") }
                let used = try wholeNumber(grams, in: 1...roll.left, label: "filament used in grams")
                try store.logUsage(productID: product.id, rollID: rollID, grams: used,
                                   project: project.trimmingCharacters(in: .whitespacesAndNewlines), date: date)
            case .adjust:
                guard let roll = selectedRoll else { throw EditorIssue.invalid("This roll is unavailable.") }
                guard store.data.products.first(where: { $0.id == product.id })?.rolls.first(where: { $0.id == rollID }) == roll else {
                    throw EditorIssue.invalid("This roll changed while you were editing. Reopen it to review its current weight.")
                }
                let left: Int
                switch condition {
                case .sealed: left = roll.capacity
                case .empty: left = 0
                case .open: left = try wholeNumber(grams, in: 1...roll.capacity, label: "remaining filament in grams")
                }
                let override = location.trimmingCharacters(in: .whitespacesAndNewlines)
                try store.adjustRoll(productID: product.id, rollID: rollID, remaining: left,
                                     opened: condition != .sealed, location: override.isEmpty ? nil : override)
            case .restock:
                let count = try wholeNumber(quantity, in: 1...999, label: "rolls received")
                let weight = try wholeNumber(capacity, in: 1...100_000, label: "weight per roll in grams")
                try store.restock(productID: product.id, count: count, capacity: weight)
            case .shopping:
                let count = try wholeNumber(quantity, in: 0...999, label: "rolls to buy")
                try store.change { inventory in
                    guard let index = inventory.products.firstIndex(where: { $0.id == product.id }) else {
                        throw EditorIssue.invalid("This filament is unavailable.")
                    }
                    guard inventory.products[index].wanted == product.wanted else {
                        throw EditorIssue.invalid("The shopping quantity changed. Reopen it to review the new quantity.")
                    }
                    inventory.products[index].wanted = count
                }
            }
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
