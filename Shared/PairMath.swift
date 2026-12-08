import Accelerate
import Foundation

/// Signal processing for the pair of microphones (iPhone and watch).
/// The sound pieces that the devices compare are mono at `sampleRate`.
/// See `Beacon` for the sound of the clock synchronization.
enum PairMath {
    static let sampleRate = 16_000.0
    static let speedOfSound = 343.0

    struct Match {
        /// Position of the best match in samples. The value has a fraction.
        var position: Double
        /// Normalized correlation at the best match, from 0 to 1.
        var score: Double
        /// Height of the match divided by the largest height at time
        /// differences that are not possible. 0 when the method gives none.
        var contrast = 0.0
    }

    /// Finds `template` in `signal` with normalized cross-correlation.
    static func find(_ template: [Float], in signal: [Float]) -> Match? {
        let m = template.count
        guard signal.count >= m, m > 0 else { return nil }
        let lags = signal.count - m + 1
        let templateEnergy = template.reduce(Float(0)) { $0 + $1 * $1 }
        guard templateEnergy > 0 else { return nil }

        var correlation = [Float](repeating: 0, count: lags)
        var energy = [Float](repeating: 0, count: lags)
        var running: Float = 0
        for i in 0..<m { running += signal[i] * signal[i] }
        signal.withUnsafeBufferPointer { s in
            template.withUnsafeBufferPointer { t in
                for k in 0..<lags {
                    var sum: Float = 0
                    for i in 0..<m { sum += s[k + i] * t[i] }
                    correlation[k] = sum
                    energy[k] = running
                    if k + m < s.count {
                        running += s[k + m] * s[k + m] - s[k] * s[k]
                    }
                }
            }
        }

        var bestIndex = 0
        var bestScore: Float = -1
        var scores = [Float](repeating: 0, count: lags)
        for k in 0..<lags {
            let norm = (templateEnergy * max(energy[k], 1e-12)).squareRoot()
            scores[k] = correlation[k] / norm
            if scores[k] > bestScore {
                bestScore = scores[k]
                bestIndex = k
            }
        }

        // A parabola through the peak and its neighbors gives the fraction.
        var position = Double(bestIndex)
        if bestIndex > 0, bestIndex < lags - 1 {
            let a = Double(scores[bestIndex - 1])
            let b = Double(scores[bestIndex])
            let c = Double(scores[bestIndex + 1])
            let curve = a - 2 * b + c
            if curve < 0 { position += 0.5 * (a - c) / curve }
        }
        return Match(position: position, score: Double(bestScore))
    }

