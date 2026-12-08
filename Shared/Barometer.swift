import CoreMotion
import Foundation

/// The air pressure from the barometer of the device.
///
/// The pressure falls by about 12 pascals for each meter of height. So the
/// difference between the pressure at the watch and the pressure at the
/// iPhone is a measure of the height of the watch above the iPhone.
///
/// Each sensor has its own constant error, and that error is far larger
/// than the pressure of one meter of height. So the difference shows a
/// height only after the two sensors were compared at the same height.
///
/// This is a test (launch argument `-barometer YES`). The first start asks
/// the user for the permission "Motion & Fitness".
final class Barometer {
    static let shared = Barometer()
    static let isOn = UserDefaults.standard.bool(forKey: "barometer")
    /// Near the ground at 15 degrees Celsius.
    static let pascalsPerMeter = 12.0

    struct Sample {
        /// Seconds on the clock of `SoundMonitor.now()`.
        var time: Double
        var pascals: Double
    }

    /// Receives lines for the diagnosis record.
    var onLog: ((String) -> Void)?

    private let altimeter = CMAltimeter()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var samples: [Sample] = []
    private var total = 0
    private var isStarted = false

    func start() {
        guard Self.isOn, !isStarted else { return }
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            onLog?("barometer: this device has none")
            return
        }
        isStarted = true
        onLog?("barometer: started, permission state \(CMAltimeter.authorizationStatus().rawValue)")
        altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] data, error in
            guard let self else { return }
            guard let data else {
                if let error { self.onLog?("barometer: no value: \(error.localizedDescription)") }
                return
            }
            // The time of the value counts from the start of the device,
            // as `systemUptime` does.
            // The watch gives the time in seconds from the year 2001, not
            // from the start of the device.
            let isFromStart = data.timestamp < 1e8
            let age = isFromStart ? ProcessInfo.processInfo.systemUptime - data.timestamp : Date().timeIntervalSinceReferenceDate - data.timestamp
            let time = SoundMonitor.now() - age
            self.lock.lock()
            self.samples.append(Sample(time: time, pascals: data.pressure.doubleValue * 1000))
            if self.samples.count > 120 { self.samples.removeFirst() }
            self.total += 1
            self.lock.unlock()
        }
    }

    /// The newest value and how many values came since the start.
    var latest: (sample: Sample, count: Int)? {
        lock.lock()
        defer { lock.unlock() }
        return samples.last.map { ($0, total) }
    }

    /// The mean of the values of the last `seconds`, and how many they are.
    func mean(seconds: Double, now: Double) -> (pascals: Double, count: Int)? {
        lock.lock()
        defer { lock.unlock() }
        let recent = samples.filter { now - $0.time <= seconds }
        guard !recent.isEmpty else { return nil }
        return (recent.reduce(0) { $0 + $1.pascals } / Double(recent.count), recent.count)
    }
}
