import SwiftUI

struct SyncControls: View {
    @ObservedObject var sync: CloudSync
    @State private var resolution: Resolution?
    @State private var recoveryFiles: [URL] = []

    private enum Resolution: String, Identifiable {
        case device = "Use this device’s inventory"
        case cloud = "Use the iCloud inventory"
        var id: Self { self }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Sync with iCloud", isOn: Binding(
                get: { sync.enabled },
                set: { sync.setEnabled($0) }
            ))
            .disabled(!CloudSync.isConfigured)
            Text(sync.status).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if sync.enabled {
                if let lastSync = sync.lastSync {
                    Text("Last synced \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if sync.hasConflict {
                    Text(sync.conflictSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Menu("Resolve conflict…") {
                        Button(Resolution.device.rawValue) { resolution = .device }
                        Button(Resolution.cloud.rawValue) { resolution = .cloud }
                    }
                    .disabled(sync.isBusy)
                } else {
                    HStack {
                        Button { sync.syncNow() } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
                            .disabled(sync.isBusy)
                        if sync.isBusy { ProgressView().controlSize(.small) }
                    }
                }
            }
            if !recoveryFiles.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Backups from the latest conflict").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        ForEach(recoveryFiles, id: \.self) { url in
                            ShareLink(item: url) { Label(url.deletingPathExtension().lastPathComponent, systemImage: "square.and.arrow.up") }
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
        .task(id: sync.hasConflict) {
            let fm = FileManager.default
            let folders = (try? fm.contentsOfDirectory(at: sync.recoveryDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
            let latest = folders.max { a, b in
                let first = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                let second = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                return first < second
            }
            recoveryFiles = latest.map { folder in
                ["This device", "iCloud"].map { folder.appendingPathComponent($0 + ".json") }.filter { fm.fileExists(atPath: $0.path) }
            } ?? []
        }
        .buttonStyle(.bordered)
        .alert("Resolve the inventory conflict?", isPresented: Binding(
            get: { resolution != nil },
            set: { if !$0 { resolution = nil } }
        ), presenting: resolution) { choice in
            Button(choice.rawValue, role: .destructive) { sync.resolveConflict(keepLocal: choice == .device) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice == .device
                 ? "The complete inventory on this device will replace the iCloud copy and sync to your other devices."
                 : "The complete iCloud inventory will replace the copy on this device, including its unsynced changes.")
        }
    }
}
