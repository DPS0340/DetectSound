import Foundation

// Tests of the tracker with a watch that is not at the height of the iPhone
// and with moves up and down.

/// One run: the watch at a random place and height, then `count` moves.
/// `rise`: the largest part up or down of a move, in meters.
func heightRun(seed: Int, count: Int, rise: Double) -> World {
    var random = Noise(seed: UInt64(seed) &* 15485863)
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    var run = World(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed) &+ 900)
    run.up = (random.uniform() - 0.3) * 0.4
    run.measure()
    for _ in 0..<count {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        var up = (random.uniform() * 2 - 1) * rise
        // A hand does not go far below the iPhone.
        if run.up + up < -0.15 { up = -up }
        run.move(east: length * sin(direction), north: length * cos(direction), up: up)
        run.measure()
    }
    return run
}

func runHeightTests() {
    // 1. The watch is higher than the iPhone, the moves are level.
    let level = ownSummary("watch at another height, 6 level moves", runs: 200) { heightRun(seed: $0, count: 6, rise: 0) }
    check("height: level moves give a sure place in 60% of the runs", level.sure >= 120)
    check("height: 90% of those places are within 20 degrees", level.ninety < 20)
    check("height: the spread tells the truth in 97% of the runs", level.far * 100 < level.sure * 3)

    // 2. Each move has a part up or down.
    let mixed = ownSummary("6 moves with a part up or down", runs: 200) { heightRun(seed: $0, count: 6, rise: 0.2) }
    check("height: moves with a part up or down give a sure place in 60% of the runs", mixed.sure >= 120)
    check("height: 90% of those places are within 20 degrees", mixed.ninety < 20)
    check("height: the spread tells the truth in 97% of the runs", mixed.far * 100 < mixed.sure * 3)
    var heightErrors: [Double] = []
    for seed in 1...200 {
        let run = heightRun(seed: seed, count: 6, rise: 0.2)
        if run.spread <= 25, let place = run.tracker.place { heightErrors.append(abs(place.height - run.up)) }
    }
    heightErrors.sort()
    print(String(format: "error of the height in the sure runs: middle %.2f m, 90%% below %.2f m", heightErrors[heightErrors.count / 2], heightErrors[Int(Double(heightErrors.count) * 0.9)]))
    check("height: the height is within 25 cm in 90% of the sure runs", heightErrors[Int(Double(heightErrors.count) * 0.9)] < 0.25)

    // 3. Moves straight up and down keep a sure place.
    var kept = 0, sureBefore = 0, distanceRight = 0
    for seed in 1...100 {
        var run = heightRun(seed: seed, count: 6, rise: 0.1)
        guard run.spread <= 25, run.error <= 20 else { continue }
        sureBefore += 1
        for step in 0..<4 {
            run.move(east: 0, north: 0, up: step % 2 == 0 ? 0.28 : -0.28)
            run.measure()
        }
        if run.spread <= 30, run.error <= 25 { kept += 1 }
        if abs((run.tracker.place?.distance ?? 0) - run.distance) < 0.08 { distanceRight += 1 }
    }
    print("four moves straight up and down after a sure place: \(sureBefore) runs, the place stays sure and right in \(kept), the distance is right in \(distanceRight)")
    check("height: moves straight up and down keep the place in 90% of the runs", kept * 10 >= sureBefore * 9)
    check("height: the distance follows the moves up and down in 90% of the runs", distanceRight * 10 >= sureBefore * 9)
}
