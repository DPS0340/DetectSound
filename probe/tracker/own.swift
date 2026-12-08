import Foundation

// Tests of the tracker with moves of the watch in the own frame of the
// watch: the compass of the watch is not used, or it is only a hint.

/// One run: the watch at a random place, its frame turned by a random
/// angle. `phoneMoves` moves of the iPhone come after `before` moves of the
/// watch, then `after` more moves of the watch.
func ownRun(seed: Int, before: Int, phoneMoves: Int, after: Int, hintError: Double? = nil, lost: Bool = false) -> World {
    var random = Noise(seed: UInt64(seed) &* 104729)
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    var run = World(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed) &+ 500)
    run.ownFrame = true
    run.frameTurn = random.uniform() * 360
    if let hintError { run.hint = run.frameTurn + random.normal() * hintError }
    func step(_ run: inout World, isWatch: Bool) {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        run.move(east: length * sin(direction), north: length * cos(direction), isWatch: isWatch)
        run.measure()
    }
    run.measure()
    for _ in 0..<before { step(&run, isWatch: true) }
    for _ in 0..<phoneMoves { step(&run, isWatch: false) }
    for _ in 0..<after { step(&run, isWatch: true) }
    if lost {
        // The watch goes to a new place in a motion without rests.
        let direction = random.uniform() * 2 * .pi
        run.drift(east: 0.3 * sin(direction), north: 0.3 * cos(direction))
        run.tracker.addLostMotion(seconds: 4)
        run.measure()
        for _ in 0..<4 { step(&run, isWatch: true) }
    }
    return run
}

func ownSummary(_ name: String, runs: Int, _ make: (Int) -> World) -> (sure: Int, far: Int, ninety: Double) {
    var sure = 0, wrong = 0, errors: [Double] = [], far = 0
    for seed in 1...runs {
        let run = make(seed)
        if run.spread <= 25 {
            sure += 1
            errors.append(run.error)
            if run.error > 30 { wrong += 1 }
            // The spread must tell the truth: an error of more than two
            // and a half times the spread must be rare.
            if run.error > 2.5 * run.spread { far += 1 }
        }
    }

    errors.sort()
    let ninety = errors.isEmpty ? 0 : errors[Int(Double(errors.count) * 0.9)]
    print(String(format: "%@, %d runs: sure in %d; of those, 90%% below %.1f degrees, more than 30 degrees wrong in %d, more than 2.5 times the spread wrong in %d", name, runs, sure, ninety, wrong, far))
    return (sure, far, ninety)
}

func runOwnFrameTests() {
    // 1. No compass and the iPhone at rest: no direction, also after a long time.
    let still = ownSummary("own frame, the iPhone at rest, 8 moves", runs: 200) { ownRun(seed: $0, before: 8, phoneMoves: 0, after: 0) }
    check("own frame: without north there is no sure place", still.sure == 0)
    let long = ownRun(seed: 7, before: 400, phoneMoves: 0, after: 0)
    check("own frame: 400 moves without north still give no sure place", long.spread > 60)
    // The distance is still right.
    check("own frame: the distance is right without north", abs((long.tracker.place?.distance ?? 0) - long.distance) < 0.08)

    // 2. Moves of the iPhone tell where north is.
    let phone = ownSummary("own frame, 4 watch moves, 2 iPhone moves, 3 watch moves", runs: 200) { ownRun(seed: $0, before: 4, phoneMoves: 2, after: 3) }
    check("own frame: two moves of the iPhone give a sure place in half of the runs", phone.sure >= 100)
    check("own frame: 90% of those places are within 25 degrees", phone.ninety < 25)
    check("own frame: the spread of a sure place tells the truth in 97% of the runs", phone.far * 100 < phone.sure * 3)

    // 3. The frame stays known after a motion without rests.
    let again = ownSummary("own frame, then a lost motion and 4 watch moves", runs: 200) { ownRun(seed: $0, before: 4, phoneMoves: 2, after: 3, lost: true) }
    check("own frame: after a lost motion the moves of the watch alone find the place in 40% of the runs", again.sure >= 80)
    check("own frame: the spread after a lost motion tells the truth in 97% of the runs", again.far * 100 < again.sure * 3)

    // 4. A compass of the watch that can be trusted works as a hint.
    let hint = ownSummary("own frame with a compass hint (error 12), 6 watch moves", runs: 200) { ownRun(seed: $0, before: 6, phoneMoves: 0, after: 0, hintError: 12) }
    check("own frame: with the compass hint six moves give a sure place in 60% of the runs", hint.sure >= 120)
    check("own frame: the spread with the hint tells the truth in 97% of the runs", hint.far * 100 < hint.sure * 3)

    // 4b. The user tells the turn of the frame (error 10 degrees), before or after the first moves.
    func given(_ seed: Int, early: Bool) -> World {
        var random = Noise(seed: UInt64(seed) &* 32452843)
        let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
        var run = World(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed) &+ 700)
        run.ownFrame = true
        run.frameTurn = random.uniform() * 360
        let told = run.frameTurn + random.normal() * 10
        if early { run.tracker.addFrameHint(turn: told, error: 15, frameID: 0, now: -.infinity) }
        run.measure()
        for step in 0..<6 {
            if !early, step == 3 { run.tracker.addFrameHint(turn: told, error: 15, frameID: 0, now: -.infinity) }
            let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
            run.move(east: length * sin(direction), north: length * cos(direction))
            run.measure()
        }
        return run
    }
    let early = ownSummary("own frame, the user tells the turn before the first distance, 6 watch moves", runs: 200) { given($0, early: true) }
    check("own frame: with a turn from the user six moves give a sure place in 60% of the runs", early.sure >= 120)
    check("own frame: the spread with a turn from the user tells the truth in 97% of the runs", early.far * 100 < early.sure * 3)
    let late = ownSummary("own frame, the user tells the turn after 3 of 6 watch moves", runs: 200) { given($0, early: false) }
    check("own frame: a turn from the user after three moves gives a sure place in 60% of the runs", late.sure >= 120)
    check("own frame: the spread with a late turn from the user tells the truth in 97% of the runs", late.far * 100 < late.sure * 3)

    // 5. The watch app starts again: its frame is new, the place stays.
    var restart = ownRun(seed: 21, before: 4, phoneMoves: 3, after: 6)
    print(String(format: "before the restart: place error %.1f, spread %.1f", restart.error, restart.spread))
    let known = restart.tracker.frameTurn
    let placeBefore = restart.tracker.place
    restart.tracker.addMove(number: 1, start: -.infinity, path: [PathPoint(time: 0, north: 0.001, east: 0)], directionError: 15, isWatch: true, now: -.infinity, ownFrame: true, frameID: 2)
    let unknown = restart.tracker.frameTurn
    print(String(format: "frame before the restart: spread %.0f degrees, after: %.0f degrees", known?.spread ?? -1, unknown?.spread ?? -1))
    check("own frame: the turn of the frame was known before the restart", (known?.spread ?? 180) < 30)
    check("own frame: a restart of the watch app makes the frame unknown", (unknown?.spread ?? 0) > 90)
    check("own frame: the place stays after the restart", gap(placeBefore?.bearing ?? 0, restart.tracker.place?.bearing ?? 180) < 10)
}
