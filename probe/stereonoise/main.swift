import Foundation

// Tests the match of the two iPhone channels with the background taken
// away. It mixes a loud saved sound, at a lower level, with a quiet saved
// piece, and measures the time between the channels with and without the
// background.
// Use: stereonoise <quiet record folder> <loud record folder> [gate]
// Use: stereonoise <record folder> replay   (the background as in the app, several gates)
// Build: swiftc -O Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/stereonoise/main.swift

struct Piece {
    var left: [Float]
    var right: [Float]
    var level: Double
}

func load(_ folder: String) -> [Piece] {
    guard let table = try? String(contentsOfFile: folder + "/ambient.csv", encoding: .utf8),
          let data = FileManager.default.contents(atPath: folder + "/ambient.bin") else { return [] }
    var result: [Piece] = []
    var position = 0
    var left: [Float] = []
    for line in table.split(whereSeparator: \.isNewline).dropFirst() {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 6, let count = Int(parts[4]), let peak = Float(parts[5]), position + 2 * count <= data.count else { break }
        let samples: [Float] = data.subdata(in: position..<(position + 2 * count)).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) * peak / 32000 }
        }
        position += 2 * count
        if parts[1] == "left" { left = samples }
        if parts[1] == "right", left.count == samples.count, samples.count > 2048 {
            let power = left.reduce(Float(0)) { $0 + $1 * $1 } / Float(left.count)
            result.append(Piece(left: left, right: samples, level: 10 * log10(Double(max(power, 1e-20)))))
        }
    }
    return result
}

let margin = 16
func measure(_ left: [Float], _ right: [Float], _ background: PairMath.CrossSpectrum?) -> (time: Double, contrast: Double)? {
    let part = Array(left[margin..<(left.count - margin)])
    guard let match = PairMath.findWeighted(part, in: right, maxShift: 10, background: background) else { return nil }
    return ((match.position - Double(margin)) / PairMath.sampleRate * 1_000_000, match.contrast)
}
func middle(_ values: [Double]) -> Double { values.isEmpty ? .nan : values.sorted()[values.count / 2] }

let arguments = CommandLine.arguments
guard arguments.count >= 3 else { print("use: stereonoise <quiet record> <loud record> [gate]"); exit(1) }
if arguments[2] == "replay" {
    // The background as in the app, from the saved pieces before each
    // sound, and the time between the channels for several gates.
    guard let table = try? String(contentsOfFile: arguments[1] + "/ambient.csv", encoding: .utf8),
          let data = FileManager.default.contents(atPath: arguments[1] + "/ambient.bin") else { exit(1) }
    // With BLOCK the pieces are cut to that many samples, as the blocks
    // of `StereoStream` are.
    let blockLength = Int(ProcessInfo.processInfo.environment["BLOCK"] ?? "")
    let gates = (ProcessInfo.processInfo.environment["GATES"] ?? "0,2,3,4").split(separator: ",").compactMap { Double($0) }
    let store = StereoBackground()
    var position = 0
    var kinds: [String: (samples: [Float], start: Double)] = [:]
    var number = ""
    print("watch phone back " + gates.map { "gate\($0)" }.joined(separator: " "))
    func finish() {
        guard let watch = kinds["watch"], let left = kinds["left"], let right = kinds["right"] else { return }
        if let quietLeft = kinds["quietLeft"], let quietRight = kinds["quietRight"] {
            let count = min(blockLength ?? quietLeft.samples.count, quietLeft.samples.count)
            store.add(left: Array(quietLeft.samples.prefix(count)), right: Array(quietRight.samples.prefix(count)), time: quietLeft.start)
        }
        // The saved channels have 0.03 s before and after the piece of the app.
        let lead = Int(0.03 * PairMath.sampleRate)
        guard left.samples.count > 2 * lead + 2048, left.samples.count == right.samples.count else { return }
        var l = Array(left.samples[lead..<(left.samples.count - lead)]), r = Array(right.samples[lead..<(right.samples.count - lead)])
        if let blockLength, blockLength < l.count {
            let skip = (l.count - blockLength) / 2
            l = Array(l[skip..<(skip + blockLength)])
            r = Array(r[skip..<(skip + blockLength)])
        }
        let power = l.reduce(Float(0)) { $0 + $1 * $1 } / Float(l.count)
        let background = store.current
        var text = String(format: "%.6f %.1f %@", watch.start, 10 * log10(Double(max(power, 1e-20))), background.map { String(format: "%.1f", $0.level) } ?? "none")
        for gate in gates {
            PairMath.backgroundGate = gate
            let time = gate == 0 ? StereoJudge.timeDifference(left: l, right: r)
                : (background == nil ? nil : StereoJudge.timeDifference(left: l, right: r, background: background?.cross))
            text += " " + (time.map { String(format: "%+.0f", $0 * 1_000_000) } ?? "none")
        }
        print(text)
    }
    for line in table.split(whereSeparator: \.isNewline).dropFirst() {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 6, let count = Int(parts[4]), let peak = Float(parts[5]), let start = Double(parts[2]), position + 2 * count <= data.count else { break }
        let samples: [Float] = data.subdata(in: position..<(position + 2 * count)).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) * peak / 32000 }
        }
        position += 2 * count
        if parts[0] != number {
            finish()
            kinds = [:]
            number = parts[0]
        }
        kinds[parts[1]] = (samples, start)
    }
    finish()
    exit(0)
}
if arguments[2] == "levels" {
    // The time between the channels by the level of the piece.
    let pieces = load(arguments[1])
    for (low, high) in [(-200.0, -52.0), (-52, -48), (-48, -44), (-44, -40), (-40, -35), (-35, -30), (-30, 0)] {
        let group = pieces.filter { $0.level >= low && $0.level < high }
        let found = group.compactMap { measure($0.left, $0.right, nil) }.filter { $0.contrast >= 3 }.map(\.time).sorted()
        guard !group.isEmpty else { continue }
        let quarter = found.isEmpty ? Double.nan : found[found.count / 4], third = found.isEmpty ? Double.nan : found[found.count * 3 / 4]
        print(String(format: "%4.0f to %4.0f dB: %3d pieces, %3d values, quarter %+.0f, middle %+.0f, three quarters %+.0f us", max(low, -99), high, group.count, found.count, quarter, middle(found), third))
    }
    exit(0)
}
if arguments.count >= 4, let gate = Double(arguments[3]) { PairMath.backgroundGate = gate }
let quietLimit = Double(ProcessInfo.processInfo.environment["QUIET"] ?? "") ?? -42
let all = load(arguments[1])
let quiet = all.filter { $0.level < quietLimit }
let loud = load(arguments[2]).filter { $0.level > -30 }
print("quiet pieces \(quiet.count) of \(all.count) (under \(quietLimit) dB, middle \(String(format: "%.1f", middle(quiet.map(\.level)))) dB), loud pieces \(loud.count), gate \(PairMath.backgroundGate)")

