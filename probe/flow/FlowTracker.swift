import Foundation

/// Follows the place of the watch as the iPhone sees it, without a need
/// for rests (a prototype, see `PairTracker` for the tracker of the app).
///
/// `PairTracker` takes each move as one piece from a rest to a rest. This
/// tracker takes each sample of the acceleration as it comes:
/// 1. Each guess of the place moves with the acceleration of the watch,
///    turned by the turn of the frame that the guess holds.
/// 2. A distance from a beacon keeps the guesses at that distance.
/// 3. A speed from the two chirps of a beacon (`ChirpPair`) keeps the
///    guesses that move toward the iPhone or away from it at that speed.
/// 4. A height from the barometers keeps the guesses at that height.
/// 5. When the watch stays in its place, its speed is zero. The speed that
///    a guess has left then is an error of the acceleration, and the guess
///    takes back the way that this error made.
///
/// The values do not come in the order of their times (a beacon comes
/// about 1.5 seconds late). So the tracker works `lag` seconds behind the
/// newest sample, and `place` is the place at `time`.
///
/// The error of the acceleration during a motion is about 0.03 to 0.05
/// m/s2 (measured on a watch). The way from it grows with the square of
/// the time. So a motion of some seconds without a rest makes the place
/// less sure, and the spread of the guesses shows that.
struct FlowTracker {
    struct Place {
        /// Compass bearing from the iPhone to the watch in degrees.
        var bearing: Double
        /// Meters, in a straight line.
        var distance: Double
        /// Meters. How far the watch is above the iPhone.
        var height: Double
        /// Degrees. How far the guesses lie apart.
        var spread: Double
    }

    /// East, north and up.
    typealias Vector = (east: Double, north: Double, up: Double)

    static var count = 1500
    /// Seconds. How far the tracker works behind the newest sample.
    static let lag = 2.0
    /// Meters. Error of the distance that all chirps of a beacon share,
    /// and the error of one chirp alone.
    static let distanceError = 0.05
    static let chirpError = 0.03
    /// Seconds. How far the clock of the motion sensors can be from the
    /// clock of the sound. In a fast motion this makes a chirp less exact.
    static let clockError = 0.01
    /// m/s2. Error of the acceleration that stays the same during one
    /// motion, level and up.
    static let levelBias = 0.035
    static let upBias = 0.02
    /// m/s2 for the square root of a second. That error changes slowly
    /// during a motion.
    static let biasWalk = 0.01
    /// m/s2. Noise of one sample of the acceleration.
    static let sampleNoise = 0.025
    /// Part of the size of the acceleration that can be wrong in one motion.
    static let scaleError = 0.05
    /// Degrees. Error of the direction of one motion in the own frame.
    static let directionError = 5.0
    /// Degrees in a second. The gyroscope drifts.
    static let frameDrift = 0.05
    /// Part of the way that a rest takes back which stays as an error.
    static let restError = 0.3
    /// Meters. Before a measure tells more, the watch is this far above
    /// or below the iPhone.
    static let heightSpread = 0.25
    /// A value fits each guess at least this well, so one wrong value (an
    /// echo) does not remove the right guesses.
    static let floor = 0.02
    /// Meters in a second. A speed from the chirps above this value means
    /// that the watch moves, also when its sensors show no motion.
    static let movingSpeed = 0.04
    /// Seconds. The motion of the watch without its slow part: the filter
    /// forgets the speed and the way with this time.
    static let swayTime = 0.4
    /// Meters. A watch that sways less than this stays in its place (the
    /// hand types, or the arm shakes).
    static let swayLimit = 0.025
    /// Seconds. The watch stays in its place at a time when it is quiet
    /// from `swayBehind` before that time to `swayAhead` after it.
    static let swayAhead = 0.8
    static let swayBehind = 0.3
    /// Meters in a second. Error of the speed of the watch at the start of
    /// a motion.
    static let startSpeedError = 0.02
    /// Seconds. The mean of the acceleration in a place is the error of
    /// the sensor there. The tracker learns it with this time.
    static let meanTime = 2.0
    /// A distance that fits the guesses less than this is a miss. After
    /// `misses` of them the watch is at a new distance.
    static let minFit = 0.03
    static let misses = 3
    /// Meters. A way that no sensor showed is seldom much longer than this.
    static let unseenWay = 0.3
    /// Meters. A change of the distance above this value, while the sensors
    /// show no motion, is a way that no sensor showed.
    static let creepLimit = 0.06

