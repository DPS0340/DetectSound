import Foundation

// The app runs this through `WatchPlace`. The programs in `probe/selfcal`
// and `probe/replay` run it on the Mac.
//
// The estimator finds the place of the watch from sounds of the room. It
// uses no beacon. For each sound it has two measures:
//   1. the time difference between the two channels of the iPhone, which
//      gives the angle between the sound and the long axis of the iPhone,
//   2. the time difference between the watch and the iPhone, which holds
//      the clock difference and the place of the watch.
//
// The model for one sound from far away:
//   tau = offset + drift * t - (place . direction) / speed of sound
// The direction is one of two mirror directions, one on each side of the
// long axis. The estimator tries each place on a grid. For each place it
// fits one line (offset and drift) to all sounds and lets each sound use
// the mirror direction that fits better.

/// One sound that the two devices heard.
struct SoundEvent {
    /// Seconds on the iPhone clock.
    var time: Double
    /// Cosine of the angle between the sound and the left end of the axis.
    var cosine: Double
    /// Radians. Where the left end of the axis points, in the frame of the
    /// iPhone attitude.
    var axis: Double
    /// Seconds. The time on the watch minus the time on the iPhone.
    var tau: Double
    /// The number of watch moves before this sound.
    var section: Int
}

/// One move of the watch between two rests, from its motion sensors.
/// Meters in the frame of the watch attitude.
struct WatchMove {
    var x: Double
    var y: Double
}

/// What the moves of the two devices did to the place of the watch, for
/// the sounds of one section. All values count from the first place.
struct PlaceShift {
    /// Meters in the frame of the watch attitude: the sum of the watch
    /// moves. The estimator turns it into the frame of the iPhone.
    var ownX = 0.0
    var ownY = 0.0
    /// Meters in the frame of the iPhone attitude: the watch moves with a
    /// known direction, minus the moves of the iPhone.
    var fixedX = 0.0
    var fixedY = 0.0
    /// The number of moves in the sums. Each move adds its error.
    var steps = 0
    /// Meters. The distance to the watch from another measure (UWB) at
    /// this place. `nil` when there is none.
    var reach: Double?
}

struct SelfCalibration {
    struct Solution {
        /// Meters from the iPhone, in the frame of the iPhone attitude.
        /// The place of the watch before its first move.
        var x: Double
        var y: Double
        /// Radians. The turn from the watch frame to the iPhone frame.
        var turn: Double
        /// Seconds. The clock difference at `middle`.
        var offset: Double
        /// Seconds of clock difference for each second.
        var drift: Double
        var middle: Double
        /// The share of the belief near the best place.
        var massOfPlace: Double
        /// The share of the belief near the best place or its mirror image.
        var massOfPair: Double
        /// The places of the watch for each section, with this solution.
        var places: [(x: Double, y: Double)]
        /// The number of groups of sounds with different angles from the
        /// axis. With fewer than four, more than one place fits the
        /// sounds, so the place is not known.
        var groups = 0
        /// How far the sounds lie from the line of the clocks at the best
        /// place, against the error that the model expects. About 1 when
        /// the errors are as the model says. More when the stereo time or
        /// the pairs have errors that the model does not know.
        var spread = 1.0
        /// The same for the mean of each group of sounds with one angle
        /// from the axis. An error of the stereo time that goes with the
        /// direction moves a whole group, so it shows here and not in
        /// `spread`. 0 with fewer than three groups.
        var groupSpread = 0.0
    }

    static let speedOfSound = 343.0

