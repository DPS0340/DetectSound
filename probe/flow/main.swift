import Foundation

/// Three moves with rests, so the place is known. Returns the time when
/// the last rest of them is 3 seconds old.
func addStart(_ world: inout FlowWorld, random: inout Noise) -> Double {
    var time = 3.0
    for _ in 0..<3 {
        let direction = random.uniform() * 2 * .pi, length = 0.15 + random.uniform() * 0.25
        let duration = 0.6 + random.uniform() * 0.6
        world.add(Segment(kind: .move, start: time, duration: duration, east: length * sin(direction), north: length * cos(direction),
                          bend: 0.1 * length * (random.uniform() < 0.5 ? 1 : -1)))
        time += duration + 3
    }
    return time
}

struct Tally {
    var errors: [Double] = [], spreads: [Double] = [], distances: [Double] = []
    var sure = 0, wrong = 0, count = 0
    mutating func add(_ value: (error: Double, spread: Double, distance: Double)) {
        count += 1
        errors.append(value.error); spreads.append(value.spread); distances.append(abs(value.distance))
        if value.spread <= 25 {
            sure += 1
            if value.error > 30 { wrong += 1 }
        }
    }
    func middle(_ values: [Double], _ part: Double = 0.5) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? -1 : sorted[min(Int(Double(sorted.count) * part), sorted.count - 1)]
    }
    var text: String {
        String(format: "sure %3d of %d, sure but wrong %2d, error %5.1f (90%%: %5.1f), spread %5.1f, distance error %.2f m",
               sure, count, wrong, middle(errors), middle(errors, 0.9), middle(spreads), middle(distances))
    }
}

/// One case. `build` adds the pieces after the start and returns the times
/// at which the result counts, with a name for each.
let arguments = CommandLine.arguments.dropFirst()
/// A name of a part of the errors to switch off, for a search for a cause.
let off = Set(arguments.filter { $0.count > 1 })
let chosen = Set(arguments.filter { $0.count == 1 })

func runCase(_ name: String, runs: Int = 100, typingLooksStill: Bool = false, biasLevel: Double = 0.025,
             build: (inout FlowWorld, inout Noise, Double) -> [(String, Double)]) -> [String: (flow: Tally, pair: Tally)] {
    var tallies: [(String, Tally, Tally)] = []
    guard chosen.isEmpty || chosen.contains(String(name.prefix(1))) else { return [:] }
    for seed in 1...runs {
        var random = Noise(seed: UInt64(seed) &* 7919)
        let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
        var world = FlowWorld(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed), frameError: off.contains("frame") ? 0 : 10)
        world.typingLooksStill = typingLooksStill
        world.biasLevel = off.contains("bias") ? 0 : biasLevel
        if off.contains("bias") { world.biasRamp = 0 }
        if off.contains("ramp") { world.biasRamp = 0 }
        if off.contains("noise") { world.sampleNoise = 0 }
        if off.contains("scale") { world.scaleError = 0; world.turnError = 0 }
        if off.contains("clock") { world.clockError = 0 }
        if off.contains("echo") { world.echoShare = 0 }
        let ready = addStart(&world, random: &random)
        let times = build(&world, &random, ready)
        world.prepare()
        let last = (times.map { $0.1 }.max() ?? ready) + 4
        var beaconTime = random.uniform()
        while beaconTime < last {
            world.beacon(at: beaconTime)
            beaconTime += 1.0 + random.uniform() * 0.1
        }
        for (index, (label, time)) in times.enumerated() {
            world.run(until: time + FlowTracker.lag + 0.1)
            let result = world.result(at: time)
            if tallies.count <= index { tallies.append((label, Tally(), Tally())) }
            tallies[index].1.add(result.flow)
            tallies[index].2.add(result.pair)
        }
    }
    print(name)
    var result: [String: (flow: Tally, pair: Tally)] = [:]
    for (label, flow, pair) in tallies {
        print("  \(label)")
        print("    without rests: \(flow.text)")
        print("    with rests:    \(pair.text)")
        result[label] = (flow, pair)
    }
    return result
}

