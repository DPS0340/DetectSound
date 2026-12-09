import Foundation
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// A test of the cost of the app (launch argument `-costTest YES`): the
/// processor load, the battery use, and the time from a sound to its alert.
///
/// The documents of the app get the file `cost-test.csv`, and each line
/// also goes to the console with `[cost]` in front. There are three kinds
/// of lines.
///
/// `minute`: one line each minute. The time of the wall clock, the seconds
/// of processor time since the start of the app, the processor load of the
/// last minute as percent of one core, the battery level from 0 to 100, the
/// state of the battery, the heat state, the low power mode, the seconds of
/// sound that the microphone gave in the last minute, the memory in MB, and
/// the state of the app (`active`, `inactive` or `background`).
///
/// `alert`: one line for each alert. The time of the wall clock, the key of
/// the sound, and the milliseconds from the start of the sound to the alert.
/// The start of a sound is the first loud sample after three seconds
/// without a loud sound, so the test sound must come after a quiet time.
/// The time of that sample comes from the audio system. The number is
/// `none` when no sound started in the 15 seconds before the alert.
///
/// `shown`: the milliseconds from the start of the sound to the moment
/// when the alert view is a part of the screen. The display shows it one
/// or two frames later. The test does not measure these frames.
final class CostTest {
    static let isOn = UserDefaults.standard.bool(forKey: "costTest")
    static let shared = CostTest()

    /// Decibels above the quiet level that make a buffer loud.
    private static let loudStep = 15.0
    /// Seconds without a loud buffer before a new sound can start.
    private static let quietSeconds = 3.0
    /// An alert later than this after the start of a sound has no number.
    private static let longestWait = 15.0

    private let lock = NSLock()
    private var file: FileHandle?
    private var timer: DispatchSourceTimer?
    private var isStarted = false

    // The values of the sound. The lock guards them.
    private var floor = 0.0
    private var hasFloor = false
    private var lastLoud = -1e9
    private var soundStart: Double?
    private var soundSeconds = 0.0
    /// Seconds from the last sample of the first loud buffer to the call
    /// that gave the buffer to the app.
    private var delivery = 0.0

    // The values of the last minute line. Only the main thread uses them.
    private var lastProcessor = 0.0
    private var lastDate = Date()

    /// Call on the main thread. Later calls do nothing.
    func start() {
        guard Self.isOn, !isStarted else { return }
        isStarted = true
        #if os(watchOS)
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        #else
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
        if let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let url = folder.appendingPathComponent("cost-test.csv")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            file = try? FileHandle(forWritingTo: url)
        }
        lastProcessor = Self.processorSeconds()
        lastDate = Date()
        write("start,\(Self.stamp()),\(Self.device)")
        minute(isFirst: true)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.minute(isFirst: false) }
        timer.resume()
        self.timer = timer
    }

    /// Call from the audio thread with each buffer of the microphone.
    /// - Parameter hostSeconds: The time of the first sample, on the clock
    ///   of `SoundMonitor.now`.
    func heard(_ samples: UnsafeBufferPointer<Float>, hostSeconds: Double, rate: Double) {
        guard !samples.isEmpty, rate > 0 else { return }
        var sum = 0.0
        var peak: Float = 0
        for value in samples {
            sum += Double(value) * Double(value)
            peak = max(peak, abs(value))
        }
        let level = 10 * log10(sum / Double(samples.count) + 1e-12)
        let length = Double(samples.count) / rate
        lock.lock()
        defer { lock.unlock() }
        soundSeconds += length
        if !hasFloor {
            floor = level
            hasFloor = true
        }
        // The quiet level follows a quieter buffer at once and a louder
        // buffer slowly: 6 dB in about 10 seconds.
        floor = level < floor ? level : floor + min(level - floor, 0.6 * length)
        guard level > floor + Self.loudStep else { return }
        if hostSeconds - lastLoud > Self.quietSeconds {
            // The sound starts at the first sample that reaches a quarter
            // of the largest value of the buffer.
            let first = samples.firstIndex { abs($0) >= peak / 4 } ?? 0
            soundStart = hostSeconds + Double(first) / rate
            delivery = SoundMonitor.now() - (hostSeconds + length)
        }
        lastLoud = hostSeconds
    }

    /// Call on the main thread when the app made an alert.
    func alertRaised(key: String) {
        guard isStarted else { return }
        let (wait, delivery) = sinceStart()
        write("alert,\(Self.stamp()),\(key),\(wait),\(delivery)")
    }

    /// Call on the main thread when the alert view is a part of the screen.
    func alertShown() {
        guard isStarted else { return }
        write("shown,\(Self.stamp()),\(sinceStart().0)")
    }

    /// Milliseconds since the start of the last sound, and the delivery
    /// time of its first buffer.
    private func sinceStart() -> (String, String) {
        let now = SoundMonitor.now()
        lock.lock()
        let start = soundStart
        let delivery = self.delivery
        lock.unlock()
        guard let start, now - start <= Self.longestWait, now >= start else { return ("none", "none") }
        return (String(format: "%.0f", (now - start) * 1000), String(format: "%.0f", delivery * 1000))
    }

    private func minute(isFirst: Bool) {
        let now = Date()
        let processor = Self.processorSeconds()
        let passed = now.timeIntervalSince(lastDate)
        let load = isFirst || passed <= 0 ? 0 : (processor - lastProcessor) / passed * 100
        lastProcessor = processor
        lastDate = now
        lock.lock()
        let sound = soundSeconds
        soundSeconds = 0
        lock.unlock()
        let info = ProcessInfo.processInfo
        let heat = ["nominal", "fair", "serious", "critical"][min(max(info.thermalState.rawValue, 0), 3)]
        write(String(format: "minute,%@,%.2f,%.1f,%@,%@,%@,%d,%.1f,%.0f,%@",
                     Self.stamp(), processor, load, Self.battery.level, Self.battery.state, heat,
                     info.isLowPowerModeEnabled ? 1 : 0, sound, Self.memory(), Self.appState))
    }

    private func write(_ line: String) {
        print("[cost] \(line)")
        guard let file, let data = (line + "\n").data(using: .utf8) else { return }
        file.write(data)
        try? file.synchronize()
    }

    private static func stamp() -> String {
        String(format: "%.3f", Date().timeIntervalSince1970)
    }

    /// Seconds of processor time of this app, in the user and in the system.
    private static func processorSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return user + system
    }

    /// The memory of this app in MB, as the system counts it against the app.
    private static func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private static var battery: (level: String, state: String) {
        #if os(watchOS)
        let device = WKInterfaceDevice.current()
        let level = device.batteryLevel
        let state: String
        switch device.batteryState {
        case .unplugged: state = "unplugged"
        case .charging: state = "charging"
        case .full: state = "full"
        default: state = "unknown"
        }
        #else
        let device = UIDevice.current
        let level = device.batteryLevel
        let state: String
        switch device.batteryState {
        case .unplugged: state = "unplugged"
        case .charging: state = "charging"
        case .full: state = "full"
        default: state = "unknown"
        }
        #endif
        return (level < 0 ? "none" : String(format: "%.0f", level * 100), state)
    }

    private static var device: String {
        #if os(watchOS)
        return "watch"
        #else
        return "phone"
        #endif
    }

    private static var appState: String {
        #if os(watchOS)
        switch WKApplication.shared().applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        default: return "background"
        }
        #else
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        default: return "background"
        }
        #endif
    }
}
