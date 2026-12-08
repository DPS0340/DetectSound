import Foundation

/// The sound in the two channels of the iPhone when nothing sounds.
///
/// The two channels hold a weak sound that is always there: the noise of
/// the microphones and steady sound of the room. The match of the channels
/// finds it when the sound of interest is quiet, so the time between the
/// channels is then not from that sound. In the saved sound of 2026-12-08
/// a piece with no clear sound gave such a false time in 54 of 57 cases.
///
/// This type keeps the quietest moments of the last minutes as the
/// background. `PairMath.findWeighted` takes it away: a frequency counts
/// only where the sound is clearly above the background.
///
/// Test of 2026-12-08 (`recordings/2026-12-08-quiet-speech`): speech from
/// the Mac in one direction, loud and then quieter in steps. The loud
/// speech gave +334 microseconds, the silence -275. At 12 and 7 decibels
/// above the background the time was right for 31 sounds and wrong for 2.
/// Without the background it was right for 29 and wrong for 13.
///
/// Use it from one queue.
final class StereoBackground {
    /// Seconds that a moment stays.
    static let keepTime = 600.0
    static let maxMoments = 240
    /// Moments before there is a background.
    static let minMoments = 20
    /// The quietest part of the moments makes the background.
    static let share = 0.1
    static let minPart = 4
    static let maxPart = 16
    /// Decibels. A sound must be this much above the background at the
    /// iPhone. In the test of 2026-12-08, speech at 4 dB above gave 8
    /// right times and 2 wrong ones, so a lower limit lets more sounds in
    /// with a larger wrong part.
    static let minAbove = 6.0

    private struct Moment {
        var time: Double
        var power: Double
        var cross: PairMath.CrossSpectrum
    }
    private var moments: [Moment] = []
    private var cached: (cross: PairMath.CrossSpectrum, level: Double)?
    private var isCurrent = false

    /// Adds a piece of the two channels from a time without a known sound.
    func add(left: [Float], right: [Float], time: Double) {
        guard let cross = StereoJudge.crossSpectrum(left: left, right: right), !left.isEmpty else { return }
        let power = Double(left.reduce(Float(0)) { $0 + $1 * $1 }) / Double(left.count)
        moments.append(Moment(time: time, power: power, cross: cross))
        moments.removeAll { time - $0.time > Self.keepTime || $0.time > time + 1 }
        if moments.count > Self.maxMoments { moments.removeFirst(moments.count - Self.maxMoments) }
        isCurrent = false
    }

    var count: Int { moments.count }

    /// The background and its level in decibels below full scale, or `nil`
    /// before there are enough moments.
    var current: (cross: PairMath.CrossSpectrum, level: Double)? {
        if isCurrent { return cached }
        isCurrent = true
        cached = nil
        guard moments.count >= Self.minMoments else { return nil }
        let part = min(Self.maxPart, max(Self.minPart, Int(Double(moments.count) * Self.share)))
        let quietest = moments.sorted { $0.power < $1.power }.prefix(part)
        guard var cross = quietest.first?.cross else { return nil }
        for moment in quietest.dropFirst() { cross.add(moment.cross) }
        let power = quietest.reduce(0) { $0 + $1.power } / Double(quietest.count)
        cached = (cross, 10 * log10(max(power, 1e-20)))
        return cached
    }
}
