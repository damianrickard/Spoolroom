import AVFoundation
import SwiftUI
import Vision
import VisionKit

struct SpoolScan {
    let code: String
    let label: String

    static func display(_ code: String) -> String {
        code.hasPrefix("sku:") ? String(code.dropFirst(4)) : code
    }
}

private enum BarcodeFormat: String, CaseIterable {
    case retail = "UPC / EAN / GTIN"
    case upce = "Compressed UPC-E"
    case sku = "Manufacturer SKU"

    func interpret(_ text: String) -> SpoolScan? {
        let label = self == .sku ? text : text.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: String?
        switch self {
        case .retail:
            guard label.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            code = SpoolBarcode.canonical(label)
        case .upce: code = SpoolBarcode.expandedUPCE(label)
        case .sku: code = SpoolBarcode.vendorCode(label)
        }
        return code.map { SpoolScan(code: $0, label: label) }
    }
}

struct MobileBarcodeScanner: View {
    @ObservedObject var store: InventoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var scan: SpoolScan?

    var body: some View {
        NavigationStack {
            Group {
                if let scan {
                    BarcodeReview(store: store, scan: scan, finish: { dismiss() })
                        .id(scan.code)
                } else {
                    BarcodeCapture { scan = $0 }
                }
            }
            .navigationTitle(scan == nil ? "Scan spool" : "Scanned spool")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if scan != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Scan again") { scan = nil }
                    }
                }
            }
        }
    }
}

private struct BarcodeCapture: View {
    let found: (SpoolScan) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var manual = false
    @State private var value = ""
    @State private var format: BarcodeFormat = .retail
    @State private var invalid = false
    @State private var ready = false
    @State private var unavailable: String?

    var body: some View {
        Form {
            if manual {
                Section("Enter barcode") {
                    Picker("Barcode type", selection: $format) {
                        ForEach(BarcodeFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    TextField(format == .sku ? "Manufacturer SKU" : "Digits under barcode", text: $value)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(format == .sku ? .asciiCapable : .numberPad)
                        .onSubmit(submit)
                    if invalid {
                        Text(format == .sku ? "Enter the code printed on the package." : "Check the digits and barcode type.")
                            .foregroundStyle(.red)
                    }
                    Button("Look up barcode", action: submit).disabled(value.isEmpty)
                }
                .onChange(of: value) { invalid = false }
                .onChange(of: format) { invalid = false }
                Button("Use camera", systemImage: "camera") { manual = false }
            } else {
                Section {
                    if ready {
                        BarcodeCamera(found: found, unavailable: { reason in
                            ready = false
                            unavailable = reason
                        })
                        .frame(height: 290)
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Scan a barcode on the filament packaging")
                    } else if let unavailable {
                        Text(unavailable)
                        if AVCaptureDevice.authorizationStatus(for: .video) == .denied,
                           let settings = URL(string: UIApplication.openSettingsURLString) {
                            Button("Open Settings") { openURL(settings) }
                        }
                    } else {
                        ProgressView("Preparing camera…")
                    }
                } footer: {
                    if ready { Text("Point the camera at one product barcode on the box or spool.") }
                }
                Button("Enter barcode manually", systemImage: "keyboard") { manual = true }
            }
        }
        .task(id: manual || scenePhase != .active) {
            guard !manual, scenePhase == .active else { ready = false; return }
            await prepareCamera()
        }
    }

    private func submit() {
        if let scan = format.interpret(value) { found(scan) } else { invalid = true }
    }

    private func prepareCamera() async {
        ready = false
        unavailable = nil
        guard DataScannerViewController.isSupported else {
            unavailable = "Live scanning is unavailable on this device. You can enter the barcode below."
            return
        }
        let authorized: Bool
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            authorized = await AVCaptureDevice.requestAccess(for: .video)
        } else {
            authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        }
        guard !Task.isCancelled else { return }
        guard authorized, DataScannerViewController.isAvailable else {
            unavailable = "The camera is unavailable. Check camera access in Settings or enter the barcode below."
            return
        }
        ready = true
    }
}

// The camera is started after UIKit presents it and stopped as soon as one code is accepted.
private struct BarcodeCamera: UIViewControllerRepresentable {
    let found: (SpoolScan) -> Void
    let unavailable: (String) -> Void

    func makeUIViewController(context: Context) -> CameraController {
        CameraController(found: found, unavailable: unavailable)
    }

    func updateUIViewController(_ controller: CameraController, context: Context) {}

