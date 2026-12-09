import Foundation

// Looks at the raw two channel sound of a hard table run in bands, block by
// block. For each direction and each band it gives the time between the
// channels (cross spectrum of each 0.5 s block, each frequency at the same
// weight) as the middle value over the blocks, with the spread over the
// blocks, and the same for the sum of the blocks. It then fits the three
// models of hard_table_models.py to the middle values of each band.
//
// A band with a high middle frequency has ripples in its match: the match
// repeats, lower, each 1 / (middle frequency). The search range here is
// wide (plus and minus 1000 us), so a block that takes a wrong ripple shows
// as a jump. The tool counts the jumps.
//
// Use: hard_table_bands2 <stereo-test.bin> <log> <marks> [<marks> ...]
// PICKS="453,328,..." (one value per direction of the first marks file)
// adds the number of blocks within 60 us of these values: for the search
// over the whole range, for the inner range, and for the plain match.
// BANDS="300-4000,1000-4000" gives other bands than the standard ones.
// Build: swiftc -O probe/testsound/hard_table_bands2.swift -o <binary>

let rate = 16000.0, blockLength = 8000, size = 8192, steps = 8
let reach = 1000.0   // us
// The largest time that the two microphones can give is about 435 us. A
// value outside this inner range is a wrong peak for sure.
let innerReach = 520.0
// BANDS="300-4000,1000-4000" gives other bands.
let bands: [(Double, Double)] = {
    let standard: [(Double, Double)] = [(300, 1000), (1000, 2000), (2000, 4000), (4000, 6000), (2000, 6000), (300, 7000)]
    guard let text = ProcessInfo.processInfo.environment["BANDS"] else { return standard }
    let own = text.split(separator: ",").compactMap { part -> (Double, Double)? in
        let ends = part.split(separator: "-").compactMap { Double($0) }
        return ends.count == 2 ? (ends[0], ends[1]) : nil
    }
    return own.isEmpty ? standard : own
}()
let modelSize = 0.126 / 343.0 * 1e6

struct Complex { var re = 0.0, im = 0.0 }

func transform(_ input: [Double]) -> [Complex] {
    var x = input.map { Complex(re: $0, im: 0) }
    let n = x.count
    var j = 0
    for i in 1..<n {
        var bit = n >> 1
        while j & bit != 0 { j ^= bit; bit >>= 1 }
        j ^= bit
        if i < j { x.swapAt(i, j) }
    }
    var length = 2
    while length <= n {
        let angle = -2 * Double.pi / Double(length)
        let wr = cos(angle), wi = sin(angle)
        var start = 0
        while start < n {
            var cr = 1.0, ci = 0.0
            for k in 0..<(length / 2) {
                let a = x[start + k], b = x[start + k + length / 2]
                let tr = b.re * cr - b.im * ci, ti = b.re * ci + b.im * cr
                x[start + k] = Complex(re: a.re + tr, im: a.im + ti)
                x[start + k + length / 2] = Complex(re: a.re - tr, im: a.im - ti)
                let next = cr * wr - ci * wi
                ci = cr * wi + ci * wr
                cr = next
            }
            start += length
        }
        length <<= 1
    }
    return x
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else { print("use: hard_table_bands2 <bin> <log> <marks> [<marks> ...]"); exit(1) }
guard let handle = FileHandle(forReadingAtPath: arguments[1]),
      let logData = FileManager.default.contents(atPath: arguments[2]) else { print("no file"); exit(1) }
// The log can hold bytes that are not UTF-8. This reading does not fail on them.
let logText = String(decoding: logData, as: UTF8.self)
let fileSize = (try? FileManager.default.attributesOfItem(atPath: arguments[1])[.size] as? Int) ?? 0

// The Mac time of each block and the stereo lines of the app.
var blockTime: [Int: Double] = [:]
var appLines: [(time: Double, value: Double, heading: Double)] = []
for piece in logText.split(whereSeparator: \.isNewline) {
    let line = String(piece)
    guard let range = line.range(of: "[stereo] left first by") else { continue }
    let time = Double(line.prefix(while: { $0 != " " })) ?? 0
    let rest = line[range.upperBound...]
    let value = Double(rest.split(separator: " ").first ?? "") ?? .nan
    var heading = Double.nan
    if let h = rest.range(of: "heading ") { heading = Double(rest[h.upperBound...].prefix(while: { $0 != "," && $0 != " " })) ?? .nan }
    if let b = rest.range(of: "block ") , let number = Int(rest[b.upperBound...].prefix(while: { $0.isNumber })) { blockTime[number] = time }
    if !value.isNaN, !heading.isNaN { appLines.append((time, value, heading)) }
}

let window = (0..<blockLength).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(blockLength)) }
func crossSpectrum(_ number: Int) -> [Complex]? {
    guard (number + 1) * 4 * blockLength <= fileSize else { return nil }
    handle.seek(toFileOffset: UInt64(number * 4 * blockLength))
    let data = handle.readData(ofLength: 4 * blockLength)
    var left = [Double](repeating: 0, count: size), right = [Double](repeating: 0, count: size)
    data.withUnsafeBytes { raw in
        let values = raw.bindMemory(to: Int16.self)
        for i in 0..<blockLength {
            left[i] = Double(Int16(littleEndian: values[2 * i])) / 32767 * window[i]
            right[i] = Double(Int16(littleEndian: values[2 * i + 1])) / 32767 * window[i]
        }
    }
    let l = transform(left), r = transform(right)
    // The peak is at the time by which the right channel is late.
    return (0..<(size / 2)).map { k in Complex(re: r[k].re * l[k].re + r[k].im * l[k].im, im: r[k].im * l[k].re - r[k].re * l[k].im) }
}

