import Foundation

// Does it help to tell the estimator where the watch was before? A wrist
// comes back to a few places. This simulation gives the estimator such
// usual places and counts how many sounds it then needs, and how often
// the answer is wrong. Each case has five arms:
//   none   no usual place, as the app works now
//   right  one usual place, and the watch is there again (4 cm of scatter)
//   near   one usual place, and the watch is 12 cm from it
//   wrong  one usual place, and the watch is 25 cm or more from it
//   mixed  three usual places, and the watch is at one of them
// Run: selfcal usual [U5 U3 U2]

struct UsualCase {
    var name: String
    var sources = 5
    var runs = 200
}

struct UsualRow {
    var hasAnswer = false, isLikely = false, isSure = false
    var error = Double.nan
    /// New sounds from all around: with one bearing, and of these wrong.
    var all = 0, one = 0, wrong = 0
}

let usualArms = ["none", "right", "near", "wrong", "mixed"]
let firstCounts = [8, 12, 16, 24, 32, 48, 64]
let laterCounts = [3, 5, 8, 12, 20]
/// The share of the belief near one bearing that the app needs to show
/// one bearing (`WatchPlace.minBearingBelief`).
let neededBearing = 0.8
/// The groups of angles that a likely place needs at the start. The app
/// uses 2 (`WatchPlace.likelyGroups`). "LIKELYGROUPS=3 selfcal usual" tries more.
let likelyGroupsAtStart = Int(ProcessInfo.processInfo.environment["LIKELYGROUPS"] ?? "") ?? 2

