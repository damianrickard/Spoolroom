import SwiftUI
import UIKit

private func mass(_ grams: Int) -> String {
    if grams < 1000 { return "\(grams) g" }
    return (Double(grams) / 1000).formatted(.number.precision(.fractionLength(0...3))) + " kg"
}

private func rollCount(_ count: Int) -> String {
    "\(count) \(count == 1 ? "roll" : "rolls")"
}

private func swatch(_ hex: String) -> Color {
    let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x92a989
    return Color(red: Double((value >> 16) & 255) / 255,
                 green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
}

private func matches(_ product: Filament, _ text: String) -> Bool {
    let terms = text.split(whereSeparator: \.isWhitespace)
    if terms.isEmpty { return true }
    let words = ([product.brand, product.name, product.material, product.variant, product.location, product.notes]
                 + product.rolls.compactMap(\.location)).joined(separator: " ")
    return terms.allSatisfy { words.localizedCaseInsensitiveContains(String($0)) }
}

private struct ShelfPhoto: View {
    let product: Filament
    var body: some View {
        GeometryReader { context in
            let color = swatch(product.hex)
            ZStack {
                if let data = product.photo, let image = UIImage(data: data) {
                    Color.white
                    Image(uiImage: image).resizable().scaledToFit().padding(4)
                } else {
                    color.opacity(0.16)
                    Canvas { g, size in
                        let scale = min(size.width / 125, size.height / 90) * 0.90
                        g.translateBy(x: size.width / 2, y: size.height / 2)
                        g.scaleBy(x: scale, y: scale)
                        g.rotate(by: .degrees(13))
                        let rim = Color(red: 0.19, green: 0.24, blue: 0.21)
                        func oval(_ x: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
                            Path(ellipseIn: CGRect(x: x - w/2, y: -h/2, width: w, height: h))
                        }
                        g.fill(oval(-19, 46, 72), with: .color(rim))
                        for i in -18...18 {
                            let turn = oval(CGFloat(i), 40, 62)
                            g.fill(turn, with: .color(color))
                            g.stroke(turn, with: .color(i.isMultiple(of: 3) ? .white.opacity(0.28) : .black.opacity(0.10)), lineWidth: 0.6)
                        }
                        g.stroke(oval(18, 42, 68), with: .color(rim), lineWidth: 5)
                        for i in 0..<5 {
                            let angle = Double(i) * 2 * .pi / 5
                            var spoke = Path()
                            spoke.move(to: CGPoint(x: 18, y: 0))
                            spoke.addLine(to: CGPoint(x: 18 + 19 * cos(angle), y: 32 * sin(angle)))
                            g.stroke(spoke, with: .color(rim), lineWidth: 4)
                        }
                        g.fill(oval(18, 11, 17), with: .color(rim))
                    }
                }
            }.frame(width: context.size.width, height: context.size.height)
        }.accessibilityHidden(true)
    }
}

struct MobileInventory: View {
    @ObservedObject var store: InventoryStore
    let present: (ShelfSheet) -> Void
    @State private var query = ""
    @State private var material = ""
    @State private var lowOnly = false
    @State private var sort = ShelfSort.name
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum ShelfSort: String, CaseIterable {
        case name = "Color name", brand = "Brand", remaining = "Least remaining"
    }

    private var filtered: [Filament] {
        store.data.products.filter { product in
            (material.isEmpty || product.material == material) && (!lowOnly || product.low) && matches(product, query)
        }.sorted { a, b in
            if sort == .remaining && a.remaining != b.remaining { return a.remaining < b.remaining }
            if sort == .brand && a.brand != b.brand { return a.brand.localizedStandardCompare(b.brand) == .orderedAscending }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !store.data.products.isEmpty {
                    HStack(spacing: 10) {
                        metric("Rolls", String(store.data.products.reduce(0) { $0 + $1.liveCount }), icon: "shippingbox")
                        metric("Remaining", mass(store.data.products.reduce(0) { $0 + $1.remaining }), icon: "scalemass")
                    }
                    if !material.isEmpty || lowOnly {
                        HStack {
                            if !material.isEmpty { Text(material) }
                            if lowOnly { Label("Low stock", systemImage: "exclamationmark.circle") }
                            Spacer()
                            Button("Clear") { material = ""; lowOnly = false }
                        }.font(.subheadline)
                    }
                }
                if store.data.products.isEmpty {
                    ContentUnavailableView {
                        Label("Add your first filament", systemImage: "shippingbox")
                    } description: {
                        Text("Start with the brand, material, color, and roll count.")
                    } actions: {
                        Button("Add filament") { present(.add) }.buttonStyle(.borderedProminent)
                        Button("Scan spool", systemImage: "barcode.viewfinder") { present(.scan) }
                            .buttonStyle(.bordered)
                        Text("Already using Spoolroom on your Mac? Enable iCloud in Settings.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding(.vertical, 32)
                } else if filtered.isEmpty {
                    ContentUnavailableView {
                        Label("No matching filaments", systemImage: "magnifyingglass")
                    } actions: { Button("Clear search and filters") { query = ""; material = ""; lowOnly = false } }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 250 : 150, maximum: 360), spacing: 12)], alignment: .leading, spacing: 14) {
                        ForEach(filtered) { product in
                            NavigationLink(value: product.id) {
                                VStack(alignment: .leading, spacing: 0) {
                                    ShelfPhoto(product: product).frame(height: 100)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text([product.brand, product.material].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                        HStack(spacing: 6) {
                                            Circle().fill(swatch(product.hex)).frame(width: 10, height: 10)
                                                .overlay(Circle().stroke(.secondary.opacity(0.4)))
                                            Text(product.name).font(.headline)
                                        }
                                        Text("\(rollCount(product.liveCount)) · \(mass(product.remaining))").font(.subheadline).foregroundStyle(.secondary)
                                        if product.low { Label("Low stock", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                                    }.padding(10)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 13))
                                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.quaternary))
                            }
                            .accessibilityElement(children: .combine)
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Edit filament", systemImage: "pencil") { present(.edit(product)) }
                                Button("Log usage", systemImage: "minus.circle") { present(.roll(product, .usage(nil))) }.disabled(product.liveCount == 0)
                                Button("Add rolls", systemImage: "plus.circle") { present(.roll(product, .restock)) }
                            }
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: 1100)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Inventory")
        .searchable(text: $query, prompt: "Color, brand, material, or location")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Material", selection: $material) {
                        Text("All materials").tag("")
                        ForEach(Array(Set(store.data.products.map(\.material))).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Low stock only", isOn: $lowOnly)
                    Picker("Sort by", selection: $sort) {
                        ForEach(ShelfSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Filter and sort", systemImage: material.isEmpty && !lowOnly ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                Button { present(.scan) } label: { Label("Scan spool", systemImage: "barcode.viewfinder") }
                Button { present(.add) } label: { Label("Add filament", systemImage: "plus") }
            }
        }
    }

    private func metric(_ title: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MobileFilamentDetail: View {
    @ObservedObject var store: InventoryStore
    let id: String
    let present: (ShelfSheet) -> Void
    @State private var deleting: Filament?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let p = store.data.products.first(where: { $0.id == id }) {
                List {
                    Section {
                        ShelfPhoto(product: p).frame(height: 170).listRowInsets(EdgeInsets())
                        VStack(alignment: .leading, spacing: 6) {
                            Text([p.brand, p.material, p.variant].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.headline)
                            Text("\(rollCount(p.liveCount)) · \(mass(p.remaining)) remaining").foregroundStyle(.secondary)
                        }
                        Button { present(.roll(p, .usage(nil))) } label: { Label("Log print usage", systemImage: "minus.circle") }
                            .disabled(p.liveCount == 0)
                        Button { present(.roll(p, .restock)) } label: { Label("Add rolls", systemImage: "plus.circle") }
                    }
                    Section("Individual rolls") {
                        ForEach(Array(p.rolls.enumerated()), id: \.element.id) { index, roll in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Roll \(index + 1)").font(.headline)
                                    let condition = roll.left == 0 ? "Empty" : roll.opened ? "Open" : "Sealed"
                                    Text([condition, roll.location ?? p.location].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(mass(roll.left)).font(.body.monospacedDigit())
                                Menu {
                                    Button("Log usage") { present(.roll(p, .usage(roll.id))) }.disabled(roll.left == 0)
                                    Button("Adjust weight or location") { present(.roll(p, .adjust(roll.id))) }
                                } label: { Label("Roll \(index + 1) actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                            }
                        }
                    }
                    Section("Filament details") {
                        LabeledContent("Diameter", value: p.diameter.formatted() + " mm")
                        LabeledContent("Full roll", value: mass(p.capacity))
                        if !p.location.isEmpty { LabeledContent("Storage", value: p.location) }
                        LabeledContent("Low stock at", value: mass(p.threshold))
                        if p.price > 0 { LabeledContent("Price per roll", value: p.price.formatted(.currency(code: "USD"))) }
                        if let source = p.photoSource, let url = URL(string: source), ["https","http"].contains(url.scheme?.lowercased() ?? "") {
                            Link("Manufacturer photo source", destination: url)
                        }
                        Button { present(.roll(p, .shopping)) } label: {
                            LabeledContent("Planned purchase", value: rollCount(p.wanted))
                        }
                        if !p.notes.isEmpty { Text(p.notes).textSelection(.enabled) }
                    }
                    Section {
                        Button("Delete filament", role: .destructive) { deleting = p }
                    }
                }.navigationTitle(p.name)
                    .toolbar { Button("Edit") { present(.edit(p)) } }
            } else {
                ContentUnavailableView("Filament removed", systemImage: "shippingbox")
            }
        }
        .confirmationDialog("Delete filament and its rolls?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { p in
            Button("Delete \(p.name)", role: .destructive) {
                do {
                    try store.change { db in
                        guard db.products.first(where: { $0.id == id }) == p else {
                            throw InventoryError("This filament changed. Review its details before deleting.")
                        }
                        db.products.removeAll { $0.id == id }
                    }
                    dismiss()
                } catch { issue = error.localizedDescription }
            }
        } message: { _ in Text("Print history will keep its recorded weights and costs.") }
        .alert("Inventory", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

struct MobileHistory: View {
    @ObservedObject var store: InventoryStore
    @State private var query = ""
    @State private var undo: Usage?
    @State private var issue: String?

    private var entries: [Usage] {
        store.data.usage.filter { u in
            query.isEmpty || [u.name, u.project, u.brand, u.material, u.date].contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "No prints logged" : "No matching prints", systemImage: "clock")
                } description: {
                    Text(query.isEmpty ? "Open a filament in Inventory and tap Log print usage." : "Try a different project, color, or date.")
                }.listRowBackground(Color.clear)
            } else {
                ForEach(entries) { u in
                    let product = store.data.products.first { $0.id == u.product }
                    let roll = product?.rolls.first { $0.id == u.roll }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(u.project.isEmpty ? u.name : u.project).font(.headline)
                            Spacer()
                            Text(mass(u.grams)).font(.body.monospacedDigit())
                        }
                        Text([u.brand, u.material, u.name].joined(separator: " · ")).font(.subheadline)
                        HStack {
                            Text(u.date)
                            if let cents = u.costCents { Text((Double(cents) / 100).formatted(.currency(code: "USD"))) }
                            Spacer()
                            Menu {
                                if product != nil { NavigationLink("View filament", value: u.product) }
                                Button("Undo usage", role: .destructive) { undo = u }
                                    .disabled(u.adjusted == true || roll == nil || ((roll?.left ?? 0) + u.grams > (roll?.capacity ?? 0)))
                            } label: { Label("Print actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                        }.font(.footnote).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }
            }
        }
        .navigationTitle("Usage history")
        .searchable(text: $query, prompt: "Project, date, or filament")
        .confirmationDialog("Undo recorded usage?", isPresented: Binding(get: { undo != nil }, set: { if !$0 { undo = nil } }), presenting: undo) { u in
            Button("Return \(mass(u.grams)) to the roll", role: .destructive) {
                do { try store.undoUsage(id: u.id) } catch { issue = error.localizedDescription }
            }
        } message: { u in Text("Remove this print from usage history and restore its filament to \(u.name).") }
        .alert("Usage history", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

struct MobileShopping: View {
    @ObservedObject var store: InventoryStore
    let present: (ShelfSheet) -> Void
    private var products: [Filament] {
        store.data.products.filter { $0.low || $0.wanted > 0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    var body: some View {
        List {
            if products.isEmpty {
                ContentUnavailableView {
                    Label("Shopping list is empty", systemImage: "cart")
                } description: {
                    Text("Low-stock filaments appear here. Use the plus button to plan your next purchase.")
                }.listRowBackground(Color.clear)
            }
            ForEach(products) { p in
                VStack(alignment: .leading, spacing: 10) {
                    NavigationLink(value: p.id) {
                        HStack {
                            ShelfPhoto(product: p).frame(width: 54, height: 49).clipShape(RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading) {
                                Text(p.name).font(.headline)
                                Text([p.brand, p.material].joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("\(mass(p.remaining)) left · \(rollCount(max(1, p.wanted))) to buy").font(.subheadline)
                    HStack {
                        Button("Change quantity") { present(.roll(p, .shopping)) }.buttonStyle(.bordered)
                        Button("Receive rolls") { present(.roll(p, .restock)) }.buttonStyle(.borderedProminent)
                    }.controlSize(.small)
                }.padding(.vertical, 4)
            }
        }
        .navigationTitle("Shopping list")
        .toolbar {
            Button { present(store.data.products.isEmpty ? .add : .chooseShopping) } label: {
                Label("Add to shopping list", systemImage: "plus")
            }
        }
    }
}

struct ShoppingPicker: View {
    @ObservedObject var store: InventoryStore
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List(store.data.products.filter { matches($0, search) }) { p in
                Button {
                    choose(p.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.name).font(.headline)
                        Text([p.brand, p.material].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.searchable(text: $search)
                .navigationTitle("Choose filament")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
