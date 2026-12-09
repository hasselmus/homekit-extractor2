import SwiftUI

struct ContentView: View {
    @StateObject private var exporter = HomeKitExporter()
    @StateObject private var cleaner = HomeKitCleaner()
    @State private var confirmCleanup = false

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

            Button(action: {
                exporter.startExport()
            }) {
                Text("Export HomeKit Data")
                    .font(.title2)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(exporter.isExporting ? Color.gray : Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .disabled(exporter.isExporting)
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
                        cleaner.load()
                    }
                    .disabled(cleaner.busy)
                    Button("Preview empty groups") {
                        confirmCleanup = false
                        cleaner.load(emptyGroupsOnly: true)
                    }
                    .disabled(cleaner.busy)
                }

                // Inline confirmation avoids modal/popover presentation on legacy
                // Mac Catalyst systems. The first click never changes HomeKit.
                if confirmCleanup && cleaner.ready && !cleaner.busy {
                    Text(cleaner.confirmationMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("Cancel") { confirmCleanup = false }
                        Button("Confirm cleanup") {
                            confirmCleanup = false
                            cleaner.apply()
                        }
                        .tint(.red)
                    }
                } else {
                    Button("Apply reviewed cleanup") { confirmCleanup = true }
                        .disabled(!cleaner.ready || cleaner.busy)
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
    }
}
