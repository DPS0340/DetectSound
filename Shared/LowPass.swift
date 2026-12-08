import Foundation

/// A low-pass filter (Butterworth, order 8) that keeps its state from one
/// buffer to the next.
///
/// The level measurement uses it to remove the band of the synchronization
/// beacon, so the beacon does not count as loud sound.
struct LowPass {
    private struct Section {
        var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0
        var z2: Float = 0
    }

    private var sections: [Section] = []

    /// A rate that cannot hold sound above the cutoff needs no filter. The
    /// input then passes without change.
    init(cutoff: Double, rate: Double) {
        guard cutoff < 0.45 * rate else { return }
        let w0 = 2 * Double.pi * cutoff / rate
        for k in 0..<4 {
            let q = 1 / (2 * cos(Double.pi * Double(2 * k + 1) / 16))
            let alpha = sin(w0) / (2 * q)
            let a0 = 1 + alpha
            sections.append(Section(
                b0: Float((1 - cos(w0)) / 2 / a0),
                b1: Float((1 - cos(w0)) / a0),
                b2: Float((1 - cos(w0)) / 2 / a0),
                a1: Float(-2 * cos(w0) / a0),
                a2: Float((1 - alpha) / a0)
            ))
        }
    }

    mutating func process(_ input: UnsafeBufferPointer<Float>) -> [Float] {
        var output = Array(input)
        guard !sections.isEmpty else { return output }
        output.withUnsafeMutableBufferPointer { samples in
            for index in sections.indices {
                var s = sections[index]
                for i in 0..<samples.count {
                    let x = samples[i]
                    let y = s.b0 * x + s.z1
                    s.z1 = s.b1 * x - s.a1 * y + s.z2
                    s.z2 = s.b2 * x - s.a2 * y
                    samples[i] = y
                }
                sections[index] = s
            }
        }
        return output
    }
}
