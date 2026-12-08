import CoreLocation
import CoreMotion
#if os(watchOS)
import WatchKit
#endif

/// Keeps the most recent location, so each alert can record where it happened.
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var last: CLLocationCoordinate2D?
    /// Called with the compass heading in degrees, 0 is north, clockwise.
    var onHeading: ((Double) -> Void)?
    private let motion = CMMotionManager()
    /// Compass bearing of the top edge of the screen from the motion
    /// sensors, or `nil` when the device gives none. Used on the main thread.
    private(set) var motionHeading: Double?
    /// For each axis of the device: the compass bearing of the end where the
    /// left channel of a stereo recording is, and how level the axis is (1
    /// when it lies along the ground, 0 when it stands upright). `nil`
    /// without motion sensors.
    private(set) var stereoAxes: [StereoAxis: (bearing: Double, level: Double)]?
    private var compassHeading: Double?
    private var lastNote = 0.0
    /// Test of the place of the watch from its own move (launch argument
    /// `-moveTest YES`): each move from a rest to a rest goes to the record.
    private let isMoveTest = UserDefaults.standard.bool(forKey: "moveTest")
    /// Meters. A longer move from a rest to a rest is a wrong measure.
    private static let maxStroke = 1.0
    /// Finds each move of this device from a rest to a rest.
    private var strokes = StrokeTracker()
    /// Points of the way of a move that go to the tracker.
    private static let maxPathPoints = 40
    private let moveLock = NSLock()
    private var moveCount = 0
    private var movingSince: Double?
    /// Called on the main thread with each move of this device.
    var onMove: ((DeviceMove) -> Void)?
    private var motionCount = 0
    /// The sensor values of the test, for a study on the Mac.
    private var recordHandle: FileHandle?
    private var recordLines = ""
    private static var didOpenRecord = false
    private var gyroFrame = GyroFrame()
    /// The number of the gyroscope frame, see `DeviceMove.frameID`. The
    /// frame is new with each start of the app and after each pause of the
    /// sensors, because the frame does not see a turn during a pause.
    private var frameID = Int.random(in: 1...1_000_000_000)
    private var lastSample: Double?
    /// The top edge of the screen in the gyroscope frame: its bearing in
    /// degrees, clockwise, and the number of the frame. `nil` while the
    /// screen stands upright or before the first sensor value. Use it on
    /// the main thread.
    private(set) var ownTop: (bearing: Double, frameID: Int)?
    /// Holds the heading while a magnet is near the watch.
    private var magnet = MagnetGuard(earth: UserDefaults.standard.object(forKey: "earthField") as? Double ?? 50)
    private var savedEarth = 0.0
    private var lastSave = 0.0
    /// µT. The size of the magnetic field at the last sample.
    private var fieldSize: Double?
    /// Degrees from true north to magnetic north here, clockwise. From the
    /// compass of the system, which knows it from the location.
    private var declination = 0.0
    /// The heading from the motion sensors before the guard changed it.
    private var plainHeading: Double?
    /// Degrees. How far off the system says its compass can be.
    private var compassAccuracy: Double?
    /// `true` while a magnet near the watch makes its compass wrong.
    private(set) var isCompassDisturbed = false
    /// `true` when the heading is right although a magnet is near, because
    /// the gyroscope holds it from the last time with a normal field.
    private(set) var isHeadingHeld = false
    /// The top edge of the screen in the gyroscope frame, for the last
    /// seconds: compass-like bearing in degrees and how level the edge is.
    private var tops: [(time: Double, bearing: Double, level: Double)] = []

    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
        // The motion sensors give the direction of each axis of the device
        // against true north. The bearing of the top edge of the screen
        // does not depend on how the device lies in the hand or on the wrist.
        if motion.isDeviceMotionAvailable, CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical) {
            // The sum of a move and the turn from the gyroscope need 50
            // values in a second. The compass needs 10.
            let isMoveTest = self.isMoveTest
            motion.deviceMotionUpdateInterval = 0.02
            if isMoveTest {
                print("[move] test on: hold the watch still, move it, hold it still")
                openRecord()
            }
            motion.startDeviceMotionUpdates(using: .xTrueNorthZVertical, to: .main) { [weak self] data, _ in
                guard let self, let data else { return }
                let matrix = data.attitude.rotationMatrix
                let stroke = self.track(data)
                if isMoveTest { self.record(data, stroke: stroke) }
                self.motionCount += 1
                if self.motionCount % 5 != 0 { return }
                var heading = Self.bearing(of: matrix)
                self.plainHeading = heading
                #if os(watchOS)
                // Beside a magnet the heading turns only with the gyroscope.
                self.isCompassDisturbed = self.magnet.isDisturbed
                self.isHeadingHeld = self.magnet.isDisturbed && self.magnet.hasFix
                heading = heading.map { (($0 + self.magnet.correction).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
                #endif
                self.motionHeading = heading
                // Row 2 is the axis to the top end. Row 1 is the axis to
                // the right side of the screen. In the reference, x is
                // north and y is west.
                func axis(_ north: Double, _ west: Double) -> (bearing: Double, level: Double) {
                    let bearing = atan2(-west, north) * 180 / .pi
                    return ((bearing + 360).truncatingRemainder(dividingBy: 360), (north * north + west * west).squareRoot())
                }
                self.stereoAxes = [.long: axis(matrix.m21, matrix.m22), .short: axis(matrix.m11, matrix.m12)]
                #if os(watchOS)
                if let heading = self.motionHeading { self.onHeading?(heading) }
                #endif
                self.note()
            }
        } else {
            print("[compass] no motion heading on this device")
        }
    }

    /// The compass bearing of the top edge of the screen. The reference has
    /// x to true north, y to the west and z up. Row 2 of the matrix is the
    /// axis of the device from the bottom edge to the top edge.
    private static func bearing(of matrix: CMRotationMatrix) -> Double? {
        var north = matrix.m21
        var west = matrix.m22
        // A screen that stands upright has no top edge on the ground. Its
        // back then shows the direction that the user looks in.
        if (north * north + west * west).squareRoot() < 0.35 {
            let sign = matrix.m23 > 0 ? -1.0 : 1.0
            north = sign * matrix.m31
            west = sign * matrix.m32
        }
        guard (north * north + west * west).squareRoot() > 0.05 else { return nil }
        var bearing = atan2(-west, north) * 180 / .pi
        #if os(watchOS)
        // With the crown on the left side the screen is upside down.
        if WKInterfaceDevice.current().crownOrientation == .left { bearing += 180 }
        #endif
        return (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Follows the turn of the device with the gyroscope and looks at the
    /// size of the magnetic field. A row of the matrix is one axis of the
    /// device in the reference, where x is north, y is west and z is up.
    @discardableResult
    private func track(_ data: CMDeviceMotion) -> Stroke? {
        let matrix = data.attitude.rotationMatrix
        let turn = data.rotationRate
        let turnRate = (turn.x * turn.x + turn.y * turn.y + turn.z * turn.z).squareRoot()
        // The turn around the vertical line from the gyroscope alone. A
        // magnet near the watch moves the compass and with it north. The
        // gyroscope frame takes that turn of north out again.
        let yawRate = matrix.m13 * turn.x + matrix.m23 * turn.y + matrix.m33 * turn.z
        if let lastSample, data.timestamp - lastSample >= 0.5 { frameID += 1 }
        lastSample = data.timestamp
        gyroFrame.add(time: data.timestamp, axes: [(matrix.m11, matrix.m12), (matrix.m21, matrix.m22), (matrix.m31, matrix.m32)], yawRate: yawRate)
        let field = data.magneticField.field
        fieldSize = data.magneticField.accuracy == .uncalibrated ? nil : (field.x * field.x + field.y * field.y + field.z * field.z).squareRoot()
        // The field in the gyroscope frame. There the field of the earth
        // stays the same while the device moves.
        var vector: (north: Double, west: Double, up: Double)?
        if fieldSize != nil {
            let level = gyroFrame.steady(north: matrix.m11 * field.x + matrix.m21 * field.y + matrix.m31 * field.z,
                                         west: matrix.m12 * field.x + matrix.m22 * field.y + matrix.m32 * field.z)
            vector = (level.north, level.west, matrix.m13 * field.x + matrix.m23 * field.y + matrix.m33 * field.z)
        }
        magnet.add(time: data.timestamp, field: vector, declination: declination, turn: gyroFrame.turn, turnRate: turnRate)

        // The top edge of the screen in the gyroscope frame. With the crown
        // on the left side the screen is upside down.
        var top = gyroFrame.steady(north: matrix.m21, west: matrix.m22)
        #if os(watchOS)
        if WKInterfaceDevice.current().crownOrientation == .left { top = (-top.north, -top.west) }
        #endif
        if (top.north * top.north + top.west * top.west).squareRoot() > 0.35 {
            ownTop = ((atan2(-top.west, top.north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360), frameID)
        } else {
            ownTop = nil
        }

        // The acceleration without gravity, in the gyroscope frame, for the
        // moves of this device.
        let a = Self.acceleration(data)
        let g = 9.80665
        let level = gyroFrame.steady(north: (matrix.m11 * a.x + matrix.m21 * a.y + matrix.m31 * a.z) * g,
                                     west: (matrix.m12 * a.x + matrix.m22 * a.y + matrix.m32 * a.z) * g)
        let up = (matrix.m13 * a.x + matrix.m23 * a.y + matrix.m33 * a.z) * g
        let stroke = strokes.add(time: data.timestamp, north: level.north, east: -level.west, up: up, turnRate: turnRate)
        if let lost = strokes.takeLost() {
            report(DeviceMove(north: 0, east: 0, directionError: 0, lostSeconds: lost.seconds, start: lost.start))
        }
        if let stroke, stroke.size > Self.maxStroke {
            // An arm does not move this far between two rests. The sum of
            // the acceleration went wrong, so the move has no measure.
            report(DeviceMove(north: 0, east: 0, directionError: 0, lostSeconds: stroke.duration, start: stroke.start))
        } else if let stroke {
            // From the gyroscope frame to true north: first to the compass
            // frame, then the correction of the guard against a magnet.
            var angle = gyroFrame.turn
            let error = 15.0
            var isOwnFrame = false
            var northHint: Double?
            #if os(watchOS)
            // The watch gives the move in the gyroscope frame. Its compass
            // is only a hint, and only while no magnet is near or the guard
            // holds a note of north. The band of the watch can hold a
            // magnet, and then the compass is wrong at each place.
            if !magnet.isDisturbed || magnet.hasFix {
                northHint = (angle + magnet.correction * .pi / 180) * 180 / .pi
            }
            isOwnFrame = true
            angle = 0
            #endif
            func turned(_ north: Double, _ east: Double) -> (north: Double, east: Double) {
                (north * cos(angle) - east * sin(angle), east * cos(angle) + north * sin(angle))
            }
            // The sensors give 50 points in a second. The tracker needs
            // only the shape of the way.
            let step = max(1, Int((Double(stroke.path.count) / Double(Self.maxPathPoints)).rounded(.up)))
            var path: [PathPoint] = []
            for index in stroke.path.indices where index % step == 0 || index == stroke.path.count - 1 {
                let point = turned(stroke.path[index].north, stroke.path[index].east)
                path.append(PathPoint(time: stroke.path[index].time, north: point.north, east: point.east, up: stroke.path[index].up))
            }
            let end = turned(stroke.north, stroke.east)
            report(DeviceMove(north: end.north, east: end.east, up: stroke.up, directionError: error, lostSeconds: nil, start: stroke.start, path: path,
                              isOwnFrame: isOwnFrame, northHint: northHint, frameID: frameID))
        }
        // The tracker of the place reads this state from another thread.
        let since = strokes.movingSince
        moveLock.lock()
        movingSince = since
        moveLock.unlock()
        return stroke
    }

    /// The acceleration of the device without gravity, in the unit g, with
    /// the sign of the real motion. Core Motion gives the opposite sign: a
    /// device at rest with the screen up shows -1 g on the z axis, and a
    /// device that falls shows 0. Thus a device that speeds up along an axis
    /// shows a negative value on that axis.
    private static func acceleration(_ data: CMDeviceMotion) -> (x: Double, y: Double, z: Double) {
        let a = data.userAcceleration
        return (-a.x, -a.y, -a.z)
    }

    /// Gives the move its number and tells the tracker of the place.
    private func report(_ move: DeviceMove) {
        var move = move
        moveLock.lock()
        moveCount += 1
        move.number = moveCount
        moveLock.unlock()
        onMove?(move)
    }

    /// How many moves this device reported, and the start of the move that
    /// did not end yet (`nil` at rest). The time is on the clock of the
    /// sensors, which is also the clock of the sound. Safe on each thread.
    var moveStatus: (count: Int, movingSince: Double?) {
        moveLock.lock()
        defer { moveLock.unlock() }
        return (moveCount, movingSince)
    }

    /// Writes the sensor values to the record of the test of the moves.
    /// `stroke` is the move that ended at this sample.
    private func record(_ data: CMDeviceMotion, stroke: Stroke?) {
        let matrix = data.attitude.rotationMatrix
        let a = Self.acceleration(data)
        let g = 9.80665
        let north = (matrix.m11 * a.x + matrix.m21 * a.y + matrix.m31 * a.z) * g
        let west = (matrix.m12 * a.x + matrix.m22 * a.y + matrix.m32 * a.z) * g
        let up = (matrix.m13 * a.x + matrix.m23 * a.y + matrix.m33 * a.z) * g
        let turn = data.rotationRate
        let turnRate = (turn.x * turn.x + turn.y * turn.y + turn.z * turn.z).squareRoot()
        let yawRate = matrix.m13 * turn.x + matrix.m23 * turn.y + matrix.m33 * turn.z
        let steady = gyroFrame.steady(north: north, west: west)
        // The top edge of the screen in the gyroscope frame. With the crown
        // on the left side the screen is upside down.
        var top = gyroFrame.steady(north: matrix.m21, west: matrix.m22)
        #if os(watchOS)
        if WKInterfaceDevice.current().crownOrientation == .left { top = (-top.north, -top.west) }
        #endif
        let topLevel = (top.north * top.north + top.west * top.west).squareRoot()
        let topBearing = atan2(-top.west, top.north) * 180 / .pi
        tops.append((data.timestamp, topBearing, topLevel))
        tops.removeAll { data.timestamp - $0.time > 8 }

        let field = data.magneticField.field
        let fieldNorth = matrix.m11 * field.x + matrix.m21 * field.y + matrix.m31 * field.z
        let fieldWest = matrix.m12 * field.x + matrix.m22 * field.y + matrix.m32 * field.z
        let fieldUp = matrix.m13 * field.x + matrix.m23 * field.y + matrix.m33 * field.z
        recordLines += String(format: "%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.1f,%.1f,%.1f,%d,%.4f,%.4f,%.4f,%.1f,%.2f\n",
                              data.timestamp, north, -west, up, turnRate, yawRate, data.attitude.yaw, fieldNorth, fieldWest, fieldUp,
                              Int(data.magneticField.accuracy.rawValue),
                              steady.north, -steady.west, gyroFrame.turn, topBearing, topLevel)
        // The time of the sound clock at this sample, so a study on the Mac
        // can put the beacons and the samples on one clock. This line comes
        // a little after the sample, so the smallest difference counts.
        if motionCount % 250 == 0 {
            recordLines += String(format: "# [clock] motion %.4f sound %.4f\n", data.timestamp, SoundMonitor.now())
        }
        if motionCount % 50 == 0, let text = recordLines.data(using: .utf8) {
            recordHandle?.write(text)
            recordLines = ""
        }
        guard let stroke else { return }
        // The direction of the move against the top edge of the screen: 0 is
        // toward the top, 90 is to the right. The compass has no part in it.
        func side(at time: Double) -> String {
            guard let top = tops.min(by: { abs($0.time - time) < abs($1.time - time) }), top.level > 0.35 else { return "?" }
            var angle = (stroke.bearing - top.bearing).truncatingRemainder(dividingBy: 360)
            if angle > 180 { angle -= 360 }
            if angle < -180 { angle += 360 }
            return String(format: "%+.0f", angle)
        }
        let line = String(format: "[move] %.2f m, %@ from the top at the start, %@ from the top at the end, up %+.2f m, %.2f s, north turned %+.1f",
                          stroke.length, side(at: stroke.start), side(at: stroke.start + stroke.duration), stroke.up, stroke.duration,
                          gyroFrame.turn * 180 / .pi)
        print(line)
        recordLines += "# " + line + "\n"
    }

    /// Adds a line to the record of the test of the moves, between the
    /// sensor values. Does nothing without the test.
    func addRecordNote(_ line: String) {
        guard isMoveTest else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordHandle != nil else { return }
            self.recordLines += "# " + line + "\n"
        }
    }

    /// Opens the record in the documents of the app. The first call after
    /// the launch starts a new file. A later call adds to the same file, so
    /// a restart of the monitor does not remove the values before it.
    private func openRecord() {
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = folder.appendingPathComponent("move.csv")
        if !Self.didOpenRecord || !FileManager.default.fileExists(atPath: url.path) {
            let header = "time,north,east,up,turn,yawRate,yaw,fieldNorth,fieldWest,fieldUp,accuracy,steadyNorth,steadyEast,frame,top,topLevel\n"
            FileManager.default.createFile(atPath: url.path, contents: header.data(using: .utf8))
            Self.didOpenRecord = true
        }
        recordHandle = try? FileHandle(forWritingTo: url)
        recordHandle?.seekToEndOfFile()
        print("[move] record: \(url.lastPathComponent) \(recordHandle == nil ? "not open" : "open")")
    }

    private func note() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastNote >= 3 else { return }
        lastNote = now
        var text = String(format: "[compass] system %.0f, motion %.0f", compassHeading ?? -1, motionHeading ?? -1)
        #if !os(watchOS)
        text += String(format: ", field %.0f uT, accuracy of the system compass %.0f degrees", fieldSize ?? -1, compassAccuracy ?? -1)
        #endif
        #if os(watchOS)
        let device = WKInterfaceDevice.current()
        text += " wrist \(device.wristLocation == .left ? "left" : "right") crown \(device.crownOrientation == .left ? "left" : "right")"
        text += String(format: ", before the guard %.0f, field %.0f uT (earth %.1f), %@, correction %+.0f, note of north %@",
                       plainHeading ?? -1, fieldSize ?? -1, magnet.earth,
                       magnet.isDisturbed ? (magnet.hasFix ? "magnet near, gyroscope holds the heading" : "magnet near, no good heading yet") : "field normal",
                       magnet.correction, magnet.noteAge.map { String(format: "%.0f s old", $0) } ?? "none")
        // The learned size of the field of the earth stays for the next run.
        if now - lastSave >= 60, abs(magnet.earth - savedEarth) > 0.05 {
            lastSave = now
            savedEarth = magnet.earth
            UserDefaults.standard.set(magnet.earth, forKey: "earthField")
        }
        #endif
        print(text)
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        motion.stopDeviceMotionUpdates()
        motionHeading = nil
        moveLock.lock()
        movingSince = nil
        moveLock.unlock()
        if let text = recordLines.data(using: .utf8), !text.isEmpty {
            recordHandle?.write(text)
            recordLines = ""
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        last = locations.last?.coordinate
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        // True heading needs a location. Magnetic heading is the fallback.
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        compassHeading = heading
        compassAccuracy = newHeading.headingAccuracy
        if newHeading.trueHeading >= 0 {
            var difference = (newHeading.trueHeading - newHeading.magneticHeading).truncatingRemainder(dividingBy: 360)
            if difference > 180 { difference -= 360 }
            if difference < -180 { difference += 360 }
            declination = difference
        }
        #if os(watchOS)
        // The compass value of the watch does not follow the top edge of the
        // screen. It is the fallback for a watch without the motion heading.
        guard motionHeading == nil else { return }
        #endif
        onHeading?(heading)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // The app still works without a location. Alerts then have no map pin.
    }
}
