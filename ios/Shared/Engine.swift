// The lock itself, shared by the app and its two extensions.
// State lives in the App Group so the DeviceActivity monitor can end the lock (and finish an
// emergency unlock) at the right moment even when the app isn't running.
import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

enum Config {
    static let appGroup = "group.com.rubenhayrapetyan.time"
    static let minLock: TimeInterval = 15 * 60
    static let maxLock: TimeInterval = 7 * 24 * 3600
    static let emergencyTyping: TimeInterval = 90
    static let emergencyCooldown: TimeInterval = 20 * 60
    static let passageWords = 50
    /// Apple caps a store's shielded apps at 50; each lock has its own store.
    static let maxApps = 50
    /// Running locks at once. Apple allows 50 named stores and 20 monitored activities.
    static let maxLocks = 10
}

/// What an emergency unlock lets go of: the whole lock, or one item in it.
enum Target: Codable, Hashable {
    case everything
    case app(ApplicationToken)
    case category(ActivityCategoryToken)
    case web(WebDomainToken)
}

struct Emergency: Codable {
    var target: Target
    /// The passage to type; nil once it's been accepted and the cooldown is running.
    var challenge: String?
    var issuedAt: Date
    var unlockAt: Date?
}

struct Lock: Codable, Identifiable {
    var id = UUID()
    var startedAt: Date
    var endsAt: Date
    var apps: Set<ApplicationToken>
    var categories: Set<ActivityCategoryToken>
    var webDomains: Set<WebDomainToken>
    var emergency: Emergency?

    var isEmpty: Bool { apps.isEmpty && categories.isEmpty && webDomains.isEmpty }
    var itemCount: Int { apps.count + categories.count + webDomains.count }

    var selection: FamilyActivitySelection {
        var s = FamilyActivitySelection()
        s.applicationTokens = apps
        s.categoryTokens = categories
        s.webDomainTokens = webDomains
        return s
    }

    init(startedAt: Date, endsAt: Date, apps: Set<ApplicationToken>, categories: Set<ActivityCategoryToken>,
         webDomains: Set<WebDomainToken>) {
        self.startedAt = startedAt; self.endsAt = endsAt
        self.apps = apps; self.categories = categories; self.webDomains = webDomains
    }

    private enum CodingKeys: String, CodingKey { case id, startedAt, endsAt, apps, categories, webDomains, emergency }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Locks saved by 1.0.x have no id.
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endsAt = try c.decode(Date.self, forKey: .endsAt)
        apps = try c.decode(Set<ApplicationToken>.self, forKey: .apps)
        categories = try c.decode(Set<ActivityCategoryToken>.self, forKey: .categories)
        webDomains = try c.decode(Set<WebDomainToken>.self, forKey: .webDomains)
        emergency = try c.decodeIfPresent(Emergency.self, forKey: .emergency)
    }
}

struct State: Codable {
    /// What's picked on the idle screen for the next lock.
    var selection = FamilyActivitySelection()
    /// Running locks, each with its own timer, soonest to end first.
    var locks: [Lock] = []

    /// The lock with an emergency unlock in progress, if any (only one at a time).
    var emergencyLock: Lock? { locks.first { $0.emergency != nil } }
}

/// How 1.0.x stored things: one lock at most.
private struct StateV1: Decodable {
    var selection = FamilyActivitySelection()
    var lock: Lock?
}

enum Engine {
    static let emergencyActivity = DeviceActivityName("time.emergency")
    private static let endPrefix = "time.end."
    private static let key = "state.v2"
    private static let keyV1 = "state.v1"
    private static let storesKey = "stores.v2"
    /// 1.0.x's single store and end activity; cleared and stopped once the update takes over.
    private static let legacyStore = ManagedSettingsStore(named: .init("time.lock"))
    private static let legacyEndActivity = DeviceActivityName("time.end")