    /// Seconds. The error of one time difference between the devices,
    /// with the error of the far-away model.
    var sigmaTau = 0.000_20
    /// The error of one cosine from the iPhone.
    var sigmaCosine = 0.07
    /// Meters. The error of one watch move from the motion sensors.
    var sigmaMove = 0.03
    /// The share of sounds that fit nothing.
    var outlierShare = 0.15
    /// Seconds. The range where a sound that fits nothing can be.
    var outlierWidth = 0.008
    /// Meters between two places of the grid.
    var step = 0.015
    /// Meters. The watch is not nearer and not farther than this.
    var minReach = 0.12
    var maxReach = 0.90
    /// Meters. A usual distance of the watch, for the size of the errors.
    var usualReach = 0.40
    /// Meters. A usual distance of a sound source.
    var usualDistance = 2.5
    /// Degrees. The width of one group of angles from the axis.
    var groupGap = 20.0
    /// The largest drift of the clocks.
    var maxDrift = 40e-6
    /// Meters. Places this near count as the same place.
    var sameRadius = 0.08
    /// Meters. The distance to the watch from another measure (UWB), for
    /// the place before the first move. `nil` when there is none.
    var knownReach: Double?
    /// Meters. The error that the known distance can have.
    var reachTolerance = 0.04
    /// The turns of the watch frame to try. One value when the turn is
    /// known from the compasses.
    var turns: [Double] = [0]

    /// The clock difference from an earlier answer. A motion of the watch
    /// that no sensor measured changes its place, but not the clocks. With
    /// the line known, each new sound tells how far the watch is along
    /// the direction of that sound, so a few sounds give the new place.
    struct KnownLine {
        /// Seconds. The clock difference at `time`.
        var offset: Double
        /// Seconds of clock difference for each second.
        var drift: Double
        /// Seconds on the clock of the sounds.
        var time: Double
        /// Seconds. The error that the offset can have at the new sounds.
        var sigma: Double
    }
    var knownLine: KnownLine?

    /// Places where the watch was sure before, in the frame of the iPhone
    /// attitude. A wrist comes back to a few places (keyboard, mouse), so
    /// the watch is more likely near one of them than at any other place.
    /// The caller gives each place on both sides of the long axis, because
    /// sound does not tell the sides apart. Empty: each place is as likely
    /// as each other one, as before 2026-12-08.
    var usualPlaces: [(x: Double, y: Double)] = []
    /// Meters. How far from a usual place the watch usually is.
    var usualSigma = 0.08
    /// The share of the belief, before any sound, that the watch is near
    /// one of the usual places.
    var usualShare = 0.5
    /// A trial of 2026-12-08, off in the app. `true`: a spread above
    /// `usualSpread` makes the belief wider. In the simulation fewer
    /// places were sure, but the share of wrong ones stayed, because a
    /// large error of the stereo time moves the best place itself (nearer
    /// to the iPhone). Real records have a spread of 0.03 to 0.6, so the
    /// rule does nothing there. See
    /// `probe/selfcal/spread-experiment-2026-12-08.txt`.
    var usesSpread = false
    /// The spread of sounds with the errors that the model expects.
    var usualSpread = 1.0
    /// A spread needs this many sounds. With fewer it counts as usual.
    var spreadSounds = 12
    /// A trial of 2026-12-08, off in the app. `true`: the error that the
    /// cosine adds grows with the distance of the place that is tried.
    /// `false`: it is the error at `usualReach`. With `true` the best
    /// place moved still nearer to the iPhone.
    var usesPlaceVariance = false

    /// A trial of 2026-12-08, off in the app (0). More than 0: before the
    /// fit, each cosine moves to the mean of the cosines near it, at most
    /// this far away and with the same axis. The idea: the sounds of one
    /// source then have almost one cosine, so the noise of single sounds
    /// does not pull the place to the iPhone. Result in the simulation:
    /// better only at 50 us of noise, and fewer sure places with little
    /// noise, because sources with near angles go together. With the
    /// true sources known the pull goes away for noise, but an error that
    /// goes with the direction stays. Real records gave the same places.
    /// See `probe/selfcal/spread-experiment-2026-12-08.txt`.
    var cosineWindow = 0.0
    /// The rounds of the move to the mean.
    var cosineRounds = 3

    /// The events with the cosines after the move to the mean, see
    /// `cosineWindow`.
    func smoothed(_ events: [SoundEvent]) -> [SoundEvent] {
        guard cosineWindow > 0 else { return events }
        var parts: [String: [Int]] = [:]
        for (index, event) in events.enumerated() { parts[String(format: "%.2f", event.axis), default: []].append(index) }
        var result = events
        for indices in parts.values {
            let cosines = indices.map { events[$0].cosine }
            var centers = cosines
            for _ in 0..<cosineRounds {
                for k in 0..<centers.count {
                    var sum = 0.0, count = 0.0
                    for value in cosines where abs(value - centers[k]) <= cosineWindow {
                        sum += value
                        count += 1
                    }
                    if count > 0 { centers[k] = sum / count }
                }
            }
            for (k, index) in indices.enumerated() { result[index].cosine = centers[k] }
        }
        return result
    }

