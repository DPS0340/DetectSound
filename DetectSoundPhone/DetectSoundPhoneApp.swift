import SwiftUI

@main
struct DetectSoundPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    // The recording test compares with UWB, and UWB stops
                    // when the screen locks. So the screen stays on.
                    if UserDefaults.standard.bool(forKey: "beaconDump") {
                        UIApplication.shared.isIdleTimerDisabled = true
                    }
                }
        }
    }
}
