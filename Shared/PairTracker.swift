import Foundation

/// Follows the place of the watch as the iPhone sees it, without a setting.
///
/// Two kinds of values come in:
/// 1. The distance between the devices, about once per second, from the
///    sound beacons. It tells how far the watch is, not in which direction.
/// 2. Each move of a device from a rest to a rest, from its motion sensors
///    (`StrokeTracker`): the way that it went, with the time of each point.
///
/// One move with the distance before it and after it leaves two places for
/// the watch, one on each side of the line of the move. A second move in a
/// different direction leaves one. A distance in the middle of a move
/// belongs to a point of the way, so one move gives more than two
/// conditions, and a way with a bend can leave one place alone.
///
/// A beacon has a chirp that goes up and a chirp that goes down. While the
/// distance changes, the two chirps show distances that are wrong in
/// opposite directions (the Doppler effect). The size of that error is the
/// speed at which the distance changes, and the way of the move tells what
/// that speed is for each possible place. So the error is one more
/// condition for the place.
///
/// The tracker keeps many guesses of the place (a particle filter). A move
/// shifts each guess, each with a slightly different error of the move. A
/// distance keeps the guesses that fit it. The spread of the guesses shows
/// how sure the result is.
///
/// The compass of a watch is often wrong: some bands hold a magnet. So the
/// watch can give its moves in its own frame, which turns only as its
/// gyroscope says. How far that frame is turned against true north is then
/// one more unknown value of each guess. A move of the iPhone, which has a
/// direction against true north, or a compass of the watch that can be
/// trusted, tells what the turn is. Before that, each direction of the
/// watch fits the values as well as each other, and there is no result.
///
/// The devices are seldom at the same height, and a hand moves up and down
/// too. So each guess has a height: how far the watch is above the iPhone.
/// A move up or down changes the distance as the height of the guess says.
///
/// The values do not come in the order of their times: a distance comes
/// about 1.5 seconds late, and a move comes when it ended. So each device
/// tells with each beacon how many moves it reported and whether it moves
/// now. A beacon waits until the moves that it needs are there.
struct PairTracker {
    struct Place {
        /// Compass bearing from the iPhone to the watch in degrees.
        var bearing: Double
        /// Meters, in a straight line.
        var distance: Double
        /// Meters. How far the watch is above the iPhone.
        var height = 0.0
        /// Degrees. How far the guesses lie apart. A small value is a sure
        /// result, and a value near 80 or more is no result.
        var spread: Double
    }

    /// The distance from one chirp of a beacon exchange. The iPhone plays
    /// the chirp, and the watch plays the same chirp a little later.
    struct Chirp {
        /// Seconds on the clock of the iPhone when the chirp of the iPhone
        /// went to the watch.
        var out: Double
        /// Seconds when the chirp of the watch came back to the iPhone.
        var back: Double
        /// Meters. The distance that this chirp shows.
        var meters: Double
        /// Meters of error for each m/s at which the distance grows. It is
        /// above zero for a chirp that goes up and below zero for a chirp
        /// that goes down.
        var doppler: Double
    }

    /// What a device knows of its own moves at one time.
    struct Status {
        /// The number of the last move that the device reported.
        var count = 0
        /// Seconds on the clock of the iPhone at the start of the move that
        /// did not end yet, or `nil` at rest.
        var movingSince: Double?
    }