    private struct Sample {
        var time: Double
        var watch: Vector
        var isWatchStill: Bool
        var phone: Vector
        var isPhoneStill: Bool
        var sway: Double
        /// The sum of the acceleration up to this sample: the speed in the
        /// own frame, with an error that grows slowly.
        var speed: Vector
    }
    /// A beacon that waits for the times of its chirps. Each chirp has two
    /// times: out to the watch and back to the iPhone.
    private struct Pending {
        var chirps: [PairTracker.Chirp]
        var isClean: Bool
        /// The times in their order. Slot `2 * n` is the way out of chirp
        /// `n`, and slot `2 * n + 1` is its way back.
        var taps: [(time: Double, slot: Int)]
        var done = 0
        /// For each slot, and for each guess: the distance and the speed at
        /// which the distance grows.
        var ranges: [[Double]]
        var speeds: [[Double]]
        /// m/s2 for each slot, the mean of the guesses.
        var accelerations: [Double]
        var wasMoving = false
        /// m/s. The speed from the small motion of a watch that stays in
        /// its place, the mean of all times and guesses.
        var placeSpeed = 0.0

        init(chirps: [PairTracker.Chirp], isClean: Bool) {
            self.chirps = chirps
            self.isClean = isClean
            taps = chirps.enumerated().flatMap { [($1.out, $0 * 2), ($1.back, $0 * 2 + 1)] }.sorted { $0.0 < $1.0 }
            ranges = [[Double]](repeating: [], count: chirps.count * 2)
            speeds = ranges
            accelerations = [Double](repeating: 0, count: chirps.count * 2)
        }
    }

    private var east: [Double] = [], north: [Double] = [], up: [Double] = []
    private var speedEast: [Double] = [], speedNorth: [Double] = [], speedUp: [Double] = []
    /// Radians. How far the own frame of the watch is turned against north.
    private var frame: [Double] = []
    /// The errors of the motion that runs now, for each guess.
    private var biasEast: [Double] = [], biasNorth: [Double] = [], biasUp: [Double] = []
    private var scale: [Double] = [], twist: [Double] = []
    /// A slow motion that only the chirps show, for each guess.
    private var slowEast: [Double] = [], slowNorth: [Double] = [], slowUp: [Double] = []
    private var isSlow = false
    private var weight: [Double] = []
    private var givenFrame: (turn: Double, error: Double)?

    private var queue: [Sample] = []
    private var pending: [Pending] = []
    private var heights: [(time: Double, meters: Double, error: Double)] = []
    /// The last speeds from the chirps while the watch stayed in its place.
    private var restSpeeds: [Double] = []
    private var recentSway: [(time: Double, isQuiet: Bool, speed: Vector)] = []
    private var swaySpeed: Vector = (0, 0, 0), swayPlace: Vector = (0, 0, 0)
    private var sumSpeed: Vector = (0, 0, 0)
    /// The speed of the watch in its own frame while it stays in its place
    /// (the hand types or shakes a little).
    private var placeSpeed: Vector = (0, 0, 0)
    private var mean: Vector = (0, 0, 0)
    private var newest: Double?

    private var lastTime: Double?
    private var lastStep: Double?
    private var lastWatch: Vector?
    private var motionStart: Double?
    private var phoneSpeed: Vector = (0, 0, 0)
    private var phoneStart: Double?
    private var missCount = 0
    /// Meters. The distance when the watch came to the place where it stays.
    private var placeRange: Double?
    private var random: UInt64
    private(set) var notes: [String] = []

    init(seed: UInt64 = 1) { random = seed &* 6364136223846793005 &+ 1442695040888963407 | 1 }

    /// Seconds. The time of `place`.
    var time: Double? { lastTime }
    /// `true` while the watch moves, as the tracker sees it.
    var isMoving: Bool { motionStart != nil || isSlow }

    // MARK: - Values in

