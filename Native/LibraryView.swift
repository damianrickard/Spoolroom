import AppKit
import SwiftUI

private extension Color {
    init(filamentHex hex: String) {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x91A895
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private func mass(_ amount: Int) -> String {
    if amount < 1000 { return "\(amount) g" }
    return (Double(amount) / 1000).formatted(.number.precision(.fractionLength(0...3))) + " kg"
}

struct FilamentLibrary: View {
    @ObservedObject var store: InventoryStore
    let add: () -> Void
    let details: (Filament) -> Void
    let edit: (Filament) -> Void
    let action: (Filament, RollAction) -> Void

    @State private var search = ""
    @State private var material = ""
    @State private var onlyLow = false
    @State private var sort = LibrarySort.name
    @State private var brand = ""
    @State private var location = ""
    @State private var showingFilters = false

    private enum LibrarySort: String, CaseIterable {
        case name = "Color name", brand = "Brand", weight = "Least remaining"
    }

    private func storageLocations(_ p: Filament) -> [String] {
        ([p.location] + p.rolls.compactMap(\.location)).filter { !$0.isEmpty }
    }

    private var products: [Filament] {
        store.data.products.filter { p in
            let tags = [p.name, p.brand, p.material, p.variant, p.notes] + storageLocations(p)
            return (material.isEmpty || material == p.material)
                && (brand.isEmpty || p.brand == brand)
                && (location.isEmpty || storageLocations(p).contains(location))
                && (!onlyLow || p.low)
                && (search.isEmpty || tags.contains { $0.localizedCaseInsensitiveContains(search) })
        }.sorted { first, second in
            if sort == .weight && first.remaining != second.remaining { return first.remaining < second.remaining }
            if sort == .brand && first.brand != second.brand { return first.brand.localizedStandardCompare(second.brand) == .orderedAscending }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Filament inventory").font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("\(store.data.products.count) filament \(store.data.products.count == 1 ? "color" : "colors") in your workshop").foregroundStyle(.secondary)
                    }
                    Spacer()
                    SpoolDrawing(color: .init(red: 0.48, green: 0.65, blue: 0.53)).frame(width: 82, height: 63).accessibilityHidden(true)
                }
                HStack(spacing: 10) {
                    stat("Rolls in stock", String(store.data.products.reduce(0) { $0 + $1.liveCount }), "shippingbox", .teal)
                    stat("Remaining", mass(store.data.products.reduce(0) { $0 + $1.remaining }), "scalemass", .indigo)
                    stat("Low stock", String(store.data.products.filter(\.low).count), "cart", .orange)
                }
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search colors, brands, or locations", text: $search).textFieldStyle(.plain)
                            .accessibilityLabel("Search inventory")
                        if !search.isEmpty {
                            Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Clear search")
                        }
                    }.padding(.horizontal, 10).frame(height: 31)
                        .background(.background, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
                    Picker("Material", selection: $material) {
                        Text("All materials").tag("")
                        ForEach(Array(Set(store.data.products.map(\.material))).sorted(), id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().fixedSize().accessibilityLabel("Filter by material")
                    Button { showingFilters.toggle() } label: {
                        Label("Filters", systemImage: onlyLow || !brand.isEmpty || !location.isEmpty ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }.popover(isPresented: $showingFilters) { filterOptions }
                }
                if store.data.products.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "shippingbox").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                        Text("Add your first filament").font(.title2.weight(.semibold))
                        Text("Enter the brand, material, and color. Add a manufacturer photo to recognize it on the shelf.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 350)
                        Button(action: add) { Label("Add filament", systemImage: "plus") }.buttonStyle(.borderedProminent)
                    }.padding(34).frame(maxWidth: .infinity, minHeight: 240).background(.background, in: RoundedRectangle(cornerRadius: 12))
                } else if products.isEmpty {
                    ContentUnavailableView {
                        Label("No matching filaments", systemImage: "magnifyingglass")
                    } actions: { Button("Clear filters", action: clearFilters) }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 340), spacing: 14)], alignment: .leading, spacing: 14) {
                        ForEach(products) { product in
                            Button { details(product) } label: { FilamentCard(product: product) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("View details") { details(product) }
                                    Button("Edit filament…") { edit(product) }
                                    Button("Log print usage…") { action(product, .usage(nil)) }.disabled(product.liveCount == 0)
                                    Button("Add rolls…") { action(product, .restock) }
                                }
                        }
                    }
                }
            }.padding(24).frame(maxWidth: 1450)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var filterOptions: some View {
        Form {
            Picker("Brand", selection: $brand) {
                Text("All brands").tag("")
                ForEach(Array(Set(store.data.products.map(\.brand))).sorted(), id: \.self) { Text($0).tag($0) }
            }
            Picker("Location", selection: $location) {
                Text("All locations").tag("")
                ForEach(Array(Set(store.data.products.flatMap(storageLocations))).sorted(), id: \.self) { Text($0).tag($0) }
            }
            Picker("Sort by", selection: $sort) {
                ForEach(LibrarySort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Low stock only", isOn: $onlyLow)
            Button("Clear filters", action: clearFilters)
        }.padding(18).frame(width: 270)
    }

    private func clearFilters() { search = ""; material = ""; brand = ""; location = ""; onlyLow = false; sort = .name }

    private func stat(_ title: String, _ value: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 30, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth: .infinity).background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

private struct SpoolDrawing: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let scale = min(size.width / 144, size.height / 108)
            ctx.translateBy(x: (size.width - 144 * scale) / 2, y: (size.height - 108 * scale) / 2)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 72, y: 54)
            ctx.rotate(by: .degrees(14))
            let graphite = Color(red: 0.17, green: 0.21, blue: 0.20)
            func ellipse(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - width / 2, y: -height / 2, width: width, height: height))
            }
            ctx.fill(ellipse(-23, 55, 88), with: .color(graphite))
            for x in stride(from: -22, through: 23, by: 1) {
                let coil = ellipse(CGFloat(x), 48, 75)
                ctx.fill(coil, with: .color(color))
                ctx.stroke(coil, with: .color(x.isMultiple(of: 3) ? .white.opacity(0.25) : .black.opacity(0.12)), lineWidth: 0.6)
            }
            var face = ellipse(23, 57, 89)
            for i in 0..<5 {
                let a = Double(i) * .pi * 2 / 5 + 0.16
                var slot = Path()
                for j in 0...12 {
                    let t = a + Double(j) * 0.066
                    let p = CGPoint(x: 23 + 23 * cos(t), y: 36 * sin(t))
                    if j == 0 { slot.move(to: p) } else { slot.addLine(to: p) }
                }
                for j in (0...12).reversed() {
                    let t = a + Double(j) * 0.066
                    slot.addLine(to: CGPoint(x: 23 + 9 * cos(t), y: 14 * sin(t)))
                }
                slot.closeSubpath(); face.addPath(slot)
            }
            ctx.fill(face, with: .linearGradient(Gradient(colors: [graphite.opacity(0.85), graphite]), startPoint: CGPoint(x: 0, y: -45), endPoint: CGPoint(x: 45, y: 40)), style: FillStyle(eoFill: true))
            ctx.fill(ellipse(23, 10, 15), with: .color(.black.opacity(0.7)))
        }
    }
}