    static let count = 1500
    /// Meters. Error of one distance from the beacons at rest.
    static let distanceError = 0.08
    /// Meters. Error of the distance from one chirp in the middle of a
    /// move. It is larger, because the way of the move has errors too.
    static let moveError = 0.10
    /// Meters. The two chirps of a beacon at rest agree this well.
    static let restAgreement = 0.05
    /// Part of the length of a move that can be wrong.
    static let lengthError = 0.25
    /// Meters. Error of the place of each guess after a move.
    static let moveNoise = 0.01
    /// Distances at rest that count after each move. More of them tell
    /// nothing new, and each one would let the guesses wander a little.
    static let distancesAfterMove = 5
    /// Meters. New guesses lie this far from the guess that they come from.
    static let roughness = 0.005
    /// A distance fits when this part of the guesses agrees with it.
    static let minFit = 0.05
    /// Distances in a row that do not fit, after which the devices moved in
    /// a way that the sensors did not see.
    static let misses = 3
    /// Meters in a second. Spread of the guesses for a motion without rests.
    static let lostSpeed = 0.15
    static let maxLostSpread = 0.6
    /// Seconds. The speed at one time is the change of the distance from
    /// this long before to this long after.
    static let speedStep = 0.03
    /// Seconds. The way of a move is kept this long after its end, for the
    /// beacons that come late.
    static let keepTime = 10.0
    /// Seconds. A beacon waits this long for the moves that it needs.
    static let waitTime = 8.0
    /// Meters. Spread of the guesses when the report of a move did not come.
    static let missedMoveSpread = 0.3
    /// Meters. Before a move up or down tells more, the watch is this far
    /// above or below the iPhone.
    static let heightSpread = 0.25
    /// Degrees. Error of the direction of one move in the own frame of the
    /// watch, without the turn of the frame.
    static let ownDirectionError = 5.0
    /// Degrees. The gyroscope drifts, so the turn of the frame of the watch
    /// changes by about this much from one move to the next.
    static let frameDrift = 0.5
    /// Degrees. The turn of the frame of a new guess lies this far from the
    /// guess that it comes from.
    static let frameRoughness = 1.0
    /// Seconds. The compass of the watch counts one time in this long. Its
    /// error stays the same from one move to the next, so more values of it
    /// tell nothing new.
    static let hintTime = 20.0
    /// The error of a later value of the compass of the watch is this many
    /// times the error of the first.
    static let laterHint = 4.0
    /// Guesses that must agree with a distance after the guesses were
    /// spread out. Fewer of them can not stand for all places at that
    /// distance, and the result would look sure by chance.
    static let minGuesses = Double(count) / 10

    /// The place of each guess without the moves in `moves`.
    private var east: [Double] = []
    private var north: [Double] = []
    /// Meters. The watch above the iPhone, for each guess.
    private var height: [Double] = []
    private var weight: [Double] = []
    /// Radians, clockwise. The turn of the own frame of the watch against
    /// true north for each guess.
    private var frame: [Double] = []
    /// `true` after a value that has a direction against true north: a
    /// move of the iPhone, or the compass of the watch.
    private var hasNorth = false
    private var lastHint: Double?
    /// The turn of the frame that the user gave before the first distance:
    /// degrees and its error.
    private var givenFrame: (turn: Double, error: Double)?
    /// The number of the own frame of the newest move of the watch.
    private var lastFrame: Int?
    private var missCount = 0
    /// `true` from a motion that no sensor measured to the next distance at
    /// rest. The guesses are spread out, and few of them agree with a distance.
    private var isWide = false
    /// Meters. The distance before the guesses were spread out.
    private var distanceBefore = 0.0
    /// Distances at rest that still count, see `distancesAfterMove`.
    private var open = PairTracker.distancesAfterMove
    private var seed: UInt64

    /// A move with its way. Each guess has its own error of the move.
    private struct Move {
        /// Seconds on the clock of the iPhone.
        var start: Double
        var path: [PathPoint]
        /// The turn and the length error of each guess, as the two parts of
        /// one rotation with a scale. They also hold the direction: a move
        /// of the iPhone shifts the place of the watch the other way.
        var cosine: [Double]
        var sine: [Double]
        /// 1 for a move of the watch, -1 for a move of the iPhone.
        var sign = 1.0
        /// `true` for a move in the own frame of the watch.
        var isOwn = false

        var end: Double { start + (path.last?.time ?? 0) }

        /// How far the device was from the start of the move at `time`.
        func offset(at time: Double) -> (north: Double, east: Double, up: Double) {
            let seconds = time - start
            guard seconds > 0, let last = path.last else { return (0, 0, 0) }
            guard seconds < last.time else { return (last.north, last.east, last.up) }
            var before = PathPoint(time: 0, north: 0, east: 0)
            for point in path {
                if point.time >= seconds {
                    let part = point.time > before.time ? (seconds - before.time) / (point.time - before.time) : 1
                    return (before.north + (point.north - before.north) * part, before.east + (point.east - before.east) * part,
                            before.up + (point.up - before.up) * part)
                }
                before = point
            }
            return (last.north, last.east, last.up)
        }

        /// The part of a move up that guess `index` takes: the error of the
        /// length of the move, and the direction for the device.
        func rise(_ index: Int) -> Double {
            (cosine[index] * cosine[index] + sine[index] * sine[index]).squareRoot() * sign
        }
    }
    private var moves: [Move] = []
    /// End of the newest move that is not in `moves` any more.
    private var foldedUntil = -Double.infinity
    /// Times of the motions that had no measure.
    private var lostSpans: [(start: Double, end: Double)] = []

