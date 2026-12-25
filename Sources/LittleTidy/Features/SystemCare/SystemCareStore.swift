import AppKit
import Observation
import LittleTidyCore

@MainActor
@Observable
final class SystemCareStore {
    var measurements: [StorageMeasurement] = []
    var startup: [StartupEntry] = []
    var isScanning = false
    var message: String?
    var totalBytes: Int64 = 0
    var freeBytes: Int64 = 0
    var scannedAt: Date?
    @ObservationIgnored private let analyzer = SystemCareAnalyzer()
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    func scan() {
        if isScanning { scanTask?.cancel(); return }
        isScanning = true; message = nil
        scanTask = Task {
            defer { isScanning = false; scanTask = nil }
            do {
                let capacity = try URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
                totalBytes = Int64(capacity.volumeTotalCapacity ?? 0)
                freeBytes = Int64(capacity.volumeAvailableCapacity ?? 0)
                startup = await analyzer.startupEntries()
                // Publish individual measurements as they finish, so a protected
                // or slow location never makes a scan appear stuck.
                measurements = []
                let locations = await analyzer.userLocations + SystemCareAnalyzer.systemLocations
                for location in locations {
                    try Task.checkCancellation()
                    measurements += try await analyzer.storage(locations: [location])
                }
                scannedAt = Date()
            } catch is CancellationError { message = "Scan cancelled. Results shown are partial." }
            catch { message = error.localizedDescription }
        }
    }
    func exportReport() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "LittleTidy-diagnosis.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let report = Report(date: Date(), totalBytes: totalBytes, freeBytes: freeBytes, locations: measurements, startup: startup)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: url, options: .atomic)
            message = "Report saved to \(url.lastPathComponent)."
        } catch { message = error.localizedDescription }
    }
    private struct Report: Encodable {
        let date: Date; let totalBytes: Int64; let freeBytes: Int64
        let locations: [StorageMeasurement]; let startup: [StartupEntry]
    }
}
