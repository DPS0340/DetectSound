import Foundation

// The watch rests at one place after the other. Between two places there
// is a motion that no sensor measured. The sources of sound stay. This
// simulation shows what the tracks of the sources add to the answer of
// each single place, and how the clock difference lasts through the chain.
// Run: selfcal legs [L1 L2 ...]

struct LegCase {
    var name: String
    var sources = 5
    var hasRange = true
    var legs = 4
    var firstSounds = 57
    var firstTime = 180.0
    var laterSounds = 12
    var laterTime = 40.0
    /// The share of the later places where the assumed side of the watch is wrong.
    var wrongSide = 0.3
    var runs = 200
}

struct Counts {
    var all = 0, one = 0, wrong = 0
    mutating func add(_ isWrong: Bool?) {
        all += 1
        if let isWrong {
            one += 1
            if isWrong { wrong += 1 }
        }
    }
    static func + (a: Counts, b: Counts) -> Counts { Counts(all: a.all + b.all, one: a.one + b.one, wrong: a.wrong + b.wrong) }
}

struct LegOutcome {
    var hasAnswer = false, isSure = false, isLikely = false, usesOldClock = false
    var error = Double.nan
    /// The assumed side of the watch was wrong, and the tracks said so.
    var wasWrongSide = false, isFlipped = false
    /// One bearing for a new sound: from the tracks before the new place
    /// is known, from the place alone, from the tracks, and as the app does.
    var early = Counts(), single = Counts(), tracks = Counts(), both = Counts()
    /// The tracks, in parts: with a sure side, with a likely side, and for
    /// a source that has another source near its mirror place.
    var trackSure = Counts(), trackLikely = Counts(), trackTwin = Counts(), trackAlone = Counts()
    /// For the file of the runs.
    var truePlace = (x: Double.nan, y: Double.nan), bestPlace = (x: Double.nan, y: Double.nan)
    var mass = Double.nan
    var groups = 0, sounds = 0
    /// For the split rule: one value for each way to split the sounds, and
    /// the answer of the present rule before a split rule changed it.
    var splits: [(gap: Double, groups: Int)] = []
    var wasSure = false
}