    private struct Waiting {
        var chirps: [Chirp]
        var isClean: Bool
        /// For the iPhone (0) and the watch (1).
        var status: [Status]
        var arrival: Double
    }
    private var waiting: [Waiting] = []
    /// The newest status of the iPhone (0) and the watch (1).
    private var latest = [Status(), Status()]
    /// The number of the newest move that came from each device.
    private var received = [0, 0]
    /// Lines for the log, see `takeNotes`.
    private var notes: [String] = []

    /// - Parameter seed: Start of the random numbers. The same seed gives
    ///   the same result, for the tests.
    init(seed: UInt64 = 0x9E3779B97F4A7C15) {
        self.seed = seed
    }

    /// `nil` before the first distance.
    var place: Place? {
        guard !east.isEmpty else { return nil }
        let places = places(at: .infinity)
        var sine = 0.0, cosine = 0.0, distance = 0.0, rise = 0.0
        for index in east.indices {
            let size = (places.east[index] * places.east[index] + places.north[index] * places.north[index]).squareRoot()
            distance += weight[index] * (size * size + places.height[index] * places.height[index]).squareRoot()
            rise += weight[index] * places.height[index]
            guard size > 0 else { continue }
            sine += weight[index] * places.east[index] / size
            cosine += weight[index] * places.north[index] / size
        }
        let length = min((sine * sine + cosine * cosine).squareRoot(), 1)
        let bearing = atan2(sine, cosine) * 180 / .pi
        var spread = length > 1e-9 ? min((-2 * log(length)).squareRoot() * 180 / .pi, 180) : 180
        // Nothing told where north is, so the direction is not known.
        if !hasNorth { spread = 180 }
        // After a motion without a measure the guesses lie far apart, and
        // their mean distance is too large. The distance from before the
        // motion stays until a beacon gives a new one.
        if isWide { distance = distanceBefore }
        return Place(bearing: (bearing + 360).truncatingRemainder(dividingBy: 360), distance: distance, height: rise, spread: spread)
    }

    /// The turn of the own frame of the watch against true north in degrees,
    /// clockwise, and how far the guesses lie apart. `nil` before a value
    /// with a direction against true north.
    var frameTurn: (degrees: Double, spread: Double)? {
        guard hasNorth, frame.count == weight.count, !frame.isEmpty else { return nil }
        var sine = 0.0, cosine = 0.0
        for index in frame.indices {
            sine += weight[index] * sin(frame[index])
            cosine += weight[index] * cos(frame[index])
        }
        let length = min((sine * sine + cosine * cosine).squareRoot(), 1)
        let spread = length > 1e-9 ? min((-2 * log(length)).squareRoot() * 180 / .pi, 180) : 180
        return ((atan2(sine, cosine) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360), spread)
    }

    /// What the tracker did since the last call, for the log.
    mutating func takeNotes() -> [String] {
        defer { notes = [] }
        return notes
    }

    /// The chirps of one beacon exchange.
    ///
    /// - Parameters:
    ///   - chirps: One value for each chirp that both devices heard.
    ///   - isClean: `true` when the beacon passed the checks for devices at
    ///     rest (no echo). Only such a beacon counts at rest.
    ///   - watch, phone: What each device knew of its moves at a time after
    ///     the beacon.
    ///   - now: Seconds on the clock of the iPhone.
    mutating func addBeacon(_ chirps: [Chirp], isClean: Bool, watch: Status, phone: Status, now: Double) {
        guard !chirps.isEmpty else { return }
        latest = [phone, watch]
        waiting.append(Waiting(chirps: chirps, isClean: isClean, status: latest, arrival: now))
        process(now: now)
    }

    /// One distance between devices at rest, without the times. For the
    /// tests and for a source of distances that has no chirps.
    mutating func addDistance(_ distance: Double) {
        guard distance > 0 else { return }
        use([Chirp(out: .infinity, back: .infinity, meters: distance, doppler: 0)], isClean: true)
    }

