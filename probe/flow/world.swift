import Foundation

// A world for the tracker without rests: the watch moves on a real way, the
// sensors measure the acceleration with the errors that a real watch
// showed, and the beacons come once per second, 1.5 seconds late. The
// tracker of the app (`PairTracker`) gets the same world as moves from a
// rest to a rest.

struct Noise {
    var seed: UInt64
    mutating func uniform() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(1 << 53)
    }
    mutating func normal() -> Double {
        (-2 * log(max(uniform(), 1e-12))).squareRoot() * cos(2 * .pi * uniform())
    }
}

func gap(_ a: Double, _ b: Double) -> Double {
    let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
    return min(difference, 360 - difference)
}

/// One piece of the real way of the watch.
struct Segment {
    enum Kind {
        /// From a rest to a rest, on a smooth way.
        case move
        /// To and fro, and to a new place in the same time.
        case wave
        /// Small fast motions in one place.
        case typing
        /// So slow that the sensors show nothing.
        case drift
    }
    var kind: Kind
    var start: Double
    var duration: Double
    /// Meters, where the piece ends.
    var east = 0.0, north = 0.0, up = 0.0
    /// Meters. How far the middle of the way lies beside the straight line.
    var bend = 0.0
    /// Meters and turns in a second, for a wave. `angle` is its direction.
    var amplitude = 0.0, frequency = 1.2, angle = 0.0
    var phases: [Double] = []

    var end: Double { start + duration }

    func offset(at time: Double) -> (east: Double, north: Double, up: Double) {
        let part = min(max((time - start) / duration, 0), 1)
        let along = part * part * part * (10 - 15 * part + 6 * part * part)
        var result = (east: east * along, north: north * along, up: up * along)
        switch kind {
        case .move, .drift:
            let side = bend * sin(.pi * along)
            let length = max((east * east + north * north).squareRoot(), 1e-9)
            result.east -= north / length * side
            result.north += east / length * side
        case .wave:
            let window = sin(.pi * part) * sin(.pi * part)
            let swing = amplitude * window * sin(2 * .pi * frequency * (time - start))
            result.east += swing * sin(angle)
            result.north += swing * cos(angle)
        case .typing:
            guard part > 0, part < 1 else { break }
            let edge = min(min(time - start, end - time) / 0.4, 1)
            let window = edge * edge * (3 - 2 * edge)
            // Fast taps of 1 mm and slow shifts of the hand of 8 mm.
            func sum(_ shift: Int) -> Double {
                var value = 0.0
                for (index, rate) in [3.1, 4.3, 5.7].enumerated() {
                    value += 0.001 * sin(2 * .pi * rate * time + phases[shift * 4 + index])
                }
                return value + 0.008 * sin(2 * .pi * 0.45 * time + phases[shift * 4 + 3])
            }
            result.east += window * sum(0)
            result.north += window * sum(1)
            result.up += window * sum(2) / 2
        }
        return result
    }
}

struct FlowWorld {
    var east: Double, north: Double
    var segments: [Segment] = []
    var flow: FlowTracker
    var pair: PairTracker
    var noise: Noise
    /// Radians. The turn of the own frame of the watch, which no tracker knows.
    var frame: Double
    /// m/s2. The error of the acceleration that stays during one motion.
    var biasLevel = 0.025
    /// m/s2 in a second. How fast that error changes during the motion.
    var biasRamp = 0.004
    var sampleNoise = 0.025
    /// Part of the beacons that show an echo: 0.18 m too far, and no speed.
    var echoShare = 0.1
    /// `true`: the sensors of the watch show a rest while the user types.
    var typingLooksStill = false
    /// Seconds. The clock of the motion sensors against the clock of the sound.
    var clockError = 0.005
    /// Part of the size and degrees of the direction that the sensors get
    /// wrong in one motion, and degrees of error of the known frame.
    var scaleError = 0.03, turnError = 3.0
    /// Seconds. The longest move that the method with rests can measure.
    static let longestMove = 4.0
    static let doppler = [0.81, -0.81]

    private var flowEvents: [(time: Double, run: (inout FlowTracker) -> Void)] = []
    private var pairEvents: [(time: Double, run: (inout FlowWorld) -> Void)] = []
    private var numbers = 0
    private var sensorTime = 0.0
    private var errors: [Int: (east: Double, north: Double, up: Double, ramp: (Double, Double, Double), scale: Double, turn: Double)] = [:]
    private var restError = (east: 0.0, north: 0.0)

