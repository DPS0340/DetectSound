import MapKit
import SwiftUI

/// Owns the monitor and the link to the other device.
final class AppModel: ObservableObject {
    let monitor = SoundMonitor()
    let pair: PairLink

    init() {
        pair = PairLink(monitor: monitor)
    }
}

struct ContentView: View {
    @StateObject private var model = AppModel()

    var body: some View {
        RootView(monitor: model.monitor, pair: model.pair)
    }
}

private struct RootView: View {
    @ObservedObject var monitor: SoundMonitor
    @ObservedObject var pair: PairLink
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        pages
            // A beacon at once when the app comes to the screen again.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    pair.syncNow()
                    monitor.resumeClassifier()
                }
            }
            .overlay {
                if let alert = monitor.activeAlert {
                    AlertView(alert: alert, monitor: monitor) { monitor.dismissAlert() }
                        // A new alert starts without the direction of the old one.
                        .id(alert.id)
                        .onAppear { if CostTest.isOn { CostTest.shared.alertShown() } }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: monitor.activeAlert)
            .onAppear {
                #if os(iOS)
                // The iPhone starts at once. It can then continue in the
                // background, where an app cannot start the microphone.
                monitor.start()
                #else
                // The watch starts at once too. The user can stop it on the first page.
                monitor.start()
                #endif
            }
    }

    #if os(watchOS)
    private var pages: some View {
        TabView {
            MonitorView(monitor: monitor)
            RadarView(monitor: monitor, pair: pair)
            HistoryView(monitor: monitor)
            // Before the map: a swipe on the map moves the map, so a page
            // after it is hard to reach.
            SoundChoiceView()
            AlertMapView(monitor: monitor)
        }
        .tabViewStyle(.verticalPage)
    }
    #else
    private var pages: some View {
        TabView {
            MonitorView(monitor: monitor)
                .tabItem { Label("소리", systemImage: "waveform") }
            RadarView(monitor: monitor, pair: pair)
                .padding()
                .tabItem { Label("방위", systemImage: "location.north.circle") }
            HistoryView(monitor: monitor)
                .tabItem { Label("기록", systemImage: "list.bullet") }
            AlertMapView(monitor: monitor)
                .tabItem { Label("지도", systemImage: "map") }
            PairSettingsView(pair: pair, ranger: pair.ranger)
                .tabItem { Label("워치 연동", systemImage: "applewatch") }
        }
    }
    #endif
}

#if os(iOS)
/// The progress of the place calculation from the sounds of the room.
private struct WatchPlaceSection: View {
    let place: WatchPlace.State?
    var sources: (all: Int, decided: Int)? = nil

    /// The place of the watch in words. Each side has its own text, so a
    /// translation can put the words in its own order.
    private static func spot(reach: Double, fromTop: Double, isLeft: Bool?) -> String {
        let meters = String(format: "%.2f", reach)
        let degrees = Int(fromTop.rounded())
        switch isLeft {
        case true?: return String(localized: "\(meters) m, 위쪽 끝에서 \(degrees)도 왼쪽")
        case false?: return String(localized: "\(meters) m, 위쪽 끝에서 \(degrees)도 오른쪽")
        case nil: return String(localized: "\(meters) m, 위쪽 끝에서 \(degrees)도")
        }
    }

    private var verdict: String {
        guard let place else { return String(localized: "두 기기가 함께 들은 소리를 기다리는 중") }
        if place.hasOldClock, place.reach == nil { return String(localized: "움직인 뒤 새 자리 계산 중 (시계 차이와 음원 방향은 유지)") }
        if place.sounds < WatchPlace.minSounds { return String(localized: "소리 모으는 중") }
        if place.reach == nil { return String(localized: "계산 중") }
        if place.isLikely { return String(localized: "확실하지 않음 (소리 방향은 한쪽을 진하게 표시)") }
        return place.isSure ? String(localized: "확실") : String(localized: "확실하지 않음")
    }