    private struct Prepared {
        var time, ax, ay, nx, ny, cosine, sine, cot2, tau: Double
        var section: Int
    }

    private struct Fit {
        var score = -Double.infinity
        var offset = 0.0
        var drift = 0.0
    }

    /// The watch moves form a chain: section 1 is after the first move.
    func solve(events: [SoundEvent], moves: [WatchMove]) -> Solution? {
        var shifts = [PlaceShift(reach: knownReach)]
        for move in moves {
            let last = shifts[shifts.count - 1]
            shifts.append(PlaceShift(ownX: last.ownX + move.x, ownY: last.ownY + move.y, steps: last.steps + 1))
        }
        return solve(events: events, shifts: shifts)
    }

    /// - Parameter shifts: One value for each section of the sounds. The
    ///   place in the answer is the place where each shift is zero.
    func solve(events raw: [SoundEvent], shifts: [PlaceShift]) -> Solution? {
        let events = smoothed(raw)
        guard events.count >= (knownLine == nil ? 4 : 2), let first = events.first, let last = events.last, !shifts.isEmpty else { return nil }
        let middle = (first.time + last.time) / 2
        // The known line at the middle of the new sounds.
        let line = knownLine.map { (offset: $0.offset + $0.drift * (middle - $0.time), drift: $0.drift, sigma: $0.sigma) }
        let half = max((last.time - first.time) / 2, 1)
        let prepared = events.map { event -> Prepared in
            let sine = max((1 - event.cosine * event.cosine).squareRoot(), 0)
            let safe = max(sine, 0.15)
            return Prepared(time: event.time - middle, ax: cos(event.axis), ay: sin(event.axis),
                            nx: -sin(event.axis), ny: cos(event.axis), cosine: event.cosine, sine: sine,
                            cot2: event.cosine * event.cosine / (safe * safe), tau: event.tau, section: event.section)
        }
        // The grid has the long axis of the first sound as its first
        // direction, so each place has its mirror image on the grid.
        let ux = cos(first.axis), uy = sin(first.axis)
        let vx = -uy, vy = ux
        let side = Int(maxReach / step)
        let width = 2 * side
        var scores = [Double](repeating: -Double.infinity, count: width * width)
        var bestTurn = [Int](repeating: 0, count: width * width)
        // Seeds for the drift. Two seeds next to each other differ by less
        // than half a millisecond at the ends of the record.
        let driftStep = 0.000_5 / half
        let seedCount = Int(maxDrift / driftStep) + 1
        let seeds = (-seedCount...seedCount).map { Double($0) * driftStep }
        var candidates = [Double](repeating: 0, count: 2 * prepared.count)
        var variances = [Double](repeating: 0, count: prepared.count)

        for (turnIndex, turn) in turns.enumerated() {
            let sums = places(of: shifts, turn: turn)
            for row in 0..<width {
                let b = (Double(row - side) + 0.5) * step
                for column in 0..<width {
                    let a = (Double(column - side) + 0.5) * step
                    let reach = (a * a + b * b).squareRoot()
                    guard reach >= minReach, reach <= maxReach else { continue }
                    let x = a * ux + b * vx, y = a * uy + b * vy
                    // A known distance leaves a ring of places. The ring is
                    // wider after moves, because each move has an error.
                    var isOnRings = true
                    for (shift, sum) in zip(shifts, sums) {
                        guard let known = shift.reach else { continue }
                        let px = x + sum.x, py = y + sum.y
                        if abs((px * px + py * py).squareRoot() - known) > reachTolerance + 2 * sigmaMove * Double(shift.steps).squareRoot() {
                            isOnRings = false
                            break
                        }
                    }
                    guard isOnRings else { continue }
                    fill(&candidates, &variances, prepared, x: x, y: y, sums: sums, shifts: shifts)
                    var fit = line.map { score(candidates, variances, prepared, line: $0) }
                        ?? fitLine(candidates, variances, prepared, seeds: seeds, half: half)
                    fit.score += usualScore(x: x, y: y)
                    let index = row * width + column
                    if fit.score > scores[index] {
                        scores[index] = fit.score
                        bestTurn[index] = turnIndex
                    }
                }
            }
        }
        guard let top = scores.max(), top > -Double.infinity else { return nil }
        let best = scores.firstIndex(of: top)!
        let bestRow = best / width, bestColumn = best % width
        let mirrorRow = width - 1 - bestRow
        let a = (Double(bestColumn - side) + 0.5) * step
        let b = (Double(bestRow - side) + 0.5) * step
        let x = a * ux + b * vx, y = a * uy + b * vy
        let turn = turns[bestTurn[best]]
        let sums = places(of: shifts, turn: turn)
        fill(&candidates, &variances, prepared, x: x, y: y, sums: sums, shifts: shifts)
        let fit = line.map { score(candidates, variances, prepared, line: $0) }
            ?? fitLine(candidates, variances, prepared, seeds: seeds, half: half)
        let spread = spread(candidates, variances, prepared, fit: fit)
        let groupSpread = groupSpread(candidates, variances, prepared, fit: fit)
        // Errors that are larger than the model expects make each score
        // difference count for less.
        let wide = usesSpread ? max(1, spread * spread / (usualSpread * usualSpread)) : 1
        var total = 0.0, nearPlace = 0.0, nearPair = 0.0
        let cells = sameRadius / step
        for row in 0..<width {
            for column in 0..<width {
                let score = scores[row * width + column]
                guard score > -Double.infinity else { continue }
                let weight = exp((score - top) / wide)
                total += weight
                let dc = Double(column - bestColumn)
                let own = (dc * dc + Double((row - bestRow) * (row - bestRow))).squareRoot() <= cells
                let mirror = (dc * dc + Double((row - mirrorRow) * (row - mirrorRow))).squareRoot() <= cells
                if own { nearPlace += weight }
                if own || mirror { nearPair += weight }
            }
        }
        return Solution(x: x, y: y, turn: turn, offset: fit.offset, drift: fit.drift, middle: middle,
                        massOfPlace: nearPlace / total, massOfPair: nearPair / total,
                        places: sums.map { (x + $0.x, y + $0.y) }, groups: groups(of: events), spread: spread, groupSpread: groupSpread)
    }

