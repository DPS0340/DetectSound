import Foundation

// Runs the estimator of probe/selfcal on a record of the app.
// Use: replay <log of the iPhone> [first second] [last second] [UWB meters]
// The record holds lines "[pair] ambient: watch=... tau=... stereo=... top=...".

let arguments = CommandLine.arguments
guard arguments.count >= 2, let text = try? String(contentsOfFile: arguments[1], encoding: .utf8) else {
    print("no record")
    exit(1)
}
let first = arguments.count > 2 ? Double(arguments[2]) ?? 0 : 0
let last = arguments.count > 3 ? Double(arguments[3]) ?? 1e9 : 1e9
// The same values as `StereoBearing` in the app. "BASELINE=0.126 replay ..."
// gives the runs from before 2026-12-09.
let baseline = Double(ProcessInfo.processInfo.environment["BASELINE"] ?? "") ?? 0.1492, channelOffset = -0.000_003
/// The lowest score of the match between the devices that counts.
let minScore = 0.2

struct Row {
    var event: SoundEvent
    var seconds: Double
    var top: Double
    var uwb: Double?
    /// The counts of the moves of the two devices. One text for each still part.
    var part: String
    var isMoving: Bool
}

var rows: [Row] = []
var start: Double?
for line in text.split(whereSeparator: \.isNewline) {
    guard let range = line.range(of: "ambient: watch=") else { continue }
    var values: [String: String] = [:]
    for part in line[range.lowerBound...].dropFirst(9).split(separator: " ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
    }
    guard let time = values["watch"].flatMap(Double.init), let tau = values["tau"].flatMap(Double.init),
          let stereoText = values["stereo"], let stereo = Double(stereoText), let top = values["top"].flatMap(Double.init), top >= 0 else { continue }
    // A weak match gives a stereo time that is noise. Such sounds made
    // the estimator sure of a wrong place in one record.
    if let score = values["score"].flatMap(Double.init), score < minScore { continue }
    if start == nil { start = time }
    let seconds = time - start!
    guard seconds >= first, seconds <= last else { continue }
    let stereoTime = stereo / 1_000_000
    let cosine = min(max((stereoTime - channelOffset) * SelfCalibration.speedOfSound / baseline, -1), 1)
    // A compass bearing goes clockwise from north. The estimator uses
    // angles that go the other way from east.
    let axis = (90 - top) * .pi / 180
    // The record has the time at the left channel. The middle of the
    // iPhone hears the sound half the stereo time later.
    let event = SoundEvent(time: time, cosine: cosine, axis: axis, tau: tau - stereoTime / 2, section: 0)
    rows.append(Row(event: event, seconds: seconds, top: top, uwb: values["uwb"].flatMap(Double.init),
                    part: "\(values["phoneMoves"] ?? "") \(values["watchMoves"] ?? "")",
                    isMoving: values["phoneMoving"] == "1" || values["watchMoving"] == "1"))
}

func bearing(_ x: Double, _ y: Double) -> Double { (90 - atan2(y, x) * 180 / .pi + 720).truncatingRemainder(dividingBy: 360) }

func solve(_ part: [Row], name: String) {
    guard let firstRow = part.first, let lastRow = part.last else { return }
    let ranges = part.compactMap(\.uwb).sorted()
    // The distance from a ruler, when the record has no UWB distance.
    let ruler = ProcessInfo.processInfo.environment["REACH"].flatMap(Double.init)
    let uwb = ruler ?? (ranges.isEmpty ? nil : ranges[ranges.count / 2])
    print(String(format: "%@: %d sounds, second %.0f to %.0f, top end at %.0f, UWB %@", name, part.count, firstRow.seconds, lastRow.seconds,
                 firstRow.top, uwb.map { String(format: "%.2f m", $0) } ?? "none"))
    for known in [nil, uwb] where known != nil || uwb == nil || true {
        var estimator = SelfCalibration()
        estimator.knownReach = known
        if known == nil, uwb != nil { /* first without the distance */ }
        guard let solution = estimator.solve(events: part.map(\.event), moves: []) else {
            print("  no answer (too few sounds)")
            return
        }
        let other = estimator.mirror(solution, axis: firstRow.event.axis)
        func side(_ x: Double, _ y: Double) -> String {
            let fromTop = (bearing(x, y) - firstRow.top + 540).truncatingRemainder(dividingBy: 360) - 180
            return String(format: "%.0f degrees %@ of the top end", abs(fromTop), fromTop < 0 ? "left" : "right")
        }
        let isSure = solution.massOfPair >= 0.9 && solution.groups >= 4
        print(String(format: "  %@: %.2f m, %@ or %@. belief %.2f, groups of angles %d, drift %.1f ppm: %@",
                     known == nil ? "sounds alone" : "with the UWB distance",
                     (solution.x * solution.x + solution.y * solution.y).squareRoot(), side(solution.x, solution.y), side(other.x, other.y),
                     solution.massOfPair, solution.groups, solution.drift * 1e6, isSure ? "SURE" : "not sure"))
        if ProcessInfo.processInfo.environment["SPLIT"] != nil {
            splitReport(part, estimator: estimator, isSure: isSure, top: firstRow.top, axis: firstRow.event.axis)
        }
        if uwb == nil { break }
    }
}

