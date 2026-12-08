import AVFoundation

/// Keeps the most recent seconds of microphone sound with the clock time of
/// each sample. The audio thread writes and other threads read, so a lock
/// protects the data.
///
/// A ring with a fixed rate lowers the rate of the input. A ring without a
/// fixed rate keeps the input as it is, which the search for the beacon needs.
final class AudioRing {
    private let seconds: Double
    private let fixedRate: Double?
    /// Samples per second in the ring. 0 before the first input.
    private var rate = 0.0
    private var capacity = 0
    private var storage: [Float] = []
    /// Samples written since the last reset.
    private var total = 0
    /// Clock time of the sample with the index `anchorIndex`.
    private var anchorTime = 0.0
    private var anchorIndex = 0
    private var hasAnchor = false
    /// Input samples that the last call did not use.
    private var carry: [Float] = []
    /// Position of the next output sample in `carry` plus the new input.
    private var phase = 0.0
    private let lock = NSLock()
    /// The buffers whose clock time is not the time that the count of the
    /// samples before them gives: the clock time of the buffer, and the
    /// difference in seconds. More than zero: samples are missing.
    private var steps: [(time: Double, seconds: Double)] = []
    /// Buffers since the last call of `takeSteps`, the sum of the squares
    /// of their differences, and the largest difference.
    private var stepCount = 0
    private var stepSquares = 0.0
    private var stepLargest = 0.0

    /// The steps of the clock time since the last call, for the log.
    func takeSteps() -> (steps: [(time: Double, seconds: Double)], buffers: Int, typical: Double, largest: Double) {
        lock.lock()
        defer { steps = []; stepCount = 0; stepSquares = 0; stepLargest = 0; lock.unlock() }
        return (steps, stepCount, stepCount > 0 ? (stepSquares / Double(stepCount)).squareRoot() : 0, stepLargest)
    }

    /// - Parameter rate: Samples per second in the ring. `nil` keeps the rate
    ///   of the input.
    init(seconds: Double, rate: Double?) {
        self.seconds = seconds
        fixedRate = rate
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        clear()
    }

    private func clear() {
        total = 0
        hasAnchor = false
        carry = []
        phase = 0
    }

    /// - Parameter hostSeconds: Clock time of the first sample in `samples`.
    func append(_ samples: UnsafeBufferPointer<Float>, inputRate: Double, hostSeconds: Double) {
        let count = samples.count
        guard count > 0, inputRate > 0 else { return }

        lock.lock()
        defer { lock.unlock() }
        let target = fixedRate ?? inputRate
        if target != rate {
            rate = target
            capacity = Int(seconds * rate)
            storage = [Float](repeating: 0, count: capacity)
            clear()
        }

        if inputRate == rate {
            if hasAnchor {
                let difference = hostSeconds - (anchorTime + Double(total - anchorIndex) / rate)
                stepCount += 1
                stepSquares += difference * difference
                if abs(difference) > abs(stepLargest) { stepLargest = difference }
                if abs(difference) > 0.0001, steps.count < 50 { steps.append((hostSeconds, difference)) }
            }
            anchorIndex = total
            anchorTime = hostSeconds
            hasAnchor = true
            for sample in samples {
                storage[total % capacity] = sample
                total += 1
            }
            return
        }

        let step = inputRate / rate
        // Each output sample is the mean of `width` input samples. The mean
        // removes most of the sound above the new rate.
        let width = max(1, Int(step.rounded()))
        let inputStart = hostSeconds - Double(carry.count) / inputRate
        var input = carry
        input.append(contentsOf: samples)

        var position = phase
        var isFirst = true
        while Int(position) + width <= input.count {
            let index = Int(position)
            var sum: Float = 0
            for k in 0..<width { sum += input[index + k] }
            if isFirst {
                anchorIndex = total
                anchorTime = inputStart + (Double(index) + Double(width - 1) / 2) / inputRate
                hasAnchor = true
                isFirst = false
            }
            storage[total % capacity] = sum / Float(width)
            total += 1
            position += step
        }
        let consumed = min(Int(position), input.count)
        carry = Array(input[consumed...])
        phase = position - Double(consumed)
    }

    /// Returns `count` samples that start near the clock time `start`, and the
    /// exact clock time of the first sample. Returns `nil` when the ring does
    /// not hold that time span.
    func read(from start: Double, count: Int) -> (samples: [Float], start: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return unlockedRead(from: start, count: count)
    }

    /// Returns the samples of a time span, the exact clock time of the first
    /// sample, and the rate of the samples.
    func read(from start: Double, seconds: Double) -> (samples: [Float], start: Double, rate: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard let piece = unlockedRead(from: start, count: Int(seconds * rate)) else { return nil }
        return (piece.samples, piece.start, rate)
    }

    private func unlockedRead(from start: Double, count: Int) -> (samples: [Float], start: Double)? {
        guard hasAnchor, count > 0 else { return nil }
        let index = anchorIndex + Int(((start - anchorTime) * rate).rounded())
        guard index >= 0, index >= total - capacity, index + count <= total else { return nil }
        let samples = (0..<count).map { storage[(index + $0) % capacity] }
        return (samples, anchorTime + Double(index - anchorIndex) / rate)
    }
}
