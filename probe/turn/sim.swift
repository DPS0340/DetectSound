import Foundation

// A made room for the evidence from turns of the iPhone, with no watch.
// Some sources of sound stand around the iPhone. The iPhone hears twelve
// sounds, turns, hears twelve more, turns again, and hears twelve more.
// The simulation counts how many sounds get one bearing from the tracks
// and how many of these are on the wrong side.
// Errors of the stereo time: 10 us for each sound, a fixed error for each
// source at each axis (the body of the user, the surface), and one error
// of the channel offset for the run.
// Run: turn sim

struct SimRandom {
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
    mutating func bell(_ sigma: Double) -> Double {
        let u = max(next(), 1e-12), v = next()
        return sigma * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

struct SimCount {
    var sounds = 0, one = 0, wrong = 0, sure = 0, sureWrong = 0
}

/// - Parameters:
///   - steady: The share of the sources that sound in all three phases.
///     Each other source sounds in one or two phases only.
///   - fixedError: Seconds. The error of one source at one axis.
/// - Returns: One count for each phase.
func simulateTurns(sources: Int, steady: Double, fixedError: Double, noise: Double = 0.000_010, soundsOfPhase: Int = 12, seed: Int) -> [SimCount] {
    var random = SimRandom(seed)
    let tracks = SourceTracks()
    let full = StereoBearing.baseline / PairMath.speedOfSound
    let offsetError = random.bell(0.000_030)
    let bearings = (0..<sources).map { _ in random.range(0, 360) }
    // The phases where each source sounds.
    var active: [[Bool]] = []
    for _ in 0..<sources {
        if random.next() < steady {
            active.append([true, true, true])
        } else {
            var phases = [random.next() < 0.5, random.next() < 0.5, random.next() < 0.5]
            if !phases.contains(true) { phases[Int(random.next() * 3) % 3] = true }
            if !phases.contains(false) { phases[Int(random.next() * 3) % 3] = false }
            active.append(phases)
        }
    }
    var top = random.range(0, 360)
    var counts = [SimCount](repeating: SimCount(), count: 3)
    var time = 0.0
    for phase in 0..<3 {
        if phase > 0 { top = (top + random.range(30, 150) * (random.next() < 0.5 ? 1 : -1) + 360).truncatingRemainder(dividingBy: 360) }
        let fixed = (0..<sources).map { _ in random.bell(fixedError) }
        let sounding = (0..<sources).filter { active[$0][phase] }
        guard !sounding.isEmpty else { continue }
        for _ in 0..<soundsOfPhase {
            time += 0.5
            let source = sounding[Int(random.next() * Double(sounding.count)) % sounding.count]
            let cosine = cos((bearings[source] - top) * .pi / 180)
            let stereo = StereoBearing.channelOffset + offsetError + full * cosine + fixed[source] + random.bell(noise)
            guard let two = StereoBearing.bearings(time: stereo, leftBearing: top) else { continue }
            let decision = tracks.add(time: time, first: two.0, second: two.1, top: top, part: "alone", logOdds: nil, isAssumed: true)
            // Near the ends of the axis the two bearings are almost the same.
            guard abs(cosine) <= 0.85 else { continue }
            counts[phase].sounds += 1
            guard let decision else { continue }
            counts[phase].one += 1
            let isWrong = SourceTracks.gap(decision.bearing, bearings[source]) > 30
            if isWrong { counts[phase].wrong += 1 }
            // "WHY=1 turn sim" prints the wrong choices of the first runs.
            if isWrong, SourceTracks.usesTurnFit, seed < 7012, ProcessInfo.processInfo.environment["WHY"] != nil {
                print(String(format: "    run %d, phase %d, top %.0f: source %d at %.0f got %.0f (score %.1f, track %d). sources at %@, sounding %@. tracks %@",
                             seed, phase, top, source, bearings[source], decision.bearing, decision.score, decision.track,
                             bearings.map { String(format: "%.0f", $0) }.joined(separator: " "), sounding.map(String.init).joined(separator: " "), tracks.summary))
            }
            if decision.isSure {
                counts[phase].sure += 1
                if isWrong { counts[phase].sureWrong += 1 }
            }
        }
    }
    return counts
}

func runTurnSimulation() {
    let runs = 2000
    func percent(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
    // "SOUNDS=40 turn sim" gives each phase more sounds than twelve.
    let soundsOfPhase = Int(ProcessInfo.processInfo.environment["SOUNDS"] ?? "") ?? 12
    // "NOISE=100 turn sim" sets the error of each sound in microseconds.
    // "FIXED=100 turn sim" sets the fixed error of all cases in microseconds.
    let noise = (Double(ProcessInfo.processInfo.environment["NOISE"] ?? "") ?? 10) / 1_000_000
    let fixedOfAll = Double(ProcessInfo.processInfo.environment["FIXED"] ?? "").map { $0 / 1_000_000 }
    if ProcessInfo.processInfo.environment["TABLE"] != nil {
        // "TABLE=1 turn sim": the present rule only, with the likely and the
        // sure sounds apart. One line for each count of sources.
        let fixed = fixedOfAll ?? 0.000_040
        print(String(format: "turnError %.0f us, error of each sound %.0f us, fixed error %.0f us, 4 of 10 sources sound in one or two phases only, %d sounds in each phase, %d runs, seeds 7000 to %d",
                     SourceTracks.turnError * 1e6, noise * 1e6, fixed * 1e6, soundsOfPhase, runs, 7000 + runs - 1))
        for sources in [1, 2, 3, 5] {
            var total = [SimCount](repeating: SimCount(), count: 3)
            for run in 0..<runs {
                let counts = simulateTurns(sources: sources, steady: 0.6, fixedError: fixed, noise: noise, soundsOfPhase: soundsOfPhase, seed: 7000 + run)
                for phase in 0..<3 {
                    total[phase].sounds += counts[phase].sounds
                    total[phase].one += counts[phase].one
                    total[phase].wrong += counts[phase].wrong
                    total[phase].sure += counts[phase].sure
                    total[phase].sureWrong += counts[phase].sureWrong
                }
            }
            var text = "  \(sources) sources:"
            for (phase, name) in ["before a turn", "after one turn", "after two turns"].enumerated() {
                let count = total[phase]
                text += String(format: " %@: likely %@ (wrong %@), sure %@ (wrong %@), all %@ (wrong %@).", name,
                               percent(count.one - count.sure, count.sounds), percent(count.wrong - count.sureWrong, count.one - count.sure),
                               percent(count.sure, count.sounds), percent(count.sureWrong, count.sure),
                               percent(count.one, count.sounds), percent(count.wrong, count.one))
            }
            print(text)
        }
        return
    }
    for (title, steady, fixedError) in [("all sources sound in each phase, fixed error 40 us", 1.0, 0.000_040),
                                        ("4 of 10 sources sound in one or two phases only, fixed error 40 us", 0.6, 0.000_040),
                                        ("no source sounds in all phases, fixed error 40 us", 0.0, 0.000_040),
                                        ("4 of 10 sources sound in one or two phases only, fixed error 80 us", 0.6, 0.000_080)] {
        print(title + ", \(soundsOfPhase) sounds in each phase")
        for isOld in [true, false] {
            SourceTracks.usesTurnFit = !isOld
            for sources in [1, 2, 3, 5] {
                var total = [SimCount](repeating: SimCount(), count: 3)
                for run in 0..<runs {
                    let counts = simulateTurns(sources: sources, steady: steady, fixedError: fixedOfAll ?? fixedError, noise: noise, soundsOfPhase: soundsOfPhase, seed: 7000 + run)
                    for phase in 0..<3 {
                        total[phase].sounds += counts[phase].sounds
                        total[phase].one += counts[phase].one
                        total[phase].wrong += counts[phase].wrong
                        total[phase].sure += counts[phase].sure
                        total[phase].sureWrong += counts[phase].sureWrong
                    }
                }
                var text = String(format: "  %@, %d sources:", isOld ? "old rule" : "new rule", sources)
                for (phase, name) in ["before a turn", "after one turn", "after two turns"].enumerated() {
                    let count = total[phase]
                    text += String(format: " %@: one bearing %@ (wrong %@), sure %@ (wrong %@).", name, percent(count.one, count.sounds),
                                   percent(count.wrong, count.one), percent(count.sure, count.sounds), percent(count.sureWrong, count.sure))
                }
                print(text)
            }
        }
    }
}