let lagCount = Int(reach * 1e-6 * rate * Double(steps))
let cosines = (0..<(steps * size)).map { cos(2 * Double.pi * Double($0) / Double(steps * size)) }
let sines = (0..<(steps * size)).map { sin(2 * Double.pi * Double($0) / Double(steps * size)) }
/// The match of a band at each lag of the search range.
func match(_ cross: [Complex], _ band: (Double, Double), whiten: Bool) -> [Double] {
    let low = Int(band.0 * Double(size) / rate), high = Int(band.1 * Double(size) / rate)
    var bins: [(Int, Double, Double)] = []
    for k in low..<high {
        var c = cross[k]
        if whiten {
            let length = (c.re * c.re + c.im * c.im).squareRoot()
            guard length > 0 else { continue }
            c = Complex(re: c.re / length, im: c.im / length)
        }
        bins.append((k, c.re, c.im))
    }
    // The angle of bin k at a lag is a whole number of steps of the table.
    let mask = steps * size - 1
    return (-lagCount...lagCount).map { lag in
        var sum = 0.0
        for (k, re, im) in bins {
            let index = (lag * k) & mask
            sum += re * cosines[index] - im * sines[index]
        }
        return sum
    }
}
func microseconds(_ index: Int, _ curve: [Double]) -> Double {
    var shift = 0.0
    if index > 0, index < curve.count - 1 {
        let a = curve[index - 1], b = curve[index], c = curve[index + 1]
        // Only a real top is refined. The highest place at the edge of a range is not one.
        if b >= a, b >= c, a - 2 * b + c != 0 { shift = (a - c) / (2 * (a - 2 * b + c)) }
    }
    return (Double(index - lagCount) + shift) / (rate * Double(steps)) * 1e6
}
func top(_ curve: [Double]) -> Double { microseconds(curve.indices.max { curve[$0] < curve[$1] }!, curve) }
/// The highest place inside the inner range.
func innerTop(_ curve: [Double]) -> Double {
    let inner = Int(innerReach * 1e-6 * rate * Double(steps))
    return microseconds(((lagCount - inner)...(lagCount + inner)).max { curve[$0] < curve[$1] }!, curve)
}
/// The highest peaks above zero, with their height against the highest one.
func peaks(_ curve: [Double], _ count: Int) -> [(Double, Double)] {
    var found: [Int] = []
    for i in 1..<(curve.count - 1) where curve[i] > 0 && curve[i] > curve[i - 1] && curve[i] >= curve[i + 1] { found.append(i) }
    found.sort { curve[$0] > curve[$1] }
    guard let first = found.first else { return [] }
    return found.prefix(count).map { (microseconds($0, curve), curve[$0] / curve[first]) }
}
func middle(_ values: [Double]) -> Double { values.isEmpty ? .nan : values.sorted()[values.count / 2] }
func quarter(_ values: [Double], _ share: Double) -> Double { values.isEmpty ? .nan : values.sorted()[min(values.count - 1, Int(Double(values.count) * share))] }

