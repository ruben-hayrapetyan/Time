// Woken by DeviceActivity when a scheduled interval starts or ends, even with the app closed.
// Each lock's end and the emergency cooldown's end are interval ends; reconcile does the rest.
import DeviceActivity
import Foundation

final class MonitorExtension: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        Engine.enforce(Engine.load())
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        let s = Engine.reconcile()
        // Woken a little early (or a lock was extended): look again at the new moment.
        if let l = s.locks.first(where: { Engine.endActivity($0.id) == activity }) { try? Engine.scheduleEnd(l) }
        if activity == Engine.emergencyActivity, let at = s.emergencyLock?.emergency?.unlockAt {
            try? Engine.scheduleEmergency(at: at)
        }
        // A lock carried over from 1.0.x has no activity of its own until one is made.
        Engine.scheduleAll(s, onlyMissing: true)
    }
}