    /// See `Solution.groupSpread`. The groups are those of `groups(of:)`.
    private func groupSpread(_ candidates: [Double], _ variances: [Double], _ events: [Prepared], fit: Fit) -> Double {
        var parts: [String: [(angle: Double, error: Double, variance: Double)]] = [:]
        for k in 0..<events.count {
            let value = fit.offset + fit.drift * events[k].time
            let e0 = candidates[2 * k] - value, e1 = candidates[2 * k + 1] - value
            let error = abs(e0) < abs(e1) ? e0 : e1
            // A sound that fits nothing is in no group.
            guard error * error <= 9 * variances[k] else { continue }
            let axis = atan2(events[k].ay, events[k].ax)
            parts[String(format: "%.2f", axis), default: []].append((acos(min(max(events[k].cosine, -1), 1)) * 180 / .pi, error, variances[k]))
        }
        var sum = 0.0, count = 0
        func close(_ group: [(angle: Double, error: Double, variance: Double)]) {
            guard group.count >= 3 else { return }
            let mean = group.map(\.error).reduce(0, +) / Double(group.count)
            let variance = group.map(\.variance).reduce(0, +) / Double(group.count)
            sum += mean * mean * Double(group.count) / variance
            count += 1
        }
        for sounds in parts.values {
            var group: [(angle: Double, error: Double, variance: Double)] = []
            var start = -1000.0
            for sound in sounds.sorted(by: { $0.angle < $1.angle }) {
                if sound.angle - start > groupGap {
                    close(group)
                    group = []
                    start = sound.angle
                }
                group.append(sound)
            }
            close(group)
        }
        return count >= 3 ? (sum / Double(count)).squareRoot() : 0
    }