    /// Finds `piece` in `signal` in a way that also works for music.
    ///
    /// The plain comparison of `find` follows the strongest part of the
    /// sound. In music that is the bass, and a low note looks almost the same
    /// one millisecond earlier or later. Echoes of the room then move the
    /// result. This method compares the two sounds frequency by frequency,
    /// from 300 Hz to 7 kHz, in short frames. A frequency counts by how
    /// constant its time difference is from frame to frame, not by how loud
    /// it is (a form of the method GCC-PHAT). The many high parts of the
    /// sound then decide, and a frequency that holds only noise counts little.
    ///
    /// `piece` must lie near the middle of `signal`: the two lengths differ
    /// by twice the margin of the search. The score is from 0 to 1.
    ///
    /// - Parameter maxShift: Largest distance of the result from the middle,
    ///   in samples. A steady note repeats after one period, so a search
    ///   wider than the largest possible time difference finds false places.
    /// - Parameter background: The cross spectrum of the same two signals
    ///   at a time without the sound, from `crossSpectrum`. The match then
    ///   uses only what the sound adds to it.
    static func findWeighted(_ piece: [Float], in signal: [Float], maxShift: Double? = nil,
                             background: CrossSpectrum? = nil) -> Match? {
        let n = crossFrame
        let margin = (signal.count - piece.count) / 2
        guard var cross = crossSpectrum(piece, in: signal) else { return nil }
        let factor = 4
        let size = n * factor
        guard let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else { return nil }
        defer { vDSP_DFT_DestroySetup(inverse) }
        let first = cross.first, last = cross.last
        if let background, background.frames > 0, background.real.count == cross.real.count {
            // The part of the cross spectrum that is there without a
            // sound. What stays is from the sound.
            // A frequency where the sound is not clearly above the
            // background does not count: the background changes from
            // piece to piece, so the difference there is not a sound.
            let scale = Float(cross.frames) / Float(background.frames)
            for bin in first...last {
                if cross.size[bin] < Float(backgroundGate) * scale * background.size[bin] {
                    cross.size[bin] = 0
                } else {
                    cross.real[bin] -= scale * background.real[bin]
                    cross.imaginary[bin] -= scale * background.imaginary[bin]
                }
            }
        }
        let crossReal = cross.real, crossImaginary = cross.imaginary, crossSize = cross.size

        // The longer inverse transform gives four values for each sample.
        var real = [Float](repeating: 0, count: size)
        var imaginary = [Float](repeating: 0, count: size)
        for bin in first...last where crossSize[bin] > 0 {
            let re = crossReal[bin] / crossSize[bin]
            let im = crossImaginary[bin] / crossSize[bin]
            real[bin] = re
            imaginary[bin] = im
            // The mirror frequency makes the result a real signal.
            real[size - bin] = re
            imaginary[size - bin] = -im
        }
        var correlation = [Float](repeating: 0, count: size)
        var unused = [Float](repeating: 0, count: size)
        vDSP_DFT_Execute(inverse, real, imaginary, &correlation, &unused)

        // Time differences from -margin to +margin samples. The negative
        // ones are at the end of the result.
        var bestIndex = 0
        var peak = -Float.infinity
        let reach = min(margin * factor, Int(((maxShift ?? Double(margin)) * Double(factor)).rounded(.up)))
        for shift in -reach...reach {
            let value = correlation[(shift + size) % size]
            if value > peak {
                peak = value
                bestIndex = shift
            }
        }
        var shift = Double(bestIndex)
        if abs(bestIndex) < reach {
            let a = Double(correlation[(bestIndex - 1 + size) % size])
            let b = Double(peak)
            let c = Double(correlation[(bestIndex + 1 + size) % size])
            let curve = a - 2 * b + c
            if curve < 0 { shift += 0.5 * (a - c) / curve }
        }
        let best = Double(2 * (last - first + 1))
        // The same value at time differences that are not possible, from 8
        // to 28 ms. Two sounds without a common source give the same height
        // there as at the possible places. A common source, also a quiet
        // one, stands above it.
        var floor: Float = 0
        for distance in (8 * size / 64)...(28 * size / 64) {
            floor = max(floor, correlation[distance], correlation[size - distance])
        }
        var match = Match(position: Double(margin) + shift / Double(factor), score: Double(peak) / best)
        match.contrast = floor > 0 ? Double(peak / floor) : 0
        return match
    }

    /// Samples in one frame of `crossSpectrum`.
    static let crossFrame = 1024
    /// A frequency counts in a match with a background when the two
    /// channels together are this many times as strong as the background.
    /// Test of 2026-12-08 with speech from a known direction at 12 and 7
    /// decibels above the background (`recordings/2026-12-08-quiet-speech`):
    /// with 2, 31 times were right and 2 wrong. With 3, 26 were right and
    /// 6 wrong. Without a background 29 were right and 13 wrong.
    static var backgroundGate = 2.0

    /// The cross spectrum of two sounds: for each frequency, the sum over
    /// short frames of one spectrum times the mirror of the other.
    struct CrossSpectrum {
        var real: [Float]
        var imaginary: [Float]
        /// The sum over the frames of the size of each product.
        var size: [Float]
        var frames: Int
        /// The first and the last frequency in use, 300 Hz to 7 kHz.
        var first: Int
        var last: Int

        /// Adds the frames of another cross spectrum.
        mutating func add(_ other: CrossSpectrum) {
            guard other.real.count == real.count else { return }
            for bin in first...last {
                real[bin] += other.real[bin]
                imaginary[bin] += other.imaginary[bin]
                size[bin] += other.size[bin]
            }
            frames += other.frames
        }
    }

