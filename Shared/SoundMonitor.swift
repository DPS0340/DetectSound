import AVFoundation
import Combine
import CoreLocation
import SoundAnalysis
#if os(watchOS)
import WatchKit
#else
import UIKit
import UserNotifications
#endif

struct SoundAlert: Identifiable, Equatable {
    /// A saved alert keeps its identifier when the app reads it again.
    var id = UUID()
    let date: Date
    let title: String
    let symbol: String
    let level: Double
    let isUrgent: Bool
    /// Where the alert happened. `nil` when the location is not known.
    let coordinate: CLLocationCoordinate2D?
    /// Where the sound came from, as this device saw it at that time.
    /// `nil` when no direction was measured.
    var direction: AlertDirection?
    /// The key of the sound (`DangerSound.key`). `nil` in a history file
    /// from before the keys.
    var key: String? = nil

    /// The direction comes after the alert, so it is a part of the
    /// comparison. Without it the history list does not draw the row again.
    static func == (lhs: SoundAlert, rhs: SoundAlert) -> Bool { lhs.id == rhs.id && lhs.direction == rhs.direction }
}

/// The direction of the sound of an alert, kept with the alert.
struct AlertDirection: Equatable {
    /// Degrees clockwise from the way that the wearer faced: one place,
    /// or two mirror places.
    let turns: [Double]
    /// The less likely place of a direction that is not sure.
    let mirror: Double?

    /// The words in the language of the user, for example "오른쪽 앞". They
    /// are not saved, so a saved alert follows the language.
    var words: String {
        RadarView.phrase(turns.map(RadarView.relativeDirection), isLikely: mirror != nil)
    }
}

/// Estimated place of the sound source, relative to the wearer.
struct SourceEstimate {
    let title: String
    /// Compass bearing in degrees, 0 is north, clockwise.
    let bearing: Double
    /// Rough distance in meters. The value assumes a typical loudness for the
    /// kind of sound, so it is only a guide.
    let distance: Double
}

/// Listens to the microphone, finds abnormal sounds, and raises alerts.
///
/// Two detectors work together. `AnomalyDetector` finds levels that are far
/// above the learned everyday level. The built-in sound classifier names
/// dangerous sounds such as a siren or a car horn.
final class SoundMonitor: NSObject, ObservableObject {
    @Published private(set) var level: Double = 0
    @Published private(set) var baseline: Double?
    @Published private(set) var isRunning = false
    @Published private(set) var isAnomalous = false
    /// The newest alert is first. The app saves the list in a file, so it
    /// stays after the app stops.
    @Published private(set) var history: [SoundAlert] = SoundMonitor.savedHistory()
    @Published private(set) var errorMessage: String?
    /// Compass heading of the wearer in degrees. `nil` when it is not known.
    @Published private(set) var heading: Double?
    /// `true` while a magnet near this device makes its compass wrong.
    @Published private(set) var isCompassDisturbed = false
    /// `true` when the heading is still right beside a magnet, because the
    /// gyroscope holds it.
    @Published private(set) var isHeadingHeld = false
    /// Level of the abnormal sound for each compass heading.
    @Published private(set) var directionBins = [Double?](repeating: nil, count: DirectionEstimator.binCount)
    @Published private(set) var source: SourceEstimate?
    @Published var activeAlert: SoundAlert?
    /// Recent bearings from the iPhone and the watch together, oldest first.
    /// Quiet sounds are included. The radar draws one blip for each.
    @Published private(set) var pairBlips: [PairEstimate] = []
    /// The newest bearing from the two devices. `nil` without a recent result.
    var pairEstimate: PairEstimate? { pairBlips.last }
    private static let maxPairBlips = 12

    /// Recent microphone sound with clock times, for the work with the other
    /// device. The sound above `Beacon.levelCutoff` is removed.
    let ring = AudioRing(seconds: 12, rate: PairMath.sampleRate)
    /// Recent microphone sound at the rate of the microphone, for the search
    /// for the beacon.
    let rawRing = AudioRing(seconds: 6, rate: nil)
    /// The two channels of the iPhone in the mode without beacons, with the
    /// same clock as `ring`. Empty in the other modes.
    let leftRing = AudioRing(seconds: 12, rate: PairMath.sampleRate)
    let rightRing = AudioRing(seconds: 12, rate: PairMath.sampleRate)
    private var leftFilter = LowPass(cutoff: 6_000, rate: 0)
    private var rightFilter = LowPass(cutoff: 6_000, rate: 0)
    /// Removes the band of the beacon. Only the audio thread uses it.
    private var levelFilter = LowPass(cutoff: Beacon.levelCutoff, rate: 0)
    weak var pair: PairLink?
    /// Seconds after which a bearing from the two devices is too old to show.
    private static let pairEstimateAge: TimeInterval = 6
    private var beaconPlayer = AVAudioPlayerNode()
    private var beaconBuffer: AVAudioPCMBuffer?
    /// The beacon on one output channel only, for the test of the two
    /// speakers of the iPhone. The key is the channel.
    private var oneChannelBuffers: [Int: AVAudioPCMBuffer] = [:]
    /// `false` when this device has no audio output for the beacon.
    private(set) var canPlayBeacon = false
    /// Text about the microphones of this device, for diagnosis.
    private(set) var microphoneNote = ""

    /// Clock time in seconds. Audio buffers carry times of the same clock.
    static func now() -> Double {
        AVAudioTime.seconds(forHostTime: mach_absolute_time())
    }

    /// Added to dBFS to estimate the sound pressure level. The value is an
    /// estimate, because the watch microphone is not calibrated.
    private static let calibrationOffset = 100.0
    /// Seconds before the same kind of alert can repeat.
    private static let cooldown: TimeInterval = 8
    /// Classifier confidence that raises an alert without a level anomaly.
    private static let strongConfidence = 0.8
    /// Classifier confidence that raises an alert during a level anomaly.
    private static let weakConfidence = 0.5

