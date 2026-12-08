import Foundation

// The iPhone alone, with no watch: does a turn of the iPhone tell the side
// of a source? This tool feeds the stereo times of a record into
// `SourceTracks` with no evidence from the watch, as the path of the
// iPhone alone does, and prints what the tracks tell for each sound.
// Use: turn <log of the iPhone> [compass bearing of the one source]
//      turn sim   (a made room, see sim.swift)
// Build: swiftc -O Shared/SourceTracks.swift Shared/StereoBearing.swift Shared/PairMath.swift
//        Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/turn/main.swift probe/turn/sim.swift -o turn

// "OLD=1 turn <log>" uses the rule for turns from before 2026-12-08.
if ProcessInfo.processInfo.environment["OLD"] != nil { SourceTracks.usesTurnFit = false }
// "ERROR=150 turn sim" sets `turnError` in microseconds.
if let value = Double(ProcessInfo.processInfo.environment["ERROR"] ?? "") { SourceTracks.turnError = value / 1_000_000 }
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "sim" {
    runTurnSimulation()
    exit(0)
}
guard CommandLine.arguments.count >= 2, let text = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .isoLatin1) else {
    print("no record")
    exit(1)
}
let truth = CommandLine.arguments.count >= 3 ? Double(CommandLine.arguments[2]) : nil
let sources = SourceTracks()
struct Count { var sounds = 0, none = 0, right = 0, wrong = 0, sure = 0, sureWrong = 0, firstOne: Int? }
var parts: [(top: Double, start: Double, count: Count, bearings: [Double])] = []
var first: Double?
for line in text.split(whereSeparator: \.isNewline) {
    guard let range = line.range(of: "ambient: watch=") else { continue }
    var values: [String: String] = [:]
    for part in line[range.lowerBound...].dropFirst(9).split(separator: " ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
    }
    guard let time = values["watch"].flatMap(Double.init), let stereo = values["stereo"].flatMap(Double.init),
          let top = values["top"].flatMap(Double.init), top >= 0, values["phoneMoving"] != "1",
          let two = StereoBearing.bearings(time: stereo / 1_000_000, leftBearing: top) else { continue }
    // A record from 2026-12-08 or later has the level at the iPhone and of the background.
    if let level = values["phone"].flatMap(Double.init), let back = values["back"].flatMap(Double.init), level < back + StereoBackground.minAbove { continue }
    // An older record has only the level at the watch. Silence gives a
    // false stereo time there, as it did in the app of that day.
    if values["phone"] == nil, (values["level"].flatMap(Double.init) ?? 99) < 35 { continue }
    if first == nil { first = time }
    // A new part starts when the top end turned by more than 10 degrees.
    if parts.isEmpty || SourceTracks.gap(parts[parts.count - 1].top, top) > 10 {
        parts.append((top, time - first!, Count(), []))
    }
    let decision = sources.add(time: time, first: two.0, second: two.1, top: top, part: "alone", logOdds: nil, isAssumed: true)
    let index = parts.count - 1
    parts[index].count.sounds += 1
    guard let decision else {
        parts[index].count.none += 1
        continue
    }
    if parts[index].count.firstOne == nil { parts[index].count.firstOne = parts[index].count.sounds }
    parts[index].bearings.append(decision.bearing)
    if decision.isSure { parts[index].count.sure += 1 }
    if let truth {
        if SourceTracks.gap(decision.bearing, truth) <= 30 { parts[index].count.right += 1 } else {
            parts[index].count.wrong += 1
            if decision.isSure { parts[index].count.sureWrong += 1 }
        }
    }
}
for part in parts {
    let middle = part.bearings.sorted()
    print(String(format: "%4.0f s, top end at %3.0f: %2d sounds, two bearings %2d, one bearing %2d (sure %d)%@%@%@",
                 part.start, part.top, part.count.sounds, part.count.none, part.count.sounds - part.count.none, part.count.sure,
                 part.count.firstOne.map { ", first at sound \($0)" } ?? "",
                 middle.isEmpty ? "" : String(format: ", middle bearing %.0f", middle[middle.count / 2]),
                 truth == nil ? "" : String(format: ", right %d, wrong %d (sure and wrong %d)", part.count.right, part.count.wrong, part.count.sureWrong)))
}
print("tracks (id:first|second bearing, evidence for the first, sounds): " + sources.summary)
