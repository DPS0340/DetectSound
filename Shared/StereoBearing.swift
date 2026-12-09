import Foundation

/// The direction of a sound from the stereo recording of the iPhone alone,
/// without a beacon and without the watch.
///
/// The two channels hear at the two ends of one axis of the iPhone. A sound
/// reaches the nearer end first. The time difference gives the angle
/// between the sound and the axis, but not the side of the axis. So one
/// sound has two possible bearings, and the axis is the mirror between
/// them. A second microphone that is not on the axis (the watch) tells the
/// two apart.
enum StereoBearing {
    /// Meters between the two places where the channels hear, on the long
    /// axis of an iPhone 16 Pro: 435 microseconds of sound. From the test
    /// of 2026-12-09 on a hard table (`recordings/2026-12-09-hard-table`):
    /// noise from one MacBook speaker at 25 cm, the iPhone turned in its
    /// place in steps of 45 degrees, two runs with the case and two
    /// without. The 32 values fit an offset of +11 microseconds and a size
    /// of 435 with an error of 22. The case made little difference, and a
    /// second placing changed the offset by 2 to 11 microseconds.
    ///
    /// Before that the value was 0.126 (367 microseconds), from two noise
    /// tests of 2026-12-08 with the iPhone in a case on a bed with a
    /// blanket (`recordings/2026-12-08-quarter` and `-eight`): sizes of
    /// 368, 358 and 354. Why the size is larger on the hard table is not
    /// known. The surface, the distance and the speaker all were different.
    /// With 367 the values of 2026-12-09 fit as well when each half of the
    /// axis has its own offset (+58 at the top end, -37 at the bottom end),
    /// so eight directions do not tell a larger size from such offsets.
    /// The time also changes with the band: from 300 to 1000 Hz the values
    /// at the ends are about 1.5 times larger.
    static let baseline = 0.1492
    /// Seconds. The left channel is this much early for a sound at the
    /// side of the axis, where the two channels must hear at the same time.
    /// The hard table test of 2026-12-09 fit +11 microseconds, 0 to +17 in
    /// its four runs. The value from 2026-12-08 stays, because the
    /// difference is as small as the change from one placing to the next.
    static let channelOffset = -0.000_003
    /// A time difference up to this much above the largest possible value
    /// is a sound at the end of the axis. A larger one is a wrong measure.
    static let tolerance = 1.3

    /// Degrees between the sound and the end of the axis with the left
    /// channel: 0 at that end, 90 at the side, 180 at the other end.
    ///
    /// - Parameter time: Seconds. More than 0 means that the sound was in
    ///   the left channel first.
    static func axisAngle(time: Double, baseline: Double = baseline) -> Double? {
        let part = (time - channelOffset) * PairMath.speedOfSound / baseline
        guard abs(part) <= tolerance else { return nil }
        return acos(min(max(part, -1), 1)) * 180 / .pi
    }

    /// The two possible compass bearings of a sound.
    ///
    /// - Parameter leftBearing: Compass bearing of the end of the axis
    ///   where the left channel is.
    static func bearings(time: Double, leftBearing: Double, baseline: Double = baseline) -> (Double, Double)? {
        guard let angle = axisAngle(time: time, baseline: baseline) else { return nil }
        return (wrap(leftBearing + angle), wrap(leftBearing - angle))
    }

    /// Degrees of error of the bearing for each microsecond of error of the
    /// time difference. It is small at the side of the axis and large near
    /// its ends.
    static func errorPerMicrosecond(time: Double, baseline: Double = baseline) -> Double {
        let part = min(abs((time - channelOffset) * PairMath.speedOfSound / baseline), 0.999)
        return PairMath.speedOfSound / baseline / (1 - part * part).squareRoot() * 1e-6 * 180 / .pi
    }