    /// The turn of the own frame of the watch against true north in
    /// degrees, from a source that does not use the compass of the watch.
    mutating func addFrameHint(turn: Double, error: Double) {
        givenFrame = (turn, error)
        guard !frame.isEmpty else { return }
        for index in frame.indices { frame[index] = (turn + normal() * error) * .pi / 180 }
    }

    /// One sample of the motion sensors of both devices, in the order of time.
    ///
    /// - Parameters:
    ///   - watch: m/s2 in the own frame of the watch (level, turned about
    ///     the vertical by an unknown angle).
    ///   - phone: m/s2 against true north.
    mutating func addMotion(time: Double, watch: Vector, isWatchStill: Bool, phone: Vector, isPhoneStill: Bool) {
        let step = newest.map { min(max(time - $0, 0), 0.1) } ?? 0
        newest = time
        // The motion without its slow part and without the error of the sensor.
        let keep = max(1 - step / Self.swayTime, 0)
        swaySpeed = (swaySpeed.east * keep + (watch.east - mean.east) * step, swaySpeed.north * keep + (watch.north - mean.north) * step,
                     swaySpeed.up * keep + (watch.up - mean.up) * step)
        swayPlace = (swayPlace.east * keep + swaySpeed.east * step, swayPlace.north * keep + swaySpeed.north * step,
                     swayPlace.up * keep + swaySpeed.up * step)
        let sway = (swayPlace.east * swayPlace.east + swayPlace.north * swayPlace.north + swayPlace.up * swayPlace.up).squareRoot()
        sumSpeed = (sumSpeed.east + (watch.east - mean.east) * step, sumSpeed.north + (watch.north - mean.north) * step,
                    sumSpeed.up + (watch.up - mean.up) * step)
        queue.append(Sample(time: time, watch: watch, isWatchStill: isWatchStill, phone: phone, isPhoneStill: isPhoneStill, sway: sway,
                            speed: sumSpeed))
        process(until: time - Self.lag)
    }

    /// The chirps of one beacon exchange.
    ///
    /// - Parameter isClean: `true` when the beacon passed the checks for
    ///   devices at rest (no echo). Only such a beacon counts at rest.
    mutating func addBeacon(_ chirps: [PairTracker.Chirp], isClean: Bool) {
        guard !chirps.isEmpty else { return }
        if let lastTime, chirps.contains(where: { $0.out <= lastTime }) {
            notes.append("a beacon came too late and is not used")
            return
        }
        pending.append(Pending(chirps: chirps, isClean: isClean))
    }

    /// The height of the watch above the iPhone.
    mutating func addHeight(time: Double, meters: Double, error: Double) {
        heights.append((time, meters, error))
        heights.sort { $0.time < $1.time }
    }

    /// Uses all samples that wait. For the tests.
    mutating func finish() { process(until: .infinity) }