    /// The turn of the own frame of the watch against true north from a
    /// source that does not use the compass of the watch: the user held
    /// the watch in a known direction.
    ///
    /// - Parameters:
    ///   - turn: Degrees, clockwise.
    ///   - error: Degrees. How wrong `turn` can be.
    ///   - frameID: The number of the own frame, see `addMove`.
    mutating func addFrameHint(turn: Double, error: Double, frameID: Int, now: Double) {
        if let lastFrame, lastFrame != frameID, !frame.isEmpty {
            for index in frame.indices { frame[index] = uniform() * 2 * .pi }
            notes.append("the frame of the watch started again")
        }
        lastFrame = frameID
        let sigma = max(error, 1) * .pi / 180
        guard !frame.isEmpty else {
            // No place yet: the first guesses start with this turn.
            givenFrame = (turn, error)
            return
        }
        if !hasNorth {
            // Nothing told where north is, so each guess can turn around
            // the iPhone with its frame and its moves. Each guess turns to
            // a frame near the given one. No guess is lost.
            for index in frame.indices {
                let target = turn * .pi / 180 + normal() * sigma
                turnGuess(index, by: target - frame[index])
            }
        } else {
            var sum = 0.0
            for index in weight.indices {
                let difference = Self.wrap(frame[index] - turn * .pi / 180)
                weight[index] *= exp(-difference * difference / (2 * sigma * sigma))
                sum += weight[index]
            }
            if sum > 1e-12 {
                for index in weight.indices { weight[index] /= sum }
                resampleIfNeeded()
            } else {
                // No guess is near the given turn: the frames start there.
                for index in frame.indices { frame[index] = turn * .pi / 180 + normal() * sigma }
            }
        }
        hasNorth = true
        lastHint = now
        notes.append(String(format: "the frame of the watch is set to a turn of %.0f", turn))
    }

    /// Turns one guess around the iPhone: its place, its frame and its
    /// moves in the own frame. A move against true north does not turn.
    private mutating func turnGuess(_ index: Int, by angle: Double) {
        let cosine = cos(angle), sine = sin(angle)
        (north[index], east[index]) = (north[index] * cosine - east[index] * sine, east[index] * cosine + north[index] * sine)
        frame[index] += angle
        for number in moves.indices where moves[number].isOwn {
            let (oldCosine, oldSine) = (moves[number].cosine[index], moves[number].sine[index])
            moves[number].cosine[index] = oldCosine * cosine - oldSine * sine
            moves[number].sine[index] = oldSine * cosine + oldCosine * sine
        }
    }

    /// One move of a device from a rest to a rest.
    ///
    /// - Parameters:
    ///   - number: The number of the move from the device, see `Status`.
    ///   - start: Seconds on the clock of the iPhone at the start.
    ///   - path: The way of the move against true north. The last point is
    ///     the end of the move.
    ///   - directionError: Degrees. How wrong the direction can be. It is
    ///     large when the compass of the device is not sure. With
    ///     `ownFrame` it is the error of `northHint`.
    ///   - isWatch: `true` for a move of the watch, `false` for the iPhone.
    ///   - ownFrame: `true` when the way of a move of the watch is in the
    ///     own frame of the watch and not against true north.
    ///   - northHint: Degrees, clockwise. The turn of the own frame against
    ///     true north as the compass of the watch shows it, or `nil` when
    ///     that compass can not be trusted.
    ///   - frameID: The number of the own frame. The watch gives a new
    ///     number when its frame starts again, for example with the app.
    mutating func addMove(number: Int, start: Double, path: [PathPoint], directionError: Double, isWatch: Bool, now: Double,
                          ownFrame: Bool = false, northHint: Double? = nil, frameID: Int = 0) {
        let isOwn = isWatch && ownFrame
        if isOwn {
            // A new frame: what the guesses know of the old frame is void.
            if let lastFrame, lastFrame != frameID, !frame.isEmpty {
                for index in frame.indices { frame[index] = uniform() * 2 * .pi }
                lastHint = nil
                notes.append("the frame of the watch started again")
            }
            lastFrame = frameID
        }
        received[isWatch ? 1 : 0] = number
        defer { process(now: now) }
        guard !east.isEmpty, !path.isEmpty else { return }
        if isOwn {
            if let northHint, lastHint.map({ !now.isFinite || now - $0 >= Self.hintTime }) ?? true {
                // The compass of the watch: the guesses with a turn near it
                // count more. The first value counts in full. A later value
                // has mostly the same error as the first, so it counts
                // little: it only holds the turn against the slow drift of
                // the gyroscope.
                let error = max(directionError, 1) * (lastHint == nil ? 1 : Self.laterHint) * .pi / 180
                var sum = 0.0
                for index in weight.indices {
                    let difference = Self.wrap(frame[index] - northHint * .pi / 180)
                    weight[index] *= exp(-difference * difference / (2 * error * error))
                    sum += weight[index]
                }
                if sum > 0 {
                    for index in weight.indices { weight[index] /= sum }
                    hasNorth = true
                    lastHint = now
                    resampleIfNeeded()
                }
            }
        } else {
            hasNorth = true
        }
        // The place is the watch as the iPhone sees it. A move of the iPhone
        // shifts it the other way.
        let sign = isWatch ? 1.0 : -1.0
        var move = Move(start: start, path: path, cosine: [], sine: [], sign: sign, isOwn: isOwn)
        move.cosine.reserveCapacity(Self.count)
        move.sine.reserveCapacity(Self.count)
        for index in east.indices {
            var turn = normal() * directionError * .pi / 180
            if isOwn {
                frame[index] += normal() * Self.frameDrift * .pi / 180
                turn = frame[index] + normal() * Self.ownDirectionError * .pi / 180
            }
            let scale = max(1 + normal() * Self.lengthError, 0.2) * sign
            move.cosine.append(cos(turn) * scale)
            move.sine.append(sin(turn) * scale)
            east[index] += normal() * Self.moveNoise
            north[index] += normal() * Self.moveNoise
            height[index] += normal() * Self.moveNoise
        }
        moves.append(move)
        open = Self.distancesAfterMove
    }

