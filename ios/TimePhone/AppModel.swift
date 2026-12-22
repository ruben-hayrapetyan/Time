import DeviceActivity
import FamilyControls
import Foundation
import Observation

struct UserError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor @Observable
final class AppModel {
    private(set) var state: State
    private(set) var authorized: Bool
    var message: String?
    /// Shown inside the emergency sheet, where an alert can't appear.
    var emergencyError: String?

    init() {
        state = Engine.reconcile()
        authorized = AuthorizationCenter.shared.authorizationStatus == .approved
        // A lock carried over from 1.0.x needs its own end scheduled.
        Engine.scheduleAll(state, onlyMissing: true)
    }

    var locks: [Lock] { state.locks }
    func lock(_ id: UUID) -> Lock? { state.locks.first { $0.id == id } }

    /// Run when the app comes forward: catch up on anything the monitor may have missed.
    func refresh() {
        state = Engine.reconcile()
        authorized = AuthorizationCenter.shared.authorizationStatus == .approved
        Engine.scheduleAll(state)
    }

    func requestAccess() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        } catch {
            message = "Time needs Screen Time access to lock apps. \(error.localizedDescription)"
        }
        authorized = AuthorizationCenter.shared.authorizationStatus == .approved
    }

    /// The idle screen's picks for the next lock.
    func pickNext(_ sel: FamilyActivitySelection) {
        var s = Engine.load()
        s.selection = sel
        commit(s)
    }

    /// Adds picks to a running lock. The picker can only add: anything unticked stays locked.
    func add(_ sel: FamilyActivitySelection, to id: UUID) {
        var s = Engine.load()
        guard let i = s.locks.firstIndex(where: { $0.id == id }) else { return }
        var l = s.locks[i]
        l.apps.formUnion(sel.applicationTokens)
        l.categories.formUnion(sel.categoryTokens)
        l.webDomains.formUnion(sel.webDomainTokens)
        if l.apps.count > Config.maxApps {
            return fail("iOS can lock at most \(Config.maxApps) apps in one lock. Pick a category, or start another lock.")
        }
        s.locks[i] = l
        commit(s)
    }

    /// Starts a new lock with its own timer, alongside any that are running.
    @discardableResult
    func startLock(_ sel: FamilyActivitySelection, for length: TimeInterval) -> Bool {
        var s = Engine.load()
        guard sel.itemCount > 0 else { fail("Pick at least one app first."); return false }
        guard sel.applicationTokens.count <= Config.maxApps else {
            fail("iOS can lock at most \(Config.maxApps) apps in one lock. Pick a category to cover more.")
            return false
        }
        guard s.locks.count < Config.maxLocks else {
            fail("Up to \(Config.maxLocks) locks can run at once. Add apps to one that's running instead.")
            return false
        }
        let now = Date()
        let length = min(max(length, Config.minLock), Config.maxLock)
        let l = Lock(startedAt: now, endsAt: now.addingTimeInterval(length),
                     apps: sel.applicationTokens, categories: sel.categoryTokens, webDomains: sel.webDomainTokens)
        s.locks.append(l)
        commit(s)
        do { try Engine.scheduleEnd(l) } catch {
            message = "Locked, but iOS wouldn't schedule the unlock (\(error.localizedDescription)). Open Time after the timer ends to unlock."
        }
        return true
    }

    /// Adds time to one lock, never past 7 days from now.
    func extend(_ id: UUID, by t: TimeInterval) {
        var s = Engine.load()
        guard let i = s.locks.firstIndex(where: { $0.id == id }) else { return }
        let cap = Date().addingTimeInterval(Config.maxLock)
        guard s.locks[i].endsAt < cap else { return fail("A lock can't run more than 7 days ahead.") }
        s.locks[i].endsAt = min(s.locks[i].endsAt.addingTimeInterval(t), cap)
        let l = s.locks[i]
        commit(s)
        try? Engine.scheduleEnd(l)
    }

    // MARK: Emergency unlock (one at a time, across all locks)

    func emergencyStart(_ id: UUID, _ target: Target) {
        var s = Engine.load()
        if s.emergencyLock?.emergency?.unlockAt != nil { return fail("An emergency unlock is already counting down.") }
        guard let i = s.locks.firstIndex(where: { $0.id == id }) else { return }
        for j in s.locks.indices { s.locks[j].emergency = nil }
        s.locks[i].emergency = Emergency(target: target, challenge: Passage.make(), issuedAt: Date())
        commit(s)
    }

    func emergencySubmit(_ text: String) {
        emergencyError = nil
        var s = Engine.load()
        guard let i = s.locks.firstIndex(where: { $0.emergency?.challenge != nil }),
              var e = s.locks[i].emergency, let challenge = e.challenge else { return }
        guard Passage.normalize(text) == Passage.normalize(challenge) else {
            return emergencyFail("That doesn't match the passage exactly.")
        }
        let typed = Date().timeIntervalSince(e.issuedAt)
        guard typed >= Config.emergencyTyping else {
            return emergencyFail("That was too fast to have been typed (\(Int(typed))s). Type it by hand.")
        }
        let at = Date().addingTimeInterval(Config.emergencyCooldown)
        e.challenge = nil
        e.unlockAt = at
        s.locks[i].emergency = e
        commit(s)
        do { try Engine.scheduleEmergency(at: at) } catch {
            message = "Accepted, but iOS wouldn't schedule it. Open Time once the wait is over to finish."
        }
    }

    func emergencyCancel() {
        var s = Engine.load()
        for i in s.locks.indices { s.locks[i].emergency = nil }
        commit(s)
        DeviceActivityCenter().stopMonitoring([Engine.emergencyActivity])
    }

    /// Called each second by the views, so an ending lock or cooldown takes effect on screen.
    func tick() {
        let now = Date()
        if state.locks.contains(where: { now >= $0.endsAt || ($0.emergency?.unlockAt.map { now >= $0 } ?? false) }) {
            state = Engine.reconcile()
        }
    }

    private func commit(_ s: State) {
        Engine.save(s)
        Engine.enforce(s)
        state = Engine.load()
    }

    private func fail(_ m: String) { message = m }
    private func emergencyFail(_ m: String) { emergencyError = m }
}

