import Foundation

// Studies the recordings of the beacon test (`BeaconDump`): where each
// chirp is in each recording, how strong it is, and whether the search of
// the app finds it.
struct Piece {
    var id: Int
    var start: Double
    var rate: Double
    var samples: [Float]
    var notes: [String: String]
    func value(_ key: String) -> Double { Double(notes[key] ?? "") ?? 0 }
}

func load(_ folder: String) -> [Int: Piece] {
    let text = try! String(contentsOfFile: folder + "/beacons.csv", encoding: .utf8)
    let data = try! Data(contentsOf: URL(fileURLWithPath: folder + "/beacons.bin"))
    var result: [Int: Piece] = [:]
    var offset = 0
    for line in text.split(separator: "\n").dropFirst() {
        let fields = line.split(separator: ",", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 6, let id = Int(fields[0]), let start = Double(fields[1]), let rate = Double(fields[2]), let count = Int(fields[3]), let peak = Double(fields[4]) else { continue }
        let samples: [Float] = data.subdata(in: offset * 2..<(offset + count) * 2).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Double($0) / 32_000 * peak) }
        }
        offset += count
        var notes: [String: String] = [:]
        for part in fields[5].split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { notes[pair[0]] = pair[1] }
        }
        result[id] = Piece(id: id, start: start, rate: rate, samples: samples, notes: notes)
    }
    return result
}

let folder = CommandLine.arguments[1]
let phone = load(folder + "/phone"), watch = load(folder + "/watch")
let rate = 48_000.0

/// The match curve of one chirp over a recording, with the noise level.
struct Curve {
    var power: [Float]
    /// The typical power where no chirp is.
    var noise: Double
    init(_ beacon: Beacon, _ piece: Piece) {
        power = beacon.matchPower(in: piece.samples, rate: piece.rate) ?? []
        // The middle value does not see the few places with a chirp.
        let sorted = power.sorted()
        noise = Double(sorted[sorted.count / 2]) / 0.693
    }
    /// The highest place between two times in seconds from the start.
    func peak(from: Double, to: Double) -> (time: Double, power: Double)? {
        let a = max(0, Int(from * rate)), b = min(power.count - 1, Int(to * rate))
        guard a < b else { return nil }
        var best = a
        for k in a...b where power[k] > power[best] { best = k }
        return (Double(best) / rate, Double(power[best]))
    }
    func level(_ value: Double) -> Double { 10 * log10(max(value, 1e-30) / max(noise, 1e-30)) }
}

/// What the search of the app finds in a window of the recording.
func appSearch(_ piece: Piece, from: Double, seconds: Double) -> [(ratio: Double, time: Double)?] {
    let a = max(0, Int(from * rate)), b = min(piece.samples.count, a + Int(seconds * rate))
    guard b - a > 5000 else { return [nil, nil] }
    let window = Array(piece.samples[a..<b])
    return Beacon.all.map { beacon in
        beacon.detect(in: window, rate: rate).map { ($0.ratio, Double(a) / rate + $0.position / rate) }
    }
}
/// The rule of the app: a chirp counts with a ratio of 8, or of 5 when the
/// other chirp is at the right distance with a ratio of 5.
func accepted(_ hits: [(ratio: Double, time: Double)?]) -> [Bool] {
    (0..<2).map { index in
        guard let hit = hits[index] else { return false }
        if hit.ratio >= 8 { return true }
        guard hit.ratio >= 5, let other = hits[1 - index], other.ratio >= 5 else { return false }
        let expected = Double(1 - index - index) * Beacon.spacing
        return abs(other.time - hit.time - expected) <= 0.001
    }
}


