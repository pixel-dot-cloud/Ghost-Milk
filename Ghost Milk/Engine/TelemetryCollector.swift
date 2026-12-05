import Foundation
import Darwin

/// Samples the process's charged memory (jetsam metric) and paging activity.
/// The numbers here are the honest ones iOS charges the app for; mmapped
/// clean file pages deliberately stay out of this figure.
final class TelemetryCollector {
    static let shared = TelemetryCollector()

    struct Sample {
        var footprintMB: Double
        var residentMB: Double
        var pageFaults: Int64
        var pageInsMB: Double
    }

    func sample() -> Sample {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        var footprintMB = 0.0
        var residentMB = 0.0

        let result = withUnsafeMutablePointer(to: &vmInfo) { info in
            info.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            footprintMB = Double(vmInfo.phys_footprint) / (1024.0 * 1024.0)
            residentMB = Double(vmInfo.resident_size) / (1024.0 * 1024.0)
        }
        return Sample(
            footprintMB: footprintMB,
            residentMB: residentMB,
            pageFaults: 0,     // task_vm_info doesn't expose fault counters on this SDK
            pageInsMB: 0
        )
    }
}

/// Telemetry hub the UI subscribes to; the engine pushes updates from the
/// main queue (see GhostEngine.awaitMain).
final class TelemetryHub: ObservableObject {
    static let shared = TelemetryHub()

    @Published var snapshot = TelemetrySnapshot()
    @Published var recentFlow: [LayerFlowEvent] = []

    func update(_ apply: (inout TelemetrySnapshot) -> Void) {
        apply(&snapshot)
    }

    func pushFlow(_ event: LayerFlowEvent) {
        recentFlow.append(event)
        if recentFlow.count > 64 { recentFlow.removeFirst(recentFlow.count - 64) }
    }

    func reset() {
        snapshot = TelemetrySnapshot()
        recentFlow = []
    }
}