/// - Returns: For each arm and each count of sounds, one row. First the
///   start with no clock difference, then the new place after a motion
///   of the watch, with the clock difference of the first place.
func runUsual(_ test: UsualCase, seed: Int) -> (first: [[UsualRow]], later: [[UsualRow]]) {
    var random = Random(seed)
    let offset = random.range(-0.2, 0.2)
    let drift = random.range(8e-6, 24e-6) * (random.next() < 0.5 ? 1 : -1)
    let axis = random.range(0, 2 * .pi)
    let ax = cos(axis), ay = sin(axis)
    var angles: [Double] = []
    while angles.count < test.sources {
        let angle = random.range(0, 2 * .pi)
        if angles.allSatisfy({ angleBetween($0, angle) >= 25 }) { angles.append(angle) }
    }
    let places = angles.map { angle -> (x: Double, y: Double, z: Double) in
        let far = random.range(1.5, 4.0)
        return (far * cos(angle), far * sin(angle), random.range(-0.2, 0.8))
    }
    func mirror(_ place: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let along = place.x * ax + place.y * ay, across = -place.x * ay + place.y * ax
        return (along * ax + across * ay, along * ay - across * ax)
    }
    func apart(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }
    /// A place on the desk in reach of the iPhone.
    func anyPlace(_ random: inout Random) -> (x: Double, y: Double) {
        let reach = random.range(0.25, 0.60), bearing = random.range(0, 2 * .pi)
        return (reach * cos(bearing), reach * sin(bearing))
    }
    /// A place that is not near `place` and not near its mirror image.
    func farPlace(from place: (x: Double, y: Double), _ random: inout Random) -> (x: Double, y: Double) {
        while true {
            let other = anyPlace(&random)
            if apart(other, place) >= 0.25, apart(other, mirror(place)) >= 0.25 { return other }
        }
    }
    var watch = (x: 0.0, y: 0.0, z: 0.0)
    func hear(_ source: (x: Double, y: Double, z: Double), at time: Double, isClean: Bool, _ random: inout Random) -> SoundEvent {
        func far(_ x: Double, _ y: Double, _ z: Double) -> Double {
            ((source.x - x) * (source.x - x) + (source.y - y) * (source.y - y) + (source.z - z) * (source.z - z)).squareRoot()
        }
        let ideal = (far(-ax * baseline / 2, -ay * baseline / 2, 0) - far(ax * baseline / 2, ay * baseline / 2, 0)) / c
        let stereo = ideal + stereoOffset(ideal) + random.bell(sigmaStereo)
        let cosine = min(max(stereo * c / baseline, -1), 1)
        var tau = offset + drift * time + (far(watch.x, watch.y, watch.z) - far(0, 0, 0)) / c + random.bell(sigmaPair)
        if !isClean, random.next() < wrongPairs { tau = offset + drift * time + random.range(-0.004, 0.004) }
        return SoundEvent(time: time, cosine: cosine, axis: axis, tau: tau, section: 0)
    }
    /// The usual places of one arm, each with its mirror image.
    func usual(_ arm: String, truth: (x: Double, y: Double), _ random: inout Random) -> [(x: Double, y: Double)] {
        var list: [(x: Double, y: Double)] = []
        switch arm {
        case "right", "mixed":
            list.append((truth.x + random.bell(0.04), truth.y + random.bell(0.04)))
            if arm == "mixed" {
                list.append(farPlace(from: truth, &random))
                list.append(farPlace(from: truth, &random))
            }
        case "near":
            let way = random.range(0, 2 * .pi)
            list.append((truth.x + 0.12 * cos(way), truth.y + 0.12 * sin(way)))
        case "wrong":
            list.append(farPlace(from: truth, &random))
        default:
            break
        }
        return list + list.map(mirror)
    }
    /// One answer and its use for new sounds.
    func row(_ events: [SoundEvent], usual list: [(x: Double, y: Double)], line: SelfCalibration.KnownLine?,
             truth: (x: Double, y: Double), time: Double, _ random: inout Random) -> UsualRow {
        var estimator = SelfCalibration()
        estimator.usualPlaces = list
        estimator.knownLine = line
        var result = UsualRow()
        guard var solution = estimator.solve(events: events, shifts: [PlaceShift()]) else { return result }
        result.hasAnswer = true
        let other = estimator.mirror(solution, axis: axis)
        let own = apart((solution.x, solution.y), truth), image = apart((other.x, other.y), truth)
        result.error = min(own, image)
        // The rules of `WatchPlace`. With the old clock no groups are needed.
        result.isSure = solution.massOfPair >= 0.9 && (line != nil || solution.groups >= 4)
        result.isLikely = !result.isSure && solution.massOfPair >= 0.7 && (line != nil || solution.groups >= likelyGroupsAtStart)
        // Nothing moved, so sound can not tell the sides. The tests use the right side.
        if image < own { solution = other }
        for _ in 0..<24 {
            let angle = random.range(0, 2 * .pi), distance = random.range(1.5, 4.0)
            let source = (x: distance * cos(angle), y: distance * sin(angle), z: random.range(-0.2, 0.8))
            let event = hear(source, at: time, isClean: true, &random)
            // Near the ends of the axis the two mirror bearings are almost the same.
            guard abs(event.cosine) <= 0.85 else { continue }
            result.all += 1
            guard result.isSure || result.isLikely else { continue }
            let direction = estimator.direction(of: event, with: solution)
            guard direction.massNear >= neededBearing else { continue }
            result.one += 1
            if angleBetween(direction.bearing, atan2(source.y, source.x)) > 30 { result.wrong += 1 }
        }
        return result
    }

    // The start: no clock difference from before.
    let firstPlace = anyPlace(&random)
    watch = (firstPlace.x, firstPlace.y, random.range(0.02, 0.10))
    let gap = 60.0 / 57
    let firstEvents = (0..<firstCounts.max()!).map { index in
        hear(places[Int(random.next() * Double(places.count)) % places.count], at: Double(index) * gap, isClean: false, &random)
    }
    var first: [[UsualRow]] = []
    for arm in usualArms {
        let list = usual(arm, truth: firstPlace, &random)
        first.append(firstCounts.map { count in
            row(Array(firstEvents.prefix(count)), usual: list, line: nil, truth: firstPlace, time: Double(count) * gap, &random)
        })
    }

    // The watch goes to a new place. The clock difference of the first
    // place is known, with a small error.
    let start = Double(firstCounts.max()!) * gap + 5
    let line = SelfCalibration.KnownLine(offset: offset + random.bell(0.000_05), drift: drift + random.bell(1e-6), time: 0, sigma: 0.000_15)
    let way = random.range(0, 2 * .pi), far = random.range(0.15, 0.25)
    var nextPlace = (x: firstPlace.x + far * cos(way), y: firstPlace.y + far * sin(way))
    let reach = (nextPlace.x * nextPlace.x + nextPlace.y * nextPlace.y).squareRoot()
    if reach < 0.2 || reach > 0.75 { nextPlace = (firstPlace.x - far * cos(way), firstPlace.y - far * sin(way)) }
    watch = (nextPlace.x, nextPlace.y, random.range(0.02, 0.10))
    let laterEvents = (0..<laterCounts.max()!).map { index in
        hear(places[Int(random.next() * Double(places.count)) % places.count], at: start + Double(index) * gap, isClean: false, &random)
    }
    var later: [[UsualRow]] = []
    for arm in usualArms {
        // The place that the watch left is a usual place in each arm but
        // "none". It is 15 to 25 cm from the new place.
        var list = usual(arm, truth: nextPlace, &random)
        if arm != "none" {
            list.append(firstPlace)
            list.append(mirror(firstPlace))
        }
        later.append(laterCounts.map { count in
            row(Array(laterEvents.prefix(count)), usual: list, line: line, truth: nextPlace, time: start + Double(count) * gap, &random)
        })
    }
    return (first, later)
}

