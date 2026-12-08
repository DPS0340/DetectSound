import Foundation

/// Tells if the source of a sound is near one of the two devices.
///
/// Sound gets weaker with distance. A far source has the same distance to
/// both devices, so its level at the watch minus its level at the iPhone is
/// always the same value: the difference of the two microphones. A source
/// near one device is louder at that device. At 6 decibels more the source
/// is at most half as far from that device as from the other one. The two
/// distances can not differ by more than the distance between the devices,
/// so the source is then nearer to that device than the devices are to
/// each other.
///
/// Not tested on real sound: no record until 2026-12-08 holds the level of
/// the sound piece of the watch. The body of the wearer also changes the
/// level at the watch, by an amount that is not measured yet.
struct NearJudge {
    enum Side: String {
        case watch, phone
    }

    /// Sounds that give the usual difference of the two microphones.
    static let history = 240
    static let minHistory = 30
    /// Decibels above or below the usual difference.
    static let nearDecibels = 6.0
    /// A source is near when this number of its newest sounds say so, and
    /// the newest one is one of them. One sound alone moves with the
    /// echoes of the room. `keepTime` is in seconds.
    static let minRecent = 2
    static let maxRecent = 3
    static let keepTime = 3.5

    private var raws: [Double] = []
    private var recent: [(time: Double, excess: Double)] = []

    /// Adds one sound.
    /// - Parameters:
    ///   - raw: Decibels. The level of the sound piece at the watch minus
    ///     the level of the same piece at the iPhone.
    ///   - time: Seconds on any clock.
    /// - Returns: Decibels above the usual difference, and the device that
    ///   the source is near. `nil` before there are enough sounds.
    mutating func add(raw: Double, time: Double) -> (excess: Double, near: Side?)? {
        let usual = raws.count >= Self.minHistory ? raws.sorted()[raws.count / 2] : nil
        raws.append(raw)
        if raws.count > Self.history { raws.removeFirst() }
        guard let usual else { return nil }
        let excess = raw - usual
        recent.removeAll { time - $0.time > Self.keepTime || $0.time > time }
        recent.append((time, excess))
        if recent.count > Self.maxRecent { recent.removeFirst() }
        // This sound and one more of the newest ones must say the same.
        for (side, sign) in [(Side.watch, 1.0), (Side.phone, -1.0)] where sign * excess >= Self.nearDecibels {
            if recent.filter({ sign * $0.excess >= Self.nearDecibels }).count >= Self.minRecent { return (excess, side) }
        }
        return (excess, nil)
    }
}
