import Foundation

/// Finds the place of the watch in the mode without beacons. It collects
/// the two measures of each sound that both devices heard and runs
/// `SelfCalibration` on them from time to time.
///
/// Each device measures its moves from a rest to a rest with its motion
/// sensors. A measured move shifts the place by a known way, so the sounds
/// from before the move stay in use. A motion that the sensors could not
/// measure starts a new place. The clock difference of the last sure
/// answer stays: a motion changes the place of the watch, not the clocks.
/// With it, a few new sounds give the new place. The sides of the sources
/// of sound stay too, in `SourceTracks`.
final class WatchPlace {
    /// The progress of the calculation, for the screen and the record.
    struct State {
        /// The sounds in use.
        var sounds = 0
        /// The sounds left out because the match between the devices was weak.
        var weak = 0
        /// The sounds left out because they were too quiet at the iPhone
        /// for a time between its two channels.
        var quiet = 0
        /// The groups of sounds with different angles from the long axis.
        var groups = 0
        /// The share of the belief near the best place or its mirror image.
        var belief = 0.0
        /// `SelfCalibration.Solution.spread` and `groupSpread`.
        var spread = 1.0
        var groupSpread = 0.0
        /// Meters from the iPhone to the watch. `nil` before the first answer.
        var reach: Double?
        /// Degrees between the top end of the iPhone and the watch. Sounds
        /// do not tell the left side from the right side.
        var fromTop: Double?
        var isSure = false
        /// Meters. The UWB distance in use. `nil` with sounds alone.
        var knownReach: Double?
        /// Parts per million. The change of the clock difference.
        var drift: Double?
        /// Seconds that the last calculation took.
        var cost = 0.0
        /// The number of new starts after a motion that no sensor measured.
        var restarts = 0
        /// The measured moves that the answer uses.
        var moves = 0
        /// `true` when the watch is left of the top end, seen from above.
        /// `nil` when the sounds fit both sides.
        var isLeft: Bool?
        /// Compass bearing of the top end of the iPhone at the newest
        /// sound, in degrees.
        var top: Double?
        /// `true` when the answer uses the clock difference of the sure
        /// answer from before the last new start.
        var usesOldClock = false
        /// `true` when the place is not sure but good enough to tell which
        /// of the two mirror bearings of a sound is more likely.
        var isLikely = false
        /// `true` when a clock difference from before the last motion
        /// without a measure is in store.
        var hasOldClock = false
        /// The name of the still part of the newest sound. See `part`.
        var part = ""
        /// `true` when `isLeft` comes from sources of sound with a known
        /// side, against the side of the wrist.
        var isSideFromSources = false
        /// `true` when `isLeft` is not a measure: it is the side of the
        /// wrist that wears the watch. The sounds fit both sides the same
        /// until a device moves, so the screen shows the usual side.
        var isSideAssumed = false
    }

    /// The lowest score of the match between the devices that counts. A
    /// weak match gives a stereo time that is noise.
    static let minScore = 0.2
    static let minSounds = 8
    /// The sounds that a calculation with the old clock difference needs.
    static let minSoundsWithClock = 3
    /// From this many sounds the calculation also runs without the old
    /// clock difference. When that answer is sure, it takes over.
    static let soundsForOwnClock = 30
    /// Seconds. The error of the old clock difference at the start, and
    /// how much it grows for each second since the old sounds.
    static let clockError = 0.000_15
    static let clockErrorGrowth = 1e-6
    static let maxSounds = 120
    /// Seconds. Older sounds leave the collection.
    static let keepTime = 180.0
    /// Seconds between two calculations.
    static let gap = 5.0
    static let minBelief = 0.9
    static let minGroups = 4
    /// A place with this belief and this many groups is not sure, but it
    /// tells which of the two mirror bearings of a sound is more likely.
    /// In the simulation such a pick was wrong for 3 to 9 of 100 sounds,
    /// and for 13 to 17 with less belief. These numbers are for five
    /// sources of sound. With two sources a pick for a sound from a new
    /// direction was wrong for 17 to 36 of 100 (`selfcal usual`,
    /// 2026-12-08), and three groups in place of two did not repair that.
    static let likelyBelief = 0.7
    static let likelyGroups = 2

