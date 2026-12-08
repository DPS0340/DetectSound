import Foundation

/// A test: does the stereo recording of the iPhone show on which side a
/// sound is? Each half second it compares the left and the right channel and
/// gives the time difference and the level difference as a line of text.
final class StereoProbe {
    /// Samples per result, at 16 kHz.
    private static let block = 8_000
    private var left: [Float] = []
    private var right: [Float] = []
    private var restLeft: [Float] = []
    private var restRight: [Float] = []
    private let queue = DispatchQueue(label: "stereo.probe", qos: .utility)
    /// Compass heading of the iPhone, set on the main thread.
    var heading: Double?
    var onResult: ((String) -> Void)?

    /// Call on the audio thread.
    func append(left newLeft: UnsafePointer<Float>, right newRight: UnsafePointer<Float>, count: Int, rate: Double) {
        // Lower the rate to 16 kHz: the mean of each group of samples.
        let step = max(1, Int((rate / PairMath.sampleRate).rounded()))
        restLeft.append(contentsOf: UnsafeBufferPointer(start: newLeft, count: count))
        restRight.append(contentsOf: UnsafeBufferPointer(start: newRight, count: count))
        var index = 0
        while index + step <= restLeft.count {
            var sumLeft: Float = 0
            var sumRight: Float = 0
            for k in 0..<step {
                sumLeft += restLeft[index + k]
                sumRight += restRight[index + k]
            }
            left.append(sumLeft / Float(step))
            right.append(sumRight / Float(step))
            index += step
        }
        restLeft.removeFirst(index)
        restRight.removeFirst(index)
        guard left.count >= Self.block else { return }
        let blockLeft = Array(left.prefix(Self.block))
        let blockRight = Array(right.prefix(Self.block))
        left.removeFirst(Self.block)
        right.removeFirst(Self.block)
        let heading = self.heading
        queue.async { self.compare(blockLeft, blockRight, heading: heading) }
    }

    private func compare(_ left: [Float], _ right: [Float], heading: Double?) {
        func rms(_ samples: [Float]) -> Double {
            (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
        }
        let margin = 16
        let piece = Array(left[margin..<(left.count - margin)])
        guard let match = PairMath.findWeighted(piece, in: right, maxShift: 10) else { return }
        // More than 0: the sound was in the left channel first.
        let time = (match.position - Double(margin)) / PairMath.sampleRate * 1_000_000
        let levelLeft = rms(left)
        let levelRight = rms(right)
        guard levelLeft > 0, levelRight > 0 else { return }
        let level = 20 * log10(levelLeft / levelRight)
        onResult?(String(format: "[stereo] left first by %+5.0f us, left louder by %+5.1f dB, score %.2f, contrast %.1f, loudness %.0f dB, heading %.0f",
                         time, level, match.score, match.contrast, 20 * log10(levelLeft) + 100, heading ?? -1))
    }
}
