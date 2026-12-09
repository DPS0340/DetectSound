import Foundation

// A made room for the estimator in SelfCalibration.swift. The room has
// errors that the model of the estimator does not have: sounds that are
// near, sounds above the desk, a watch above the desk, wrong pairs.

struct Random {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
    mutating func bell(_ sigma: Double = 1) -> Double {
        let u = max(next(), 1e-12), v = next()
        return sigma * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

struct Case {
    var name: String
    /// Seconds of record.
    var duration = 180.0
    /// Sounds for each minute that the two devices pair.
    var rate = 19.0
    /// The number of places that sounds come from.
    var sources = 5
    /// Degrees. The sources are in a part of the circle this wide.
    var sector = 360.0
    /// One source walks around the room.
    var isWalking = false
    /// The number of watch moves between rests.
    var watchMoves = 0
    /// The compasses give the turn between the two frames.
    var isTurnKnown = true
    /// Degrees. The error of the turn from the compasses.
    var compassError = 10.0
    /// Degrees. The iPhone turns this much in the middle of the record.
    var phoneTurn = 0.0
    /// The watch is on the line of the long axis of the iPhone.
    var isOnAxis = false
    /// UWB gives the distance between the devices.
    var hasRange = false
    /// After the record the watch goes to a new place with a motion that
    /// no sensor measured, and this many new sounds come. 0 for no such part.
    var restartSounds = 0
    var runs = 200
}

struct Outcome {
    var hasAnswer = false
    var massOfPlace = 0.0, massOfPair = 0.0
    var groups = 0
    var errorOfPlace = 0.0, errorOfPair = 0.0
    var errorOfDrift = 0.0
    /// Meters from the best place to the line of the long axis.
    var across = 0.0
    /// For each test sound: (decided, right side, error with the watch,
    /// error from the iPhone alone, near the end of the axis).
    var tests: [(isDecided: Bool, isRight: Bool, fused: Double, alone: Double, isNearEnd: Bool)] = []
    /// For each test sound: the share of the belief near its best bearing.
    var masses: [Double] = []
    /// Meters from the true place of the watch to the line of the axis, at the tests.
    var trueAcross = 0.0
    var isStill = true
    var spread = 1.0
    var groupSpread = 0.0
    /// Meters. The distance of the best place minus the true distance.
    var errorOfReach = 0.0
    /// The new place after a motion without a measure, for some counts of
    /// new sounds: with the clock line of the first answer, and without.
    var restarts: [(sounds: Int, withLine: (mass: Double, groups: Int, error: Double)?, fresh: (mass: Double, groups: Int, error: Double)?)] = []
    /// For the file of the runs: the true first place of the watch, the
    /// best place as the estimator gave it, and the number of sounds.
    var truePlace = (x: Double.nan, y: Double.nan), bestPlace = (x: Double.nan, y: Double.nan)
    var sounds = 0
    /// For each test sound: the true bearing and the bearing with the watch, in degrees.
    var bearings: [(truth: Double, answer: Double)] = []
    /// For the split rule: one value for each way to split the sounds. See `splitCheck`.
    var splits: [(gap: Double, groups: Int)] = []
}

/// "RUNS=file.csv selfcal C" adds one line for each run to the file, and
/// "TESTS=file.csv" one line for each test sound of each run. The summary
/// on the screen stays the same. "LABEL=text" goes to the column `variant`.
let runsPath = ProcessInfo.processInfo.environment["RUNS"]
let testsPath = ProcessInfo.processInfo.environment["TESTS"]
let variant = ProcessInfo.processInfo.environment["LABEL"] ?? "base"

// The split rule, a test of 2026-12-09. The sounds of one place go to two
// groups, each group gives its own place, and the answer of all sounds is
// sure only when the present rule says so and the two places are near
// each other. The rule lives in this program only. The app does not have it.
// "SPLIT=1 selfcal C" prints the present rule and each new rule side by side.
// "SPLITRUNS=file.csv" adds one line for each run to the file.
// "SPLITRULE=time,8,groups selfcal legs L1" uses one rule in the chain of
// the places (time or alternate; centimeters; groups or answer).
// Without these switches nothing changes.
let splitNames = ["time halves", "alternate sounds"]
struct SplitRule {
    /// 0: the first half and the second half in time. 1: each second sound.
    var kind: Int
    /// Meters. The two places are near each other up to this distance.
    var limit: Double
    /// Each group must fill the groups of angles that the present rule
    /// needs for all sounds. When this is off, a group needs only an answer.
    var needsGroups: Bool
    var name: String {
        "\(splitNames[kind]), \(Int((limit * 100).rounded())) cm, " + (needsGroups ? "each group fills the angle groups" : "each group needs only an answer")
    }
    /// A group without an answer never passes.
    func passes(_ splits: [(gap: Double, groups: Int)], neededGroups: Int) -> Bool {
        guard kind < splits.count else { return false }
        let split = splits[kind]
        return split.gap.isFinite && split.gap <= limit + 1e-9 && (!needsGroups || split.groups >= neededGroups)
    }
}
let splitRules: [SplitRule] = [0, 1].flatMap { kind in
    [true, false].flatMap { needsGroups in [0.08, 0.12].map { SplitRule(kind: kind, limit: $0, needsGroups: needsGroups) } }
}
let appliedSplitRule: SplitRule? = {
    let parts = (ProcessInfo.processInfo.environment["SPLITRULE"] ?? "").split(separator: ",").map(String.init)
    guard parts.count == 3, let centimeters = Double(parts[1]) else { return nil }
    return SplitRule(kind: parts[0] == "alternate" ? 1 : 0, limit: centimeters / 100, needsGroups: parts[2] != "answer")
}()
let splitRunsPath = ProcessInfo.processInfo.environment["SPLITRUNS"]
let usesSplit = ProcessInfo.processInfo.environment["SPLIT"] != nil || splitRunsPath != nil || appliedSplitRule != nil

/// For each way to split the sounds: the meters between the places of the
/// two groups, and the smaller number of angle groups of the two. A place
/// and its mirror image count as one place, so the distance is the smaller
/// of the two. Not a number when a group gives no answer.
/// The estimator is the one that gave the answer of all sounds.
func splitCheck(_ estimator: SelfCalibration, events: [SoundEvent], moves: [WatchMove], axis: Double) -> [(gap: Double, groups: Int)] {
    let half = events.count / 2
    var even: [SoundEvent] = [], odd: [SoundEvent] = []
    for (index, event) in events.enumerated() {
        if index % 2 == 0 { even.append(event) } else { odd.append(event) }
    }
    let ways = [(Array(events[..<half]), Array(events[half...])), (even, odd)]
    return ways.map { first, second in
        guard let a = estimator.solve(events: first, moves: moves), let b = estimator.solve(events: second, moves: moves) else { return (.nan, 0) }
        let image = estimator.mirror(b, axis: axis)
        func far(_ other: SelfCalibration.Solution) -> Double { ((a.x - other.x) * (a.x - other.x) + (a.y - other.y) * (a.y - other.y)).squareRoot() }
        return (min(far(b), far(image)), min(a.groups, b.groups))
    }
}

/// Prints the present rule and each split rule side by side.
/// Each row: sure under the present rule, the error in meters, the values of `splitCheck`, the angle groups that the present rule needs.
func reportSplit(_ rows: [(isSure: Bool, error: Double, splits: [(gap: Double, groups: Int)], neededGroups: Int)], indent: String) {
    let sure = rows.filter(\.isSure)
    let wrong = sure.filter { $0.error > 0.10 }.count, right = sure.count - wrong
    print("\(indent)split rule. present rule: sure \(sure.count) (wrong by more than 10 cm: \(wrong))")
    for rule in splitRules {
        let kept = sure.filter { rule.passes($0.splits, neededGroups: $0.neededGroups) }
        let keptWrong = kept.filter { $0.error > 0.10 }.count
        print("\(indent)  \(rule.name): sure \(kept.count) (wrong: \(keptWrong)). right sure answers lost \(right - (kept.count - keptWrong)) of \(right), wrong sure answers removed \(wrong - keptWrong) of \(wrong)")
    }
    for kind in 0..<splitNames.count {
        let gaps = sure.compactMap { $0.splits.count > kind && $0.splits[kind].gap.isFinite ? ($0.splits[kind].gap, $0.error > 0.10) : nil }
        let short = sure.filter { $0.splits.count > kind && $0.splits[kind].gap.isFinite && $0.splits[kind].groups < $0.neededGroups }.count
        let none = sure.filter { !($0.splits.count > kind && $0.splits[kind].gap.isFinite) }.count
        print(String(format: "\(indent)  \(splitNames[kind]): distance between the two places in the sure runs: right runs median %.1f cm, 90%% %.1f cm; wrong runs median %.1f cm. a group has too few angle groups in %d sure runs, no answer in %d",
                     100 * median(gaps.filter { !$0.1 }.map(\.0)), 100 * median(gaps.filter { !$0.1 }.map(\.0), 0.9), 100 * median(gaps.filter { $0.1 }.map(\.0)), short, none))
    }
}

let splitRunsHeader = "case,variant,run,seed,place,sure,error_cm,belief,groups,sounds_used,time_halves_gap_cm,time_halves_groups,alternate_gap_cm,alternate_groups"

/// Adds lines to a file. A new file gets the header first.
func append(_ lines: [String], to path: String, header: String) {
    if !FileManager.default.fileExists(atPath: path) {
        FileManager.default.createFile(atPath: path, contents: (header + "\n").data(using: .utf8))
    }
    guard let file = FileHandle(forWritingAtPath: path) else {
        print("can not write \(path)")
        return
    }
    file.seekToEndOfFile()
    file.write((lines.joined(separator: "\n") + "\n").data(using: .utf8)!)
    file.closeFile()
}

/// A number for a file. A value that is not a number gives "na".
func cell(_ value: Double, _ digits: Int = 4) -> String {
    value.isFinite ? String(format: "%.\(digits)f", value) : "na"
}

let c = SelfCalibration.speedOfSound
/// Meters between the two microphones, as the app has it. Before
/// 2026-12-08 this simulation had the old value 0.103.
/// "BASELINE=0.103 selfcal C" gives the old runs again, and "BASELINE=0.126"
/// the runs from 2026-12-08 to the hard table test of 2026-12-09.
let baseline = Double(ProcessInfo.processInfo.environment["BASELINE"] ?? "") ?? StereoBearing.baseline
/// Seconds. The noise of the stereo time of one sound.
/// "STEREO=100 selfcal C" sets it in microseconds.
let sigmaStereo = (Double(ProcessInfo.processInfo.environment["STEREO"] ?? "") ?? 15) / 1_000_000
/// Seconds. A fixed error of the stereo time: the first value for a source
/// on the half of one end of the iPhone, the second for the other half.
/// "OFFSETS=-38,118 selfcal C" sets the two in microseconds.
let stereoOffsets = (ProcessInfo.processInfo.environment["OFFSETS"] ?? "").split(separator: ",").compactMap { Double($0) }.map { $0 / 1_000_000 }
/// The fixed error for a sound with this true stereo time.
func stereoOffset(_ time: Double) -> Double {
    stereoOffsets.count == 2 ? (time < 0 ? stereoOffsets[0] : stereoOffsets[1]) : 0
}
let sigmaPair = 0.000_15
let wrongPairs = 0.12

func angleBetween(_ a: Double, _ b: Double) -> Double {
    var d = (a - b).truncatingRemainder(dividingBy: 2 * .pi)
    if d > .pi { d -= 2 * .pi }
    if d < -.pi { d += 2 * .pi }
    return abs(d) * 180 / .pi
}

func run(_ test: Case, seed: Int) -> Outcome {
    var random = Random(seed)
    let offset = random.range(-0.2, 0.2)
    let drift = random.range(8e-6, 24e-6) * (random.next() < 0.5 ? 1 : -1)
    var axis = random.range(0, 2 * .pi)
    let firstAxis = axis
    // The watch: on the desk or a little above, in reach of the iPhone.
    let reach = random.range(0.25, 0.60)
    var bearing = random.range(0, 2 * .pi)
    if test.isOnAxis { bearing = axis + (random.next() < 0.5 ? 0 : .pi) + random.bell(0.05) }
    var watch = (x: reach * cos(bearing), y: reach * sin(bearing), z: random.range(0.02, 0.10))
    let firstWatch = watch
    var phone = (x: 0.0, y: 0.0)
    // The places that sounds come from.
    var places: [(x: Double, y: Double, z: Double)] = []
    let center = random.range(0, 2 * .pi)
    var angles: [Double] = []
    var tries = 0
    while angles.count < test.sources, tries < 10_000 {
        tries += 1
        let angle = center + random.range(-0.5, 0.5) * test.sector * .pi / 180
        let gap = test.sector >= 360 ? 25.0 : min(25.0, test.sector / Double(test.sources) / 2)
        if angles.allSatisfy({ angleBetween($0, angle) >= gap }) { angles.append(angle) }
    }
    for angle in angles {
        let far = random.range(1.5, 4.0)
        places.append((far * cos(angle), far * sin(angle), random.range(-0.2, 0.8)))
    }
    let walkStart = random.range(0, 2 * .pi), walkTurns = random.range(0.6, 1.4) * (random.next() < 0.5 ? 1 : -1)

    func hear(_ source: (x: Double, y: Double, z: Double), at time: Double, section: Int,
              isClean: Bool, _ random: inout Random) -> SoundEvent {
        let ax = cos(axis), ay = sin(axis)
        func far(_ x: Double, _ y: Double, _ z: Double) -> Double {
            ((source.x - x) * (source.x - x) + (source.y - y) * (source.y - y) + (source.z - z) * (source.z - z)).squareRoot()
        }
        let left = far(phone.x + ax * baseline / 2, phone.y + ay * baseline / 2, 0)
        let right = far(phone.x - ax * baseline / 2, phone.y - ay * baseline / 2, 0)
        let stereo = (right - left) / c + stereoOffset(right - left) + random.bell(sigmaStereo)
        let cosine = min(max(stereo * c / baseline, -1), 1)
        var tau = offset + drift * time + (far(watch.x, watch.y, watch.z) - far(phone.x, phone.y, 0)) / c + random.bell(sigmaPair)
        if !isClean, random.next() < wrongPairs { tau = offset + drift * time + random.range(-0.004, 0.004) }
        return SoundEvent(time: time, cosine: cosine, axis: axis, tau: tau, section: section)
    }

    // The times of the sounds and of the changes.
    let count = Int(test.duration * test.rate / 60)
    let times = (0..<count).map { _ in random.range(0, test.duration) }.sorted()
    var changes: [(time: Double, isWatch: Bool)] = []
    for move in 0..<test.watchMoves {
        changes.append((test.duration * Double(move + 1) / Double(test.watchMoves + 1), true))
    }
    if test.phoneTurn != 0 { changes.append((test.duration * 0.45, false)) }
    changes.sort { $0.time < $1.time }
    let frameTurn = random.range(0, 2 * .pi)
    let known = test.isTurnKnown ? random.bell(test.compassError * .pi / 180) : 0
    var events: [SoundEvent] = []
    /// For each event the number of its place of sound, -1 for the person who walks.
    var origins: [Int] = []
    var moves: [WatchMove] = []
    var section = 0, nextChange = 0
    var lastHeading = random.range(0, 2 * .pi)
    for time in times {
        while nextChange < changes.count, changes[nextChange].time <= time {
            if changes[nextChange].isWatch {
                // The next move is not on the line of the move before.
                lastHeading += random.range(50, 130) * .pi / 180
                let far = random.range(0.15, 0.25)
                var dx = far * cos(lastHeading), dy = far * sin(lastHeading)
                let after = ((watch.x + dx) * (watch.x + dx) + (watch.y + dy) * (watch.y + dy)).squareRoot()
                if after < 0.2 || after > 0.75 {
                    dx = -dx
                    dy = -dy
                }
                watch.x += dx
                watch.y += dy
                // The watch reports the move in its own frame.
                let turn = test.isTurnKnown ? known : frameTurn
                moves.append(WatchMove(x: cos(turn) * dx + sin(turn) * dy + random.bell(0.03),
                                       y: -sin(turn) * dx + cos(turn) * dy + random.bell(0.03)))
                section += 1
            } else {
                axis += test.phoneTurn * .pi / 180
                phone = (random.bell(0.02), random.bell(0.02))
            }
            nextChange += 1
        }
        var origin = places.isEmpty ? -1 : Int(random.next() * Double(places.count)) % places.count
        var source = places.isEmpty ? (x: 0.0, y: 0.0, z: 0.0) : places[origin]
        if test.isWalking, random.next() < 0.6 || places.isEmpty {
            origin = -1
            let angle = walkStart + walkTurns * 2 * .pi * time / test.duration
            let far = 2.5 + 0.8 * sin(time / 17)
            source = (far * cos(angle), far * sin(angle), 0.5)
        }
        events.append(hear(source, at: time, section: section, isClean: false, &random))
        origins.append(origin)
    }
    // "ORACLE=1 selfcal C": each sound gets the mean cosine of all sounds
    // of its place of sound, as if the estimator knew the sources. This
    // is the most that a mean of the cosines can give.
    if ProcessInfo.processInfo.environment["ORACLE"] != nil {
        var sums: [String: (sum: Double, count: Double)] = [:]
        for (event, origin) in zip(events, origins) where origin >= 0 {
            let key = "\(origin) " + String(format: "%.2f", event.axis)
            sums[key, default: (0, 0)].sum += event.cosine
            sums[key, default: (0, 0)].count += 1
        }
        for index in events.indices where origins[index] >= 0 {
            let part = sums["\(origins[index]) " + String(format: "%.2f", events[index].axis)]!
            events[index].cosine = part.sum / part.count
        }
    }

    var estimator = SelfCalibration()
    // "SPREAD=0.6 selfcal C" makes the belief wider when the spread of the
    // sounds is above this value.
    if let value = Double(ProcessInfo.processInfo.environment["SPREAD"] ?? "") {
        estimator.usesSpread = true
        estimator.usualSpread = value
    }
    // "SIGMACOS=0.27 selfcal C" sets the error of the cosine in the model.
    // "PLACEVAR=1" lets that error grow with the distance of the place.
    if let value = Double(ProcessInfo.processInfo.environment["SIGMACOS"] ?? "") { estimator.sigmaCosine = value }
    if ProcessInfo.processInfo.environment["PLACEVAR"] != nil { estimator.usesPlaceVariance = true }
    // "MEANS=0.15 selfcal C" moves each cosine to the mean of the cosines near it.
    if let value = Double(ProcessInfo.processInfo.environment["MEANS"] ?? "") { estimator.cosineWindow = value }
    if let value = Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") { estimator.cosineRounds = value }
    if let value = Double(ProcessInfo.processInfo.environment["SIGMATAU"] ?? "") { estimator.sigmaTau = value / 1_000_000 }
    if test.isTurnKnown, test.watchMoves > 0 {
        // The compasses have an error, so the estimator tries turns near zero.
        estimator.turns = [-24, -12, 0, 12, 24].map { $0 * .pi / 180 }
    }
    if !test.isTurnKnown, test.watchMoves > 0 {
        estimator.turns = stride(from: 0.0, to: 360.0, by: 10.0).map { $0 * .pi / 180 }
        estimator.step = 0.025
    }
    if test.hasRange {
        estimator.knownReach = (firstWatch.x * firstWatch.x + firstWatch.y * firstWatch.y + firstWatch.z * firstWatch.z).squareRoot() + random.bell(0.015)
    }
    var outcome = Outcome()
    outcome.truePlace = (firstWatch.x, firstWatch.y)
    outcome.sounds = events.count
    guard var solution = estimator.solve(events: events, moves: moves) else { return outcome }
    outcome.hasAnswer = true
    outcome.bestPlace = (solution.x, solution.y)
    outcome.massOfPlace = solution.massOfPlace
    outcome.massOfPair = solution.massOfPair
    outcome.groups = solution.groups
    outcome.spread = solution.spread
    outcome.groupSpread = solution.groupSpread
    outcome.errorOfReach = (solution.x * solution.x + solution.y * solution.y).squareRoot() - (firstWatch.x * firstWatch.x + firstWatch.y * firstWatch.y).squareRoot()
    func far(_ a: (x: Double, y: Double), _ x: Double, _ y: Double) -> Double {
        ((a.x - x) * (a.x - x) + (a.y - y) * (a.y - y)).squareRoot()
    }
    let other = estimator.mirror(solution, axis: firstAxis)
    outcome.errorOfPlace = far((solution.x, solution.y), firstWatch.x, firstWatch.y)
    outcome.errorOfPair = min(outcome.errorOfPlace, far((other.x, other.y), firstWatch.x, firstWatch.y))
    outcome.errorOfDrift = abs(solution.drift - drift) * 1e6
    if usesSplit { outcome.splits = splitCheck(estimator, events: events, moves: moves, axis: firstAxis) }
    outcome.across = abs(-solution.x * sin(firstAxis) + solution.y * cos(firstAxis))
    // When nothing moved, sound can not tell the two sides apart. The
    // tests of single sounds then use the side that is right.
    let isStill = test.watchMoves == 0 && test.phoneTurn == 0
    outcome.isStill = isStill
    if isStill, outcome.errorOfPair < outcome.errorOfPlace { solution = other }
    outcome.trueAcross = abs(-(watch.x - phone.x) * sin(axis) + (watch.y - phone.y) * cos(axis))
    // New sounds from all around, after the record.
    for _ in 0..<24 {
        let angle = random.range(0, 2 * .pi), distance = random.range(1.5, 4.0)
        let source = (x: distance * cos(angle), y: distance * sin(angle), z: random.range(-0.2, 0.8))
        let event = hear(source, at: test.duration + 1, section: section, isClean: true, &random)
        let direction = estimator.direction(of: event, with: solution)
        let truth = atan2(source.y - phone.y, source.x - phone.x)
        let fromAxis = acos(event.cosine)
        let alone = min(angleBetween(axis + fromAxis, truth), angleBetween(axis - fromAxis, truth))
        let error = angleBetween(direction.bearing, truth)
        outcome.tests.append((direction.massNear >= 0.9, error <= 30, error,
                              alone, abs(event.cosine) > 0.85))
        outcome.masses.append(direction.massNear)
        outcome.bearings.append((truth * 180 / .pi, direction.bearing * 180 / .pi))
    }
    if test.restartSounds > 0 {
        // The watch goes to a new place. Nothing tells where.
        let newReach = random.range(0.25, 0.60), newBearing = random.range(0, 2 * .pi)
        watch = (newReach * cos(newBearing), newReach * sin(newBearing), random.range(0.02, 0.10))
        var later: [SoundEvent] = []
        for index in 0..<test.restartSounds {
            let source = places[Int(random.next() * Double(places.count)) % places.count]
            later.append(hear(source, at: test.duration + 5 + Double(index) * 60 / test.rate, section: 0, isClean: false, &random))
        }
        let range = (watch.x * watch.x + watch.y * watch.y + watch.z * watch.z).squareRoot() + random.bell(0.015)
        for count in [3, 5, 8, 12, 20] where count <= later.count {
            let part = Array(later.prefix(count))
            func answer(_ line: SelfCalibration.KnownLine?) -> (mass: Double, groups: Int, error: Double)? {
                var next = SelfCalibration()
                next.knownLine = line
                if test.hasRange { next.knownReach = range }
                guard let found = next.solve(events: part, moves: []) else { return nil }
                let image = next.mirror(found, axis: axis)
                return (found.massOfPair, found.groups, min(far((found.x, found.y), watch.x, watch.y), far((image.x, image.y), watch.x, watch.y)))
            }
            // The error of the old line grows with the time since its sounds.
            let line = SelfCalibration.KnownLine(offset: solution.offset, drift: solution.drift, time: solution.middle, sigma: 0.000_15)
            outcome.restarts.append((count, answer(line), answer(nil)))
        }
    }
    if CommandLine.arguments.contains("why"), outcome.massOfPair >= 0.9, outcome.errorOfPair > 0.10 {
        var probe = estimator
        probe.minReach = 0; probe.maxReach = 0.02; probe.step = 0.01
        let ax = cos(firstAxis), ay = sin(firstAxis)
        func turned(_ x: Double, _ y: Double) -> String { String(format: "(%+.2f along, %+.2f across)", x * ax + y * ay, -x * ay + y * ax) }
        let used = Set(events.map { String(format: "%.0f", acos($0.cosine) * 180 / .pi) }).sorted()
        print("  seed \(seed): truth \(turned(firstWatch.x, firstWatch.y)), answer \(turned(solution.x, solution.y)), mass \(String(format: "%.2f", outcome.massOfPair)), angles from the axis \(used.count)")
    }
    return outcome
}

func median(_ values: [Double], _ part: Double = 0.5) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted[min(Int(Double(sorted.count) * part), sorted.count - 1)]
}

let cases: [String: Case] = [
    "A": Case(name: "A one place of sound", sources: 1),
    "B": Case(name: "B three places of sound", sources: 3),
    "C": Case(name: "C five places of sound", sources: 5),
    "D": Case(name: "D five places and one person who walks", sources: 5, isWalking: true),
    "E": Case(name: "E five places, all in a quarter of the circle", sources: 5, sector: 90),
    "F": Case(name: "F five places, one minute", duration: 60, sources: 5),
    "G": Case(name: "G five places, ten minutes", duration: 600, sources: 5),
    "H": Case(name: "H five places, the watch moves one time, compass", sources: 5, watchMoves: 1),
    "I": Case(name: "I five places, the watch moves two times, no compass", sources: 5, watchMoves: 2, isTurnKnown: false, runs: 42),
    "J": Case(name: "J five places, the iPhone turns 60 degrees", sources: 5, phoneTurn: 60),
    "K": Case(name: "K quiet room, four sounds", rate: 1.4, sources: 2),
    "L": Case(name: "L five places, the watch on the line of the axis", sources: 5, isOnAxis: true),
    "M": Case(name: "M three places, the watch moves one time, compass", sources: 3, watchMoves: 1),
    "O": Case(name: "O five places, one minute, 19 sounds, UWB distance", duration: 60, sources: 5, hasRange: true),
    "P": Case(name: "P five places, one minute, 57 sounds, no UWB", duration: 60, rate: 57, sources: 5),
    "Q": Case(name: "Q five places, one minute, 57 sounds, UWB distance", duration: 60, rate: 57, sources: 5, hasRange: true),
    "R": Case(name: "R five places, 30 seconds, 28 sounds, UWB distance", duration: 30, rate: 57, sources: 5, hasRange: true),
    "S": Case(name: "S three places, three minutes, UWB distance", sources: 3, hasRange: true),
    "T": Case(name: "T five places, 20 seconds, 19 sounds, UWB distance", duration: 20, rate: 57, sources: 5, hasRange: true),
    "U": Case(name: "U two places, one minute, 57 sounds, UWB distance", duration: 60, rate: 57, sources: 2, hasRange: true),
    "N": Case(name: "N one person who walks, nothing else", sources: 0, isWalking: true),
    "V": Case(name: "V five places, then a motion without a measure, new sounds", sources: 5, restartSounds: 20),
    "W": Case(name: "W five places with UWB, then a motion without a measure, new sounds", sources: 5, hasRange: true, restartSounds: 20),
    "X": Case(name: "X three places with UWB, then a motion without a measure, new sounds", sources: 3, hasRange: true, restartSounds: 20),
]

if CommandLine.arguments.contains("legs") {
    reportLegs()
    exit(0)
}
if CommandLine.arguments.contains("usual") {
    reportUsual()
    exit(0)
}
let wanted = CommandLine.arguments.dropFirst().filter { cases[$0] != nil }
let names = wanted.isEmpty ? cases.keys.sorted() : Array(wanted)
/// The share of the belief that makes a place sure. "SURE=0.7 selfcal C" tries another value.
let sure = Double(ProcessInfo.processInfo.environment["SURE"] ?? "") ?? 0.9
let sideSure = Double(ProcessInfo.processInfo.environment["SIDE"] ?? "") ?? 0.9
/// The groups of angles that a place with the old clock line needs to be sure.
let lineGroups = Int(ProcessInfo.processInfo.environment["LINEGROUPS"] ?? "") ?? 2
/// "DURATION=300 selfcal C" sets the seconds of record of each wanted case.
let durationOverride = Double(ProcessInfo.processInfo.environment["DURATION"] ?? "")
for name in names {
    var test = cases[name]!
    if let durationOverride { test.duration = durationOverride }
    var outcomes = [Outcome](repeating: Outcome(), count: test.runs)
    let lock = NSLock()
    let start = Date()
    DispatchQueue.concurrentPerform(iterations: test.runs) { index in
        let outcome = run(test, seed: 1000 + index)
        lock.lock()
        outcomes[index] = outcome
        lock.unlock()
    }
    let answered = outcomes.filter(\.hasAnswer)
    let pair = answered.filter { $0.massOfPair >= sure && $0.groups >= 4 }
    let pairWrong = pair.filter { $0.errorOfPair > 0.10 }
    let pairFar = pair.filter { $0.errorOfPair > 0.20 }
    // Near the axis a place and its mirror image are the same place.
    let place = pair.filter { $0.massOfPlace >= sideSure && $0.across > 0.10 }
    let placeWrong = place.filter { $0.errorOfPlace > 0.10 }
    // After a move or a turn the estimator must know the side by itself.
    let tests = pair.filter { $0.errorOfPair <= 0.10 && ($0.isStill || ($0.massOfPlace >= sideSure && $0.across > 0.10)) }.flatMap(\.tests)
    let decided = tests.filter(\.isDecided)
    let wrongSide = decided.filter { !$0.isRight }
    let ends = decided.filter { $0.isNearEnd && $0.isRight }
    let sides = decided.filter { !$0.isNearEnd && $0.isRight }
    func percent(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.0f%%", 100 * Double(a) / Double(b)) }
    if let runsPath {
        let lines = outcomes.enumerated().map { index, run -> String in
            let isSure = run.hasAnswer && run.massOfPair >= sure && run.groups >= 4
            // The side counts only away from the axis, as in the summary.
            let side = !isSure ? "na" : (run.massOfPlace >= sideSure && run.across > 0.10 ? "1" : "0")
            return [name, variant, "\(index)", "\(1000 + index)", cell(run.truePlace.x), cell(run.truePlace.y), cell(run.bestPlace.x), cell(run.bestPlace.y),
                    run.hasAnswer ? cell(100 * run.errorOfPair, 2) : "na", run.hasAnswer ? cell(100 * run.errorOfPlace, 2) : "na",
                    run.hasAnswer ? cell(run.massOfPair, 3) : "na", run.hasAnswer ? cell(run.massOfPlace, 3) : "na",
                    "\(run.groups)", isSure ? "1" : "0", side, "\(run.sounds)", run.hasAnswer ? "1" : "0"].joined(separator: ",")
        }
        append(lines, to: runsPath, header: "case,variant,run,seed,true_x_m,true_y_m,est_x_m,est_y_m,error_cm,error_side_cm,belief,belief_side,groups,sure,mirror_resolved,sounds_used,has_answer")
    }
    if let testsPath {
        var lines: [String] = []
        for (index, run) in outcomes.enumerated() where run.hasAnswer {
            // The summary counts the test sounds of these runs only.
            let isCounted = run.massOfPair >= sure && run.groups >= 4 && run.errorOfPair <= 0.10
                && (run.isStill || (run.massOfPlace >= sideSure && run.across > 0.10))
            for (sound, item) in run.tests.enumerated() {
                lines.append([name, variant, "\(index)", "\(sound)", cell(run.bearings[sound].truth, 1), cell(run.bearings[sound].answer, 1),
                              cell(item.fused, 1), cell(item.alone, 1), item.isDecided ? "1" : "0", item.isNearEnd ? "1" : "0",
                              isCounted ? "1" : "0"].joined(separator: ","))
            }
        }
        append(lines, to: testsPath, header: "case,variant,run,sound,true_deg,est_deg,error_deg,error_phone_alone_deg,one_direction,near_end,run_in_summary")
    }
    print(test.name + (durationOverride == nil ? "" : String(format: " (record of %.0f s)", test.duration)))
    print(String(format: "  %d runs, %d sounds each, %.0f s for the case", test.runs, Int(test.duration * test.rate / 60), Date().timeIntervalSince(start)))
    print(String(format: "  place sure up to the mirror image: %d of %d (wrong by more than 10 cm: %d, by more than 20 cm: %d). place sure with the side: %d (wrong: %d)",
                 pair.count, test.runs, pairWrong.count, pairFar.count, place.count, placeWrong.count))
    if usesSplit {
        reportSplit(outcomes.map { ($0.hasAnswer && $0.massOfPair >= sure && $0.groups >= 4, $0.errorOfPair, $0.splits, 4) }, indent: "  ")
    }
    if let splitRunsPath {
        let lines = outcomes.enumerated().map { index, run -> String in
            let isSure = run.hasAnswer && run.massOfPair >= sure && run.groups >= 4
            var cells = [name, variant, "\(index)", "\(1000 + index)", "1", isSure ? "1" : "0", run.hasAnswer ? cell(100 * run.errorOfPair, 2) : "na",
                         run.hasAnswer ? cell(run.massOfPair, 3) : "na", "\(run.groups)", "\(run.sounds)"]
            for kind in 0..<splitNames.count {
                let split = run.splits.count > kind ? run.splits[kind] : (gap: Double.nan, groups: 0)
                cells += [cell(100 * split.gap, 2), "\(split.groups)"]
            }
            return cells.joined(separator: ",")
        }
        append(lines, to: splitRunsPath, header: splitRunsHeader)
    }
    print(String(format: "  error of the place, all runs: median %.1f cm, 90%% under %.1f cm. error of the drift: median %.1f ppm",
                 100 * median(answered.map(\.errorOfPair)), 100 * median(answered.map(\.errorOfPair), 0.9), median(answered.map(\.errorOfDrift))))
    do {
        let right = answered.filter { $0.errorOfPair <= 0.10 }.map(\.spread), wrong = answered.filter { $0.errorOfPair > 0.10 }.map(\.spread)
        print(String(format: "  distance of the best place minus the true distance: 10%% %+.1f cm, median %+.1f cm, 90%% %+.1f cm",
                     100 * median(answered.map(\.errorOfReach), 0.1), 100 * median(answered.map(\.errorOfReach)), 100 * median(answered.map(\.errorOfReach), 0.9)))
        print(String(format: "  spread of the sounds: all runs 10%% %.2f, median %.2f, 90%% %.2f. runs with a right place: median %.2f (%d runs). runs with a wrong place: median %.2f (%d runs)",
                     median(answered.map(\.spread), 0.1), median(answered.map(\.spread)), median(answered.map(\.spread), 0.9), median(right), right.count, median(wrong), wrong.count))
    }
    do {
        let right = answered.filter { $0.errorOfPair <= 0.10 }.map(\.groupSpread), wrong = answered.filter { $0.errorOfPair > 0.10 }.map(\.groupSpread)
        print(String(format: "  spread of the groups: all runs 10%% %.2f, median %.2f, 90%% %.2f. runs with a right place: median %.2f, 90%% %.2f (%d runs). runs with a wrong place: 10%% %.2f, median %.2f (%d runs)",
                     median(answered.map(\.groupSpread), 0.1), median(answered.map(\.groupSpread)), median(answered.map(\.groupSpread), 0.9), median(right), median(right, 0.9), right.count, median(wrong, 0.1), median(wrong), wrong.count))
    }
    if test.restartSounds > 0 {
        // Only runs where the first answer was sure and right can hand on a good line.
        let good = pair.filter { $0.errorOfPair <= 0.10 }
        print("  after the motion, in the \(good.count) runs with a sure and right first place (groups needed: \(lineGroups) with the old clock line, 4 without):")
        for index in 0..<(good.first?.restarts.count ?? 0) {
            let rows = good.map { $0.restarts[index] }
            func text(_ values: [(mass: Double, groups: Int, error: Double)?], groups: Int) -> String {
                let all = values.compactMap { $0 }
                let certain = all.filter { $0.mass >= sure && $0.groups >= groups }
                return String(format: "sure %d (wrong by more than 10 cm: %d), median error of all %.1f cm", certain.count, certain.filter { $0.error > 0.10 }.count, 100 * median(all.map(\.error)))
            }
            print("    \(rows[0].sounds) new sounds: with the old clock line: \(text(rows.map(\.withLine), groups: lineGroups)). without: \(text(rows.map(\.fresh), groups: 4))")
        }
    }
    if CommandLine.arguments.contains("unsure") {
        // One bearing for each new sound from the best place, also when
        // the place is not sure. Only the sounds at the sides of the axis:
        // near the ends the two mirror bearings are almost the same.
        func rows(_ runs: [Outcome], _ name: String) {
            var all: [(mass: Double, isRight: Bool)] = []
            for run in runs { for (test, mass) in zip(run.tests, run.masses) where !test.isNearEnd { all.append((mass, test.isRight)) } }
            var text = "  \(name) (\(runs.count) runs):"
            for needed in [0.0, 0.6, 0.8, 0.9] {
                let one = all.filter { $0.mass >= needed }
                text += String(format: " belief %.1f: one bearing %@, wrong %@.", needed, percent(one.count, all.count), percent(one.filter { !$0.isRight }.count, one.count))
            }
            print(text)
        }
        func isSure(_ run: Outcome) -> Bool { run.massOfPair >= sure && run.groups >= 4 }
        rows(answered.filter(isSure), "place sure")
        rows(answered.filter { !isSure($0) }, "place not sure")
        rows(answered.filter { !isSure($0) && $0.massOfPair >= 0.5 }, "place not sure, belief 0.5 or more")
        rows(answered.filter { $0.massOfPair < 0.5 }, "place belief under 0.5")
        for groups in 0...4 {
            rows(answered.filter { !isSure($0) && $0.massOfPair >= 0.5 && $0.groups == groups }, "not sure, belief 0.5 or more, \(groups) groups")
        }
        for (low, high) in [(0.0, 0.3), (0.3, 0.5), (0.5, 0.7), (0.7, 0.9), (0.9, 1.01)] {
            rows(answered.filter { $0.groups >= 2 && $0.massOfPair >= low && $0.massOfPair < high }, "2 groups or more, place belief \(low) to \(high)")
        }
    }
    if !tests.isEmpty, CommandLine.arguments.contains("across") {
        for (low, high) in [(0.0, 0.05), (0.05, 0.10), (0.10, 0.15), (0.15, 0.20), (0.20, 0.30), (0.30, 0.70)] {
            let part = pair.filter { $0.errorOfPair <= 0.10 && $0.trueAcross >= low && $0.trueAcross < high }.flatMap(\.tests).filter { !$0.isNearEnd }
            let one = part.filter(\.isDecided)
            print(String(format: "  watch %.0f to %.0f cm from the line of the axis: one bearing for %@ of the sounds not near the ends, wrong %@ (%d sounds)",
                         100 * low, 100 * high, percent(one.count, part.count), percent(one.filter { !$0.isRight }.count, one.count), part.count))
        }
    }
    if !tests.isEmpty {
        print("  new sounds in the runs with a right place: one bearing for \(percent(decided.count, tests.count)), of these wrong by more than 30 degrees \(percent(wrongSide.count, decided.count))")
        print(String(format: "  error of the bearing at the sides of the axis: iPhone alone %.1f, with the watch %.1f degrees (90%%: %.1f and %.1f)",
                     median(sides.map(\.alone)), median(sides.map(\.fused)), median(sides.map(\.alone), 0.9), median(sides.map(\.fused), 0.9)))
        print(String(format: "  error of the bearing near the ends of the axis: iPhone alone %.1f, with the watch %.1f degrees (90%%: %.1f and %.1f)",
                     median(ends.map(\.alone)), median(ends.map(\.fused)), median(ends.map(\.alone), 0.9), median(ends.map(\.fused), 0.9)))
    }
}
