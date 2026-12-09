import SwiftUI

/// Shows in real time where the abnormal sound comes from.
///
/// The top of the view is the direction that the wearer faces. The compass
/// points N, E, S, and W turn around the circle when the wearer turns. The
/// view has two forms.
///
/// - One device: each wedge is the level of the abnormal sound at one compass
///   heading, recorded while the wearer turns. The red dot is the estimated
///   place of the source.
/// - iPhone and watch linked: a radar. Each green blip is a bearing from the
///   arrival time difference between the devices. The rings are 0.5 m apart.
///   A blip is at the distance that the level difference between the
///   devices gives. A source too far for that is on the outer ring. Two
///   buttons change the range of the radar.
struct RadarView: View {
    @ObservedObject var monitor: SoundMonitor
    @ObservedObject var pair: PairLink

    /// Seconds for which a blip stays visible. The monitor drops the estimate
    /// after the same time.
    private static let blipAge = 6.0
    /// A light green, so a blip stands out from the gray lines of the radar.
    private static let blipColor = Color(red: 0.45, green: 1.0, blue: 0.45)
    /// Meters between two rings of the radar.
    private static let ringSpacing = 0.5
    /// Meters from the center to the outer ring, for each zoom step.
    private static let ranges = [1.0, 1.5, 2.0, 3.0, 4.0]
    @AppStorage("radarRange") private var range = 2.0

    private var caption: String {
        guard monitor.isRunning else { return String(localized: "시작하면 소리 방위를 표시합니다") }
        guard let heading = monitor.heading else { return String(localized: "이 기기에서는 방위를 측정할 수 없습니다") }
        // An abnormal sound comes before a quiet sound in the text.
        if let estimate = monitor.pairBlips.last(where: { $0.isAnomalous }) ?? monitor.pairEstimate {
            let places = estimate.bearings.map { Self.fromThisDevice(bearing: $0, distance: estimate.distance, heading: heading, axis: estimate.axisBearing) }
            let words = places.map { Self.relativeDirection($0.bearing - heading) }
            let distance = (places.count == 1 ? places[0].distance : nil).map { String(localized: ", 약 \(String(format: "%.1f", $0)) m") } ?? ""
            // A source near one device, from the levels at the two devices,
            // has that in place of the title. A longer text would take a
            // second line and make the radar smaller.
            let title = estimate.near.map { $0 == .watch ? String(localized: "워치 가까이: ") : String(localized: "iPhone 가까이: ") } ?? (estimate.isPhoneOnly ? String(localized: "iPhone만: ") : estimate.isAnomalous ? String(localized: "두 기기 측정: ") : String(localized: "작은 소리: "))
            if let mirror = estimate.mirror, words.count == 1 {
                // Only the more likely of the two mirror bearings.
                let other = Self.relativeDirection(Self.fromThisDevice(bearing: mirror, distance: estimate.distance, heading: heading, axis: estimate.axisBearing).bearing - heading)
                return title + (other == words[0] ? String(localized: "아마 \(words[0])") : String(localized: "아마 \(words[0]) (또는 \(other))")) + distance
            }
            return title + Self.phrase(words, isLikely: false) + distance
        }
        if let source = monitor.source {
            return String(localized: "\(source.title): \(Self.relativeDirection(source.bearing - heading)), 약 \(Self.roundedDistance(source.distance)) m")
        }
        // Beside a magnet the compass can be wrong, and nothing holds the
        // heading. A sound comes first in the text, so this is only for the
        // time without one.
        if monitor.isCompassDisturbed, !monitor.isHeadingHeld {
            return String(localized: "자석 근처: 방위가 틀릴 수 있습니다")
        }
        if pair.isLinked {
            return String(localized: "두 기기 연동됨. 소리를 기다리는 중")
        }
        return monitor.isAnomalous ? String(localized: "몸을 천천히 반 바퀴 돌려 주세요") : String(localized: "큰 소리가 나면 방위를 찾습니다")
    }

    /// The estimate that the caption describes. An abnormal sound comes
    /// before a quiet sound.
    private var shownEstimate: PairEstimate? {
        guard monitor.isRunning, monitor.heading != nil else { return nil }
        return monitor.pairBlips.last(where: { $0.isAnomalous }) ?? monitor.pairEstimate
    }

    /// Estimates with the same two places that are needed for the hint. One
    /// sound can be a short noise. Three in the time that a blip stays
    /// (`blipAge`) are a source that lasts long enough for a turn.
    private static let hintSounds = 3
    /// Degrees. Two estimates within this are the same place.
    private static let hintGap = 15.0

