import ERideCore
import ERideDomain
import Foundation

/// 全局行程时间线（按车筛选、删车保留快照）、单次明细加载、导出、旧版 JSON 导入与脱敏日志查看 ViewModel。
@MainActor
final class HistoryViewModel: ObservableObject {
    struct VehicleFilterOption: Identifiable, Hashable {
        let id: UUID?
        let name: String
    }

    @Published private(set) var allRecords: [RideSessionRecord] = []
    @Published private(set) var liveVehicleNamesByID: [UUID: String] = [:]
    @Published var selectedProfileFilterID: UUID? = nil
    @Published private(set) var lastLoadWarning: String?
    @Published private(set) var logEntries: [AppLogger.Entry] = []

    weak var container: AppContainer?

    var filteredRecords: [RideSessionRecord] {
        guard let filterID = selectedProfileFilterID else { return allRecords }
        return allRecords.filter { $0.vehicleProfileID == filterID }
    }

    /// 以车库中同 `vehicleProfileID` 的最新车名为唯一真源；车辆已删除或旧导入记录无 ID 时回退到 `vehicleNameSnapshot`。
    func displayVehicleName(for record: RideSessionRecord) -> String {
        if let pid = record.vehicleProfileID,
           let liveName = liveVehicleNamesByID[pid],
           !liveName.isEmpty {
            return liveName
        }
        return record.vehicleNameSnapshot
    }

    func syncVehicleNames(from profiles: [VehicleProfile]) {
        var next: [UUID: String] = [:]
        next.reserveCapacity(profiles.count)
        for profile in profiles {
            let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                next[profile.id] = trimmed
            }
        }
        if liveVehicleNamesByID != next {
            liveVehicleNamesByID = next
        }
    }

    var availableVehicleFilters: [VehicleFilterOption] {
        var seen: [UUID: String] = [:]
        var orderedIDs: [UUID] = []
        for rec in allRecords {
            guard let pid = rec.vehicleProfileID else { continue }
            if seen[pid] == nil {
                seen[pid] = displayVehicleName(for: rec)
                orderedIDs.append(pid)
            }
        }
        var options = [VehicleFilterOption(id: nil, name: "全部车辆")]
        for pid in orderedIDs {
            options.append(VehicleFilterOption(id: pid, name: seen[pid] ?? "历史车辆"))
        }
        return options
    }

    func syncRecords(_ records: [RideSessionRecord], warning: String?) {
        allRecords = records
        lastLoadWarning = warning
        if let selected = selectedProfileFilterID,
           !records.contains(where: { $0.vehicleProfileID == selected }) {
            selectedProfileFilterID = nil
        }
    }

    func refreshLogs() {
        logEntries = AppLogger.shared.recentEntries
    }

    func currentLiveTripPreview() -> (record: RideSessionRecord, detail: RideDetailLog)? {
        container?.currentLiveTripPreview()
    }

    func loadDetail(for rideID: UUID) -> RideDetailLog? {
        container?.loadRideDetail(for: rideID)
    }

    func deleteRecord(id: UUID) {
        container?.deleteRideRecord(id: id)
    }

    func deleteFiltered(at offsets: IndexSet) {
        let current = filteredRecords
        for idx in offsets where current.indices.contains(idx) {
            container?.deleteRideRecord(id: current[idx].id)
        }
    }

    func exportCSV() -> String {
        container?.exportHistoryCSV(records: filteredRecords) ?? ""
    }

    @discardableResult
    func importLegacyJSON(data: Data, assignProfileID: UUID?) throws -> Int {
        guard let container else { return 0 }
        return try container.importLegacyHistoryJSON(data: data, assignProfileID: assignProfileID)
    }

    func hasLegacyDocumentsFile() -> Bool {
        container?.legacyHistoryFileURL() != nil
    }

    @discardableResult
    func importLegacyDocumentsFile(assignProfileID: UUID?) throws -> Int {
        guard let container else { return 0 }
        return try container.importLegacyHistoryFromDocuments(assignProfileID: assignProfileID)
    }

    func exportLogsText() -> String {
        AppLogger.shared.exportText()
    }

    func clearLogs() {
        AppLogger.shared.clear()
        refreshLogs()
    }
}
