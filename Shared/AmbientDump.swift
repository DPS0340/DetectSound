import Foundation

/// A test of the sounds of the room (launch argument `-ambientDump YES`):
/// keeps the sound of each paired sound for a study on the Mac. The study
/// looks for the reflections of one sound from the walls.
///
/// The documents of the app get two files. `ambient.bin` holds the samples
/// of all pieces in a row, as 16-bit values. `ambient.csv` has one line for
/// each piece: the number of the sound, the kind of the piece (`watch`,
/// `left` or `right`), the time of the first sample on the clock of the
/// device that recorded it, the samples per second, the number of samples,
/// the value of the loudest sample, and notes of the caller.
final class AmbientDump {
    static let isOn = UserDefaults.standard.bool(forKey: "ambientDump")
    /// The files stop to grow after this many sounds.
    static let limit = 1500

    private var samples: FileHandle?
    private var index: FileHandle?
    private var count = 0
    private let lock = NSLock()

    init() {
        guard Self.isOn, let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let binary = folder.appendingPathComponent("ambient.bin"), list = folder.appendingPathComponent("ambient.csv")
        FileManager.default.createFile(atPath: binary.path, contents: nil)
        FileManager.default.createFile(atPath: list.path, contents: "id,kind,start,rate,count,peak,notes\n".data(using: .utf8))
        samples = try? FileHandle(forWritingTo: binary)
        index = try? FileHandle(forWritingTo: list)
        index?.seekToEndOfFile()
        print("[dump] test on: the sound of each paired sound goes to ambient.bin, \(samples == nil ? "not open" : "open")")
    }

    /// Adds the pieces of one sound. Safe on each thread.
    func add(id: Int, pieces: [(kind: String, samples: [Float], start: Double)], rate: Double, notes: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let samples, let index, count < Self.limit else { return }
        count += 1
        for piece in pieces {
            let peak = max(piece.samples.map { abs($0) }.max() ?? 0, 1e-9)
            let scaled = piece.samples.map { Int16(($0 / peak * 32_000).rounded()) }
            samples.write(scaled.withUnsafeBufferPointer { Data(buffer: $0) })
            if let line = String(format: "%d,%@,%.6f,%.0f,%d,%.6g,%@\n", id, piece.kind, piece.start, rate, scaled.count, Double(peak), notes).data(using: .utf8) {
                index.write(line)
            }
        }
        if count == Self.limit { print("[dump] \(count) sounds are in the files, the test is complete") }
    }
}
