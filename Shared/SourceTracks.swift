import Foundation

// The iPhone alone gives two mirror bearings for each sound, one on each
// side of its long axis. One sound of one source is often not enough to
// tell the side. This file follows each source through time.
//
// A track is one source of sound with its two possible compass bearings.
// Each sound of the source adds evidence for one of the two:
//   1. The watch heard the sound too. With the place of the watch, the
//      time at the watch fits one side better than the other.
//   2. The iPhone turned. The true bearing stays at its place on the
//      compass, and the mirror bearing goes to a new place. So the stereo
//      time of the same source after the turn fits one of the two places
//      and not the other. This needs no watch.
// The evidence of one still part of the watch counts only as a few sounds,
// because all its sounds share the error of that one place. Each new place
// of the watch adds evidence with a new error. So a watch that moves tells
// the side of a source that no single place can tell: the moving wrist
// makes the array of microphones larger.
//
// The tracks do not need the place of the watch to stay. After a motion
// that no sensor measured, a source keeps its side, and the next sound of
// that source is on the right side of the radar at once.

/// The sources of sound in the room, with the side of each.
/// Calls can come from any queue.
final class SourceTracks {
    struct Decision {
        /// Compass bearing in degrees, on the side that the track tells.
        var bearing: Double
        /// The other mirror bearing of the same sound.
        var mirror: Double
        /// `false` when the side is only the more likely of the two.
        var isSure: Bool
        var track: Int
        /// The sum of the evidence. Plus is for `bearing`.
        var score: Double
    }

    /// The evidence of one still part of the devices for one track.
    private struct Part {
        var sum = 0.0
        var count = 0
        /// The sounds with clear evidence for the first place, and for the second.
        var forFirst = 0
        var forSecond = 0
    }

    private struct Track {
        var id: Int
        /// Compass bearings of the two mirror places of the source.
        var first: Double
        var second: Double
        /// Compass bearing of the long axis of the iPhone for those two.
        var top: Double
        /// The evidence from the watch for each still part. Plus is for `first`.
        var parts: [String: Part] = [:]
        /// The evidence from turns of the iPhone. Plus is for `first`.
        var turn = 0.0
        /// The times of the first and the newest sound.
        var start: Double
        var last: Double
        var sounds = 1
    }

    /// Degrees. Sounds with bearings this near are from one source.
    static let reach = 15.0
    /// Degrees. A turn of the axis under this is no turn.
    static let sameAxis = 10.0
    /// Degrees. The axis must turn this far to tell the side by itself.
    static let clearTurn = 25.0
    /// The sounds that one still part counts as, at most.
    static var soundsOfPart = 3.0
    /// The evidence that one sound adds after a turn of the iPhone, and
    /// the most that turns can add.
    static let turnStep = 1.0
    static let maxTurn = 6.0
    /// `true`: the evidence from a turn is how well the stereo time of the
    /// tracks at the other axis fits each of the two places (`turnFit`).
    /// `false`: the rule from before 2026-12-08, which looks for a bearing
    /// of a new sound within `reach` of a place of an old track.
    static var usesTurnFit = true
    /// Seconds. The error of the stereo time of one source between two
    /// turns of the iPhone.
    static var turnError = 0.000_080
    /// The chance that no track of another axis is the same source as a
    /// given track. It bounds the evidence of one other axis.
    static var turnFloor = 0.06
    /// A track with fewer sounds is no evidence for a track of another axis.
    static let turnSounds = 3
    /// Seconds. A track is evidence for a track of another axis only when
    /// no more time than this lies between the sounds of the two. A source
    /// that sounds through the turn passes. A source that stopped long
    /// before the turn does not, and so it can not fit a new source by chance.
    static let turnKeep = 120.0
    /// The sum of evidence (a logarithm of odds) that shows one side
    /// strong and the other faint, and the sum that shows one side only.
    static var likelyScore = 2.0
    static var sureScore = 5.0
    /// The evidence of one sound that is clear for one side.
    static let clearOdds = 1.5
    /// A track with this many clear sounds for each of its two places, and
    /// this share for the place with fewer, has a source at each place.
    static let twinSounds = 2
    static let twinShare = 0.2
    /// The evidence of the other tracks against one part that turns the
    /// side of the watch in that part to the other side.
    static var flipScore = 2.5
    /// Seconds. A source that made no sound for this long goes away.
    static let keepTime = 900.0
    static let maxTracks = 32