func runLegs(_ test: LegCase, seed: Int, isChained: Bool) -> [LegOutcome] {
    var random = Random(seed)
    let offset = random.range(-0.2, 0.2)
    let drift = random.range(8e-6, 24e-6) * (random.next() < 0.5 ? 1 : -1)
    let axis = random.range(0, 2 * .pi)
    var angles: [Double] = []
    while angles.count < test.sources {
        let angle = random.range(0, 2 * .pi)
        if angles.allSatisfy({ angleBetween($0, angle) >= 25 }) { angles.append(angle) }
    }
    let places = angles.map { angle -> (x: Double, y: Double, z: Double) in
        let far = random.range(1.5, 4.0)
        return (far * cos(angle), far * sin(angle), random.range(-0.2, 0.8))
    }
    var watch = (x: 0.0, y: 0.0, z: 0.0)
    func hear(_ source: (x: Double, y: Double, z: Double), at time: Double, _ random: inout Random) -> SoundEvent {
        let ax = cos(axis), ay = sin(axis)
        func far(_ x: Double, _ y: Double, _ z: Double) -> Double {
            ((source.x - x) * (source.x - x) + (source.y - y) * (source.y - y) + (source.z - z) * (source.z - z)).squareRoot()
        }
        let ideal = (far(-ax * baseline / 2, -ay * baseline / 2, 0) - far(ax * baseline / 2, ay * baseline / 2, 0)) / c
        let stereo = ideal + stereoOffset(ideal) + random.bell(sigmaStereo)
        let cosine = min(max(stereo * c / baseline, -1), 1)
        var tau = offset + drift * time + (far(watch.x, watch.y, watch.z) - far(0, 0, 0)) / c + random.bell(sigmaPair)
        if random.next() < wrongPairs { tau = offset + drift * time + random.range(-0.004, 0.004) }
        return SoundEvent(time: time, cosine: cosine, axis: axis, tau: tau, section: 0)
    }
    func compass(_ angle: Double) -> Double { ((90 - angle * 180 / .pi).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    /// The two mirror bearings of a sound, as the app names them.
    func bearings(_ event: SoundEvent) -> (first: Double, second: Double) {
        let angle = acos(event.cosine)
        return (compass(axis - angle), compass(axis + angle))
    }
    func isWrong(_ bearing: Double, _ source: (x: Double, y: Double, z: Double)) -> Bool {
        angleBetween((90 - bearing) * .pi / 180, atan2(source.y, source.x)) > 30
    }
    let top = compass(axis)
    let tracker = SourceTracks()
    var clock: SelfCalibration.KnownLine?, oldClock: SelfCalibration.KnownLine?
    var now = 0.0
    var outcomes: [LegOutcome] = []
    for leg in 0..<test.legs {
        var outcome = LegOutcome()
        let reach = random.range(0.25, 0.60), bearing = random.range(0, 2 * .pi)
        watch = (reach * cos(bearing), reach * sin(bearing), random.range(0.02, 0.10))
        oldClock = clock ?? oldClock
        clock = nil
        outcome.wasWrongSide = leg > 0 && random.next() < test.wrongSide
        let part = "\(leg)"
        // New sounds of the known sources, before the new place is known.
        for source in places {
            for _ in 0..<2 {
                let event = hear(source, at: now + 1, &random)
                guard abs(event.cosine) <= 0.85 else { continue }
                let two = bearings(event)
                outcome.early.add(tracker.side(first: two.first, second: two.second, top: top, time: now).map { isWrong($0.bearing, source) })
            }
        }
        let count = leg == 0 ? test.firstSounds : test.laterSounds, span = leg == 0 ? test.firstTime : test.laterTime
        let times = (0..<count).map { _ in now + random.range(0, span) }.sorted()
        let heard = times.map { time -> (event: SoundEvent, source: Int) in
            let source = Int(random.next() * Double(places.count)) % places.count
            return (hear(places[source], at: time, &random), source)
        }
        now += span + 5
        let events = heard.map(\.event)
        var estimator = SelfCalibration()
        if test.hasRange {
            estimator.knownReach = (watch.x * watch.x + watch.y * watch.y + watch.z * watch.z).squareRoot() + random.bell(0.015)
        }
        // The calculation of the app.
        var used = oldClock
        if let line = used { used?.sigma = max(line.sigma, 0.000_15) + 1e-6 * max(now - line.time, 0) }
        var solution = used == nil || events.count >= 30 ? estimator.solve(events: events, moves: []) : nil
        let isOwnSure = solution.map { $0.massOfPair >= 0.9 && $0.groups >= 4 } ?? false
        // The estimator that gave the answer, for the split rule.
        var final = estimator
        if let used, !isOwnSure {
            var withClock = estimator
            withClock.knownLine = used
            solution = withClock.solve(events: events, moves: [])
            outcome.usesOldClock = true
            final = withClock
        }
        outcome.truePlace = (watch.x, watch.y)
        outcome.sounds = events.count
        defer { outcomes.append(outcome) }
        guard let solution else {
            for item in heard {
                let two = bearings(item.event)
                _ = tracker.add(time: item.event.time, first: two.first, second: two.second, top: top, part: part, logOdds: nil, isAssumed: true)
            }
            continue
        }
        outcome.hasAnswer = true
        outcome.bestPlace = (solution.x, solution.y)
        outcome.mass = solution.massOfPair
        outcome.groups = solution.groups
        outcome.isSure = solution.massOfPair >= 0.9 && (outcome.usesOldClock || solution.groups >= 4)
        outcome.wasSure = outcome.isSure
        if usesSplit {
            outcome.splits = splitCheck(final, events: events, moves: [], axis: axis)
            // With "SPLITRULE" the rule decides in the chain: a place that
            // fails it hands no clock difference on.
            if let rule = appliedSplitRule, outcome.isSure, !rule.passes(outcome.splits, neededGroups: outcome.usesOldClock ? 0 : 4) { outcome.isSure = false }
        }
        outcome.isLikely = !outcome.isSure && solution.massOfPair >= 0.7 && (outcome.usesOldClock || solution.groups >= 2)
        let image = estimator.mirror(solution, axis: axis)
        func far(_ a: SelfCalibration.Solution) -> Double {
            ((a.x - watch.x) * (a.x - watch.x) + (a.y - watch.y) * (a.y - watch.y)).squareRoot()
        }
        outcome.error = min(far(solution), far(image))
        if outcome.isSure, !outcome.usesOldClock {
            clock = SelfCalibration.KnownLine(offset: solution.offset, drift: solution.drift, time: solution.middle, sigma: 0)
        } else if outcome.isSure, isChained, let used {
            clock = SelfCalibration.KnownLine(offset: solution.offset, drift: solution.drift, time: solution.middle, sigma: used.sigma)
        }
        // The side of the watch that the app shows: the wrist side.
        let right = far(solution) <= far(image) ? solution : image, wrong = far(solution) <= far(image) ? image : solution
        let shown = outcome.wasWrongSide ? wrong : right, other = outcome.wasWrongSide ? right : wrong
        let hasPlace = outcome.isSure || outcome.isLikely
        for item in heard {
            let two = bearings(item.event)
            let odds = hasPlace ? -estimator.logOdds(of: item.event, with: shown, placeError: outcome.isSure ? 0.03 : 0.08) : nil
            _ = tracker.add(time: item.event.time, first: two.first, second: two.second, top: top, part: part, logOdds: odds, isAssumed: true)
        }
        outcome.isFlipped = tracker.isFlipped(part)
        // New sounds of the known sources at this place.
        for source in places {
            for _ in 0..<2 {
                let event = hear(source, at: now - 2, &random)
                guard abs(event.cosine) <= 0.85 else { continue }
                let two = bearings(event)
                var alone: Double?
                if hasPlace {
                    let direction = estimator.direction(of: event, with: shown)
                    if direction.massNear >= 0.8 { alone = compass(direction.bearing) }
                }
                outcome.single.add(alone.map { isWrong($0, source) })
                let track = tracker.side(first: two.first, second: two.second, top: top, time: now)
                outcome.tracks.add(track.map { isWrong($0.bearing, source) })
                if let track {
                    if track.isSure { outcome.trackSure.add(isWrong(track.bearing, source)) } else { outcome.trackLikely.add(isWrong(track.bearing, source)) }
                }
                let mirrorPlace = 2 * axis - atan2(source.y, source.x)
                let hasTwin = places.contains { angleBetween(atan2($0.y, $0.x), mirrorPlace) < 25 && angleBetween(atan2($0.y, $0.x), atan2(source.y, source.x)) > 1 }
                if hasTwin { outcome.trackTwin.add(track.map { isWrong($0.bearing, source) }) } else { outcome.trackAlone.add(track.map { isWrong($0.bearing, source) }) }
                // The app: a flipped part gives the mirror bearing of the place.
                var fused: Double?
                if hasPlace {
                    let direction = estimator.direction(of: event, with: tracker.isFlipped(part) ? other : shown)
                    if direction.massNear >= 0.8 { fused = compass(direction.bearing) }
                }
                var picked: Double?
                if let track, track.isSure { picked = track.bearing }
                else if let fused, outcome.isSure { picked = fused }
                else if let track { picked = track.bearing }
                else { picked = fused }
                outcome.both.add(picked.map { isWrong($0, source) })
            }
        }
    }
    return outcomes
}

let legCases: [String: LegCase] = [
    "L1": LegCase(name: "L1 five sources, UWB, four places of the watch"),
    "L2": LegCase(name: "L2 five sources, no UWB, four places of the watch", hasRange: false),
    "L3": LegCase(name: "L3 three sources, UWB, four places of the watch", sources: 3),
    "L4": LegCase(name: "L4 five sources, UWB, eight places, 8 sounds at each later place", legs: 8, laterSounds: 8, laterTime: 25),
    "L5": LegCase(name: "L5 five sources, UWB, four places, the assumed side is always right", wrongSide: 0),
]

private func percent(_ part: Int, _ whole: Int) -> String {
    whole == 0 ? "-" : String(format: "%.0f%%", 100 * Double(part) / Double(whole))
}

func reportLegs() {
    let wanted = CommandLine.arguments.dropFirst().filter { legCases[$0] != nil }
    let isChained = ProcessInfo.processInfo.environment["CHAIN"] != "0"
    // Other limits of the tracks, to see what they change.
    if let value = Double(ProcessInfo.processInfo.environment["FLIP"] ?? "") { SourceTracks.flipScore = value }
    if let value = Double(ProcessInfo.processInfo.environment["LIKELY"] ?? "") { SourceTracks.likelyScore = value }
    if let value = Double(ProcessInfo.processInfo.environment["SURESCORE"] ?? "") { SourceTracks.sureScore = value }
    // "PARTSOUNDS=inf" sets no limit.
    if let value = Double(ProcessInfo.processInfo.environment["PARTSOUNDS"] ?? "") { SourceTracks.soundsOfPart = value }
    func share(_ counts: Counts) -> String {
        "one bearing \(percent(counts.one, counts.all)), wrong \(percent(counts.wrong, counts.one))"
    }
    for name in wanted.isEmpty ? legCases.keys.sorted() : Array(wanted) {
        let test = legCases[name]!
        var all = [[LegOutcome]](repeating: [], count: test.runs)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: test.runs) { index in
            let outcome = runLegs(test, seed: 5000 + index, isChained: isChained)
            lock.lock()
            all[index] = outcome
            lock.unlock()
        }
        if let runsPath {
            // One line for each place of the watch in each run.
            var lines: [String] = []
            for (index, run) in all.enumerated() {
                for (leg, row) in run.enumerated() {
                    lines.append([name, variant, "\(index)", "\(5000 + index)", "\(leg + 1)", cell(row.truePlace.x), cell(row.truePlace.y),
                                  cell(row.bestPlace.x), cell(row.bestPlace.y), row.hasAnswer ? cell(100 * row.error, 2) : "na", cell(row.mass, 3),
                                  "\(row.groups)", row.isSure ? "1" : "0", row.isLikely ? "1" : "0", row.usesOldClock ? "1" : "0",
                                  row.wasWrongSide ? "1" : "0", row.isFlipped ? "1" : "0", "\(row.sounds)", row.hasAnswer ? "1" : "0"].joined(separator: ","))
                }
            }
            append(lines, to: runsPath, header: "case,variant,run,seed,place,true_x_m,true_y_m,est_x_m,est_y_m,error_cm,belief,groups,sure,likely,old_clock,wrong_assumed_side,side_turned,sounds_used,has_answer")
        }
        if let splitRunsPath {
            var lines: [String] = []
            for (index, run) in all.enumerated() {
                for (leg, row) in run.enumerated() {
                    var cells = [name, variant, "\(index)", "\(5000 + index)", "\(leg + 1)", row.wasSure ? "1" : "0", row.hasAnswer ? cell(100 * row.error, 2) : "na",
                                 cell(row.mass, 3), "\(row.groups)", "\(row.sounds)"]
                    for kind in 0..<splitNames.count {
                        let split = row.splits.count > kind ? row.splits[kind] : (gap: Double.nan, groups: 0)
                        cells += [cell(100 * split.gap, 2), "\(split.groups)"]
                    }
                    lines.append(cells.joined(separator: ",") + "," + (row.usesOldClock ? "1" : "0"))
                }
            }
            append(lines, to: splitRunsPath, header: splitRunsHeader + ",old_clock")
        }
        print(test.name + (isChained ? "" : " (the clock difference is not renewed along the chain)"))
        for leg in 0..<test.legs {
            let rows = all.map { $0[leg] }
            let sure = rows.filter(\.isSure), likely = rows.filter(\.isLikely)
            let wrongSides = rows.filter { $0.wasWrongSide && ($0.isSure || $0.isLikely) }
            let rightSides = rows.filter { !$0.wasWrongSide && ($0.isSure || $0.isLikely) }
            print(String(format: "  place %d: sure %d (wrong by more than 10 cm: %d), likely %d, median error %.1f cm, with the old clock %d. wrong assumed side found: %@, right side turned by error: %@",
                         leg + 1, sure.count, sure.filter { $0.error > 0.10 }.count, likely.count, 100 * median(rows.filter(\.hasAnswer).map(\.error)),
                         rows.filter(\.usesOldClock).count, percent(wrongSides.filter(\.isFlipped).count, wrongSides.count), percent(rightSides.filter(\.isFlipped).count, rightSides.count)))
            if usesSplit {
                if let rule = appliedSplitRule { print("    the chain uses the rule: \(rule.name). the lines below start from the answers of the present rule in this chain") }
                reportSplit(rows.map { ($0.hasAnswer && $0.wasSure, $0.error, $0.splits, $0.usesOldClock ? 0 : 4) }, indent: "    ")
            }
            func sum(_ path: KeyPath<LegOutcome, Counts>) -> Counts { rows.map { $0[keyPath: path] }.reduce(Counts(), +) }
            print("    before the new place is known, tracks: \(share(sum(\.early)))")
            print("    with the new place: place alone: \(share(sum(\.single))). tracks: \(share(sum(\.tracks))). app: \(share(sum(\.both)))")
            if CommandLine.arguments.contains("parts") {
                print("      tracks with a sure side: \(sum(\.trackSure).one), wrong \(percent(sum(\.trackSure).wrong, sum(\.trackSure).one)). with a likely side: \(sum(\.trackLikely).one), wrong \(percent(sum(\.trackLikely).wrong, sum(\.trackLikely).one)). source with a twin at its mirror place: \(share(sum(\.trackTwin))). without: \(share(sum(\.trackAlone)))")
            }
        }
    }
}