    /// The spread of the sounds around the line, see `Solution.spread`.
    /// The middle value of the squares, so that the sounds that fit
    /// nothing do not count.
    private func spread(_ candidates: [Double], _ variances: [Double], _ events: [Prepared], fit: Fit) -> Double {
        guard events.count >= spreadSounds else { return usualSpread }
        var squares: [Double] = []
        for k in 0..<events.count {
            let value = fit.offset + fit.drift * events[k].time
            let e0 = candidates[2 * k] - value, e1 = candidates[2 * k + 1] - value
            squares.append(min(e0 * e0, e1 * e1) / variances[k])
        }
        squares.sort()
        // The middle square of a bell curve is 0.455 times its variance.
        return (squares[squares.count / 2] / 0.455).squareRoot()
    }

    /// Counts the groups of sounds with different angles from the axis.
    /// One group is a window of `groupGap` degrees with three sounds or
    /// more. A turn of the iPhone starts new groups. A move of the watch
    /// does not: its measure is too weak to count as new sounds.
    private func groups(of events: [SoundEvent]) -> Int {
        var count = 0
        var parts: [String: [Double]] = [:]
        for event in events {
            parts[String(format: "%.2f", event.axis), default: []].append(acos(event.cosine) * 180 / .pi)
        }
        for angles in parts.values {
            var size = 0
            var start = -1000.0
            for angle in angles.sorted() {
                if angle - start > groupGap {
                    if size >= 3 { count += 1 }
                    size = 0
                    start = angle
                }
                size += 1
            }
            if size >= 3 { count += 1 }
        }
        return count
    }

    /// The same solution on the other side of the long axis. It is right
    /// only when the watch and the iPhone did not move.
    func mirror(_ solution: Solution, axis: Double) -> Solution {
        var other = solution
        let ux = cos(axis), uy = sin(axis)
        let along = solution.x * ux + solution.y * uy
        let across = -solution.x * uy + solution.y * ux
        other.x = along * ux + across * uy
        other.y = along * uy - across * ux
        other.places = [(other.x, other.y)]
        return other
    }

    struct Direction {
        /// Radians in the frame of the iPhone attitude.
        var bearing: Double
        /// The share of the belief within 25 degrees of `bearing`.
        var massNear: Double
    }

    /// The direction of one sound when the place of the watch is known.
    func direction(of event: SoundEvent, with solution: Solution) -> Direction {
        let place = solution.places[min(event.section, solution.places.count - 1)]
        let ax = cos(event.axis), ay = sin(event.axis)
        let wanted = event.tau - solution.offset - solution.drift * (event.time - solution.middle)
        // The place of the watch has an error too.
        let sigma = (sigmaTau * sigmaTau + pow(0.03 / Self.speedOfSound, 2)).squareRoot()
        var weights = [Double](repeating: 0, count: 360)
        for degree in 0..<360 {
            let angle = Double(degree) * .pi / 180
            let dx = cos(angle), dy = sin(angle)
            let cosine = dx * ax + dy * ay
            let stereo = (cosine - event.cosine) / sigmaCosine
            let along = place.x * dx + place.y * dy, far = usualDistance
        let path = far - (far * far - 2 * far * along + place.x * place.x + place.y * place.y).squareRoot()
        let late = (wanted + path / Self.speedOfSound) / sigma
            let fromWatch = (1 - outlierShare) * exp(-0.5 * late * late) / (sigma * 2.506_628)
                + outlierShare / outlierWidth
            weights[degree] = exp(-0.5 * stereo * stereo) * fromWatch
        }
        let best = weights.indices.max { weights[$0] < weights[$1] }!
        var total = 0.0, near = 0.0
        for degree in 0..<360 {
            total += weights[degree]
            let apart = abs(degree - best)
            if min(apart, 360 - apart) <= 25 { near += weights[degree] }
        }
        return Direction(bearing: Double(best) * .pi / 180, massNear: near / total)
    }