if off.contains("many") { FlowTracker.count = 5000 }
if off.contains("trace") || off.contains("blind") {
    for seed in 1...3 { print("seed \(seed)"); trace(seed: seed, beacons: !off.contains("blind")) }
    exit(0)
}

var failures = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    guard chosen.isEmpty else { return }
    let condition = condition()
    print("    \(condition ? "PASS" : "FAIL") \(name)")
    if !condition { failures += 1 }
}

let start = runCase("A. Three moves with rests") { _, _, ready in [("3 s after the third move", ready)] }
check("the place is sure in most runs", start["3 s after the third move"]!.flow.sure >= 60)
check("a sure place is seldom wrong", start["3 s after the third move"]!.flow.wrong <= 5)

for looksStill in [false, true] {
    let typing = runCase("B. Then the user types for 30 seconds (the sensors show \(looksStill ? "a rest" : "a motion"))", typingLooksStill: looksStill) { world, _, ready in
        world.add(Segment(kind: .typing, start: ready, duration: 30))
        return [("before", ready - 0.5), ("after 10 s", ready + 10), ("after 29 s", ready + 29), ("3 s after the end", ready + 33.5)]
    }
    check("the place stays sure", typing["after 29 s"]!.flow.sure >= typing["before"]!.flow.sure - 10)
    check("a sure place is seldom wrong", typing["after 29 s"]!.flow.wrong <= 5)
}

let wave = runCase("C. Then the watch waves for 8 seconds and ends 0.25 m away") { world, random, ready in
    let direction = random.uniform() * 2 * .pi
    world.add(Segment(kind: .wave, start: ready, duration: 8, east: 0.25 * sin(direction), north: 0.25 * cos(direction),
                      amplitude: 0.15, frequency: 1.2, angle: random.uniform() * 2 * .pi))
    return [("2 s in the wave", ready + 2), ("4 s in the wave", ready + 4), ("6 s in the wave", ready + 6), ("3 s after the end", ready + 11.5)]
}
check("the place is sure again after the wave in most runs", wave["3 s after the end"]!.flow.sure >= 60)
check("a sure place is wrong in less than 1 of 8 runs", wave["3 s after the end"]!.flow.wrong * 8 <= wave["3 s after the end"]!.flow.sure)

let chain = runCase("D. Then six moves without a rest between them (6 seconds)") { world, random, ready in
    var time = ready
    for _ in 0..<6 {
        let direction = random.uniform() * 2 * .pi, length = 0.1 + random.uniform() * 0.15
        world.add(Segment(kind: .move, start: time, duration: 1.0, east: length * sin(direction), north: length * cos(direction)))
        time += 1.0
    }
    return [("3 s in the chain", ready + 3), ("3 s after the end", time + 3.5)]
}
check("the place is sure again after the chain in most runs", chain["3 s after the end"]!.flow.sure >= 60)
check("a sure place is wrong in less than 1 of 8 runs", chain["3 s after the end"]!.flow.wrong * 8 <= chain["3 s after the end"]!.flow.sure)

let drift = runCase("E. Then the watch drifts 0.30 m in 10 seconds, and the sensors show nothing") { world, random, ready in
    let direction = random.uniform() * 2 * .pi
    world.add(Segment(kind: .drift, start: ready, duration: 10, east: 0.3 * sin(direction), north: 0.3 * cos(direction)))
    return [("3 s after the end", ready + 13.5)]
}
// No sensor shows the side part of this way, so no tracker can be right
// here. The check is only that the tracker without rests is not more often
// sure and wrong than the tracker of the app.
check("sure and wrong not more often than with rests", drift["3 s after the end"]!.flow.wrong <= drift["3 s after the end"]!.pair.wrong + 3)

_ = runCase("F. As C, with a sensor error of 0.05 m/s2", biasLevel: 0.05) { world, random, ready in
    let direction = random.uniform() * 2 * .pi
    world.add(Segment(kind: .wave, start: ready, duration: 8, east: 0.25 * sin(direction), north: 0.25 * cos(direction),
                      amplitude: 0.15, frequency: 1.2, angle: random.uniform() * 2 * .pi))
    return [("4 s in the wave", ready + 4), ("3 s after the end", ready + 11.5)]
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