    static func dismantleUIViewController(_ controller: CameraController, coordinator: ()) {
        controller.stop()
    }
}

private final class CameraController: UIViewController, DataScannerViewControllerDelegate {
    private let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.ean8, .ean13, .upce, .itf14, .code128, .code39, .code93])],
        qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
        isHighlightingEnabled: true
    )
    private let found: (SpoolScan) -> Void
    private let unavailable: (String) -> Void
    private var finished = false

    init(found: @escaping (SpoolScan) -> Void, unavailable: @escaping (String) -> Void) {
        self.found = found
        self.unavailable = unavailable
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(scanner)
        scanner.view.frame = view.bounds
        scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scanner.view)
        scanner.didMove(toParent: self)
        scanner.delegate = self
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !finished, !scanner.isScanning else { return }
        do { try scanner.startScanning() } catch { reportUnavailable() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        scanner.stopScanning()
    }

    func stop() {
        finished = true
        scanner.delegate = nil
        scanner.stopScanning()
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        accept(addedItems)
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        accept(updatedItems)
    }

    private func accept(_ items: [RecognizedItem]) {
        for item in items {
            guard !finished, case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
            let format: BarcodeFormat
            switch barcode.observation.symbology {
            case .ean8, .ean13, .itf14: format = .retail
            case .upce: format = .upce
            case .code128, .code39, .code93: format = .sku
            default: continue
            }
            if let scan = format.interpret(payload) {
                stop()
                found(scan)
                return
            }
        }
    }

    func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        reportUnavailable()
    }

    private func reportUnavailable() {
        guard !finished else { return }
        stop()
        unavailable("The camera stopped scanning. You can enter the barcode manually.")
    }
}

private struct BarcodeReview: View {
    @ObservedObject var store: InventoryStore
    let scan: SpoolScan
    let finish: () -> Void
    @State private var match: BarcodeCatalog.Match?
    @State private var lookingUp = false
    @State private var lookupFailure: String?
    @State private var retry = 0
    @State private var selectedID: String?
    @State private var quantity = 1
    @State private var weight = ""
    @State private var editorDraft: Filament?
    @State private var editingProduct: Filament?
    @State private var saved = false
    @State private var issue: String?

    private var remembered: Filament? { store.data.product(forBarcode: scan.code) }
    private var selected: Filament? {
        remembered ?? store.data.products.first { $0.id == selectedID }
    }