    /// The logarithm of how much better the mirror direction at
    /// `axis + angle` fits the time at the watch than the one at
    /// `axis - angle`. The iPhone alone can not tell these two apart.
    /// - Parameter placeError: Meters. The error of the place of the watch.
    func logOdds(of event: SoundEvent, with solution: Solution, placeError: Double = 0.03) -> Double {
        let place = solution.places[min(event.section, solution.places.count - 1)]
        let wanted = event.tau - solution.offset - solution.drift * (event.time - solution.middle)
        let sigma = (sigmaTau * sigmaTau + pow(placeError / Self.speedOfSound, 2)).squareRoot()
        let angle = acos(min(max(event.cosine, -1), 1)), far = usualDistance
        func fit(_ direction: Double) -> Double {
            let along = place.x * cos(direction) + place.y * sin(direction)
            let path = far - (far * far - 2 * far * along + place.x * place.x + place.y * place.y).squareRoot()
            let late = (wanted + path / Self.speedOfSound) / sigma
            return (1 - outlierShare) * exp(-0.5 * late * late) / (sigma * 2.506_628) + outlierShare / outlierWidth
        }
        return log(fit(event.axis + angle) / fit(event.axis - angle))
    }

    /// The logarithm of the belief in one place before any sound, against
    /// a room with no usual places.
    private func usualScore(x: Double, y: Double) -> Double {
        guard !usualPlaces.isEmpty else { return 0 }
        // Square meters. The ring of places that the grid covers.
        let area = Double.pi * (maxReach * maxReach - minReach * minReach)
        var near = 0.0
        for place in usualPlaces {
            let dx = x - place.x, dy = y - place.y
            near += exp(-0.5 * (dx * dx + dy * dy) / (usualSigma * usualSigma))
        }
        near /= Double(usualPlaces.count) * 2 * .pi * usualSigma * usualSigma
        return log((1 - usualShare) + usualShare * near * area)
    }

    /// The place of the watch in each section, from its first place.
    private func places(of shifts: [PlaceShift], turn: Double) -> [(x: Double, y: Double)] {
        let c = cos(turn), s = sin(turn)
        return shifts.map { ($0.fixedX + c * $0.ownX - s * $0.ownY, $0.fixedY + s * $0.ownX + c * $0.ownY) }
    }

    /// For each sound: the clock difference that the sound shows with each
    /// of its two mirror directions, and the variance of that value.
    private func fill(_ candidates: inout [Double], _ variances: inout [Double], _ events: [Prepared],
                      x: Double, y: Double, sums: [(x: Double, y: Double)], shifts: [PlaceShift]) {
        let c = Self.speedOfSound
        let cosineTerm = sigmaCosine * sigmaCosine / (c * c)
        let moveTerm = sigmaMove * sigmaMove / (c * c)
        for (k, event) in events.enumerated() {
            let section = min(event.section, sums.count - 1)
            let sum = sums[section]
            let px = x + sum.x, py = y + sum.y
            let along = px * event.ax + py * event.ay
            let across = px * event.nx + py * event.ny
            // The source is at a usual distance, not at no end. Without
            // this, a watch far from the iPhone seems nearer than it is.
            let far = usualDistance, square = px * px + py * py
            let first = along * event.cosine + across * event.sine
            let second = along * event.cosine - across * event.sine
            candidates[2 * k] = event.tau + (far - (far * far - 2 * far * first + square).squareRoot()) / c
            candidates[2 * k + 1] = event.tau + (far - (far * far - 2 * far * second + square).squareRoot()) / c
            // The variance is the same for each place. If it became small
            // near the iPhone, then near places would win with no reason.
            variances[k] = sigmaTau * sigmaTau + cosineTerm * (usesPlaceVariance ? square : usualReach * usualReach) / 2 * (1 + event.cot2)
                + Double(shifts[section].steps) * moveTerm
        }
    }

    /// How well the sounds fit a line that is known from an earlier
    /// answer. The offset can differ from the known one by its error.
    private func score(_ candidates: [Double], _ variances: [Double], _ events: [Prepared],
                       line: (offset: Double, drift: Double, sigma: Double)) -> Fit {
        let floor = outlierShare / outlierWidth
        let share = 1 - outlierShare
        var best = Fit()
        for step in -4...4 {
            let part = Double(step) / 2
            let offset = line.offset + part * line.sigma
            var score = -0.5 * part * part
            for k in 0..<events.count {
                let variance = variances[k]
                let value = offset + line.drift * events[k].time
                let norm = share / (variance * 6.283_185_307).squareRoot()
                let e0 = candidates[2 * k] - value, e1 = candidates[2 * k + 1] - value
                score += log(norm * exp(-0.5 * min(e0 * e0, e1 * e1) / variance) + floor)
            }
            if score > best.score { best = Fit(score: score, offset: offset, drift: line.drift) }
        }
        return best
    }

