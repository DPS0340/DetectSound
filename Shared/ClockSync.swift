import Foundation

// Clock synchronization between the iPhone and the watch.
//
// Every offset in this file means: phone clock minus watch clock, in seconds.
// The design has three parts.
//
// 1. Coarse offset from a message exchange with four timestamps, as in NTP
//    (Cristian's algorithm). The sample with the smallest round trip is used,
//    as in the NTP clock filter. Bluetooth delay makes this good to tens of
//    milliseconds only. It tells each device where to search for the beacon.
// 2. Fine offset from a sound beacon. The phone plays a short chirp. Both
//    devices record it and find its arrival time in their own audio clock, as
//    in BeepBeep (Peng et al., SenSys 2007). The phone uses the recording of
//    its own chirp, not the time when it asked the speaker to play, so the
//    unknown output delay does not matter. The distance between the devices
//    is given, so one chirp is enough.
// 3. Drift. The two audio clocks run at slightly different rates (tens of
//    parts per million). A straight line is fitted to the recent beacon
//    offsets, and the line predicts the offset at the time of a sound event.

/// One result of the four-timestamp exchange.
struct CoarseSample {
    var offset: Double
    /// Round trip time without the processing time on the phone.
    var delay: Double
}

/// Keeps the recent exchanges and returns the one with the smallest delay.
struct CoarseClockFilter {
    var capacity = 8
    private(set) var samples: [CoarseSample] = []

    /// - Parameters:
    ///   - t1: Watch clock when the watch sent the request.
    ///   - t2: Phone clock when the phone received it.
    ///   - t3: Phone clock when the phone sent the reply.
    ///   - t4: Watch clock when the watch received the reply.
    @discardableResult
    mutating func add(t1: Double, t2: Double, t3: Double, t4: Double) -> CoarseSample {
        let sample = CoarseSample(offset: ((t2 - t1) + (t3 - t4)) / 2, delay: (t4 - t1) - (t3 - t2))
        samples.append(sample)
        if samples.count > capacity { samples.removeFirst() }
        return sample
    }

    var best: CoarseSample? {
        samples.min { $0.delay < $1.delay }
    }
}

/// Tracks the fine offset and the drift from beacon measurements.
struct FineClockTracker {
    struct Point {
        /// Watch clock at the measurement.
        var time: Double
        var offset: Double
    }

    var capacity = 240
    /// Seconds after which a measurement is too old to use.
    var maxAge = 600.0
    /// A new measurement this far from the prediction is an outlier (an echo
    /// or a false detection), in seconds. Used before the line is steady.
    var outlierLimit = 0.002
    /// The limit after the line is steady. The clocks change by a few
    /// microseconds per second, so a larger step is an echo.
    var steadyLimit = 0.0003
    /// Measurements and seconds after which the line is steady.
    var steadyCount = 10
    var steadySpan = 8.0
    /// Outliers in a row, over this many seconds, after which the old data
    /// is dropped. The clocks then changed.
    var resetAfterOutliers = 10
    var resetAfterSeconds = 20.0
    /// Seconds of measurements below which the drift does not come from
    /// them, and seconds from which it comes from them alone. A measurement
    /// is wrong by 0.1 ms or more, so two measurements a few seconds apart
    /// give a drift that is wrong by tens of parts per million. A wrong
    /// drift moves the prediction away from all later measurements.
    var slopeStart = 20.0
    var slopeSpan = 60.0
    /// The drift from an earlier time, in seconds per second. It is used
    /// while the measurements are too short. A reset keeps it, because the
    /// two clocks are the same clocks after a reset.
    var priorSlope: Double?
    /// The drift of two clocks changes little. The drift from the
    /// measurements stays this near to the earlier drift.
    var slopeWindow = 15e-6
    /// Measurements and seconds after which the drift is kept for later.
    var learnCount = 60
    var learnSpan = 120.0
    /// Rejected measurements in a row that agree with each other show that
    /// the line is wrong, not the measurements: their number, the largest
    /// distance between them in seconds, and the seconds that they cover.
    var clusterCount = 10
    var clusterWidth = 0.00015
    var clusterSpan = 5.0

    private(set) var points: [Point] = []
    private var outliers = 0
    /// The newest rejected measurements since the last accepted one.
    private var rejected: [Point] = []

    /// Offset from one beacon. Sound reaches the watch `distance / speed`
    /// seconds after it reaches the microphone of the phone.
    static func beaconOffset(phoneArrival: Double, watchArrival: Double, distance: Double, speed: Double) -> Double {
        phoneArrival + distance / speed - watchArrival
    }

