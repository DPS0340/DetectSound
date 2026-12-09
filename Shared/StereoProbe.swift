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
    /// A test (launch argument `-stereoDump YES` with `-stereoTest YES`):
    /// the file `stereo-test.bin` in the documents of the app gets each block
    /// of the two channels at 16 kHz, as 16-bit values, left and right in
    /// turn. One block is 8000 values of each channel. The line of a block
    /// ends with its number, so block n starts at byte n * 32000. The file
    /// and the numbers go on when the recording starts again.
    private static let dump: FileHandle? = {
        guard UserDefaults.standard.bool(forKey: "stereoDump"),
              let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let file = folder.appendingPathComponent("stereo-test.bin")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        return try? FileHandle(forWritingTo: file)
    }()
    /// The number of the next block. Only the queue of the probe in use changes it.
    private static var blocks = 0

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
        let number = Self.blocks
        Self.blocks += 1
        let dump = Self.dump
        if let dump {
            var values = [Int16](repeating: 0, count: 2 * left.count)
            for index in 0..<left.count {
                values[2 * index] = Int16((max(-1, min(1, left[index])) * 32_767).rounded())
                values[2 * index + 1] = Int16((max(-1, min(1, right[index])) * 32_767).rounded())
            }
            dump.write(values.withUnsafeBufferPointer { Data(buffer: $0) })
        }
        func rms(_ samples: [Float]) -> Double {
            (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
        }
        let margin = 16
        let piece = Array(left[margin..<(left.count - margin)])
        guard let match = PairMath.findWeighted(piece, in: right, maxShift: 10) else {
            if dump != nil { onResult?("[stereo] no match, block \(number)") }
            return
        }
        // More than 0: the sound was in the left channel first.
        let time = (match.position - Double(margin)) / PairMath.sampleRate * 1_000_000
        let levelLeft = rms(left)
        let levelRight = rms(right)
        guard levelLeft > 0, levelRight > 0 else { return }
        let level = 20 * log10(levelLeft / levelRight)
        onResult?(String(format: "[stereo] left first by %+5.0f us, left louder by %+5.1f dB, score %.2f, contrast %.1f, loudness %.0f dB, heading %.0f",
                         time, level, match.score, match.contrast, 20 * log10(levelLeft) + 100, heading ?? -1)
                  + (dump == nil ? "" : ", block \(number)"))
    }
}
