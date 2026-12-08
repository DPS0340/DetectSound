import Foundation

// Tests of the tracker after a motion that no sensor measured.

/// One run: a sure place, then a motion without a measure that takes the
/// watch to a new place, then `distances` distances at rest and `moves`
/// measured moves. Returns `nil` when the place was not sure before.
func lostRun(seed: Int, distances: Int, moves: Int) -> (run: World, before: Double, shown: Double)? {
    var run = heightRun(seed: seed, count: 6, rise: 0.1)
    guard run.spread <= 25, run.error <= 20 else { return nil }
    let before = run.tracker.place?.distance ?? 0
    var random = Noise(seed: UInt64(seed) &* 32452843)
    // The hand waves and comes to rest at another place.
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    run.east = radius * sin(angle); run.north = radius * cos(angle); run.up = (random.uniform() - 0.3) * 0.4
    run.tracker.addLostMotion(seconds: 4.8)
    let shown = run.tracker.place?.distance ?? 0
    if distances > 0 { run.measure(distances) }
    for _ in 0..<moves {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        run.move(east: length * sin(direction), north: length * cos(direction))
        run.measure()
    }
    return (run, before, shown)
}

func runLostTests() {
    // 1. The distance on the screen after the motion and before a beacon.
    var count = 0, shownRight = 0, unsure = 0
    for seed in 1...200 {
        guard let result = lostRun(seed: seed, distances: 0, moves: 0) else { continue }
        count += 1
        if abs(result.shown - result.before) < 0.02 { shownRight += 1 }
        if result.run.spread > 25 { unsure += 1 }
    }
    print("motion without a measure after a sure place: \(count) runs, the distance stays as before in \(shownRight), the place is not sure in \(unsure)")
    check("lost: the distance does not grow from the motion alone", shownRight == count)
    // A watch that was far away keeps a rough direction: the motion is
    // small against its distance.
    check("lost: the place is not sure after the motion in 95% of the runs", unsure * 100 >= count * 95)

    // 2. The first distances at rest: the distance is right, and the
    // direction is not known. A sure place here is a false result.
    var sure = 0, distanceRight = 0
    count = 0
    for seed in 1...200 {
        guard let result = lostRun(seed: seed, distances: 3, moves: 0) else { continue }
        count += 1
        if result.run.spread <= 25 { sure += 1 }
        if abs((result.run.tracker.place?.distance ?? 0) - result.run.distance) < 0.08 { distanceRight += 1 }
    }
    print("then 3 distances at rest: \(count) runs, the distance is right in \(distanceRight), the place looks sure in \(sure)")
    check("lost: the next distances give the right distance in 95% of the runs", distanceRight * 100 >= count * 95)
    check("lost: distances alone give no sure place", sure * 100 <= count * 2)

    // 3. Measured moves find the place again.
    var after: [World] = []
    for seed in 1...200 {
        if let result = lostRun(seed: seed, distances: 3, moves: 4) { after.append(result.run) }
    }
    let found = ownSummary("then 4 measured moves", runs: after.count) { after[$0 - 1] }
    check("lost: 4 moves give a sure place again in half of the runs", found.sure * 2 >= after.count)
    check("lost: 90% of those places are within 25 degrees", found.ninety < 25)
    check("lost: the spread tells the truth in 97% of the runs", found.far * 100 <= found.sure * 3)

    // 4. Distances that do not fit the place at all: the watch went to
    // the iPhone, or far away, and no sensor saw it. Before, one or two
    // guesses were left, and their copies looked like a sure place.
    for (name, radius) in [("near the iPhone", 0.03), ("far away", 1.6)] {
        var falseSure = 0, right = 0
        count = 0
        for seed in 1...200 {
            var run = heightRun(seed: seed, count: 6, rise: 0.1)
            guard run.spread <= 25, run.error <= 20 else { continue }
            // A place at the same distance as before shows no change, and
            // nothing can see that motion. So the old place must be at
            // another distance.
            guard abs((run.tracker.place?.distance ?? 0) - radius) > 0.6 || radius < 0.1 else { continue }
            count += 1
            var random = Noise(seed: UInt64(seed) &* 49979687)
            let angle = random.uniform() * 2 * .pi
            run.east = radius * sin(angle); run.north = radius * cos(angle); run.up = 0
            run.measure(5)
            if run.spread <= 25, run.error > 2.5 * run.spread { falseSure += 1 }
            if abs((run.tracker.place?.distance ?? 0) - run.distance) < 0.1 { right += 1 }
        }
        print("the watch goes \(name) and no sensor sees it: \(count) runs, the distance is right in \(right), a sure and wrong place in \(falseSure)")
        check("lost: \(name), the distance follows in 95% of the runs", right * 100 >= count * 95)
        check("lost: \(name), no sure and wrong place in 97% of the runs", falseSure * 100 <= count * 3)
    }
}
