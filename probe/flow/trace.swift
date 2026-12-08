import Foundation

/// Prints the real place and the place of the tracker without rests for
/// one run of the wave, each half second.
func trace(seed: Int, beacons: Bool) {
    var random = Noise(seed: UInt64(seed) &* 7919)
    let angle = random.uniform() * 2 * .pi, radius = 0.25 + random.uniform() * 0.35
    var world = FlowWorld(east: radius * sin(angle), north: radius * cos(angle), seed: UInt64(seed), frameError: off.contains("frame") ? 0 : 10)
    if off.contains("bias") { world.biasLevel = 0; world.biasRamp = 0 }
    if off.contains("noise") { world.sampleNoise = 0 }
    if off.contains("scale") { world.scaleError = 0; world.turnError = 0 }
    if off.contains("clock") { world.clockError = 0 }
    if off.contains("echo") { world.echoShare = 0 }
    let ready = addStart(&world, random: &random)
    let direction = random.uniform() * 2 * .pi
    world.add(Segment(kind: .wave, start: ready, duration: 8, east: 0.25 * sin(direction), north: 0.25 * cos(direction),
                      amplitude: 0.15, frequency: 1.2, angle: random.uniform() * 2 * .pi))
    world.prepare()
    var beaconTime = random.uniform()
    while beaconTime < ready + 14 {
        if beacons || beaconTime < ready - 1.5 { world.beacon(at: beaconTime) }
        beaconTime += 1.0 + random.uniform() * 0.1
    }
    var time = ready - 1
    while time < ready + 12 {
        world.run(until: time + FlowTracker.lag)
        let at = world.flow.time ?? time
        let place = world.flow.place
        print(String(format: "t %+5.2f  real %5.1f deg %.3f m   tracker %5.1f deg %.3f m spread %4.1f  %@", at - ready, world.bearing(at: at), world.range(at: at),
                     place?.bearing ?? -1, place?.distance ?? -1, place?.spread ?? -1, world.flow.isMoving ? "moving" : ""))
        time += 0.5
    }
}
