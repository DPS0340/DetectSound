import Foundation

// Tests of the speed and the distance from the two chirps of a beacon
// (`ChirpPair`), with sound that is made for a watch that moves.

let rate = 48_000.0
let c = PairMath.speedOfSound
var failures = 0
func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }

struct Random { var state: UInt64 = 88172645463325252
    mutating func next() -> Double { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Double(state % 1_000_000) / 1_000_000 - 0.5 } }
var random = Random()

/// The chirp at a time in seconds after its start, as `Beacon.chirp` makes it.
func wave(_ beacon: Beacon, _ t: Double) -> Double {
    let length = Beacon.duration
    guard t >= 0, t < length else { return 0 }
    let phase = 2 * Double.pi * (beacon.low * t + (beacon.high - beacon.low) * t * t / (2 * length))
    return sin(phase) * (0.5 - 0.5 * cos(2 * Double.pi * t / length))
}

/// What a microphone hears of a beacon that starts at `start`, when the
/// distance to the speaker at the time `t` is `distance(t)`. Returns the
/// arrival time of each chirp as the search of the app finds it.
func arrivals(start: Double, echo: (band: Int, seconds: Double, gain: Double)? = nil, distance: (Double) -> Double) -> [Double] {
    let count = Int(0.36 * rate)
    var signal = [Float](repeating: 0, count: count)
    for n in 0..<count {
        let t = Double(n) / rate
        // The sound that arrives now left the speaker at this time.
        let emitted = t - distance(t) / c
        var value = 0.001 * random.next()
        for (band, beacon) in Beacon.all.enumerated() {
            let own = start + Double(band) * Beacon.spacing
            value += wave(beacon, emitted - own)
            if let echo, echo.band == band { value += echo.gain * wave(beacon, emitted - own - echo.seconds) }
        }
        signal[n] = Float(0.2 * value)
    }
    return Beacon.all.map { beacon in
        guard let found = beacon.detect(in: signal, rate: rate) else { return .nan }
        return found.position / rate
    }
}

/// One exchange. The iPhone plays at 0.02 s and the watch at 0.42 s. The
/// clock of the watch shows `offset` seconds less than the clock of the iPhone.
func exchange(offset: Double = 0.003, echoBack: (band: Int, seconds: Double, gain: Double)? = nil, distance: @escaping (Double) -> Double) -> ChirpPair? {
    let phoneStart = 0.02, watchStart = 0.42
    // Each device hears its own chirp at once.
    let out = arrivals(start: phoneStart, distance: distance)
    // The second direction, on a time axis that starts 0.4 s later.
    let back = arrivals(start: watchStart - 0.4, echo: echoBack) { distance($0 + 0.4) }
    var times: [ChirpPair.Times] = []
    for band in 0..<2 {
        let begin = Double(band) * Beacon.spacing
        let watchHeard = out[band] - offset, phoneOwn = phoneStart + begin
        let watchOwn = watchStart + begin - offset, phoneHeard = back[band] + 0.4
        times.append(ChirpPair.Times(out: watchHeard - phoneOwn, back: phoneHeard - watchOwn, start: begin, doppler: Beacon.all[band].dopplerError))
    }
    return ChirpPair(times[0], times[1], selfDistance: 0)
}

// The middle of the exchange: the middle of the four chirps.
let middle = 0.02 + 0.2 + Beacon.spacing / 2 + Beacon.duration / 2

// 1. At rest: no speed, the right distance.
if let pair = exchange(distance: { _ in 0.5 }) {
    print(String(format: "rest: %.4f m, speed %+.4f (out %+.4f, back %+.4f)", pair.meters, pair.speed, pair.outSpeed, pair.backSpeed))
    check("rest: distance within 5 mm", abs(pair.meters - 0.5) < 0.005)
    check("rest: speed under 1 cm/s", abs(pair.speed) < 0.01)
    check("rest: the two directions agree", pair.isSteady)
} else { check("rest: a result", false) }

