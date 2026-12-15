import Foundation
import HomeKit

/// Applies an approved cleanup plan (~/Documents/homekit_cleanup_plan.json):
/// delete listed automations, enable listed automations, delete listed empty scenes.
/// Alternatively, preview and remove only empty service groups without a plan file.
/// Every item is matched by uniqueIdentifier AND name against the live home.
/// Nothing changes until apply() is called after the preview.
@MainActor
final class HomeKitCleaner: NSObject, ObservableObject, HMHomeManagerDelegate {
    @Published var preview = ""
    @Published var log = ""
    @Published var ready = false
    @Published var busy = false

    private var manager: HMHomeManager?
    private var home: HMHome?
    private var requestedHomeID: UUID?
    private var toDelete: [HMTrigger] = []
    private var toEnable: [HMTrigger] = []
    private var scenesToDelete: [HMActionSet] = []
    private var groupsToDelete: [Item] = []
    private var emptyGroupsOnly = false
    private var awaitingPreview = false

    private struct Item: Decodable { let id: String; let name: String }
    private struct Plan: Decodable {
        let homeUniqueIdentifier: String?
        let homeName: String?
        let deleteTriggers: [Item]
        let enableTriggers: [Item]
        let deleteEmptyScenes: [Item]
    }

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    var confirmationMessage: String {
        let homeName = home?.name ?? "unknown home"
        if emptyGroupsOnly {
            return "Remove \(groupsToDelete.count) reviewed empty groups from \(homeName)? Populated groups, accessories, scenes and automations will not be edited."
        }
        return "Apply the reviewed cleanup plan to \(homeName)?"
    }

    /// Discard eligibility and all retained targets whenever the UI changes
    /// homes, including a selection disappearing during discovery. An apply
    /// already in progress cannot be cancelled by changing the UI.
    func invalidateReview() {
        guard !busy || awaitingPreview else { return }
        awaitingPreview = false
        ready = false
        busy = false
        manager?.delegate = nil
        manager = nil
        home = nil
        requestedHomeID = nil
        toDelete = []
        toEnable = []
        scenesToDelete = []
        groupsToDelete = []
        preview = ""
        log = ""
    }

