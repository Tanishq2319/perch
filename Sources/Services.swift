import AppKit
import SwiftUI
import IOKit.ps

// MARK: - Focus timer

@MainActor
final class FocusTimer: ObservableObject {
    @Published private(set) var total = 0.0
    @Published private(set) var remaining = 0.0
    @Published private(set) var isRunning = false
    var onFinish: () -> Void = {}
    private var end = Date()
    private var ticker: Timer?

    var isActive: Bool { total > 0 }
    var progress: Double { total > 0 ? remaining / total : 0 }
    var label: String {
        let s = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    func start(minutes: Double) { total = minutes * 60; remaining = total; resume() }
    func resume() {
        end = Date().addingTimeInterval(remaining)
        isRunning = true
        ticker?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }
    func pause() { tick(); if isActive { isRunning = false; ticker?.invalidate() } }
    func cancel() { ticker?.invalidate(); isRunning = false; total = 0; remaining = 0 }
    func addMinute() { total += 60; remaining += 60; end = end.addingTimeInterval(60) }

    private func tick() {
        guard isRunning else { return }
        remaining = max(0, end.timeIntervalSinceNow)
        if remaining == 0 { cancel(); NSSound(named: "Glass")?.play(); onFinish() }
    }
}

// MARK: - Battery

@MainActor
final class Battery: ObservableObject {
    @Published private(set) var level = 100
    @Published private(set) var isPlugged = false
    @Published private(set) var isPresent = false
    var onPlugChange: () -> Void = {}

    func start() {
        refresh(notify: false)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            let me = Unmanaged<Battery>.fromOpaque(ctx!).takeUnretainedValue()
            MainActor.assumeIsolated { me.refresh(notify: true) }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    private func refresh(notify: Bool) {
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
        guard let first = list.first,
              let d = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any] else { return }
        isPresent = true
        level = d[kIOPSCurrentCapacityKey] as? Int ?? level
        let plugged = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        if plugged != isPlugged { isPlugged = plugged; if notify { onPlugChange() } }
    }

    var color: Color { isPlugged ? .green : level <= 20 ? .red : .white }
}

// MARK: - System stats

@MainActor
final class Stats: ObservableObject {
    @Published private(set) var cpu = 0.0
    @Published private(set) var memory = 0.0
    @Published private(set) var disk = 0.0
    @Published private(set) var memoryText = ""
    @Published private(set) var diskText = ""
    private var last: (busy: Double, total: Double)?

    func refresh() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        if ok == KERN_SUCCESS {
            let t = info.cpu_ticks
            let busy = Double(t.0) + Double(t.1) + Double(t.3), total = busy + Double(t.2)
            if let l = last, total > l.total { cpu = min(1, max(0, (busy - l.busy) / (total - l.total))) }
            last = (busy, total)
        }

        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let vmOK = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &vmCount)
            }
        }
        if vmOK == KERN_SUCCESS {
            let used = Double(vm.active_count + vm.wire_count + vm.compressor_page_count) * Double(getpagesize())
            let all = Double(ProcessInfo.processInfo.physicalMemory)
            memory = used / all
            memoryText = String(format: "%.0f of %.0f GB", used / 1_073_741_824, all / 1_073_741_824)
        }

        if let v = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = v.volumeAvailableCapacityForImportantUsage, let all = v.volumeTotalCapacity, all > 0 {
            disk = 1 - Double(free) / Double(all)
            diskText = "\(free / 1_000_000_000) GB free"
        }
    }
}