/// The new search: the highest place near the expected time, when it is
/// `minLevel` dB over the noise. An earlier place that is almost as high is
/// the direct sound. Returns seconds from the start of the recording.
func windowSearch(_ curve: Curve, expected: Double, before: Double = 0.003, after: Double = 0.005, minLevel: Double = 14) -> (time: Double, level: Double)? {
    let a = max(1, Int((expected - before) * rate)), b = min(curve.power.count - 2, Int((expected + after) * rate))
    guard a < b else { return nil }
    var index = a
    for k in a...b where curve.power[k] > curve.power[index] { index = k }
    let peak = curve.power[index]
    guard curve.level(Double(peak)) >= minLevel else { return nil }
    let matchWidth = Int(rate / 2500)
    if a < index - matchWidth {
        for k in a..<(index - matchWidth) where curve.power[k] >= 0.36 * peak && curve.power[k] >= curve.power[k - 1] && curve.power[k] >= curve.power[k + 1] {
            index = k
            break
        }
    }
    var position = Double(index)
    let x = Double(curve.power[index - 1]).squareRoot(), y = Double(curve.power[index]).squareRoot(), z = Double(curve.power[index + 1]).squareRoot()
    let bend = x - 2 * y + z
    if bend < 0 { position += 0.5 * (x - z) / bend }
    return (position / rate, curve.level(Double(curve.power[index])))
}

