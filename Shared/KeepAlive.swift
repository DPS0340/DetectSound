#if os(watchOS)
import Foundation
import HealthKit

/// Keeps the watch app active while the wrist is down.
///
/// watchOS puts an app in the background when the screen goes dark, and the
/// iPhone is then not reachable. An app with a running workout session stays
/// active. This session records nothing and saves no workout.
final class KeepAlive: NSObject, HKWorkoutSessionDelegate {
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var isStarting = false
    var onLog: ((String) -> Void)?

    var isActive: Bool { session != nil }

    /// Call on the main thread.
    func start() {
        guard session == nil, !isStarting else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            onLog?("keep alive: Health is not available on this device")
            return
        }
        isStarting = true
        // A workout session needs the permission to write workouts, also when
        // the app saves none.
        store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: []) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isStarting = false
                if let error {
                    self.onLog?("keep alive: permission request failed: \(error.localizedDescription)")
                    return
                }
                self.begin()
            }
        }
    }

    private func begin() {
        guard session == nil else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .other
        configuration.locationType = .indoor
        do {
            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            session.delegate = self
            session.startActivity(with: Date())
            self.session = session
            onLog?("keep alive: session started")
        } catch {
            onLog?("keep alive: session did not start: \(error.localizedDescription)")
        }
    }

    /// Call on the main thread.
    func stop() {
        guard let session else { return }
        session.end()
        self.session = nil
        onLog?("keep alive: session ended")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        onLog?("keep alive: state \(fromState.rawValue) -> \(toState.rawValue)")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        onLog?("keep alive: failed: \(error.localizedDescription)")
        DispatchQueue.main.async {
            if self.session === workoutSession { self.session = nil }
        }
    }
}
#endif