    private var engine = AVAudioEngine()
    private let analysisQueue = DispatchQueue(label: "DetectSound.analysis")
    private var analyzer: SNAudioStreamAnalyzer?
    private var detector = AnomalyDetector()
    private var lastAlertDates: [String: Date] = [:]
    private var demoTimer: Timer?
    private var dismissWork: DispatchWorkItem?
    private var inputFormat: AVAudioFormat?
    /// Times that the sound classifier started again after an error.
    private var classifierRestarts = 0
    private static let maxClassifierWait = 30.0
    /// `true` while the iPhone records in stereo to tell front from back.
    private(set) var isCheckingSide = false
    /// The test of the stereo recording, or `nil` in normal use.
    private var stereoProbe: StereoProbe?
    /// The mode without beacons (launch argument `-beaconless YES`): the
    /// iPhone records in stereo all the time and finds the direction of a
    /// sound alone. No device plays a beacon, so there is no distance and
    /// no exact clock between the devices.
    /// The default. The launch argument `-beaconless NO` gives the old mode
    /// with beacons, for comparison tests.
    static let isBeaconless = UserDefaults.standard.object(forKey: "beaconless") == nil
        || UserDefaults.standard.bool(forKey: "beaconless")
    private var stereoStream: StereoStream?
    private var stereoDirection = StereoDirection()
    private var stereoGate = SideCheckGate()
    private var stereoBlocks = 0
    private var lastStereoNote = 0.0
    /// Frames given to the classifier. Only the audio thread uses it.
    private var analysisPosition: AVAudioFramePosition = 0
    private let location = LocationProvider()

    /// How many moves this device reported to the tracker of the place,
    /// and the start of the move that did not end yet. Safe on each thread.
    var moveStatus: (count: Int, movingSince: Double?) {
        location.moveStatus
    }

    /// Adds a line to the record of the test of the moves (`-moveTest YES`).
    func addMoveRecordNote(_ line: String) { location.addRecordNote(line) }
    /// Compass value of this device before the correction.
    private var rawHeading: Double?
    #if os(watchOS)
    /// The direction that the forearm points in, in the own frame of the
    /// watch (the frame of its moves, which does not use the compass):
    /// degrees, clockwise, and the number of the frame. `nil` while the
    /// screen stands upright. Use it on the main thread.
    var ownForearm: (bearing: Double, frameID: Int)? {
        guard let top = location.ownTop else { return nil }
        let isLeft = WKInterfaceDevice.current().wristLocation == .left
        return (Self.wrap(top.bearing + PairMath.armOffset(isLeftWrist: isLeft)), top.frameID)
    }
    #endif
    #if os(watchOS)
    /// The compass bearing from the middle of the watch to its microphone.
    /// The microphone is beside the crown (Series 4 and later), so it is on
    /// the left side of the screen when the crown is on the left.
    var microphoneBearing: Double? {
        guard let rawHeading else { return nil }
        let side = WKInterfaceDevice.current().crownOrientation == .left ? -90.0 : 90.0
        return Self.wrap(rawHeading + side)
    }
    #endif
    /// Degrees added to the compass of this device, so the result is the
    /// direction that the wearer faces.
    private var headingOffset = SoundMonitor.storedHeadingOffset()

    /// The correction from the last calibration. Without a calibration the
    /// iPhone has none: its compass gives the direction of its top end. The
    /// watch then shows the direction that the forearm points in, from the
    /// wrist in the settings of the watch. With the arm to the front, north
    /// is at the top of the radar when the wearer faces north. With the
    /// wrist raised to look at the watch, the forearm lies across the body,
    /// and the radar is then a quarter turn off.
    private static func storedHeadingOffset() -> Double {
        if let value = UserDefaults.standard.object(forKey: "headingCorrection") as? Double {
            print(String(format: "[compass] correction %.0f degrees from the calibration", value))
            return value
        }
        #if os(watchOS)
        let isLeft = WKInterfaceDevice.current().wristLocation == .left
        let value = PairMath.armOffset(isLeftWrist: isLeft)
        print(String(format: "[compass] correction %.0f degrees: the forearm on the %@ wrist", value, isLeft ? "left" : "right"))
        #else
        let value = 0.0
        print("[compass] correction 0 degrees")
        #endif
        return value
    }
    private var direction = DirectionEstimator()
    private var lastAnomalyTime: TimeInterval = -.infinity
    private var lastSound: (title: String, referenceLevel: Double)?
    /// Seconds without an abnormal sound after which the direction data is dropped.
    private static let directionGap: TimeInterval = 5
    /// Typical level of each kind of sound at 1 meter, in decibels.
    private static let referenceLevels: [String: Double] = [
        "siren": 115, "horn": 110, "blast": 125, "fireAlarm": 105,
    ]
    private static let defaultReferenceLevel = 100.0
    /// Fixed place for the demo scenario (Seoul City Hall).
    private static let demoCoordinate = CLLocationCoordinate2D(latitude: 37.5663, longitude: 126.9779)

    var isDemo: Bool { UserDefaults.standard.bool(forKey: "demo") }

    // MARK: - Control

    /// `true` from a call of `start` until the microphone runs or fails.
    private var isStarting = false