    /// Seconds. A sound waits this long for the report of a move.
    static let waitForMove = 10.0
    /// Degrees between two turns of the watch frame that the calculation tries.
    static let turnStep = 15.0

    private struct Sound {
        var event: SoundEvent
        /// Compass bearing of the top end of the iPhone, in degrees.
        var top: Double
        var uwb: Double?
        /// The counts of the moves of each device before this sound.
        var phone: Int
        var watch: Int
    }

    /// What one move did to the place of the watch as the iPhone sees it.
    /// Meters, x to the east and y to the north.
    private struct Shift {
        var x: Double
        var y: Double
        /// `true` for a way in the own frame of the watch, which is turned
        /// against the frame of the iPhone by an unknown angle.
        var isOwnFrame: Bool
    }

    /// `true`: the calculation knows the places where the watch was sure
    /// before and holds them for more likely than other places. `false`:
    /// each place is as likely as each other one.
    ///
    /// Basis for `false`, 2026-12-08. In the simulation (`selfcal usual`)
    /// a right usual place gave a likely place from about a third fewer
    /// sounds when five sources were around, and a wrong usual place cost
    /// little. But in the one record with a move of the watch
    /// (`recordings/2026-12-08-truth`) the place became likely 37 s
    /// sooner from sounds of two speakers that were 8 degrees apart, and
    /// it then put one speaker on the wrong side: 15 of 26 sounds wrong,
    /// where the calculation without usual places waited and the tracks
    /// of the sources gave 44 right and none wrong.
    /// A trial of 2026-12-08, off: `SelfCalibration.cosineWindow`.
    static var cosineWindow = 0.0
    static var usesUsualPlaces = false
    static let maxUsual = 4
    /// Meters. A sure place this near a usual place takes its position.
    static let sameUsual = 0.10

    /// The lowest share of the belief near one bearing that shows a sound
    /// at one place on the radar. With less, the radar shows both sides.
    static let minBearingBelief = 0.8

    /// Runs on the queue of the calculation.
    var onChange: ((State) -> Void)?
    /// `true` when the watch is on the left wrist. The side of the watch
    /// while the sounds fit both sides. `nil` for no guess.
    var assumedLeft: Bool?
    /// The share of the belief that makes a place sure. The Mac check
    /// can lower it.
    var neededBelief = WatchPlace.minBelief

    /// What the last calculation found, for the directions of new sounds.
    private struct Answer {
        var solution: SelfCalibration.Solution
        var estimator: SelfCalibration
        /// The number of the section for each pair of move counts.
        var sections: [String: Int]
        var isSideMeasured: Bool
        /// `false` for a place that is only likely.
        var isSure: Bool
        /// `true` when no device moved, so the mirror image of the place
        /// fits the sounds as well as the place.
        var isStill: Bool
        /// Radians. The long axis of the first sound.
        var axis: Double
    }
    /// `nil` while the place is not sure and not likely. The lock guards it.
    private var answer: Answer?
    /// The clock difference of the newest sure answer of this collection
    /// that did not use an older one. The lock guards it.
    private var clock: SelfCalibration.KnownLine?
    /// The clock difference from the collection before the last new start.
    /// The sounds of this collection had no part in it. The lock guards it.
    private var oldClock: SelfCalibration.KnownLine?

    /// The places where the watch was sure before: meters from the iPhone
    /// and degrees from its top end, without the side. A new start keeps
    /// them. The lock guards them.
    private var usual: [(reach: Double, fromTop: Double)] = []

    private var sounds: [Sound] = []
    /// The measured moves by their numbers.
    private var phoneShifts: [Int: Shift] = [:]
    private var watchShifts: [Int: Shift] = [:]
    /// The counts of the moves at the place that the answer starts from.
    private var base: (phone: Int, watch: Int)?
    /// Moves up to these numbers are from before the last new start.
    private var floor = (phone: 0, watch: 0)
    /// The number of the own frame of the watch moves in use.
    private var frame: Int?
    private var weak = 0
    private var quiet = 0
    private var restarts = 0
    private var lastSolve = -Double.infinity
    private let lock = NSLock()
    private var isBusy = false
    private let queue = DispatchQueue(label: "watch place", qos: .utility)

