import AVFoundation
import Foundation

/// Decides if a sound is strong enough to start a stereo check. A check
/// stops the normal listening for about 3 seconds, so the noise of a quiet
/// room must not start one.
struct SideCheckGate {
    /// dB. A quiet room gives levels to about 40 dB.
    static let minLevel = 45.0
    /// dB above the background level.
    static let margin = 10.0
    /// The number of level values that give the background level. The watch
    /// sends about one value each second.
    static let historyCount = 60
    /// The background level needs this number of values.
    static let minHistory = 5

    private(set) var levels: [Double] = []

    mutating func add(_ level: Double) {
        levels.append(level)
        if levels.count > Self.historyCount { levels.removeFirst() }
    }

    /// The level of the room: a low value of the recent levels. A sound that
    /// is shorter than most of a minute does not change it.
    var background: Double? {
        guard levels.count >= Self.minHistory else { return nil }
        return levels.sorted()[levels.count / 5]
    }

    /// The level that a sound must have.
    var threshold: Double {
        max(Self.minLevel, (background ?? 0) + Self.margin)
    }

    /// An abnormal sound always starts a check.
    func allows(level: Double, isAnomalous: Bool) -> Bool {
        isAnomalous || level >= threshold
    }
}

/// The axis of the iPhone along which the two channels of a stereo
/// recording are.
enum StereoAxis: String {
    /// The long side. The left channel is at the top end.
    case long
    /// The short side. The left channel is at the right side of the screen,
    /// because the microphone looks out of the screen like the front camera.
    case short
}

/// Decides on which side of the iPhone a sound is.
///
/// The iPhone and the watch together give two possible places for a sound.
/// The two places are mirror images: the line between the devices is the
/// mirror. The stereo recording of the iPhone has two channels along one
/// axis of the iPhone. A sound arrives first at the channel on its side, so
/// the recording tells the two places apart when they are on different
/// sides of that axis.
struct StereoJudge {
    /// The channel that the sound reached first.
    enum Side: String {
        case left, right
    }

    /// Samples in one comparison of the two channels, at `PairMath.sampleRate`.
    static let blockLength = 4_000
    /// Largest time difference between the channels, in samples.
    private static let maxShift = 10.0
    /// A block counts when its best match is this much higher than a match
    /// at an impossible time difference. Noise and silence stay below it.
    static let minContrast = 3.0
    /// Seconds. A smaller time difference is a sound from the middle, which
    /// is on no side.
    static let minTime = 0.000_10
    /// Blocks that must agree before there is a result.
    static let minVotes = 3
    /// Part of the blocks that must have the same sign.
    static let minShare = 0.7
    /// An axis must be at least this level, from 0 (upright) to 1 (level).
    static let minLevel = 0.5
    /// The two places must be at least this far from the middle of the
    /// axis: the cosine of the angle between the place and the axis. 0.25
    /// is about 15 degrees from the middle.
    static let minSeparation = 0.25

    private(set) var leftVotes = 0
    private(set) var rightVotes = 0
    private(set) var blocks = 0
    /// The time differences of the blocks that count, in seconds.
    private(set) var times: [Double] = []

    /// Text about the votes, for the diagnosis.
    var note: String {
        let middle = times.isEmpty ? "" : String(format: ", middle %+.0f us", times.sorted()[times.count / 2] * 1_000_000)
        return "left \(leftVotes), right \(rightVotes) of \(blocks) blocks\(middle)"
    }

    /// The time difference of one block in seconds. More than 0 means that
    /// the sound was in the left channel first. `nil` for a block that has
    /// no clear sound. With a background, only the part of the sound above
    /// the background counts.
    static func timeDifference(left: [Float], right: [Float], background: PairMath.CrossSpectrum? = nil) -> Double? {
        let margin = Int(maxShift) + 6
        guard left.count == right.count, left.count > 4 * margin else { return nil }
        let piece = Array(left[margin..<(left.count - margin)])
        guard let match = PairMath.findWeighted(piece, in: right, maxShift: maxShift, background: background),
              match.contrast >= minContrast else { return nil }
        return (match.position - Double(margin)) / PairMath.sampleRate
    }

    /// The cross spectrum of the two channels, cut the same way as in
    /// `timeDifference`. It is what `StereoBackground` collects.
    static func crossSpectrum(left: [Float], right: [Float]) -> PairMath.CrossSpectrum? {
        let margin = Int(maxShift) + 6
        guard left.count == right.count, left.count > 4 * margin else { return nil }
        return PairMath.crossSpectrum(Array(left[margin..<(left.count - margin)]), in: right)
    }