    private mutating func process(until limit: Double) {
        var used = 0
        for sample in queue {
            guard sample.time <= limit else { break }
            while let first = heights.first, first.time <= sample.time {
                heights.removeFirst()
                useHeight(first.meters, error: first.error)
            }
            // The sway near this sample, before it and after it. In the
            // same window the mean speed of a watch that stays in its place
            // is zero. So the sum of the acceleration without its mean in
            // the window is the speed at this sample.
            // A sample is quiet when the sensors of the watch show a rest or
            // the sway is small.
            var isQuiet = true
            let first = sample.time - Self.swayBehind, length = Self.swayBehind + Self.swayAhead
            var total = 0.0, middle: Vector = (0, 0, 0)
            func add(_ time: Double, _ speed: Vector) {
                let part = sin(.pi * (time - first) / length)
                let share = part * part
                total += share
                middle = (middle.east + speed.east * share, middle.north + speed.north * share, middle.up + speed.up * share)
            }
            for other in recentSway where other.time >= first {
                if !other.isQuiet { isQuiet = false }
                add(other.time, other.speed)
            }
            for other in queue[used...] {
                guard other.time <= sample.time + Self.swayAhead else { break }
                if !other.isWatchStill, other.sway >= Self.swayLimit { isQuiet = false }
                add(other.time, other.speed)
            }
            var ownSpeed: Vector = (0, 0, 0)
            if total > 0 {
                ownSpeed = (sample.speed.east - middle.east / total, sample.speed.north - middle.north / total, sample.speed.up - middle.up / total)
            }
            // The chirps with a time in this step. The guesses give their
            // distance and speed before and after the step.
            var due: [(beacon: Int, slot: Int, part: Double)] = []
            if let lastTime, sample.time > lastTime {
                for index in pending.indices {
                    while pending[index].done < pending[index].taps.count {
                        let tap = pending[index].taps[pending[index].done]
                        guard tap.time <= sample.time else { break }
                        due.append((index, tap.slot, max((tap.time - lastTime) / (sample.time - lastTime), 0)))
                        pending[index].done += 1
                    }
                }
            }
            let before = due.isEmpty ? nil : snapshot()
            step(sample, staysInPlace: isQuiet, ownSpeed: ownSpeed)
            if let before, let lastStep {
                let after = snapshot()
                for (beacon, slot, part) in due {
                    var ranges = before.ranges, speeds = before.speeds, acceleration = 0.0
                    for index in ranges.indices {
                        ranges[index] += (after.ranges[index] - ranges[index]) * part
                        speeds[index] += (after.speeds[index] - speeds[index]) * part
                        acceleration += weight[index] * (after.speeds[index] - before.speeds[index]) / lastStep
                    }
                    pending[beacon].ranges[slot] = ranges
                    pending[beacon].speeds[slot] = speeds
                    pending[beacon].accelerations[slot] = acceleration
                    if motionStart != nil { pending[beacon].wasMoving = true }
                    pending[beacon].placeSpeed += (before.placeSpeed + (after.placeSpeed - before.placeSpeed) * part) / Double(pending[beacon].taps.count)
                }
                while let index = pending.firstIndex(where: { $0.done == $0.taps.count }) {
                    let beacon = pending.remove(at: index)
                    use(beacon)
                }
            }
            recentSway.append((sample.time, sample.isWatchStill || sample.sway < Self.swayLimit, sample.speed))
            if recentSway.count > 64 { recentSway.removeFirst(recentSway.count - 32) }
            used += 1
        }
        queue.removeFirst(used)
    }

    /// For each guess: the distance, and the speed at which it grows.
    /// `placeSpeed` is the part of that speed from the small motion of a
    /// watch that stays in its place, as the mean of the guesses.
    private func snapshot() -> (ranges: [Double], speeds: [Double], placeSpeed: Double) {
        var ranges = [Double](repeating: 0, count: east.count), speeds = ranges, placeSpeed = 0.0
        let isInMotion = motionStart != nil
        for index in east.indices {
            let range = max(range(index), 0.02)
            ranges[index] = range
            if isInMotion {
                speeds[index] = (east[index] * (speedEast[index] - phoneSpeed.east) + north[index] * (speedNorth[index] - phoneSpeed.north)
                    + up[index] * (speedUp[index] - phoneSpeed.up)) / range
            } else {
                let own = turned(self.placeSpeed, index)
                let small = (east[index] * own.east + north[index] * own.north + up[index] * own.up) / range
                placeSpeed += weight[index] * small
                speeds[index] = small + (east[index] * (slowEast[index] - phoneSpeed.east) + north[index] * (slowNorth[index] - phoneSpeed.north)
                    + up[index] * (slowUp[index] - phoneSpeed.up)) / range
            }
        }
        return (ranges, speeds, placeSpeed)
    }

    /// A value in the own frame of the watch, against true north as guess
    /// `index` sees it.
    private func turned(_ value: Vector, _ index: Int) -> Vector {
        let angle = frame[index] + twist[index]
        let cosine = cos(angle), sine = sin(angle)
        // A turn of the frame to the right by `angle`.
        return (value.east * cosine + value.north * sine, value.north * cosine - value.east * sine, value.up)
    }

