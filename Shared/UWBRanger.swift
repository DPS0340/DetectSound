import Foundation
import NearbyInteraction

/// Measures the distance between the iPhone and the watch with the Ultra
/// Wideband (UWB) chips of the two devices.
///
/// Each device has a session with a token. The devices exchange the tokens
/// through `PairLink`, and each session then measures the distance to the
/// other device several times per second. The system sets the exact rate.
///
/// Call the methods on the main thread. `freshDistance()` and `tokenData`
/// are safe on all threads.
final class UWBRanger: NSObject, ObservableObject, NISessionDelegate {
    /// Newest distance in meters. `nil` without a recent measurement.
    @Published private(set) var distance: Double?
    @Published private(set) var status = String(localized: "대기")

    /// Receives lines for the diagnosis record.
    /// The second value is `true` for a line that comes often.
    var onLog: ((String, Bool) -> Void)?

    static var isSupported: Bool {
        NISession.deviceCapabilities.supportsPreciseDistanceMeasurement
    }

    /// Seconds after which a measurement is too old to use.
    private static let maxAge = 2.0
    private static let storeLock = NSLock()
    private static var latest: (distance: Double, time: Double)?

    /// The newest distance in meters, or `nil` when no measurement is recent.
    /// The caller then uses the distance from the settings.
    static func freshDistance() -> Double? {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard let latest, ProcessInfo.processInfo.systemUptime - latest.time <= maxAge else { return nil }
        return latest.distance
    }

    private var session: NISession?
    private var peerToken: NIDiscoveryToken?
    private var peerData: Data?
    private var isDenied = false
    private var retries = 0
    private static let maxRetries = 5
    private var lastLogTime = 0.0
    private var staleTimer: Timer?
    private let tokenLock = NSLock()
    private var cachedToken: Data?

    /// The token of this device for the other device. `nil` when UWB is not
    /// available.
    var tokenData: Data? {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return cachedToken
    }

    private func setToken(_ data: Data?) {
        tokenLock.lock()
        cachedToken = data
        tokenLock.unlock()
    }

    /// Makes the session. The measurement starts when the token of the other
    /// device arrives.
    func prepare() {
        guard Self.isSupported else {
            status = String(localized: "이 기기는 UWB 거리 측정을 지원하지 않음")
            return
        }
        guard !isDenied, session == nil else { return }
        let session = NISession()
        session.delegate = self
        self.session = session
        let abilities = NISession.deviceCapabilities
        onLog?("uwb: this device can measure distance=\(abilities.supportsPreciseDistanceMeasurement) direction=\(abilities.supportsDirectionMeasurement) camera assistance=\(abilities.supportsCameraAssistance)", false)
        if let token = session.discoveryToken {
            setToken(try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true))
        }
        status = String(localized: "상대 기기를 기다리는 중")
        if let peerToken {
            session.run(NINearbyPeerConfiguration(peerToken: peerToken))
        }
        if staleTimer == nil {
            staleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self, self.distance != nil, Self.freshDistance() == nil else { return }
                self.distance = nil
                if self.session != nil { self.status = String(localized: "측정이 멈춤, 기본값 사용") }
            }
        }
    }

    /// Starts the measurement with the token of the other device.
    func setPeer(_ data: Data) {
        prepare()
        guard let session, data != peerData,
              let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: data) else { return }
        peerData = data
        peerToken = token
        session.run(NINearbyPeerConfiguration(peerToken: token))
        onLog?("uwb: measurement started", false)
    }

    func stop() {
        session?.invalidate()
        session = nil
        peerToken = nil
        peerData = nil
        setToken(nil)
        staleTimer?.invalidate()
        staleTimer = nil
        distance = nil
        if Self.isSupported, !isDenied { status = String(localized: "대기") }
    }

    // MARK: - NISessionDelegate

    func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard session === self.session, let meters = nearbyObjects.compactMap({ $0.distance }).first else { return }
        let value = Double(meters)
        let now = ProcessInfo.processInfo.systemUptime
        Self.storeLock.lock()
        Self.latest = (value, now)
        Self.storeLock.unlock()
        distance = value
        status = String(localized: "측정 중")
        retries = 0
        if now - lastLogTime >= 5 {
            lastLogTime = now
            // The direction is in the frame of this device. `nil` when the
            // device cannot measure it or the other device is out of view.
            let object = nearbyObjects.first { $0.distance != nil }
            let direction = object?.direction.map { String(format: "%.2f %.2f %.2f", $0.x, $0.y, $0.z) } ?? "none"
            onLog?(String(format: "uwb: distance %.2f m, direction %@", value, direction), true)
        }
    }

    func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        guard session === self.session else { return }
        switch reason {
        case .timeout:
            // The other device was out of reach for a time. Try again.
            onLog?("uwb: the other device timed out", false)
            if let peerToken { session.run(NINearbyPeerConfiguration(peerToken: peerToken)) }
        case .peerEnded:
            onLog?("uwb: the other device ended its session", false)
            peerData = nil
            peerToken = nil
            status = String(localized: "상대 기기를 기다리는 중")
        @unknown default:
            break
        }
    }

    func sessionWasSuspended(_ session: NISession) {
        guard session === self.session else { return }
        onLog?("uwb: suspended", false)
        status = String(localized: "앱이 화면에 없어서 측정이 멈춤")
    }

    func sessionSuspensionEnded(_ session: NISession) {
        guard session === self.session else { return }
        onLog?("uwb: suspension ended", false)
        if let peerToken { session.run(NINearbyPeerConfiguration(peerToken: peerToken)) }
    }

    func session(_ session: NISession, didInvalidateWith error: Error) {
        guard session === self.session else { return }
        onLog?("uwb: session ended: \(error.localizedDescription)", false)
        self.session = nil
        setToken(nil)
        if (error as? NIError)?.code == .userDidNotAllow {
            isDenied = true
            status = String(localized: "권한이 꺼져 있음 (설정에서 허용)")
            return
        }
        guard retries < Self.maxRetries else {
            status = String(localized: "UWB를 쓸 수 없음, 기본값 사용")
            return
        }
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.prepare()
        }
    }
}