struct Part {
    var name: String
    var turn: Double                    // degrees of the speaker from the top end, as hard_table_models.py takes it
    var blocks: Int
    var app: Double
    var values: [[Double]]              // per band, per block, each frequency at the same weight
    var inner: [[Double]]               // the same with the search inside the inner range
    var plain: [[Double]]
    var summed: [Double]
    var summedPeaks: [[(Double, Double)]]
}

let picks = (ProcessInfo.processInfo.environment["PICKS"] ?? "").split(separator: ",").compactMap { Double($0) }

func study(_ marks: String) -> [Part] {
    guard let text = try? String(contentsOfFile: marks, encoding: .utf8) else { return [] }
    var parts: [Part] = []
    var firstHeading: Double?
    for line in text.split(whereSeparator: \.isNewline) {
        let words = line.split(separator: " ")
        guard words.count >= 6, words[0] == "direction", let begin = Double(words[3]), let finish = Double(words[5]) else { continue }
        let lines = appLines.filter { $0.time >= begin + 1.5 && $0.time <= finish - 1.0 }
        guard !lines.isEmpty else { continue }
        let heading = middle(lines.map(\.heading))
        if firstHeading == nil { firstHeading = heading }
        var turn = (heading - firstHeading!).truncatingRemainder(dividingBy: 360)
        if turn < 0 { turn += 360 }
        let start = begin + 2.0, end = finish - 1.5
        let numbers = blockTime.filter { start <= $0.value - 0.5 && $0.value <= end }.sorted { $0.value < $1.value }.prefix(12).map(\.key)
        var values = bands.map { _ in [Double]() }, plain = bands.map { _ in [Double]() }, inner = bands.map { _ in [Double]() }
        var sum = [Complex](repeating: Complex(), count: size / 2)
        var used = 0
        for number in numbers {
            guard let cross = crossSpectrum(number) else { continue }
            used += 1
            for k in 0..<(size / 2) { sum[k].re += cross[k].re; sum[k].im += cross[k].im }
            for (index, band) in bands.enumerated() {
                let curve = match(cross, band, whiten: true)
                values[index].append(top(curve))
                inner[index].append(innerTop(curve))
                plain[index].append(top(match(cross, band, whiten: false)))
            }
        }
        guard used > 0 else { continue }
        let curves = bands.map { match(sum, $0, whiten: true) }
        parts.append(Part(name: String(words[1]), turn: -turn, blocks: used, app: middle(lines.map(\.value)), values: values, inner: inner, plain: plain,
                          summed: curves.map(top), summedPeaks: curves.map { peaks($0, 4) }))
    }
    return parts
}

