import Foundation

/// Estimates the compass bearing of a sound source with one microphone.
///
/// One microphone cannot measure direction directly. But the body of the
/// wearer blocks part of the sound, so the level is highest when the wearer
/// faces the source. The estimator records the level for each compass heading
/// while the wearer turns, and reports the heading where the sound is loudest.
/// The wearer must turn by about half a circle before an estimate exists,
/// because a smaller turn does not change the level enough.
struct DirectionEstimator {
    struct Estimate {
        /// Compass bearing of the source in degrees, 0 is north, clockwise.
        var bearing: Double
        /// Difference between the loudest and the quietest heading, in decibels.
        var contrast: Double
        /// Level at the loudest heading, in decibels.
        var peakLevel: Double
    }

    static let binCount = 24
    static let binWidth = 360.0 / Double(binCount)

    /// Seconds after which a recorded heading is too old to use.
    var maxAge: TimeInterval = 15
    /// Smoothing factor for repeated samples at one heading.
    var alpha = 0.3
    /// Headings that must have data before an estimate exists (6 bins are 90 degrees).
    var minCoverage = 6
    /// Minimum contrast between headings, in decibels.
    var minContrast = 4.0

    private var levels = [Double](repeating: 0, count: binCount)
    private var times = [TimeInterval](repeating: -.infinity, count: binCount)

    mutating func add(heading: Double, level: Double, time: TimeInterval) {
        let wrapped = (heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let bin = Int(wrapped / Self.binWidth) % Self.binCount
        if time - times[bin] <= maxAge {
            levels[bin] += alpha * (level - levels[bin])
        } else {
            levels[bin] = level
        }
        times[bin] = time
    }

    mutating func reset() {
        times = [TimeInterval](repeating: -.infinity, count: Self.binCount)
    }

    /// Level for each heading bin, or `nil` where the data is missing or too old.
    func snapshot(now: TimeInterval) -> [Double?] {
        (0..<Self.binCount).map { now - times[$0] <= maxAge ? levels[$0] : nil }
    }

    func estimate(now: TimeInterval) -> Estimate? {
        let bins = snapshot(now: now)
        let fresh = bins.compactMap { $0 }
        guard fresh.count >= minCoverage, let low = fresh.min(), let high = fresh.max() else { return nil }
        let contrast = high - low
        guard contrast >= minContrast else { return nil }

        // Circular mean of the bin directions. Louder headings weigh more.
        var x = 0.0
        var y = 0.0
        for (index, level) in bins.enumerated() {
            guard let level else { continue }
            let weight = (level - low) * (level - low)
            let angle = (Double(index) + 0.5) * Self.binWidth * .pi / 180
            x += weight * cos(angle)
            y += weight * sin(angle)
        }
        guard x != 0 || y != 0 else { return nil }
        let bearing = (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return Estimate(bearing: bearing, contrast: contrast, peakLevel: high)
    }
}