/// "SPLIT=1 replay <log>": the split rule, a test of 2026-12-09. The
/// sounds of the part go to two groups, each group gives its own place
/// with the same estimator, and the answer of all sounds stays sure only
/// when the two places are near each other. A place and its mirror image
/// count as one place. The app does not have this rule.
func splitReport(_ part: [Row], estimator: SelfCalibration, isSure: Bool, top: Double, axis: Double) {
    let events = part.map(\.event)
    let half = events.count / 2
    var even: [SoundEvent] = [], odd: [SoundEvent] = []
    for (index, event) in events.enumerated() {
        if index % 2 == 0 { even.append(event) } else { odd.append(event) }
    }
    func text(_ solution: SelfCalibration.Solution?, _ count: Int) -> String {
        guard let solution else { return "\(count) sounds, no answer" }
        let fromTop = (bearing(solution.x, solution.y) - top + 540).truncatingRemainder(dividingBy: 360) - 180
        return String(format: "%d sounds, %.2f m at %.0f degrees from the top end, belief %.2f, groups %d", count,
                      (solution.x * solution.x + solution.y * solution.y).squareRoot(), abs(fromTop), solution.massOfPair, solution.groups)
    }
    for (name, first, second) in [("time halves", Array(events[..<half]), Array(events[half...])), ("alternate sounds", even, odd)] {
        let a = estimator.solve(events: first, moves: []), b = estimator.solve(events: second, moves: [])
        var gap = Double.nan, groups = 0
        if let a, let b {
            let image = estimator.mirror(b, axis: axis)
            func far(_ other: SelfCalibration.Solution) -> Double { ((a.x - other.x) * (a.x - other.x) + (a.y - other.y) * (a.y - other.y)).squareRoot() }
            gap = min(far(b), far(image))
            groups = min(a.groups, b.groups)
        }
        print("    split, \(name): first group \(text(a, first.count)); second group \(text(b, second.count))")
        var verdicts: [String] = []
        for needsGroups in [true, false] {
            for limit in [0.08, 0.12] {
                let passes = gap.isFinite && gap <= limit + 1e-9 && (!needsGroups || groups >= 4)
                verdicts.append(String(format: "%.0f cm, %@: %@", limit * 100, needsGroups ? "groups" : "answer", isSure && passes ? "SURE" : "not sure"))
            }
        }
        print(String(format: "      the two places are %@ apart. present rule: %@. with the split rule: ", gap.isFinite ? String(format: "%.1f cm", gap * 100) : "(no answer)", isSure ? "SURE" : "not sure") + verdicts.joined(separator: "; "))
    }
}

// A place holds only while no device moves. Each still part gets its own answer.
var parts: [[Row]] = []
for row in rows where !row.isMoving {
    if let lastPart = parts.last, lastPart.last?.part == row.part { parts[parts.count - 1].append(row) } else { parts.append([row]) }
}
print("\(rows.count) sounds, \(rows.filter(\.isMoving).count) during a move, \(parts.count) still parts")
for (index, part) in parts.enumerated() where part.count >= 8 {
    solve(part, name: "part \(index + 1)")
}