private struct FilamentPhoto: View {
    let product: Filament
    var body: some View {
        ZStack {
            if let data = product.photo, let image = NSImage(data: data) {
                Color.white
                Image(nsImage: image).resizable().scaledToFit().padding(6)
            } else {
                Color(filamentHex: product.hex).opacity(0.13)
                SpoolDrawing(color: Color(filamentHex: product.hex)).padding(7)
            }
        }.accessibilityLabel(product.photo == nil ? "Color illustration of \(product.name)" : "Imported photo of \(product.name)")
    }
}

private struct FilamentCard: View {
    let product: Filament
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilamentPhoto(product: product).frame(height: 116).frame(maxWidth: .infinity).clipped()
            VStack(alignment: .leading, spacing: 5) {
                Text(product.brand + " · " + product.material).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack {
                    Circle().fill(Color(filamentHex: product.hex)).frame(width: 11, height: 11).overlay(Circle().strokeBorder(.gray.opacity(0.35)))
                    Text(product.name).font(.headline).lineLimit(1)
                }
                Text("\(product.liveCount) \(product.liveCount == 1 ? "roll" : "rolls") · \(mass(product.remaining))")
                    .font(.callout).foregroundStyle(product.low ? Color.orange : Color.secondary)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }.background(.background).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct FilamentDetail: View {
    let product: Filament
    let edit: () -> Void
    let action: (RollAction) -> Void
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(product.name).font(.title.bold())
                    Text([product.brand, product.material, product.variant].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 18) {
                        FilamentPhoto(product: product).frame(width: 190, height: 142).clipShape(RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 7) {
                            Text("\(mass(product.remaining)) remaining").font(.title3.bold())
                            Text("\(product.liveCount) \(product.liveCount == 1 ? "roll" : "rolls") in stock · \(product.diameter.formatted()) mm")
                            if !product.location.isEmpty { Label(product.location, systemImage: "mappin") }
                            if product.price > 0 { Text("\(product.price.formatted(.currency(code: "USD"))) per roll") }
                            Text("Low-stock threshold: \(mass(product.threshold))").font(.caption).foregroundStyle(.secondary)
                            if let source = product.photoSource, let url = URL(string: source), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                                Link("Photo source", destination: url)
                            }
                        }
                    }
                    if !product.notes.isEmpty { Text(product.notes).textSelection(.enabled) }
                    HStack {
                        Button("Log usage…") { action(.usage(nil)) }.buttonStyle(.borderedProminent).disabled(product.liveCount == 0)
                        Button("Add rolls…") { action(.restock) }
                        Button("Shopping quantity…") { action(.shopping) }
                        Spacer()
                        Button("Edit…", action: edit)
                    }
                    Divider()
                    Text("Individual rolls").font(.headline)
                    ForEach(Array(product.rolls.enumerated()), id: \.element.id) { i, roll in
                        HStack(spacing: 10) {
                            Image(systemName: roll.left == 0 ? "circle.dashed" : roll.opened ? "circle.lefthalf.filled" : "circle.fill")
                                .foregroundStyle(Color(filamentHex: product.hex))
                            VStack(alignment: .leading) {
                                Text("Roll \(i + 1)").font(.headline)
                                Text([roll.left == 0 ? "Empty" : roll.opened ? "Open" : "Sealed", roll.location ?? product.location].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(mass(roll.left)) / \(mass(roll.capacity))").monospacedDigit()
                            Button("Log…") { action(.usage(roll.id)) }.disabled(roll.left == 0)
                            Button("Adjust…") { action(.adjust(roll.id)) }
                        }
                        Divider()
                    }
                    Button("Delete filament…", role: .destructive, action: delete)
                }.padding(20)
            }
        }.frame(width: 630, height: 540)
    }
}
