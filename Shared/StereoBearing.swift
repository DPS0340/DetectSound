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
    /// axis of an iPhone 16 Pro. From two noise tests of 2026-12-08
    /// (`recordings/2026-12-08-quarter` and `-eight`): loud noise from the
    /// Mac, turns that the gyroscope measured. The iPhone was in a case
    /// and lay on a bed with a blanket, not on a hard table.
    /// The size of the cosine was 368, 358 and 354 microseconds in three
    /// fits, so the baseline is sure within a few percent. An older test
    /// with a voice gave 300; it cut off all sounds near the ends.
    ///
    /// The offset is not sure. The first test gave -3 microseconds. In the
    /// second test the sounds on the half of the bottom end fit an offset
    /// of -38 and the sounds on the half of the top end an offset of +118,
    /// each within 8 microseconds. A sound at the top end gave +364 in one
    /// test and +473 in the other. At the bottom end the value was -360 to
    /// -385 in all tests. So a bearing on the half of the top end can be
    /// wrong by 100 microseconds: 16 degrees at the side, more near the end.
    /// The cause is not known. The blanket can be a part of it: a soft
    /// surface covers the microphone at the back in a new way each time
    /// the iPhone is put down. A test on a hard table must come before a
    /// change of these values.
    static let baseline = 0.126
    /// Seconds. The left channel is this much early for a sound at the
    /// side of the axis, where the two channels must hear at the same time.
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