    private static func wrap(_ bearing: Double) -> Double {
        (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Takes the stereo sound of the microphone as it comes and gives the time
/// difference between the channels for each quarter of a second.
///
/// The sound above 6 kHz is removed first, as in `StereoRecorder`.
final class StereoStream {
    struct Block {
        /// Seconds. More than 0 means that the sound was in the left
        /// channel first. `nil` for a block without a clear sound.
        var time: Double?
        /// dB, the louder channel.
        var level: Double
        /// The time measured without the background, for the record. `nil`
        /// while there is no background, because `time` is then that value.
        var plain: Double?
    }

    /// The sound of the two channels when nothing sounds. In the test of
    /// 2026-12-08 (`recordings/2026-12-08-quiet-speech`), cut to blocks
    /// of this length, speech at 17 decibels above the background gave a
    /// wrong time in 5 of 20 blocks without it and in 0 of 16 with it.
    /// Use it on `queue`.
    private let background = StereoBackground()
    /// One block of this many goes to the background: one each second.
    private static let backgroundStep = 4
    /// Use it on `queue`.
    private var blockCount = 0

    private var step = 1
    private var rate = 0.0
    private var filterLeft = LowPass(cutoff: 6_000, rate: 48_000)
    private var filterRight = LowPass(cutoff: 6_000, rate: 48_000)
    private var restLeft: [Float] = []
    private var restRight: [Float] = []
    private var left: [Float] = []
    private var right: [Float] = []
    private let queue = DispatchQueue(label: "stereo.stream", qos: .utility)
    /// Called on a queue of its own with each block.
    var onBlock: ((Block) -> Void)?

    /// Call on the audio thread.
    func append(left newLeft: UnsafeBufferPointer<Float>, right newRight: UnsafeBufferPointer<Float>, rate newRate: Double) {
        if newRate != rate {
            rate = newRate
            step = max(1, Int((newRate / PairMath.sampleRate).rounded()))
            filterLeft = LowPass(cutoff: 6_000, rate: newRate)
            filterRight = LowPass(cutoff: 6_000, rate: newRate)
            restLeft = []; restRight = []; left = []; right = []
        }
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
        while left.count >= StereoJudge.blockLength {
            let blockLeft = Array(left.prefix(StereoJudge.blockLength))
            let blockRight = Array(right.prefix(StereoJudge.blockLength))
            left.removeFirst(StereoJudge.blockLength)
            right.removeFirst(StereoJudge.blockLength)
            queue.async { [weak self] in
                guard let self else { return }
                self.onBlock?(self.measure(left: blockLeft, right: blockRight))
            }
        }
    }

    /// Call on `queue`.
    private func measure(left: [Float], right: [Float]) -> Block {
        blockCount += 1
        if blockCount % Self.backgroundStep == 0 {
            background.add(left: left, right: right, time: Double(blockCount) * Double(StereoJudge.blockLength) / PairMath.sampleRate)
        }
        var block = Self.block(left: left, right: right)
        if let current = background.current {
            block.plain = block.time
            block.time = StereoJudge.timeDifference(left: left, right: right, background: current.cross)
        }
        return block
    }

    /// One block without a background.
    static func block(left: [Float], right: [Float]) -> Block {
        func level(_ samples: [Float]) -> Double {
            let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1))
            return 10 * log10(max(power, 1e-14)) + 100
        }
        return Block(time: StereoJudge.timeDifference(left: left, right: right), level: max(level(left), level(right)))
    }
}

/// Collects the time differences of the newest blocks and gives the two
/// possible bearings of the sound that they show.
struct StereoDirection {
    struct Result {
        /// Seconds, the middle of the newest blocks.
        var time: Double
        /// Degrees from the end of the axis with the left channel.
        var angle: Double
        var bearings: (Double, Double)
        /// Blocks that gave the result.
        var count: Int
        /// Seconds between the smallest and the largest time difference.
        var range: Double
    }

    /// Seconds. Older blocks do not count.
    static let keepTime = 1.5
    /// Blocks with a clear sound that a result needs.
    static let minBlocks = 2
    /// Seconds. The blocks of one sound from one place agree this well.
    static let maxRange = 0.000_12

    private var blocks: [(at: Double, time: Double)] = []

    /// - Parameter at: Seconds, the time of the block on any clock.
    mutating func add(time: Double?, at: Double) {
        blocks.removeAll { at - $0.at > Self.keepTime }
        if let time { blocks.append((at, time)) }
    }

    mutating func reset() { blocks = [] }

    /// - Parameter leftBearing: Compass bearing of the end of the axis
    ///   where the left channel is.
    func result(leftBearing: Double) -> Result? {
        guard blocks.count >= Self.minBlocks else { return nil }
        let times = blocks.map { $0.time }.sorted()
        let middle = times[times.count / 2]
        let range = times[times.count - 1] - times[0]
        guard range <= Self.maxRange, let angle = StereoBearing.axisAngle(time: middle),
              let bearings = StereoBearing.bearings(time: middle, leftBearing: leftBearing) else { return nil }
        return Result(time: middle, angle: angle, bearings: bearings, count: times.count, range: range)
    }
}
