import Accelerate
import Foundation

/// The sound for the clock synchronization: a short chirp above the range
/// that people hear.
///
/// The iPhone plays the chirps of `all`, one after the other. Each device
/// searches its recording for each chirp. Each chirp that both devices heard
/// is one measurement of the clock difference.
///
/// A test on an iPhone 16 Pro and an Apple Watch Series 7 compared the bands
/// 18.0-20.5, 19.0-21.5, and 20.0-22.5 kHz. The watch heard the middle band
/// best. `all` holds two chirps in that band: one goes up and one goes down.
/// A search for one of them does not find the other. Two chirps give two
/// measurements from one exchange, so the first exchange can synchronize
/// the clocks.
struct Beacon {
    /// Start and end frequency of the chirp in hertz.
    let low: Double
    let high: Double

    /// Length of one chirp in seconds.
    static let duration = 0.100
    /// Seconds from the start of one chirp to the start of the next.
    static let spacing = 0.110
    static let all = [
        Beacon(low: 19_000, high: 21_500),
        Beacon(low: 21_500, high: 19_000),
    ]
    /// Seconds from the start of the first chirp to the end of the last.
    static var sequenceDuration: Double { Double(all.count - 1) * spacing + duration }
    /// The level measurement removes the sound above this frequency, so no
    /// band of the beacon counts as loud sound.
    static let levelCutoff = 14_000.0

    var name: String { String(format: "%.1f>%.1f kHz", low / 1000, high / 1000) }

    /// Meters of distance error for each m/s at which the distance between
    /// the devices grows (the Doppler effect). A device that goes away
    /// hears the chirp at a lower frequency. A chirp that goes up reaches
    /// that frequency later, so it seems to arrive later, and the distance
    /// seems longer. For a chirp that goes down the value is below zero.
    var dopplerError: Double {
        (low + high) / 2 * Self.duration / (high - low)
    }

    /// A recording at `rate` samples per second holds sound up to half of the rate.
    func isUsable(rate: Double) -> Bool { max(low, high) <= 0.49 * rate }