    /// Guards all values. A function that is not private takes it.
    private let lock = NSRecursiveLock()
    private var tracks: [Track] = []
    private var nextID = 1
    /// The parts where the side of the watch was the wrong one of two.
    private(set) var flipped: Set<String> = []
    /// The parts where the side of the watch was only assumed.
    private var assumed: Set<String> = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return tracks.count
    }
    /// The number of sources with a side.
    var decided: Int {
        lock.lock()
        defer { lock.unlock() }
        return tracks.filter { abs(score($0)) >= Self.likelyScore && !isTwin($0) }.count
    }

    static func gap(_ a: Double, _ b: Double) -> Double {
        let apart = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(apart, 360 - apart)
    }

    /// The angle between two lines, not two directions: 0 to 90 degrees.
    private static func lineGap(_ a: Double, _ b: Double) -> Double {
        let apart = gap(a, b)
        return min(apart, 180 - apart)
    }

    private func sign(_ part: String) -> Double { flipped.contains(part) ? -1 : 1 }

    /// `true` when sounds come from both mirror places of the track: two
    /// sources that the iPhone alone can not tell apart. Such a track has
    /// no side. Each of its sounds needs the place of the watch.
    private func isTwin(_ track: Track) -> Bool {
        var first = 0, second = 0
        for (name, part) in track.parts {
            first += flipped.contains(name) ? part.forSecond : part.forFirst
            second += flipped.contains(name) ? part.forFirst : part.forSecond
        }
        let fewer = min(first, second)
        return fewer >= Self.twinSounds && Double(fewer) >= Self.twinShare * Double(first + second)
    }

    /// The evidence from turns of the iPhone for a source with these two
    /// bearings, measured while the axis was at `top`. Plus is for `first`.
    ///
    /// Each track that was measured at another axis has one stereo time.
    /// If it is the same source, that time fits the true place and does
    /// not fit the mirror place. The comparison is in time, not in
    /// degrees: near an end of the axis a small error of the time is a
    /// large error of the bearing, and the time takes that into account.
    ///
    /// Nothing tells which track of the other axis is the same source. So
    /// each of them is the same source with the same chance, and with the
    /// chance `turnFloor` none of them is. One track that fits is then
    /// strong evidence when it is alone and weak evidence among five. A
    /// track that fits another track of this axis better is that other
    /// source and does not count. The tracks of one other axis are one
    /// piece of evidence with a bound, so a sure side needs two turns
    /// that agree.
    ///
    /// Limit: a source that is silent after the turn can fit the mirror
    /// place of a new source by chance. So one turn gives a likely side,
    /// and the radar keeps the mirror bearing in view.
    private func turnFit(first: Double, second: Double, top: Double, sounds: Int, start: Double, last: Double, id: Int?) -> Double {
        let weight = Double(min(sounds, Self.turnSounds)) / Double(Self.turnSounds)
        // For each other axis: how well its tracks fit each of the two places.
        var axes: [(top: Double, first: Double, second: Double, count: Int)] = []
        for other in tracks where other.id != id && other.sounds >= Self.turnSounds && Self.lineGap(other.top, top) >= Self.clearTurn
            && max(start, other.start) - min(last, other.last) <= Self.turnKeep {
            // The stereo time of the other track, as a cosine of its angle from its axis.
            let measured = cos((other.first - other.top) * .pi / 180)
            func fit(_ bearing: Double) -> Double {
                let late = (measured - cos((bearing - other.top) * .pi / 180)) * StereoBearing.baseline / PairMath.speedOfSound / Self.turnError
                return exp(-0.5 * late * late)
            }
            let mine = max(fit(first), fit(second))
            let hasBetter = tracks.contains {
                $0.id != id && $0.sounds >= Self.turnSounds && Self.lineGap($0.top, top) <= Self.sameAxis
                    && max(fit($0.first), fit($0.second)) > mine
            }
            // A track that is another source still counts in the number
            // of tracks: with many sources at one axis, sources with the
            // same stereo time are in one track, and a fit tells less.
            let one = hasBetter ? 0 : fit(first), two = hasBetter ? 0 : fit(second)
            if let index = axes.firstIndex(where: { Self.lineGap($0.top, other.top) <= Self.sameAxis }) {
                axes[index].first += one
                axes[index].second += two
                axes[index].count += 1
            } else {
                axes.append((other.top, one, two, 1))
            }
        }
        var sum = 0.0
        for axis in axes {
            let share = (1 - Self.turnFloor) / Double(axis.count)
            sum += weight * log((Self.turnFloor + share * axis.first) / (Self.turnFloor + share * axis.second))
        }
        return min(max(sum, -Self.maxTurn), Self.maxTurn)
    }

    private func score(_ track: Track, without skipped: String? = nil) -> Double {
        var sum = Self.usesTurnFit ? turnFit(first: track.first, second: track.second, top: track.top, sounds: track.sounds, start: track.start, last: track.last, id: track.id) : track.turn
        for (name, part) in track.parts where name != skipped && part.count > 0 {
            sum += sign(name) * part.sum / Double(part.count) * min(Double(part.count), Self.soundsOfPart)
        }
        return sum
    }

    /// `true` when the tracks show that the watch is on the other side of
    /// the axis than the answer for this part says. The bearing of a sound
    /// from that answer is then the mirror one.
    func isFlipped(_ part: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flipped.contains(part)
    }

    /// The track of a sound with these two bearings, while the axis of the
    /// iPhone is the same as for the track: both bearings must agree.
    private func find(first: Double, second: Double, top: Double) -> (index: Int, isSwapped: Bool)? {
        var found: Int?
        var isSwapped = false
        var nearest = Double.infinity
        for index in tracks.indices where Self.lineGap(tracks[index].top, top) <= Self.sameAxis {
            let track = tracks[index]
            let straight = max(Self.gap(track.first, first), Self.gap(track.second, second))
            let crossed = max(Self.gap(track.first, second), Self.gap(track.second, first))
            let best = min(straight, crossed)
            guard best <= Self.reach, best < nearest else { continue }
            nearest = best
            found = index
            isSwapped = crossed < straight
        }
        return found.map { ($0, isSwapped) }
    }

    /// The side of a sound from the track of its source. Changes nothing.
    /// It is for a sound that only the iPhone measured.
    ///
    /// After a turn of the iPhone the two bearings of a source are at new
    /// places: the true one stays on the compass and the mirror one goes
    /// away. Then the sound has the side of a track when one of its
    /// bearings is at the place that the track tells, the other bearing is
    /// far from that track, and no other track fits the same way. Such a
    /// sound can also be a new source at that bearing, so its side is
    /// never sure and the radar keeps the mirror bearing in view.
    /// - Parameter time: Seconds on the clock of the calls of `add`.
    func side(first: Double, second: Double, top: Double, time: Double) -> Decision? {
        lock.lock()
        defer { lock.unlock() }
        if let match = find(first: first, second: second, top: top) {
            return decision(for: tracks[match.index], first: match.isSwapped ? second : first, second: match.isSwapped ? first : second)
        }
        if Self.usesTurnFit {
            // The first sound at a new axis. It counts as a track with one sound.
            let total = turnFit(first: first, second: second, top: top, sounds: 1, start: time, last: time, id: nil)
            guard abs(total) >= Self.likelyScore else { return nil }
            return Decision(bearing: total > 0 ? first : second, mirror: total > 0 ? second : first, isSure: false, track: 0, score: abs(total))
        }
        var hits: [Decision] = []
        for track in tracks where Self.lineGap(track.top, top) >= Self.clearTurn {
            let total = score(track)
            guard abs(total) >= Self.likelyScore, !isTwin(track) else { continue }
            let place = total > 0 ? track.first : track.second
            for (mine, other) in [(first, second), (second, first)] {
                let otherNear = min(Self.gap(other, track.first), Self.gap(other, track.second)) <= 2 * Self.reach
                if Self.gap(mine, place) <= Self.reach, !otherNear {
                    hits.append(Decision(bearing: mine, mirror: other, isSure: false, track: track.id, score: abs(total)))
                }
            }
        }
        return hits.count == 1 ? hits[0] : nil
    }

    /// Adds one sound and tells its side, when its source has one.
    /// - Parameters:
    ///   - time: Seconds. All calls must use one clock.
    ///   - first: One of the two mirror compass bearings, in degrees.
    ///   - top: Compass bearing of the long axis of the iPhone.
    ///   - part: A name for the still part of the two devices. Sounds
    ///     with the same name share one place of the watch.
    ///   - logOdds: From the watch: the logarithm of how much better
    ///     `first` fits than `second`. `nil` without a place of the watch.
    ///   - isAssumed: `true` when the side of the watch in that place is
    ///     not a measure.
    func add(time: Double, first: Double, second: Double, top: Double, part: String,
             logOdds: Double?, isAssumed: Bool) -> Decision? {
        lock.lock()
        defer { lock.unlock() }
        tracks.removeAll { time - $0.last > Self.keepTime }
        if isAssumed { assumed.insert(part) } else { assumed.remove(part) }
        let match = find(first: first, second: second, top: top)
        let found = match?.index, isSwapped = match?.isSwapped ?? false
        if let index = found {
            let mine = isSwapped ? second : first, other = isSwapped ? first : second
            tracks[index].first = Self.blend(tracks[index].first, mine)
            tracks[index].second = Self.blend(tracks[index].second, other)
            tracks[index].last = time
            tracks[index].sounds += 1
            if let logOdds {
                let odds = isSwapped ? -logOdds : logOdds
                tracks[index].parts[part, default: Part()].sum += odds
                tracks[index].parts[part, default: Part()].count += 1
                if odds >= Self.clearOdds { tracks[index].parts[part, default: Part()].forFirst += 1 }
                if odds <= -Self.clearOdds { tracks[index].parts[part, default: Part()].forSecond += 1 }
                vote(on: part)
            }
            return decision(for: tracks[index], first: mine, second: other)
        }
        // The axis turned. A sound that has one bearing at one of the two
        // places of exactly one track, and no bearing at the other place,
        // is evidence for that place.
        var hits: [(index: Int, isFirst: Bool, mine: Double, other: Double)] = []
        for index in tracks.indices where !Self.usesTurnFit && Self.lineGap(tracks[index].top, top) >= Self.clearTurn {
            let track = tracks[index]
            for (mine, other) in [(first, second), (second, first)] {
                let atFirst = Self.gap(mine, track.first) <= Self.reach, atSecond = Self.gap(mine, track.second) <= Self.reach
                let otherNear = min(Self.gap(other, track.first), Self.gap(other, track.second)) <= 2 * Self.reach
                if atFirst != atSecond, !otherNear { hits.append((index, atFirst, mine, other)) }
            }
        }
        if hits.count == 1, let hit = hits.first {
            let change = hit.isFirst ? Self.turnStep : -Self.turnStep
            tracks[hit.index].turn = min(max(tracks[hit.index].turn + change, -Self.maxTurn), Self.maxTurn)
            tracks[hit.index].last = time
            tracks[hit.index].sounds += 1
            let track = tracks[hit.index]
            let total = score(track)
            // The sound is at the place that the turn confirms.
            guard abs(total) >= Self.likelyScore, (total > 0) == hit.isFirst, !isTwin(track) else { return nil }
            return Decision(bearing: hit.mine, mirror: hit.other, isSure: abs(total) >= Self.sureScore, track: track.id, score: abs(total))
        }
        // A new source.
        if tracks.count >= Self.maxTracks, let oldest = tracks.indices.min(by: { tracks[$0].last < tracks[$1].last }) {
            tracks.remove(at: oldest)
        }
        var track = Track(id: nextID, first: first, second: second, top: top, start: time, last: time)
        nextID += 1
        if let logOdds {
            track.parts[part] = Part(sum: logOdds, count: 1, forFirst: logOdds >= Self.clearOdds ? 1 : 0, forSecond: logOdds <= -Self.clearOdds ? 1 : 0)
        }
        tracks.append(track)
        return decision(for: track, first: first, second: second)
    }

    /// The side of one track for a sound with these two bearings, where
    /// `first` is the bearing at the first place of the track.
    private func decision(for track: Track, first: Double, second: Double) -> Decision? {
        let total = score(track)
        guard abs(total) >= Self.likelyScore, !isTwin(track) else { return nil }
        return Decision(bearing: total > 0 ? first : second, mirror: total > 0 ? second : first,
                        isSure: abs(total) >= Self.sureScore, track: track.id, score: abs(total))
    }

    /// A part with an assumed side of the watch that is against the other
    /// evidence of its tracks has the watch on the other side.
    private func vote(on part: String) {
        guard assumed.contains(part) else { return }
        var agreement = 0.0
        for track in tracks {
            guard let mine = track.parts[part], mine.count > 0, !isTwin(track) else { continue }
            let others = score(track, without: part)
            guard abs(others) >= Self.likelyScore else { continue }
            let own = sign(part) * mine.sum / Double(mine.count) * min(Double(mine.count), Self.soundsOfPart)
            agreement += (others > 0 ? 1 : -1) * own
        }
        if agreement <= -Self.flipScore {
            if flipped.contains(part) { flipped.remove(part) } else { flipped.insert(part) }
        }
    }

    /// A bearing that goes a small step from the old value to the new one.
    private static func blend(_ old: Double, _ new: Double) -> Double {
        let change = (new - old + 540).truncatingRemainder(dividingBy: 360) - 180
        return (old + 0.2 * change + 360).truncatingRemainder(dividingBy: 360)
    }

    /// One line for the record.
    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        return tracks.map { track in
            String(format: "%d:%.0f|%.0f %+.1f%@ n=%d", track.id, track.first, track.second, score(track), isTwin(track) ? " twin" : "", track.sounds)
        }.joined(separator: ", ")
    }
}
