import Darwin
import Foundation

@MainActor
final class DebugPerformance {
    private var sampler: Task<Void, Never>?

    func start() {
        guard sampler == nil else { return }
        sampler = Task { @MainActor in
            let clock = ProcessInfo.processInfo
            var start = clock.systemUptime
            var previousCPU = Self.cpuSeconds()
            var maxDelay = 0.0
            while !Task.isCancelled {
                // Measure late main-actor wakeups without hooking every display frame.
                let expected = clock.systemUptime + 0.1
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
                let now = clock.systemUptime
                maxDelay = max(maxDelay, now - expected)
                let elapsed = now - start
                guard elapsed >= 5 else { continue }

                let cpu = Self.cpuSeconds()
                if let cpu, let previousCPU, let memory = Self.footprintMB() {
                    // One fully occupied core counts as 100%.
                    WirelessDebug.record(.performance, values: [
                        "cpu_pct": Int(((cpu - previousCPU) * 100 / elapsed).rounded()),
                        "memory_mb": memory,
                        "main_delay_ms": Int((maxDelay * 1_000).rounded())
                    ])
                }
                previousCPU = cpu
                start = now
                maxDelay = 0
            }
        }
    }

    func stop() {
        sampler?.cancel()
        sampler = nil
    }

    deinit { sampler?.cancel() }

    private static func cpuSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func footprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint / 1_048_576)
    }
}