if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "decoys" {
    // The level of the highest place in a window that holds no chirp,
    // against the level in the window with the chirp. The noise is taken
    // from the search window of the app only, as the app must do it.
    print("id,leg,band,real_db,before_db,after_db")
    for id in phone.keys.sorted() where id >= 8 {
        guard let p = phone[id], let w = watch[id] else { continue }
        let offset = p.value("offset"), ownWatch = w.value("own")
        guard ownWatch > 0.3, ownWatch < 0.7 else { continue }
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41)
        for band in 0..<2 {
            func levels(_ piece: Piece, from: Double, seconds: Double, expected: Double) -> [Double] {
                let a = max(0, Int(from * rate)), b = min(piece.samples.count, a + Int(seconds * rate))
                guard let power = Beacon.all[band].matchPower(in: Array(piece.samples[a..<b]), rate: rate) else { return [] }
                let sorted = power.sorted()
                let noise = Double(sorted[sorted.count / 5]) / 0.223
                func top(_ center: Double) -> Double {
                    let x = max(0, Int((center - 0.003) * rate) - a), y = min(power.count - 1, Int((center + 0.005) * rate) - a)
                    guard x < y else { return -99 }
                    return 10 * log10(Double(power[x...y].max() ?? 0) / noise)
                }
                return [top(expected), top(expected - 0.025), top(expected + 0.025)]
            }
            if let own = phoneOwn[band], own.ratio >= 8 {
                let v = levels(w, from: 0.05, seconds: 0.43, expected: p.start + own.time - offset - w.start + 0.0009)
                if v.count == 3 { print(String(format: "%d,WP,%d,%.1f,%.1f,%.1f", id, band, v[0], v[1], v[2])) }
            }
            let v = levels(p, from: 0.48, seconds: 0.35, expected: w.start + ownWatch + Double(band) * Beacon.spacing + offset - p.start + 0.0042)
            if v.count == 3 { print(String(format: "%d,PW,%d,%.1f,%.1f,%.1f", id, band, v[0], v[1], v[2])) }
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "clock" {
    // For each chirp: the four arrival times, and the clock offset and the
    // distance with the own chirp of the watch from a fixed delay (as the
    // app does) and from the recording of the watch itself.
    var delays: [Double] = []
    var ids: [Int] = []
    var own: [Int: [(ratio: Double, time: Double)?]] = [:]
    for id in phone.keys.sorted() {
        guard let w = watch[id], phone[id] != nil else { continue }
        let ownWatch = w.value("own")
        guard ownWatch > 0.3, ownWatch < 0.7 else { continue }
        let watchOwn = appSearch(w, from: ownWatch - 0.02, seconds: 0.37)
        own[id] = watchOwn
        ids.append(id)
        let ok = accepted(watchOwn)
        for band in 0..<2 where ok[band] { delays.append(watchOwn[band]!.time - ownWatch - Double(band) * Beacon.spacing) }
    }
    let watchDelay = delays.sorted()[delays.count / 5]
    print("id,band,moving,delay_ms,offset_model_ms,offset_measured_ms,meters_model,meters_measured,level_wp,level_pw,second_wp_ms,second_wp_db,second_pw_ms,second_pw_db")
    for id in ids {
        let p = phone[id]!, w = watch[id]!
        let offset = p.value("offset"), ownWatch = w.value("own")
        let movingSince = w.value("moving"), beaconTime = w.value("expected")
        let moving = movingSince > 0 && movingSince < beaconTime + 0.7 ? 1 : 0
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41)
        let ownOK = accepted(phoneOwn), watchOwnOK = accepted(own[id]!)
        for band in 0..<2 {
            guard ownOK[band], let mine = phoneOwn[band], watchOwnOK[band], let heardOwn = own[id]![band] else { continue }
            let phoneArrival = p.start + mine.time
            let model = w.start + ownWatch + Double(band) * Beacon.spacing + watchDelay
            let measured = w.start + heardOwn.time
            func picks(_ piece: Piece, from: Double, seconds: Double, expected: Double) -> (first: Beacon.Peak, second: Beacon.Peak?, start: Double)? {
                let a = max(0, Int(from * rate)), b = min(piece.samples.count, a + Int(seconds * rate))
                guard b - a > 5000, let peaks = Beacon.all[band].peaks(in: Array(piece.samples[a..<b]), rate: rate) else { return nil }
                let place = (expected - Double(a) / rate) * rate
                guard let first = Beacon.pick(peaks, from: place - Beacon.pickBefore * rate, to: place + Beacon.pickAfter * rate) else { return nil }
                // The next match within 1.5 ms: a second way of the sound.
                let second = peaks.filter { $0.position > first.position + 0.00008 * rate && $0.position < first.position + 0.0015 * rate }.max { $0.level < $1.level }
                return (first, second, Double(a) / rate)
            }
            guard let wp = picks(w, from: 0.05, seconds: 0.43, expected: phoneArrival - offset - w.start),
                  let pw = picks(p, from: w.start + ownWatch + offset - p.start - 0.02, seconds: 0.35, expected: model + offset - p.start) else { continue }
            let watchArrival = w.start + wp.start + wp.first.position / rate, heardWatch = p.start + pw.start + pw.first.position / rate
            func result(_ ownTime: Double) -> (offset: Double, meters: Double) {
                (((phoneArrival + heardWatch) - (watchArrival + ownTime)) / 2, 343.0 * ((heardWatch - phoneArrival) - (ownTime - watchArrival)) / 2 + 0.025)
            }
            let a = result(model), b = result(measured)
            print(String(format: "%d,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.1f,%.1f,%.3f,%.1f,%.3f,%.1f", id, band, moving, (measured - model + watchDelay) * 1000,
                         (a.offset - offset) * 1000, (b.offset - offset) * 1000, a.meters, b.meters, wp.first.level, pw.first.level,
                         wp.second.map { ($0.position - wp.first.position) / rate * 1000 } ?? 0, wp.second?.level ?? 0,
                         pw.second.map { ($0.position - pw.first.position) / rate * 1000 } ?? 0, pw.second?.level ?? 0))
        }
    }
    FileHandle.standardError.write(String(format: "watch delay %.3f ms from %d values\n", watchDelay * 1000, delays.count).data(using: .utf8)!)
    exit(0)
}

if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "raw" {
    // The four times of each chirp against the times that the devices
    // planned, in ms. A = the iPhone hears itself after the planned start.
    // B = the watch hears the iPhone after the planned start of the iPhone.
    // C = the watch hears itself after its planned start. D = the iPhone
    // hears the watch after the planned start of the watch.
    print("id,band,A,B,C,D,B-A,D-C")
    for id in phone.keys.sorted() {
        guard let p = phone[id], let w = watch[id] else { continue }
        let offset = p.value("offset"), ownWatch = w.value("own"), emitted = p.value("emitted")
        guard ownWatch > 0.3, ownWatch < 0.7 else { continue }
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41), watchOwn = appSearch(w, from: ownWatch - 0.02, seconds: 0.37)
        for band in 0..<2 {
            guard let mine = phoneOwn[band], mine.ratio >= 8, let own = watchOwn[band], own.ratio >= 8 else { continue }
            let shift = Double(band) * Beacon.spacing
            let pCurve = Curve(Beacon.all[band], p), wCurve = Curve(Beacon.all[band], w)
            let phoneArrival = p.start + mine.time
            guard let wp = windowSearch(wCurve, expected: phoneArrival - offset - w.start + 0.0005),
                  let pw = windowSearch(pCurve, expected: w.start + own.time + offset - p.start + 0.0005) else { continue }
            let a = (phoneArrival - emitted - shift) * 1000
            let b = (w.start + wp.time + offset - emitted - shift) * 1000
            let c = (own.time - ownWatch - shift) * 1000
            let d = (p.start + pw.time - offset - w.start - ownWatch - shift) * 1000
            print(String(format: "%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f", id, band, a, b, c, d, b - a, d - c))
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 3, CommandLine.arguments[2] == "own" {
    // The match curve around the own chirp of each device: each local top
    // from 1.5 ms before to 1.5 ms after the highest one, and the largest
    // sample value there (1.0 is the limit of the recording).
    let wanted = Set(CommandLine.arguments[3].split(separator: ",").compactMap { Int($0) })
    for id in phone.keys.sorted() where wanted.contains(id) {
        guard let p = phone[id], let w = watch[id] else { continue }
        let ownWatch = w.value("own")
        for (name, piece, hits) in [("phone", p, appSearch(p, from: 0.05, seconds: 0.41)), ("watch", w, appSearch(w, from: ownWatch - 0.02, seconds: 0.37))] {
            for band in 0..<2 {
                guard let mine = hits[band] else { continue }
                let curve = Curve(Beacon.all[band], piece)
                let center = Int(mine.time * rate)
                let a = max(1, center - Int(0.0015 * rate)), b = min(curve.power.count - 2, center + Int(0.0015 * rate))
                let top = curve.power[a...b].max() ?? 1
                var parts: [String] = []
                for k in a...b where curve.power[k] > curve.power[k - 1] && curve.power[k] >= curve.power[k + 1] && curve.power[k] > 0.003 * top {
                    parts.append(String(format: "%+.2f ms %.1f dB", (Double(k) / rate - mine.time) * 1000, 10 * log10(Double(curve.power[k] / top))))
                }
                let from = max(0, center - 200), to = min(piece.samples.count, center + Int(0.06 * rate))
                let largest = piece.samples[from..<to].map { abs($0) }.max() ?? 0
                print(String(format: "id %d %@ band %d ratio %.1f level %.1f dB largest sample %.4f: ", id, name, band, mine.ratio, curve.level(Double(top)), largest) + parts.joined(separator: " | "))
            }
        }
    }
    exit(0)
}
if CommandLine.arguments.count > 3, CommandLine.arguments[2] == "shape" {
    // The match curve of the chirp of the iPhone in the recording of the
    // watch, around the time when the iPhone heard itself: each local top
    // from 2 ms before to 3 ms after, with its level under the highest.
    let wanted = Set(CommandLine.arguments[3].split(separator: ",").compactMap { Int($0) })
    for id in phone.keys.sorted() where wanted.contains(id) {
        guard let p = phone[id], let w = watch[id] else { continue }
        let offset = p.value("offset")
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41)
        for band in 0..<2 {
            guard let mine = phoneOwn[band], mine.ratio >= 8 else { continue }
            let curve = Curve(Beacon.all[band], w)
            let zero = p.start + mine.time - offset - w.start
            let a = max(1, Int((zero - 0.002) * rate)), b = min(curve.power.count - 2, Int((zero + 0.003) * rate))
            let top = curve.power[a...b].max() ?? 1
            var parts: [String] = []
            for k in a...b where curve.power[k] > curve.power[k - 1] && curve.power[k] >= curve.power[k + 1] && curve.power[k] > 0.02 * top {
                parts.append(String(format: "%+.2f ms %.1f dB", (Double(k) / rate - zero) * 1000, 10 * log10(Double(curve.power[k] / top))))
            }
            print(String(format: "id %d band %d (top %.0f dB over the noise): ", id, band, curve.level(Double(top))) + parts.joined(separator: " | "))
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "margin" {
    // The clock offset and the distance of each chirp when the search takes
    // the earliest match that is at most `margin` dB under the highest one.
    // The app uses 4.4 dB. A larger value finds a weak direct sound before
    // a strong echo.
    let margins: [Double] = CommandLine.arguments.count > 3 ? CommandLine.arguments[3].split(separator: ",").compactMap { Double($0) } : [4.4, 10, 15]
    print("id,band,moving," + margins.map { String(format: "offset_%.0f,meters_%.0f,wp_%.0f,pw_%.0f", $0, $0, $0, $0) }.joined(separator: ","))
    for id in phone.keys.sorted() {
        guard let p = phone[id], let w = watch[id] else { continue }
        let offset = p.value("offset"), ownWatch = w.value("own")
        guard ownWatch > 0.3, ownWatch < 0.7 else { continue }
        let movingSince = w.value("moving"), beaconTime = w.value("expected")
        let moving = movingSince > 0 && movingSince < beaconTime + 0.7 ? 1 : 0
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41), watchOwn = appSearch(w, from: ownWatch - 0.02, seconds: 0.37)
        for band in 0..<2 {
            guard let mine = phoneOwn[band], mine.ratio >= 8, let own = watchOwn[band], own.ratio >= 8 else { continue }
            let phoneArrival = p.start + mine.time, ownTime = w.start + own.time
            func first(_ piece: Piece, from: Double, seconds: Double, expected: Double, margin: Double) -> Double? {
                let a = max(0, Int(from * rate)), b = min(piece.samples.count, a + Int(seconds * rate))
                guard b - a > 5000, let peaks = Beacon.all[band].peaks(in: Array(piece.samples[a..<b]), rate: rate, count: 40, minLevel: 12) else { return nil }
                let place = (expected - Double(a) / rate) * rate
                let inside = peaks.filter { $0.position >= place - Beacon.pickBefore * rate && $0.position <= place + Beacon.pickAfter * rate }
                guard let best = inside.max(by: { $0.level < $1.level }), best.level >= 16 else { return nil }
                return inside.first { $0.level >= max(best.level - margin, 16) }.map { Double(a) / rate + $0.position / rate }
            }
            var fields: [String] = []
            var complete = true
            for margin in margins {
                guard let wp = first(w, from: 0.05, seconds: 0.43, expected: phoneArrival - offset - w.start, margin: margin),
                      let pw = first(p, from: w.start + ownWatch + offset - p.start - 0.02, seconds: 0.35, expected: ownTime + offset - p.start, margin: margin) else { complete = false; break }
                let watchArrival = w.start + wp, heardWatch = p.start + pw
                let clock = ((phoneArrival + heardWatch) - (watchArrival + ownTime)) / 2 - offset
                let meters = 343.0 * ((heardWatch - phoneArrival) - (ownTime - watchArrival)) / 2 + 0.025
                fields.append(String(format: "%.4f,%.4f,%.3f,%.3f", clock * 1000, meters, (watchArrival + offset - phoneArrival) * 1000, (heardWatch - offset - ownTime) * 1000))
            }
            if complete { print("\(id),\(band),\(moving)," + fields.joined(separator: ",")) }
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "distances" {
    // The delay from the start of a chirp of the watch to its own
    // microphone: a low value of all beacons, as in the app.
    var delays: [Double] = []
    var parts: [Int: (p: Piece, w: Piece, phoneOwn: [(ratio: Double, time: Double)?], watchOwn: [(ratio: Double, time: Double)?])] = [:]
    for id in phone.keys.sorted() {
        guard let p = phone[id], let w = watch[id] else { continue }
        let ownWatch = w.value("own")
        guard ownWatch > 0.3, ownWatch < 0.7 else { continue }
        let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41), watchOwn = appSearch(w, from: ownWatch - 0.02, seconds: 0.37)
        parts[id] = (p, w, phoneOwn, watchOwn)
        let ok = accepted(watchOwn)
        for band in 0..<2 where ok[band] { delays.append(watchOwn[band]!.time - ownWatch - Double(band) * Beacon.spacing) }
    }
    delays.sort()
    let watchDelay = delays[delays.count / 5]
    FileHandle.standardError.write(String(format: "watch delay %.3f ms from %d values\n", watchDelay * 1000, delays.count).data(using: .utf8)!)
    print("id,band,moving,app,app_m,new,new_m,level_wp,level_pw,app_offset_ms,new_offset_ms")
    let speed = 343.0
    for id in parts.keys.sorted() {
        let (p, w, phoneOwn, _) = parts[id]!
        let offset = p.value("offset")
        let ownWatch = w.value("own")
        let movingSince = w.value("moving"), beaconTime = w.value("expected")
        let moving = movingSince > 0 && movingSince < beaconTime + 0.7 ? 1 : 0
        let pCurves = Beacon.all.map { Curve($0, p) }, wCurves = Beacon.all.map { Curve($0, w) }
        let phoneHears = appSearch(p, from: 0.48, seconds: 0.35), watchHears = appSearch(w, from: 0.05, seconds: 0.43)
        let phoneOK = accepted(phoneHears), watchOK = accepted(watchHears), ownOK = accepted(phoneOwn)
        for band in 0..<2 {
            guard ownOK[band], let own = phoneOwn[band] else { continue }
            let phoneArrival = p.start + own.time
            let ownTime = w.start + ownWatch + Double(band) * Beacon.spacing + watchDelay
            func distance(heardWatch: Double, watchArrival: Double) -> (meters: Double, offset: Double) {
                (speed * ((heardWatch - phoneArrival) - (ownTime - watchArrival)) / 2 + 0.025, ((phoneArrival + heardWatch) - (watchArrival + ownTime)) / 2)
            }
            var app: (meters: Double, offset: Double)?
            if phoneOK[band], watchOK[band] { app = distance(heardWatch: p.start + phoneHears[band]!.time, watchArrival: w.start + watchHears[band]!.time) }
            // The code of the app: the best matches in the search window of
            // each device, and the match at the expected time.
            func appPick(_ piece: Piece, from: Double, seconds: Double, expected: Double) -> (time: Double, level: Double)? {
                let a = max(0, Int(from * rate)), b = min(piece.samples.count, a + Int(seconds * rate))
                guard b - a > 5000, let peaks = Beacon.all[band].peaks(in: Array(piece.samples[a..<b]), rate: rate) else { return nil }
                let place = (expected - Double(a) / rate) * rate
                return Beacon.pick(peaks, from: place - Beacon.pickBefore * rate, to: place + Beacon.pickAfter * rate).map { (Double(a) / rate + $0.position / rate, $0.level) }
            }
            _ = wCurves; _ = pCurves
            let wp = appPick(w, from: 0.05, seconds: 0.43, expected: phoneArrival - offset - w.start)
            let pw = appPick(p, from: w.start + ownWatch + offset - p.start - 0.02, seconds: 0.35, expected: ownTime + offset - p.start)
            var new: (meters: Double, offset: Double)?
            if let wp, let pw { new = distance(heardWatch: p.start + pw.time, watchArrival: w.start + wp.time) }
            if let wp, let pw {
                FileHandle.standardError.write(String(format: "LEG,%d,%d,%d,%.6f,%.6f,%.6f,%.6f,%.1f,%.1f\n", id, band, moving, phoneArrival, w.start + wp.time, p.start + pw.time, ownTime, wp.level, pw.level).data(using: .utf8)!)
            }
            print(String(format: "%d,%d,%d,%d,%.4f,%d,%.4f,%.1f,%.1f,%.4f,%.4f", id, band, moving, app == nil ? 0 : 1, app?.meters ?? 0, new == nil ? 0 : 1, new?.meters ?? 0,
                         wp?.level ?? 0, pw?.level ?? 0, ((app?.offset ?? offset) - offset) * 1000, ((new?.offset ?? offset) - offset) * 1000))
        }
    }
    exit(0)
}

print("id,leg,band,moving,app_ok,app_ratio,app_time,expected,local_time,local_db,strongest_db,strongest_time,own_db")
var rows = 0
for id in phone.keys.sorted() {
    guard let p = phone[id], let w = watch[id] else { continue }
    let offset = p.value("offset")
    let movingSince = w.value("moving")
    let beaconTime = w.value("expected")
    let moving = movingSince > 0 && movingSince < beaconTime + 0.7 ? 1 : 0
    let pCurves = Beacon.all.map { Curve($0, p) }, wCurves = Beacon.all.map { Curve($0, w) }
    // The own chirps are strong. They give the times for the other device.
    let ownWatch = w.value("own")
    let phoneOwn = appSearch(p, from: 0.05, seconds: 0.41)
    let watchOwn = appSearch(w, from: ownWatch - 0.02, seconds: 0.37)
    let phoneHears = appSearch(p, from: 0.48, seconds: 0.35)
    let watchHears = appSearch(w, from: 0.05, seconds: 0.43)
    let phoneHearsOK = accepted(phoneHears), watchHearsOK = accepted(watchHears)
    for band in 0..<2 {
        // The watch hears the iPhone: the chirp left the iPhone when the
        // iPhone heard itself.
        if let own = phoneOwn[band], own.ratio >= 8 {
            let expected = p.start + own.time - offset - w.start + 0.0009
            let local = wCurves[band].peak(from: expected - 0.004, to: expected + 0.004)
            let strongest = wCurves[band].peak(from: 0.02, to: min(ownWatch - 0.12, 0.6))
            let ownLevel = pCurves[band].peak(from: own.time - 0.001, to: own.time + 0.001).map { pCurves[band].level($0.power) } ?? 0
            print(String(format: "%d,WP,%d,%d,%d,%.1f,%.5f,%.5f,%.5f,%.1f,%.1f,%.5f,%.1f", id, band, moving, watchHearsOK[band] ? 1 : 0, watchHears[band]?.ratio ?? 0, watchHears[band]?.time ?? 0,
                         expected, local?.time ?? 0, local.map { wCurves[band].level($0.power) } ?? -99,
                         strongest.map { wCurves[band].level($0.power) } ?? -99, strongest?.time ?? 0, ownLevel))
            rows += 1
        }
        // The iPhone hears the watch: the watch started its chirp at a
        // time that it set itself.
        if ownWatch > 0.3, ownWatch < 0.7 {
            let expected = w.start + ownWatch + Double(band) * Beacon.spacing + offset - p.start + 0.0042
            let local = pCurves[band].peak(from: expected - 0.004, to: expected + 0.004)
            let strongest = pCurves[band].peak(from: 0.46, to: 0.74)
            let ownLevel = watchOwn[band].flatMap { own in wCurves[band].peak(from: own.time - 0.001, to: own.time + 0.001).map { wCurves[band].level($0.power) } } ?? 0
            print(String(format: "%d,PW,%d,%d,%d,%.1f,%.5f,%.5f,%.5f,%.1f,%.1f,%.5f,%.1f", id, band, moving, phoneHearsOK[band] ? 1 : 0, phoneHears[band]?.ratio ?? 0, phoneHears[band]?.time ?? 0,
                         expected, local?.time ?? 0, local.map { pCurves[band].level($0.power) } ?? -99,
                         strongest.map { pCurves[band].level($0.power) } ?? -99, strongest?.time ?? 0, ownLevel))
            rows += 1
        }
    }
}
FileHandle.standardError.write("rows \(rows)\n".data(using: .utf8)!)