    func load(homeID: UUID, emptyGroupsOnly: Bool = false) {
        guard !busy else { return }
        invalidateReview()
        busy = true
        requestedHomeID = homeID
        self.emptyGroupsOnly = emptyGroupsOnly
        awaitingPreview = true
        preview = "Loading selected home..."
        manager = HMHomeManager()
        manager?.delegate = self
    }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in self.buildPreview(manager) }
    }

    private func buildPreview(_ manager: HMHomeManager) {
        guard self.manager === manager, awaitingPreview else { return }
        awaitingPreview = false
        defer { busy = false }
        guard let homeID = requestedHomeID,
              let home = HomeKitHomeLookup.home(in: manager, id: homeID) else {
            preview = "Selected home is unavailable. Select it again and retry."
            return
        }
        self.home = home
        if emptyGroupsOnly {
            let empty = home.serviceGroups.filter { $0.services.isEmpty }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            groupsToDelete = empty.map {
                Item(id: $0.uniqueIdentifier.uuidString, name: $0.name)
            }
            var previewLines: [String] = [
                "Home: \(home.name)",
                "Empty groups to remove: \(groupsToDelete.count)",
                "Only empty service groups will be removed."
            ]
            for item in groupsToDelete {
                previewLines.append("  - \(item.name) [\(item.id)]")
            }
            previewLines.append("Populated groups retained: \(home.serviceGroups.count - empty.count)")
            preview = previewLines.joined(separator: "\n")
            try? preview.write(to: docs.appendingPathComponent("homekit_cleanup_preview.txt"), atomically: true, encoding: .utf8)
            ready = !groupsToDelete.isEmpty
            return
        }
        let url = docs.appendingPathComponent("homekit_cleanup_plan.json")
        guard let data = try? Data(contentsOf: url),
              let plan = try? JSONDecoder().decode(Plan.self, from: data) else {
            preview = "Plan not found or unreadable at \(url.path)"; return
        }
        // New plans are scoped to the exported home's UUID. A legacy plan
        // without a home UUID must not be used in a multi-home account.
        if let planHomeID = plan.homeUniqueIdentifier {
            guard UUID(uuidString: planHomeID) == homeID else {
                preview = "Plan belongs to \(plan.homeName ?? "another home"), not the selected home \(home.name). Re-export and rebuild the plan."
                return
            }
        } else if manager.homes.count != 1 {
            preview = "This legacy plan has no home identifier. Export the selected home and rebuild the cleanup plan."
            return
        } else if let planHomeName = plan.homeName, planHomeName != home.name {
            preview = "Plan names a different home. Export the selected home and rebuild the cleanup plan."
            return
        }
        let triggers = Dictionary(uniqueKeysWithValues: home.triggers.map { ($0.uniqueIdentifier.uuidString, $0) })
        let sets = Dictionary(uniqueKeysWithValues: home.actionSets.map { ($0.uniqueIdentifier.uuidString, $0) })
        var lines: [String] = []
        var problems: [String] = []

        toDelete = plan.deleteTriggers.compactMap { item in
            guard let t = triggers[item.id] else { lines.append("  (already gone) \(item.name)"); return nil }
            guard t.name == item.name else { problems.append("name mismatch: \(item.name) vs \(t.name)"); return nil }
            return t
        }
        toEnable = plan.enableTriggers.compactMap { item in
            guard let t = triggers[item.id], t.name == item.name else { problems.append("missing/renamed: \(item.name)"); return nil }
            return t
        }
        // Scenes still referenced by any automation that survives are kept.
        let deleting = Set(toDelete.map { $0.uniqueIdentifier })
        let referenced = Set(home.triggers.filter { !deleting.contains($0.uniqueIdentifier) }
            .flatMap { $0.actionSets.map { $0.uniqueIdentifier } })
        scenesToDelete = plan.deleteEmptyScenes.compactMap { item in
            guard let s = sets[item.id] else { lines.append("  (already gone) scene \(item.name)"); return nil }
            guard s.name == item.name else { problems.append("scene name mismatch: \(item.name)"); return nil }
            guard s.actionSetType == HMActionSetTypeUserDefined, s.actions.isEmpty else {
                problems.append("scene not empty or built-in, skipped: \(item.name)"); return nil
            }
            guard !referenced.contains(s.uniqueIdentifier) else {
                problems.append("scene still used by a kept automation, skipped: \(item.name)"); return nil
            }
            return s
        }
        var previewLines: [String] = [
            "Home: \(home.name)",
            "Delete \(toDelete.count) automations:"
        ]
        previewLines.append(contentsOf: toDelete.map { "  - \($0.name)" })
        previewLines.append("Enable \(toEnable.count) automations:")
        previewLines.append(contentsOf: toEnable.map { "  + \($0.name)" })
        previewLines.append("Delete \(scenesToDelete.count) empty scenes:")
        previewLines.append(contentsOf: scenesToDelete.map { "  - \($0.name)" })
        previewLines.append(contentsOf: lines)
        if !problems.isEmpty {
            previewLines.append("PROBLEMS (these items are skipped):")
            previewLines.append(contentsOf: problems.map { "  ! \($0)" })
        }
        preview = previewLines.joined(separator: "\n")
        try? preview.write(to: docs.appendingPathComponent("homekit_cleanup_preview.txt"), atomically: true, encoding: .utf8)
        ready = !toDelete.isEmpty || !toEnable.isEmpty || !scenesToDelete.isEmpty
    }

    func apply(homeID: UUID) {
        guard ready, !busy else { return }
        // Verify the exact reviewed home again at confirmation. Never fall
        // back to the primary (or any other) home if it has disappeared.
        guard requestedHomeID == homeID,
              let manager = manager,
              let home = HomeKitHomeLookup.home(in: manager, id: homeID) else {
            invalidateReview()
            preview = "The reviewed home is no longer selected or available. Run a new preview."
            return
        }
        ready = false
        busy = true
        Task { @MainActor in
            var results: [[String: String]] = []
            @MainActor func record(_ action: String, _ name: String, _ error: Error?, skippedReason: String? = nil, id: String? = nil) {
                let outcome = skippedReason.map { "skipped: \($0)" } ?? error.map { "error: \($0.localizedDescription)" } ?? "ok"
                var entry = ["action": action, "name": name, "result": outcome,
                             "homeName": home.name, "homeUniqueIdentifier": homeID.uuidString]
                if let id { entry["id"] = id }
                results.append(entry)
                log = results.map { "\($0["action"]!) \($0["name"]!): \($0["result"]!)" }.joined(separator: "\n")
            }
            for t in toEnable {
                do { try await t.enable(true); record("enable", t.name, nil) } catch { record("enable", t.name, error) }
            }
            for t in toDelete {
                do { try await home.removeTrigger(t); record("delete", t.name, nil) } catch { record("delete", t.name, error) }
            }
            for s in scenesToDelete {
                do { try await home.removeActionSet(s); record("delete scene", s.name, nil) } catch { record("delete scene", s.name, error) }
            }
            for item in groupsToDelete {
                // Look up the approved UUID again in the same live home. Never delete
                // a group that was renamed or gained members after the preview.
                guard let liveHome = HomeKitHomeLookup.home(in: manager, id: homeID),
                      let group = liveHome.serviceGroups.first(where: { $0.uniqueIdentifier.uuidString == item.id }) else {
                    record("delete empty group", item.name, nil, skippedReason: "home or group no longer available", id: item.id)
                    continue
                }
                guard group.name == item.name, group.services.isEmpty else {
                    record("delete empty group", item.name, nil, skippedReason: "renamed or no longer empty", id: item.id)
                    continue
                }
                do {
                    try await liveHome.removeServiceGroup(group)
                    record("delete empty group", item.name, nil, id: item.id)
                } catch {
                    record("delete empty group", item.name, error, id: item.id)
                }
            }
            if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                try? data.write(to: docs.appendingPathComponent("homekit_cleanup_log.json"), options: .atomic)
            }
            busy = false
        }
    }
}
