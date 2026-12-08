import Foundation

/// A test of the search for the beacon (launch argument `-beaconDump YES`):
/// keeps the recording around each beacon for a study on the Mac.
///
/// The documents of the app get two files. `beacons.bin` holds the samples
/// of all recordings in a row, as 16-bit values. `beacons.csv` has one line
/// for each recording: the number of the beacon, the time of the first
/// sample on the clock of this device, the samples per second, the number
/// of samples, the value of the loudest sample, and notes of the caller.
final class BeaconDump {
    static let isOn = UserDefaults.standard.bool(forKey: "beaconDump")
    /// Seconds of sound for one beacon. The recording starts 0.1 s before
    /// the beacon of the iPhone, and the beacon of the watch ends 0.71 s
    /// after its start.
    static let seconds = 0.85
    /// The files stop to grow after this many beacons.
    static let limit = 600

    private var samples: FileHandle?
    private var index: FileHandle?
    private var count = 0
    private let lock = NSLock()

    init() {
        guard Self.isOn, let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let binary = folder.appendingPathComponent("beacons.bin"), list = folder.appendingPathComponent("beacons.csv")
        FileManager.default.createFile(atPath: binary.path, contents: nil)
        FileManager.default.createFile(atPath: list.path, contents: "id,start,rate,count,peak,notes\n".data(using: .utf8))
        samples = try? FileHandle(forWritingTo: binary)
        index = try? FileHandle(forWritingTo: list)
        index?.seekToEndOfFile()
        print("[dump] test on: the recording around each beacon goes to beacons.bin, \(samples == nil ? "not open" : "open")")
    }

    /// Adds one recording. Safe on each thread.
    func add(id: Int, piece: (samples: [Float], start: Double, rate: Double), notes: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let samples, let index, count < Self.limit else { return }
        count += 1
        let peak = max(piece.samples.map { abs($0) }.max() ?? 0, 1e-9)
        let scaled = piece.samples.map { Int16(($0 / peak * 32_000).rounded()) }
        samples.write(scaled.withUnsafeBufferPointer { Data(buffer: $0) })
        if let line = String(format: "%d,%.6f,%.0f,%d,%.6g,%@\n", id, piece.start, piece.rate, scaled.count, Double(peak), notes).data(using: .utf8) {
            index.write(line)
        }
        if count == Self.limit { print("[dump] \(count) beacons are in the files, the test is complete") }
    }
}
