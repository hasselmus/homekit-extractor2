import SwiftUI
import HomeKit

@MainActor
final class HomeKitHomeSelection: NSObject, ObservableObject, HMHomeManagerDelegate {
    struct Choice: Identifiable {
        let id: UUID
        let title: String
    }

    @Published private(set) var choices: [Choice] = []
    @Published private(set) var selectedHomeID: UUID?
    @Published private(set) var loading = true
    private var manager: HMHomeManager?

    func load() {
        guard manager == nil else { return }
        loading = true
        manager = HMHomeManager()
        manager?.delegate = self
    }

    func retry() {
        manager?.delegate = nil
        manager = nil
        load()
    }

    func select(_ id: UUID) {
        guard choices.contains(where: { $0.id == id }) else { return }
        selectedHomeID = id
    }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in
            guard self.manager === manager else { return }
            let initialLoad = self.loading
            let available = manager.homes.compactMap { home -> (UUID, String)? in
                guard let id = HomeKitHomeLookup.id(of: home) else { return nil }
                return (id, home.name)
            }
            self.choices = available.map { item in
                let duplicateName = available.filter { $0.1 == item.1 }.count > 1
                let title = duplicateName ? "\(item.1) [\(item.0.uuidString.suffix(8))]" : item.1
                return Choice(id: item.0, title: title)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

            if let selected = self.selectedHomeID {
                if !self.choices.contains(where: { $0.id == selected }) {
                    // A vanished home must never cause a switch to another home.
                    self.selectedHomeID = nil
                }
            } else if initialLoad, manager.homes.count == 1, self.choices.count == 1 {
                self.selectedHomeID = self.choices.first?.id
            }
            self.loading = false
        }
    }
}

@MainActor
struct ContentView: View {
    @StateObject private var exporter = HomeKitExporter()
    @StateObject private var cleaner = HomeKitCleaner()
    @StateObject private var homes = HomeKitHomeSelection()
    @State private var confirmCleanup = false

    private var operationBusy: Bool { exporter.isExporting || cleaner.busy }
    private var canStart: Bool { homes.selectedHomeID != nil && !operationBusy }

    var body: some View {
        VStack(spacing: 20) {
            Text("HomeKit Dumper")
                .font(.largeTitle)
                .fontWeight(.bold)
                .padding(.top, 40)

            Text("Export all HomeKit automations, scenes, accessories, and rooms to JSON")
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            VStack(spacing: 8) {
                Text("Home")
                    .font(.headline)
                if homes.loading {
                    ProgressView("Loading homes…")
                } else if homes.choices.isEmpty {
                    Text("No accessible HomeKit homes found.")
                        .foregroundColor(.secondary)
                    Button("Retry") { homes.retry() }
                } else {
                    // Inline buttons avoid popover presentation on legacy Catalyst Macs.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(homes.choices) { choice in
                                Button {
                                    homes.select(choice.id)
                                } label: {
                                    Label(choice.title,
                                          systemImage: homes.selectedHomeID == choice.id
                                            ? "checkmark.circle.fill" : "circle")
                                }
                                .buttonStyle(.bordered)
                                .disabled(operationBusy)
                            }
                        }
                    }
                    .frame(height: 44)
                    if homes.selectedHomeID == nil {
                        Text("Select the home to export or clean up.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 40)
            .disabled(operationBusy)

            Button(action: {
                guard let id = homes.selectedHomeID else { return }
                confirmCleanup = false
                cleaner.invalidateReview()
                exporter.startExport(homeID: id)
            }) {
                Text("Export HomeKit Data")
                    .font(.title2)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(canStart ? Color.blue : Color.gray)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .disabled(!canStart)
            .padding(.horizontal, 40)

            if exporter.isExporting {
                ProgressView("Working...")
                    .padding()
            }

            Text(exporter.statusMessage)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if let filePath = exporter.outputFilePath {
                VStack(spacing: 4) {
                    Text("File saved to:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(filePath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.blue)
                        .textSelection(.enabled)
                }
                .padding()
                .background(Color(.systemGray6))
                .cornerRadius(8)
                .padding(.horizontal)
            }

            Divider().padding(.vertical, 8)

            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button("Preview cleanup plan") {
                        confirmCleanup = false
                        guard let id = homes.selectedHomeID else { return }
                        cleaner.load(homeID: id)
                    }
                    .disabled(!canStart)
                    Button("Preview empty groups") {
                        confirmCleanup = false
                        guard let id = homes.selectedHomeID else { return }
                        cleaner.load(homeID: id, emptyGroupsOnly: true)
                    }
                    .disabled(!canStart)
                }

                // Inline confirmation avoids modal/popover presentation on legacy
                // Mac Catalyst systems. The first click never changes HomeKit.
                if confirmCleanup && cleaner.ready && canStart {
                    Text(cleaner.confirmationMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("Cancel") { confirmCleanup = false }
                        Button("Confirm cleanup") {
                            confirmCleanup = false
                            guard let id = homes.selectedHomeID else { return }
                            cleaner.apply(homeID: id)
                        }
                        .tint(.red)
                    }
                } else {
                    Button("Apply reviewed cleanup") { confirmCleanup = true }
                        .disabled(!cleaner.ready || !canStart)
                        .tint(.red)
                }
            }
            .buttonStyle(.borderedProminent)

            ScrollView {
                Text(cleaner.log.isEmpty ? cleaner.preview : cleaner.log)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 360)
            .padding(.horizontal)

            Spacer()
        }
        .padding()
        .onAppear { homes.load() }
        .onChange(of: homes.selectedHomeID) { _ in
            confirmCleanup = false
            cleaner.invalidateReview()
            exporter.resetStatus()
        }
    }
}
