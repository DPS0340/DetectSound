import Foundation

/// The clock difference between the two devices from sounds that both
/// devices hear. No device plays a beacon.
///
/// One sound gives the difference with an error of a few milliseconds,
/// because the sound reaches the two devices at different times. The
/// middle of the newest values is good enough to find the next sound.
struct AmbientClock {
    /// Seconds that a value counts.
    static let keepTime = 60.0
    static let minPoints = 4
    /// Seconds. The values of one clock agree within this.
    static let agreement = 0.004

    private(set) var points: [(time: Double, offset: Double)] = []

    /// - Parameters:
    ///   - offset: Seconds. The iPhone clock minus the watch clock for one sound.
    ///   - time: Watch clock of the sound.
    mutating func add(offset: Double, at time: Double) {
        points.append((time, offset))
        points.removeAll { time - $0.time > Self.keepTime }
    }

    /// The clock difference, or `nil` when the newest sounds are too few or
    /// do not agree.
    func offset(at time: Double) -> Double? {
        let recent = points.filter { time - $0.time <= Self.keepTime }.map(\.offset).sorted()
        guard recent.count >= Self.minPoints else { return nil }
        let middle = recent[recent.count / 2]
        let near = recent.filter { abs($0 - middle) <= Self.agreement }.count
        guard near * 4 >= recent.count * 3 else { return nil }
        return middle
    }
}