    init(east: Double, north: Double, seed: UInt64, frameError: Double = 10) {
        self.east = east; self.north = north
        flow = FlowTracker(seed: seed &* 2654435761 &+ 7)
        pair = PairTracker(seed: seed &* 2654435761 &+ 99)
        noise = Noise(seed: seed)
        frame = noise.uniform() * 2 * .pi
        // Both trackers know the turn of the frame with 10 degrees of error.
        let hint = frame * 180 / .pi + noise.normal() * frameError
        flow.addFrameHint(turn: hint, error: max(frameError, 1))
    }

    func place(at time: Double) -> (east: Double, north: Double, up: Double) {
        var result = (east: east, north: north, up: 0.0)
        for segment in segments {
            let offset = segment.offset(at: time)
            result = (result.east + offset.east, result.north + offset.north, result.up + offset.up)
        }
        return result
    }
    func range(at time: Double) -> Double {
        let place = place(at: time)
        return (place.east * place.east + place.north * place.north + place.up * place.up).squareRoot()
    }
    func speed(at time: Double) -> Double { (range(at: time + 0.001) - range(at: time - 0.001)) / 0.002 }
    func bearing(at time: Double) -> Double {
        let place = place(at: time)
        return (atan2(place.east, place.north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// `true` for a piece that the sensors of the watch show as a motion.
    func isSensed(_ segment: Segment) -> Bool {
        switch segment.kind {
        case .move, .wave: return true
        case .typing: return !typingLooksStill
        case .drift: return false
        }
    }

    /// The motions as the sensors show them: pieces without a rest between
    /// them are one motion. A motion ends for the sensors 0.3 seconds after
    /// it ended.
    private(set) var motions: [(start: Double, end: Double, pieces: [Segment])] = []

    func motionIndex(at time: Double) -> Int? {
        motions.firstIndex { $0.start <= time && time < $0.end + 0.3 }
    }

    /// What the method with rests knows of the moves at `time`.
    func status(at time: Double) -> PairTracker.Status {
        let count = motions.filter { $0.end + 0.3 <= time }.count
        let open = motions.first { $0.start <= time && time < $0.end + 0.3 }
        return PairTracker.Status(count: count, movingSince: open?.start)
    }

    mutating func add(_ segment: Segment) {
        var segment = segment
        if segment.kind == .typing { segment.phases = (0..<12).map { _ in noise.uniform() * 2 * .pi } }
        segments.append(segment)
    }

    /// Call this once after the last `add`: it makes the motions and what
    /// the method with rests gets for each of them.
    mutating func prepare() {
        for segment in segments.sorted(by: { $0.start < $1.start }) where isSensed(segment) {
            if let last = motions.last, segment.start < last.end + 0.3 {
                motions[motions.count - 1].end = max(last.end, segment.end)
                motions[motions.count - 1].pieces.append(segment)
            } else {
                motions.append((segment.start, segment.end, [segment]))
            }
        }
        for (index, motion) in motions.enumerated() {
            let number = index + 1
            let arrival = motion.end + 0.5
            let duration = motion.end - motion.start
            if duration > Self.longestMove {
                pairEvents.append((arrival, { world in
                    world.pair.addLostMotion(number: number, start: motion.start, seconds: duration, isWatch: true, now: arrival)
                }))
                continue
            }
            let turn = noise.normal() * 12 * .pi / 180, scale = 1 + noise.normal() * 0.2, shift = noise.normal() * 0.02
            var path: [PathPoint] = []
            var time = 0.0
            while true {
                var offset = (east: 0.0, north: 0.0)
                for piece in motion.pieces {
                    let own = piece.offset(at: motion.start + time)
                    offset = (offset.east + own.east, offset.north + own.north)
                }
                path.append(PathPoint(time: time, north: (offset.north * cos(turn) - offset.east * sin(turn)) * scale,
                                      east: (offset.east * cos(turn) + offset.north * sin(turn)) * scale))
                if time >= duration { break }
                time = min(time + 0.04, duration)
            }
            pairEvents.append((arrival, { world in
                world.pair.addMove(number: number, start: motion.start + shift, path: path, directionError: 15, isWatch: true, now: arrival)
            }))
        }
    }

    /// One beacon exchange that starts at `time`.
    mutating func beacon(at time: Double) {
        let isEcho = noise.uniform() < echoShare
        let extra = isEcho ? 0.18 : 0.0
        var chirps: [PairTracker.Chirp] = []
        for (index, doppler) in Self.doppler.enumerated() {
            let out = time + Double(index) * 0.11, back = out + 0.40
            let meters = (range(at: out) + range(at: back)) / 2 + doppler * (speed(at: out) + speed(at: back)) / 2 + noise.normal() * 0.02 + extra
            chirps.append(PairTracker.Chirp(out: out, back: back, meters: meters, doppler: doppler))
        }
        let middle = time + 0.255
        let isMoving = motions.contains { $0.start < time + 0.51 && $0.end > time }
        let arrival = time + 1.5 + noise.uniform() * 0.2
        let watch = status(at: time + 1.4)
        pairEvents.append((arrival, { world in
            world.pair.addBeacon(chirps, isClean: !isMoving && !isEcho, watch: watch, phone: PairTracker.Status(), now: arrival)
        }))
        _ = middle
        flowEvents.append((arrival, { tracker in tracker.addBeacon(chirps, isClean: !isMoving && !isEcho) }))
    }

    /// The acceleration that the watch measures at `time`, in its own frame.
    private mutating func watchSample(at time: Double) -> (FlowTracker.Vector, Bool) {
        let step = 0.005
        // The clock of the sensors is a little behind the clock of the sound.
        let real = time - clockError
        let before = place(at: real - step), here = place(at: real), after = place(at: real + step)
        var measured = ((after.east - 2 * here.east + before.east) / (step * step), (after.north - 2 * here.north + before.north) / (step * step),
                    (after.up - 2 * here.up + before.up) / (step * step))
        var error = (east: restError.east, north: restError.north, up: 0.0)
        var turn = frame
        let index = motionIndex(at: time)
        if let index {
            if errors[index] == nil {
                errors[index] = (noise.normal() * biasLevel, noise.normal() * biasLevel, noise.normal() * biasLevel * 0.6,
                                 (noise.normal() * biasRamp, noise.normal() * biasRamp, noise.normal() * biasRamp * 0.6),
                                 1 + noise.normal() * scaleError, noise.normal() * turnError * .pi / 180)
                restError = (noise.normal() * 0.007, noise.normal() * 0.007)
            }
            let own = errors[index]!
            let seconds = time - motions[index].start
            error = (own.east + own.ramp.0 * seconds, own.north + own.ramp.1 * seconds, own.up + own.ramp.2 * seconds)
            measured = (measured.0 * own.scale, measured.1 * own.scale, measured.2 * own.scale)
            turn += own.turn
        }
        // From true north to the own frame of the watch. The sensor has a
        // constant error of -0.045 m/s2 on the vertical.
        let cosine = cos(turn), sine = sin(turn)
        let sample: FlowTracker.Vector = (measured.0 * cosine - measured.1 * sine + error.east + noise.normal() * sampleNoise,
                                          measured.0 * sine + measured.1 * cosine + error.north + noise.normal() * sampleNoise,
                                          measured.2 + error.up - 0.045 + noise.normal() * sampleNoise * 0.5)
        return (sample, index == nil)
    }

    /// Runs the sensors and both trackers up to `time`.
    mutating func run(until time: Double) {
        flowEvents.sort { $0.time < $1.time }
        pairEvents.sort { $0.time < $1.time }
        while sensorTime <= time {
            while let first = flowEvents.first, first.time <= sensorTime {
                flowEvents.removeFirst()
                first.run(&flow)
            }
            let (sample, isStill) = watchSample(at: sensorTime)
            flow.addMotion(time: sensorTime, watch: sample, isWatchStill: isStill,
                           phone: (noise.normal() * 0.02, noise.normal() * 0.02, -0.02 + noise.normal() * 0.014), isPhoneStill: true)
            sensorTime += 0.02
        }
        while let first = pairEvents.first, first.time <= time {
            pairEvents.removeFirst()
            first.run(&self)
        }
    }

    /// Bearing error and spread of each tracker for the place at `time`.
    /// Call it after `run(until: time + FlowTracker.lag + 0.1)`.
    func result(at time: Double) -> (flow: (error: Double, spread: Double, distance: Double), pair: (error: Double, spread: Double, distance: Double)) {
        let truth = bearing(at: flow.time ?? time), range = range(at: flow.time ?? time)
        let flowPlace = flow.place, pairPlace = pair.place
        return ((flowPlace.map { gap($0.bearing, truth) } ?? 180, flowPlace?.spread ?? 180, (flowPlace?.distance ?? 9) - range),
                (pairPlace.map { gap($0.bearing, bearing(at: time)) } ?? 180, pairPlace?.spread ?? 180, (pairPlace?.distance ?? 9) - self.range(at: time)))
    }
}