    /// The cross spectrum of `piece` and the middle of `signal`. The two
    /// lengths differ by twice the margin of the search.
    static func crossSpectrum(_ piece: [Float], in signal: [Float]) -> CrossSpectrum? {
        let n = crossFrame
        let hop = n / 2
        let margin = (signal.count - piece.count) / 2
        guard piece.count >= n, margin >= 1, margin < n / 4 else { return nil }
        guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD) else { return nil }
        defer { vDSP_DFT_DestroySetup(forward) }
        let window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let zeros = [Float](repeating: 0, count: n)
        func spectrum(_ samples: [Float], from start: Int) -> (real: [Float], imaginary: [Float]) {
            var input = [Float](repeating: 0, count: n)
            for i in 0..<n { input[i] = samples[start + i] * window[i] }
            var real = [Float](repeating: 0, count: n)
            var imaginary = [Float](repeating: 0, count: n)
            vDSP_DFT_Execute(forward, input, zeros, &real, &imaginary)
            return (real, imaginary)
        }
        let binWidth = sampleRate / Double(n)
        let first = max(1, Int((300 / binWidth).rounded(.up)))
        let last = min(n / 2 - 1, Int(7_000 / binWidth))
        var cross = CrossSpectrum(real: [Float](repeating: 0, count: n / 2), imaginary: [Float](repeating: 0, count: n / 2),
                                  size: [Float](repeating: 0, count: n / 2), frames: 0, first: first, last: last)
        var start = 0
        while start + n <= piece.count {
            let x = spectrum(piece, from: start)
            let y = spectrum(signal, from: start + margin)
            for bin in first...last {
                let re = y.real[bin] * x.real[bin] + y.imaginary[bin] * x.imaginary[bin]
                let im = y.imaginary[bin] * x.real[bin] - y.real[bin] * x.imaginary[bin]
                cross.real[bin] += re
                cross.imaginary[bin] += im
                cross.size[bin] += (re * re + im * im).squareRoot()
            }
            cross.frames += 1
            start += hop
        }
        return cross
    }

    /// Angle between the phone-to-watch axis and the direction of the source,
    /// in degrees from 0 (source behind the watch) to 180 (behind the phone).
    ///
    /// - Parameter tdoa: Arrival time at the watch minus arrival time at the
    ///   phone, in seconds.
    static func axisAngle(tdoa: Double, distance: Double) -> Double? {
        guard distance > 0 else { return nil }
        let cosine = -tdoa * speedOfSound / distance
        // A value a little outside the range is measurement noise.
        guard abs(cosine) <= 1.3 else { return nil }
        return acos(min(max(cosine, -1), 1)) * 180 / .pi
    }

    struct Location {
        /// Angle between the phone-to-watch axis and the direction of the
        /// source, as `axisAngle(tdoa:distance:)` gives it.
        var axisAngle: Double
        /// Distance of the source from the middle between the devices, in meters.
        var range: Double
    }

    /// Longest distance that the level difference can still show.
    static let maxRange = 10.0

    /// Place of a near source from the difference of its arrival times and
    /// the difference of its levels at the two microphones.
    ///
    /// The time difference gives how much farther the source is from one
    /// device than from the other. Sound gets weaker with distance, so the
    /// level difference gives the ratio of the two distances. The two values
    /// together give both distances. A far source has almost the same level
    /// at both devices, and the result is then `nil`.
    ///
    /// - Parameters:
    ///   - tdoa: Arrival time at the watch minus arrival time at the phone,
    ///     in seconds.
    ///   - levelDifference: Level at the watch minus level at the phone, in
    ///     decibels, after the correction for the two microphones.
    static func locate(tdoa: Double, levelDifference: Double, distance: Double) -> Location? {
        guard distance > 0, abs(levelDifference) >= 1 else { return nil }
        let pathDifference = tdoa * speedOfSound          // watch minus phone
        guard abs(pathDifference) <= 1.1 * distance else { return nil }
        let ratio = pow(10, levelDifference / 20)         // phone divided by watch
        let toWatch = pathDifference / (1 - ratio)
        guard toWatch.isFinite, toWatch > 0.02 else { return nil }
        let toPhone = ratio * toWatch
        // A level difference larger than the place of the devices allows
        // means a source very near one device. The nearest possible place is
        // on the line between the devices.
        if toPhone + toWatch < distance {
            return Location(axisAngle: pathDifference > 0 ? 180 : 0, range: abs(pathDifference) / 2)
        }
        // The phone is at 0 and the watch is at `distance` on the axis.
        let along = (toPhone * toPhone - toWatch * toWatch + distance * distance) / (2 * distance)
        let acrossSquared = max(toPhone * toPhone - along * along, 0)
        let fromMiddle = along - distance / 2
        let range = (fromMiddle * fromMiddle + acrossSquared).squareRoot()
        guard range <= maxRange else { return nil }
        return Location(axisAngle: atan2(acrossSquared.squareRoot(), fromMiddle) * 180 / .pi, range: range)
    }

    /// Degrees from the top edge of the screen of a watch to the direction
    /// that the forearm points in, clockwise. The band goes around the
    /// wrist, so the top edge points across the forearm: to the left of the
    /// wearer on the left wrist and to the right on the right wrist, when
    /// the arm points to the front. The side of the crown has no effect,
    /// because the screen turns with it.
    static func armOffset(isLeftWrist: Bool) -> Double {
        isLeftWrist ? 90 : -90
    }

    /// The compass bearing from the iPhone to the microphone of the watch.
    /// `center` is the bearing to the middle of the watch, `distance` meters
    /// away. The microphone is `offset` meters from the middle, at the
    /// compass bearing `microphone`. When the watch turns in its place, only
    /// this small part changes.
    static func axisBearing(toCenter center: Double, distance: Double, microphone: Double?, offset: Double) -> Double {
        guard let microphone, distance > 0 else { return center }
        let a = center * .pi / 180
        let m = microphone * .pi / 180
        let east = distance * sin(a) + offset * sin(m)
        let north = distance * cos(a) + offset * cos(m)
        guard (east * east + north * north).squareRoot() > 0.01 else { return center }
        let bearing = atan2(east, north) * 180 / .pi
        return (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Two microphones cannot tell the two sides of their axis apart. Both
    /// compass bearings are returned.
    static func bearings(axisBearing: Double, axisAngle: Double) -> (Double, Double) {
        func wrap(_ value: Double) -> Double {
            (value.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        }
        return (wrap(axisBearing + axisAngle), wrap(axisBearing - axisAngle))
    }
}

/// What the two chirps of one beacon exchange tell together.
///
/// A beacon has a chirp that goes up and a chirp that goes down. While the
/// distance between the devices changes, the Doppler effect moves the
/// arrival times of the two chirps in opposite directions. So the
/// difference of the two chirps is a measure of the speed, and their mean
/// is a distance without that error.
///
/// The speed of each direction comes from times on one clock only: the
/// difference of the clocks of the two devices drops out.
struct ChirpPair {
    /// The times of one chirp in the exchange.
    struct Times {
        /// Seconds from the moment when the iPhone heard its own chirp to
        /// the moment when the watch heard that chirp. Each device reads
        /// its own clock, so the value holds the difference of the clocks.
        var out: Double
        /// Seconds from the moment when the watch heard its own chirp to
        /// the moment when the iPhone heard that chirp. It holds the
        /// difference of the clocks with the opposite sign.
        var back: Double
        /// Seconds from the start of the beacon to the start of this chirp.
        var start: Double
        /// `Beacon.dopplerError` of this chirp.
        var doppler: Double
    }

    /// Meters. The distance at the middle of the exchange.
    var meters: Double
    /// Meters in a second at which the distance grows. The mean of the two
    /// directions.
    var speed: Double
    /// The speed while the chirps of the iPhone went to the watch.
    var outSpeed: Double
    /// The speed while the chirps of the watch went to the iPhone.
    var backSpeed: Double

    /// Meters in a second. The two directions are about 0.4 seconds apart.
    /// Speeds that differ more than this come from an echo in one chirp or
    /// from a hand that changes its speed fast.
    static let steadyLimit = 0.15
    var isSteady: Bool { abs(outSpeed - backSpeed) <= Self.steadyLimit }

    /// - Parameter selfDistance: Meters. Half of the sum of the distances
    ///   from the speaker of each device to its own microphone.
    init?(_ first: Times, _ second: Times, selfDistance: Double, speedOfSound: Double = PairMath.speedOfSound) {
        // The second chirp starts later, so the distance changed by then.
        let factor = first.doppler - second.doppler - (second.start - first.start)
        guard abs(factor) > 0.1 else { return nil }
        outSpeed = speedOfSound * (first.out - second.out) / factor
        backSpeed = speedOfSound * (first.back - second.back) / factor
        speed = (outSpeed + backSpeed) / 2
        let one = speedOfSound * (first.out + first.back) / 2, two = speedOfSound * (second.out + second.back) / 2
        meters = (one + two) / 2 - (first.doppler + second.doppler) / 2 * speed + selfDistance
    }
}