    private mutating func step(_ sample: Sample, staysInPlace: Bool, ownSpeed: Vector) {
        defer { lastTime = sample.time }
        guard let lastTime else { return }
        let step = min(max(sample.time - lastTime, 0), 0.1)
        lastStep = step > 0 ? step : nil

        if staysInPlace {
            let part = min(step / Self.meanTime, 1)
            mean = (mean.east + (sample.watch.east - mean.east) * part, mean.north + (sample.watch.north - mean.north) * part,
                    mean.up + (sample.watch.up - mean.up) * part)
        }
        guard !east.isEmpty else { return }

        // The iPhone. Its way is the same for all guesses.
        if sample.isPhoneStill {
            if let start = phoneStart {
                let seconds = sample.time - start
                let back: Vector = (phoneSpeed.east * seconds / 2, phoneSpeed.north * seconds / 2, phoneSpeed.up * seconds / 2)
                let loose = Self.restError * (back.east * back.east + back.north * back.north + back.up * back.up).squareRoot()
                for index in east.indices {
                    east[index] += back.east + normal() * loose
                    north[index] += back.north + normal() * loose
                    up[index] += back.up + normal() * loose
                }
                phoneStart = nil
            }
            phoneSpeed = (0, 0, 0)
        } else {
            if phoneStart == nil { phoneStart = sample.time }
            phoneSpeed.east += sample.phone.east * step
            phoneSpeed.north += sample.phone.north * step
            phoneSpeed.up += sample.phone.up * step
            for index in east.indices {
                east[index] -= phoneSpeed.east * step
                north[index] -= phoneSpeed.north * step
                up[index] -= phoneSpeed.up * step
            }
        }

        // The watch.
        if staysInPlace {
            lastWatch = nil
            placeSpeed = ownSpeed
            if let start = motionStart {
                // The speed that is left is an error. It grew evenly, so
                // half of the way from it was wrong.
                let seconds = sample.time - start
                let back = seconds / 2, loose = Self.restError * seconds / 2
                for index in east.indices {
                    // The watch can still move a little. That speed is real.
                    let real = turned(ownSpeed, index)
                    let leftEast = speedEast[index] - real.east, leftNorth = speedNorth[index] - real.north, leftUp = speedUp[index] - real.up
                    east[index] -= leftEast * back - normal() * abs(leftEast) * loose
                    north[index] -= leftNorth * back - normal() * abs(leftNorth) * loose
                    up[index] -= leftUp * back - normal() * abs(leftUp) * loose
                    speedEast[index] = 0
                    speedNorth[index] = 0
                    speedUp[index] = 0
                }
                motionStart = nil
            }
            if isSlow {
                for index in east.indices {
                    east[index] += slowEast[index] * step
                    north[index] += slowNorth[index] * step
                    up[index] += slowUp[index] * step
                }
            }
            return
        }
        if motionStart == nil {
            motionStart = sample.time
            placeRange = nil
            stopSlow()
            restSpeeds = []
            for index in east.indices {
                biasEast[index] = normal() * Self.levelBias
                biasNorth[index] = normal() * Self.levelBias
                biasUp[index] = normal() * Self.upBias
                scale[index] = 1 + normal() * Self.scaleError
                twist[index] = normal() * Self.directionError * .pi / 180
                // The small motion in the place goes on into this motion.
                let real = turned(ownSpeed, index)
                speedEast[index] = real.east + normal() * Self.startSpeedError
                speedNorth[index] = real.north + normal() * Self.startSpeedError
                speedUp[index] = real.up + normal() * Self.startSpeedError / 2
            }
        }
        let noise = Self.sampleNoise * step, drift = Self.frameDrift * .pi / 180 * step.squareRoot()
        let walk = Self.biasWalk * step.squareRoot()
        // The mean of this sample and the sample before it: the acceleration
        // in the middle of the step.
        let now: Vector = (sample.watch.east - mean.east, sample.watch.north - mean.north, sample.watch.up - mean.up)
        let before = lastWatch ?? now
        lastWatch = now
        let watch: Vector = ((now.east + before.east) / 2, (now.north + before.north) / 2, (now.up + before.up) / 2)
        for index in east.indices {
            frame[index] += normal() * drift
            biasEast[index] += normal() * walk
            biasNorth[index] += normal() * walk
            biasUp[index] += normal() * walk / 2
            let angle = frame[index] + twist[index]
            let cosine = cos(angle), sine = sin(angle)
            // A turn of the frame to the right by `angle`.
            let accelerationEast = scale[index] * (watch.east * cosine + watch.north * sine) + biasEast[index]
            let accelerationNorth = scale[index] * (watch.north * cosine - watch.east * sine) + biasNorth[index]
            let accelerationUp = scale[index] * watch.up + biasUp[index]
            let oldEast = speedEast[index], oldNorth = speedNorth[index], oldUp = speedUp[index]
            speedEast[index] += accelerationEast * step + normal() * noise
            speedNorth[index] += accelerationNorth * step + normal() * noise
            speedUp[index] += accelerationUp * step + normal() * noise
            east[index] += (oldEast + speedEast[index]) / 2 * step
            north[index] += (oldNorth + speedNorth[index]) / 2 * step
            up[index] += (oldUp + speedUp[index]) / 2 * step
        }
    }