    /// The line (offset and drift) that the most sounds agree with.
    private func fitLine(_ candidates: [Double], _ variances: [Double], _ events: [Prepared],
                         seeds: [Double], half: Double) -> Fit {
        let count = events.count
        let binWidth = 0.000_25
        var low = Double.infinity, high = -Double.infinity
        for value in candidates {
            low = min(low, value)
            high = max(high, value)
        }
        low -= maxDrift * half + 0.001
        high += maxDrift * half + 0.001
        let bins = Int((high - low) / binWidth) + 3
        var histogram = [Int32](repeating: 0, count: bins)
        var starts: [(votes: Int32, drift: Double, offset: Double)] = []
        for drift in seeds {
            for i in 0..<bins { histogram[i] = 0 }
            for k in 0..<count {
                let shift = drift * events[k].time
                let first = Int((candidates[2 * k] - shift - low) / binWidth)
                let second = Int((candidates[2 * k + 1] - shift - low) / binWidth)
                histogram[first] += 1
                if second != first { histogram[second] += 1 }
            }
            var top: Int32 = 0, topBin = 1
            for i in 1..<(bins - 1) {
                let votes = histogram[i - 1] + histogram[i] + histogram[i + 1]
                if votes > top {
                    top = votes
                    topBin = i
                }
            }
            starts.append((top, drift, low + (Double(topBin) + 0.5) * binWidth))
        }
        starts.sort { $0.votes > $1.votes }
        var best = Fit()
        let floor = outlierShare / outlierWidth
        let share = 1 - outlierShare
        // The first rounds use wide bells so that a start near the line
        // finds it. The last round gives the score.
        let widths = [3.0, 2.0, 1.5, 1.0, 1.0, 1.0]
        for start in starts.prefix(3) {
            var offset = start.offset, drift = start.drift
            var score = 0.0
            for (round, wide) in widths.enumerated() {
                var s0 = 0.0, s1 = 0.0, s2 = 0.0, r0 = 0.0, r1 = 0.0
                score = 0
                for k in 0..<count {
                    let variance = variances[k] * wide * wide
                    let time = events[k].time
                    let line = offset + drift * time
                    let norm = share / (variance * 6.283_185_307).squareRoot()
                    let e0 = candidates[2 * k] - line, e1 = candidates[2 * k + 1] - line
                    let g0 = norm * exp(-0.5 * e0 * e0 / variance)
                    let g1 = norm * exp(-0.5 * e1 * e1 / variance)
                    // The score uses only the mirror direction that fits
                    // better. A sum of the two with a half each is wrong:
                    // the sounds of one source have one side together, and
                    // a place on the axis, where the two directions give
                    // the same value, would win by a factor of two for
                    // each sound.
                    score += log(max(g0, g1) + floor)
                    let all = g0 + g1 + floor
                    let w0 = g0 / all / variance, w1 = g1 / all / variance
                    let w = w0 + w1
                    let r = w0 * candidates[2 * k] + w1 * candidates[2 * k + 1]
                    s0 += w
                    s1 += w * time
                    s2 += w * time * time
                    r0 += r
                    r1 += r * time
                }
                guard round < widths.count - 1 else { break }
                let det = s0 * s2 - s1 * s1
                guard s0 > 0, det > 1e-9 * s0 * s0 * half * half else {
                    if s0 > 0 { offset = (r0 - drift * s1) / s0 }
                    continue
                }
                offset = (r0 * s2 - r1 * s1) / det
                drift = min(max((s0 * r1 - s1 * r0) / det, -maxDrift), maxDrift)
                offset = (r0 - drift * s1) / s0
            }
            if score > best.score { best = Fit(score: score, offset: offset, drift: drift) }
        }
        return best
    }
}