    /// A move from a rest to a rest without the times, for the tests.
    mutating func addMove(north moveNorth: Double, east moveEast: Double, up moveUp: Double = 0, directionError: Double, isWatch: Bool,
                          ownFrame: Bool = false, northHint: Double? = nil) {
        let device = isWatch ? 1 : 0
        addMove(number: received[device] + 1, start: -.infinity, path: [PathPoint(time: 0, north: moveNorth, east: moveEast, up: moveUp)],
                directionError: directionError, isWatch: isWatch, now: -.infinity, ownFrame: ownFrame, northHint: northHint)
        fold(before: .infinity)
    }

    /// A device moved for `seconds` without a rest, so the sensors could not
    /// measure the move.
    ///
    /// - Parameter start: Seconds on the clock of the iPhone, or `nil` when
    ///   the time is not known.
    mutating func addLostMotion(number: Int? = nil, start: Double? = nil, seconds: Double, isWatch: Bool = true, now: Double = -.infinity) {
        if let number { received[isWatch ? 1 : 0] = number }
        defer { process(now: now) }
        guard !east.isEmpty else { return }
        widen(min(Self.lostSpeed * seconds, Self.maxLostSpread))
        if let start { lostSpans.append((start, start + seconds)) }
        open = Self.distancesAfterMove
    }

    // MARK: - Order of the values

    /// Uses each beacon that has all the moves that it needs.
    private mutating func process(now: Double) {
        var kept: [Waiting] = []
        for item in waiting {
            let last = item.chirps.map { $0.back }.max() ?? 0
            let blocked = (0..<2).filter { !isComplete(device: $0, status: item.status[$0], until: last) }
            if blocked.isEmpty {
                use(item.chirps, isClean: item.isClean)
            } else if now - item.arrival > Self.waitTime {
                // The report of a move did not come. The place is less sure.
                for device in blocked where received[device] < item.status[device].count {
                    received[device] = latest[device].count
                    if !east.isEmpty {
                        widen(Self.missedMoveSpread)
                        open = Self.distancesAfterMove
                    }
                    notes.append("no report of a move of the \(device == 1 ? "watch" : "iPhone")")
                }
            } else {
                kept.append(item)
            }
        }
        waiting = kept
        fold(before: now - Self.keepTime)
        lostSpans.removeAll { now - $0.end > 3 * Self.keepTime }
    }

    /// `true` when all moves of the device up to the time `until` are here.
    private func isComplete(device: Int, status: Status, until: Double) -> Bool {
        // The moves that ended before the status.
        guard received[device] >= status.count else { return false }
        // A move that did not end at the time of the status.
        guard let since = status.movingSince, since <= until else { return true }
        if received[device] > status.count { return true }
        // The device does not move any more, or it started a new move, and
        // no report came: the move was too small to measure.
        return latest[device].count == status.count && latest[device].movingSince != since
    }

    /// Takes the moves that ended before `time` into the places.
    private mutating func fold(before time: Double) {
        guard moves.contains(where: { $0.end < time }) else { return }
        for move in moves where move.end < time {
            let end = move.offset(at: .infinity)
            for index in east.indices {
                east[index] += end.east * move.cosine[index] + end.north * move.sine[index]
                north[index] += end.north * move.cosine[index] - end.east * move.sine[index]
                height[index] += end.up * move.rise(index)
            }
            foldedUntil = max(foldedUntil, move.end)
        }
        moves.removeAll { $0.end < time }
    }

    // MARK: - The guesses