// The three models, as in hard_table_models.py.
func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
func fit(_ data: [(Double, Double)], _ kind: Int) -> (rms: Double, speaker: Double, text: String) {
    var best: (Double, Double, String)?
    for step in -300...300 {
        let speaker = Double(step) / 10
        let c = data.map { cos(($0.0 - speaker) * .pi / 180) }
        var predicted: [Double], text: String
        switch kind {
        case 0:
            let mc = mean(c), mv = mean(data.map(\.1))
            let spread = zip(c, data).reduce(0.0) { $0 + ($1.0 - mc) * ($1.1.1 - mv) } / c.reduce(0.0) { $0 + ($1 - mc) * ($1 - mc) }
            let offset = mv - spread * mc
            predicted = c.map { offset + spread * $0 }
            text = String(format: "offset %+.0f us, size %.0f us", offset, spread)
        case 1:
            let offset = mean(zip(c, data).map { $1.1 - modelSize * $0 })
            predicted = c.map { offset + modelSize * $0 }
            text = String(format: "offset %+.0f us", offset)
        default:
            let upper = mean(zip(c, data).filter { $0.0 > 0 }.map { $1.1 - modelSize * $0 })
            let lower = mean(zip(c, data).filter { $0.0 <= 0 }.map { $1.1 - modelSize * $0 })
            predicted = c.map { ($0 > 0 ? upper : lower) + modelSize * $0 }
            text = String(format: "top half %+.0f us, bottom half %+.0f us", upper, lower)
        }
        let count = kind == 1 ? 2 : 3
        let rms = (zip(predicted, data).reduce(0.0) { $0 + ($1.0 - $1.1.1) * ($1.0 - $1.1.1) } / Double(max(data.count - count, 1))).squareRoot()
        if best == nil || rms < best!.0 { best = (rms, speaker, text) }
    }
    return (best!.0, best!.1, best!.2)
}
func report(_ name: String, _ data: [(Double, Double)]) {
    print("   \(name) (\(data.count) values)")
    for (kind, label) in ["A, size free", "B, size 367", "C, size 367 and two offsets"].enumerated() {
        let result = fit(data, kind)
        print("      " + label.padding(toLength: 29, withPad: " ", startingAt: 0) + String(format: "%@, speaker at %+.1f degrees, rms %.0f us", result.text, result.speaker, result.rms))
    }
}
func bandName(_ band: (Double, Double)) -> String { String(format: "%.0f to %.0f Hz", band.0, band.1) }

var runs: [(name: String, parts: [Part])] = []
for marks in arguments.dropFirst(3) {
    var name = (marks as NSString).lastPathComponent
    name = name.replacingOccurrences(of: "marks-", with: "").replacingOccurrences(of: ".txt", with: "")
    runs.append((name, study(marks)))
}

print("Time between the two channels by band, block by block. More than 0: the left channel first.")
print("Search range: -\(Int(reach)) to +\(Int(reach)) us. Blocks of 0.5 s, each frequency at the same weight.")
print("\"jumps\": blocks more than 100 us from the middle value of their direction.")
print("\"out\": blocks whose value is outside -\(Int(innerReach)) to +\(Int(innerReach)) us (the microphones can give about 435 us at most).")
print("\"inner\": the middle value and the jumps when the search stays inside that range.")
print("\"turn\": the turn of the iPhone from the first direction, from the compass heading in the log.")
for run in runs {
    print("\n== \(run.name)")
    for (index, band) in bands.enumerated() {
        let center = (band.0 + band.1) / 2
        print(String(format: "\nband %@ (the match repeats each %.0f us)", bandName(band), 1e6 / center))
        print("direction turn blocks    app | middle  low q. high q. jumps out | inner jumps | plain | sum of blocks | peaks of the sum (us, height against the highest)" + (picks.isEmpty ? "" : " | pick  within 60 us, inner, plain"))
        for (number, part) in run.parts.enumerated() {
            let v = part.values[index], mid = middle(v)
let w = part.inner[index], innerMid = middle(w)
            var line = part.name.padding(toLength: 9, withPad: " ", startingAt: 0) + String(format: " %4.0f %6d %+6.0f | %+6.0f %+6.0f %+6.0f %5d %3d | %+5.0f %5d | %+5.0f | %+13.0f | ", -part.turn, part.blocks, part.app,
                              mid, quarter(v, 0.25), quarter(v, 0.75), v.filter { abs($0 - mid) > 100 }.count, v.filter { abs($0) > innerReach }.count,
                              innerMid, w.filter { abs($0 - innerMid) > 100 }.count, middle(part.plain[index]), part.summed[index])
            line += part.summedPeaks[index].map { String(format: "%+5.0f (%.2f)", $0.0, $0.1) }.joined(separator: " ")
            if number < picks.count {
                line += String(format: " | %+5.0f  %2d of %2d, %2d, %2d", picks[number], v.filter { abs($0 - picks[number]) <= 60 }.count, v.count, w.filter { abs($0 - picks[number]) <= 60 }.count,
                               part.plain[index].filter { abs($0 - picks[number]) <= 60 }.count)
            }
            print(line)
        }
        if !picks.isEmpty {
            var counts = [0, 0, 0], all = 0
            for (number, part) in run.parts.enumerated() where number < picks.count {
                counts[0] += part.values[index].filter { abs($0 - picks[number]) <= 60 }.count
                counts[1] += part.inner[index].filter { abs($0 - picks[number]) <= 60 }.count
                counts[2] += part.plain[index].filter { abs($0 - picks[number]) <= 60 }.count
                all += part.values[index].count
            }
            print("blocks within 60 us of the pick: \(counts[0]) of \(all) (whole range), \(counts[1]) (inner range), \(counts[2]) (plain match)")
        }
    }
}