    func start() {
        // A second call before the microphone runs would connect the
        // microphone two times, and the audio system then ends the app.
        guard !isRunning, !isStarting else { return }
        isStarting = true
        if CostTest.isOn { CostTest.shared.start() }
        // The wrist in the settings of the watch can change between two starts.
        headingOffset = Self.storedHeadingOffset()
        errorMessage = nil
        detector = AnomalyDetector()
        baseline = nil
        isAnomalous = false
        direction.reset()
        directionBins = direction.snapshot(now: 0)
        source = nil
        lastSound = nil
        location.onMove = { [weak self] move in self?.pair?.deviceMoved(move) }
        location.onHeading = { [weak self] heading in
            guard let self else { return }
            self.rawHeading = heading
            self.stereoProbe?.heading = heading
            if self.isCompassDisturbed != self.location.isCompassDisturbed { self.isCompassDisturbed = self.location.isCompassDisturbed }
            if self.isHeadingHeld != self.location.isHeadingHeld { self.isHeadingHeld = self.location.isHeadingHeld }
            self.heading = Self.wrap(heading + self.headingOffset)
        }

        if isDemo {
            isStarting = false
            startDemo()
            return
        }
        location.start()
        #if os(iOS)
        // Alerts in the background arrive as notifications.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                // `stop` came before the answer.
                guard self.isStarting else { return }
                self.isStarting = false
                if granted {
                    self.startEngine()
                } else {
                    self.errorMessage = String(localized: "마이크 권한이 필요합니다. 설정에서 허용해 주세요.")
                }
            }
        }
    }

    func stop() {
        isStarting = false
        demoTimer?.invalidate()
        demoTimer = nil
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false)
        }
        analyzer = nil
        ring.reset()
        leftRing.reset()
        rightRing.reset()
        rawRing.reset()
        pair?.monitorDidStop()
        pairBlips = []
        location.stop()
        heading = nil
        rawHeading = nil
        isCompassDisturbed = false
        isHeadingHeld = false
        source = nil
        isRunning = false
        isAnomalous = false
    }

    func dismissAlert() {
        dismissWork?.cancel()
        activeAlert = nil
    }

    // MARK: - Microphone

    /// - Parameter isResume: `true` after the stereo check. The app then
    ///   continues, and the clock data of the other device stays.
    private func startEngine(isResume: Bool = false) {
        do {
            let session = AVAudioSession.sharedInstance()
            // Measurement mode turns off automatic gain, so levels stay comparable.
            // Each device also plays a beacon, so it needs its speaker.
            #if os(iOS)
            try session.setCategory(.playAndRecord, mode: Self.sessionMode, options: [.defaultToSpeaker, .mixWithOthers])
            canPlayBeacon = !Self.isBeaconless
            #else
            if isRecordOnly {
                try session.setCategory(.record, mode: .measurement)
                canPlayBeacon = false
            } else {
                try session.setCategory(.playAndRecord, mode: .measurement)
                canPlayBeacon = true
            }
            #endif
            try session.setActive(true)
            #if os(iOS)
            selectMicrophone(session)
            #endif

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                errorMessage = String(localized: "마이크를 사용할 수 없습니다.")
                return
            }

            inputFormat = format
            if UserDefaults.standard.bool(forKey: "stereoTest") {
                print("[stereo] input format: \(format.channelCount) channels, \(Int(format.sampleRate)) Hz")
                let probe = StereoProbe()
                probe.onResult = { print($0) }
                stereoProbe = format.channelCount >= 2 ? probe : nil
            }
            #if os(iOS)
            stereoStream = nil
            if Self.isBeaconless {
                print("[direction] without beacons: input \(format.channelCount) channels, \(Int(format.sampleRate)) Hz, mode \(session.mode.rawValue)")
                if format.channelCount >= 2 {
                    let stream = StereoStream()
                    stream.onBlock = { [weak self] block in
                        DispatchQueue.main.async { self?.useStereoBlock(block) }
                    }
                    stereoStream = stream
                } else {
                    print("[direction] the microphone gives one channel, so there is no direction")
                }
            }
            #endif
            classifierRestarts = 0
            try startClassifier(format: format)

            installMonitorTap(on: input, format: format)
            if canPlayBeacon { prepareBeacon() }
            engine.prepare()
            try engine.start()
            if isBandTest {
                let out = engine.outputNode.outputFormat(forBus: 0)
                print(String(format: "[band] mode %@, session %.0f Hz, output %.0f Hz %d channels, latency out %.1f ms in %.1f ms, buffer %.1f ms",
                             session.mode.rawValue, session.sampleRate, out.sampleRate, Int(out.channelCount),
                             session.outputLatency * 1000, session.inputLatency * 1000, session.ioBufferDuration * 1000))
            }
            guard !isResume else { return }
            isRunning = true
            pair?.monitorDidStart()
            #if os(iOS)
            if UserDefaults.standard.bool(forKey: "sideCheckTest") {
                // A test: one stereo check each 15 seconds, on each axis in turn.
                var count = 0
                Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    count += 1
                    let axis: StereoAxis = count % 2 == 1 ? .long : .short
                    print("[side] check \(count) starts on the \(axis.rawValue) axis")
                    self.checkSide(axis: axis) { side, note in
                        print("[side] result \(side?.rawValue ?? "not clear") (\(note))")
                    }
                }
            }
            #endif
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            #if os(watchOS)
            // A watch that cannot play still can record.
            if !isRecordOnly {
                print("[monitor] no audio output on the watch: \(error.localizedDescription)")
                isRecordOnly = true
                if beaconBuffer != nil {
                    engine.detach(beaconPlayer)
                    beaconBuffer = nil
                }
                startEngine()
                return
            }
            #endif
            errorMessage = String(localized: "마이크를 시작하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// The normal work with the sound of the microphone: the level, the
    /// recordings for the other device, and the classifier.
    private func installMonitorTap(on input: AVAudioInputNode, format: AVAudioFormat) {
        let rate = format.sampleRate
        levelFilter = LowPass(cutoff: Beacon.levelCutoff, rate: rate)
        leftFilter = LowPass(cutoff: 6_000, rate: rate)
        rightFilter = LowPass(cutoff: 6_000, rate: rate)
        // The audio system ends the app when a bus gets a second tap.
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            guard let self, let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let raw = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            let hostSeconds = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : Self.now()
            if CostTest.isOn { CostTest.shared.heard(raw, hostSeconds: hostSeconds, rate: rate) }
            if let probe = self.stereoProbe, buffer.format.channelCount >= 2, let channels = buffer.floatChannelData {
                probe.append(left: channels[0], right: channels[1], count: Int(buffer.frameLength), rate: rate)
            }
            if let stream = self.stereoStream, buffer.format.channelCount >= 2, let channels = buffer.floatChannelData {
                let count = Int(buffer.frameLength)
                stream.append(left: UnsafeBufferPointer(start: channels[0], count: count),
                              right: UnsafeBufferPointer(start: channels[1], count: count), rate: rate)
                // The same sound as in the stream, kept with its clock time,
                // for the sounds that the watch reports.
                self.leftFilter.process(UnsafeBufferPointer(start: channels[0], count: count)).withUnsafeBufferPointer {
                    self.leftRing.append($0, inputRate: rate, hostSeconds: hostSeconds)
                }
                self.rightFilter.process(UnsafeBufferPointer(start: channels[1], count: count)).withUnsafeBufferPointer {
                    self.rightRing.append($0, inputRate: rate, hostSeconds: hostSeconds)
                }
            }
            self.rawRing.append(raw, inputRate: rate, hostSeconds: hostSeconds)
            // The level and the comparison with the other device use the
            // sound without the band of the beacon.
            let audible = self.levelFilter.process(raw)
            let level = Self.decibels(of: audible)
            if self.isBandTest { self.reportBand(raw: raw) }
            audible.withUnsafeBufferPointer {
                self.ring.append($0, inputRate: rate, hostSeconds: hostSeconds)
            }
            // The engine uses the buffer again after this call returns, so
            // the classifier gets its own copy.
            // The classifier needs positions without a gap. The sample
            // time of the engine can jump when the beacon plays.
            let position = self.analysisPosition
            self.analysisPosition += AVAudioFramePosition(buffer.frameLength)
            if let analyzer = self.analyzer, let copy = Self.copy(of: buffer) {
                self.analysisQueue.async {
                    analyzer.analyze(copy, atAudioFramePosition: position)
                }
            }
            DispatchQueue.main.async {
                self.ingest(level: level)
            }
        }
    }

    #if os(watchOS)
    private var isRecordOnly = false
    #endif

    /// A test: the level of the sound above the audible band, where the
    /// beacon is. Only the audio thread uses the values.
    private let isBandTest = UserDefaults.standard.bool(forKey: "bandTest")
    private var bandLevels: [Double] = []

    private func reportBand(raw: UnsafeBufferPointer<Float>) {
        // The difference of the difference, three times, lets only the
        // highest frequencies through: 20 kHz is 24 dB above 10 kHz.
        var high = [Double](repeating: 0, count: raw.count)
        if raw.count > 6 {
            for k in 6..<raw.count {
                let a = Double(raw[k]) - 6 * Double(raw[k - 1]) + 15 * Double(raw[k - 2]) - 20 * Double(raw[k - 3])
                let b = 15 * Double(raw[k - 4]) - 6 * Double(raw[k - 5]) + Double(raw[k - 6])
                high[k] = (a + b) / 52
            }
        }
        // 10 ms pieces, so a beacon of 100 ms shows as a clear maximum.
        let piece = 480
        var index = 0
        while index + piece <= raw.count {
            var sum = 0.0
            for k in index..<(index + piece) { sum += high[k] * high[k] }
            bandLevels.append(10 * log10(sum / Double(piece) + 1e-14) + 100)
            index += piece
        }
        guard bandLevels.count >= 200 else { return }
        let sorted = bandLevels.sorted()
        bandLevels.removeAll()
        print(String(format: "[band] above the audible band: median %.0f dB, maximum %.0f dB", sorted[sorted.count / 2], sorted[sorted.count - 1]))
    }

    #if os(iOS)
    /// The audio mode. A test can ask for a different mode by name.
    private static var sessionMode: AVAudioSession.Mode {
        // Without beacons the levels need no fixed gain, and the stereo
        // recording needs a mode that gives it.
        if isBeaconless, UserDefaults.standard.string(forKey: "stereoMode") == nil { return .default }
        switch UserDefaults.standard.string(forKey: "stereoMode") {
        case "default": return .default
        case "videoRecording": return .videoRecording
        case "videoChat": return .videoChat
        case "voiceChat": return .voiceChat
        case "gameChat": return .gameChat
        case "spokenAudio": return .spokenAudio
        default: return .measurement
        }
    }

    /// The microphone at the bottom is next to the speaker at the bottom.
    /// The time and the distance from the beacons need the two at one place.
    private func selectMicrophone(_ session: AVAudioSession) {
        guard let port = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
              let sources = port.dataSources else { return }
        if UserDefaults.standard.bool(forKey: "stereoTest") || Self.isBeaconless {
            // The stereo recording. Only some microphones give it.
            for source in sources {
                print("[stereo] microphone \(source.dataSourceName): patterns \((source.supportedPolarPatterns ?? []).map { $0.rawValue })")
            }
            let wanted = UserDefaults.standard.string(forKey: "stereoSource") ?? "front"
            let stereo = sources.filter { ($0.supportedPolarPatterns ?? []).contains(.stereo) }
            if let source = stereo.first(where: { $0.orientation?.rawValue.lowercased() == wanted }) ?? stereo.first {
                do {
                    try source.setPreferredPolarPattern(.stereo)
                    try port.setPreferredDataSource(source)
                    try session.setPreferredInput(port)
                    // The two channels are the left and the right of this
                    // orientation. In a landscape orientation they are along
                    // the long side of the iPhone.
                    let orientation: AVAudioSession.StereoOrientation
                    switch UserDefaults.standard.string(forKey: "stereoOrientation") ?? (Self.isBeaconless ? "landscapeLeft" : "portrait") {
                    case "landscapeLeft": orientation = .landscapeLeft
                    case "landscapeRight": orientation = .landscapeRight
                    default: orientation = .portrait
                    }
                    stereoAxis = orientation == .portrait ? .short : .long
                    try session.setPreferredInputOrientation(orientation)
                    print("[stereo] asked for stereo from \(source.dataSourceName), input channels now \(session.inputNumberOfChannels)")
                } catch {
                    print("[stereo] stereo not possible: \(error.localizedDescription)")
                }
            } else {
                print("[stereo] no microphone with a stereo pattern")
            }
        } else if let bottom = sources.first(where: { $0.orientation == .bottom }) {
            try? port.setPreferredDataSource(bottom)
            try? session.setPreferredInput(port)
        }
        let names = sources.map { $0.dataSourceName }.joined(separator: ",")
        microphoneNote = "microphones \(names), in use \(session.inputDataSource?.dataSourceName ?? "?")"
    }
    #endif

    #if os(iOS)
    // MARK: - Direction without beacons

    /// The axis of the iPhone along which the two channels are now.
    private var stereoAxis: StereoAxis = .long

    /// One block of the stereo recording, on the main thread. A clear sound
    /// above the level of the room gives two possible bearings: the axis of
    /// the two channels is the mirror between them.
    private func useStereoBlock(_ block: StereoStream.Block) {
        let now = Self.now()
        // The gate takes one level in a second.
        stereoBlocks += 1
        if stereoBlocks % 4 == 0 { stereoGate.add(block.level) }
        let isLoud = stereoGate.allows(level: block.level, isAnomalous: false)
        stereoDirection.add(time: isLoud ? block.time : nil, at: now)
        guard isLoud, let time = block.time else { return }
        let axis = stereoAxes?[stereoAxis]
        print(String(format: "[direction] block: time %+.0f us (plain %@), level %.0f dB (room %.0f), %@ end at %.0f, level of the axis %.2f", time * 1_000_000,
                     block.plain.map { String(format: "%+.0f", $0 * 1_000_000) } ?? "same", block.level, stereoGate.background ?? 0, stereoAxis == .long ? "top" : "right", axis?.bearing ?? -1, axis?.level ?? -1))
        guard let axis, axis.level >= StereoJudge.minLevel, let result = stereoDirection.result(leftBearing: axis.bearing),
              now - lastStereoNote >= 0.5 else { return }
        lastStereoNote = now
        print(String(format: "[direction] sound: time %+.0f us (%d blocks, range %.0f us), %.0f degrees from the %@ end, bearing %.0f or %.0f, 10 us of error is %.1f degrees",
                     result.time * 1_000_000, result.count, result.range * 1_000_000, result.angle, stereoAxis == .long ? "top" : "right",
                     result.bearings.0, result.bearings.1, 10 * StereoBearing.errorPerMicrosecond(time: result.time)))
        // The iPhone alone can not tell the two bearings apart. A source
        // that the watch heard before has a track, and the track tells.
        let side = pair?.sideOfSource(first: result.bearings.0, second: result.bearings.1, top: axis.bearing)
        var estimate = PairEstimate(bearings: side.map { [$0.bearing] } ?? [result.bearings.0, result.bearings.1], date: Date(),
                                    level: block.level, isAnomalous: false, distance: nil)
        estimate.isPhoneOnly = true
        if let side {
            estimate.mirror = side.isSure ? nil : side.mirror
            print(String(format: "[direction] side from track %d: %.0f%@, score %.1f", side.track, side.bearing,
                         side.isSure ? "" : String(format: " (less likely %.0f)", side.mirror), side.score))
        }
        setPairEstimate(estimate)
    }

    // MARK: - Stereo check

    /// Seconds of stereo recording for one check. The first part is not
    /// used, because the microphone needs a moment after the change.
    private static let sideCheckSeconds = 2.3
    private static let sideCheckSkip = 0.3
    /// Seconds that the audio system gets to finish a change of the mode.
    private static let modeSettle = 0.2
    /// The engine that records in stereo during a check.
    private var stereoEngine: AVAudioEngine?

    /// For each axis of the iPhone: the compass bearing of the end where
    /// the left channel is, and how level the axis is (1 is level). `nil`
    /// without motion sensors. Use on the main thread.
    var stereoAxes: [StereoAxis: (bearing: Double, level: Double)]? {
        location.stereoAxes
    }

    /// `false` while a check runs, or when the monitor does not run.
    var canCheckSide: Bool {
        isRunning && !isDemo && !isCheckingSide
    }

    /// Records in stereo for a short time and tells which channel the sound
    /// reached first. Stereo recording needs a different audio mode. In
    /// that mode the speaker cannot play the beacon and the levels are not
    /// comparable, so the normal work stops during the check.
    /// Call on the main thread. The result arrives on the main thread.
    func checkSide(axis: StereoAxis, completion: @escaping (StereoJudge.Side?, String) -> Void) {
        guard canCheckSide, engine.isRunning else {
            completion(nil, "not possible now")
            return
        }
        isCheckingSide = true
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
            guard let port = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
                  let source = port.dataSources?.first(where: { $0.orientation == .front && ($0.supportedPolarPatterns ?? []).contains(.stereo) }) else {
                throw NSError(domain: "DetectSound", code: 1, userInfo: [NSLocalizedDescriptionKey: "no stereo microphone"])
            }
            try source.setPreferredPolarPattern(.stereo)
            try port.setPreferredDataSource(source)
            try session.setPreferredInput(port)
            try session.setPreferredInputOrientation(axis == .long ? .landscapeLeft : .portrait)
        } catch {
            resumeAfterSideCheck()
            completion(nil, error.localizedDescription)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.modeSettle) { [weak self] in
            guard let self else { return }
            // A new engine reads the format of the microphone as it is now.
            let recorderEngine = AVAudioEngine()
            let input = recorderEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            do {
                guard format.channelCount >= 2, format.sampleRate > 0 else {
                    throw NSError(domain: "DetectSound", code: 2, userInfo: [NSLocalizedDescriptionKey: "the microphone gives \(format.channelCount) channel"])
                }
                let recorder = StereoRecorder(rate: format.sampleRate)
                input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                    recorder.append(buffer)
                }
                recorderEngine.prepare()
                try recorderEngine.start()
                self.stereoEngine = recorderEngine
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.sideCheckSeconds) { [weak self] in
                    guard let self else { return }
                    input.removeTap(onBus: 0)
                    recorderEngine.stop()
                    self.stereoEngine = nil
                    let judge = recorder.judge(skip: Self.sideCheckSkip)
                    self.resumeAfterSideCheck()
                    completion(judge.side, judge.note)
                }
            } catch {
                input.removeTap(onBus: 0)
                recorderEngine.stop()
                self.resumeAfterSideCheck()
                completion(nil, error.localizedDescription)
            }
        }
    }

    /// Returns to the normal audio mode and the microphone at the bottom.
    /// A new engine starts in the same way as at the start of the app.
    private func resumeAfterSideCheck() {
        guard isRunning else {
            isCheckingSide = false
            return
        }
        try? AVAudioSession.sharedInstance().setPreferredInputOrientation(.none)
        // The recordings before the check have a gap now.
        ring.reset()
        leftRing.reset()
        rightRing.reset()
        rawRing.reset()
        analyzer = nil
        analysisPosition = 0
        engine = AVAudioEngine()
        beaconPlayer = AVAudioPlayerNode()
        beaconBuffer = nil
        // The mode changes first. The engine starts after the audio system
        // finished the change.
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: Self.sessionMode, options: [.defaultToSpeaker, .mixWithOthers])
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.modeSettle) { [weak self] in
            guard let self else { return }
            self.isCheckingSide = false
            guard self.isRunning else { return }
            self.startEngine(isResume: true)
            if !self.engine.isRunning {
                print("[monitor] no return from the stereo check, the monitor starts again")
                self.stop()
                self.start()
            }
        }
    }
    #endif

    private func startClassifier(format: AVAudioFormat) throws {
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        try analyzer.add(request, withObserver: self)
        self.analyzer = analyzer
    }

    private static func copy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let source = buffer.floatChannelData, let target = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        for channel in 0..<Int(buffer.format.channelCount) {
            target[channel].update(from: source[channel], count: Int(buffer.frameLength))
        }
        return copy
    }

    /// Text about the audio input and output, for diagnosis.
    var audioDescription: String {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        let inputs = session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        let rate = Int(inputFormat?.sampleRate ?? 0)
        return String(format: "in=%@ %dHz out=%@ volume=%.2f %@", inputs, rate, outputs, session.outputVolume, microphoneNote)
    }

    /// Volume of the speaker from 0 to 1.
    var outputVolume: Double {
        Double(AVAudioSession.sharedInstance().outputVolume)
    }

    /// Samples per second of the beacon for the speaker.
    private static let beaconRate = 48_000.0

    private func prepareBeacon() {
        let sequence = Beacon.sequence(rate: Self.beaconRate, amplitude: 0.9)
        guard beaconBuffer == nil,
              let format = AVAudioFormat(standardFormatWithSampleRate: Self.beaconRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sequence.count)),
              let channels = buffer.floatChannelData else { return }
        oneChannelBuffers = [:]
        // 0 or 1 plays the beacon on one channel only. An iPhone has two
        // speakers, and one sound from two places has two arrival times.
        let only = UserDefaults.standard.object(forKey: "beaconChannel") as? Int
        for channel in 0..<2 {
            let isSilent = only != nil && only != channel && (only == 0 || only == 1)
            for (index, value) in sequence.enumerated() {
                channels[channel][index] = isSilent ? 0 : value
            }
        }
        buffer.frameLength = AVAudioFrameCount(sequence.count)
        engine.attach(beaconPlayer)
        engine.connect(beaconPlayer, to: engine.mainMixerNode, format: format)
        beaconBuffer = buffer
    }

    /// The beacon on one output channel, with silence on the other one.
    private func oneChannelBuffer(_ channel: Int) -> AVAudioPCMBuffer? {
        if let buffer = oneChannelBuffers[channel] { return buffer }
        let sequence = Beacon.sequence(rate: Self.beaconRate, amplitude: 0.9)
        guard let format = beaconBuffer?.format, channel >= 0, channel < Int(format.channelCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sequence.count)),
              let channels = buffer.floatChannelData else { return nil }
        for index in 0..<Int(format.channelCount) {
            for (frame, value) in sequence.enumerated() {
                channels[index][frame] = index == channel ? value : 0
            }
        }
        buffer.frameLength = AVAudioFrameCount(sequence.count)
        oneChannelBuffers[channel] = buffer
        return buffer
    }

    /// Starts the classifier again after it stopped, for example because
    /// the app was in the background. Call on the main thread.
    func resumeClassifier() {
        guard isRunning, analyzer == nil, let format = inputFormat else { return }
        classifierRestarts = 0
        try? startClassifier(format: format)
    }

    /// Plays the beacon for the clock synchronization. Returns `false` when
    /// the microphone does not run.
    ///
    /// - Parameter hostSeconds: Clock time at which the audio system starts
    ///   the beacon. The sound leaves the speaker a fixed time later.
    ///   - only: 0 or 1 plays the beacon on that output channel alone.
    func playBeacon(at hostSeconds: Double? = nil, isSweepTest: Bool = false, only: Int? = nil) -> Bool {
        guard engine.isRunning, let beaconBuffer else { return false }
        if !beaconPlayer.isPlaying { beaconPlayer.play() }
        let time = hostSeconds.map { AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: $0)) }
        let buffer = isSweepTest ? (sweepBuffer() ?? beaconBuffer) : (only.flatMap { oneChannelBuffer($0) } ?? beaconBuffer)
        beaconPlayer.scheduleBuffer(buffer, at: time, options: .interrupts)
        return true
    }

    /// A test: one quiet tone that rises from 16 kHz to 23 kHz in 0.6
    /// seconds. Most adults cannot hear it. The recording of it shows which
    /// frequencies the speaker can play.
    private func sweepBuffer() -> AVAudioPCMBuffer? {
        let rate = Self.beaconRate
        let count = Int(0.6 * rate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channels = buffer.floatChannelData else { return nil }
        var phase = 0.0
        for index in 0..<count {
            let part = Double(index) / Double(count)
            phase += 2 * Double.pi * (16_000 + 7_000 * part) / rate
            let edge = min(1, Double(min(index, count - 1 - index)) / 480)
            let value = Float(0.3 * edge * sin(phase))
            channels[0][index] = value
            channels[1][index] = value
        }
        buffer.frameLength = AVAudioFrameCount(count)
        return buffer
    }

    /// Makes the compass of this device agree with the compass of the other
    /// device. Both devices must point the same way at this time.
    /// Returns the new correction in degrees, or `nil` without a compass value.
    @discardableResult
    func calibrateHeading(to reference: Double) -> Double? {
        guard let rawHeading else { return nil }
        let offset = Self.wrap(reference - rawHeading)
        headingOffset = offset > 180 ? offset - 360 : offset
        UserDefaults.standard.set(headingOffset, forKey: "headingCorrection")
        heading = Self.wrap(rawHeading + headingOffset)
        return headingOffset
    }

    private static func wrap(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    func setPairEstimate(_ estimate: PairEstimate) {
        pairBlips.append(estimate)
        if pairBlips.count > Self.maxPairBlips { pairBlips.removeFirst() }
        tellDirection()
    }

    // MARK: - Direction of an alert

    /// Seconds before an alert in which a measured sound belongs to it. The
    /// direction of a sound can come before its name.
    private static let alertLead = 3.0
    /// Decibels. A sound that is not marked as abnormal counts for an alert
    /// when its level is at most this far below the level of the alert. The
    /// iPhone alone does not mark its sounds.
    private static let alertLevelGap = 10.0
    /// Seconds after an alert in which a new direction still goes to the
    /// user. The alert screen stays for the same time.
    private static let directionWait = 10.0
    /// Degrees from straight ahead or straight behind in which a sound has
    /// no left or right for the haptics. The words use the same limit.
    private static let noSide = 30.0

    /// The newest measured direction of the sound of an alert.
    static func estimate(for alert: SoundAlert, in blips: [PairEstimate]) -> PairEstimate? {
        blips.last {
            $0.date.timeIntervalSince(alert.date) >= -alertLead && ($0.isAnomalous || $0.level >= alert.level - alertLevelGap)
        }
    }

    /// The newest alert, while its direction can still go to the user.
    private var directionAlert: SoundAlert?
    /// The side that the watch already tapped for that alert.
    private var toldDirection: String?
    /// How much the notification of the iPhone already told for that alert:
    /// -1 nothing, 0 two places, 1 a likely place, 2 one place.
    private var toldRank = -1
    /// The same count for the direction that the alert keeps in `history`.
    private var keptRank = -1

    /// Tells the direction of the newest alert in a way that needs no look
    /// at the screen: taps on the watch, the text of the notification on the
    /// iPhone. Runs after each alert and each new estimate.
    private func tellDirection() {
        guard let alert = directionAlert, Date().timeIntervalSince(alert.date) <= Self.directionWait,
              let heading, let estimate = Self.estimate(for: alert, in: pairBlips) else { return }
        let direction = RadarView.direction(of: estimate, heading: heading)
        // The record of the alert keeps the direction that tells the most:
        // one place after two, or a sure place after a likely one.
        let rank = direction.bearings.count == 2 ? 0 : direction.mirror != nil ? 1 : 2
        if rank > keptRank, let index = history.firstIndex(where: { $0.id == alert.id }) {
            keptRank = rank
            history[index].direction = AlertDirection(turns: direction.bearings.map { $0 - heading },
                                                      mirror: direction.mirror.map { $0 - heading })
            saveHistory()
        }
        #if os(watchOS)
        // A side only when each place of the sound is on that side.
        let sides = Set(direction.bearings.map { bearing -> String in
            let angle = (bearing - heading).truncatingRemainder(dividingBy: 360)
            let turn = (angle + 540).truncatingRemainder(dividingBy: 360) - 180
            if abs(turn) < Self.noSide || abs(turn) > 180 - Self.noSide { return "none" }
            return turn < 0 ? "left" : "right"
        })
        guard sides.count == 1, let side = sides.first, side != "none", toldDirection == nil else { return }
        toldDirection = side
        print("[alert] direction haptic: \(side) (\(direction.words))")
        // After the taps of the alert itself: one tap for the left, two for the right.
        let device = WKInterfaceDevice.current()
        let start = alert.isUrgent ? 2.4 : 1.2
        for step in 0..<(side == "left" ? 1 : 2) {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, start - Date().timeIntervalSince(alert.date)) + 0.5 * Double(step)) {
                device.play(.start)
            }
        }
        #else
        // A second text only when it tells more: one place after two, or a
        // sure place after a likely one. So the text does not change with
        // each sound.
        guard rank > toldRank else { return }
        toldRank = rank
        print("[alert] direction for the notification: \(direction.words)")
        notifyInBackground(alert, direction: direction.words, isUpdate: true)
        #endif
    }

    /// Estimated sound pressure level of the samples in decibels.
    static func decibels(of samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        let rms = (sum / Float(samples.count)).squareRoot()
        let dbfs = 20 * log10(Double(max(rms, 1e-7)))
        return min(max(dbfs + calibrationOffset, 0), 130)
    }

    // MARK: - Detection

    private func ingest(level: Double) {
        guard isRunning else { return }
        let result = detector.process(level)
        self.level = level
        baseline = result.baseline
        isAnomalous = result.isAnomalous
        updateDirection(level: level, isAnomalous: result.isAnomalous)
        pair?.soundTick(level: level, isAnomalous: result.isAnomalous)
        let now = Date()
        if pairBlips.contains(where: { now.timeIntervalSince($0.date) > Self.pairEstimateAge }) {
            pairBlips.removeAll { now.timeIntervalSince($0.date) > Self.pairEstimateAge }
        }
        if result.didTrigger {
            let isDanger = level >= detector.config.dangerLevel
            raise(
                key: "spike",
                title: isDanger ? DangerSound.loudTitle : DangerSound.spike.title,
                symbol: "waveform.badge.exclamationmark",
                isUrgent: isDanger
            )
        }
    }

    /// Records the abnormal sound against the compass heading and updates the
    /// estimated place of the source. Normal sound is not recorded, because a
    /// mix of quiet and loud headings would look like a direction.
    private func updateDirection(level: Double, isAnomalous: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        if isAnomalous {
            if now - lastAnomalyTime > Self.directionGap {
                direction.reset()
                lastSound = nil
            }
            lastAnomalyTime = now
            if let heading {
                direction.add(heading: heading, level: level, time: now)
            }
        }
        guard now - lastAnomalyTime <= Self.directionGap else {
            if source != nil || directionBins.contains(where: { $0 != nil }) {
                direction.reset()
                directionBins = direction.snapshot(now: now)
                source = nil
            }
            return
        }
        directionBins = direction.snapshot(now: now)
        guard let estimate = direction.estimate(now: now) else {
            source = nil
            return
        }
        let reference = lastSound?.referenceLevel ?? Self.defaultReferenceLevel
        let distance = min(max(pow(10, (reference - estimate.peakLevel) / 20), 1), 500)
        source = SourceEstimate(title: lastSound?.title ?? String(localized: "큰 소리"), bearing: estimate.bearing, distance: distance)
    }

    private func handleClassification(_ sound: DangerSound, confidence: Double) {
        guard isRunning else { return }
        let needed = isAnomalous ? Self.weakConfidence : Self.strongConfidence
        guard confidence >= needed else { return }
        raise(key: sound.key, title: sound.title, symbol: sound.symbol, isUrgent: sound.isUrgent)
    }

    private func raise(key: String, title: String, symbol: String, isUrgent: Bool) {
        // The user can turn the alert for each sound off. A very loud sound
        // (the urgent form of the sound without a name) always gets its alert.
        guard DangerSound.isOn(key) || (key == DangerSound.spike.key && isUrgent) else { return }
        let now = Date()
        if let last = lastAlertDates[key], now.timeIntervalSince(last) < Self.cooldown { return }
        lastAlertDates[key] = now

        // A named sound is more useful than "loud sound", so it replaces a
        // spike alert that is on the screen. A spike does not replace a named sound.
        if key == "spike", let current = activeAlert, now.timeIntervalSince(current.date) < Self.cooldown {
            return
        }

        if key != "spike" || lastSound == nil {
            lastSound = (title, Self.referenceLevels[key] ?? Self.defaultReferenceLevel)
        }
        let alert = SoundAlert(
            date: now, title: title, symbol: symbol, level: level, isUrgent: isUrgent,
            coordinate: currentCoordinate(), key: key
        )
        history.insert(alert, at: 0)
        if history.count > Self.historyLimit { history.removeLast() }
        saveHistory()
        activeAlert = alert
        if CostTest.isOn { CostTest.shared.alertRaised(key: key) }
        playHaptics(isUrgent: isUrgent)
        #if os(iOS)
        notifyInBackground(alert, direction: nil, isUpdate: false)
        #endif
        directionAlert = alert
        toldDirection = nil
        toldRank = -1
        keptRank = -1
        tellDirection()

        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if self?.activeAlert?.id == alert.id { self?.activeAlert = nil }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    // MARK: - Saved history

    /// The number of alerts that the history keeps.
    private static let historyLimit = 30

    /// One alert in the form of the file.
    private struct SavedAlert: Codable {
        let id: UUID
        let date: Date
        let title: String
        let symbol: String
        let level: Double
        let isUrgent: Bool
        let latitude: Double?
        let longitude: Double?
        /// `DangerSound.key`. The name of the alert comes from it.
        let key: String?
        let turns: [Double]?
        let mirror: Double?
    }

    /// The file of the history in the folder of the app. The demo has its
    /// own file, so its alerts do not go into the real history.
    private static var historyFile: URL? {
        let isDemo = UserDefaults.standard.bool(forKey: "demo")
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(isDemo ? "alert-history-demo.json" : "alert-history.json")
    }

    /// The history from the last run of the app. Empty when there is no
    /// file or the file has a different form.
    private static func savedHistory() -> [SoundAlert] {
        guard let file = historyFile, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([SavedAlert].self, from: data) else { return [] }
        return saved.prefix(historyLimit).map { item in
            var coordinate: CLLocationCoordinate2D?
            if let latitude = item.latitude, let longitude = item.longitude {
                coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            }
            var direction: AlertDirection?
            if let turns = item.turns {
                direction = AlertDirection(turns: turns, mirror: item.mirror)
            }
            // The name in the language of now. The saved name is for a key
            // that this version does not know.
            let title = item.key.flatMap { DangerSound.title(forKey: $0, isUrgent: item.isUrgent) } ?? item.title
            return SoundAlert(id: item.id, date: item.date, title: title, symbol: item.symbol, level: item.level,
                              isUrgent: item.isUrgent, coordinate: coordinate, direction: direction, key: item.key)
        }
    }

    /// Writes the history after each change: a new alert, or the direction
    /// of the newest one.
    private func saveHistory() {
        guard let file = Self.historyFile else { return }
        let saved = history.map {
            SavedAlert(id: $0.id, date: $0.date, title: $0.title, symbol: $0.symbol, level: $0.level, isUrgent: $0.isUrgent,
                       latitude: $0.coordinate?.latitude, longitude: $0.coordinate?.longitude,
                       key: $0.key, turns: $0.direction?.turns, mirror: $0.direction?.mirror)
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        } catch {
            print("[alert] the history was not saved: \(error.localizedDescription)")
        }
    }

    /// Deletes each alert of the history and the file. The alert on the
    /// screen stays until its time ends.
    func clearHistory() {
        history = []
        guard let file = Self.historyFile, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            print("[alert] the history file was not deleted: \(error.localizedDescription)")
            saveHistory()
        }
    }

    private func currentCoordinate() -> CLLocationCoordinate2D? {
        guard isDemo else { return location.last }
        // The demo moves a short distance between alerts, so the pins do not overlap.
        let step = Double(history.count) * 0.0015
        return CLLocationCoordinate2D(
            latitude: Self.demoCoordinate.latitude + step,
            longitude: Self.demoCoordinate.longitude + step
        )
    }

    #if os(watchOS)
    private func playHaptics(isUrgent: Bool) {
        let device = WKInterfaceDevice.current()
        device.play(.notification)
        guard isUrgent else { return }
        for step in 1...2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 * Double(step)) {
                device.play(.notification)
            }
        }
    }
    #else
    private func playHaptics(isUrgent: Bool) {
        UINotificationFeedbackGenerator().notificationOccurred(isUrgent ? .error : .warning)
    }

    /// The alert screen is not visible in the background, so a notification
    /// tells the user. The notification also appears on a paired watch.
    /// - Parameters:
    ///   - direction: Words for the direction, relative to the top end of
    ///     the iPhone. `nil` before it is known.
    ///   - isUpdate: `true` when the direction comes after the first
    ///     notification. The request has the same identifier, so it takes
    ///     the place of the first one. It plays no second sound.
    private func notifyInBackground(_ alert: SoundAlert, direction: String?, isUpdate: Bool) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = String(localized: "\(Int(alert.level.rounded())) dB의 소리를 감지했습니다.")
            + (direction.map { String(localized: " 방향: \($0) (iPhone 위쪽 끝 기준)") } ?? "")
        if !isUpdate { content.sound = .default }
        let request = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
    #endif

    // MARK: - Demo

    /// Plays a fixed scenario without the microphone. Start the app with the
    /// launch argument `-demo YES` to use it.
    private func startDemo() {
        isRunning = true
        var tick = 0
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            tick += 1
            let seconds = Double(tick) / 10
            // The wearer turns at 30 degrees per second. The source is at 70 degrees,
            // and the body of the wearer changes its level by up to 5 dB.
            let heading = Double(tick * 3 % 360)
            self.heading = heading
            let shadow = 5 * cos((heading - 70) * .pi / 180)
            var level = 46 + Double.random(in: -2...2)
            if (7..<10).contains(seconds) { level = 84 + shadow + Double.random(in: -2...2) }
            if (18..<45).contains(seconds) { level = 80 + shadow + Double.random(in: -2...2) }
            self.ingest(level: level)
            // From 24 s the demo shows the two devices linked. The bearing from
            // them has two mirror values until the turn of the body picks one.
            if tick == 240 { self.pair?.setDemoSynced() }
            if tick >= 240, tick % 15 == 0, (18..<45).contains(seconds) {
                let mirror = self.source == nil ? [70.0, 290.0] : [70.0]
                self.setPairEstimate(PairEstimate(bearings: mirror, date: Date(), level: level, isAnomalous: true, distance: 1.3))
            }
            // Quiet sounds from other directions, as the two devices find them.
            if tick >= 240, tick % 15 == 7 {
                let bearing = Double((tick * 37) % 360)
                var quiet = PairEstimate(bearings: [bearing, 360 - bearing], date: Date(), level: 48 + Double(tick % 9), isAnomalous: false, distance: tick % 4 == 0 ? nil : 0.4 + Double(tick % 11) * 0.2)
                // Each second sound without a distance is near one device,
                // as in the mode without beacons: first the watch, then the iPhone.
                if quiet.distance == nil, (tick / 60) % 2 == 0 { quiet.near = (tick / 120) % 2 == 0 ? .watch : .phone }
                // The other sounds without a distance are from the iPhone
                // alone, one of them with a likely side.
                if quiet.distance == nil, quiet.near == nil {
                    quiet.isPhoneOnly = true
                    if (tick / 60) % 4 == 1 {
                        quiet = PairEstimate(bearings: [bearing], mirror: 360 - bearing, date: Date(), level: quiet.level, isAnomalous: false, distance: nil, isPhoneOnly: true)
                    }
                }
                self.setPairEstimate(quiet)
            }
            if tick == 190, let siren = DangerSound.match("siren") {
                self.handleClassification(siren, confidence: 0.9)
            }
        }
    }
}

extension SoundMonitor: SNResultsObserving {
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        // Classifications are sorted by confidence. Use the first danger sound.
        for classification in result.classifications.prefix(5) {
            guard let sound = DangerSound.match(classification.identifier) else { continue }
            let confidence = classification.confidence
            DispatchQueue.main.async {
                self.handleClassification(sound, confidence: confidence)
            }
            return
        }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        // The classifier stops after an error. Start a new one. The detection
        // of loud sounds does not depend on the classifier and continues.
        DispatchQueue.main.async {
            self.analyzer = nil
            guard self.isRunning, let format = self.inputFormat else { return }
            let failure = error as NSError
            print("[monitor] classifier failed: \(failure.domain) \(failure.code) \(failure.localizedDescription), restart \(self.classifierRestarts + 1)")
            // The wait becomes longer after each failure: 1, 2, 4 ... 30 s.
            let wait = min(pow(2, Double(self.classifierRestarts)), Self.maxClassifierWait)
            self.classifierRestarts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                guard self.isRunning, self.analyzer == nil else { return }
                try? self.startClassifier(format: format)
            }
        }
    }
}
