import Foundation

// Measures the time between the two iPhone channels on saved sound, the
// same way as the app, and prints the contrast of each match. It shows
// what a change of `StereoJudge.minContrast` lets in.
// Use: stereogate <record folder> <log name>
// Build: swiftc -O Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift probe/stereogate/main.swift

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("use: stereogate <record folder> <log name>")
    exit(1)
}
let folder = arguments[1]
guard let table = try? String(contentsOfFile: folder + "/ambient.csv", encoding: .utf8),
      let data = FileManager.default.contents(atPath: folder + "/ambient.bin"),
      let log = try? String(contentsOfFile: folder + "/" + arguments[2], encoding: .utf8) else {
    print("no record")
    exit(1)
}
// The saved pieces, by the start of the piece of the watch.
var pieces: [String: (left: [Float], right: [Float])] = [:]
var position = 0
var current: (name: String, left: [Float], right: [Float])?
var number = ""
for line in table.split(whereSeparator: \.isNewline).dropFirst() {
    let parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    guard parts.count >= 6, let count = Int(parts[4]), let peak = Float(parts[5]), position + 2 * count <= data.count else { break }
    let samples: [Float] = data.subdata(in: position..<(position + 2 * count)).withUnsafeBytes { raw in
        raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) * peak / 32000 }
    }
    position += 2 * count
    if parts[0] != number {
        if let current { pieces[current.name] = (current.left, current.right) }
        current = nil
        number = parts[0]
    }
    if parts[1] == "watch" { current = (parts[2], [], []) }
    if parts[1] == "left" { current?.left = samples }
    if parts[1] == "right" { current?.right = samples }
}
if let current { pieces[current.name] = (current.left, current.right) }

let margin = 16
var first: Double?
print("second level score top app_us contrast time_us iphone_dB")
for line in log.split(whereSeparator: \.isNewline) {
    guard let range = line.range(of: "ambient: watch=") else { continue }
    var values: [String: String] = [:]
    for part in line[range.lowerBound...].dropFirst(9).split(separator: " ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
    }
    guard let name = values["watch"], let time = Double(name), let piece = pieces[name],
          piece.left.count == piece.right.count, piece.left.count > 4 * margin else { continue }
    if first == nil { first = time }
    let part = Array(piece.left[margin..<(piece.left.count - margin)])
    guard let match = PairMath.findWeighted(part, in: piece.right, maxShift: 10) else { continue }
    // The level of the sound at the iPhone, on the scale of the saved samples.
    let power = piece.left.reduce(Float(0)) { $0 + $1 * $1 } / Float(piece.left.count)
    print(String(format: "%.1f %@ %@ %@ %@ %.2f %+.0f %.1f", time - first!, values["level"] ?? "-", values["score"] ?? "-", values["top"] ?? "-",
                 values["stereo"] ?? "-", match.contrast, (match.position - Double(margin)) / PairMath.sampleRate * 1_000_000, 10 * log10(Double(max(power, 1e-20)))))
}