    var body: some View {
        Form {
            Section { LabeledContent("Barcode", value: scan.label) }
            if let product = selected {
                Section(remembered == nil ? "Selected filament" : "In your inventory") {
                    Text(product.name).font(.headline)
                    Text([product.brand, product.material, product.variant].filter { !$0.isEmpty }.joined(separator: " · "))
                    if let grams = product.barcodeCapacities?[scan.code] {
                        LabeledContent("Weight per roll", value: "\(grams) g")
                    } else {
                        LabeledContent("Weight per roll (g)") {
                            TextField("Grams", text: $weight)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                    Stepper("Number of rolls: \(quantity)", value: $quantity, in: 1...999)
                    Button(quantity == 1 ? "Add 1 roll" : "Add \(quantity) rolls") { receive(product) }
                        .disabled(saved)
                }
                if let remembered {
                    Button("Edit barcode match") { editingProduct = remembered }
                } else {
                    Button("Choose another filament") { selectedID = nil }
                }
            } else {
                if let match {
                    Section("Catalog match") {
                        Text(match.name).font(.headline)
                        LabeledContent("Brand", value: match.brand)
                        if let material = match.material { LabeledContent("Material", value: material) }
                        if let color = match.colorName { LabeledContent("Color", value: color) }
                        if let grams = match.weightGrams { LabeledContent("Weight per roll", value: "\(grams) g") }
                    }
                } else if lookingUp {
                    Section { ProgressView("Looking up barcode…") }
                } else if let lookupFailure {
                    Section {
                        Text(lookupFailure)
                        Button("Retry lookup") { retry += 1 }
                    }
                } else {
                    Section { Text("This barcode hasn’t been linked to a filament.") }
                }
                Section {
                    Button(match == nil ? "Create new filament" : "Review and add filament") {
                        editorDraft = draftForScan()
                    }
                    if !store.data.products.isEmpty {
                        NavigationLink("Link to existing filament") {
                            BarcodeProductPicker(store: store) { product in
                                weight = String(match?.weightGrams ?? product.capacity)
                                selectedID = product.id
                            }
                        }
                    }
                } footer: {
                    Text("Spoolroom remembers the barcode when you add your rolls.")
                }
            }
        }
        .task(id: retry) {
            guard remembered == nil, !scan.code.hasPrefix("sku:") else { return }
            lookingUp = true
            lookupFailure = nil
            defer { if !Task.isCancelled { lookingUp = false } }
            do {
                let result = try await BarcodeCatalog.lookup(scan.code)
                try Task.checkCancellation()
                match = result
            } catch {
                if !Task.isCancelled { lookupFailure = "Catalog lookup is unavailable. You can still link or create a filament." }
            }
        }
        .onChange(of: remembered?.id) { _, owner in
            selectedID = nil
            quantity = 1
            if owner == nil { retry += 1 }
        }
        .sheet(item: $editingProduct) { original in
            if let capacity = original.barcodeCapacities?[scan.code] {
                BarcodeMatchEditor(store: store, scan: scan,
                                   expected: BarcodeMatch(productID: original.id, capacity: capacity))
            }
        }
        .sheet(item: $editorDraft, onDismiss: { if saved { finish() } }) { draft in
            MobileFilamentEditor(product: nil, store: store, newDraft: draft, scannedBarcode: scan.code,
                                 onSaved: { saved = true })
        }
        .alert("Couldn’t add rolls", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: { Text(issue ?? "") }
    }

    private func draftForScan() -> Filament {
        var draft = Filament()
        if let match {
            draft.brand = match.brand
            draft.name = match.colorName ?? match.name
            draft.material = match.material ?? ""
            if let hex = match.colorHex { draft.hex = hex }
            if let diameter = match.diameterMM { draft.diameter = diameter }
            if let grams = match.weightGrams { draft.capacity = grams }
        }
        return draft
    }

    private func receive(_ product: Filament) {
        guard !saved else { return }
        do {
            guard let grams = product.barcodeCapacities?[scan.code] ?? Int(weight.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw InventoryError("Enter the full roll weight in grams.")
            }
            try store.restock(productID: product.id, count: quantity, capacity: grams, barcode: scan.code)
            saved = true
            finish()
        } catch { issue = error.localizedDescription }
    }
}

private struct BarcodeMatchEditor: View {
    @ObservedObject var store: InventoryStore
    let scan: SpoolScan
    let expected: BarcodeMatch
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String
    @State private var weight: String
    @State private var confirmForget = false
    @State private var issue: String?

    init(store: InventoryStore, scan: SpoolScan, expected: BarcodeMatch) {
        self.store = store
        self.scan = scan
        self.expected = expected
        _selectedID = State(initialValue: expected.productID)
        _weight = State(initialValue: String(expected.capacity))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Barcode", value: scan.label)
                    NavigationLink {
                        BarcodeProductPicker(store: store) { selectedID = $0.id }
                    } label: {
                        if let product = store.data.products.first(where: { $0.id == selectedID }) {
                            VStack(alignment: .leading) {
                                Text(product.name)
                                Text([product.brand, product.material, product.variant].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Choose filament")
                        }
                    }
                    LabeledContent("Weight per roll (g)") {
                        TextField("Grams", text: $weight)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text("This match applies to future scans of the barcode.")
                }
                Section {
                    Button("Forget barcode match", role: .destructive) { confirmForget = true }
                        .confirmationDialog("Forget this barcode match?", isPresented: $confirmForget, titleVisibility: .visible) {
                            Button("Forget match", role: .destructive) { apply(nil) }
                            Button("Cancel", role: .cancel) {}
                        }
                }
            }
            .navigationTitle("Edit barcode match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let grams = Int(weight.trimmingCharacters(in: .whitespacesAndNewlines)),
                              (1...100_000).contains(grams) else {
                            issue = "Enter a whole roll weight between 1 and 100,000 grams."
                            return
                        }
                        apply(BarcodeMatch(productID: selectedID, capacity: grams))
                    }
                }
            }
            .alert("Couldn’t update barcode match", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") {}
            } message: { Text(issue ?? "") }
        }
    }

    private func apply(_ replacement: BarcodeMatch?) {
        do {
            try store.updateBarcodeMatch(scan.code, expected: expected, replacement: replacement)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

private struct BarcodeProductPicker: View {
    @ObservedObject var store: InventoryStore
    let choose: (Filament) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            ForEach(store.data.products.filter { product in
                search.isEmpty || [product.name, product.brand, product.material, product.variant].joined(separator: " ").localizedCaseInsensitiveContains(search)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { product in
                Button {
                    choose(product)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text(product.name)
                        Text([product.brand, product.material, product.variant, "\(product.capacity) g"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Link filament")
        .searchable(text: $search, prompt: "Color, brand, material")
    }
}
