import Foundation

// Checks of the clock from sounds.
var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "PASS" : "FAIL", name)
    if !ok { failures += 1 }
}

var clock = AmbientClock()
check(clock.offset(at: 0) == nil, "no sounds give no clock")
for k in 0..<3 { clock.add(offset: 100.0 + 0.001 * Double(k), at: Double(k)) }
check(clock.offset(at: 3) == nil, "three sounds are too few")
clock.add(offset: 100.0015, at: 3)
check(abs((clock.offset(at: 4) ?? 0) - 100.001) < 0.001, "four sounds that agree give the clock")
check(clock.offset(at: 70) == nil, "old sounds do not count")

var mixed = AmbientClock()
for k in 0..<8 { mixed.add(offset: k % 2 == 0 ? 50.0 : 50.03, at: Double(k)) }
check(mixed.offset(at: 8) == nil, "sounds that do not agree give no clock")

var mostly = AmbientClock()
for k in 0..<12 { mostly.add(offset: k == 5 ? 7.05 : 7.0 + 0.0005 * Double(k % 3), at: Double(k)) }
check(abs((mostly.offset(at: 12) ?? 0) - 7.0005) < 0.001, "one wrong sound in twelve does not stop the clock")
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