    // MARK: - The measures

    private func range(_ index: Int) -> Double {
        (east[index] * east[index] + north[index] * north[index] + up[index] * up[index]).squareRoot()
    }

    private mutating func use(_ beacon: Pending) {
        let chirps = beacon.chirps
        let inPlace = !beacon.wasMoving
        // At rest a beacon with an echo tells nothing.
        if inPlace, !beacon.isClean { return }
        if east.isEmpty {
            guard inPlace else { return }
            start(distance: chirps.reduce(0) { $0 + $1.meters } / Double(chirps.count))
            return
        }
        // What each guess expects for each chirp.
        var differences = [[Double]](repeating: [], count: chirps.count)
        for (number, chirp) in chirps.enumerated() {
            let out = number * 2, back = out + 1
            var list = [Double](repeating: 0, count: east.count)
            for index in east.indices {
                list[index] = (beacon.ranges[out][index] + beacon.ranges[back][index]) / 2
                    + chirp.doppler * (beacon.speeds[out][index] + beacon.speeds[back][index]) / 2 - chirp.meters
            }
            differences[number] = list
        }
        // The error that the chirps share, and the error of each chirp. A
        // wrong clock adds to the error of each chirp in a fast motion.
        var acceleration = 0.0
        for value in beacon.accelerations { acceleration += value * value / Double(beacon.accelerations.count) }
        let doppler = chirps.reduce(0) { $0 + abs($1.doppler) } / Double(chirps.count)
        let clock = doppler * Self.clockError
        let single = Self.chirpError * Self.chirpError + clock * clock * acceleration
        let shared = Self.distanceError * Self.distanceError + single / Double(chirps.count)
        var likelihood = [Double](repeating: 1, count: east.count), fit = 0.0
        for index in east.indices {
            var mean = 0.0
            for number in chirps.indices { mean += differences[number][index] / Double(chirps.count) }
            var exponent = mean * mean / shared
            for number in chirps.indices where chirps.count > 1 {
                let own = differences[number][index] - mean
                exponent += own * own / single
            }
            likelihood[index] = exp(-exponent / 2)
            fit += weight[index] * exp(-mean * mean / shared / 2)
        }
        if inPlace {
            if let speed = PairTracker.speed(of: chirps) { noteSpeed(speed - beacon.placeSpeed) }
            if fit < Self.minFit {
                // No guess is at this distance. One such value can be an echo.
                missCount += 1
                guard missCount >= Self.misses else { return }
                // The watch went to a new distance, and nothing showed the
                // way. Each guess goes in a direction of its own, as far as
                // the new distance needs. A short way is more likely.
                let meters = chirps.reduce(0) { $0 + $1.meters } / Double(chirps.count)
                for index in east.indices {
                    let target = max(meters + normal() * Self.distanceError, 0.02)
                    let gain = target * target - range(index) * range(index)
                    var length: Double?
                    var direction = (east: 0.0, north: 0.0)
                    for _ in 0..<8 where length == nil {
                        let angle = uniform() * 2 * .pi
                        direction = (sin(angle), cos(angle))
                        let along = east[index] * direction.east + north[index] * direction.north
                        let root = along * along + gain
                        guard root >= 0 else { continue }
                        let near = -along - root.squareRoot(), far = -along + root.squareRoot()
                        length = near > 0 ? near : (far > 0 ? far : nil)
                    }
                    if let length {
                        east[index] += direction.east * length
                        north[index] += direction.north * length
                        weight[index] *= exp(-length / Self.unseenWay)
                    } else {
                        let factor = target / max(range(index), 0.02)
                        east[index] *= factor
                        north[index] *= factor
                        up[index] *= factor
                    }
                }
                normalize()
                notes.append(String(format: "the watch is at a new distance of %.2f m, and no motion showed the way", meters))
                missCount = 0
                return
            }
        }
        missCount = 0
        for index in east.indices { weight[index] *= likelihood[index] + Self.floor }
        normalize()
        if inPlace { checkCreep() } else { placeRange = nil }
    }

