import Foundation

// A world with time: the devices move on smooth ways, the beacons come once
// per second, and each value reaches the tracker late, as on the devices.

/// One real move of a device.
struct TrueMove {
    var isWatch: Bool
    var start: Double
    var duration: Double
    /// Meters, where the move ends.
    var east: Double, north: Double
    /// Meters. How far the middle of the way lies beside the straight line.
    var bend = 0.0
    /// `false` for a move that the sensors do not report (too small).
    var isReported = true

    var end: Double { start + duration }
    /// The time when the device knows that the move ended.
    var reportTime: Double { end + 0.3 }

    /// The place of the device at `time`, from its place at the start.
    func offset(at time: Double) -> (east: Double, north: Double) {
        let part = min(max((time - start) / duration, 0), 1)
        // A hand starts and stops smoothly.
        let along = part * part * part * (10 - 15 * part + 6 * part * part)
        let side = bend * sin(.pi * along)
        let length = max((east * east + north * north).squareRoot(), 1e-9)
        return (east * along - north / length * side, north * along + east / length * side)
    }
}

struct TimedWorld {
    var east: Double, north: Double
    var moves: [TrueMove] = []
    var tracker: PairTracker
    var noise: Noise
    /// `false`: the tracker gets only the beacons at rest and no ways, as
    /// before the change.
    var usesWays = true
    var directionNoise = 12.0, lengthNoise = 0.2
    /// Seconds. Error of the start time of a move that the tracker gets.
    var timeNoise = 0.02
    /// Meters. Error of the distance of one chirp.
    var chirpNoise = 0.02
    /// Meters of error for each m/s, for the chirp up and the chirp down.
    static let doppler = [0.81, -0.81]

    private var events: [(time: Double, run: (inout TimedWorld) -> Void)] = []
    private var numbers = [0, 0]

    init(east: Double, north: Double, seed: UInt64) {
        self.east = east; self.north = north
        tracker = PairTracker(seed: seed &* 2654435761 &+ 99)
        noise = Noise(seed: seed)
    }