func reportUsual() {
    let cases: [String: UsualCase] = [
        "U5": UsualCase(name: "U5 five places of sound", sources: 5),
        "U3": UsualCase(name: "U3 three places of sound", sources: 3),
        "U2": UsualCase(name: "U2 two places of sound", sources: 2),
    ]
    let wanted = CommandLine.arguments.dropFirst().filter { cases[$0] != nil }
    func percent(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.0f%%", 100 * Double(a) / Double(b)) }
    for name in wanted.isEmpty ? cases.keys.sorted().reversed() : Array(wanted) {
        let test = cases[name]!
        var outcomes = [(first: [[UsualRow]], later: [[UsualRow]])?](repeating: nil, count: test.runs)
        let lock = NSLock()
        let start = Date()
        DispatchQueue.concurrentPerform(iterations: test.runs) { index in
            let outcome = runUsual(test, seed: 3000 + index)
            lock.lock()
            outcomes[index] = outcome
            lock.unlock()
        }
        let all = outcomes.compactMap { $0 }
        print(String(format: "%@, %d runs, %.0f s", test.name, test.runs, Date().timeIntervalSince(start)))
        func table(_ title: String, counts: [Int], _ part: ((first: [[UsualRow]], later: [[UsualRow]])) -> [[UsualRow]]) {
            print("  " + title)
            print("    place: likely or sure / sure (of these wrong by more than 10 cm). new sounds at the sides of the axis: one bearing (of these wrong)")
            for (index, count) in counts.enumerated() {
                var text = String(format: "    %2d sounds:", count)
                for (arm, armName) in usualArms.enumerated() {
                    let rows = all.map { part($0)[arm][index] }
                    let good = rows.filter { $0.isSure || $0.isLikely }
                    let sure = rows.filter(\.isSure)
                    let sounds = rows.reduce(0) { $0 + $1.all }, one = rows.reduce(0) { $0 + $1.one }, wrong = rows.reduce(0) { $0 + $1.wrong }
                    text += String(format: " %@ %@/%@ (%d/%d), %@ (%@).", armName, percent(good.count, rows.count), percent(sure.count, rows.count),
                                   good.filter { $0.error > 0.10 }.count, sure.filter { $0.error > 0.10 }.count,
                                   percent(one, sounds), percent(wrong, one))
                }
                print(text)
            }
        }
        table("the start, no clock difference from before", counts: firstCounts) { $0.first }
        table("a new place 15 to 25 cm away, with the clock difference of the first place", counts: laterCounts) { $0.later }
    }
}
