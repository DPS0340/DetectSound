import Foundation

/// One move of a device from a rest to the next rest, from its motion
/// sensors: how far it went to the north, to the east and up.
///
/// The user holds the watch at the iPhone and then moves it to its place.
/// The move is then the place of the watch as the iPhone sees it.
struct Stroke {
    /// Meters.
    var north: Double
    var east: Double
    var up: Double
    /// Seconds from the start of the move to its end.
    var duration: Double
    /// Seconds on the clock of the sensor at the start of the move.
    var start = 0.0
    /// The way of the move, from its start to its end.
    var path: [PathPoint] = []

    /// Meters along the ground.
    var length: Double {
        (north * north + east * east).squareRoot()
    }

    /// Meters from the start to the end, with the part up or down.
    var size: Double {
        (north * north + east * east + up * up).squareRoot()
    }

    /// Compass bearing of the move in degrees, 0 is north, clockwise.
    var bearing: Double {
        let degrees = atan2(east, north) * 180 / .pi
        return (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// The place of a device at one time of a move.
struct PathPoint {
    /// Seconds from the start of the move.
    var time: Double
    /// Meters from the place at the start of the move.
    var north: Double
    var east: Double
    var up = 0.0
}

/// What a device tells the tracker of the place of the watch: one move from
/// a rest to a rest, or a motion without a rest that it could not measure.
struct DeviceMove {
    /// Meters, against true north, or in the own frame of the device when
    /// `isOwnFrame` is set.
    var north: Double
    var east: Double
    /// Meters up. A move straight up or down changes the distance between
    /// the devices too.
    var up = 0.0
    /// Degrees. How wrong the direction can be. With `isOwnFrame` it is
    /// the error of `northHint`.
    var directionError: Double
    /// Seconds of a motion without a rest, or `nil` for a measured move.
    var lostSeconds: Double?
    /// The moves of a device have the numbers 1, 2, 3 and so on.
    var number = 0
    /// Seconds on the clock of the device at the start of the move. The
    /// motion sensors and the sound use the same clock.
    var start = 0.0
    /// The way of a measured move against true north. A distance between
    /// the devices in the middle of the move belongs to a point of it.
    var path: [PathPoint] = []
    /// `true` when the move is in the own frame of the device: the frame
    /// that turns only as the gyroscope says (`GyroFrame`). The watch uses
    /// it, because a magnet in a band makes its compass wrong.
    var isOwnFrame = false
    /// Degrees, clockwise. The turn of the own frame against true north as
    /// the compass shows it, or `nil` when the compass can not be trusted.
    var northHint: Double?
    /// The number of the own frame. A new number means that the frame
    /// started again and has another turn against true north.
    var frameID = 0
}

/// Finds the moves in the acceleration of a device and measures each one.
///
/// The acceleration is added up two times to get the distance. A small
/// error in the acceleration grows fast in that sum. The device is at rest
/// before and after a move, and that removes most of the error:
/// 1. The acceleration at rest must be zero. The value that the sensor shows
///    at rest is its error. The error at each time of the move is on a line
///    between the error before and the error after.
/// 2. The speed at the end must be zero. What remains is taken out as a
///    constant error of the acceleration.
struct StrokeTracker {
    struct Sample {
        var time: Double
        /// Acceleration without gravity in m/s².
        var north: Double
        var east: Double
        var up: Double
        /// Size of the rotation rate in rad/s.
        var turn = 0.0
    }

    /// m/s². At rest the acceleration stays this near to its own mean. The
    /// mean itself is not zero: it is the error of the sensor.
    static let restLimit = 0.35
    /// Seconds. The acceleration and the turn rate that count are the mean
    /// of this long. A hand that is held in the air trembles about ten
    /// times in a second, and one sample of that tremor can be larger than
    /// the limits. Over this time the tremor is nearly gone, and a real
    /// move is not: it lasts longer.
    static let smoothTime = 0.1
    /// Seconds. A move starts and ends softly, and the mean of `smoothTime`
    /// shows that late. So the last samples of the rest before a move and
    /// the first samples of the rest after it count as parts of the move,
    /// not as values of the error of the sensor.
    static let edgeTime = 0.12
    /// m/s². A larger mean is not the error of the sensor.
    static let errorLimit = 1.0
    /// rad/s. A device that turns faster is not at rest.
    static let restTurnLimit = 0.6
    /// m/s². An acceleration this far from the mean at rest starts a move.
    static let startLimit = 0.4
    /// Seconds of rest that end a move.
    static let restTime = 0.25
    /// Seconds of rest that are kept before a move.
    static let keepTime = 0.4
    /// Samples at rest that give the error of the sensor.
    static let minRestSamples = 4
    /// A longer move is not one move: the sum is then too far off.
    static let maxDuration = 4.0
    /// Meters. A shorter move is a small motion of the hand.
    static let minLength = 0.08

    /// The newest samples, `restTime` seconds of them.
    private var window: [Sample] = []
    private var quiet: [Sample] = []
    /// The samples after `quiet` that are not at rest and did not start a
    /// move yet. The mean of `smoothTime` shows the start of a move a
    /// little late, and these samples are the first part of that move.
    private var pending: [Sample] = []
    private var move: [Sample] = []
    private var isMoving = false
    /// Samples of rest at the start of `move`.
    private var restBefore = 0
    /// Samples of rest at the end of `move`.
    private var restAfter = 0
    /// Seconds of motion that had no rest in time, so it has no measure.
    private var lost = 0.0

    /// Sensor time at the start of the motion without a measure.
    private var lostStart = 0.0
    /// `true` while a motion without a measure goes on. A move that starts
    /// in the middle of a motion has a speed at its start that nothing
    /// knows, so its sum is wrong. Only a rest ends this state.
    private var isLost = false
    /// Sensor time from which the motion without a measure has no report yet.
    private var lostFrom = 0.0
    /// The newest samples at rest in a row, while `isLost`.
    private var still: [Sample] = []

    /// The motion without a measure since the last call, or `nil`.
    mutating func takeLost() -> (start: Double, seconds: Double)? {
        guard lost > 0 else { return nil }
        defer { lost = 0 }
        return (lostStart, lost)
    }

    /// Sensor time at the start of the move that did not end yet, or `nil`
    /// at rest.
    var movingSince: Double? {
        if isLost { return lostFrom }
        guard isMoving, !move.isEmpty else { return nil }
        return move[min(max(restBefore - 1, 0), move.count - 1)].time
    }

    /// Adds one sample. Returns a move when this sample ends one.
    ///
    /// - Parameters:
    ///   - time: Seconds on the clock of the sensor.
    ///   - north, east, up: Acceleration without gravity in m/s².
    ///   - turnRate: Size of the rotation rate in rad/s.
    mutating func add(time: Double, north: Double, east: Double, up: Double, turnRate: Double) -> Stroke? {
        let sample = Sample(time: time, north: north, east: east, up: up, turn: turnRate)
        // The mean of the samples before this one.
        let count = Double(max(window.count, 1))
        let mean = (window.reduce(0) { $0 + $1.north } / count, window.reduce(0) { $0 + $1.east } / count, window.reduce(0) { $0 + $1.up } / count)
        let hasMean = window.count >= Self.minRestSamples
        window.append(sample)
        window.removeAll { time - $0.time > Self.restTime }
        func size(_ a: Double, _ b: Double, _ c: Double) -> Double { (a * a + b * b + c * c).squareRoot() }
        // The newest samples without the tremor of the hand.
        let recent = window.filter { time - $0.time < Self.smoothTime }
        let parts = Double(max(recent.count, 1))
        let smooth = (recent.reduce(0) { $0 + $1.north } / parts, recent.reduce(0) { $0 + $1.east } / parts, recent.reduce(0) { $0 + $1.up } / parts)
        let smoothTurn = recent.reduce(0) { $0 + $1.turn } / parts
        let change = hasMean ? size(smooth.0 - mean.0, smooth.1 - mean.1, smooth.2 - mean.2) : size(north, east, up)
        let isStill = hasMean && smoothTurn < Self.restTurnLimit && change < Self.restLimit
            && size(mean.0, mean.1, mean.2) < Self.errorLimit

        if isLost {
            if isStill { still.append(sample) } else { still = [] }
            let hasRest = still.count >= Self.minRestSamples && time - still[0].time >= Self.restTime
            // The motion ended at the start of the rest. A long motion
            // gives a report from time to time, so the tracker of the place
            // knows that the device still moves.
            let end = hasRest ? still[0].time : time
            if hasRest || time - lostFrom >= Self.maxDuration {
                if lost == 0 { lostStart = lostFrom }
                lost += max(end - lostFrom, 0)
                lostFrom = time
            }
            if hasRest {
                isLost = false
                quiet = still
                pending = []
                still = []
            }
            return nil
        }

        guard isMoving else {
            if change >= Self.startLimit {
                isMoving = true
                // The newest part of the rest is the soft start of the move.
                let rest = quiet.filter { time - $0.time > Self.edgeTime }.count
                restBefore = rest >= Self.minRestSamples ? rest : quiet.count
                restAfter = 0
                move = quiet + pending + [sample]
                quiet = []
                pending = []
            } else if isStill {
                // A short tremor between two rests is a part of the rest.
                quiet += pending + [sample]
                pending = []
            } else {
                pending.append(sample)
            }
            quiet.removeAll { time - $0.time > Self.keepTime }
            pending.removeAll { time - $0.time > Self.keepTime }
            return nil
        }

        move.append(sample)
        restAfter = isStill ? restAfter + 1 : 0
        if let first = move.first, time - first.time > Self.maxDuration + 2 * Self.keepTime {
            if lost == 0 { lostStart = first.time }
            lost += time - first.time
            isMoving = false
            move = []
            // The device still moves. The next move starts after a rest.
            isLost = true
            lostFrom = time
            still = []
            return nil
        }
        guard restAfter >= Self.minRestSamples, time - move[move.count - restAfter].time >= Self.restTime else { return nil }

        // The first part of the rest is the soft end of the move.
        let restStart = move[move.count - restAfter].time
        let edge = move.suffix(restAfter).filter { $0.time - restStart < Self.edgeTime }.count
        let stroke = Self.measure(move, restBefore: restBefore, restAfter: restAfter - edge >= Self.minRestSamples ? restAfter - edge : restAfter)
        isMoving = false
        quiet = Array(move.suffix(restAfter))
        move = []
        guard let stroke, stroke.size >= Self.minLength else { return nil }
        return stroke
    }

    /// The distance of one move. `samples` has `restBefore` samples of rest
    /// at its start and `restAfter` samples of rest at its end.
    static func measure(_ samples: [Sample], restBefore: Int, restAfter: Int) -> Stroke? {
        guard samples.count - restBefore - restAfter >= 3, restAfter >= minRestSamples else { return nil }
        func mean(_ part: ArraySlice<Sample>) -> (Double, Double, Double) {
            let count = Double(part.count)
            return (part.reduce(0) { $0 + $1.north } / count, part.reduce(0) { $0 + $1.east } / count, part.reduce(0) { $0 + $1.up } / count)
        }
        let after = mean(samples.suffix(restAfter))
        // Without a rest before the move, the error after it stands for both.
        let before = restBefore >= minRestSamples ? mean(samples.prefix(restBefore)) : after

        // The move with one sample of rest at each side.
        let active = Array(samples[max(restBefore - 1, 0)..<(samples.count - restAfter + 1)])
        guard let first = active.first, let last = active.last, last.time > first.time else { return nil }
        let duration = last.time - first.time

        // Acceleration without the error of the sensor, for each axis.
        func corrected(_ sample: Sample) -> (Double, Double, Double) {
            let part = (sample.time - first.time) / duration
            return (sample.north - (before.0 + (after.0 - before.0) * part),
                    sample.east - (before.1 + (after.1 - before.1) * part),
                    sample.up - (before.2 + (after.2 - before.2) * part))
        }
        // First sum: the speed at each sample.
        var speeds: [(Double, Double, Double)] = [(0, 0, 0)]
        var previous = corrected(first)
        for index in 1..<active.count {
            let now = corrected(active[index])
            let step = active[index].time - active[index - 1].time
            let speed = speeds[index - 1]
            speeds.append((speed.0 + (previous.0 + now.0) / 2 * step,
                           speed.1 + (previous.1 + now.1) / 2 * step,
                           speed.2 + (previous.2 + now.2) / 2 * step))
            previous = now
        }
        // The speed at the end must be zero. Second sum: the distance.
        let end = speeds[speeds.count - 1]
        var place = (0.0, 0.0, 0.0)
        var before2 = (0.0, 0.0, 0.0)
        var path = [PathPoint(time: 0, north: 0, east: 0)]
        for index in 1..<active.count {
            let part = (active[index].time - first.time) / duration
            let speed = (speeds[index].0 - end.0 * part, speeds[index].1 - end.1 * part, speeds[index].2 - end.2 * part)
            let step = active[index].time - active[index - 1].time
            place = (place.0 + (before2.0 + speed.0) / 2 * step,
                     place.1 + (before2.1 + speed.1) / 2 * step,
                     place.2 + (before2.2 + speed.2) / 2 * step)
            before2 = speed
            path.append(PathPoint(time: active[index].time - first.time, north: place.0, east: place.1, up: place.2))
        }
        return Stroke(north: place.0, east: place.1, up: place.2, duration: duration, start: first.time, path: path)
    }
}

/// Directions on the ground that do not depend on the compass.
///
/// The motion sensors give each direction against north, and they use the
/// compass to hold north in place. A magnet near the device moves the
/// compass, and north then turns although the device does not. The
/// gyroscope does not see a magnet. This frame starts as the compass frame
/// and then turns only as the gyroscope says. It is good for the angle
/// between two directions that are a short time apart, for example a move
/// and the top edge of the device at the start of that move. It is not good
/// for a bearing against north, because the gyroscope drifts slowly.
struct GyroFrame {
    /// Radians. How far the compass frame turned away from this frame,
    /// counter-clockwise as seen from above.
    private(set) var turn = 0.0
    private var last: (time: Double, axes: [(north: Double, west: Double)], yawRate: Double)?

    /// Adds one sample of the motion sensors.
    ///
    /// - Parameters:
    ///   - time: Seconds on the clock of the sensor.
    ///   - axes: The three axes of the device as the compass frame shows
    ///     them: how far each one points to the north and to the west.
    ///   - yawRate: Rotation rate of the device around the vertical line in
    ///     rad/s, counter-clockwise as seen from above, from the gyroscope.
    mutating func add(time: Double, axes: [(north: Double, west: Double)], yawRate: Double) {
        defer { last = (time, axes, yawRate) }
        guard let last, time > last.time, time - last.time < 0.5 else { return }
        // The turn of the device around the vertical line as the compass
        // frame shows it.
        var seen = 0.0
        for (old, new) in zip(last.axes, axes) {
            seen += new.west * old.north - new.north * old.west
        }
        seen /= 2
        // The same turn from the gyroscope. The difference is a turn of the
        // compass frame itself.
        let real = (last.yawRate + yawRate) / 2 * (time - last.time)
        turn += real - seen
    }

    /// A direction on the ground from the compass frame, in this frame.
    func steady(north: Double, west: Double) -> (north: Double, west: Double) {
        (north * cos(turn) - west * sin(turn), north * sin(turn) + west * cos(turn))
    }
}