    /// Starts the collection again. Runs on the queue of the caller.
    private func restart() {
        guard base != nil || !sounds.isEmpty else { return }
        lock.lock()
        answer = nil
        oldClock = clock ?? oldClock
        clock = nil
        lock.unlock()
        restarts += 1
        base = nil
        sounds.removeAll()
        weak = 0
        quiet = 0
        lock.lock()
        let hasOldClock = oldClock != nil
        lock.unlock()
        onChange?(State(restarts: restarts, hasOldClock: hasOldClock))
    }

    /// Adds one usual place of the watch. Safe on each queue.
    /// - Parameters:
    ///   - reach: Meters from the iPhone.
    ///   - fromTop: Degrees from the top end of the iPhone, on any side.
    func addUsual(reach: Double, fromTop: Double) {
        lock.lock()
        defer { lock.unlock() }
        func x(_ place: (reach: Double, fromTop: Double)) -> Double { place.reach * cos(place.fromTop * .pi / 180) }
        func y(_ place: (reach: Double, fromTop: Double)) -> Double { place.reach * sin(place.fromTop * .pi / 180) }
        let new = (reach: reach, fromTop: abs(fromTop))
        usual.removeAll { hypot(x($0) - x(new), y($0) - y(new)) <= Self.sameUsual }
        usual.append(new)
        if usual.count > Self.maxUsual { usual.removeFirst(usual.count - Self.maxUsual) }
    }

    /// Adds one move of a device. Calls come from the same queue as `add`.
    /// `false`: each move of the watch starts a new place, also when the
    /// motion sensors of the watch measured the move. The clock difference
    /// and the sides of the sources stay.
    ///
    /// Basis, record of 2026-12-08 (`recordings/2026-12-08-truth`): the
    /// wrist went back by about 0.2 m and the watch measured 0.61 m. With
    /// that measure the place after the move was wrong, and 11 of 38
    /// sounds of the Mac went to the wrong side. Without it none of 44
    /// sounds went to the wrong side, and the place was 0.24 m from the
    /// iPhone (the wrist lay at about 0.3 m by eye, no ruler).
    static var usesWatchMeasure = false

    func addMove(_ move: DeviceMove, isWatch: Bool) {
        guard move.lostSeconds == nil, !isWatch || Self.usesWatchMeasure else {
            // The place after this motion is not known from the place before it.
            if isWatch { floor.watch = max(floor.watch, move.number) } else { floor.phone = max(floor.phone, move.number) }
            restart()
            return
        }
        if isWatch {
            if move.isOwnFrame {
                if let frame, frame != move.frameID {
                    // The frame of the watch started again. Its turn is new.
                    floor.watch = max(floor.watch, move.number - 1)
                    restart()
                }
                frame = move.frameID
            }
            watchShifts[move.number] = Shift(x: move.east, y: move.north, isOwnFrame: move.isOwnFrame)
            watchShifts = watchShifts.filter { $0.key > floor.watch }
        } else {
            // A move of the iPhone shifts the watch the other way.
            phoneShifts[move.number] = Shift(x: -move.east, y: -move.north, isOwnFrame: false)
            phoneShifts = phoneShifts.filter { $0.key > floor.phone }
        }
    }