    var body: some View {
        Section {
            LabeledContent("상태", value: verdict)
            if let place {
                LabeledContent("모은 소리", value: String(localized: "\(place.sounds)개 (\(place.hasOldClock ? WatchPlace.minSoundsWithClock : WatchPlace.minSounds)개부터 계산, 약한 소리 \(place.weak)개와 조용한 소리 \(place.quiet)개 제외)"))
                LabeledContent("소리 방향 묶음", value: String(localized: "\(place.groups)개 (\(WatchPlace.minGroups)개 필요)"))
                LabeledContent("믿음", value: String(localized: "\(String(format: "%.2f", place.belief)) (\(String(format: "%.1f", WatchPlace.minBelief)) 필요)"))
                if let reach = place.reach, let fromTop = place.fromTop {
                    LabeledContent("워치 자리", value: Self.spot(reach: reach, fromTop: fromTop, isLeft: place.isLeft))
                    LabeledContent(String(localized: "좌우"), value: place.isSideAssumed ? String(localized: "워치를 찬 손목 쪽으로 가정") : place.isSideFromSources ? String(localized: "방향을 아는 음원으로 측정") : String(localized: "소리와 움직임으로 측정"))
                }
                LabeledContent("거리", value: place.knownReach.map { String(localized: "UWB \(String(format: "%.2f", $0)) m 사용") } ?? String(localized: "소리만 사용"))
                if let drift = place.drift {
                    LabeledContent("시계 차이의 변화", value: String(format: "%.1f ppm", drift))
                }
                if place.moves > 0 {
                    LabeledContent("이어 쓴 움직임", value: String(localized: "\(place.moves)번"))
                }
                if place.usesOldClock {
                    LabeledContent(String(localized: "시계 차이"), value: String(localized: "움직이기 전에 구한 값 사용"))
                }
                if place.restarts > 0 {
                    LabeledContent("새 자리를 찾은 움직임", value: place.hasOldClock ? String(localized: "\(place.restarts)번 (시계 차이 유지)") : String(localized: "\(place.restarts)번"))
                }
            }
            if let sources, sources.all > 0 {
                LabeledContent("추적 중인 음원", value: String(localized: "\(sources.all)개 (좌우를 아는 음원 \(sources.decided)개)"))
            }
        } header: {
            Text("워치 자리 (소리로 계산)")
        } footer: {
            // Only what the user can act on. How the place survives a move
            // (the measured move of the iPhone, the kept clock difference) is
            // in the rows above while it happens.
            Text("시험 중인 계산이라 자리가 틀릴 수 있습니다. 좌우를 측정하기 전에는 워치가, 워치를 찬 손목 쪽에 있다고 가정합니다. 이 가정은 iPhone의 위쪽 끝이 몸에서 먼 쪽을 향할 때 맞습니다. 워치가 없어도, 소리가 나는 동안 iPhone을 눕힌 채 30도 넘게 돌리면 그 음원의 좌우를 알 수 있습니다. 레이더의 흐린 고리는 덜 맞을 것 같은 쪽입니다.")
        }
        .monospacedDigit()
    }
}

/// Settings for the work with the watch.
private struct PairSettingsView: View {
    @ObservedObject var pair: PairLink
    @ObservedObject var ranger: UWBRanger
    @AppStorage("pairDistance") private var distance = 0.7
    @AppStorage("pairAngle") private var angle = PairLink.automaticAngle
    /// 0 until the watch tells which wrist wears it.
    @AppStorage("wristAngle") private var wristAngle = 0.0
    @AppStorage("keepAlive") private var isKeepAliveEnabled = true
    @AppStorage("frontBackCheck") private var isSideCheckEnabled = false

    /// A sentence that tells which wrist wears the watch. No text before
    /// the watch told it.
    private var wristNote: String {
        if wristAngle == 0 { return "" }
        return wristAngle < 0 ? String(localized: " 지금 워치를 찬 손목: 왼쪽.") : String(localized: " 지금 워치를 찬 손목: 오른쪽.")
    }

    private static let positions: [(String, Double)] = [
        (String(localized: "자동 (워치를 찬 손목 쪽)"), PairLink.automaticAngle),
        (String(localized: "왼쪽"), -90), (String(localized: "왼쪽 앞"), -45), (String(localized: "앞"), 0), (String(localized: "오른쪽 앞"), 45),
        (String(localized: "오른쪽"), 90), (String(localized: "오른쪽 뒤"), 135), (String(localized: "뒤"), 180), (String(localized: "왼쪽 뒤"), -135),
    ]