    /// The place of each guess at one time.
    private func places(at time: Double) -> (east: [Double], north: [Double], height: [Double]) {
        var resultEast = east, resultNorth = north, resultHeight = height
        for move in moves {
            let offset = move.offset(at: time)
            guard offset.north != 0 || offset.east != 0 || offset.up != 0 else { continue }
            for index in resultEast.indices {
                resultEast[index] += offset.east * move.cosine[index] + offset.north * move.sine[index]
                resultNorth[index] += offset.north * move.cosine[index] - offset.east * move.sine[index]
                resultHeight[index] += offset.up * move.rise(index)
            }
        }
        return (resultEast, resultNorth, resultHeight)
    }

    /// The distance of each guess from the iPhone at one time.
    private func ranges(at time: Double) -> [Double] {
        let places = places(at: time)
        return places.east.indices.map {
            (places.east[$0] * places.east[$0] + places.north[$0] * places.north[$0] + places.height[$0] * places.height[$0]).squareRoot()
        }
    }

    /// What each guess expects for the chirp. `isMoving`: a device moved
    /// during the beacon, so the speed has a part in the value.
    private func expected(_ chirp: Chirp, isMoving: Bool) -> [Double] {
        let out = ranges(at: chirp.out), back = ranges(at: chirp.back)
        var result = out.indices.map { (out[$0] + back[$0]) / 2 }
        guard isMoving, chirp.doppler != 0 else { return result }
        let step = Self.speedStep
        for time in [chirp.out, chirp.back] {
            let before = ranges(at: time - step), after = ranges(at: time + step)
            for index in result.indices {
                result[index] += chirp.doppler * (after[index] - before[index]) / (2 * step) / 2
            }
        }
        return result
    }

    /// The speed at which the distance grows, as the two chirps of one
    /// beacon show it: meters in a second. `nil` without two chirps that
    /// go in opposite directions.
    static func speed(of chirps: [Chirp]) -> Double? {
        guard chirps.count == 2 else { return nil }
        // The second chirp is later, so the distance changed by then.
        let factor = chirps[0].doppler - chirps[1].doppler - (chirps[1].out - chirps[0].out)
        guard abs(factor) > 0.1, factor.isFinite else { return nil }
        return (chirps[0].meters - chirps[1].meters) / factor
    }