    /// Adds one block of the two channels at `PairMath.sampleRate`.
    mutating func add(left: [Float], right: [Float]) {
        blocks += 1
        guard let time = Self.timeDifference(left: left, right: right), abs(time) >= Self.minTime else { return }
        times.append(time)
        if time > 0 { leftVotes += 1 } else { rightVotes += 1 }
    }

    /// The side that most blocks show, or `nil` without a clear majority.
    var side: Side? {
        let votes = leftVotes + rightVotes
        guard votes >= Self.minVotes else { return nil }
        if Double(leftVotes) >= Self.minShare * Double(votes) { return .left }
        if Double(rightVotes) >= Self.minShare * Double(votes) { return .right }
        return nil
    }

    /// How well an axis tells two mirror bearings apart: 0 when both are on
    /// the same side of it, up to 1 when they are at its two ends.
    ///
    /// - Parameter leftBearing: Compass bearing of the end of the axis where
    ///   the left channel is.
    static func separation(of bearings: (Double, Double), leftBearing: Double) -> Double {
        let first = cos((bearings.0 - leftBearing) * .pi / 180)
        let second = cos((bearings.1 - leftBearing) * .pi / 180)
        return first * second < 0 ? min(abs(first), abs(second)) : 0
    }

    /// From two mirror bearings, the one on the given side of the axis.
    /// Returns `nil` when the axis cannot tell them apart.
    static func pick(_ side: Side, from bearings: (Double, Double), leftBearing: Double) -> Double? {
        guard separation(of: bearings, leftBearing: leftBearing) >= minSeparation else { return nil }
        let isFirstLeft = cos((bearings.0 - leftBearing) * .pi / 180) > 0
        return (side == .left) == isFirstLeft ? bearings.0 : bearings.1
    }

    /// The axis that tells the two bearings apart best, or `nil` when no
    /// axis can. An axis that stands upright does not count.
    static func bestAxis(for bearings: (Double, Double), axes: [StereoAxis: (bearing: Double, level: Double)]) -> StereoAxis? {
        var best: (axis: StereoAxis, value: Double)?
        for axis in [StereoAxis.long, .short] {
            guard let state = axes[axis], state.level >= minLevel else { continue }
            let value = separation(of: bearings, leftBearing: state.bearing)
            if value >= minSeparation, value > (best?.value ?? 0) { best = (axis, value) }
        }
        return best?.axis
    }
}

/// Keeps a short stereo recording at `PairMath.sampleRate` for the judge.
/// The sound above 6 kHz is removed first, so the beacon of the watch has
/// no effect on the result.
final class StereoRecorder {
    private let lock = NSLock()
    private let step: Int
    private var filterLeft: LowPass
    private var filterRight: LowPass
    private var restLeft: [Float] = []
    private var restRight: [Float] = []
    private var left: [Float] = []
    private var right: [Float] = []

    init(rate: Double) {
        step = max(1, Int((rate / PairMath.sampleRate).rounded()))
        filterLeft = LowPass(cutoff: 6_000, rate: rate)
        filterRight = LowPass(cutoff: 6_000, rate: rate)
    }

    /// Call on the audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.channelCount >= 2, buffer.frameLength > 0, let channels = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        append(left: UnsafeBufferPointer(start: channels[0], count: count),
               right: UnsafeBufferPointer(start: channels[1], count: count))
    }

    func append(left newLeft: UnsafeBufferPointer<Float>, right newRight: UnsafeBufferPointer<Float>) {
        lock.lock()
        defer { lock.unlock() }
        restLeft.append(contentsOf: filterLeft.process(newLeft))
        restRight.append(contentsOf: filterRight.process(newRight))
        // Each sample at the lower rate is the mean of a group of samples.
        var index = 0
        while index + step <= restLeft.count {
            var sumLeft: Float = 0
            var sumRight: Float = 0
            for k in index..<(index + step) {
                sumLeft += restLeft[k]
                sumRight += restRight[k]
            }
            left.append(sumLeft / Float(step))
            right.append(sumRight / Float(step))
            index += step
        }
        restLeft.removeFirst(index)
        restRight.removeFirst(index)
    }

    /// The votes of all blocks after the first `skip` seconds.
    func judge(skip: Double) -> StereoJudge {
        lock.lock()
        defer { lock.unlock() }
        var judge = StereoJudge()
        var start = Int(skip * PairMath.sampleRate)
        while start + StereoJudge.blockLength <= left.count {
            let end = start + StereoJudge.blockLength
            judge.add(left: Array(left[start..<end]), right: Array(right[start..<end]))
            start = end
        }
        return judge
    }
}