    /// The real place of the watch as the iPhone sees it.
    func place(at time: Double) -> (east: Double, north: Double) {
        var result = (east, north)
        for move in moves {
            let offset = move.offset(at: time)
            let sign = move.isWatch ? 1.0 : -1.0
            result = (result.0 + sign * offset.east, result.1 + sign * offset.north)
        }
        return result
    }
    func range(at time: Double) -> Double {
        let place = place(at: time)
        return (place.east * place.east + place.north * place.north).squareRoot()
    }
    func bearing(at time: Double) -> Double {
        let place = place(at: time)
        return (atan2(place.east, place.north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    func status(isWatch: Bool, at time: Double) -> PairTracker.Status {
        let own = moves.filter { $0.isWatch == isWatch }
        let count = own.filter { $0.isReported && $0.reportTime <= time }.count
        let open = own.first { $0.start <= time && time < $0.reportTime }
        return PairTracker.Status(count: count, movingSince: open?.start)
    }

    /// Adds a move and the report of it that the tracker gets.
    mutating func add(_ move: TrueMove) {
        moves.append(move)
        guard move.isReported else { return }
        let device = move.isWatch ? 1 : 0
        numbers[device] += 1
        let number = numbers[device]
        let turn = noise.normal() * directionNoise * .pi / 180
        let scale = 1 + noise.normal() * lengthNoise
        let shift = noise.normal() * timeNoise
        var path: [PathPoint] = []
        var time = 0.0
        while true {
            let offset = move.offset(at: move.start + time)
            path.append(PathPoint(time: time, north: (offset.north * cos(turn) - offset.east * sin(turn)) * scale,
                                  east: (offset.east * cos(turn) + offset.north * sin(turn)) * scale))
            if time >= move.duration { break }
            time = min(time + 0.04, move.duration)
        }
        if !usesWays, let last = path.last { path = [PathPoint(time: 0, north: last.north, east: last.east)] }
        // The report of the watch needs some time on the radio.
        let arrival = move.reportTime + (move.isWatch ? 0.2 : 0)
        let start = usesWays ? move.start + shift : move.end
        events.append((arrival, { world in
            world.tracker.addMove(number: number, start: start, path: path, directionError: 15, isWatch: move.isWatch, now: arrival)
        }))
    }

    /// Adds one beacon at `time`. The tracker gets it 1.5 seconds later.
    mutating func beacon(at time: Double) {
        var chirps: [PairTracker.Chirp] = []
        for (index, doppler) in Self.doppler.enumerated() {
            let out = time + Double(index) * 0.11, back = out + 0.40
            func speed(_ at: Double) -> Double { (range(at: at + 0.001) - range(at: at - 0.001)) / 0.002 }
            let meters = (range(at: out) + range(at: back)) / 2 + doppler * (speed(out) + speed(back)) / 2 + noise.normal() * chirpNoise
            chirps.append(PairTracker.Chirp(out: out, back: back, meters: meters, doppler: doppler))
        }
        let last = time + 0.51
        let isMoving = moves.contains { $0.start < last && $0.end > time }
        if !usesWays, isMoving { return }
        let watch = status(isWatch: true, at: time + 1.4)
        let arrival = time + 1.5 + noise.uniform() * 0.2
        events.append((arrival, { world in
            let phone = world.status(isWatch: false, at: arrival)
            world.tracker.addBeacon(chirps, isClean: !isMoving, watch: watch, phone: phone, now: arrival)
        }))
    }

    /// Gives the tracker each value that arrives up to `time`.
    mutating func run(until time: Double) {
        events.sort { $0.time < $1.time }
        while let first = events.first, first.time <= time {
            events.removeFirst()
            first.run(&self)
        }
    }

    func error(at time: Double) -> Double { tracker.place.map { gap($0.bearing, bearing(at: time)) } ?? 180 }
    var spread: Double { tracker.place?.spread ?? 180 }
}

/// A run of moves of the watch with rests between them. Returns for each
/// move whether the place was sure after it, and the bearing error.
func strokeRun(seed: Int, usesWays: Bool, moveCount: Int, rest: Double, bend: Double) -> [(isSure: Bool, error: Double)] {
    var random = Noise(seed: UInt64(seed) &* 7919)
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    var world = TimedWorld(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed))
    world.usesWays = usesWays
    var time = 3.0
    for _ in 0..<moveCount {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        let duration = 0.6 + random.uniform() * 0.6
        world.add(TrueMove(isWatch: true, start: time, duration: duration, east: length * sin(direction), north: length * cos(direction),
                           bend: bend * length * (random.uniform() < 0.5 ? 1 : -1)))
        time += duration + rest
    }
    let phase = random.uniform()
    var beaconTime = phase
    while beaconTime < time + 3 {
        world.beacon(at: beaconTime)
        beaconTime += 1.0 + random.uniform() * 0.1
    }
    var result: [(Bool, Double)] = []
    for index in 0..<moveCount {
        // The state just before the next move starts, or 3 seconds after
        // the last move.
        let at = index + 1 < moveCount ? world.moves[index + 1].start : world.moves[index].end + 3
        world.run(until: at)
        result.append((world.spread <= 25, world.error(at: at)))
    }
    return result
}

func strokeReport(_ name: String, usesWays: Bool, rest: Double, bend: Double, runs: Int = 200, moveCount: Int = 6) -> (sure: [Int], wrong: Int, firstSure: Double) {
    var sure = [Int](repeating: 0, count: moveCount), wrong = 0
    var firstSure: [Double] = []
    var errors: [Double] = []
    for seed in 1...runs {
        let result = strokeRun(seed: seed, usesWays: usesWays, moveCount: moveCount, rest: rest, bend: bend)
        for (index, state) in result.enumerated() where state.isSure { sure[index] += 1 }
        firstSure.append(Double(result.firstIndex { $0.isSure }.map { $0 + 1 } ?? moveCount + 1))
        if let last = result.last, last.isSure {
            errors.append(last.error)
            if last.error > 30 { wrong += 1 }
        }
    }
    errors.sort()
    let mean = firstSure.reduce(0, +) / Double(runs)
    print(String(format: "%@: sure after move 1..%d in %@ of %d runs; first sure after %.1f moves on average; at the end the error is %.1f in the middle, 90%% below %.1f, more than 30 degrees wrong in %d",
                 name, moveCount, sure.map { String($0) }.joined(separator: " "), runs, mean,
                 errors.isEmpty ? -1 : errors[errors.count / 2], errors.isEmpty ? -1 : errors[Int(Double(errors.count) * 0.9)], wrong))
    return (sure, wrong, mean)
}

func runTimedTests() {
    // 1. The order of the values.
    var world = TimedWorld(east: 0.30, north: 0.10, seed: 21)
    world.add(TrueMove(isWatch: true, start: 3.0, duration: 1.0, east: 0, north: 0.25))
    for second in 0..<8 { world.beacon(at: Double(second) + 0.3) }
    world.run(until: 4.6)
    let before = world.spread
    world.run(until: 9.5)
    print(String(format: "one move with beacons in it: spread %.0f before the report, %.0f after it, error %.1f", before, world.spread, world.error(at: 9.5)))
    check("timed: no sure direction before the beacons of the move", before > 30)
    check("timed: one straight move leaves two places at most", world.spread < 60)

    // A move that the sensors do not report must not hold the beacons.
    var small = TimedWorld(east: 0.30, north: 0.10, seed: 22)
    small.add(TrueMove(isWatch: true, start: 3.0, duration: 1.0, east: 0, north: 0.25))
    small.add(TrueMove(isWatch: true, start: 6.0, duration: 0.4, east: 0.03, north: 0, isReported: false))
    small.add(TrueMove(isWatch: true, start: 9.0, duration: 1.0, east: -0.2, north: 0))
    for second in 0..<14 { small.beacon(at: Double(second) + 0.3) }
    small.run(until: 15)
    print(String(format: "a small move without a report between two moves: error %.1f, spread %.1f", small.error(at: 15), small.spread))
    check("timed: a move without a report does not stop the tracker", small.error(at: 15) < 20 && small.spread < 30)

    // The report of a move never comes: the place gets less sure, and the
    // tracker goes on.
    var silent = TimedWorld(east: 0.30, north: 0.10, seed: 23)
    silent.add(TrueMove(isWatch: true, start: 3.0, duration: 1.0, east: 0, north: 0.25))
    silent.add(TrueMove(isWatch: true, start: 7.0, duration: 1.0, east: -0.2, north: 0))
    for second in 0..<10 { silent.beacon(at: Double(second) + 0.3) }
    silent.run(until: 11)
    let sure = silent.spread
    // The watch says that it reported one more move, and no report comes.
    silent.tracker.addBeacon([PairTracker.Chirp(out: 12, back: 12.4, meters: 0.4, doppler: 0.81), PairTracker.Chirp(out: 12.1, back: 12.5, meters: 0.4, doppler: -0.81)],
                             isClean: true, watch: PairTracker.Status(count: 3, movingSince: nil), phone: PairTracker.Status(), now: 13.5)
    check("timed: a beacon waits for the report of a move", abs(silent.spread - sure) < 1)
    silent.tracker.addBeacon([PairTracker.Chirp(out: 22, back: 22.4, meters: 0.4, doppler: 0.81), PairTracker.Chirp(out: 22.1, back: 22.5, meters: 0.4, doppler: -0.81)],
                             isClean: true, watch: PairTracker.Status(count: 3, movingSince: nil), phone: PairTracker.Status(), now: 23.5)
    print(String(format: "report of a move lost: spread %.1f, then %.1f; notes: %@", sure, silent.spread, silent.tracker.takeNotes().joined(separator: "; ")))
    check("timed: without the report the place is less sure", silent.spread > sure + 5)

    // A move of the iPhone with beacons in it.
    var phone = TimedWorld(east: 0.30, north: 0.10, seed: 24)
    phone.add(TrueMove(isWatch: true, start: 3.0, duration: 1.0, east: 0, north: 0.25))
    phone.add(TrueMove(isWatch: true, start: 6.5, duration: 1.0, east: -0.2, north: 0))
    phone.add(TrueMove(isWatch: false, start: 10.0, duration: 1.0, east: 0.2, north: -0.1))
    for second in 0..<16 { phone.beacon(at: Double(second) + 0.3) }
    phone.run(until: 16)
    print(String(format: "after a move of the iPhone with a way: error %.1f, spread %.1f", phone.error(at: 16), phone.spread))
    check("timed: a move of the iPhone keeps the place within 15 degrees", phone.error(at: 16) < 15)

    // 2. How fast the place gets sure, before the change and after it.
    let oldLong = strokeReport("rests of 2.0 s, beacons at rest only", usesWays: false, rest: 2.0, bend: 0)
    let newLong = strokeReport("rests of 2.0 s, with the ways       ", usesWays: true, rest: 2.0, bend: 0)
    let oldShort = strokeReport("rests of 0.7 s, beacons at rest only", usesWays: false, rest: 0.7, bend: 0)
    let newShort = strokeReport("rests of 0.7 s, with the ways       ", usesWays: true, rest: 0.7, bend: 0)
    let newBent = strokeReport("rests of 2.0 s, ways with a bend    ", usesWays: true, rest: 2.0, bend: 0.3)
    check("timed: with the ways the place is sure sooner (long rests)", newLong.firstSure < oldLong.firstSure)
    check("timed: with the ways the place is sure sooner (short rests)", newShort.firstSure < oldShort.firstSure)
    check("timed: a sure place is more than 30 degrees wrong in less than 3% of the runs", [newLong, newShort, newBent].allSatisfy { $0.wrong * 100 < 200 * 3 })
}
