import Foundation
import WatchConnectivity
#if os(watchOS)
import WatchKit
#endif

/// Bearing of the sound source from the two microphones (iPhone and watch).
struct PairEstimate {
    /// Compass bearings in degrees. Two values when the side of the axis is
    /// not known, one value when it is.
    let bearings: [Double]
    /// The mirror image of the one bearing, when that bearing is only the
    /// more likely of the two. `nil` when the bearing is sure.
    var mirror: Double? = nil
    let date: Date
    /// Level of the sound in decibels.
    let level: Double
    /// `false` for an everyday sound, `true` for an abnormal sound.
    let isAnomalous: Bool
    /// Distance of the source in meters, from the difference of its levels
    /// at the two devices. `nil` when the source is too far for that.
    let distance: Double?
    /// Compass bearing from the iPhone to the watch that gave the bearings.
    /// `nil` for an estimate without it.
    var axisBearing: Double? = nil
    /// The device that the source is near, in the mode without beacons.
    /// `nil` for a source that is not near, or not known to be.
    var near: NearJudge.Side? = nil
    /// `true` when the iPhone alone measured the bearings: the watch did
    /// not hear the sound well enough, or it moved.
    var isPhoneOnly = false
}

/// Connects the watch and the iPhone, keeps their clocks synchronized, and
/// finds the bearing of a sound from the difference of its arrival times.
///
/// The watch starts every exchange. A message from the watch reaches the
/// iPhone app while it runs in the background, but the opposite direction
/// needs the watch app on the screen.
///
/// Messages from the watch:
/// - `ping`: clock exchange with four timestamps. The iPhone then plays the beacon.
/// - `beacon`: the times when the watch heard the chirps of the beacon, one
///   for each band that it found.
/// - `event`: a short piece of sound with its start time. Abnormal sounds
///   and quiet everyday sounds both travel this way.
final class PairLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var status = String(localized: "연결 안 됨")
    @Published private(set) var isSynced = false
    /// The time of the newest sign that the two devices work together in
    /// the mode without beacons: a sound that both heard, or a reply.
    @Published private(set) var linkDate: Date?
    /// `true` when the radar can show the two devices together. With
    /// beacons this needs the clocks. Without them it needs a fresh sign.
    var isLinked: Bool {
        isSynced || (SoundMonitor.isBeaconless && (linkDate.map { Date().timeIntervalSince($0) < 30 } ?? false))
    }
    @Published private(set) var driftPPM: Double?
    /// The volume of the iPhone is zero, so the beacon makes no sound.
    @Published private(set) var isMuted = false
    /// Result of the last compass calibration, for the settings of the iPhone.
    @Published private(set) var compassNote = ""

    /// Recent steps of the synchronization, newest first, for diagnosis.
    @Published private(set) var events: [String] = []
    /// The place of the watch as the iPhone sees it, from the moves of both
    /// devices and the distance between them. `nil` before the first value.
    @Published private(set) var peer: PairTracker.Place?
    /// The progress of the place calculation from sounds, in the mode
    /// without beacons. `nil` before the first sound.
    @Published private(set) var place: WatchPlace.State?
    /// Degrees. With a smaller spread the tracked place is sure enough.
    static let sureSpread = 25.0
    /// `true` when the place of the watch is not set by hand.
    static var isAngleAutomatic: Bool {
        guard let value = UserDefaults.standard.object(forKey: "pairAngle") as? Double else { return true }
        return abs(value) > 180
    }

    /// Measures the distance between the devices with their UWB chips.
    let ranger = UWBRanger()

    private unowned let monitor: SoundMonitor
    private let work = DispatchQueue(label: "DetectSound.pair")

    /// Lowest `Beacon.Detection.ratio` that counts as the beacon.
    private static let minBeaconRatio = 8.0
    /// A lower ratio also counts when a second band is at the right distance
    /// in time, because sound without the beacon does not keep that distance.
    private static let minPairedRatio = 5.0
    /// The test of the search for the beacon, see `BeaconDump`.
    private let dump = BeaconDump()
    /// Volume of the iPhone below which the beacon makes no sound.
    private static let mutedVolume = 0.05
    /// Lowest score of `PairMath.findWeighted` between the two recordings of
    /// one sound. Unrelated sound scores below 0.1.
    private static let minEventScore = 0.12
    /// Two sounds without a common source pass this value less than one
    /// time in 100.
    private static let minEventContrast = 1.8
    /// The lower limit for a sound that repeats the time difference of the
    /// sound before it.
    private static let minRepeatContrast = 1.4
    /// Length of the sound piece that the watch sends (0.4 s). A longer piece
    /// gives a steadier result for music.
    private static let snippetCount = 6_400
    /// The coarse and the fine offset must agree within this many seconds.
    private static let coarseTolerance = 0.3
    /// Seconds from the beacon of the iPhone to the beacon of the watch.
    static let watchBeaconDelay = 0.40
    /// Seconds. The tracker of the place takes a beacon when its clock
    /// offset is this near to the offset that the clock tracker expects.
    static let trackerClockLimit = 0.0004
    /// Degrees. How exactly the user holds the forearm along the iPhone for
    /// the alignment, with the error of the compass of the iPhone.
    static let alignError = 15.0
    /// Meters from the speaker of a device to its own microphone, the mean
    /// of the two devices.
    private static let selfDistance = 0.025

    // Settings. The iPhone app changes them.
    /// Distance between the iPhone and the watch in meters: the newest UWB
    /// measurement, or the value from the settings when UWB gives none.
    static var distance: Double {
        if let acoustic = acousticDistance() { return acoustic }
        guard let uwb = UWBRanger.freshDistance() else { return fallbackDistance }
        // UWB measures between the antennas. The last difference to the
        // distance from sound stays right while the devices lie the same way.
        acousticLock.lock()
        defer { acousticLock.unlock() }
        if let difference, SoundMonitor.now() - difference.time <= 60 {
            return max(uwb + difference.value, 0.05)
        }
        return uwb
    }
    /// Distance from sound minus distance from UWB, at the newest result.
    private static var difference: (value: Double, time: Double)?

    private static let acousticLock = NSLock()
    private static var acoustic: (value: Double, time: Double)?
    /// The distance between the microphones from the beacons of both
    /// devices, or `nil` when the newest value is older than 4 seconds. The
    /// sound of a source goes between the microphones, so this distance fits
    /// the time difference better than the distance between the UWB antennas.
    static func acousticDistance() -> Double? {
        acousticLock.lock()
        defer { acousticLock.unlock() }
        guard let acoustic, SoundMonitor.now() - acoustic.time <= 4 else { return nil }
        return acoustic.value
    }

    static func setAcousticDistance(_ value: Double) {
        let uwb = UWBRanger.freshDistance()
        acousticLock.lock()
        acoustic = (value, SoundMonitor.now())
        if let uwb { difference = (value - uwb, SoundMonitor.now()) }
        acousticLock.unlock()
    }
    static var fallbackDistance: Double {
        let value = UserDefaults.standard.double(forKey: "pairDistance")
        return value > 0 ? value : 0.7
    }
    /// Direction from the iPhone to the watch, in degrees clockwise from the
    /// direction that the wearer faces. -90 is a watch to the left of the iPhone.
    static var watchAngle: Double {
        if let value = UserDefaults.standard.object(forKey: "pairAngle") as? Double, abs(value) <= 180 {
            return value
        }
        return wristAngle
    }
    /// Value of the setting `pairAngle` that means "use the wrist".
    static let automaticAngle = 999.0
    /// The side of the wrist that wears the watch, from the settings of the
    /// watch: -90 for the left wrist, 90 for the right wrist. The iPhone
    /// learns the value from the watch.
    static var wristAngle: Double {
        #if os(watchOS)
        return WKInterfaceDevice.current().wristLocation == .right ? 90 : -90
        #else
        return UserDefaults.standard.object(forKey: "wristAngle") as? Double ?? -90
        #endif
    }
    /// The watch keeps a workout session, so it stays connected with the
    /// wrist down. A setting on the iPhone.
    static var isKeepAliveEnabled: Bool {
        UserDefaults.standard.object(forKey: "keepAlive") as? Bool ?? true
    }

    static var isBeaconEnabled: Bool {
        // Without beacons (`-beaconless YES`) no device plays one.
        !SoundMonitor.isBeaconless && (UserDefaults.standard.object(forKey: "beaconEnabled") as? Bool ?? true)
    }

    init(monitor: SoundMonitor) {
        self.monitor = monitor
        super.init()
        monitor.pair = self
        ranger.onLog = { [weak self] text, isFrequent in self?.log(text, isFrequent: isFrequent) }
        Barometer.shared.onLog = { [weak self] text in self?.log(text) }
        Barometer.shared.start()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            self.status = activationState == .activated ? String(localized: "연결 준비됨") : String(localized: "연결 안 됨")
        }
        logSessionState(session, reason: "activation \(activationState.rawValue) \(error?.localizedDescription ?? "")")
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        logSessionState(session, reason: "reachability changed")
        #if os(watchOS)
        // Do not wait for the timer when the iPhone becomes reachable.
        if session.isReachable {
            DispatchQueue.main.async {
                if self.timer != nil { self.ping() }
            }
        }
        #endif
    }

    private func logSessionState(_ session: WCSession, reason: String) {
        #if os(watchOS)
        log("\(reason): reachable=\(session.isReachable) companionInstalled=\(session.isCompanionAppInstalled)")
        #else
        log("\(reason): reachable=\(session.isReachable) paired=\(session.isPaired) watchAppInstalled=\(session.isWatchAppInstalled)")
        #endif
    }

    /// Records one step of the synchronization. The text also goes to the
    /// console of the debugger.
    ///
    /// - Parameter isFrequent: A line that comes about once per second. It
    ///   goes to the console only, so it does not fill the record on the screen.
    private func log(_ text: String, isFrequent: Bool = false) {
        fputs("[pair] \(text)\n", stderr)
        guard !isFrequent else { return }
        DispatchQueue.main.async {
            self.events.insert(text, at: 0)
            if self.events.count > 12 { self.events.removeLast() }
        }
    }

    /// Starts one exchange now, outside the regular schedule. The schedule
    /// does not change. The app calls this when it comes to the screen and
    /// when the user turns the beacon on.
    func syncNow() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        #if os(watchOS)
        if timer != nil { ping() }
        #else
        // Only the watch can start an exchange, so ask it to.
        guard session.isReachable else { return }
        session.sendMessage(["type": "kick"], replyHandler: nil, errorHandler: nil)
        #endif
    }

    /// Shows the linked state without a second device, for the demo scenario.
    func setDemoSynced() {
        isSynced = true
        status = String(localized: "데모: 두 기기 연동됨")
    }

    /// Searches a recording for the chirp of each band. Returns the bands
    /// that it found, with the position in samples and the ratio of each, and
    /// a text with the ratio of every band for diagnosis.
    private static func search(_ samples: [Float], rate: Double) -> (bands: [Int], positions: [Double], ratios: [Double], report: String) {
        var bands: [Int] = []
        var positions: [Double] = []
        var ratios: [Double] = []
        var parts: [String] = []
        var hits: [Int: Beacon.Detection] = [:]
        for (index, beacon) in Beacon.all.enumerated() {
            guard let hit = beacon.detect(in: samples, rate: rate) else {
                parts.append("\(beacon.name): not possible at \(Int(rate)) Hz")
                continue
            }
            parts.append(String(format: "%@: ratio %.1f at %.1f ms (other %.1f at %.1f)", index == 0 ? "up" : "down", hit.ratio, hit.position / rate * 1000,
                                hit.otherRatio, hit.otherPosition / rate * 1000))
            hits[index] = hit
        }
        for (index, hit) in hits.sorted(by: { $0.key < $1.key }) {
            let hasPartner = hits.contains { other, otherHit in
                guard other != index, otherHit.ratio >= minPairedRatio else { return false }
                let expected = Double(other - index) * Beacon.spacing * rate
                return abs(otherHit.position - hit.position - expected) <= 0.001 * rate
            }
            guard hit.ratio >= minBeaconRatio || (hit.ratio >= minPairedRatio && hasPartner) else { continue }
            bands.append(index)
            positions.append(hit.position)
            ratios.append(hit.ratio)
        }
        return (bands, positions, ratios, parts.joined(separator: "; "))
    }

    // Sound pieces travel as 16-bit samples, scaled to the loudest sample.
    private static func encode(_ samples: [Float]) -> Data {
        let peak = max(samples.map { abs($0) }.max() ?? 0, 1e-9)
        let scaled = samples.map { Int16(($0 / peak * 32_000).rounded()) }
        return scaled.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    private static func decode(_ data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / 32_000 }
        }
    }

    #if os(watchOS)

    // MARK: - Watch

    private var coarse = CoarseClockFilter()
    private var timer: Timer?
    private var ticks = 0
    private var wasReachable = true
    private var lastPingTime = -Double.infinity
    /// The iPhone has the beacon turned off, so fast exchanges do not help.
    private var isBeaconOff = false
    /// Number that the iPhone made when its app started.
    private var phoneRun = 0
    private var lastEventTime = -Double.infinity
    private let keepAlive = KeepAlive()
    /// The time when the watch asked its speaker to play each beacon. Used
    /// on the work queue.
    private var ownEmissions: [Int: Double] = [:]
    private var lastReplyTime = -Double.infinity
    /// Seconds without a reply from the iPhone after which the clocks count
    /// as not synchronized.
    private static let syncHold = 10.0
    /// Seconds without a reply after which the workout session ends, so a
    /// watch far from the iPhone does not use its battery for nothing.
    private static let keepAliveHold = 300.0
    /// Seconds between exchanges before the clocks are synchronized. The
    /// first beacon then comes at once when the iPhone becomes reachable.
    private static let fastInterval = 1.0
    /// Exchanges are this many times less frequent while the iPhone has the
    /// beacon turned off.
    private static let slowFactor = 5

    func monitorDidStart() {
        coarse = CoarseClockFilter()
        keepAlive.onLog = { [weak self] text in self?.log(text) }
        ranger.prepare()
        timer?.invalidate()
        ticks = 0
        timer = Timer.scheduledTimer(withTimeInterval: Self.fastInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            if !self.isBeaconOff || self.ticks % Self.slowFactor == 0 { self.ping() }
        }
        ping()
    }

    func monitorDidStop() {
        timer?.invalidate()
        timer = nil
        isSynced = false
        ranger.stop()
        keepAlive.stop()
    }

    private func ping() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            // A short gap, for example when the wrist goes down, keeps the
            // state. The clocks do not change in that time.
            let silence = SoundMonitor.now() - lastReplyTime
            if silence > Self.syncHold {
                status = String(localized: "iPhone에 연결되지 않음")
                isSynced = false
            }
            if silence > Self.keepAliveHold { keepAlive.stop() }
            // The fast exchange would fill the record with the same line.
            if wasReachable {
                log("ping skipped: activated=\(session.activationState == .activated) reachable=\(session.isReachable)")
            }
            wasReachable = false
            return
        }
        wasReachable = true
        let t1 = SoundMonitor.now()
        // Two exchanges at almost the same time would mix their beacons.
        guard t1 - lastPingTime >= 0.7 else { return }
        lastPingTime = t1
        var message: [String: Any] = ["type": "ping", "t1": t1, "wrist": Self.wristAngle]
        if let token = ranger.tokenData { message["ni"] = token }
        session.sendMessage(message, replyHandler: { [weak self] reply in
            let t4 = SoundMonitor.now()
            guard let self, let t2 = reply["t2"] as? Double, let t3 = reply["t3"] as? Double else { return }
            DispatchQueue.main.async {
                if let token = reply["ni"] as? Data { self.ranger.setPeer(token) }
                let sample = self.coarse.add(t1: t1, t2: t2, t3: t3, t4: t4)
                self.apply(reply)
                self.isBeaconOff = reply["beaconID"] == nil
                self.phoneRun = reply["run"] as? Int ?? 0
                self.lastReplyTime = t4
                if reply["keepAlive"] as? Bool ?? false { self.keepAlive.start() } else { self.keepAlive.stop() }
                // App state: 0 active, 1 inactive (wrist down), 2 background.
                self.log(String(format: "ping reply: delay %.0f ms, beacon %@, app state %d, keep alive %@", sample.delay * 1000, "\(reply["beaconID"] ?? "none")",
                                WKApplication.shared().applicationState.rawValue, self.keepAlive.isActive ? "on" : "off"), isFrequent: true)
                guard let id = reply["beaconID"] as? Int, let offset = self.coarse.best?.offset else { return }
                // The iPhone plays the beacon right after its reply. Wait until
                // the sound is in the ring, then search around the expected time.
                let expected = t3 - offset
                // The watch plays its own beacon after the beacon of the
                // iPhone. With both beacons the result does not depend on
                // the distance between the devices.
                if self.monitor.canPlayBeacon {
                    // The audio system starts the beacon at an exact time.
                    let scheduled = max(expected + Self.watchBeaconDelay, SoundMonitor.now() + 0.03)
                    if self.monitor.playBeacon(at: scheduled) {
                        self.work.async {
                            self.ownEmissions[id] = scheduled
                            self.ownEmissions = self.ownEmissions.filter { $0.key > id - 10 }
                        }
                    }
                }
                self.work.asyncAfter(deadline: .now() + 1.0) {
                    self.findBeacon(id: id, expected: expected, coarseOffset: offset)
                }
            }
        }, errorHandler: { [weak self] error in
            self?.log("ping failed: \(error.localizedDescription)")
            DispatchQueue.main.async {
                self?.status = String(localized: "iPhone 응답 없음")
                self?.isSynced = false
            }
        })
    }

    private func findBeacon(id: Int, expected: Double, coarseOffset: Double) {
        // The window ends before the beacon of the watch starts.
        guard let window = monitor.rawRing.read(from: expected - 0.05, seconds: 0.05 + Self.watchBeaconDelay - 0.02) else {
            log("beacon \(id): the ring does not hold the search window")
            return
        }
        let found = Self.search(window.samples, rate: window.rate)
        log("beacon \(id): watch \(found.report), \(monitor.audioDescription)", isFrequent: true)
        if BeaconDump.isOn, let piece = monitor.rawRing.read(from: expected - 0.1, seconds: BeaconDump.seconds) {
            // The beacon of the iPhone is expected 0.1 s after the start,
            // and the beacon of the watch `own` seconds after the start.
            let moves = monitor.moveStatus
            dump.add(id: id, piece: piece, notes: String(format: "expected=%.6f own=%.6f moving=%.3f offset=%.6f", expected,
                                                         (ownEmissions[id] ?? 0) - piece.start, moves.movingSince ?? 0, coarseOffset))
        }
        // The best matches of each chirp, as a row of times on the clock
        // of the watch and levels. The iPhone knows when it played the
        // chirp, so it can take the match of the direct sound also when
        // the search above did not trust any match.
        let matches: [[Double]] = Beacon.all.map { beacon in
            (beacon.peaks(in: window.samples, rate: window.rate) ?? []).flatMap { [window.start + $0.position / window.rate, $0.level] }
        }
        guard !found.bands.isEmpty || matches.contains(where: { !$0.isEmpty }) else { return }
        var message: [String: Any] = [
            "type": "beacon", "id": id, "coarse": coarseOffset, "run": phoneRun,
            "bands": found.bands,
            "tw": found.positions.map { window.start + $0 / window.rate },
            "ratios": found.ratios,
            "peaks": matches,
        ]
        // The steps of the clock time of the recording, for the log of the iPhone.
        let ring = monitor.rawRing.takeSteps()
        message["ringSteps"] = ring.steps.flatMap { [$0.time - expected, $0.seconds] }
        message["ringState"] = [Double(ring.buffers), ring.typical, ring.largest]
        // The air pressure at the watch, for the height above the iPhone.
        if let pressure = Barometer.shared.latest {
            message["pressure"] = pressure.sample.pascals
            message["pressureAge"] = SoundMonitor.now() - pressure.sample.time
            message["pressureCount"] = pressure.count
        }
        // The tracker of the place must know which moves of the watch
        // belong before this report.
        let moves = monitor.moveStatus
        message["moves"] = moves.count
        if let since = moves.movingSince { message["moving"] = since }
        // The beacon of the watch in the recording of the watch. The watch
        // removes a part of its own sound from the microphone, so this
        // result is not always clean. The iPhone uses the start time and
        // the typical delay from the start to the microphone.
        if let scheduled = ownEmissions[id] {
            message["ownStart"] = scheduled
            if let own = monitor.rawRing.read(from: scheduled - 0.02, seconds: 0.16 + Beacon.sequenceDuration) {
                let ownFound = Self.search(own.samples, rate: own.rate)
                log("beacon \(id): watch hears itself \(ownFound.report)", isFrequent: true)
                message["ownBands"] = ownFound.bands
                message["ownTimes"] = ownFound.positions.map { own.start + $0 / own.rate }
            }
        }
        // The iPhone is often not reachable any more at this time, for
        // example after the wrist went down. A queued transfer still arrives.
        let session = WCSession.default
        guard session.isReachable else {
            session.transferUserInfo(message)
            return
        }
        session.sendMessage(message, replyHandler: { [weak self] reply in
            DispatchQueue.main.async { self?.apply(reply) }
        }, errorHandler: { _ in
            session.transferUserInfo(message)
        })
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard message["type"] as? String == "kick" else { return }
        DispatchQueue.main.async { self.syncNow() }
    }

    /// `compass`: the iPhone sends its compass value. The user holds both
    /// devices in the same direction, so the watch takes that value.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard message["type"] as? String == "compass", let reference = message["heading"] as? Double else {
            replyHandler([:])
            return
        }
        DispatchQueue.main.async {
            guard let correction = self.monitor.calibrateHeading(to: reference) else {
                replyHandler([:])
                return
            }
            self.log(String(format: "compass corrected by %.0f degrees to match the iPhone", correction))
            var reply: [String: Any] = ["correction": correction]
            // The forearm points the same way as the top end of the iPhone
            // now. Its direction in the own frame of the watch tells the
            // tracker how that frame lies against north, without the
            // compass of the watch.
            if let forearm = self.monitor.ownForearm {
                reply["own"] = forearm.bearing
                reply["frame"] = forearm.frameID
                self.log(String(format: "the forearm points to %.0f in the own frame", forearm.bearing))
            }
            replyHandler(reply)
        }
    }

    private func apply(_ reply: [String: Any]) {
        isSynced = reply["synced"] as? Bool ?? false
        driftPPM = reply["drift"] as? Double
        if let acoustic = reply["acoustic"] as? Double { Self.setAcousticDistance(acoustic) }
        if let volume = reply["volume"] as? Double { isMuted = volume < Self.mutedVolume }
        if let values = reply["peer"] as? [Double] {
            // No values: the iPhone has no place of the watch now.
            if values.count == 3 {
                peer = PairTracker.Place(bearing: values[0], distance: values[1], spread: values[2])
            } else if SoundMonitor.isBeaconless {
                peer = nil
            }
        }
        if SoundMonitor.isBeaconless {
            // No sync signal: the clock comes from the sounds of the room.
            status = String(localized: "iPhone 연결됨")
            linkDate = Date()
        } else if isSynced {
            status = String(localized: "iPhone과 시계 동기화됨")
        } else {
            status = isMuted ? String(localized: "iPhone 음량이 0임") : String(localized: "iPhone 연결됨, 동기화 대기")
        }
    }

    /// The watch moved. The iPhone keeps the tracker of the place.
    func deviceMoved(_ move: DeviceMove) {
        if let lost = move.lostSeconds {
            log(String(format: "move %d: motion without a rest for %.1f s", move.number, lost), isFrequent: true)
        } else {
            log(String(format: "move %d: %.2f m toward %.0f in the own frame, up %+.2f m, in %.2f s, north from the compass: %@", move.number,
                       (move.north * move.north + move.east * move.east).squareRoot(),
                       (atan2(move.east, move.north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360),
                       move.up, move.path.last?.time ?? 0, move.northHint.map { String(format: "frame turned %.0f", $0) } ?? "not trusted"), isFrequent: true)
        }
        // The times are on the clock of the watch. The way is a row of
        // values: time, north and east for each point.
        var message: [String: Any] = ["type": "move", "n": move.number, "start": move.start, "error": move.directionError,
                                      "path": move.path.flatMap { [$0.time, $0.north, $0.east] }, "ups": move.path.map { $0.up }]
        if let lost = move.lostSeconds { message["lost"] = lost }
        if move.isOwnFrame { message["own"] = true; message["frame"] = move.frameID }
        if let hint = move.northHint { message["hint"] = hint }
        // The tracker counts the moves. A report that does not arrive now
        // goes into the queue.
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard session.isReachable else {
            session.transferUserInfo(message)
            return
        }
        session.sendMessage(message, replyHandler: nil, errorHandler: { _ in
            session.transferUserInfo(message)
        })
    }

    /// The monitor calls this on the main thread for each level sample.
    /// About once per second the watch sends a piece of the sound, and the
    /// iPhone finds its bearing. A quiet sound also gets a bearing when both
    /// microphones hear it clearly.
    func soundTick(level: Double, isAnomalous: Bool) {
        let now = SoundMonitor.now()
        // Without beacons there is no exact clock. The iPhone then finds the
        // sound with the coarse clock, and more sounds give the place sooner.
        let isBeaconless = SoundMonitor.isBeaconless
        let gap = isBeaconless ? 0.5 : (isAnomalous ? 0.7 : 1.0)
        guard isSynced || isBeaconless, now - lastEventTime >= gap, WCSession.default.isReachable else { return }
        lastEventTime = now
        let coarseOffset = coarse.best?.offset
        let moves = monitor.moveStatus
        let heading = monitor.heading
        let microphone = monitor.microphoneBearing
        work.async {
            // The newest sound is not in the ring yet, so read a little earlier.
            guard let piece = self.monitor.ring.read(from: now - 0.65, count: Self.snippetCount) else { return }
            var message: [String: Any] = [
                "type": "event", "start": piece.start, "audio": Self.encode(piece.samples),
                "rms": Self.rms(piece.samples[...]),
                "level": level, "anomalous": isAnomalous,
            ]
            if let heading { message["heading"] = heading }
            if let microphone { message["microphone"] = microphone }
            if let coarseOffset { message["coarse"] = coarseOffset }
            // The iPhone must know when the watch changed its place.
            message["moves"] = moves.count
            if let since = moves.movingSince { message["moving"] = since }
            WCSession.default.sendMessage(message, replyHandler: { [weak self] reply in
                if isBeaconless { DispatchQueue.main.async { self?.linkDate = Date() } }
                guard let bearings = reply["bearings"] as? [Double], !bearings.isEmpty else { return }
                let range = reply["range"] as? Double
                let axis = reply["axis"] as? Double
                DispatchQueue.main.async {
                    var estimate = PairEstimate(bearings: bearings, date: Date(), level: level, isAnomalous: isAnomalous, distance: range, axisBearing: axis)
                    estimate.mirror = reply["mirror"] as? Double
                    estimate.near = (reply["near"] as? String).flatMap { NearJudge.Side(rawValue: $0) }
                    estimate.isPhoneOnly = reply["alone"] as? Bool ?? false
                    self?.monitor.setPairEstimate(estimate)
                }
            }, errorHandler: nil)
        }
    }

    #else

    // MARK: - iPhone

    private var fine = FineClockTracker()
    /// The place of the watch. Only the work queue uses it.
    private var tracker = PairTracker()
    /// The bearings of the last sounds, to tell mirror places apart.
    private var bearingMap = BearingMap()
    /// The newest rough clock offset from the watch. Used on the work queue.
    private var lastCoarseOffset: Double?
    private var wasSure = false
    private var loggedPlace: PairTracker.Place?
    /// The drift that is in the settings, in seconds per second.
    private var savedDrift: Double?
    private var beaconID = 0
    private var wasSynced = false
    /// The first fine offset of this run. The record shows later offsets
    /// from this value. Used on the work queue.
    private var firstOffset: Double?
    /// `true` while the clock comes from the beacons of both devices.
    private var isTwoWay = false
    private var lastTwoWayTime = -Double.infinity
    private var recentAcoustic: [Double] = []
    /// Seconds from the start of a beacon of the watch to the microphone of
    /// the watch, for the newest beacons.
    private var watchDelays: [Double] = []
    /// Time difference and level difference of the newest quiet sounds, for
    /// a steadier result. Used on the work queue.
    private var recentEvents: [(time: Double, tdoa: Double, level: Double?)] = []
    /// Time differences of the newest sounds that were not clear alone.
    private var weakEvents: [(time: Double, tdoa: Double)] = []
    /// A new number for each start of the app. A late message from the watch
    /// about a beacon of an earlier start has a different number.
    private let runID = Int.random(in: 1...1_000_000_000)
    /// Distance between the devices when each beacon played, by beacon number.
    private var beaconDistances: [Int: Double] = [:]
    /// Time when the iPhone heard each chirp, by beacon number and band.
    private var beaconArrivals: [Int: [Int: Double]] = [:]
    /// The time when the iPhone asked its speaker to play each beacon.
    private var beaconEmissions: [Int: Double] = [:]
    /// The output channel of each beacon in the test of the two speakers:
    /// 0 or 1, or -1 for both.
    private var beaconSpeakers: [Int: Int] = [:]
    private static let isSpeakerCycle = UserDefaults.standard.bool(forKey: "beaconCycle")
    private let idLock = NSLock()

    func monitorDidStart() {
        work.async {
            self.fine.reset()
            self.tracker = PairTracker()
            self.bearingMap = BearingMap()
            // The drift of the two clocks from an earlier run. The tracker
            // uses it until the new measurements cover enough time.
            if let ppm = UserDefaults.standard.object(forKey: "clockDriftPPM") as? Double, abs(ppm) <= 100 {
                self.fine.priorSlope = ppm / 1_000_000
                self.savedDrift = ppm / 1_000_000
                self.log(String(format: "clock: drift from the last run %.1f ppm", ppm))
            }
        }
        ranger.prepare()
    }

    func monitorDidStop() {
        isSynced = false
        ranger.stop()
    }

    func soundTick(level: Double, isAnomalous: Bool) {}

    /// The iPhone moved.
    func deviceMoved(_ move: DeviceMove) {
        work.async { self.addMove(move, isWatch: false) }
    }

    /// `move`: the watch moved. It has no reply.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let move = Self.move(from: message) else { return }
        work.async { self.addMove(move, isWatch: true) }
    }

    /// The report of a move from the watch, or `nil` for another message.
    private static func move(from message: [String: Any]) -> DeviceMove? {
        guard message["type"] as? String == "move", let number = message["n"] as? Int, let start = message["start"] as? Double,
              let values = message["path"] as? [Double], values.count % 3 == 0 else { return nil }
        var path = stride(from: 0, to: values.count, by: 3).map { PathPoint(time: values[$0], north: values[$0 + 1], east: values[$0 + 2]) }
        // The height of each point of the way.
        if let ups = message["ups"] as? [Double], ups.count == path.count {
            for index in path.indices { path[index].up = ups[index] }
        }
        return DeviceMove(north: path.last?.north ?? 0, east: path.last?.east ?? 0, up: path.last?.up ?? 0, directionError: message["error"] as? Double ?? 15,
                          lostSeconds: message["lost"] as? Double, number: number, start: start, path: path,
                          isOwnFrame: message["own"] as? Bool ?? false, northHint: message["hint"] as? Double, frameID: message["frame"] as? Int ?? 0)
    }

    /// Runs on the work queue. The times of a move of the watch are on the
    /// clock of the watch.
    private func addMove(_ move: DeviceMove, isWatch: Bool) {
        let device = isWatch ? "watch" : "iPhone"
        let now = SoundMonitor.now()
        if SoundMonitor.isBeaconless { watchPlace.addMove(move, isWatch: isWatch) }
        let seconds = move.lostSeconds ?? move.path.last?.time ?? 0
        var start = move.start
        if isWatch {
            // Without a clock offset the move ended a moment ago.
            start = (fine.offset(at: start) ?? lastCoarseOffset).map { start + $0 } ?? now - seconds - 0.5
        }
        if let lost = move.lostSeconds {
            tracker.addLostMotion(number: move.number, start: start, seconds: lost, isWatch: isWatch, now: now)
            log(String(format: "tracker: the %@ moved for %.1f s without a rest", device, lost), isFrequent: true)
        } else {
            tracker.addMove(number: move.number, start: start, path: move.path, directionError: move.directionError, isWatch: isWatch, now: now,
                            ownFrame: move.isOwnFrame, northHint: move.northHint, frameID: move.frameID)
            var frame = ""
            if move.isOwnFrame {
                frame = " in its own frame, compass " + (move.northHint.map { String(format: "says turned %.0f", $0) } ?? "not trusted")
                    + ", tracker " + (tracker.frameTurn.map { String(format: "says turned %.0f, spread %.0f", $0.degrees, $0.spread) } ?? "has no north yet")
            }
            log(String(format: "tracker: the %@ moved %.2f m toward %.0f%@, up %+.2f m, in %.2f s, started %.1f s ago", device,
                       (move.north * move.north + move.east * move.east).squareRoot(),
                       (atan2(move.east, move.north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360), frame, move.up, seconds, now - start), isFrequent: true)
        }
        publishPlace()
    }

    /// Runs on the work queue. Shows the place of the watch on the radar.
    private func publishPlace() {
        for note in tracker.takeNotes() { log("tracker: " + note, isFrequent: true) }
        let place = tracker.place
        let isSure = (place?.spread ?? 180) <= Self.sureSpread
        // The log has a line when the place changed clearly.
        var isNew = isSure != wasSure
        if let place, let old = loggedPlace {
            let turn = abs((place.bearing - old.bearing + 540).truncatingRemainder(dividingBy: 360) - 180)
            if turn > 5 || abs(place.spread - old.spread) > 5 || abs(place.distance - old.distance) > 0.05 { isNew = true }
        } else if place != nil {
            isNew = true
        }
        if let place, isNew {
            loggedPlace = place
            log(String(format: "tracker: watch at %.0f, %.2f m, %+.2f m up, spread %.0f degrees%@", place.bearing, place.distance, place.height, place.spread, isSure ? "" : ", not sure"), isFrequent: true)
        }
        wasSure = isSure
        // Without beacons the place comes from `WatchPlace`.
        if !SoundMonitor.isBeaconless { DispatchQueue.main.async { self.peer = place } }
    }

    /// Makes the compass of the watch agree with the compass of the iPhone.
    /// The user holds both devices in the same direction and then calls this.
    func calibrateCompass() {
        let session = WCSession.default
        guard let heading = monitor.heading else {
            compassNote = String(localized: "iPhone 나침반 값이 아직 없습니다.")
            return
        }
        guard session.activationState == .activated, session.isReachable else {
            compassNote = String(localized: "워치 앱을 화면에 켠 뒤 다시 눌러 주세요.")
            return
        }
        compassNote = String(localized: "맞추는 중")
        session.sendMessage(["type": "compass", "heading": heading], replyHandler: { [weak self] reply in
            // The turn of the own frame of the watch against true north.
            var turn: Double?
            if let own = reply["own"] as? Double, let frame = reply["frame"] as? Int {
                let value = ((heading - own).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                turn = value
                self?.work.async {
                    guard let self else { return }
                    self.tracker.addFrameHint(turn: value, error: Self.alignError, frameID: frame, now: SoundMonitor.now())
                    self.log(String(format: "tracker: the user set the frame of the watch: turned %.0f (iPhone heading %.0f, forearm at %.0f in the own frame)", value, heading, own))
                    self.publishPlace()
                }
            }
            DispatchQueue.main.async {
                if let correction = reply["correction"] as? Double {
                    self?.compassNote = String(localized: "맞춤 완료: 워치 나침반을 \(Int(correction.rounded()))도 보정했습니다.")
                        // Without beacons the tracker that uses this north is not on the screen.
                        + (SoundMonitor.isBeaconless ? "" : turn == nil ? String(localized: " 워치 화면이 세워져 있어 위치 추적에는 쓰지 못했습니다.") : String(localized: " 위치 추적에도 북쪽을 알려 주었습니다."))
                } else {
                    self?.compassNote = String(localized: "워치에 나침반 값이 없습니다. 워치에서 시작을 누른 뒤 다시 해 주세요.")
                }
            }
        }, errorHandler: { [weak self] _ in
            DispatchQueue.main.async { self?.compassNote = String(localized: "워치가 응답하지 않습니다. 워치 앱을 화면에 켠 뒤 다시 눌러 주세요.") }
        })
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let received = SoundMonitor.now()
        switch message["type"] as? String {
        case "ping":
            let wrist = message["wrist"] as? Double
            let token = message["ni"] as? Data
            DispatchQueue.main.async {
                if let wrist { UserDefaults.standard.set(wrist, forKey: "wristAngle") }
                if let token { self.ranger.setPeer(token) }
            }
            handlePing(received: received, replyHandler: replyHandler)
        case "beacon":
            work.async { replyHandler(self.handleBeacon(message)) }
        case "kick":
            replyHandler([:])
        case "event":
            work.async { replyHandler(self.handleEvent(message)) }
        default:
            replyHandler([:])
        }
    }

    /// The queued form of the `beacon` message.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let move = Self.move(from: userInfo) {
            work.async { self.addMove(move, isWatch: true) }
            return
        }
        guard userInfo["type"] as? String == "beacon" else { return }
        work.async { _ = self.handleBeacon(userInfo) }
    }

    private func handlePing(received: Double, replyHandler: @escaping ([String: Any]) -> Void) {
        var reply = syncState()
        reply["t2"] = received
        reply["run"] = runID
        reply["keepAlive"] = Self.isKeepAliveEnabled
        if let token = ranger.tokenData { reply["ni"] = token }
        var id: Int?
        if Self.isBeaconEnabled {
            idLock.lock()
            beaconID += 1
            id = beaconID
            idLock.unlock()
            reply["beaconID"] = id
        }
        let volume = monitor.outputVolume
        reply["volume"] = volume
        reply["t3"] = SoundMonitor.now()
        replyHandler(reply)

        DispatchQueue.main.async {
            self.isMuted = volume < Self.mutedVolume
            guard let id else { return }
            // During the front or back check the speaker cannot play the beacon.
            guard !self.monitor.isCheckingSide else { return }
            let isSweepTest = UserDefaults.standard.bool(forKey: "sweepTest") && (id == 8 || id == 16)
            // Test of the two speakers of the iPhone (`-beaconCycle YES`):
            // one beacon on both speakers, the next on channel 0 alone, the
            // next on channel 1 alone.
            let speaker: Int? = Self.isSpeakerCycle ? [nil, 0, 1][id % 3] : nil
            guard self.monitor.playBeacon(isSweepTest: isSweepTest, only: speaker) else {
                self.log("beacon \(id): not played, the microphone does not run")
                return
            }
            let emitted = SoundMonitor.now()
            let distance = UWBRanger.freshDistance() ?? Self.fallbackDistance
            self.work.async {
                self.beaconDistances[id] = distance
                self.beaconDistances = self.beaconDistances.filter { $0.key > id - 30 }
                self.beaconEmissions[id] = emitted
                self.beaconEmissions = self.beaconEmissions.filter { $0.key > id - 30 }
                self.beaconSpeakers[id] = speaker ?? -1
                self.beaconSpeakers = self.beaconSpeakers.filter { $0.key > id - 30 }
            }
            self.log(String(format: "beacon %d played: distance %.2f m, %@%@", id, distance, self.monitor.audioDescription,
                            Self.isSpeakerCycle ? ", speaker " + (speaker.map { "channel \($0)" } ?? "both") : ""), isFrequent: true)
            // The report of the watch can come before this moment. Then the
            // search runs when the report comes.
            self.work.asyncAfter(deadline: .now() + 0.65) { self.findOwnBeacon(id: id) }
        }
    }

    /// Runs on the work queue. The iPhone finds the beacon in its own
    /// recording, one time for each beacon. The time when the speaker was
    /// asked to play is not exact enough.
    private func findOwnBeacon(id: Int) {
        guard beaconArrivals[id] == nil, let emitted = beaconEmissions[id] else { return }
        guard let window = monitor.rawRing.read(from: emitted - 0.05, seconds: 0.05 + Self.watchBeaconDelay - 0.04) else {
            log("beacon \(id): the ring does not hold the search window", isFrequent: true)
            return
        }
        let found = Self.search(window.samples, rate: window.rate)
        log("beacon \(id): phone \(found.report)", isFrequent: true)
        if UserDefaults.standard.bool(forKey: "bandTest"), id == 8 || id == 16 {
            // A test: the recording around one beacon, as 32 bit samples.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [monitor] in
                guard let dump = monitor.rawRing.read(from: emitted - 0.3, seconds: 1.0),
                      let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                    print("[pair] beacon \(id): no recording to save")
                    return
                }
                let data = dump.samples.withUnsafeBufferPointer { Data(buffer: $0) }
                let name = "beacon-\(id)-\(Int(dump.rate)).f32"
                try? data.write(to: folder.appendingPathComponent(name))
                print("[pair] beacon \(id): recording saved as \(name)")
            }
        }
        var arrivals: [Int: Double] = [:]
        for (band, position) in zip(found.bands, found.positions) {
            arrivals[band] = window.start + position / window.rate
        }
        beaconArrivals[id] = arrivals
        beaconArrivals = beaconArrivals.filter { $0.key > id - 30 }
        guard let band = found.bands.first, let position = found.positions.first, id % 10 == 0 else { return }

        // The level of the same sound with and without the band of the
        // beacon. The second value is what the monitor measures.
        let start = max(0, Int(position - Double(band) * Beacon.spacing * window.rate))
        let end = min(window.samples.count, start + Int(Beacon.sequenceDuration * window.rate))
        let piece = Array(window.samples[start..<end])
        var filter = LowPass(cutoff: Beacon.levelCutoff, rate: window.rate)
        let audible = piece.withUnsafeBufferPointer { filter.process($0) }
        log(String(format: "beacon %d: level with the beacon %.0f dB, measured %.0f dB", id, SoundMonitor.decibels(of: piece), SoundMonitor.decibels(of: audible)), isFrequent: true)
    }

    /// Runs on the work queue.
    private func handleBeacon(_ message: [String: Any]) -> [String: Any] {
        guard let id = message["id"] as? Int, let coarseOffset = message["coarse"] as? Double,
              message["run"] as? Int == runID,
              var bands = message["bands"] as? [Int], var times = message["tw"] as? [Double],
              bands.count == times.count else { return syncState() }
        findOwnBeacon(id: id)
        lastCoarseOffset = coarseOffset
        // The steps of the clock time of the two recordings. A step between
        // the two chirps of one recording moves one of them.
        let ownRing = monitor.rawRing.takeSteps()
        if let emitted = beaconEmissions[id] {
            for step in ownRing.steps {
                log(String(format: "beacon %d: ring of the iPhone: step of %+.3f ms, %.3f s after the start of the beacon", id, step.seconds * 1000, step.time - emitted), isFrequent: true)
            }
        }
        if let list = message["ringSteps"] as? [Double] {
            for index in stride(from: 0, to: list.count - 1, by: 2) {
                log(String(format: "beacon %d: ring of the watch: step of %+.3f ms, %.3f s after the start of the beacon", id, list[index + 1] * 1000, list[index]), isFrequent: true)
            }
        }
        if id % 10 == 0, let state = message["ringState"] as? [Double], state.count == 3 {
            log(String(format: "beacon %d: ring: iPhone %d buffers, typical difference %.3f ms, largest %+.3f ms; watch %.0f buffers, typical %.3f ms, largest %+.3f ms", id,
                       ownRing.buffers, ownRing.typical * 1000, ownRing.largest * 1000, state[0], state[1] * 1000, state[2] * 1000), isFrequent: true)
        }
        // With synchronized clocks the iPhone knows when each chirp must
        // arrive at the other device. It then takes the match at that time
        // from the matches that the watch found, and does not need the
        // search of the watch to trust one match.
        let ownStartTime = message["ownStart"] as? Double
        let clock = fine.offset(at: ownStartTime ?? times.first ?? ((beaconEmissions[id] ?? SoundMonitor.now()) - coarseOffset))
        if let clock, let lists = message["peaks"] as? [[Double]], let arrivals = beaconArrivals[id] {
            let found = bands.count
            bands = []
            times = []
            for band in 0..<min(lists.count, Beacon.all.count) {
                guard let phoneArrival = arrivals[band] else { continue }
                let list = lists[band]
                let peaks = stride(from: 0, to: list.count - 1, by: 2).map { Beacon.Peak(position: list[$0], level: list[$0 + 1]) }
                let expected = phoneArrival - clock
                guard let peak = Beacon.pick(peaks, from: expected - Beacon.pickBefore, to: expected + Beacon.pickAfter) else { continue }
                bands.append(band)
                times.append(peak.position)
            }
            if bands.count != found {
                log("beacon \(id): the watch trusted \(found) chirps, the expected times give \(bands.count)", isFrequent: true)
            }
        }
        if BeaconDump.isOn, let emitted = beaconEmissions[id], let piece = monitor.rawRing.read(from: emitted - 0.1, seconds: BeaconDump.seconds) {
            // The speaker was asked to play 0.1 s after the start.
            dump.add(id: id, piece: piece, notes: String(format: "emitted=%.6f moving=%.3f offset=%.6f tw=%@ ownStart=%.6f speaker=%d uwb=%.3f", emitted, monitor.moveStatus.movingSince ?? 0,
                                                         fine.offset(at: times.first ?? 0) ?? coarseOffset, times.map { String(format: "%.6f", $0) }.joined(separator: "/"),
                                                         message["ownStart"] as? Double ?? 0, beaconSpeakers[id] ?? -1, UWBRanger.freshDistance() ?? -1))
        }
        // The beacon of the watch in the recording of the iPhone.
        let ownBands = message["ownBands"] as? [Int] ?? []
        let heardTimes = message["ownTimes"] as? [Double] ?? []
        let ownStart = message["ownStart"] as? Double
        // The delay from the start of the beacon of the watch to its own
        // microphone is the same each time. Echoes only make it longer, so
        // a low value of many is the direct sound.
        if let ownStart, ownBands.count == heardTimes.count {
            for (band, heard) in zip(ownBands, heardTimes) {
                watchDelays.append(heard - ownStart - Double(band) * Beacon.spacing)
            }
            if watchDelays.count > 60 { watchDelays.removeFirst(watchDelays.count - 60) }
        }
        let sortedDelays = watchDelays.sorted()
        let watchDelay = sortedDelays.isEmpty ? nil : sortedDelays[sortedDelays.count / 5]
        if let ownStart, let watchDelay, id % 5 == 0 {
            log(String(format: "beacon %d: watch delay %.3f ms from %d values (lowest %.3f, middle %.3f), now %@", id, watchDelay * 1000, sortedDelays.count,
                       sortedDelays[0] * 1000, sortedDelays[sortedDelays.count / 2] * 1000,
                       zip(ownBands, heardTimes).map { String(format: "%.3f", ($1 - ownStart - Double($0) * Beacon.spacing) * 1000) }.joined(separator: " ")), isFrequent: true)
        }
        var watchArrivals: [Int: Double] = [:]
        if let ownStart, let watchDelay, watchDelays.count >= 6, let clock,
           let window = monitor.rawRing.read(from: ownStart + clock - 0.02, seconds: 0.14 + Beacon.sequenceDuration) {
            // The clocks tell when the chirps of the watch arrive.
            var parts: [String] = []
            for (band, beacon) in Beacon.all.enumerated() {
                guard let peaks = beacon.peaks(in: window.samples, rate: window.rate) else { continue }
                let expected = (ownStart + Double(band) * Beacon.spacing + watchDelay + clock - window.start) * window.rate
                guard let peak = Beacon.pick(peaks, from: expected - Beacon.pickBefore * window.rate, to: expected + Beacon.pickAfter * window.rate) else {
                    parts.append(band == 0 ? "up: none" : "down: none")
                    continue
                }
                watchArrivals[band] = window.start + peak.position / window.rate
                parts.append(String(format: "%@: %.0f dB at %+.2f ms", band == 0 ? "up" : "down", peak.level, (peak.position - expected) / window.rate * 1000))
            }
            log("beacon \(id): phone hears the watch at the expected time, \(parts.joined(separator: "; "))", isFrequent: true)
        } else if ownStart != nil, let emitted = beaconEmissions[id],
           let window = monitor.rawRing.read(from: emitted + Self.watchBeaconDelay - 0.02, seconds: 0.14 + Beacon.sequenceDuration) {
            let found = Self.search(window.samples, rate: window.rate)
            log("beacon \(id): phone hears the watch \(found.report)", isFrequent: true)
            for (band, position) in zip(found.bands, found.positions) {
                watchArrivals[band] = window.start + position / window.rate
            }
        }
        var oneWay: [(time: Double, offset: Double)] = []
        // `true` when the watch played a beacon. A result from the beacon of
        // the iPhone alone then is not used, also when both together gave
        // nothing usable.
        let hadWatchBeacon = ownStart != nil
        var twoWay: [(time: Double, offset: Double, distance: Double)] = []
        // Each chirp that both devices heard is one measurement.
        let distance = beaconDistances[id] ?? UWBRanger.freshDistance() ?? Self.fallbackDistance
        var chirps: [PairTracker.Chirp] = []
        var chirpOffsets: [Double] = []
        var pairTimes: [ChirpPair.Times] = []
        var common = 0
        var accepted = 0
        var difference = 0.0
        var notes: [String] = []
        for index in bands.indices {
            guard let phoneArrival = beaconArrivals[id]?[bands[index]] else { continue }
            common += 1
            let offset = FineClockTracker.beaconOffset(
                phoneArrival: phoneArrival, watchArrival: times[index],
                distance: distance, speed: PairMath.speedOfSound
            )
            difference = offset - coarseOffset
            // A fine offset far from the coarse offset is a false detection.
            guard abs(difference) <= Self.coarseTolerance else { continue }
            oneWay.append((times[index], offset))
            // With the beacon of the watch too, the travel time drops out:
            // the iPhone hears itself and then the watch, the watch hears
            // the iPhone and then itself.
            guard let ownStart, let watchDelay, watchDelays.count >= 6, let heardWatch = watchArrivals[bands[index]] else { continue }
            let ownTime = ownStart + Double(bands[index]) * Beacon.spacing + watchDelay
            let both = ((phoneArrival + heardWatch) - (times[index] + ownTime)) / 2
            let acoustic = PairMath.speedOfSound * ((heardWatch - phoneArrival) - (ownTime - times[index])) / 2 + Self.selfDistance
            let limit = UWBRanger.freshDistance().map { $0 + 0.5 } ?? 6
            // The tracker of the place takes the chirp before the checks
            // for devices at rest. While the distance changes, one chirp
            // alone shows a wrong distance, and it can be below zero.
            if abs(both - coarseOffset) <= Self.coarseTolerance {
                chirps.append(PairTracker.Chirp(out: phoneArrival, back: heardWatch, meters: acoustic, doppler: Beacon.all[bands[index]].dopplerError))
                chirpOffsets.append(both)
                pairTimes.append(ChirpPair.Times(out: times[index] - phoneArrival, back: heardWatch - ownTime,
                                                 start: Double(bands[index]) * Beacon.spacing, doppler: Beacon.all[bands[index]].dopplerError))
            }
            guard abs(both - coarseOffset) <= Self.coarseTolerance, acoustic > 0, acoustic <= limit else {
                notes.append(String(format: "rejected: %.2f m", acoustic))
                continue
            }
            twoWay.append((times[index], both, acoustic))
        }
        // An echo in one direction makes the two chirps disagree, or makes
        // the distance from sound longer than the distance from UWB.
        if !twoWay.isEmpty {
            var reason: String?
            if twoWay.count < 2 {
                reason = "one chirp only"
            } else if abs(twoWay[0].offset - twoWay[1].offset) > 0.00025 || abs(twoWay[0].distance - twoWay[1].distance) > 0.09 {
                reason = "the chirps disagree"
            } else if let uwb = UWBRanger.freshDistance(), abs(twoWay[0].distance - uwb) > 0.2 {
                reason = "the distance is far from UWB"
            }
            if let reason {
                notes.append(String(format: "not used, %@: %+.3f ms %.3f m", reason, (twoWay[0].offset - (firstOffset ?? twoWay[0].offset)) * 1000, twoWay[0].distance))
                twoWay = []
            }
        }
        let now = SoundMonitor.now()
        var measurements = oneWay
        if hadWatchBeacon {
            lastTwoWayTime = now
            if !isTwoWay {
                isTwoWay = true
                fine.reset()
                firstOffset = nil
                log("clock: the watch plays a beacon too, the distance comes from sound")
            }
        }
        if !twoWay.isEmpty {
            measurements = twoWay.map { ($0.time, $0.offset) }
            let distances = twoWay.map { $0.distance }.sorted()
            recentAcoustic.append(distances[distances.count / 2])
            if recentAcoustic.count > 3 { recentAcoustic.removeFirst() }
            Self.setAcousticDistance(recentAcoustic.sorted()[recentAcoustic.count / 2])
        } else if isTwoWay {
            if now - lastTwoWayTime < 30 {
                // The clocks change very slowly, so the last exact result holds.
                measurements = []
            } else {
                isTwoWay = false
                fine.reset()
                firstOffset = nil
                recentAcoustic = []
                log("clock: no beacon from the watch, the distance comes from UWB")
            }
        }
        // The tracker of the place takes the chirps of each beacon, not the
        // middle of three distances, so it follows a move at once. While a
        // hand moves, a beacon often has one chirp only. The tracker knows
        // the error of one chirp from the speed, so it takes that chirp for
        // a beacon in the middle of a move. At rest it needs both.
        // Test of the height from the two barometers.
        if let theirs = message["pressure"] as? Double, let mine = Barometer.shared.latest {
            let now = SoundMonitor.now()
            let difference = mine.sample.pascals - theirs
            log(String(format: "beacon %d: barometer: iPhone %.1f Pa (%.1f s old, value %d), watch %.1f Pa (%.1f s old, value %d), difference %+.1f Pa = watch %+.2f m above the iPhone before the correction of the sensors",
                       id, mine.sample.pascals, now - mine.sample.time, mine.count, theirs, message["pressureAge"] as? Double ?? -1, message["pressureCount"] as? Int ?? 0,
                       difference, difference / Barometer.pascalsPerMeter), isFrequent: true)
        }
        // The two chirps together: a distance without the error from the
        // speed, and the speed in each direction.
        if pairTimes.count == 2, let pair = ChirpPair(pairTimes[0], pairTimes[1], selfDistance: Self.selfDistance) {
            let isMoving = monitor.moveStatus.movingSince != nil || message["moving"] as? Double != nil
            if isMoving || abs(pair.speed) >= 0.05 {
                log(String(format: "beacon %d: chirp pair: %.3f m, speed %+.2f m/s (to the watch %+.2f, to the iPhone %+.2f)%@%@", id, pair.meters, pair.speed,
                           pair.outSpeed, pair.backSpeed, pair.isSteady ? "" : ", the two directions disagree", isMoving ? "" : ", no device reports a move"), isFrequent: true)
            }
        }
        if !chirps.isEmpty, let watchTime = times.first {
            let isWhole = chirps.count == Beacon.all.count
            let mean = chirps.reduce(0) { $0 + $1.meters } / Double(chirps.count)
            let offset = chirpOffsets.reduce(0, +) / Double(chirpOffsets.count)
            // An echo moves the clock offset of the beacon away from the
            // offset that the clock tracker expects. A change of the speed
            // between the two directions moves the offset of one chirp
            // too, so one chirp alone has a wider limit.
            let expected = fine.offset(at: watchTime)
            let clockLimit = isWhole ? Self.trackerClockLimit : 1.5 * Self.trackerClockLimit
            let isNearClock = expected.map { abs(offset - $0) <= clockLimit } ?? !twoWay.isEmpty
            let isNearUWB = UWBRanger.freshDistance().map { abs(mean - $0) <= 0.5 } ?? true
            // The error from the speed can take one chirp below zero.
            if isNearClock, isNearUWB, mean > (isWhole ? 0 : -0.5), mean <= 6 {
                let clock = expected ?? coarseOffset
                let own = monitor.moveStatus
                let watch = PairTracker.Status(count: message["moves"] as? Int ?? 0, movingSince: (message["moving"] as? Double).map { $0 + clock })
                tracker.addBeacon(chirps, isClean: !twoWay.isEmpty, watch: watch, phone: PairTracker.Status(count: own.count, movingSince: own.movingSince), now: now)
                // All that the tracker got, for a replay on the Mac. A time
                // of the watch plus `clock` is a time of the iPhone.
                monitor.addMoveRecordNote(String(format: "[beacon] id=%d now=%.4f clean=%d clock=%.6f uwb=%.3f watchCount=%d watchMoving=%.4f phoneCount=%d phoneMoving=%.4f chirps=%@",
                                                 id, now, twoWay.isEmpty ? 0 : 1, clock, UWBRanger.freshDistance() ?? -1, watch.count, watch.movingSince ?? -1,
                                                 own.count, own.movingSince ?? -1,
                                                 chirps.map { String(format: "%.5f:%.5f:%.4f:%.3f", $0.out, $0.back, $0.meters, $0.doppler) }.joined(separator: "|")))
                if watch.movingSince != nil || own.movingSince != nil || !isWhole {
                    log(String(format: "beacon %d: for the tracker, %@chirps %@ m", id, watch.movingSince != nil || own.movingSince != nil ? "a device moves, " : "",
                               chirps.map { String(format: "%.3f", $0.meters) }.joined(separator: " ")), isFrequent: true)
                }
                publishPlace()
            } else {
                log(String(format: "beacon %d: not for the tracker, chirps %@ m, clock %+.3f ms from the expected value", id,
                           chirps.map { String(format: "%.3f", $0.meters) }.joined(separator: " "), (offset - (expected ?? offset)) * 1000), isFrequent: true)
            }
        }
        for (time, offset) in measurements {
            let predicted = fine.offset(at: time)
            if firstOffset == nil { firstOffset = offset }
            notes.append(String(format: "%+.3f (error %+.3f)", (offset - (firstOffset ?? offset)) * 1000, (offset - (predicted ?? offset)) * 1000))
            if fine.add(time: time, offset: offset) { accepted += 1 }
        }
        // Keep the drift of a long run for the next start.
        if let slope = fine.priorSlope, abs(slope - (savedDrift ?? .infinity)) > 0.5e-6 {
            savedDrift = slope
            UserDefaults.standard.set(slope * 1_000_000, forKey: "clockDriftPPM")
        }
        if !notes.isEmpty {
            log(String(format: "beacon %d: %@ offset ms %@, drift %.1f ppm, %d points, UWB %.2f m, sound %@", id, twoWay.isEmpty ? "one beacon" : "two beacons",
                       notes.joined(separator: ", "), fine.driftPPM ?? 0, fine.points.count, UWBRanger.freshDistance() ?? -1,
                       twoWay.map { String(format: "%.3f m", $0.distance) }.joined(separator: " ")), isFrequent: true)
        }
        if common == 0 {
            log("beacon \(id): no chirp that both devices heard", isFrequent: true)
        } else {
            log(String(format: "beacon %d: %d of %d chirps accepted, fine - coarse = %.1f ms", id, accepted, common, difference * 1000), isFrequent: true)
        }
        let state = syncState()
        // The record on the screen shows only the changes of the state.
        let isNowSynced = state["synced"] as? Bool ?? false
        if isNowSynced != wasSynced {
            wasSynced = isNowSynced
            log(isNowSynced ? "clocks synchronized" : "clock synchronization lost")
        }
        DispatchQueue.main.async {
            self.isSynced = state["synced"] as? Bool ?? false
            self.driftPPM = state["drift"] as? Double
            self.status = self.isSynced ? String(localized: "워치와 시계 동기화됨") : String(localized: "워치 연결됨, 동기화 대기")
        }
        return state
    }

    /// Runs on the work queue.
    private func syncState() -> [String: Any] {
        var state: [String: Any] = ["synced": fine.offset(at: fine.points.last?.time ?? 0) != nil]
        if let drift = fine.driftPPM { state["drift"] = drift }
        if let acoustic = Self.acousticDistance() { state["acoustic"] = acoustic }
        if SoundMonitor.isBeaconless {
            peerLock.lock()
            state["peer"] = ambientPeer
            peerLock.unlock()
        } else if let place = tracker.place {
            state["peer"] = [place.bearing, place.distance, place.spread]
        }
        return state
    }

    private var ambient = AmbientClock()
    private let ambientDump = AmbientDump()
    /// Finds the place of the watch from the sounds of the room.
    private lazy var watchPlace: WatchPlace = {
        let place = WatchPlace()
        place.onChange = { [weak self] state in self?.show(state) }
        return place
    }()
    /// The sources of sound in the room and the side of each. Only for
    /// the work queue.
    private let sources = SourceTracks()
    /// The parts where the sources show the watch on the other side than
    /// the wrist tells. `peerLock` guards it.
    private var flippedParts: Set<String> = []
    /// The number of sources of sound, and of those with a known side.
    @Published private(set) var sourceCounts: (all: Int, decided: Int)?
    /// The status text of the mode without beacons that the screen has now.
    private var ambientStatus = ""
    /// The place of the watch from sounds for the radar of the watch:
    /// bearing, distance and spread, or no value. The lock guards it.
    private var ambientPeer: [Double] = []
    private let peerLock = NSLock()

    /// Runs on any queue. Puts the progress of the place calculation on
    /// the screen, and each finished calculation in the record.
    private func show(_ state: WatchPlace.State) {
        var state = state
        if state.isLeft == nil, state.reach != nil {
            // A person who looks at the iPhone has the watch on the side
            // of the wrist that wears it.
            state.isLeft = Self.wristAngle < 0
            state.isSideAssumed = true
            peerLock.lock()
            let isFlipped = flippedParts.contains(state.part)
            peerLock.unlock()
            if isFlipped {
                // Sources with a known side fit only the other side.
                state.isLeft = !(Self.wristAngle < 0)
                state.isSideAssumed = false
                state.isSideFromSources = true
            }
        }
        if state.cost > 0 {
            log(String(format: "place: sounds=%d weak=%d groups=%d belief=%.2f reach=%@ fromTop=%@ side=%@ uwb=%@ drift=%@ sure=%d cost=%.2f moves=%d restarts=%d",
                       state.sounds, state.weak, state.groups, state.belief,
                       state.reach.map { String(format: "%.2f", $0) } ?? "none", state.fromTop.map { String(format: "%.0f", $0) } ?? "none",
                       state.isLeft.map { ($0 ? "left" : "right") + (state.isSideAssumed ? "-assumed" : state.isSideFromSources ? "-sources" : "") } ?? "none",
                       state.knownReach.map { String(format: "%.2f", $0) } ?? "none", state.drift.map { String(format: "%.1f", $0) } ?? "none",
                       state.isSure ? 1 : 0, state.cost, state.moves, state.restarts) + (state.usesOldClock ? " oldClock=1" : "") + (state.isLikely ? " likely=1" : ""), isFrequent: true)
        }
        DispatchQueue.main.async {
            // A new count of sounds keeps the last answer on the screen.
            var next = state
            if state.cost == 0, state.sounds > 0, let last = self.place, last.restarts == state.restarts {
                next = last
                next.sounds = state.sounds
                next.weak = state.weak
            }
            self.place = next
            // The radar shows the watch at this place, the same way as
            // with the tracker of the beacon mode. A place that is not
            // sure is gray, and a place with little belief is not shown.
            var peer: PairTracker.Place?
            if let reach = next.reach, let fromTop = next.fromTop, let top = next.top, let isLeft = next.isLeft,
               next.isSure || next.belief >= 0.5 {
                let bearing = (top + (isLeft ? -fromTop : fromTop) + 720).truncatingRemainder(dividingBy: 360)
                peer = PairTracker.Place(bearing: bearing, distance: reach, spread: next.isSure ? 15 : 45)
            }
            self.peer = peer
            self.peerLock.lock()
            self.ambientPeer = peer.map { [$0.bearing, $0.distance, $0.spread] } ?? []
            self.peerLock.unlock()
        }
    }
    private var ambientCount = 0
    private var radarCount = 0
    /// Seconds. With a known clock the search covers this much to each side:
    /// the travel time over one meter and the error of the clock.
    private static let ambientReach = 0.004
    /// Samples at each side of the piece in one search.
    private static let ambientMargin = 240
    /// Decibels at the watch. A quieter sound does not go on the radar.
    private static let minRadarLevel = 35.0
    /// Decibels below full scale: the level of the sound in the left
    /// channel of the iPhone. The two channels of the iPhone hold a weak
    /// sound of their own that is in both. For a quiet sound the match
    /// finds that sound, so the time between the channels is false. In the
    /// saved sound of 2026-12-08 this false value was in 25 of 100 sounds
    /// under -40, in 11 of 100 from -35 to -30, and in 2 of 100 above -30.
    /// This limit holds only until `stereoBackground` has a background.
    /// After that a sound counts when it is `StereoBackground.minAbove`
    /// above the background.
    static let minPhoneLevel = -35.0
    /// The sound of the two channels without a sound of interest. Use it
    /// on the work queue.
    private let stereoBackground = StereoBackground()
    /// Seconds before a sound from which a piece goes to the background.
    private static let backgroundLead = 0.7
    /// Tells a near source from the levels at the two devices. Use it on
    /// the work queue.
    private var nearJudge = NearJudge()

    /// The side of a sound that the iPhone alone measured, when the track
    /// of its source tells it. `first` and `second` are the two mirror
    /// compass bearings, `top` is the bearing of the long axis. Any queue.
    ///
    /// The sound also goes into the tracks, so a turn of the iPhone tells
    /// the side of its source with no watch: the true bearing stays at its
    /// place on the compass and the mirror bearing goes away. While the
    /// watch hears the sounds too, the path with the watch feeds the
    /// tracks, and this call only reads them.
    func sideOfSource(first: Double, second: Double, top: Double) -> SourceTracks.Decision? {
        let now = ProcessInfo.processInfo.systemUptime
        peerLock.lock()
        let isFed = now - lastTrackSound < Self.aloneAfter
        peerLock.unlock()
        if isFed { return sources.side(first: first, second: second, top: top, time: now) }
        let decision = sources.add(time: now, first: first, second: second, top: top, part: "iPhone alone", logOdds: nil, isAssumed: false)
        peerLock.lock()
        aloneSounds += 1
        let isDue = aloneSounds % 10 == 0
        peerLock.unlock()
        if isDue { log("alone: sources " + sources.summary, isFrequent: true) }
        let counts = (all: sources.count, decided: sources.decided)
        DispatchQueue.main.async {
            if self.sourceCounts?.all != counts.all || self.sourceCounts?.decided != counts.decided { self.sourceCounts = counts }
        }
        return decision
    }
    /// The answer for a sound that only the iPhone measured well. The
    /// sound goes into the tracks with no evidence from the watch. Runs
    /// on the work queue.
    private func aloneReply(first: Double, second: Double, top: Double, level: Double, isAnomalous: Bool, reason: String) -> [String: Any] {
        let now = ProcessInfo.processInfo.systemUptime
        let side = sources.add(time: now, first: first, second: second, top: top, part: "iPhone alone", logOdds: nil, isAssumed: false)
        peerLock.lock()
        lastTrackSound = now
        peerLock.unlock()
        let bearings = side.map { [$0.bearing] } ?? [first, second]
        let mirror = side.flatMap { $0.isSure ? nil : $0.mirror }
        log(String(format: "ambient: radar %@%@ (iPhone alone, %@; iPhone gave %.0f or %.0f, level %.0f dB%@)",
                   bearings.map { String(format: "%.0f", $0) }.joined(separator: " or "),
                   mirror.map { String(format: ", less likely %.0f", $0) } ?? "", reason, first, second, level,
                   side.map { String(format: ", track %d, score %.1f", $0.track, $0.score) } ?? ""), isFrequent: true)
        var estimate = PairEstimate(bearings: bearings, date: Date(), level: level, isAnomalous: isAnomalous, distance: nil)
        estimate.mirror = mirror
        estimate.isPhoneOnly = true
        DispatchQueue.main.async { self.monitor.setPairEstimate(estimate) }
        var reply: [String: Any] = ["bearings": bearings, "alone": true]
        if let mirror { reply["mirror"] = mirror }
        return reply
    }

    /// Seconds. After this long with no sound from the watch, the sounds
    /// that the iPhone alone measured go into the tracks.
    private static let aloneAfter = 5.0
    /// When the path with the watch put its newest sound into the tracks,
    /// on the clock of `ProcessInfo.systemUptime`. `peerLock` guards it.
    private var lastTrackSound = -Double.infinity
    /// The sounds that the iPhone alone put into the tracks. `peerLock` guards it.
    private var aloneSounds = 0

    /// Runs on the work queue. The mode without beacons: finds the sound
    /// piece from the watch in the recording of the iPhone and records the
    /// two measures of that sound in one line. The first measure is the
    /// time on the watch minus the time on the iPhone. The second is the
    /// time difference between the two channels of the iPhone.
    private func handleAmbientEvent(_ message: [String: Any]) -> [String: Any] {
        let none: [String: Any] = ["bearings": [Double]()]
        guard let watchStart = message["start"] as? Double, let data = message["audio"] as? Data else { return none }
        let piece = Self.decode(data)
        let level = message["level"] as? Double ?? 0
        let margin = Self.ambientMargin
        typealias Found = (match: PairMath.Match, arrival: Double)
        func search(_ offset: Double, maxShift: Double) -> Found? {
            let phoneStart = watchStart + offset
            guard let window = monitor.ring.read(
                    from: phoneStart - Double(margin) / PairMath.sampleRate, count: piece.count + 2 * margin),
                  let match = PairMath.findWeighted(piece, in: window.samples, maxShift: maxShift) else { return nil }
            return (match, window.start + match.position / PairMath.sampleRate)
        }
        // The coarse clock can be wrong by tens of milliseconds, so the
        // wide search uses seven windows side by side. A steady note fits
        // at many places. The result counts only when one place is clearly
        // better than each place that is not next to it.
        func wideSearch(around center: Double) -> Found? {
            let reach = Double(margin - 40)
            let all = (-3...3).compactMap { search(center + Double($0) * 2 * reach / PairMath.sampleRate, maxShift: reach) }
            guard let best = all.max(by: { $0.match.score < $1.match.score }) else { return nil }
            let other = all.filter { abs($0.arrival - best.arrival) > 0.002 }.map(\.match.score).max() ?? 0
            guard best.match.score >= Self.minEventScore, best.match.score >= 1.3 * other else { return nil }
            return best
        }
        ambientCount += 1
        var found: Found?
        var mode = "search"
        if let known = ambient.offset(at: watchStart) {
            mode = "known"
            found = search(known, maxShift: Self.ambientReach * PairMath.sampleRate)
            if let match = found?.match, match.score < Self.minEventScore, match.contrast < Self.minEventContrast { found = nil }
            // A wrong clock keeps itself alive, because the search looks only
            // near it. From time to time the wide search must agree.
            if ambientCount % 15 == 0, let coarse = message["coarse"] as? Double, let wide = wideSearch(around: coarse),
               abs((wide.arrival - watchStart) - known) > 2 * Self.ambientReach {
                log(String(format: "ambient: the clock from sounds was wrong by %.1f ms, it starts again", ((wide.arrival - watchStart) - known) * 1000))
                ambient = AmbientClock()
                found = wide
                mode = "search"
            }
        } else if let coarse = message["coarse"] as? Double {
            found = wideSearch(around: coarse)
        } else {
            log("ambient: the watch has no coarse clock yet", isFrequent: true)
            return none
        }
        guard let found else {
            log(String(format: "ambient: no clear place for the sound of the watch (%@, level %.0f dB)", mode, level), isFrequent: true)
            return none
        }
        // The iPhone clock minus the watch clock, with the travel time of
        // the sound between the devices in it.
        ambient.add(offset: found.arrival - watchStart, at: watchStart)
        let text = mode == "known" ? String(localized: "워치 연결됨, 소리로 시계 맞춤") : String(localized: "워치 연결됨, 시계 찾는 중")
        if text != ambientStatus {
            ambientStatus = text
            DispatchQueue.main.async { self.status = text }
        }
        DispatchQueue.main.async { self.linkDate = Date() }
        // The same piece of sound in the two channels of the iPhone.
        var stereo: Double?
        // The same time without the background, for the record only.
        var plain: Double?
        var phoneLevel = -200.0
        // A piece from shortly before the sound. The quietest of these
        // pieces make the background.
        let before = found.arrival - Self.backgroundLead
        let quietLeft = monitor.leftRing.read(from: before, count: piece.count)
        let quietRight = monitor.rightRing.read(from: before, count: piece.count)
        if let quietLeft, let quietRight {
            stereoBackground.add(left: quietLeft.samples, right: quietRight.samples, time: before)
        }
        let background = stereoBackground.current
        if let left = monitor.leftRing.read(from: found.arrival, count: piece.count),
           let right = monitor.rightRing.read(from: found.arrival, count: piece.count) {
            plain = StereoJudge.timeDifference(left: left.samples, right: right.samples)
            stereo = background == nil ? plain : StereoJudge.timeDifference(left: left.samples, right: right.samples, background: background?.cross)
            let power = left.samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(left.samples.count, 1))
            phoneLevel = 10 * log10(Double(max(power, 1e-20)))
        }
        // The level of the same piece at the watch, on the scale of its
        // own samples. The sound that the watch sends has no scale.
        let watchLevel = (message["rms"] as? Double).flatMap { $0 > 0 ? 20 * log10($0) : nil } ?? -200
        let axis = DispatchQueue.main.sync { self.monitor.stereoAxes?[.long] }
        // The sound ring of the iPhone holds the left channel, so `tau`
        // is the time at the watch minus the time at the left channel.
        if AmbientDump.isOn {
            // The two channels with some sound before and after the piece,
            // so that the study sees the sound that came a little earlier
            // or later at the iPhone.
            let lead = 0.03
            let count = piece.count + Int(2 * lead * PairMath.sampleRate)
            if let left = monitor.leftRing.read(from: found.arrival - lead, count: count),
               let right = monitor.rightRing.read(from: found.arrival - lead, count: count) {
                var pieces: [(kind: String, samples: [Float], start: Double)] = [("watch", piece, watchStart), ("left", left.samples, left.start), ("right", right.samples, right.start)]
                if let quietLeft, let quietRight {
                    pieces += [("quietLeft", quietLeft.samples, quietLeft.start), ("quietRight", quietRight.samples, quietRight.start)]
                }
                ambientDump.add(id: ambientCount, pieces: pieces,
                                rate: PairMath.sampleRate, notes: String(format: "tau=%.6f level=%.0f wrms=%.1f", watchStart - found.arrival, level, watchLevel))
            }
        }
        // The counts of the moves of each device, and 1 while it moves.
        // A place from sounds holds only between two moves.
        let own = monitor.moveStatus
        log(String(format: "ambient: watch=%.6f tau=%.6f stereo=%@ top=%.1f flat=%.2f score=%.2f contrast=%.2f level=%.0f clock=%@ uwb=%@ phoneMoves=%d phoneMoving=%d watchMoves=%d watchMoving=%d phone=%.0f back=%@ plain=%@ wrms=%.1f",
                   watchStart, watchStart - found.arrival, stereo.map { String(format: "%+.1f", $0 * 1_000_000) } ?? "none",
                   axis?.bearing ?? -1, axis?.level ?? -1, found.match.score, found.match.contrast, level, mode,
                   UWBRanger.freshDistance().map { String(format: "%.3f", $0) } ?? "none",
                   own.count, own.movingSince == nil ? 0 : 1, message["moves"] as? Int ?? -1, message["moving"] == nil ? 0 : 1, phoneLevel,
                   background.map { String(format: "%.0f", $0.level) } ?? "none",
                   plain.map { String(format: "%+.1f", $0 * 1_000_000) } ?? "none", watchLevel), isFrequent: true)
        guard let stereo, let axis else { return none }
        guard phoneLevel >= (background.map { $0.level + StereoBackground.minAbove } ?? Self.minPhoneLevel) else {
            // The time between the channels is not from this sound.
            watchPlace.addQuiet()
            return none
        }
        let watchMoves = message["moves"] as? Int ?? 0
        let isMoving = own.movingSince != nil || message["moving"] != nil
        watchPlace.assumedLeft = Self.wristAngle < 0
        watchPlace.add(time: watchStart, tau: watchStart - found.arrival, stereo: stereo, top: axis.bearing, score: found.match.score,
                       uwb: UWBRanger.freshDistance(), phoneMoves: own.count, watchMoves: watchMoves, isMoving: isMoving)
        // The radar. The iPhone alone gives two mirror bearings. A sure
        // place of the watch picks one of them. Weak and quiet sounds
        // give a stereo time that is noise, so they stay off the radar.
        guard let both = StereoBearing.bearings(time: stereo, leftBearing: axis.bearing) else { return none }
        guard !isMoving, found.match.score >= WatchPlace.minScore, level >= Self.minRadarLevel else {
            // The watch moves, or it heard the sound badly, so the time at
            // the watch tells nothing. The time between the two channels
            // of the iPhone is still good while the iPhone rests: the sound
            // is loud enough there. The track of the source tells the side.
            //
            // Basis, record of 2026-12-08 (`recordings/2026-12-08-truth`,
            // `ALONE=1 place`): 46 such sounds next to 160 with the watch.
            // Of the 34 in parts with a known source, 23 got a side and
            // 11 stayed at two bearings. 21 sides were right. The other
            // 2 were the last sound of a part of the Mac with the stereo
            // time of the voice of the user, who spoke next.
            guard own.movingSince == nil else { return none }
            let reason = message["moving"] != nil ? "the watch moves" : found.match.score < WatchPlace.minScore ? "weak match" : "quiet at the watch"
            return aloneReply(first: both.0, second: both.1, top: axis.bearing, level: level,
                              isAnomalous: message["anomalous"] as? Bool ?? false, reason: reason)
        }
        var bearings = [both.0, both.1]
        // The mirror image stays on the radar, faint, while the place of
        // the watch is only likely.
        var mirror: Double?
        // The source of the sound. Its track sums the evidence of all its
        // sounds, from each place where the watch was. So it can tell the
        // side when this one sound can not, and before a new place of the
        // watch is known.
        let part = watchPlace.part(phoneMoves: own.count, watchMoves: watchMoves)
        let odds = watchPlace.odds(time: watchStart, tau: watchStart - found.arrival, stereo: stereo, top: axis.bearing,
                                   phoneMoves: own.count, watchMoves: watchMoves)
        // The tracks count time on the clock of this iPhone, because the
        // sounds that the iPhone alone measured go into them too.
        let trackTime = ProcessInfo.processInfo.systemUptime
        let track = sources.add(time: trackTime, first: both.0, second: both.1, top: axis.bearing, part: part,
                                logOdds: odds?.logOdds, isAssumed: odds?.isAssumed ?? true)
        peerLock.lock()
        flippedParts = sources.flipped
        lastTrackSound = trackTime
        peerLock.unlock()
        let single = watchPlace.bearing(time: watchStart, tau: watchStart - found.arrival, stereo: stereo, top: axis.bearing,
                                        phoneMoves: own.count, watchMoves: watchMoves, isFlipped: sources.isFlipped(part))
        var origin = "iPhone"
        if let track, track.isSure || single?.isSure != true {
            bearings = [track.bearing]
            mirror = track.isSure ? nil : track.mirror
            origin = String(format: "track %d, score %.1f", track.track, track.score)
        } else if let single {
            bearings = [single.bearing]
            if !single.isSure {
                mirror = SourceTracks.gap(both.0, single.bearing) > SourceTracks.gap(both.1, single.bearing) ? both.0 : both.1
            }
            origin = "place"
        }
        // A source near one device is louder there than a far source is.
        var near: NearJudge.Side?
        var nearNote = ""
        if watchLevel > -150, let result = nearJudge.add(raw: watchLevel - phoneLevel, time: watchStart) {
            near = result.near
            nearNote = String(format: ", level difference %+.1f dB above the usual one%@", result.excess, near.map { ", near the \($0 == .watch ? "watch" : "iPhone")" } ?? "")
        }
        log(String(format: "ambient: radar %@%@ (iPhone alone: %.0f or %.0f), level %.0f dB, from %@%@", bearings.map { String(format: "%.0f", $0) }.joined(separator: " or "),
                   mirror.map { String(format: ", less likely %.0f", $0) } ?? "", both.0, both.1, level, origin, nearNote), isFrequent: true)
        radarCount += 1
        if radarCount % 20 == 0 { log("ambient: sources " + sources.summary, isFrequent: true) }
        let counts = (all: sources.count, decided: sources.decided)
        DispatchQueue.main.async {
            if self.sourceCounts?.all != counts.all || self.sourceCounts?.decided != counts.decided { self.sourceCounts = counts }
        }
        var estimate = PairEstimate(bearings: bearings, date: Date(), level: level, isAnomalous: message["anomalous"] as? Bool ?? false, distance: nil)
        estimate.mirror = mirror
        estimate.near = near
        DispatchQueue.main.async { self.monitor.setPairEstimate(estimate) }
        var reply: [String: Any] = ["bearings": bearings]
        if let mirror { reply["mirror"] = mirror }
        if let near { reply["near"] = near.rawValue }
        return reply
    }

    /// Runs on the work queue. Compares the sound piece from the watch with
    /// the recording of the iPhone and returns the compass bearings.
    private func handleEvent(_ message: [String: Any]) -> [String: Any] {
        if SoundMonitor.isBeaconless { return handleAmbientEvent(message) }
        guard let watchStart = message["start"] as? Double, let data = message["audio"] as? Data,
              let offset = fine.offset(at: watchStart) else { return ["bearings": [Double]()] }
        let piece = Self.decode(data)
        let distance = Self.distance
        if let level = message["level"] as? Double { sideGate.add(level) }
        // The same sound can reach the iPhone earlier or later by the travel
        // time between the devices. One more millisecond covers the sync error.
        let margin = Int(((distance / PairMath.speedOfSound + 0.001) * PairMath.sampleRate).rounded(.up))
        let phoneStart = watchStart + offset
        // A steady note repeats after one period, so the search covers only
        // the time differences that the distance allows.
        let maxShift = (distance / PairMath.speedOfSound + 0.0002) * PairMath.sampleRate
        guard let window = monitor.ring.read(
                from: phoneStart - Double(margin) / PairMath.sampleRate, count: piece.count + 2 * margin),
              let match = PairMath.findWeighted(piece, in: window.samples, maxShift: maxShift) else {
            log("event: the iPhone has no sound for that time", isFrequent: true)
            return ["bearings": [Double]()]
        }
        // The watch heard the piece at `phoneStart` on the iPhone clock. The
        // iPhone heard it at the place of the match.
        let phoneArrival = window.start + match.position / PairMath.sampleRate
        let measuredTdoa = phoneStart - phoneArrival

        // A quiet sound has a low score, because the noise of each
        // microphone is a large part of it. It still stands above the places
        // where no common sound can be. A weaker result counts when the
        // sound before it gave the same time difference: noise does not
        // give the same value two times.
        let isClear = match.score >= Self.minEventScore || match.contrast >= Self.minEventContrast
        weakEvents.removeAll { phoneStart - $0.time > 3.5 }
        let isRepeat = match.contrast >= Self.minRepeatContrast
            && weakEvents.contains { abs($0.tdoa - measuredTdoa) <= 0.00015 }
        if match.contrast >= Self.minRepeatContrast { weakEvents.append((phoneStart, measuredTdoa)) }
        guard isClear || isRepeat else {
            log(String(format: "event: score %.2f, contrast %.2f, level %.0f dB, too low", match.score, match.contrast, message["level"] as? Double ?? 0), isFrequent: true)
            return ["bearings": [Double]()]
        }

        // The level of the same piece of sound at the two devices. A near
        // source is louder at the nearer device, which gives its distance.
        let matchIndex = min(max(Int(match.position.rounded()), 0), window.samples.count - piece.count)
        let phoneRMS = Self.rms(window.samples[matchIndex..<(matchIndex + piece.count)])
        var rawLevel: Double?
        var gain = 0.0
        var measuredLevel: Double?
        if let watchRMS = message["rms"] as? Double, watchRMS > 0, phoneRMS > 0 {
            let raw = 20 * log10(watchRMS / phoneRMS)
            // A source at the same distance from both devices has no time
            // difference. Only such a sound shows the microphone difference.
            let isBroadside = abs(measuredTdoa * PairMath.speedOfSound) < 0.15 * distance
            gain = learnGain(raw, isBroadside: isBroadside)
            rawLevel = raw
            measuredLevel = raw - gain
        }

        // One measurement of music moves with the echoes of the room. The
        // middle value of the three newest quiet sounds is steadier. An
        // abnormal sound is a new source, so it starts again.
        let isAnomalousSound = message["anomalous"] as? Bool ?? true
        if isAnomalousSound { recentEvents = [] }
        recentEvents.append((phoneStart, measuredTdoa, measuredLevel))
        recentEvents.removeAll { phoneStart - $0.time > 3.5 }
        if recentEvents.count > 3 { recentEvents.removeFirst(recentEvents.count - 3) }
        func middle(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.sorted()[values.count / 2]
        }
        let tdoa = middle(recentEvents.map { $0.tdoa }) ?? measuredTdoa
        let difference = middle(recentEvents.compactMap { $0.level })

        guard var axisAngle = PairMath.axisAngle(tdoa: tdoa, distance: distance) else { return ["bearings": [Double]()] }
        var range: Double?
        if let difference, let location = PairMath.locate(tdoa: tdoa, levelDifference: difference, distance: distance) {
            axisAngle = location.axisAngle
            range = location.range
        }
        log(String(format: "event: score %.2f, contrast %.2f, level %.0f dB, time difference %.2f ms (now %.2f) of %.2f, level difference %.1f dB (raw %.1f, microphones %.1f), angle %.0f, range %@, device distance %.2f m",
                   match.score, match.contrast, message["level"] as? Double ?? 0, tdoa * 1000, measuredTdoa * 1000, distance / PairMath.speedOfSound * 1000,
                   difference ?? 0, rawLevel ?? 0, gain, axisAngle,
                   range.map { String(format: "%.2f m", $0) } ?? "far", distance), isFrequent: true)

        let (phoneHeading, scanBearing, stereoAxes) = DispatchQueue.main.sync {
            (self.monitor.heading, self.monitor.source?.bearing, self.monitor.stereoAxes)
        }
        // The direction to the watch comes from the compass of the iPhone.
        // The compass of the watch turns with the wrist, and the place of
        // the watch does not, so it is only the fallback.
        guard let heading = phoneHeading ?? message["heading"] as? Double else { return ["bearings": [Double]()] }
        var toCenter = heading + Self.watchAngle
        var axisSource = phoneHeading != nil ? "compass of the iPhone" : "compass of the watch"
        // The tracked place of the watch does not turn with the iPhone.
        var isTracked = false
        if Self.isAngleAutomatic, let place = tracker.place, place.spread <= Self.sureSpread {
            toCenter = place.bearing
            axisSource = "tracker"
            isTracked = true
        }
        // The watch turns around its middle. Its microphone is at the side,
        // so the end of the axis moves a little with the watch.
        let axisBearing = PairMath.axisBearing(
            toCenter: toCenter, distance: distance, microphone: message["microphone"] as? Double, offset: Self.watchMicrophoneOffset)
        log(String(format: "event: axis %.0f from the %@ (heading %.0f), microphone of the watch %@",
                   axisBearing, axisSource, heading,
                   (message["microphone"] as? Double).map { String(format: "at %.0f", $0) } ?? "unknown"), isFrequent: true)
        let both = PairMath.bearings(axisBearing: axisBearing, axisAngle: axisAngle)
        var bearings = [both.0, both.1]
        let level = message["level"] as? Double ?? 0
        let isAnomalous = isAnomalousSound
        // The estimate from turning the body tells the two sides apart. It
        // belongs to the abnormal sound, not to a quiet sound.
        if isAnomalous, let scanBearing {
            func gap(_ a: Double, _ b: Double) -> Double {
                abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
            }
            bearings = [gap(both.0, scanBearing) <= gap(both.1, scanBearing) ? both.0 : both.1]
        }
        // With a tracked place the line between the devices is known for
        // each sound. When it turns, the real bearing stays and the mirror
        // bearing moves, so the sounds before this one tell them apart.
        if isTracked, let real = bearingMap.add(both, time: SoundMonitor.now()), bearings.count == 2 {
            bearings = [real]
            log(String(format: "event: the map of bearings picks %.0f of %.0f and %.0f", real, both.0, both.1), isFrequent: true)
        }
        // The stereo recording of the iPhone tells the two mirror places
        // apart. This is an experiment that the user turns on in the settings.
        if bearings.count == 2, Self.isSideCheckEnabled, let stereoAxes {
            let now = SoundMonitor.now()
            if let known = sideResult, now - known.lastUse <= Self.sideGap, now - known.time <= Self.sideHold,
               abs(known.axisAngle - axisAngle) <= Self.sideAngleLimit,
               let state = stereoAxes[known.axis], state.level >= StereoJudge.minLevel,
               let one = StereoJudge.pick(known.side, from: both, leftBearing: state.bearing) {
                bearings = [one]
                sideResult = (known.axis, known.side, known.time, now, axisAngle)
            } else if !sideGate.allows(level: level, isAnomalous: isAnomalous) {
                // A weak sound is not worth 3 seconds without the normal listening.
                log(String(format: "mirror check: not started, level %.0f dB is below %.0f dB", level, sideGate.threshold), isFrequent: true)
            } else if let axis = StereoJudge.bestAxis(for: both, axes: stereoAxes) {
                startSideCheck(axis: axis, axisAngle: axisAngle)
            }
        }
        let estimate = PairEstimate(bearings: bearings, date: Date(), level: level, isAnomalous: isAnomalous, distance: range, axisBearing: axisBearing)
        DispatchQueue.main.async { self.monitor.setPairEstimate(estimate) }
        var reply: [String: Any] = ["bearings": bearings, "axis": axisBearing]
        if let range { reply["range"] = range }
        return reply
    }

    /// Meters from the middle of the watch to its microphone.
    private static let watchMicrophoneOffset = 0.019

    /// The experiment that tells the two mirror places of a sound apart with
    /// the stereo recording of the iPhone. A setting on the iPhone.
    static var isSideCheckEnabled: Bool {
        UserDefaults.standard.bool(forKey: "frontBackCheck")
    }
    /// Seconds without a sound from the same place after which the result
    /// of a check is no longer used.
    private static let sideGap = 6.0
    /// Seconds after which a result is too old in any case.
    private static let sideHold = 45.0
    /// Degrees. A sound at a different angle is a different source.
    private static let sideAngleLimit = 25.0
    /// Seconds between two checks. The clocks need the time between them.
    private static let sideCheckInterval = 12.0
    /// The last result. Only the work queue uses these values.
    private var sideResult: (axis: StereoAxis, side: StereoJudge.Side, time: Double, lastUse: Double, axisAngle: Double)?
    private var lastSideCheck = -Double.infinity
    private var isSideCheckRunning = false
    /// Keeps weak sounds from starting a check. Only the work queue uses it.
    private var sideGate = SideCheckGate()

    /// Runs on the work queue.
    private func startSideCheck(axis: StereoAxis, axisAngle: Double) {
        let now = SoundMonitor.now()
        guard !isSideCheckRunning, now - lastSideCheck >= Self.sideCheckInterval else { return }
        isSideCheckRunning = true
        lastSideCheck = now
        DispatchQueue.main.async {
            self.log("mirror check: started on the \(axis.rawValue) axis", isFrequent: true)
            self.monitor.checkSide(axis: axis) { side, note in
                self.work.async {
                    let end = SoundMonitor.now()
                    self.isSideCheckRunning = false
                    self.lastSideCheck = end
                    if let side { self.sideResult = (axis, side, end, end, axisAngle) }
                    self.log("mirror check: \(side.map { "\($0.rawValue) channel first" } ?? "not clear") (\(note))")
                }
            }
        }
    }

    /// The two microphones do not have the same sensitivity. A source at the
    /// same distance from both devices has the same level at both, near or
    /// far, so its level difference is the difference between the
    /// microphones. This keeps an average of it and returns the average.
    /// Runs on the work queue.
    private func learnGain(_ difference: Double, isBroadside: Bool) -> Double {
        let defaults = UserDefaults.standard
        var samples = defaults.array(forKey: "micGainSamples") as? [Double] ?? []
        if isBroadside {
            samples.append(difference)
            if samples.count > 25 { samples.removeFirst() }
            defaults.set(samples, forKey: "micGainSamples")
        }
        // The middle value, so one unusual sound changes nothing.
        return samples.isEmpty ? 0 : samples.sorted()[samples.count / 2]
    }

    #endif
}