// The background from each second quiet piece. The other ones are for the test.
var background: PairMath.CrossSpectrum?
var held: [Piece] = []
for (index, piece) in quiet.enumerated() {
    if index % 2 == 1 { held.append(piece); continue }
    let part = Array(piece.left[margin..<(piece.left.count - margin)])
    guard let cross = PairMath.crossSpectrum(part, in: piece.right) else { continue }
    if background == nil { background = cross } else { background?.add(cross) }
}
guard let background, !held.isEmpty else { print("no quiet pieces"); exit(1) }

// Quiet pieces alone: each value is a false one.
for (name, back) in [("plain", nil), ("with background", Optional(background))] {
    let found = held.compactMap { measure($0.left, $0.right, back) }.filter { $0.contrast >= 3 }
    print(String(format: "quiet alone, %@: %d of %d give a value, middle %+.0f us", name, found.count, held.count, middle(found.map(\.time))))
}

// A loud sound with a known time, made quieter and put on a quiet piece.
// The time of the loud piece alone, measured each way, is the reference
// for that way.
let sources = loud.compactMap { piece -> (Piece, Double, Double?)? in
    guard let value = measure(piece.left, piece.right, nil), value.contrast >= 3 else { return nil }
    let other = measure(piece.left, piece.right, background)
    return (piece, value.time, (other?.contrast ?? 0) >= 3 ? other?.time : nil)
}
let both = sources.filter { $0.2 != nil }
print("loud alone: \(both.count) of \(sources.count) give a value with the background too, \(both.filter { abs($0.1 - $0.2!) > 60 }.count) of them differ by more than 60 us")
print("loud pieces with a clear time: \(sources.count), times from \(String(format: "%+.0f", sources.map(\.1).min() ?? 0)) to \(String(format: "%+.0f", sources.map(\.1).max() ?? 0)) us")
print("above_dB | plain: values right wrong middle_error | with background: values right wrong middle_error   (of \(sources.count), right = within 60 us)")
for above in [20.0, 15, 10, 6, 3, 0, -3, -6] {
    var text = String(format: "%+5.0f", above)
    for back in [nil, Optional(background)] {
        var values = 0, right = 0
        var errors: [Double] = []
        for (index, source) in sources.enumerated() {
            let base = held[index % held.count]
            let count = min(base.left.count, source.0.left.count)
            let gain = Float(pow(10, (base.level + above - source.0.level) / 20))
            let left = (0..<count).map { base.left[$0] + gain * source.0.left[$0] }
            let rightChannel = (0..<count).map { base.right[$0] + gain * source.0.right[$0] }
            guard let value = measure(left, rightChannel, back), value.contrast >= 3 else { continue }
            guard let wanted = back == nil ? source.1 : source.2 else { continue }
            errors.append(abs(value.time - wanted))
            values += 1
            if abs(value.time - wanted) <= 60 { right += 1 }
        }
        text += String(format: " | %3d %3d %3d %4.0f", values, right, values - right, middle(errors))
    }
    print(text)
}