    /// Returns `false` when the measurement is away from the line. Only a
    /// measurement far away from it is not used at all.
    @discardableResult
    mutating func add(time: Double, offset: Double) -> Bool {
        points.removeAll { time - $0.time > maxAge }
        // One measurement alone can be a false detection. When the second
        // disagrees with it, keep only the newer one.
        if points.count == 1, abs(points[0].offset - offset) > outlierLimit + 50e-6 * abs(time - points[0].time) {
            points = [Point(time: time, offset: offset)]
            return false
        }
        var isNear = true
        if points.count >= 2, let first = points.first, let last = points.last, let predicted = self.offset(at: time) {
            let error = abs(predicted - offset)
            let isSteady = points.count >= steadyCount && last.time - first.time >= steadySpan
            isNear = error <= (isSteady ? steadyLimit : outlierLimit)
            if !isNear {
                rejected.append(Point(time: time, offset: offset))
                if rejected.count > clusterCount { rejected.removeFirst() }
                // Measurements that agree with each other and not with the
                // line: the clocks made a step, or the line was wrong.
                if rejectedAgree() {
                    points = rejected
                    outliers = 0
                    rejected = []
                    return true
                }
            }
            // Only a measurement far from the line stays out of the line. A
            // measurement a little away from it is in: a line that takes
            // only the measurements near to itself can not correct itself.
            // The middle values in `line()` keep the echoes out.
            if error > outlierLimit {
                outliers += 1
                if outliers >= resetAfterOutliers, time - last.time >= resetAfterSeconds {
                    points = [Point(time: time, offset: offset)]
                    outliers = 0
                    rejected = []
                    return true
                }
                return false
            }
        }
        outliers = 0
        if isNear { rejected = [] }
        points.append(Point(time: time, offset: offset))
        if points.count > capacity { points.removeFirst() }
        if points.count >= learnCount, let first = points.first, time - first.time >= learnSpan, let line = line() {
            priorSlope = line.slope
        }
        return isNear
    }

    /// `true` when the newest rejected measurements lie on one line with the
    /// earlier drift. An echo or a false detection does not repeat at the
    /// same place for seconds.
    private func rejectedAgree() -> Bool {
        guard rejected.count >= clusterCount, let first = rejected.first, let last = rejected.last,
              last.time - first.time >= clusterSpan else { return false }
        let slope = priorSlope ?? 0
        let values = rejected.map { $0.offset - slope * ($0.time - first.time) }
        let middle = Self.middle(values)
        return values.allSatisfy { abs($0 - middle) <= clusterWidth }
    }

    mutating func reset() {
        points = []
        outliers = 0
        rejected = []
    }

    private static func middle(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let half = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
    }

    /// The value that most of the measurements are near to. The middle value
    /// moves a little to the side of the echoes, because all echoes are on
    /// one side. So this takes the mean of the values near the middle value
    /// only, two times. "Near" is two times the usual distance from it.
    private static func center(_ values: [Double]) -> Double {
        var center = middle(values)
        guard values.count >= 6 else { return center }
        for _ in 0..<2 {
            let spread = max(1.4826 * middle(values.map { abs($0 - center) }), 30e-6)
            let near = values.filter { abs($0 - center) <= 2 * spread }
            guard !near.isEmpty else { break }
            center = near.reduce(0, +) / Double(near.count)
        }
        return center
    }

    /// A line through the measurements: (offset at `origin`, slope). The
    /// line ignores the measurements that are far from the others, because
    /// an echo gives a time that is too late.
    private func line() -> (origin: Double, offset: Double, slope: Double)? {
        guard let first = points.first, let last = points.last else { return nil }
        let origin = (first.time + last.time) / 2
        // The drift from an earlier time, or none, is the start. The drift
        // from the measurements takes its place step by step while the
        // measurements cover more time.
        let prior = priorSlope ?? 0
        var slope = prior
        let span = last.time - first.time
        if points.count >= 8, span >= slopeStart {
            // The middle value of many slopes, each between one point of the
            // first half and one point of the second half. Then the middle
            // value of the distances to a line with that slope. One
            // measurement in three can be wrong without an effect on the result.
            let half = points.count / 2
            var slopes: [Double] = []
            for index in 0..<half {
                let a = points[index]
                let b = points[index + half]
                if b.time - a.time >= span / 3 { slopes.append((b.offset - a.offset) / (b.time - a.time)) }
            }
            if slopes.count >= 4 {
                var measured = Self.middle(slopes)
                if priorSlope != nil { measured = min(max(measured, prior - slopeWindow), prior + slopeWindow) }
                let weight = min(max((span - slopeStart) / (slopeSpan - slopeStart), 0), 1)
                slope = prior + weight * (measured - prior)
            }
        }
        let offset = Self.center(points.map { $0.offset - slope * ($0.time - origin) })
        return (origin, offset, slope)
    }

    /// Predicted offset at a watch clock time, or `nil` without usable data.
    /// Two measurements that agree are the least for a usable result.
    func offset(at time: Double) -> Double? {
        guard points.count >= 2, let last = points.last, time - last.time <= maxAge, let line = line() else { return nil }
        return line.offset + line.slope * (time - line.origin)
    }

    /// Drift between the clocks in parts per million.
    var driftPPM: Double? {
        line().map { $0.slope * 1_000_000 }
    }
}