    /// While the watch stays in its place, the distance must stay the same.
    /// A distance that changes slowly is a way that no sensor showed, and
    /// only its part toward the iPhone or away from it is known. So each
    /// guess also goes to the side, some far and most not.
    private mutating func checkCreep() {
        var mean = 0.0
        for index in east.indices { mean += weight[index] * range(index) }
        guard let old = placeRange else {
            placeRange = mean
            return
        }
        let change = abs(mean - old)
        guard change > Self.creepLimit else { return }
        for index in east.indices {
            let angle = (uniform() * 2 - 1) * 75 * .pi / 180
            let turn = change * tan(angle) / max(range(index), 0.05)
            let cosine = cos(turn), sine = sin(turn)
            let oldEast = east[index], oldNorth = north[index]
            east[index] = oldEast * cosine + oldNorth * sine
            north[index] = oldNorth * cosine - oldEast * sine
            weight[index] *= exp(-(change / cos(angle) - change) / Self.unseenWay)
        }
        notes.append(String(format: "the distance changed by %.2f m, and the sensors showed no motion", mean - old))
        placeRange = mean
        normalize()
    }

    /// A speed from the chirps while the sensors show no motion. Some such
    /// speeds in a row are a slow motion. Its direction is not known.
    private mutating func noteSpeed(_ speed: Double) {
        restSpeeds.append(speed)
        if restSpeeds.count > 3 { restSpeeds.removeFirst() }
        let mean = restSpeeds.reduce(0, +) / Double(restSpeeds.count)
        let shows = (restSpeeds.count == 3 && abs(mean) > Self.movingSpeed) || abs(speed) > 3 * Self.movingSpeed
        if shows {
            let size = max(abs(mean), Self.movingSpeed)
            // The motion started before the first of these beacons.
            let seconds = isSlow ? 0 : Double(restSpeeds.count)
            for index in east.indices {
                if isSlow {
                    slowEast[index] += normal() * 0.01
                    slowNorth[index] += normal() * 0.01
                    slowUp[index] += normal() * 0.005
                } else {
                    slowEast[index] = normal() * size
                    slowNorth[index] = normal() * size
                    slowUp[index] = normal() * size / 2
                    east[index] += slowEast[index] * seconds
                    north[index] += slowNorth[index] * seconds
                    up[index] += slowUp[index] * seconds
                }
            }
            if !isSlow { notes.append(String(format: "a slow motion: the distance changes at %+.2f m/s, and the sensors show nothing", mean)) }
            isSlow = true
        } else if isSlow, abs(mean) < Self.movingSpeed / 2 || (abs(speed) < Self.movingSpeed / 2) {
            stopSlow()
        }
    }

    private mutating func useHeight(_ meters: Double, error: Double) {
        guard !east.isEmpty else { return }
        for index in east.indices {
            let difference = (up[index] - meters) / error
            weight[index] *= exp(-difference * difference / 2) + Self.floor
        }
        normalize()
    }

    private mutating func stopSlow() {
        guard isSlow else { return }
        isSlow = false
        for index in slowEast.indices {
            slowEast[index] = 0
            slowNorth[index] = 0
            slowUp[index] = 0
        }
    }

    // MARK: - The result