    /// Adds one sound. All calls must come from one queue.
    /// - Parameters:
    ///   - time: Seconds on the watch clock.
    ///   - tau: Seconds. The time on the watch minus the time at the left
    ///     channel of the iPhone.
    ///   - stereo: Seconds between the two channels of the iPhone.
    ///   - top: Compass bearing of the top end of the iPhone, in degrees.
    ///   - phoneMoves: The number of moves that the iPhone reported before
    ///     this sound. `watchMoves` is the same for the watch.
    func add(time: Double, tau: Double, stereo: Double, top: Double, score: Double, uwb: Double?,
             phoneMoves: Int, watchMoves: Int, isMoving: Bool) {
        if phoneMoves < floor.phone || watchMoves < floor.watch {
            // A count that went down: the app of that device started again.
            lock.lock()
            clock = nil
            oldClock = nil
            lock.unlock()
            floor = (min(floor.phone, phoneMoves), min(floor.watch, watchMoves))
            phoneShifts.removeAll()
            watchShifts.removeAll()
            restart()
        }
        guard !isMoving else { return }
        guard score >= Self.minScore else {
            weak += 1
            return
        }
        if base == nil { base = (phoneMoves, watchMoves) }
        let event = Self.event(time: time, tau: tau, stereo: stereo, top: top)
        sounds.append(Sound(event: event, top: top, uwb: uwb, phone: phoneMoves, watch: watchMoves))
        sounds.removeAll { time - $0.event.time > Self.keepTime }
        if sounds.count > Self.maxSounds { sounds.removeFirst(sounds.count - Self.maxSounds) }
        solveIfDue(now: time)
    }

    private static func event(time: Double, tau: Double, stereo: Double, top: Double) -> SoundEvent {
        let cosine = min(max((stereo - StereoBearing.channelOffset) * SelfCalibration.speedOfSound / StereoBearing.baseline, -1), 1)
        // A compass bearing goes clockwise from north. The calculation
        // uses angles that go the other way from east. The middle of the
        // iPhone hears the sound half the stereo time after the left channel.
        return SoundEvent(time: time, cosine: cosine, axis: (90 - top) * .pi / 180, tau: tau - stereo / 2, section: 0)
    }

    /// Counts one sound that was too quiet at the iPhone. Call it from the
    /// queue of `add`.
    func addQuiet() {
        quiet += 1
    }

    /// The compass bearing of one sound, when the place of the watch tells
    /// which of the two mirror bearings is right. `isSure` is `false` when
    /// the place is only likely: the other bearing is then possible too.
    /// `nil` when the place is not good enough or the sound fits both
    /// bearings. Safe on each queue.
    /// - Parameter isFlipped: `true` when the sources of sound show that
    ///   the watch is on the other side than the wrist tells.
    func bearing(time: Double, tau: Double, stereo: Double, top: Double, phoneMoves: Int, watchMoves: Int,
                 isFlipped: Bool = false) -> (bearing: Double, isSure: Bool)? {
        lock.lock()
        let answer = self.answer
        lock.unlock()
        guard let answer, let section = answer.sections["\(phoneMoves) \(watchMoves)"] else { return nil }
        var event = Self.event(time: time, tau: tau, stereo: stereo, top: top)
        event.section = section
        let direction = answer.estimator.direction(of: event, with: shown(answer, top: top, isFlipped: isFlipped))
        guard direction.massNear >= Self.minBearingBelief else { return nil }
        return ((90 - direction.bearing * 180 / .pi + 720).truncatingRemainder(dividingBy: 360), answer.isSure)
    }

    /// The place of the watch on the side that the app shows.
    private func shown(_ answer: Answer, top: Double, isFlipped: Bool) -> SelfCalibration.Solution {
        var solution = answer.solution
        // With a move, the sounds tell the side.
        guard !answer.isSideMeasured, answer.isStill else { return solution }
        if let assumedLeft {
            // The place and its mirror image fit the same. The watch is
            // then on the side of the wrist that wears it.
            let bearing = 90 - atan2(solution.y, solution.x) * 180 / .pi
            let isLeft = (bearing - top + 900).truncatingRemainder(dividingBy: 360) - 180 < 0
            if isLeft != assumedLeft { solution = answer.estimator.mirror(solution, axis: answer.axis) }
        }
        if isFlipped { solution = answer.estimator.mirror(solution, axis: answer.axis) }
        return solution
    }

    /// A name for the still part of the two devices with these counts of
    /// moves. Sounds with the same name share one place of the watch.
    /// Call it from the queue of `add`.
    func part(phoneMoves: Int, watchMoves: Int) -> String { "\(restarts) \(phoneMoves) \(watchMoves)" }