// 2. A steady speed: one chirp alone is far off, the pair is right.
for speed in [-1.0, -0.3, 0.1, 0.3, 1.0] {
    let far: (Double) -> Double = { 0.6 + speed * ($0 - middle) }
    guard let pair = exchange(distance: far) else { check("speed \(speed): a result", false); continue }
    print(String(format: "speed %+.1f: %.4f m, speed %+.4f (out %+.4f, back %+.4f)", speed, pair.meters, pair.speed, pair.outSpeed, pair.backSpeed))
    check("speed \(speed): speed within 3 % and 1 cm/s", abs(pair.speed - speed) < 0.03 * abs(speed) + 0.01)
    check("speed \(speed): distance at the middle within 1.5 cm", abs(pair.meters - 0.6) < 0.015)
    check("speed \(speed): the two directions agree", pair.isSteady)
}

// One chirp alone at 0.3 m/s is wrong by about 0.81 * 0.3 = 0.24 m.
do {
    let out = arrivals(start: 0.02) { 0.6 + 0.3 * ($0 - 0.07) }
    let up = c * (out[0] - 0.02), down = c * (out[1] - 0.02 - Beacon.spacing)
    print(String(format: "one direction at +0.3 m/s: the chirp up shows %.3f m, the chirp down %.3f m", up, down))
    check("one chirp alone is wrong by more than 0.15 m", up - 0.6 > 0.15 && 0.6 - down > 0.15)
    check("the error of one chirp is the Doppler factor times the speed", abs((up - down) / 2 - Beacon.all[0].dopplerError * 0.3) < 0.04)
}

// 3. The clock difference does not change the result.
if let a = exchange(offset: 0, distance: { 0.6 + 0.3 * ($0 - middle) }), let b = exchange(offset: 0.25, distance: { 0.6 + 0.3 * ($0 - middle) }) {
    check("clock difference: the same speed", abs(a.speed - b.speed) < 0.005 && abs(a.outSpeed - b.outSpeed) < 0.005)
    check("clock difference: the same distance", abs(a.meters - b.meters) < 0.003)
} else { check("clock difference: a result", false) }

// 4. A hand that gets faster: each direction shows its own speed.
if let pair = exchange(distance: { 0.5 + 0.1 * $0 + 0.5 * 1.0 * $0 * $0 }) {
    // speed = 0.1 + 1.0 * t. The chirps of the iPhone are near 0.125 s, those of the watch near 0.525 s.
    print(String(format: "faster: speed %+.3f (out %+.3f, back %+.3f)", pair.speed, pair.outSpeed, pair.backSpeed))
    check("faster: speed to the watch near 0.23 m/s", abs(pair.outSpeed - 0.225) < 0.04)
    check("faster: speed to the iPhone near 0.63 m/s", abs(pair.backSpeed - 0.625) < 0.04)
    check("faster: the two directions disagree", !pair.isSteady)
} else { check("faster: a result", false) }

// 5. At rest, a strong echo 1 ms late in one chirp of one direction looks
// like a speed in that direction only.
if let pair = exchange(echoBack: (band: 1, seconds: 0.001, gain: 3), distance: { _ in 0.5 }) {
    print(String(format: "echo: %.3f m, speed %+.3f (out %+.3f, back %+.3f)", pair.meters, pair.speed, pair.outSpeed, pair.backSpeed))
    check("echo: the direction without the echo shows no speed", abs(pair.outSpeed) < 0.01)
    check("echo: the two directions disagree", !pair.isSteady)
} else { check("echo: a result", false) }

// 6. The same speed from the values that the tracker gets.
do {
    let speed = 0.4, doppler = Beacon.all.map { $0.dopplerError }
    let chirps = (0..<2).map { band -> PairTracker.Chirp in
        let out = 10 + Double(band) * Beacon.spacing, back = out + 0.4
        let meters = 0.6 + speed * ((out + back) / 2 - 10.2) + doppler[band] * speed
        return PairTracker.Chirp(out: out, back: back, meters: meters, doppler: doppler[band])
    }
    check("tracker: speed from two chirps", abs((PairTracker.speed(of: chirps) ?? 9) - speed) < 0.001)
    check("tracker: no speed from one chirp", PairTracker.speed(of: [chirps[0]]) == nil)
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
