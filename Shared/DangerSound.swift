import Foundation

/// A sound that a deaf or hard-of-hearing person needs to know about.
struct DangerSound: Equatable {
    let key: String
    let title: String
    let symbol: String
    /// Urgent sounds use the strongest alert.
    let isUrgent: Bool

    /// Maps a label of the built-in sound classifier (version 1) to a danger sound.
    static func match(_ identifier: String) -> DangerSound? {
        table[identifier]
    }

    private static let siren = DangerSound(key: "siren", title: "사이렌", symbol: "light.beacon.max.fill", isUrgent: true)
    private static let horn = DangerSound(key: "horn", title: "경적", symbol: "car.fill", isUrgent: true)
    private static let fireAlarm = DangerSound(key: "fireAlarm", title: "화재 경보", symbol: "flame.fill", isUrgent: true)
    private static let blast = DangerSound(key: "blast", title: "폭발음", symbol: "burst.fill", isUrgent: true)
    private static let glass = DangerSound(key: "glass", title: "유리 깨짐", symbol: "exclamationmark.triangle.fill", isUrgent: true)
    private static let scream = DangerSound(key: "scream", title: "비명 또는 고함", symbol: "person.wave.2.fill", isUrgent: true)
    private static let skid = DangerSound(key: "skid", title: "급제동 소리", symbol: "car.side.fill", isUrgent: true)
    private static let reverse = DangerSound(key: "reverse", title: "후진 경고음", symbol: "truck.box.fill", isUrgent: false)
    private static let baby = DangerSound(key: "baby", title: "아기 울음", symbol: "figure.and.child.holdinghands", isUrgent: false)
    private static let dog = DangerSound(key: "dog", title: "개 짖는 소리", symbol: "dog.fill", isUrgent: false)
    private static let door = DangerSound(key: "door", title: "초인종 또는 노크", symbol: "door.left.hand.closed", isUrgent: false)
    private static let alarmClock = DangerSound(key: "alarmClock", title: "알람 소리", symbol: "alarm.fill", isUrgent: false)

    /// The loud sound without a name. The app finds it from the level alone.
    static let spike = DangerSound(key: "spike", title: "갑작스러운 큰 소리", symbol: "waveform.badge.exclamationmark", isUrgent: false)

    /// Each sound with a name, in the order of the choice list.
    static let all = [siren, horn, fireAlarm, blast, glass, scream, skid, reverse, baby, dog, door, alarmClock]

    // MARK: - The choice of the user

    /// The key of the stored choice: the keys of the sounds that are off,
    /// with commas between them. Each sound is on at the start.
    static let mutedKey = "mutedSounds"

    /// The keys in a stored text.
    static func muted(in text: String) -> Set<String> {
        Set(text.split(separator: ",").map(String.init))
    }

    /// `false` when the user turned the alert for this sound off.
    static func isOn(_ key: String) -> Bool {
        !muted(in: UserDefaults.standard.string(forKey: mutedKey) ?? "").contains(key)
    }

    private static let table: [String: DangerSound] = [
        "siren": siren,
        "civil_defense_siren": siren,
        "police_siren": siren,
        "ambulance_siren": siren,
        "fire_engine_siren": siren,
        "emergency_vehicle": siren,
        "car_horn": horn,
        "air_horn": horn,
        "train_horn": horn,
        "train_whistle": horn,
        "foghorn": horn,
        "smoke_detector": fireAlarm,
        "gunshot_gunfire": blast,
        "boom": blast,
        "glass_breaking": glass,
        "screaming": scream,
        "shout": scream,
        "yell": scream,
        "vehicle_skidding": skid,
        "reverse_beeps": reverse,
        "baby_crying": baby,
        "dog_bark": dog,
        "door_bell": door,
        "knock": door,
        "alarm_clock": alarmClock,
    ]
}
