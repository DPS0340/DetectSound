import Foundation

// Tests of the tracker of the place of the watch and of the map of
// bearings, with made-up moves and distances.
var failures = 0
func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }
func gap(_ a: Double, _ b: Double) -> Double { abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180) }

struct Noise {
    var seed: UInt64
    mutating func uniform() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(1 << 53)
    }
    mutating func normal() -> Double {
        (-2 * log(max(uniform(), 1e-12))).squareRoot() * cos(2 * .pi * uniform())
    }
}

/// The real place of the watch as the iPhone sees it, and a tracker that
/// gets the values that the devices measure.
struct World {
    var east: Double, north: Double
    /// Meters. The real height of the watch above the iPhone.
    var up = 0.0
    var tracker: PairTracker
    var noise: Noise
    /// Errors of a measured move: degrees and part of the length.
    var directionNoise = 12.0, lengthNoise = 0.2
    /// Degrees. A constant error of the compass of the watch.
    var compassError = 0.0
    /// The watch gives its moves in its own frame, which is turned by
    /// `frameTurn` degrees (clockwise) against true north.
    var ownFrame = false
    var frameTurn = 0.0
    /// Degrees. The turn of the frame as the compass of the watch shows
    /// it, or `nil` when that compass can not be trusted.
    var hint: Double?