    /// The text that tells the user to turn the iPhone, or `nil`. A turn of
    /// the flat iPhone moves the mirror place of a source and not the real
    /// place (`SourceTracks.turnFit`). So the hint is for a sound that stays
    /// at the same two places: both mirror places, or the likely place and
    /// its mirror. The mode with beacons does not use a turn.
    static func turnHint(for estimate: PairEstimate, in blips: [PairEstimate]) -> String? {
        guard SoundMonitor.isBeaconless else { return nil }
        func places(_ one: PairEstimate) -> [Double]? {
            if one.bearings.count == 2 { return one.bearings }
            if one.bearings.count == 1, let mirror = one.mirror { return [one.bearings[0], mirror] }
            return nil
        }
        func gap(_ a: Double, _ b: Double) -> Double {
            abs((a - b).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
        }
        guard let mine = places(estimate) else { return nil }
        let same = blips.filter {
            guard let theirs = places($0) else { return false }
            return (abs(gap(mine[0], theirs[0])) <= hintGap && abs(gap(mine[1], theirs[1])) <= hintGap)
                || (abs(gap(mine[0], theirs[1])) <= hintGap && abs(gap(mine[1], theirs[0])) <= hintGap)
        }
        guard same.count >= hintSounds else { return nil }
        return estimate.mirror == nil
            ? String(localized: "소리가 나는 동안 iPhone을 눕힌 채 30도 넘게 돌리면 한쪽을 알 수 있습니다")
            : String(localized: "iPhone을 눕힌 채 다른 방향으로 돌리면 더 확실해집니다")
    }

    private var captionColor: Color {
        if monitor.pairEstimate != nil { return Self.blipColor }
        if monitor.source != nil { return .red }
        return .secondary
    }

    var body: some View {
        VStack(spacing: 2) {
            // The monitor publishes about 10 times per second while it runs,
            // so the canvas draws again without a timer of its own.
            Canvas { context, size in
                if pair.isLinked {
                    drawRadar(in: &context, size: size)
                } else {
                    drawScan(in: &context, size: size)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                if pair.isLinked {
                    Text(String(format: "%.1f m", range))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.gray)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if pair.isLinked { zoomButton("minus", step: 1) }
            }
            .overlay(alignment: .bottomTrailing) {
                if pair.isLinked { zoomButton("plus", step: -1) }
            }
            Text(caption)
                .font(Self.captionFont)
                .foregroundStyle(captionColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            #if os(iOS)
            // The room for the hint is always there, so the radar does not
            // jump when the hint comes and goes.
            Text(shownEstimate.flatMap { Self.turnHint(for: $0, in: monitor.pairBlips) } ?? " ")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.8)
            #endif
        }
        .padding(.horizontal, 4)
        #if os(iOS)
        // The radar has white lines and light green marks, made for the
        // black screen of the watch. On the iPhone it gets a black panel,
        // so it also shows when the iPhone uses the light appearance.
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 28).fill(.black))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 12)
        #endif
    }

    #if os(iOS)
    private static let captionFont = Font.subheadline
    #else
    private static let captionFont = Font.caption2
    #endif

    /// A button that changes the range of the radar by one step. The plus
    /// button makes the range smaller, so the picture gets larger.
    private func zoomButton(_ symbol: String, step: Int) -> some View {
        let index = Self.ranges.firstIndex(of: range) ?? 2
        let next = index + step
        return Button {
            if Self.ranges.indices.contains(next) { range = Self.ranges[next] }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .disabled(!Self.ranges.indices.contains(next))
        .accessibilityLabel(step < 0 ? String(localized: "확대") : String(localized: "축소"))
    }

    // MARK: - Geometry

    /// The heading of the wearer is at the top. A bearing is a compass
    /// bearing in degrees clockwise from north.
    private struct Frame {
        let center: CGPoint
        let radius: Double
        let heading: Double

        init(size: CGSize, heading: Double) {
            self.heading = heading
            center = CGPoint(x: size.width / 2, y: size.height / 2)
            // The labels of the compass points are outside the circle.
            radius = min(size.width, size.height) / 2 - 12
        }

        func point(bearing: Double, fraction: Double) -> CGPoint {
            let angle = (bearing - heading) * .pi / 180
            return CGPoint(
                x: center.x + radius * fraction * sin(angle),
                y: center.y - radius * fraction * cos(angle)
            )
        }

        func wedge(from start: Double, to end: Double, fraction: Double) -> Path {
            var path = Path()
            path.move(to: center)
            path.addArc(
                center: center, radius: radius * fraction,
                startAngle: .degrees(start - heading - 90), endAngle: .degrees(end - heading - 90),
                clockwise: false
            )
            path.closeSubpath()
            return path
        }

        func ring(fraction: Double) -> Path {
            let r = radius * fraction
            return Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }

        func dot(at point: CGPoint, radius: Double) -> Path {
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        }
    }

    // MARK: - Parts for both forms

    /// The compass points. They turn with the heading of the wearer.
    private func drawCompassPoints(in context: inout GraphicsContext, frame: Frame) {
        for (label, bearing) in [("N", 0.0), ("E", 90), ("S", 180), ("W", 270)] {
            let text = Text(label)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(label == "N" ? .white : .gray)
            let offset = 6 / frame.radius
            context.draw(text, at: frame.point(bearing: bearing, fraction: 1 + offset))
        }
    }

    /// A white arrow at the top for the direction that the wearer faces.
    private func drawFacing(in context: inout GraphicsContext, frame: Frame) {
        let heading = frame.heading
        var arrow = Path()
        arrow.move(to: frame.point(bearing: heading, fraction: 1))
        arrow.addLine(to: frame.point(bearing: heading - 7, fraction: 0.84))
        arrow.addLine(to: frame.point(bearing: heading + 7, fraction: 0.84))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(.white))
    }

    /// The source from the turn of the body: a red dot at the bearing and the
    /// rough distance.
    ///
    /// - Parameter range: Meters from the center to the outer ring. `nil` in
    ///   the form for one device, which has no scale in meters.
    private func drawScanSource(in context: inout GraphicsContext, frame: Frame, range: Double? = nil) {
        guard let source = monitor.source else { return }
        let fraction = range.map { min(source.distance / $0, 1) }
            ?? min(max(log10(source.distance) / log10(500), 0.25), 0.8)
        let position = frame.point(bearing: source.bearing, fraction: fraction)
        var line = Path()
        line.move(to: frame.center)
        line.addLine(to: position)
        context.stroke(line, with: .color(.red), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        let dot = frame.dot(at: position, radius: 7)
        context.fill(dot, with: .color(.red))
        context.stroke(dot, with: .color(.white), lineWidth: 2)
    }

    /// The bearings from the two devices. A blip fades with its age. Two
    /// blips for one sound mean that the side of the axis is not known.
    /// One blip with a faint ring at its mirror image means that the blip
    /// is only the more likely of the two.
    /// A blip is at its distance on the scale of the radar. A source without
    /// a distance, or beyond the range, is on the outer ring. A source that
    /// is near one device, without a measured distance, is on the first ring. A louder sound
    /// is larger. An abnormal sound also has a line and a halo.
    private func drawPairBlips(in context: inout GraphicsContext, frame: Frame) {
        let now = Date()
        for estimate in monitor.pairBlips {
            let age = now.timeIntervalSince(estimate.date)
            let strength = min(max(1 - age / Self.blipAge, 0.15), 1)
            let isCertain = estimate.bearings.count == 1
            let loudness = min(max((estimate.level - 35) / 55, 0), 1)
            let size = estimate.isAnomalous ? 7.0 : 3.0 + 2.5 * loudness
            for measured in estimate.bearings {
                let place = Self.fromThisDevice(bearing: measured, distance: estimate.distance, heading: frame.heading, axis: estimate.axisBearing)
                let bearing = place.bearing
                // A near source has no measured distance. It is on the
                // first ring, and a far one on the outer ring.
                let nearFraction = min(Self.ringSpacing / range, 1)
                let fraction = estimate.near != nil ? nearFraction : place.distance.map { min($0 / range, 1) } ?? 1
                let position = frame.point(bearing: bearing, fraction: fraction)
                if estimate.isAnomalous {
                    var line = Path()
                    line.move(to: frame.center)
                    line.addLine(to: frame.point(bearing: bearing, fraction: 1))
                    context.stroke(line, with: .color(Self.blipColor.opacity(0.35 * strength)), lineWidth: 1)
                    context.fill(frame.dot(at: position, radius: 16), with: .color(Self.blipColor.opacity(0.18 * strength)))
                }
                let blip = frame.dot(at: position, radius: size)
                if isCertain {
                    context.fill(blip, with: .color(Self.blipColor.opacity(strength)))
                } else {
                    context.stroke(blip, with: .color(Self.blipColor.opacity(strength)), lineWidth: estimate.isAnomalous ? 2.5 : 1.5)
                }
            }
            if let mirror = estimate.mirror, isCertain {
                let place = Self.fromThisDevice(bearing: mirror, distance: estimate.distance, heading: frame.heading, axis: estimate.axisBearing)
                let fraction = estimate.near != nil ? min(Self.ringSpacing / range, 1) : place.distance.map { min($0 / range, 1) } ?? 1
                let position = frame.point(bearing: place.bearing, fraction: fraction)
                context.stroke(frame.dot(at: position, radius: size), with: .color(Self.blipColor.opacity(0.35 * strength)), lineWidth: 1)
            }
        }
    }

    // MARK: - One device

    private func drawScan(in context: inout GraphicsContext, size: CGSize) {
        let frame = Frame(size: size, heading: monitor.heading ?? 0)

        for fraction in [1.0 / 3, 2.0 / 3, 1.0] {
            context.stroke(frame.ring(fraction: fraction), with: .color(.gray.opacity(0.5)), lineWidth: 1)
        }

        for (index, level) in monitor.directionBins.enumerated() {
            guard let level else { continue }
            let start = Double(index) * DirectionEstimator.binWidth
            let path = frame.wedge(from: start, to: start + DirectionEstimator.binWidth, fraction: Self.fraction(for: level))
            context.fill(path, with: .color(Self.color(for: level).opacity(0.65)))
        }

        if monitor.isRunning, let heading = monitor.heading {
            // The level now, in the direction that the wearer faces.
            let half = DirectionEstimator.binWidth / 2
            let path = frame.wedge(from: heading - half, to: heading + half, fraction: Self.fraction(for: monitor.level))
            context.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
        }

        drawCompassPoints(in: &context, frame: frame)
        drawFacing(in: &context, frame: frame)
        drawScanSource(in: &context, frame: frame)
        drawPairBlips(in: &context, frame: frame)
        context.fill(frame.dot(at: frame.center, radius: 3), with: .color(.white))
    }

    // MARK: - iPhone and watch linked

    private func drawRadar(in context: inout GraphicsContext, size: CGSize) {
        let frame = Frame(size: size, heading: monitor.heading ?? 0)

        // Background lines in black and white only.
        context.fill(frame.ring(fraction: 1), with: .color(.white.opacity(0.05)))
        // One ring for each 0.5 m. The outer ring is at `range` meters.
        let ringCount = Int((range / Self.ringSpacing).rounded())
        for ring in 1...max(ringCount, 1) {
            let fraction = Double(ring) / Double(max(ringCount, 1))
            context.stroke(frame.ring(fraction: fraction), with: .color(.white.opacity(ring == ringCount ? 0.6 : 0.3)), lineWidth: 1)
        }
        // The cross lines stay fixed on the screen: front, right, back, left.
        for side in [0.0, 90, 180, 270] {
            var line = Path()
            line.move(to: frame.center)
            line.addLine(to: frame.point(bearing: frame.heading + side, fraction: 1))
            context.stroke(line, with: .color(.white.opacity(0.2)), lineWidth: 1)
        }
        drawCompassPoints(in: &context, frame: frame)

        // The level now as a ring around the center. An abnormal sound is red.
        let levelRing = frame.ring(fraction: Self.fraction(for: monitor.level) * 0.5)
        context.stroke(levelRing, with: .color(monitor.isAnomalous ? .red : .white.opacity(0.8)), lineWidth: 2)

        drawFacing(in: &context, frame: frame)
        drawScanSource(in: &context, frame: frame, range: range)
        drawPairBlips(in: &context, frame: frame)
        drawDevices(in: &context, frame: frame)
    }

    /// The compass bearing from this device to the other device. `axis` is
    /// the bearing from the iPhone to the watch that the iPhone used for the
    /// sound. An estimate without it uses the compass of this device.
    static func bearingToOther(heading: Double, axis: Double?) -> Double {
        #if os(watchOS)
        return (axis ?? heading + PairLink.watchAngle) + 180
        #else
        return axis ?? heading + PairLink.watchAngle
        #endif
    }

    /// A place that was measured from the middle between the two devices, as
    /// this device sees it. This device is the center of the radar. A source
    /// without a distance is far, so its bearing is the same from each place.
    static func fromThisDevice(bearing: Double, distance: Double?, heading: Double, axis: Double?) -> (bearing: Double, distance: Double?) {
        guard let distance else { return (bearing, nil) }
        let source = bearing * .pi / 180
        let middle = Self.bearingToOther(heading: heading, axis: axis) * .pi / 180
        let half = PairLink.distance / 2
        let east = distance * sin(source) + half * sin(middle)
        let north = distance * cos(source) + half * cos(middle)
        return (atan2(east, north) * 180 / .pi, (east * east + north * north).squareRoot())
    }

    /// The symbol of this device at the center, and the other device at
    /// its tracked place. A place that is not sure is gray. Without a
    /// tracked place the other device is not on the radar.
    private func drawDevices(in context: inout GraphicsContext, frame: Frame) {
        #if os(watchOS)
        let name = "applewatch"
        let other = "iphone"
        #else
        let name = "iphone"
        let other = "applewatch"
        #endif
        if pair.isLinked, let peer = pair.peer, peer.spread <= 60 {
            // The tracker has the bearing from the iPhone to the watch.
            #if os(watchOS)
            let bearing = peer.bearing + 180
            #else
            let bearing = peer.bearing
            #endif
            let isSure = peer.spread <= PairLink.sureSpread
            let place = frame.point(bearing: bearing, fraction: min(peer.distance / range, 1))
            var line = Path()
            line.move(to: frame.center)
            line.addLine(to: place)
            context.stroke(line, with: .color(.cyan.opacity(isSure ? 0.7 : 0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            context.fill(frame.dot(at: place, radius: 8), with: .color(.black.opacity(0.75)))
            let mark = context.resolve(Text(Image(systemName: other)).font(.system(size: 11, weight: .semibold)).foregroundColor(isSure ? .cyan : .gray))
            context.draw(mark, at: place)
        }
        // A dark disc keeps the symbol clear on top of rings and blips.
        context.fill(frame.dot(at: frame.center, radius: 8), with: .color(.black.opacity(0.75)))
        let symbol = context.resolve(Text(Image(systemName: name)).font(.system(size: 11, weight: .semibold)).foregroundColor(.white))
        context.draw(symbol, at: frame.center)
    }

    private static func fraction(for level: Double) -> Double {
        min(max((level - 30) / 80, 0.08), 1)
    }

    private static func color(for level: Double) -> Color {
        if level >= 80 { return .red }
        return level >= 65 ? .orange : .green
    }

    /// The places of an estimate as this device sees them, and their words.
    /// `mirror` is the less likely place of an estimate that is not sure.
    /// Two mirror places can have the same word, which then shows one time.
    static func direction(of estimate: PairEstimate, heading: Double) -> (bearings: [Double], mirror: Double?, words: String) {
        func seen(_ bearing: Double) -> Double {
            fromThisDevice(bearing: bearing, distance: estimate.distance, heading: heading, axis: estimate.axisBearing).bearing
        }
        let bearings = estimate.bearings.map(seen)
        let mirror = bearings.count == 1 ? estimate.mirror.map(seen) : nil
        return (bearings, mirror, phrase(bearings.map { relativeDirection($0 - heading) }, isLikely: mirror != nil))
    }

    /// The words for one place or for two mirror places, with "probably"
    /// for a place that is not sure. Two places with the same word show
    /// one time. Each form is one text with places for the words, so a
    /// translation can put them in its own order.
    static func phrase(_ words: [String], isLikely: Bool) -> String {
        var unique: [String] = []
        for word in words where !unique.contains(word) { unique.append(word) }
        let places = unique.count == 2 ? String(localized: "\(unique[0]) 또는 \(unique[1])") : unique.first ?? ""
        return isLikely ? String(localized: "아마 \(places)") : places
    }

    /// Words for a direction relative to the way that the wearer faces.
    static func relativeDirection(_ degrees: Double) -> String {
        let angle = (degrees.truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
        let isRight = angle >= 0
        // Each direction is one text of its own. Another language does not
        // put the words for the side and for the front in this order.
        switch abs(angle) {
        case ..<30: return String(localized: "정면")
        case ..<60: return isRight ? String(localized: "오른쪽 앞") : String(localized: "왼쪽 앞")
        case ..<120: return isRight ? String(localized: "오른쪽") : String(localized: "왼쪽")
        case ..<150: return isRight ? String(localized: "오른쪽 뒤") : String(localized: "왼쪽 뒤")
        default: return String(localized: "뒤")
        }
    }

    static func roundedDistance(_ meters: Double) -> Int {
        if meters < 10 { return Int(meters.rounded()) }
        let step = meters < 100 ? 5.0 : 10.0
        return Int((meters / step).rounded() * step)
    }
}
