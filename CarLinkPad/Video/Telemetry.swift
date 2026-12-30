import Darwin
import Foundation

/// Counters written from the video queue and read by the HUD on the main thread.
final class Telemetry {
    struct Snapshot {
        var fps = 0.0, megabits = 0.0, frames = 0, dropped = 0, recoveries = 0, memoryMB = 0.0
        var touchLatency: TimeInterval?
    }
    private let lock = NSLock()
    private var frames = 0, dropped = 0, recoveries = 0, bytes = 0
    private var touchLatency: TimeInterval?
    private var last = (time: ProcessInfo.processInfo.systemUptime, frames: 0, bytes: 0)

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    func received(_ count: Int) { locked { bytes += count } }
    /// Counts frames handed to the hardware decoder. iOS 12 has no per-frame decode callback on the display layer.
    func frameEnqueued() { locked { frames += 1 } }
    func frameDropped(_ count: Int = 1) { locked { dropped += count } }
    func recovered() { locked { recoveries += 1 } }
    func measured(touchLatency value: TimeInterval) { locked { touchLatency = value } }

    func reset() {
        locked {
            frames = 0; dropped = 0; recoveries = 0; bytes = 0
            touchLatency = nil
            last = (ProcessInfo.processInfo.systemUptime, 0, 0)
        }
    }

    /// Rates cover the time since the previous call.
    func snapshot() -> Snapshot {
        return locked {
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(now - last.time, 0.001)
            let result = Snapshot(fps: Double(frames - last.frames) / elapsed,
                                  megabits: Double(bytes - last.bytes) * 8 / elapsed / 1_000_000,
                                  frames: frames, dropped: dropped, recoveries: recoveries,
                                  memoryMB: Telemetry.memoryFootprint(), touchLatency: touchLatency)
            last = (now, frames, bytes)
            return result
        }
    }

    /// The physical footprint is the figure iOS compares with the app's memory limit.
    private static func memoryFootprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