    init(east: Double, north: Double, seed: UInt64) {
        self.east = east; self.north = north
        tracker = PairTracker(seed: seed &* 2654435761 &+ 99)
        noise = Noise(seed: seed)
    }
    var bearing: Double { (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
    var distance: Double { (east * east + north * north + up * up).squareRoot() }

    mutating func measure(_ times: Int = 3) {
        for _ in 0..<times { tracker.addDistance(distance + noise.normal() * 0.03) }
    }
    /// A move that the sensors see. `isWatch` false is a move of the iPhone.
    mutating func move(east moveEast: Double, north moveNorth: Double, up moveUp: Double = 0, isWatch: Bool = true) {
        let sign = isWatch ? 1.0 : -1.0
        east += sign * moveEast; north += sign * moveNorth; up += sign * moveUp
        let isOwn = isWatch && ownFrame
        let turn = (noise.normal() * (isOwn ? 4 : directionNoise) + (isWatch ? (isOwn ? -frameTurn : compassError) : 0)) * .pi / 180
        let scale = 1 + noise.normal() * lengthNoise
        tracker.addMove(north: (moveNorth * cos(turn) - moveEast * sin(turn)) * scale,
                        east: (moveEast * cos(turn) + moveNorth * sin(turn)) * scale, up: moveUp * scale + (moveUp != 0 ? noise.normal() * 0.02 : 0),
                        directionError: 15, isWatch: isWatch,
                        ownFrame: isOwn, northHint: isOwn ? hint : nil)
    }
    /// A move that no sensor sees.
    mutating func drift(east moveEast: Double, north moveNorth: Double) {
        east += moveEast; north += moveNorth
    }
    var error: Double { tracker.place.map { gap($0.bearing, bearing) } ?? 180 }
    var spread: Double { tracker.place?.spread ?? 180 }
}

// 1. One move leaves two places. A second move in another direction leaves one.
var world = World(east: 0.30, north: 0.10, seed: 3)
check("tracker: no place before the first distance", world.tracker.place == nil)
world.measure()
check("tracker: a distance alone gives no direction", world.spread > 60)
world.move(east: 0, north: 0.25)
world.measure()
print(String(format: "after one move: spread %.0f degrees", world.spread))
check("tracker: one move across the line to the iPhone leaves two places", world.spread > 30)
world.move(east: -0.20, north: 0)
world.measure()
print(String(format: "after two moves: bearing error %.1f, spread %.1f degrees, distance %.2f of %.2f m",
             world.error, world.spread, world.tracker.place?.distance ?? 0, world.distance))
check("tracker: two moves give the place within 25 degrees", world.error < 25 && world.spread < 30)

// 2. Many runs with random moves.
var errors: [Double] = [], sure = 0, runs = 200
var wrongSure = 0
for seed in 1...runs {
    var random = Noise(seed: UInt64(seed) &* 7919)
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    var run = World(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed))
    run.measure()
    for _ in 0..<6 {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        run.move(east: length * sin(direction), north: length * cos(direction))
        run.measure()
    }
    if run.spread <= 25 {
        sure += 1
        errors.append(run.error)
        if run.error > 30 { wrongSure += 1 }
    }
}
errors.sort()
print(String(format: "six random moves, %d runs: sure in %d; of those, bearing error middle %.1f, 90%% below %.1f degrees, more than 30 degrees wrong in %d",
             runs, sure, errors[errors.count / 2], errors[Int(Double(errors.count) * 0.9)], wrongSure))
check("tracker: six moves give a sure place in 70% of the runs", sure >= runs * 7 / 10)
check("tracker: 90% of the sure places are within 20 degrees", errors[Int(Double(errors.count) * 0.9)] < 20)
check("tracker: a sure place is more than 30 degrees wrong in less than 3% of the runs", wrongSure * 100 < runs * 3)

// 3. The watch goes away from the iPhone without a move that the sensors see.
world.drift(east: 0.10 * 0.8, north: 0.35 * 0.8)
world.measure(2)
let beforeMiss = world.tracker.place?.distance ?? 0
world.measure(4)
print(String(format: "unseen move away: distance %.2f of %.2f m, bearing error %.1f, spread %.1f degrees",
             world.tracker.place?.distance ?? 0, world.distance, world.error, world.spread))
check("tracker: two distances that do not fit change nothing", abs(beforeMiss - world.distance) > 0.15)
check("tracker: after more of them the distance follows", abs((world.tracker.place?.distance ?? 0) - world.distance) < 0.08)

// 4. A move of the iPhone shifts the place the other way.
var phone = World(east: 0.30, north: 0.10, seed: 11)
phone.measure(); phone.move(east: 0, north: 0.25); phone.measure(); phone.move(east: -0.20, north: 0); phone.measure()
phone.move(east: 0.20, north: -0.10, isWatch: false)
phone.measure()
print(String(format: "after a move of the iPhone: bearing error %.1f, spread %.1f degrees", phone.error, phone.spread))
check("tracker: a move of the iPhone keeps the place within 25 degrees", phone.error < 25)

// 5. A motion without rests makes the place less sure.
let sureSpread = phone.spread
phone.tracker.addLostMotion(seconds: 4)
phone.measure(1)
check("tracker: a motion without rests makes the place less sure", phone.spread > sureSpread + 10)

// 6. Ten minutes at rest.
var rest = World(east: 0.30, north: 0.10, seed: 5)
rest.measure(); rest.move(east: 0, north: 0.25); rest.measure(); rest.move(east: -0.20, north: 0); rest.measure()
let before = rest.tracker.place!
rest.measure(600)
let after = rest.tracker.place!
print(String(format: "ten minutes at rest: bearing moved by %.1f degrees, spread %.1f then %.1f degrees", gap(before.bearing, after.bearing), before.spread, after.spread))
check("tracker: ten minutes at rest keep the place", gap(before.bearing, after.bearing) < 5 && abs(after.spread - before.spread) < 5)

// 7. For information: the compass of the watch is 40 degrees wrong.
var bent = World(east: 0.30, north: 0.10, seed: 8)
bent.compassError = 40
bent.measure()
for (moveEast, moveNorth) in [(0.0, 0.25), (-0.2, 0.0), (0.15, -0.2), (0.1, 0.2)] { bent.move(east: moveEast, north: moveNorth); bent.measure() }
print(String(format: "compass of the watch wrong by 40 degrees: bearing error %.1f, spread %.1f degrees", bent.error, bent.spread))

// The map of bearings. `axis` is the bearing from the iPhone to the watch.
func pair(source: Double, axis: Double) -> (Double, Double) {
    PairMath.bearings(axisBearing: axis, axisAngle: gap(source, axis))
}
var map = BearingMap()
var answer: Double?
for second in 0..<6 { answer = map.add(pair(source: 20, axis: 100), time: Double(second)) }
check("map: the line between the devices does not turn, so no answer", answer == nil)
for second in 6..<10 { answer = map.add(pair(source: 20, axis: 130), time: Double(second)) }
check("map: the line turned by 30 degrees, and the real bearing is found", answer.map { gap($0, 20) < 1 } ?? false)
// A second source that the map never heard: no answer at first.
answer = map.add(pair(source: 200, axis: 130), time: 10)
check("map: a new source has no answer at first", answer == nil)
// A new source with one bearing at the place where the mirror of the first
// source was (180). That mirror is out of the map, so it does not count.
answer = map.add(pair(source: 80, axis: 130), time: 11)
check("map: the old mirror place of a known source does not count", answer == nil)
// A short sound from the known place, after the line turned again.
answer = map.add(pair(source: 22, axis: 160), time: 12)
check("map: a sound from a known place is found at once", answer.map { gap($0, 22) < 1 } ?? false)
// Two sources by turns, with a line that turns.
var two = BearingMap()
var right = 0, wrong = 0
for second in 0..<40 {
    let axis = 100.0 + Double(second / 10) * 25
    let source = second % 2 == 0 ? 20.0 : 250.0
    if let found = two.add(pair(source: source, axis: axis), time: Double(second)) {
        if gap(found, source) < 1 { right += 1 } else { wrong += 1 }
    }
}
print("two sources by turns, the line turns each 10 seconds: \(right) right, \(wrong) wrong, of 40 sounds")
check("map: two sources by turns are found, and none is wrong", right >= 20 && wrong == 0)
var old = BearingMap()
for second in 0..<6 { _ = old.add(pair(source: 20, axis: 100), time: Double(second)) }
for second in 6..<10 { _ = old.add(pair(source: 20, axis: 130), time: Double(second)) }
check("map: after 5 minutes without a sound the map is empty again", old.add(pair(source: 20, axis: 160), time: 310) == nil)

runTimedTests()
runOwnFrameTests()
runHeightTests()
runLostTests()

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