    var place: Place? {
        guard !east.isEmpty else { return nil }
        var sumEast = 0.0, sumNorth = 0.0, distance = 0.0, height = 0.0
        for index in east.indices {
            let level = max((east[index] * east[index] + north[index] * north[index]).squareRoot(), 1e-9)
            sumEast += weight[index] * east[index] / level
            sumNorth += weight[index] * north[index] / level
            distance += weight[index] * (level * level + up[index] * up[index]).squareRoot()
            height += weight[index] * up[index]
        }
        let length = min((sumEast * sumEast + sumNorth * sumNorth).squareRoot(), 1)
        var bearing = atan2(sumEast, sumNorth) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        let spread = length > 1e-6 ? min((-2 * log(length)).squareRoot() * 180 / .pi, 180) : 180
        return Place(bearing: bearing, distance: distance, height: height, spread: spread)
    }

    // MARK: - The guesses

    private mutating func start(distance: Double) {
        let count = Self.count
        for _ in 0..<count {
            let angle = uniform() * 2 * .pi
            let radius = max(distance + normal() * Self.distanceError, 0.02)
            let rise = max(min(normal() * Self.heightSpread, 0.95 * radius), -0.95 * radius)
            let level = (radius * radius - rise * rise).squareRoot()
            east.append(level * sin(angle))
            north.append(level * cos(angle))
            up.append(rise)
            if let givenFrame {
                frame.append((givenFrame.turn + normal() * givenFrame.error) * .pi / 180)
            } else {
                frame.append(uniform() * 2 * .pi)
            }
        }
        let zeros = [Double](repeating: 0, count: count)
        speedEast = zeros; speedNorth = zeros; speedUp = zeros
        biasEast = zeros; biasNorth = zeros; biasUp = zeros
        slowEast = zeros; slowNorth = zeros; slowUp = zeros
        twist = zeros
        scale = [Double](repeating: 1, count: count)
        weight = [Double](repeating: 1 / Double(count), count: count)
    }

    private mutating func normalize() {
        let sum = weight.reduce(0, +)
        guard sum > 0 else {
            weight = [Double](repeating: 1 / Double(weight.count), count: weight.count)
            return
        }
        var squares = 0.0
        for index in weight.indices {
            weight[index] /= sum
            squares += weight[index] * weight[index]
        }
        // New guesses when few of them carry almost all of the weight.
        guard 1 / squares < Double(weight.count) / 2 else { return }
        let count = weight.count
        var picks: [Int] = []
        var target = uniform() / Double(count), sumSoFar = weight[0], source = 0
        for _ in 0..<count {
            while sumSoFar < target, source < count - 1 {
                source += 1
                sumSoFar += weight[source]
            }
            picks.append(source)
            target += 1 / Double(count)
        }
        func take(_ values: [Double]) -> [Double] { values.isEmpty ? values : picks.map { values[$0] } }
        for beacon in pending.indices {
            pending[beacon].ranges = pending[beacon].ranges.map(take)
            pending[beacon].speeds = pending[beacon].speeds.map(take)
        }
        east = take(east); north = take(north); up = take(up)
        speedEast = take(speedEast); speedNorth = take(speedNorth); speedUp = take(speedUp)
        biasEast = take(biasEast); biasNorth = take(biasNorth); biasUp = take(biasUp)
        slowEast = take(slowEast); slowNorth = take(slowNorth); slowUp = take(slowUp)
        scale = take(scale); twist = take(twist); frame = take(frame)
        let isInMotion = motionStart != nil
        for index in 0..<count {
            east[index] += normal() * 0.005
            north[index] += normal() * 0.005
            up[index] += normal() * 0.005
            frame[index] += normal() * 0.005
            // Copies of one guess must not stay the same in a long motion.
            if isInMotion {
                speedEast[index] += normal() * 0.01
                speedNorth[index] += normal() * 0.01
                speedUp[index] += normal() * 0.005
                biasEast[index] += normal() * 0.004
                biasNorth[index] += normal() * 0.004
                biasUp[index] += normal() * 0.002
            }
        }
        weight = [Double](repeating: 1 / Double(count), count: count)
    }

    private mutating func uniform() -> Double {
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        return Double(random >> 11) / Double(1 << 53)
    }

    private mutating func normal() -> Double {
        let a = max(uniform(), 1e-12), b = uniform()
        return (-2 * log(a)).squareRoot() * cos(2 * .pi * b)
    }
}
