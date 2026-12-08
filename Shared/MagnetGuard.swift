import Foundation

/// Keeps a compass heading right while a magnet is near the device.
///
/// The compass uses the magnetic field of the earth. A magnet near the
/// device (a charger, the magnets in a phone) adds its own field, and north
/// then turns. The size of the field shows this: the field of the earth has
/// one size at one place, and a magnet changes it.
///
/// The field of the earth is the same at each place in a room. The field of
/// a magnet changes from place to place. So the guard reads north from the
/// field only when the field has the size of the field of the earth and
/// also stays the same for some seconds while the device moves. It then
/// notes where north is in the gyroscope frame. It does not use the north
/// of the motion sensors for this: after a time beside a magnet that north
/// comes back only slowly.
/// At other times the guard holds its note, and the heading then turns only
/// as the gyroscope says. The gyroscope drifts slowly, so the note is good
/// for minutes only. After that time the guard drops it.
struct MagnetGuard {
    /// µT. The field of the earth on the ground is between these values.
    static let lowest = 25.0
    static let highest = 65.0
    /// A field that is further than this part away from the field of the
    /// earth is not the field of the earth alone.
    static let band = 0.15
    /// Seconds that the size of the field must be normal before the device
    /// counts as away from a magnet.
    static let cleanTime = 1.0
    /// Seconds of the field that the guard looks at for a note.
    static let windowTime = 3.0
    /// µT. In that time each value of the field stays this near to the mean.
    static let uniformLimit = 4.0
    /// Radians. In that time the device turns at least this much in all. A
    /// device that lies still can lie in the field of a magnet that has the
    /// right size by chance.
    static let minTurn = 0.25
    /// Seconds in which the note follows the field.
    static let followTime = 5.0
    /// Seconds after which a note is too old.
    static let holdTime = 600.0
    /// µT in a second. How fast the size of the field of the earth is learned.
    static let learnRate = 0.002
    /// The device moved if it turned faster than `moveRate` rad/s in the
    /// last `moveTime` seconds. A device that lies still can lie beside a
    /// magnet for hours, so only a device that moves teaches the size.
    static let moveTime = 5.0
    static let moveRate = 0.2

    /// µT. The size of the field of the earth at this place.
    private(set) var earth: Double
    /// `true` while the field is not the field of the earth alone.
    private(set) var isDisturbed = true
    /// Degrees. The true bearing of a direction minus its bearing in the
    /// gyroscope frame, or `nil` before the first time with a normal field.
    private(set) var offset: Double?
    private var turn = 0.0
    /// The time of the last note.
    private var fixTime: Double?
    /// The newest values: the field in the gyroscope frame and the turn of
    /// the device since the value before.
    private var window: [(time: Double, north: Double, west: Double, up: Double, turned: Double)] = []
    private var cleanSince: Double?
    private var lastTime: Double?
    private var lastMove: Double?

    init(earth: Double = 50) {
        self.earth = min(max(earth, Self.lowest), Self.highest)
    }

    /// `true` while the guard has a note of north.
    var hasFix: Bool { offset != nil }

    /// Seconds since the last note of north, or `nil` without a note.
    var noteAge: Double? {
        guard let fixTime, let lastTime else { return nil }
        return lastTime - fixTime
    }

    /// Degrees to add to a bearing from the compass frame of the motion
    /// sensors. 0 before the first time with a normal field.
    var correction: Double {
        guard let offset else { return 0 }
        return Self.wrap(offset - turn * 180 / .pi)
    }

    /// The true bearing of a direction minus its bearing in the gyroscope
    /// frame, from the values in `window`. `nil` when the window is too
    /// short, the device did not move, or the field changed.
    private func uniformNorth(declination: Double) -> Double? {
        guard let first = window.first, let last = window.last, last.time - first.time >= Self.windowTime * 0.9 else { return nil }
        guard window.reduce(0, { $0 + $1.turned }) >= Self.minTurn else { return nil }
        let count = Double(window.count)
        let mean = (window.reduce(0) { $0 + $1.north } / count, window.reduce(0) { $0 + $1.west } / count, window.reduce(0) { $0 + $1.up } / count)
        for value in window {
            let north = value.north - mean.0, west = value.west - mean.1, up = value.up - mean.2
            if north * north + west * west + up * up > Self.uniformLimit * Self.uniformLimit { return nil }
        }
        // The field points to magnetic north. A field that stands upright
        // has no direction along the ground.
        guard (mean.0 * mean.0 + mean.1 * mean.1).squareRoot() >= 5 else { return nil }
        let bearing = atan2(-mean.1, mean.0) * 180 / .pi
        return Self.wrap(declination - bearing)
    }

    /// An angle in degrees from -180 to 180.
    private static func wrap(_ degrees: Double) -> Double {
        var angle = degrees.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        return angle
    }

    /// Adds one sample of the motion sensors.
    ///
    /// - Parameters:
    ///   - time: Seconds on the clock of the sensor.
    ///   - field: The magnetic field in µT in the gyroscope frame: its parts
    ///     to the north, to the west and up. `nil` without a value.
    ///   - declination: Degrees from true north to magnetic north at this
    ///     place, clockwise.
    ///   - turn: `GyroFrame.turn` in radians.
    ///   - turnRate: Size of the rotation rate in rad/s.
    mutating func add(time: Double, field vector: (north: Double, west: Double, up: Double)?, declination: Double, turn: Double, turnRate: Double) {
        let step = lastTime.map { min(max(time - $0, 0), 0.5) } ?? 0
        lastTime = time
        self.turn = turn
        if turnRate > Self.moveRate { lastMove = time }
        let field = vector.map { ($0.north * $0.north + $0.west * $0.west + $0.up * $0.up).squareRoot() }

        let isNormal = field.map { abs($0 - earth) <= Self.band * earth } ?? false
        if !isNormal {
            cleanSince = nil
            window = []
        } else if cleanSince == nil {
            cleanSince = time
        }
        isDisturbed = !(cleanSince.map { time - $0 >= Self.cleanTime } ?? false)
        if let fixTime, time - fixTime > Self.holdTime {
            offset = nil
            self.fixTime = nil
        }

        if isNormal, let vector {
            window.append((time, vector.north, vector.west, vector.up, turnRate * step))
            window.removeAll { time - $0.time > Self.windowTime }
            if let sample = uniformNorth(declination: declination) {
                if let old = offset {
                    offset = old + Self.wrap(sample - old) * min(step / Self.followTime, 1)
                } else {
                    offset = sample
                }
                fixTime = time
            }
        }

        if let field, field >= Self.lowest, field <= Self.highest, let lastMove, time - lastMove <= Self.moveTime {
            earth += (field > earth ? 1 : -1) * Self.learnRate * step
            earth = min(max(earth, Self.lowest), Self.highest)
        }
    }
}
