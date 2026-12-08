import Foundation

// Checks of the direction from the stereo recording alone: the angle from
// a time difference, the two mirror bearings, and the whole way from two
// made channels of noise to a bearing.

var failures = 0
func check(_ name: String, _ condition: Bool) {
    print("\(condition ? "PASS" : "FAIL") \(name)")
    if !condition { failures += 1 }
}

func gap(_ a: Double, _ b: Double) -> Double {
    let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
    return min(difference, 360 - difference)
}

let longest = StereoBearing.baseline / PairMath.speedOfSound
let offset = StereoBearing.channelOffset

// 1. The angle.
check("no time difference is a sound at the side", abs((StereoBearing.axisAngle(time: offset) ?? -1) - 90) < 1e-9)
check("the largest time difference is a sound at the left end", abs(StereoBearing.axisAngle(time: offset + longest) ?? -1) < 1e-6)
check("the other sign is the other end", abs((StereoBearing.axisAngle(time: offset - longest) ?? -1) - 180) < 1e-6)
check("a little too large still counts as the end", StereoBearing.axisAngle(time: offset + 1.2 * longest) == 0)
check("much too large is a wrong measure", StereoBearing.axisAngle(time: offset + 1.5 * longest) == nil)

// 2. The two bearings are mirror images, and the axis is the mirror.
for (angle, left) in [(60.0, 0.0), (30.0, 250.0), (120.0, 90.0)] {
    let time = cos(angle * .pi / 180) * longest + offset
    let both = StereoBearing.bearings(time: time, leftBearing: left)!
    check(String(format: "angle %.0f, left end at %.0f: bearings %.0f and %.0f", angle, left, both.0, both.1),
          gap(both.0, left + angle) < 1e-6 && gap(both.1, left - angle) < 1e-6)
}

// 3. From sound to bearing. A source of noise, the right channel later or
// earlier by the time that the angle gives. The delay is a part of a sample,
// so the noise is made at 16 times the rate.
struct Random {
    var seed: UInt64
    mutating func normal() -> Double {
        func uniform() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (-2 * log(max(uniform(), 1e-12))).squareRoot() * cos(2 * .pi * uniform())
    }
}

func channels(angle: Double, noise: Double, seed: UInt64) -> (left: [Float], right: [Float]) {
    let factor = 16, count = StereoJudge.blockLength
    var random = Random(seed: seed)
    // Noise with most of its power below 3 kHz, as speech has.
    var fine = [Double](repeating: 0, count: (count + 64) * factor)
    var state = 0.0, slow = 0.0
    for index in fine.indices {
        state += 0.08 * (random.normal() - state)
        slow += 0.04 * (state - slow)
        fine[index] = slow
    }
    // More than 0: the left channel first, so the right channel is later.
    let delay = Int(((cos(angle * .pi / 180) * longest + offset) * PairMath.sampleRate * Double(factor)).rounded())
    var left = [Float](repeating: 0, count: count), right = left
    let scale = (fine.reduce(0) { $0 + $1 * $1 } / Double(fine.count)).squareRoot()
    for index in 0..<count {
        let at = (index + 32) * factor
        left[index] = Float(fine[at] / scale + noise * random.normal())
        right[index] = Float(fine[at - delay] / scale + noise * random.normal())
    }
    return (left, right)
}

for noise in [0.0, 0.3] {
    var worst = 0.0
    for angle in stride(from: 30.0, through: 150.0, by: 15.0) {
        var direction = StereoDirection()
        for block in 0..<4 {
            let sound = channels(angle: angle, noise: noise, seed: UInt64(angle) * 31 + UInt64(block) + 1)
            direction.add(time: StereoStream.block(left: sound.left, right: sound.right).time, at: Double(block) * 0.25)
        }
        guard let result = direction.result(leftBearing: 40) else {
            check(String(format: "angle %.0f with noise %.1f gives a result", angle, noise), false)
            continue
        }
        let error = min(gap(result.bearings.0, 40 + angle), gap(result.bearings.1, 40 + angle))
        worst = max(worst, error)
        print(String(format: "  angle %3.0f, noise %.1f: time %+4.0f us, bearings %3.0f or %3.0f, error %.1f degrees, 10 us is %.1f degrees",
                     angle, noise, result.time * 1e6, result.bearings.0, result.bearings.1, error, 10 * StereoBearing.errorPerMicrosecond(time: result.time)))
    }
    check(String(format: "with noise %.1f the bearing is right within 6 degrees from 30 to 150", noise), worst <= 6)
}

// 4. Silence and noise without a common sound give no result.
var quiet = StereoDirection()
var random = Random(seed: 9)
for block in 0..<4 {
    let left = (0..<StereoJudge.blockLength).map { _ in Float(random.normal()) }
    let right = (0..<StereoJudge.blockLength).map { _ in Float(random.normal()) }
    quiet.add(time: StereoStream.block(left: left, right: right).time, at: Double(block) * 0.25)
}
check("two channels of different noise give no bearing", quiet.result(leftBearing: 0) == nil)

// 5. Blocks that disagree give no result.
var mixed = StereoDirection()
mixed.add(time: 0.000_10, at: 0)
mixed.add(time: -0.000_15, at: 0.25)
check("blocks that disagree give no bearing", mixed.result(leftBearing: 0) == nil)
var old = StereoDirection()
old.add(time: 0.000_10, at: 0)
old.add(time: 0.000_11, at: 0.25)
old.add(time: nil, at: 3)
check("old blocks do not count", old.result(leftBearing: 0) == nil)

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