    static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }

    static func store(_ id: UUID) -> ManagedSettingsStore { .init(named: .init("time.lock.\(id.uuidString)")) }
    static func endActivity(_ id: UUID) -> DeviceActivityName { .init(endPrefix + id.uuidString) }

    static func load() -> State {
        if let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(State.self, from: data) { return s }
        // First run after updating from 1.0.x: carry the running lock over unchanged.
        if let data = defaults.data(forKey: keyV1), let old = try? JSONDecoder().decode(StateV1.self, from: data) {
            return State(selection: old.selection, locks: old.lock.map { [$0] } ?? [])
        }
        return State()
    }

    static func save(_ s: State) {
        var s = s
        s.locks.sort { $0.endsAt < $1.endsAt }
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key) }
    }

    /// Makes the shields match the state. Each lock has its own store; iOS combines them, so an
    /// item in two locks stays shielded until both have ended.
    static func enforce(_ s: State) {
        for l in s.locks { apply(l, to: store(l.id)) }
        let live = Set(s.locks.map(\.id.uuidString))
        let known = defaults.stringArray(forKey: storesKey) ?? []
        for id in known where !live.contains(id) {
            if let u = UUID(uuidString: id) { store(u).clearAllSettings() }
        }
        defaults.set(Array(live), forKey: storesKey)
        legacyStore.clearAllSettings()
    }

    private static func apply(_ l: Lock, to store: ManagedSettingsStore) {
        store.shield.applications = l.apps.isEmpty ? nil : l.apps
        store.shield.applicationCategories = l.categories.isEmpty ? nil : .specific(l.categories)
        store.shield.webDomains = l.webDomains.isEmpty ? nil : l.webDomains
        store.shield.webDomainCategories = l.categories.isEmpty ? nil : .specific(l.categories)
        // Apps (Time included) stay deletable during a lock. Deleting Time ends its shields.
        // Winding the clock would end them too, so the clock stays automatic.
        store.application.denyAppRemoval = false
        store.dateAndTime.requireAutomaticDateAndTime = true
    }

    /// Ends locks whose time is up and finishes an emergency unlock whose cooldown is over,
    /// then saves and enforces. Safe to call any time, from the app or the monitor.
    @discardableResult
    static func reconcile(now: Date = Date()) -> State {
        var s = load()
        s.locks = s.locks.compactMap { l in
            var l = l
            if let e = l.emergency, let at = e.unlockAt, at <= now.addingTimeInterval(5) {
                switch e.target {
                case .everything: l.apps = []; l.categories = []; l.webDomains = []
                case .app(let t): l.apps.remove(t)
                case .category(let t): l.categories.remove(t)
                case .web(let t): l.webDomains.remove(t)
                }
                l.emergency = nil
            }
            return (l.isEmpty || now >= l.endsAt.addingTimeInterval(-5)) ? nil : l
        }
        save(s)
        enforce(s)
        stopStale(s)
        return load()
    }

    // MARK: Scheduling
    //
    // DeviceActivity wakes the monitor at the end of an interval. Each lock has its own end
    // activity, and there's one for the emergency cooldown. Intervals must be at least
    // 15 minutes and can't be too long, so each one covers only the last stretch before its moment.

    static func scheduleEnd(_ l: Lock) throws {
        try schedule(endActivity(l.id), at: l.endsAt)
    }

    static func scheduleEmergency(at date: Date) throws {
        try schedule(emergencyActivity, at: date)
    }

    /// Schedules every lock's end and any emergency cooldown. With `onlyMissing`, leaves
    /// activities that are already scheduled alone.
    static func scheduleAll(_ s: State, onlyMissing: Bool = false) {
        let current = Set(DeviceActivityCenter().activities)
        for l in s.locks where !onlyMissing || !current.contains(endActivity(l.id)) {
            try? scheduleEnd(l)
        }
        if let at = s.emergencyLock?.emergency?.unlockAt, !onlyMissing || !current.contains(emergencyActivity) {
            try? scheduleEmergency(at: at)
        }
    }

    /// Stops end activities of locks that are gone, and the cooldown if nothing is counting down.
    private static func stopStale(_ s: State) {
        let center = DeviceActivityCenter()
        let live = Set(s.locks.map { endActivity($0.id) })
        var stale = center.activities.filter { $0.rawValue.hasPrefix(endPrefix) && !live.contains($0) }
        stale.append(legacyEndActivity)
        if s.emergencyLock?.emergency?.unlockAt == nil { stale.append(emergencyActivity) }
        center.stopMonitoring(stale)
    }

    private static func schedule(_ name: DeviceActivityName, at date: Date) throws {
        let center = DeviceActivityCenter()
        center.stopMonitoring([name])
        let now = Date()
        // A minute late is fine; a minute early would leave the lock on until the next check.
        let fire = date.addingTimeInterval(60)
        let start = max(now, fire.addingTimeInterval(-16 * 60))
        let end = max(fire, start.addingTimeInterval(15 * 60 + 30))
        let cal = Calendar.current
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: cal.dateComponents(parts, from: start),
            intervalEnd: cal.dateComponents(parts, from: end),
            repeats: false)
        try center.startMonitoring(name, during: schedule)
    }
}

enum Passage {
    static let words = """
    anchor autumn balance banner basket beacon blanket border bottle branch breeze bridge bright bucket
    cabin candle canvas carpet castle cellar charcoal circle climate cobalt copper corner cotton county
    crystal current custom dancer desert detail dinner divide doctor dollar donkey drawer driver eagle
    easel effort elbow empire engine evening fabric falcon farmer feather fence fiction filter finger
    forest fossil frozen garden gentle glacier global gravel guitar hammer harbor harvest helmet hollow
    honest horizon humble hunter island jacket jungle kettle kitten ladder lantern layer legend lemon
    letter lizard lumber magnet mammal marble meadow melody mirror modest morning mosaic motion napkin
    narrow nature needle network noble number object ocean office orange orbit outline oxygen paddle
    palace pencil pepper planet pocket poetry powder prairie puzzle quarter quiet rabbit radius random
    ribbon riddle rocket rubber saddle salmon sandal season shadow signal silver singer sketch slogan
    socket spider spiral spring statue stream studio summit sunset switch symbol tablet talent temple
    thunder ticket timber tissue tomato tunnel turtle umbrella valley velvet vessel violin voyage walnut
    wander window winter wizard wonder yellow zipper
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    static func make(_ n: Int = Config.passageWords) -> String {
        (0..<n).map { _ in words.randomElement()! }.joined(separator: " ")
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum Fmt {
    /// "2d 14:03:22", "14:03:22", "3:22".
    static func countdown(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded(.up)))
        let d = s / 86400, h = s / 3600 % 24, m = s / 60 % 60, sec = s % 60
        if d > 0 { return String(format: "%dd %02d:%02d:%02d", d, h, m, sec) }
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    /// "15m", "4h", "1d 6h".
    static func length(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        if m < 60 { return "\(m)m" }
        let h = m / 60, d = h / 24
        if d == 0 { return m % 60 == 0 ? "\(h)h" : "\(h)h \(m % 60)m" }
        return h % 24 == 0 ? "\(d)d" : "\(d)d \(h % 24)h"
    }

    static func when(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "today at \(time)" }
        if cal.isDateInTomorrow(date) { return "tomorrow at \(time)" }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) + " at \(time)"
    }
}