for wide in [true, false] {
print("\n== models (the middle value of each direction, each frequency at the same weight), " + (wide ? "search over the whole range" : "search inside the inner range"))
print("A: offset + size * cos(angle - speaker). B: the size is 367 us (baseline 0.126 m). C: 367 us with one offset for each half.")
for (index, band) in bands.enumerated() {
    print("\nband \(bandName(band))")
    var groups: [String: [(Double, Double)]] = [:], order: [String] = []
    var all: [(Double, Double)] = []
    for run in runs {
        let data = run.parts.map { ($0.turn, middle(wide ? $0.values[index] : $0.inner[index])) }
        report(run.name, data)
        var group = run.name
        if let dash = group.lastIndex(of: "-"), Int(group[group.index(after: dash)...]) != nil { group = String(group[..<dash]) }
        if groups[group] == nil { order.append(group) }
        groups[group, default: []] += data
        all += data
    }
    if runs.count > 1 {
        for group in order where (groups[group]?.count ?? 0) > (runs.first?.parts.count ?? 0) { report(group + ", both runs", groups[group]!) }
        report("all runs", all)
    }
    // The ends and the sides: the directions whose turn is nearest to 0, 180, 90 and 270.
    func near(_ wanted: Double) -> [Part] {
        runs.flatMap { run in run.parts.filter { abs(((-$0.turn - wanted + 540).truncatingRemainder(dividingBy: 360)) - 180) <= 15 } }
    }
    func line(_ label: String, _ wanted: Double) {
        let parts = near(wanted)
        guard !parts.isEmpty else { return }
        let values = parts.flatMap { wide ? $0.values[index] : $0.inner[index] }
        let mids = parts.map { middle(wide ? $0.values[index] : $0.inner[index]) }
        let jumps = parts.reduce(0) { sum, part in
            let own = wide ? part.values[index] : part.inner[index]
            return sum + own.filter { abs($0 - middle(own)) > 100 }.count
        }
        print(String(format: "   %@: middle values %@; all blocks: middle %+.0f, quarters %+.0f and %+.0f, jumps %d of %d", label as NSString,
                     mids.map { String(format: "%+.0f", $0) }.joined(separator: " "), middle(values), quarter(values, 0.25), quarter(values, 0.75), jumps, values.count))
    }
    line("top end to the speaker (turn 0)   ", 0)
    line("bottom end to the speaker (180)   ", 180)
    line("side (turn 90)                    ", 90)
    line("side (turn 270)                   ", 270)
}
}
