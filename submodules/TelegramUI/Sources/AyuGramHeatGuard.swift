import Foundation
import UIKit
import Darwin
import SwiftSignalKit
import TelegramCore
import SGSimpleSettings

final class AyuGramHeatGuard {
    private struct ThreadSample {
        let name: String
        let usage: Double
    }

    var emergency: ((String) -> Void)?

    private var timer: SwiftSignalKit.Timer?
    private var lastCPUTime: Double = 0.0
    private var lastWallTime: Double = 0.0
    private var hotSamples = 0
    private var lastForegroundReport: Double = 0.0
    private var inForeground = true
    private var tripped = false
    private var observers: [NSObjectProtocol] = []

    init() {
        self.observers.append(NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.thermalChanged()
        }))
        self.lastCPUTime = AyuGramHeatGuard.processCPUTime()
        self.lastWallTime = CACurrentMediaTime()
        let timer = SwiftSignalKit.Timer(timeout: 20.0, repeat: true, completion: { [weak self] in
            self?.sample()
        }, queue: Queue.mainQueue())
        self.timer = timer
        timer.start()
    }

    deinit {
        self.timer?.invalidate()
        for observer in self.observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isTripped: Bool {
        return self.tripped
    }

    func update(inForeground: Bool) {
        if self.inForeground == inForeground {
            return
        }
        self.inForeground = inForeground
        self.hotSamples = 0
        if inForeground {
            self.tripped = false
        }
        self.lastCPUTime = AyuGramHeatGuard.processCPUTime()
        self.lastWallTime = CACurrentMediaTime()
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal:
            return "nominal"
        case .fair:
            return "fair"
        case .serious:
            return "serious"
        case .critical:
            return "critical"
        @unknown default:
            return "unknown"
        }
    }

    private func thermalChanged() {
        let state = ProcessInfo.processInfo.thermalState
        let summary = self.summary(cpu: nil)
        AyuGramSessionLog.log("heat: thermal \(AyuGramHeatGuard.thermalName(state)) in \(self.inForeground ? "screen" : "background"); \(summary)")
        if !self.inForeground && (state == .serious || state == .critical) {
            self.trip(reason: "thermal \(AyuGramHeatGuard.thermalName(state))")
        }
    }

    private func sample() {
        let now = CACurrentMediaTime()
        let cpuTime = AyuGramHeatGuard.processCPUTime()
        let wall = now - self.lastWallTime
        let used = cpuTime - self.lastCPUTime
        self.lastCPUTime = cpuTime
        self.lastWallTime = now
        guard wall > 5.0 else {
            return
        }
        let percent = used / wall * 100.0
        if self.inForeground {
            if percent >= 120.0 && now - self.lastForegroundReport > 120.0 {
                self.lastForegroundReport = now
                AyuGramSessionLog.log("heat: screen \(self.summary(cpu: percent))")
            }
            return
        }
        if percent >= 35.0 {
            self.hotSamples += 1
        } else {
            self.hotSamples = 0
        }
        if self.hotSamples == 1 || self.hotSamples == 3 {
            AyuGramSessionLog.log("heat: background \(self.summary(cpu: percent))")
        }
        if self.hotSamples >= 6 {
            self.trip(reason: "background CPU \(Int(percent))% for 2 min")
        }
    }

    private func trip(reason: String) {
        if self.tripped {
            return
        }
        if !AyuGramPower.heatGuard {
            AyuGramSessionLog.log("heat: \(reason), protection is off in AyuGram > Client > Power saving")
            self.hotSamples = 0
            return
        }
        self.tripped = true
        self.hotSamples = 0
        AyuGramSessionLog.log("heat: keep-alive paused until the app is opened, \(reason)")
        self.emergency?(reason)
    }

    private func summary(cpu: Double?) -> String {
        var parts: [String] = []
        if let cpu {
            parts.append("cpu \(Int(cpu))%")
        }
        parts.append("thermal \(AyuGramHeatGuard.thermalName(ProcessInfo.processInfo.thermalState))")
        let level = UIDevice.current.batteryLevel
        if level >= 0.0 {
            parts.append("battery \(Int((level * 100.0).rounded()))%")
        }
        if UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full {
            parts.append("charging")
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            parts.append("low power")
        }
        let threads = AyuGramHeatGuard.threadSamples()
        let busy = threads.filter { $0.usage >= 3.0 }.sorted(by: { $0.usage > $1.usage }).prefix(6)
        if !busy.isEmpty {
            parts.append("threads " + busy.map { "\($0.name) \(Int($0.usage))%" }.joined(separator: ", "))
        }
        parts.append("\(threads.count) threads")
        return parts.joined(separator: ", ")
    }

    private static func processCPUTime() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            return 0.0
        }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        return user + system
    }

    private static func threadSamples() -> [ThreadSample] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else {
            return []
        }
        defer {
            for index in 0 ..< Int(count) {
                mach_port_deallocate(mach_task_self_, list[index])
            }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var result: [ThreadSample] = []
        for index in 0 ..< Int(count) {
            let thread = list[index]
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info, { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount), { reboundPointer in
                    thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), reboundPointer, &infoCount)
                })
            })
            guard status == KERN_SUCCESS else {
                continue
            }
            var usage = 0.0
            if (info.flags & TH_FLAGS_IDLE) == 0 {
                usage = Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
            }
            var name = ""
            if let pthread = pthread_from_mach_thread_np(thread) {
                var buffer = [CChar](repeating: 0, count: 128)
                if pthread_getname_np(pthread, &buffer, 128) == 0 {
                    name = String(cString: buffer)
                }
            }
            if name.isEmpty {
                name = index == 0 ? "main" : "#\(index)"
            }
            result.append(ThreadSample(name: name, usage: usage))
        }
        return result
    }
}