    /// The speed that the guesses expect for the beacon, from the ways of
    /// the moves: the mean of all guesses and of the two directions.
    private func expectedSpeed(_ chirps: [Chirp]) -> Double {
        let step = Self.speedStep
        var sum = 0.0
        var count = 0.0
        for chirp in chirps {
            for time in [chirp.out, chirp.back] {
                let before = ranges(at: time - step), after = ranges(at: time + step)
                for index in weight.indices { sum += weight[index] * (after[index] - before[index]) / (2 * step) }
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }

    /// Weights the guesses with the chirps of one beacon.
    private mutating func use(_ chirps: [Chirp], isClean: Bool) {
        let first = chirps.map { $0.out }.min() ?? 0, last = chirps.map { $0.back }.max() ?? 0
        let mean = chirps.reduce(0) { $0 + $1.meters } / Double(chirps.count)
        let isMoving = moves.contains { $0.start < last && $0.end > first }
        // The way of an old move is not here any more.
        guard first >= foldedUntil || first == .infinity else { return }
        // The place during a motion without a measure is not known.
        guard !lostSpans.contains(where: { $0.start < last && $0.end > first }) else { return }
        if !isMoving {
            // At rest the chirps must agree. If not, a device moved in a
            // way that the sensors did not see, or an echo came in.
            let values = chirps.map { $0.meters }
            guard isClean, mean > 0, (values.max() ?? 0) - (values.min() ?? 0) <= Self.restAgreement else { return }
        }
        if east.isEmpty {
            guard !isMoving else { return }
            // The watch is somewhere on a ball around the iPhone, most
            // likely near the height of the iPhone.
            for _ in 0..<Self.count {
                let angle = uniform() * 2 * .pi
                let radius = max(mean + normal() * Self.distanceError, 0.02)
                let rise = max(min(normal() * Self.heightSpread, 0.95 * radius), -0.95 * radius)
                let level = (radius * radius - rise * rise).squareRoot()
                east.append(level * sin(angle))
                north.append(level * cos(angle))
                height.append(rise)
            }
            weight = [Double](repeating: 1 / Double(Self.count), count: Self.count)
            // A new start of the place keeps what is known of the frame.
            if frame.count != Self.count {
                frame = (0..<Self.count).map { _ in uniform() * 2 * .pi }
                if let givenFrame {
                    frame = (0..<Self.count).map { _ in (givenFrame.turn + normal() * givenFrame.error) * .pi / 180 }
                    hasNorth = true
                    self.givenFrame = nil
                }
            }
            return
        }
        // The errors of the chirps of one beacon are not independent, so
        // all of them together count as one value.
        let error = (isMoving ? Self.moveError : Self.distanceError) * Double(chirps.count).squareRoot()
        func likelihoods() -> [Double] {
            var sum = [Double](repeating: 0, count: east.count)
            for chirp in chirps {
                let values = expected(chirp, isMoving: isMoving)
                for index in sum.indices {
                    let difference = values[index] - chirp.meters
                    sum[index] += difference * difference
                }
            }
            return sum.map { exp(-$0 / (2 * error * error)) }
        }
        var fits = likelihoods()
        var fit = zip(weight, fits).reduce(0) { $0 + $1.0 * $1.1 }
        if isMoving {
            // A beacon in a move that fits no guess: the way of the move is
            // not good enough. The distances at rest decide.
            guard fit >= Self.minFit else {
                notes.append(String(format: "beacon in a move does not fit (%.2f)", fit))
                return
            }
            for index in weight.indices { weight[index] *= fits[index] / fit }
            resampleIfNeeded()
            // The speed from the two chirps against the speed from the sum
            // of the acceleration: a check of the way of the move.
            let speeds = Self.speed(of: chirps).map { String(format: ", speed %+.2f m/s, the guesses expect %+.2f", $0, expectedSpeed(chirps)) } ?? ""
            notes.append(String(format: "beacon in a move used: %@ m%@", chirps.map { String(format: "%.2f", $0.meters) }.joined(separator: " "), speeds))
            return
        }
        if fit < Self.minFit, !isWide {
            // One distance that does not fit can be an error. Some in a row
            // are a motion that no sensor saw.
            missCount += 1
            guard missCount >= Self.misses else { return }
            let ranges = ranges(at: .infinity)
            let middle = zip(weight, ranges).reduce(0) { $0 + $1.0 * $1.1 }
            widen(max(abs(mean - middle), Self.distanceError))
            open = Self.distancesAfterMove
            fits = likelihoods()
            fit = zip(weight, fits).reduce(0) { $0 + $1.0 * $1.1 }
        }
        missCount = 0
        if isWide {
            isWide = false
            // How many guesses agree with the distance.
            var squares = 0.0
            for index in weight.indices { squares += weight[index] * fits[index] * weight[index] * fits[index] }
            if squares <= 0 || fit * fit / squares < Self.minGuesses {
                // Too few. Each of them would get many copies, and the copies
                // would look like a sure place. All guesses go to the new
                // distance. Each one keeps its direction from the iPhone.
                moveGuesses(to: mean)
                open -= 1
                return
            }
        }
        guard open > 0 else { return }
        open -= 1
        for index in weight.indices { weight[index] *= fits[index] / fit }
        resampleIfNeeded()
    }

    /// Spreads the guesses out for a motion that no sensor measured.
    private mutating func widen(_ meters: Double) {
        if !isWide { distanceBefore = place?.distance ?? 0 }
        isWide = true
        spreadOut(meters)
    }

    /// Moves each guess along its direction from the iPhone to `meters`.
    private mutating func moveGuesses(to meters: Double) {
        let places = places(at: .infinity)
        for index in east.indices {
            let target = max(meters + normal() * Self.distanceError, 0.02)
            var direction = (east: places.east[index], north: places.north[index], up: places.height[index])
            var size = (direction.east * direction.east + direction.north * direction.north + direction.up * direction.up).squareRoot()
            if size < 1e-6 {
                let angle = uniform() * 2 * .pi
                direction = (sin(angle), cos(angle), 0)
                size = 1
            }
            // The moves in `moves` stay as they are: only the place
            // without them changes.
            east[index] += direction.east * target / size - places.east[index]
            north[index] += direction.north * target / size - places.north[index]
            height[index] += direction.up * target / size - places.height[index]
        }
    }

    private mutating func spreadOut(_ meters: Double) {
        for index in east.indices {
            east[index] += normal() * meters
            north[index] += normal() * meters
            height[index] += normal() * meters
        }
    }

    /// Makes new guesses from the guesses with a large weight, when few
    /// guesses carry most of the weight.
    private mutating func resampleIfNeeded() {
        let effective = 1 / weight.reduce(0) { $0 + $1 * $1 }
        guard effective < Double(Self.count) / 2 else { return }
        var picks: [Int] = []
        picks.reserveCapacity(Self.count)
        let step = 1 / Double(Self.count)
        var target = uniform() * step
        var sum = weight[0]
        var index = 0
        for _ in 0..<Self.count {
            while sum < target, index < Self.count - 1 {
                index += 1
                sum += weight[index]
            }
            picks.append(index)
            target += step
        }
        east = picks.map { east[$0] + normal() * Self.roughness }
        north = picks.map { north[$0] + normal() * Self.roughness }
        height = picks.map { height[$0] + normal() * Self.roughness }
        frame = picks.map { frame[$0] + normal() * Self.frameRoughness * .pi / 180 }
        // The error of each move goes with its guess.
        for number in moves.indices {
            moves[number].cosine = picks.map { moves[number].cosine[$0] }
            moves[number].sine = picks.map { moves[number].sine[$0] }
        }
        weight = [Double](repeating: step, count: Self.count)
        if !hasNorth {
            // Nothing told where north is. A guess that is turned around
            // the iPhone, with its frame and its moves, fits all values as
            // well as before. Each guess gets such a turn by chance. Without
            // it the guesses would gather at one direction by chance alone
            // after many rounds, and that would look like a result.
            for index in east.indices { turnGuess(index, by: uniform() * 2 * .pi) }
        }
    }

    /// An angle in radians between -pi and pi.
    private static func wrap(_ angle: Double) -> Double {
        var result = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if result > .pi { result -= 2 * .pi }
        if result < -.pi { result += 2 * .pi }
        return result
    }

    // Random numbers: xorshift, so a test gives the same result each time.
    private mutating func uniform() -> Double {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return Double(seed >> 11) / Double(1 << 53)
    }

    /// A value from the normal distribution with mean 0 and spread 1.
    private mutating func normal() -> Double {
        let a = max(uniform(), 1e-12)
        let b = uniform()
        return (-2 * log(a)).squareRoot() * cos(2 * .pi * b)
    }
}

/// Tells the two mirror places of a sound apart over time.
///
/// Two microphones give two bearings for a sound, one on each side of the
/// line between them. When that line turns, the true bearing stays and the
/// mirror bearing moves. The map remembers the bearings of the last sounds.
/// A place that many sounds point to is a real source, and a later sound
/// from that place is known at once. The mirror bearings of the sounds from
/// a known place are then taken out of the map.
///
/// The map can be wrong when the mirror bearing of a new source falls on
/// the place of a known source by chance.
struct BearingMap {
    /// Seconds in which the weight of a sound falls to about a third.
    static let decayTime = 30.0
    /// Seconds after which a sound leaves the map.
    static let keepTime = 90.0
    /// Degrees. Bearings this near to each other are the same place.
    static let reach = 10.0
    /// The weight at the stronger place must be this many times the weight
    /// at the weaker place, and at least `minCount` sounds.
    static let minRatio = 2.5
    static let minCount = 3.0

    private struct Sound {
        var time: Double
        /// The bearings of the sound that can still be the real one.
        var bearings: [Double]
    }
    private var sounds: [Sound] = []

    /// Adds the two bearings of one sound and returns the real one, or `nil`
    /// when the map cannot tell.
    ///
    /// - Parameters:
    ///   - bearings: The two compass bearings in degrees.
    ///   - time: Seconds.
    mutating func add(_ bearings: (Double, Double), time: Double) -> Double? {
        sounds.removeAll { time - $0.time > Self.keepTime }
        // The sounds before this one decide. A sound cannot vote for itself.
        let first = weight(near: bearings.0, at: time), second = weight(near: bearings.1, at: time)
        var real: Double?
        // Bearings that lie together are one place, not two.
        if Self.gap(bearings.0, bearings.1) > 2 * Self.reach {
            if first >= Self.minCount, first >= Self.minRatio * second { real = bearings.0 }
            if second >= Self.minCount, second >= Self.minRatio * first { real = bearings.1 }
        }
        guard let real else {
            sounds.append(Sound(time: time, bearings: [bearings.0, bearings.1]))
            return nil
        }
        sounds.append(Sound(time: time, bearings: [real]))
        // An older sound with one bearing at this place came from here. Its
        // other bearing was the mirror.
        for index in sounds.indices where sounds[index].bearings.count == 2 {
            let near = sounds[index].bearings.filter { Self.gap($0, real) <= Self.reach }
            if near.count == 1 { sounds[index].bearings = near }
        }
        return real
    }

    private func weight(near bearing: Double, at time: Double) -> Double {
        sounds.reduce(0) { sum, sound in
            sound.bearings.contains { Self.gap($0, bearing) <= Self.reach } ? sum + exp(-(time - sound.time) / Self.decayTime) : sum
        }
    }

    private static func gap(_ a: Double, _ b: Double) -> Double {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }
}