    /// For the tracks of the sources: the logarithm of how much better the
    /// bearing `top + angle` of a sound fits the time at the watch than
    /// its mirror bearing `top - angle`. `isAssumed` is `true` when the
    /// side of the watch is the side of the wrist, not a measure. `nil`
    /// without a place of the watch. Safe on each queue.
    func odds(time: Double, tau: Double, stereo: Double, top: Double, phoneMoves: Int, watchMoves: Int) -> (logOdds: Double, isAssumed: Bool)? {
        lock.lock()
        let answer = self.answer
        lock.unlock()
        guard let answer, let section = answer.sections["\(phoneMoves) \(watchMoves)"] else { return nil }
        var event = Self.event(time: time, tau: tau, stereo: stereo, top: top)
        event.section = section
        // The estimator counts angles against the compass, so its first
        // direction is the bearing `top - angle`.
        let value = -answer.estimator.logOdds(of: event, with: shown(answer, top: top, isFlipped: false),
                                              placeError: answer.isSure ? 0.03 : 0.08)
        return (value, !answer.isSideMeasured && answer.isStill)
    }

    /// The sum of the moves from the base to the given counts, or `nil`
    /// when the report of one of the moves is not here yet.
    private func shift(phone: Int, watch: Int) -> PlaceShift? {
        guard let base, phone >= base.phone, watch >= base.watch else { return nil }
        var sum = PlaceShift()
        var all: [Shift] = []
        for number in (base.phone + 1)...max(phone, base.phone + 1) where number <= phone {
            guard let move = phoneShifts[number] else { return nil }
            all.append(move)
        }
        for number in (base.watch + 1)...max(watch, base.watch + 1) where number <= watch {
            guard let move = watchShifts[number] else { return nil }
            all.append(move)
        }
        for move in all {
            if move.isOwnFrame {
                sum.ownX += move.x
                sum.ownY += move.y
            } else {
                sum.fixedX += move.x
                sum.fixedY += move.y
            }
        }
        sum.steps = all.count
        return sum
    }