    var body: some View {
        Form {
            Section("상태") {
                LabeledContent("연결", value: pair.status)
                // The devices play no sync signal in the mode without beacons.
                if !SoundMonitor.isBeaconless {
                    LabeledContent(String(localized: "시계 동기화"), value: pair.isSynced ? String(localized: "됨") : String(localized: "안 됨"))
                }
                if pair.isMuted, !SoundMonitor.isBeaconless {
                    Label("iPhone 음량이 0입니다. 음량을 올려야 동기화 신호가 나갑니다. 신호는 귀에 들리지 않는 높은 소리입니다.", systemImage: "speaker.slash.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let drift = pair.driftPPM {
                    LabeledContent("시계 차이의 변화", value: String(format: "%.1f ppm", drift))
                }
            }
            if SoundMonitor.isBeaconless {
                WatchPlaceSection(place: pair.place, sources: pair.sourceCounts)
            }
            Section {
                LabeledContent(
                    "워치까지의 거리",
                    value: ranger.distance.map { String(format: "%.2f m (UWB)", $0) }
                        // Without beacons nothing uses the distance from the settings.
                        ?? (SoundMonitor.isBeaconless ? String(localized: "측정값 없음") : String(localized: "\(String(format: "%.1f", distance)) m (기본값)"))
                )
                .monospacedDigit()
                LabeledContent("UWB 거리 측정", value: ranger.status)
                // Only the mode with beacons uses these two settings. Without
                // beacons the place of the watch comes from the sounds
                // (`WatchPlace`), and the side from the wrist that wears it.
                if !SoundMonitor.isBeaconless {
                    Stepper(value: $distance, in: 0.2...2.0, step: 0.1) {
                        LabeledContent("UWB가 안 될 때의 거리", value: String(format: "%.1f m", distance))
                    }
                    Picker("워치의 위치", selection: $angle) {
                        ForEach(Self.positions, id: \.1) { position in
                            Text(position.0).tag(position.1)
                        }
                    }
                }
            } header: {
                Text(SoundMonitor.isBeaconless ? String(localized: "두 기기 사이의 거리") : String(localized: "두 기기의 상대 위치"))
            } footer: {
                Text(SoundMonitor.isBeaconless
                     ? String(localized: "UWB가 거리를 재면 워치 자리 계산이 그 값을 쓰고, 못 재면 소리만으로 계산합니다. 소리의 방위는 iPhone의 마이크 두 개와 나침반으로 정하므로, 워치를 제자리에서 돌려도 바뀌지 않습니다.") + wristNote
                     : String(localized: "iPhone에서 본 워치의 위치입니다. iPhone의 위쪽 끝이 가리키는 방향이 앞입니다. 방향은 iPhone 나침반으로 정하므로, 워치를 제자리에서 돌려도 소리의 방위는 바뀌지 않습니다. 자동은 두 기기의 움직임과 거리로 워치의 위치를 추적합니다. 추적이 잡히면 레이더에 상대 기기가 표시되고, 그 전에는 워치 설정에 있는 손목 방향을 씁니다.") + wristNote + String(localized: " iPhone이 워치와 같은 쪽에 있으면 직접 고르세요."))
            }
            Section {
                Toggle("손목을 내려도 연결 유지", isOn: $isKeepAliveEnabled)
            } footer: {
                Text("워치가 운동 세션을 켜서, 화면이 꺼져도 iPhone과 계속 연결합니다. 워치에 운동 중 표시가 나오고 배터리를 더 씁니다. 운동 기록은 저장하지 않습니다. 처음 켤 때 워치가 건강 권한을 묻습니다.")
            }
            // Without beacons the iPhone records in stereo all the time and
            // `handleAmbientEvent` never starts this check, so the switch
            // shows only in the mode with beacons.
            if !SoundMonitor.isBeaconless {
                Section {
                    Toggle("두 곳으로 나오는 소리 자동 확인 (실험)", isOn: $isSideCheckEnabled)
                } footer: {
                    Text("소리의 위치가 두 곳으로 나오면 iPhone이 약 3초 동안 스테레오로 녹음해서 한 곳을 고릅니다. 그동안 시계 동기화와 소리 분류가 멈춥니다. iPhone이 세워져 있으면 확인하지 못할 수 있습니다.")
                }
            }
            Section {
                Button("워치 나침반을 iPhone에 맞추기") { pair.calibrateCompass() }
                if !pair.compassNote.isEmpty {
                    Text(pair.compassNote).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("나침반")
            } footer: {
                Text(String(localized: "워치를 찬 팔을 iPhone 옆에 나란히 두고, 손끝이 iPhone의 위쪽 끝과 같은 방향을 가리키게 한 뒤 누르세요. 워치 화면은 위를 보게 두세요. 워치 앱이 화면에 켜져 있어야 합니다. 이 버튼은 워치의 방향 표시를 iPhone에 맞춥니다.") + (SoundMonitor.isBeaconless ? "" : String(localized: " 워치 위치 추적에도 북쪽을 알려 줍니다.")) + String(localized: " 워치 앱을 다시 시작하면 다시 눌러야 합니다."))
            }
            Section("진단 기록") {
                if pair.events.isEmpty {
                    Text("기록 없음").foregroundStyle(.secondary)
                }
                ForEach(Array(pair.events.enumerated()), id: \.offset) { _, event in
                    Text(event).font(.caption.monospaced())
                }
            }
            Section {
                Text("이 앱을 한 번 열면 화면을 꺼도 계속 듣습니다. 앱을 강제로 종료하거나 iPhone을 재시동하면 다시 열어야 합니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("경고의 방향을 알면 워치가 한 번 더 진동합니다. 왼쪽이면 한 번, 오른쪽이면 두 번입니다. 정면이나 뒤, 또는 좌우를 모를 때는 더 진동하지 않습니다. iPhone 화면이 꺼져 있을 때 오는 알림에는 방향이 글로 나옵니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif

/// The choice of the sounds that give an alert. Each device keeps its own
/// choice.
private struct SoundChoiceView: View {
    @AppStorage(DangerSound.mutedKey) private var mutedText = ""

    private func isOn(_ sound: DangerSound) -> Binding<Bool> {
        Binding(
            get: { !DangerSound.muted(in: mutedText).contains(sound.key) },
            set: { isOn in
                var muted = DangerSound.muted(in: mutedText)
                if isOn { muted.remove(sound.key) } else { muted.insert(sound.key) }
                mutedText = muted.sorted().joined(separator: ",")
            }
        )
    }

    private func row(_ sound: DangerSound) -> some View {
        Toggle(isOn: isOn(sound)) {
            Label(sound.title, systemImage: sound.symbol)
        }
    }

    var body: some View {
        List {
            Section("긴급한 소리") {
                ForEach(DangerSound.all.filter(\.isUrgent), id: \.key) { row($0) }
            }
            Section("생활 소리") {
                ForEach(DangerSound.all.filter { !$0.isUrgent }, id: \.key) { row($0) }
            }
            Section {
                row(DangerSound.spike)
            } header: {
                Text("이름 없는 소리")
            } footer: {
                Text("끈 소리는 경보도 기록도 남기지 않습니다. \(Int(AnomalyDetector.Config().dangerLevel)) dB가 넘는 매우 큰 소리는 항상 알립니다. 끈 소리도 갑자기 크게 나면 \"갑작스러운 큰 소리\"로 알릴 수 있습니다.")
            }
        }
    }
}

private struct MonitorView: View {
    @ObservedObject var monitor: SoundMonitor
    #if os(iOS)
    @AppStorage(DangerSound.mutedKey) private var mutedText = ""
    /// `true` while the sheet with the choice of sounds is open.
    @State private var showsChoice = false

    /// The button text tells how many sounds are off.
    private var choiceTitle: String {
        let off = DangerSound.muted(in: mutedText).count
        return off == 0 ? String(localized: "알림 받을 소리") : String(localized: "알림 받을 소리 (\(off)개 끔)")
    }
    #endif

    private var tint: Color {
        if monitor.isAnomalous { return .red }
        return monitor.level >= 75 ? .orange : .green
    }

    private var status: String {
        if let message = monitor.errorMessage { return message }
        guard monitor.isRunning else { return String(localized: "시작을 누르면 듣기 시작합니다") }
        guard let baseline = monitor.baseline else { return String(localized: "주변 소리를 학습하는 중") }
        return String(localized: "평소 \(Int(baseline.rounded())) dB")
    }

    var body: some View {
        VStack(spacing: 6) {
            Gauge(value: min(max(monitor.level, 30), 110), in: 30...110) {
                Text("dB")
            } currentValueLabel: {
                Text(monitor.isRunning ? "\(Int(monitor.level.rounded()))" : "--")
            }
            .gaugeStyle(.accessoryCircular)
            .tint(tint)
            #if os(watchOS)
            .scaleEffect(1.5)
            .frame(height: 84)
            #else
            .scaleEffect(3.5)
            .frame(height: 260)
            #endif

            Text(status)
                .font(.footnote)
                .foregroundStyle(monitor.errorMessage == nil ? Color.secondary : Color.red)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Button(monitor.isRunning ? String(localized: "중지") : String(localized: "시작")) {
                if monitor.isRunning {
                    monitor.stop()
                } else {
                    monitor.start()
                }
            }
            .tint(monitor.isRunning ? .gray : .green)

            #if os(iOS)
            // The watch has this list as a page of its own.
            Button {
                showsChoice = true
            } label: {
                Label(choiceTitle, systemImage: "bell.badge")
                    .font(.subheadline)
            }
            .padding(.top, 28)
            .sheet(isPresented: $showsChoice) {
                NavigationStack {
                    SoundChoiceView()
                        .navigationTitle("알림 받을 소리")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("완료") { showsChoice = false }
                            }
                        }
                }
            }
            #endif
        }
        .padding(.horizontal)
    }
}

private struct HistoryView: View {
    @ObservedObject var monitor: SoundMonitor
    /// `true` while the app asks before it deletes the history.
    @State private var asksToClear = false

    var body: some View {
        // One view for the two states. As two views, the tab changes to
        // the first one when the history gets empty or gets its first alert.
        ZStack {
            if monitor.history.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("감지된 소리가 없습니다")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                List {
                    ForEach(monitor.history) { alert in
                        HStack {
                            Image(systemName: alert.symbol)
                                .foregroundStyle(alert.isUrgent ? .red : .orange)
                                .frame(width: 26)
                            VStack(alignment: .leading) {
                                Text(alert.title)
                                    .font(.headline)
                                Text("\(Self.time(of: alert.date)), \(Int(alert.level.rounded())) dB")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let direction = alert.direction {
                                    Self.row(of: direction)
                                }
                            }
                        }
                    }
                    // The history stays after the app stops and has places in
                    // it, so the user can delete it. The app asks first.
                    Section {
                        Button(role: .destructive) {
                            asksToClear = true
                        } label: {
                            Label("기록 지우기", systemImage: "trash")
                                .foregroundStyle(.red)
                        }
                        .confirmationDialog("기록 \(monitor.history.count)개를 지울까요?", isPresented: $asksToClear, titleVisibility: .visible) {
                            Button("지우기", role: .destructive) { monitor.clearHistory() }
                            Button("취소", role: .cancel) {}
                        } message: {
                            Text("지도의 표시도 함께 지워집니다. 되돌릴 수 없습니다.")
                        }
                    }
                }
            }
        }
    }

    /// The time of an alert. An alert of an earlier day has its date too,
    /// because the history stays after the app stops.
    private static func time(of date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .standard) }
        return date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
    }

    #if os(watchOS)
    private static let arrowSize = 11.0
    #else
    private static let arrowSize = 13.0
    #endif

    /// The direction of an alert: one small arrow for each place and the
    /// words. Up is the way that the wearer faced at that time.
    private static func row(of direction: AlertDirection) -> some View {
        HStack(spacing: 4) {
            if let mirror = direction.mirror { arrow(mirror).opacity(0.35) }
            ForEach(Array(direction.turns.enumerated()), id: \.offset) { _, turn in
                arrow(turn)
            }
            Text(direction.words)
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("방향: \(direction.words)")
    }

    private static func arrow(_ degrees: Double) -> some View {
        Image(systemName: "arrow.up")
            .font(.system(size: arrowSize, weight: .bold))
            .rotationEffect(.degrees(degrees))
    }
}

private struct AlertMapView: View {
    @ObservedObject var monitor: SoundMonitor

    private var located: [SoundAlert] {
        monitor.history.filter { $0.coordinate != nil }
    }

    var body: some View {
        Map {
            UserAnnotation()
            ForEach(located) { alert in
                if let coordinate = alert.coordinate {
                    Marker(alert.title, systemImage: alert.symbol, coordinate: coordinate)
                        .tint(alert.isUrgent ? .red : .orange)
                }
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if located.isEmpty {
                Text("경고가 발생한 위치가 여기에 표시됩니다")
                    .font(.caption2)
                    .multilineTextAlignment(.center)
                    .padding(6)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 4)
            }
        }
    }
}

private struct AlertView: View {
    let alert: SoundAlert
    @ObservedObject var monitor: SoundMonitor
    let dismiss: () -> Void
    /// The newest measured direction of the sound of this alert. The monitor
    /// drops an estimate after some seconds. The alert keeps it.
    @State private var estimate: PairEstimate?

    #if os(watchOS)
    private static let dialSize = 34.0
    /// The symbol is smaller with a direction, so the name keeps its size.
    private static let smallSymbol = 28.0
    private static let wordFont = Font.headline
    #else
    private static let dialSize = 96.0
    private static let smallSymbol = 44.0
    private static let wordFont = Font.title2.bold()
    #endif

    var body: some View {
        ZStack {
            (alert.isUrgent ? Color.red : Color.orange)
                .ignoresSafeArea()
            VStack(spacing: 6) {
                Image(systemName: alert.symbol)
                    .font(.system(size: estimate == nil ? 44 : Self.smallSymbol, weight: .bold))
                Text(alert.title)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                    // The name is the main text. It gets its room first.
                    .layoutPriority(1)
                Text("\(Int(alert.level.rounded())) dB")
                    .font(.headline)
                direction
                #if os(iOS)
                // The watch has no room for this text.
                if let estimate, let hint = RadarView.turnHint(for: estimate, in: monitor.pairBlips) {
                    Text(hint)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                #endif
                Text("탭하여 닫기")
                    .font(.caption2)
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .padding()
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .accessibilityAddTraits(.isButton)
        .onAppear { estimate = SoundMonitor.estimate(for: alert, in: monitor.pairBlips) }
        .onReceive(monitor.$pairBlips) { blips in
            if let found = SoundMonitor.estimate(for: alert, in: blips) { estimate = found }
        }
    }

    /// Where the sound comes from: arrows on a small dial and the words. The
    /// top of the dial is the way that the wearer faces, as on the radar.
    /// Nothing shows before a direction is measured.
    @ViewBuilder private var direction: some View {
        if let estimate, let heading = monitor.heading {
            let shown = RadarView.direction(of: estimate, heading: heading)
            let bearings = shown.bearings
            let mirror = shown.mirror
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.white.opacity(0.5), lineWidth: 1.5)
                    if let mirror { arrow(mirror - heading).opacity(0.35) }
                    ForEach(Array(bearings.enumerated()), id: \.offset) { _, bearing in
                        arrow(bearing - heading)
                    }
                }
                .frame(width: Self.dialSize, height: Self.dialSize)
                Text(shown.words)
                    .font(Self.wordFont)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
        }
    }

    /// An arrow from the middle of the dial to its edge.
    private func arrow(_ degrees: Double) -> some View {
        Image(systemName: "arrow.up")
            .font(.system(size: Self.dialSize * 0.42, weight: .heavy))
            .offset(y: -Self.dialSize * 0.2)
            .rotationEffect(.degrees(degrees))
    }

}

#Preview {
    ContentView()
}
