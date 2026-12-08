import Foundation

// Feeds a record of the app through `WatchPlace`, the same way the app does,
// and prints each finished calculation. The moves come from the lines
// "tracker: the watch moved ..." of the record. The record has no numbers
// for them, so each move gets the number after the last count in a sound line.
// Use: place <log of the iPhone>

guard CommandLine.arguments.count >= 2, let text = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8) else {
    print("no record")
    exit(1)
}
let place = WatchPlace()
// The watch is on the left wrist in the stored records.
place.assumedLeft = true
// "BELIEF=0.5 place <log>" makes a place sure with less belief, to see the
// choice of bearings on a record that did not reach a sure place.
if let text = ProcessInfo.processInfo.environment["BELIEF"], let value = Double(text) { place.neededBelief = value }
// "MEASURED=1 place <log>" uses the moves that the watch measured, as the
// app did before 2026-12-08.
if ProcessInfo.processInfo.environment["MEASURED"] != nil { WatchPlace.usesWatchMeasure = true }
// "USUAL=1 place <log>" lets the calculation know the places where the
// watch was sure before. "USUAL=0.20:49,0.33:119" also gives it places from
// before the record: meters from the iPhone and degrees from its top end.
if let text = ProcessInfo.processInfo.environment["USUAL"] {
    WatchPlace.usesUsualPlaces = true
    for item in text.split(separator: ",") {
        let pair = item.split(separator: ":").compactMap { Double($0) }
        if pair.count == 2 { place.addUsual(reach: pair[0], fromTop: pair[1]) }
    }
}
// "MEANS=0.15 place <log>" moves each cosine to the mean of the cosines near it.
if let text = ProcessInfo.processInfo.environment["MEANS"], let value = Double(text) { WatchPlace.cosineWindow = value }
let sources = SourceTracks()
var fromTracks = 0
var quiet = 0
var picked = 0, likely = 0, both = 0, changed: [String] = []
var alone = 0
let lock = NSLock()
var first: Double?
var now = 0.0
place.onChange = { state in
    lock.lock()
    defer { lock.unlock() }
    if state.sounds == 0 { print(String(format: "%5.0f s: new start %d", now, state.restarts)) }
    guard state.cost > 0 else { return }
    print(String(format: "%5.0f s: sounds %d, weak %d, moves %d, groups %d, belief %.2f, spread %.2f, of groups %.2f, place %@ m at %@ degrees from the top end (%@), UWB %@, drift %@ ppm, %@, %.2f s",
                 now, state.sounds, state.weak, state.moves, state.groups, state.belief, state.spread, state.groupSpread,
                 state.reach.map { String(format: "%.2f", $0) } ?? "none", state.fromTop.map { String(format: "%.0f", $0) } ?? "none",
                 state.isLeft.map { $0 ? "left" : "right" } ?? "side not known",
                 state.knownReach.map { String(format: "%.2f", $0) } ?? "none", state.drift.map { String(format: "%.1f", $0) } ?? "none",
                 (state.isSure ? "SURE" : state.isLikely ? "likely" : "not sure") + (state.usesOldClock ? ", with the old clock" : ""), state.cost))
}
var counts = ["iPhone": 0, "watch": 0]
for line in text.split(whereSeparator: \.isNewline) {
    if let range = line.range(of: "tracker: the ") {
        let words = line[range.upperBound...].split(separator: " ").map(String.init)
        // "watch moved 0.49 m toward 89 in ..." or "watch moved for 4.8 s without a rest"
        guard words.count >= 6, words[1] == "moved", let count = counts[words[0]] else { continue }
        let isWatch = words[0] == "watch"
        counts[words[0]] = count + 1
        var move = DeviceMove(north: 0, east: 0, directionError: 15, number: count + 1)
        if words[2] == "for" {
            move.lostSeconds = Double(words[3])
            print(String(format: "%5.0f s: the %@ moved without a measure", now, words[0]))
        } else if let meters = Double(words[2]), let toward = Double(words[5]) {
            move.north = meters * cos(toward * .pi / 180)
            move.east = meters * sin(toward * .pi / 180)
            move.isOwnFrame = line.contains("in its own frame")
            print(String(format: "%5.0f s: the %@ moved %.2f m toward %.0f", now, words[0], meters, toward))
        }
        place.addMove(move, isWatch: isWatch)
        continue
    }
    guard let range = line.range(of: "ambient: watch=") else { continue }
    var values: [String: String] = [:]
    for part in line[range.lowerBound...].dropFirst(9).split(separator: " ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
    }
    guard let time = values["watch"].flatMap(Double.init), let tau = values["tau"].flatMap(Double.init),
          let stereo = values["stereo"].flatMap(Double.init), let top = values["top"].flatMap(Double.init), top >= 0,
          let score = values["score"].flatMap(Double.init) else { continue }
    if first == nil { first = time }
    // A record from before 2026-12-08 has no level of the iPhone. A later
    // one has the level of the background too.
    let limit = values["back"].flatMap(Double.init).map { $0 + StereoBackground.minAbove } ?? -35
    if let level = values["phone"].flatMap(Double.init), level < limit {
        place.addQuiet()
        quiet += 1
        continue
    }
    lock.lock()
    now = time - first!
    lock.unlock()
    // A move that ended before the record started has no line in it.
    counts["iPhone"] = max(counts["iPhone"]!, values["phoneMoves"].flatMap(Int.init) ?? 0)
    counts["watch"] = max(counts["watch"]!, values["watchMoves"].flatMap(Int.init) ?? 0)
    place.add(time: time, tau: tau, stereo: stereo / 1_000_000, top: top, score: score, uwb: values["uwb"].flatMap(Double.init),
              phoneMoves: counts["iPhone"]!, watchMoves: counts["watch"]!,
              isMoving: values["phoneMoving"] == "1" || values["watchMoving"] == "1")
    // The choice of one of the two mirror bearings, as the app makes it.
    if score >= WatchPlace.minScore, (values["level"].flatMap(Double.init) ?? 99) >= 35,
       values["phoneMoving"] != "1", values["watchMoving"] != "1",
       let two = StereoBearing.bearings(time: stereo / 1_000_000, leftBearing: top) {
        let part = place.part(phoneMoves: counts["iPhone"]!, watchMoves: counts["watch"]!)
        let odds = place.odds(time: time, tau: tau, stereo: stereo / 1_000_000, top: top,
                              phoneMoves: counts["iPhone"]!, watchMoves: counts["watch"]!)
        let track = sources.add(time: time, first: two.0, second: two.1, top: top, part: part, logOdds: odds?.logOdds, isAssumed: odds?.isAssumed ?? true)
        let single = place.bearing(time: time, tau: tau, stereo: stereo / 1_000_000, top: top,
                                   phoneMoves: counts["iPhone"]!, watchMoves: counts["watch"]!, isFlipped: sources.isFlipped(part))
        var one: (bearing: Double, isSure: Bool, origin: String)?
        if let track, track.isSure || single?.isSure != true {
            one = (track.bearing, track.isSure, "t")
            fromTracks += 1
        } else if let single {
            one = (single.bearing, single.isSure, "")
        }
        if let one {
            if one.isSure { picked += 1 } else { likely += 1 }
            let fromTop = (one.bearing - top + 900).truncatingRemainder(dividingBy: 360) - 180
            // "DECISIONS=1 place <log>" prints each choice with the time of the watch.
            if ProcessInfo.processInfo.environment["DECISIONS"] != nil {
                print(String(format: "decision %.3f %+.0f %@ %@", time, fromTop, one.isSure ? "sure" : "likely", one.origin == "t" ? "track" : "place"))
            }
            if changed.count < 400 { changed.append(String(format: "%.0f:%+.0f%@%@", now, fromTop, one.isSure ? "" : "?", one.origin)) }
        } else {
            both += 1
            if ProcessInfo.processInfo.environment["DECISIONS"] != nil { print(String(format: "decision %.3f 0 both none", time)) }
        }
    }
    else if ProcessInfo.processInfo.environment["ALONE"] != nil, values["phoneMoving"] != "1",
            let two = StereoBearing.bearings(time: stereo / 1_000_000, leftBearing: top) {
        // "ALONE=1 place <log>": a sound that the watch heard badly, or
        // while the watch moved, gets its two bearings from the iPhone
        // alone and its side from the track of its source.
        let track = sources.add(time: time, first: two.0, second: two.1, top: top, part: "iPhone alone", logOdds: nil, isAssumed: false)
        alone += 1
        if ProcessInfo.processInfo.environment["DECISIONS"] != nil {
            if let track {
                let fromTop = (track.bearing - top + 900).truncatingRemainder(dividingBy: 360) - 180
                print(String(format: "decision %.3f %+.0f %@ alone", time, fromTop, track.isSure ? "sure" : "likely"))
            } else {
                print(String(format: "decision %.3f 0 both alone-none", time))
            }
        }
    }
    // The calculation runs on its own queue. The app gets two sounds each second.
    Thread.sleep(forTimeInterval: 0.05)
}
Thread.sleep(forTimeInterval: 1)
print("sounds left out as too quiet at the iPhone: \(quiet)")
if alone > 0 { print("sounds with bearings from the iPhone alone (the watch heard them badly or moved): \(alone)") }
print("sounds with one bearing: \(picked), with one likely bearing and a faint mirror: \(likely), with two mirror bearings: \(both)")
print("of these from the track of the source: \(fromTracks). sources: \(sources.count), with a side: \(sources.decided), watch side turned in \(sources.flipped.count) parts")
print("tracks (id:first|second bearing, evidence for the first, sounds): " + sources.summary)
print("one bearing, as second:degrees from the top end (minus is left, ? is only likely, t is from a track): " + changed.suffix(40).joined(separator: " "))