    private func solveIfDue(now: Double) {
        var state = State(sounds: sounds.count, weak: weak, quiet: quiet, restarts: restarts)
        // The sections: one for each pair of move counts. A sound whose
        // moves are not all reported waits.
        var shifts: [PlaceShift] = []
        var keys: [String: Int] = [:]
        var events: [SoundEvent] = []
        var ranges: [[Double]] = []
        var top = 0.0
        var firstTop: Double?
        for sound in sounds {
            let key = "\(sound.phone) \(sound.watch)"
            var index = keys[key]
            if index == nil {
                guard let sum = shift(phone: sound.phone, watch: sound.watch) else {
                    if now - sound.event.time > Self.waitForMove {
                        // The report of a move did not come. The place after it is not known.
                        floor = (sounds.last?.phone ?? floor.phone, sounds.last?.watch ?? floor.watch)
                        restart()
                        return
                    }
                    continue
                }
                index = shifts.count
                keys[key] = index
                shifts.append(sum)
                ranges.append([])
            }
            var event = sound.event
            event.section = index!
            events.append(event)
            if let uwb = sound.uwb { ranges[index!].append(uwb) }
            top = sound.top
            if index == 0, firstTop == nil { firstTop = sound.top }
        }
        state.sounds = events.count
        lock.lock()
        var oldClock = self.oldClock
        lock.unlock()
        if let time = oldClock?.time {
            oldClock?.sigma = Self.clockError + Self.clockErrorGrowth * max(now - time, 0)
        }
        state.hasOldClock = oldClock != nil
        if let last = sounds.last { state.part = part(phoneMoves: last.phone, watchMoves: last.watch) }
        guard events.count >= (oldClock == nil ? Self.minSounds : Self.minSoundsWithClock), let newest = events.last?.section else {
            onChange?(state)
            return
        }
        guard now - lastSolve >= Self.gap else { return }
        lock.lock()
        let wasBusy = isBusy
        isBusy = true
        lock.unlock()
        guard !wasBusy else { return }
        lastSolve = now
        // One UWB value can be wrong. The middle of three or more is safe.
        for index in shifts.indices where ranges[index].count >= 3 {
            shifts[index].reach = ranges[index].sorted()[ranges[index].count / 2]
        }
        let known = shifts[newest].reach
        let moves = shifts[newest].steps
        let hasOwnFrame = shifts.contains { $0.ownX != 0 || $0.ownY != 0 }
        let isStill = !shifts.contains { $0.steps > 0 }
        let axis = events[0].axis
        let needed = neededBelief
        // The usual places on both sides of the top end, in the frame of
        // the calculation: x to the east and y to the north.
        var usualPlaces: [(x: Double, y: Double)] = []
        if Self.usesUsualPlaces, let firstTop {
            lock.lock()
            let usual = self.usual
            lock.unlock()
            for place in usual {
                for side in [-1.0, 1.0] {
                    let bearing = (firstTop + side * place.fromTop) * .pi / 180
                    usualPlaces.append((place.reach * sin(bearing), place.reach * cos(bearing)))
                }
            }
        }
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            var estimator = SelfCalibration()
            estimator.cosineWindow = Self.cosineWindow
            estimator.usualPlaces = usualPlaces
            if hasOwnFrame {
                // The turn of the watch frame is one more unknown value.
                // A wider grid keeps the time of the calculation short.
                estimator.turns = stride(from: 0.0, to: 360.0, by: Self.turnStep).map { $0 * .pi / 180 }
                estimator.step = 0.03
            }
            state.knownReach = known
            state.moves = moves
            // With enough sounds the calculation stands on its own clock.
            var solution = oldClock == nil || events.count >= Self.soundsForOwnClock ? estimator.solve(events: events, shifts: shifts) : nil
            let isOwnSure = solution.map { $0.massOfPair >= needed && $0.groups >= Self.minGroups } ?? false
            if let oldClock, !isOwnSure {
                var withClock = estimator
                withClock.knownLine = oldClock
                solution = withClock.solve(events: events, shifts: shifts)
                state.usesOldClock = true
            }
            if let solution {
                // The place of the watch now, after the moves.
                let place = solution.places[min(newest, solution.places.count - 1)]
                let bearing = 90 - atan2(place.y, place.x) * 180 / .pi
                let fromTop = (bearing - top + 900).truncatingRemainder(dividingBy: 360) - 180
                state.reach = (place.x * place.x + place.y * place.y).squareRoot()
                state.fromTop = abs(fromTop)
                state.top = top
                state.groups = solution.groups
                state.belief = solution.massOfPair
                state.spread = solution.spread
                state.groupSpread = solution.groupSpread
                state.drift = solution.drift * 1_000_000
                // With the old clock one direction of sound leaves a line
                // of places, and the belief then stays low by itself. So
                // the count of groups is not needed there.
                state.isSure = solution.massOfPair >= needed && (state.usesOldClock || solution.groups >= Self.minGroups)
                // With no move and no turn the two sides fit the same, and
                // each side then has half of the belief at most.
                if state.isSure, solution.massOfPlace >= needed { state.isLeft = fromTop < 0 }
                self.lock.lock()
                if state.isSure, !state.usesOldClock {
                    self.clock = SelfCalibration.KnownLine(offset: solution.offset, drift: solution.drift, time: solution.middle, sigma: 0)
                }
                state.isLikely = !state.isSure && solution.massOfPair >= min(Self.likelyBelief, needed)
                    && (state.usesOldClock || solution.groups >= Self.likelyGroups)
                self.answer = state.isSure || state.isLikely ? Answer(solution: solution, estimator: estimator, sections: keys,
                                                                      isSideMeasured: state.isLeft != nil, isSure: state.isSure, isStill: isStill, axis: axis) : nil
                self.lock.unlock()
            }
            if Self.usesUsualPlaces, state.isSure, let reach = state.reach, let fromTop = state.fromTop {
                self.addUsual(reach: reach, fromTop: fromTop)
            }
            state.cost = ProcessInfo.processInfo.systemUptime - start
            self.lock.lock()
            self.isBusy = false
            self.lock.unlock()
            self.onChange?(state)
        }
    }
}