    /// The chirp with a smooth start and end. The second form (`quadrature`)
    /// has the wave moved by a quarter period.
    func chirp(rate: Double, quadrature: Bool = false) -> [Float] {
        let count = Int(Self.duration * rate)
        let length = Double(count) / rate
        return (0..<count).map { i in
            let t = Double(i) / rate
            let phase = 2 * Double.pi * (low * t + (high - low) * t * t / (2 * length))
            let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(count - 1))
            return Float((quadrature ? cos(phase) : sin(phase)) * window)
        }
    }

    /// All chirps in a row, for the speaker.
    static func sequence(rate: Double, amplitude: Float) -> [Float] {
        var samples = [Float](repeating: 0, count: Int(sequenceDuration * rate) + 1)
        for (index, beacon) in all.enumerated() where beacon.isUsable(rate: rate) {
            let start = Int(Double(index) * spacing * rate)
            for (offset, value) in beacon.chirp(rate: rate).enumerated() {
                samples[start + offset] = value * amplitude
            }
        }
        return samples
    }

    private static let setupLock = NSLock()
    private static var setups: [String: vDSP_DFT_Setup] = [:]

    /// The tables for a transform of one length. They cost time to make, so
    /// they are made once and kept.
    private static func setup(_ length: Int, _ direction: vDSP_DFT_Direction) -> vDSP_DFT_Setup? {
        setupLock.lock()
        defer { setupLock.unlock() }
        let key = "\(length) \(direction.rawValue)"
        if let existing = setups[key] { return existing }
        let made = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(length), direction)
        setups[key] = made
        return made
    }

    struct Detection {
        /// Position of the start of the chirp in samples. The value has a fraction.
        var position: Double
        /// Height of the best match divided by the typical height in the
        /// search window. Sound without the chirp gives a value near 3 to 4.
        var ratio: Double
        /// The strongest match more than 3 ms away from the result.
        var otherPosition = 0.0
        var otherRatio = 0.0
    }

    /// How well the signal matches the chirp at each place: the size of
    /// the match as a power, for a chirp that starts at that sample.
    func matchPower(in signal: [Float], rate: Double) -> [Float]? {
        guard isUsable(rate: rate) else { return nil }
        let inPhase = chirp(rate: rate)
        let quadrature = chirp(rate: rate, quadrature: true)
        let m = inPhase.count
        guard m > 0, signal.count > m + 2 else { return nil }
        let lags = signal.count - m + 1

        // Compare the signal with the two forms of the chirp at every place.
        // The transform to frequencies does this in one step, which costs
        // far less processor time than a comparison place by place.
        var n = 1024
        while n < signal.count { n *= 2 }
        guard let forward = Self.setup(n, .FORWARD), let inverse = Self.setup(n, .INVERSE) else { return nil }
        let zeros = [Float](repeating: 0, count: n)
        var padded = [Float](repeating: 0, count: n)
        padded.replaceSubrange(0..<signal.count, with: signal)
        var signalReal = [Float](repeating: 0, count: n)
        var signalImaginary = [Float](repeating: 0, count: n)
        vDSP_DFT_Execute(forward, padded, zeros, &signalReal, &signalImaginary)
        // The two forms of the chirp are the two parts of one complex signal.
        var chirpReal = [Float](repeating: 0, count: n)
        var chirpImaginary = [Float](repeating: 0, count: n)
        chirpReal.replaceSubrange(0..<m, with: inPhase)
        chirpImaginary.replaceSubrange(0..<m, with: quadrature)
        var templateReal = [Float](repeating: 0, count: n)
        var templateImaginary = [Float](repeating: 0, count: n)
        vDSP_DFT_Execute(forward, chirpReal, chirpImaginary, &templateReal, &templateImaginary)
        // signal times the conjugate of the template, at each frequency
        var productReal = [Float](repeating: 0, count: n)
        var productImaginary = [Float](repeating: 0, count: n)
        for i in 0..<n {
            productReal[i] = signalReal[i] * templateReal[i] + signalImaginary[i] * templateImaginary[i]
            productImaginary[i] = signalImaginary[i] * templateReal[i] - signalReal[i] * templateImaginary[i]
        }
        var first = [Float](repeating: 0, count: n)
        var second = [Float](repeating: 0, count: n)
        vDSP_DFT_Execute(inverse, productReal, productImaginary, &first, &second)
        // power = first * first + second * second
        var power = [Float](repeating: 0, count: lags)
        vDSP_vmma(first, 1, first, 1, second, 1, second, 1, &power, 1, vDSP_Length(lags))
        return power
    }

    /// One place where the signal matches the chirp.
    struct Peak {
        /// Where the chirp starts. `peaks` gives samples with a fraction. A
        /// caller can change the unit, for example to seconds on a clock.
        var position: Double
        /// Decibels over the noise of the search window.
        var level: Double
    }

    /// The best matches of the chirp in `signal`, in the order of their
    /// places. The direct sound, each echo and each false match is one of
    /// them. `pick` then takes the one at the time that the clocks expect.
    ///
    /// While a hand moves, the echoes change fast and the match of the
    /// direct sound is often not much higher than the echoes around it.
    /// A search for the one highest match (`detect`) then finds nothing
    /// that it can trust, although the direct sound is far over the noise.
    ///
    /// - Parameters:
    ///   - count: The most matches in the result.
    ///   - minLevel: Decibels over the noise. Lower matches are left out.
    func peaks(in signal: [Float], rate: Double, count: Int = 16, minLevel: Double = 12) -> [Peak]? {
        guard let power = matchPower(in: signal, rate: rate), power.count > 10 else { return nil }
        // The noise: most places of the window hold no chirp, and a low
        // value of all places does not see the places that do. For noise
        // alone, a fifth of the values lies below 0.223 times the mean.
        var sorted = power
        vDSP_vsort(&sorted, vDSP_Length(sorted.count), 1)
        let noise = Double(sorted[sorted.count / 5]) / 0.223
        guard noise > 0 else { return nil }
        let least = Float(noise * pow(10, minLevel / 10))
        var tops: [Int] = []
        for k in 1..<(power.count - 1) where power[k] >= least && power[k] >= power[k - 1] && power[k] > power[k + 1] {
            tops.append(k)
        }
        tops.sort { power[$0] > power[$1] }
        // Places nearer than the width of one match are the same match.
        let width = Int(rate / abs(high - low))
        var kept: [Int] = []
        for index in tops {
            if kept.count == count { break }
            if kept.allSatisfy({ abs($0 - index) > width }) { kept.append(index) }
        }
        return kept.sorted().map { index in
            // A parabola through the place and its neighbors gives the fraction.
            var position = Double(index)
            let a = Double(power[index - 1]).squareRoot(), b = Double(power[index]).squareRoot(), c = Double(power[index + 1]).squareRoot()
            let curve = a - 2 * b + c
            if curve < 0 { position += 0.5 * (a - c) / curve }
            return Peak(position: position, level: 10 * log10(Double(power[index]) / noise))
        }
    }

    /// The match of the direct sound between two places, or `nil`.
    ///
    /// An echo comes later than the direct sound and can be stronger. So
    /// the result is the earliest match that is almost as high as the
    /// highest one (`echoMargin`).
    static func pick(_ peaks: [Peak], from: Double, to: Double, minLevel: Double = 16) -> Peak? {
        let inside = peaks.filter { $0.position >= from && $0.position <= to }
        guard let best = inside.max(by: { $0.level < $1.level }), best.level >= minLevel else { return nil }
        return inside.first { $0.level >= best.level - echoMargin }
    }
    /// Decibels. See `pick`. The value is the same as the factor 0.36 of
    /// the power in `detect`.
    static let echoMargin = 4.4
    /// Seconds before and after the time that the clocks expect for a
    /// chirp from the other device at no distance. The time after it
    /// holds a distance of 1.5 m and a hand that moves away.
    static let pickBefore = 0.002
    static let pickAfter = 0.006

    /// Finds the chirp in `signal`.
    ///
    /// The search compares the signal with the two forms of the chirp and
    /// uses the size of the two results together. That size does not depend
    /// on the exact phase of the wave, which a small speaker changes. Sound
    /// outside the band of the chirp has almost no effect on the result.
    func detect(in signal: [Float], rate: Double) -> Detection? {
        guard let power = matchPower(in: signal, rate: rate) else { return nil }
        let lags = power.count

        var peak: Float = 0
        var peakIndex: vDSP_Length = 0
        var mean: Float = 0
        vDSP_maxvi(power, 1, &peak, &peakIndex, vDSP_Length(lags))
        vDSP_meanv(power, 1, &mean, vDSP_Length(lags))
        guard mean > 0, peak > 0 else { return nil }
        var index = Int(peakIndex)

        // An echo can be stronger than the direct sound. Use an earlier peak
        // when it is almost as high. Peaks nearer than the width of one match
        // are part of the same match.
        let matchWidth = Int(rate / abs(high - low))
        let earliest = max(1, index - Int(0.010 * rate))
        if earliest < index - matchWidth {
            for k in earliest..<(index - matchWidth)
            where power[k] >= 0.36 * peak && power[k] >= power[k - 1] && power[k] >= power[k + 1] {
                index = k
                break
            }
        }

        // A parabola through the peak and its neighbors gives the fraction.
        var position = Double(index)
        if index > 0, index < lags - 1 {
            let a = Double(power[index - 1]).squareRoot()
            let b = Double(power[index]).squareRoot()
            let c = Double(power[index + 1]).squareRoot()
            let curve = a - 2 * b + c
            if curve < 0 { position += 0.5 * (a - c) / curve }
        }
        // The strongest match at another place, for diagnosis.
        var other: Float = 0
        var otherIndex = 0
        let guardWidth = Int(0.003 * rate)
        for k in 0..<lags where abs(k - index) > guardWidth && power[k] > other {
            other = power[k]
            otherIndex = k
        }
        var detection = Detection(position: position, ratio: Double(power[index] / mean).squareRoot())
        detection.otherPosition = Double(otherIndex)
        detection.otherRatio = Double(other / mean).squareRoot()
        return detection
    }
}
