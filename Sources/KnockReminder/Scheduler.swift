import Foundation
import AppKit

/// 定时提醒调度器：负责间隔型/定点型调度、活跃时段、工作日、锁屏休眠监听与提醒队列
@MainActor
final class ReminderScheduler {
    private let store: ConfigStore
    private var nextAt: [String: Date] = [:]
    private var intervalOf: [String: TimeInterval] = [:]
    private var firedKey: [String: String] = [:]
    private var screenLocked = false

    private var queue: [ReminderItem] = []
    private(set) var current: ReminderItem?
    private var isShowingOverlay = false

    private var tickTimer: Timer?
    private var menuTimer: Timer?

    /// 需要弹出浮层时回调
    var onShowReminder: ((ReminderItem) -> Void)?
    /// 需要刷新菜单栏文案时回调
    var onMenuNeedsUpdate: (() -> Void)?

    init(store: ConfigStore) {
        self.store = store
        syncSchedule(reset: true)
        observeSystemPower()

        tickTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        menuTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onMenuNeedsUpdate?() }
        }
    }

    /// 监听锁屏、解锁与系统唤醒，锁屏/休眠期间不打扰，回来后重新计时
    private func observeSystemPower() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = true }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.screenLocked = false
                self?.syncSchedule(reset: true)
                self?.onMenuNeedsUpdate?()
            }
        }
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = true }
        }
        wsnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.screenLocked = false
                self?.syncSchedule(reset: true)
                self?.onMenuNeedsUpdate?()
            }
        }
    }

    /// 配置变更后同步调度表
    func handleConfigChanged(beforeReminders: [ReminderItem], wasPaused: Bool) {
        let beforeMap = Dictionary(uniqueKeysWithValues: beforeReminders.map { ($0.id, $0) })
        for r in store.reminders {
            let old = beforeMap[r.id]
            // 新建或重新启用的提醒从现在开始计时
            if old == nil || (old?.enabled == false && r.enabled) {
                nextAt.removeValue(forKey: r.id)
            }
        }
        syncSchedule(reset: wasPaused && !store.settings.paused)
        onMenuNeedsUpdate?()
    }

    func syncSchedule(reset: Bool = false) {
        let now = Date()
        for r in store.reminders where r.mode == .interval {
            let sec = TimeInterval(r.intervalMin * 60)
            if reset || nextAt[r.id] == nil || intervalOf[r.id] != sec {
                nextAt[r.id] = now.addingTimeInterval(sec)
                intervalOf[r.id] = sec
            }
        }
    }

    private func hm(_ date: Date) -> String {
        let cal = Calendar.current
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        return String(format: "%02d:%02d", h, m)
    }

    private func dayKey(_ date: Date) -> String {
        let cal = Calendar.current
        return "\(cal.component(.year, from: date))-\(cal.component(.month, from: date))-\(cal.component(.day, from: date))"
    }

    private func toMinutes(_ s: String) -> Int {
        let parts = s.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return 0 }
        return parts[0] * 60 + parts[1]
    }

    private func dayAllowed(_ date: Date) -> Bool {
        if !store.settings.weekdaysOnly { return true }
        let weekday = Calendar.current.component(.weekday, from: date) // 1=周日, 2..6=周一..五
        return (2...6).contains(weekday)
    }

    private func inActiveHours(_ date: Date) -> Bool {
        let s = toMinutes(store.settings.activeStart)
        let e = toMinutes(store.settings.activeEnd)
        let cal = Calendar.current
        let n = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        if s == e { return true }
        return s < e ? (n >= s && n < e) : (n >= s || n < e)
    }

    private func tick() {
        let now = Date()
        let canFire = !store.settings.paused && !screenLocked && dayAllowed(now)
        for r in store.reminders where r.enabled {
            if r.mode == .times {
                let t = hm(now)
                guard r.times.contains(t) else { continue }
                let k = "\(r.id)@\(t)"
                if firedKey[k] == dayKey(now) { continue }
                firedKey[k] = dayKey(now)
                if canFire { enqueue(r) }
            } else {
                if nextAt[r.id] == nil { syncSchedule() }
                guard let target = nextAt[r.id], now >= target else { continue }
                nextAt[r.id] = now.addingTimeInterval(intervalOf[r.id] ?? TimeInterval(r.intervalMin * 60))
                if canFire && inActiveHours(now) { enqueue(r) }
            }
        }
    }

    /// 计算最近一次即将触发的提醒文案
    func upcomingText() -> String? {
        if store.settings.paused { return nil }
        let now = Date()
        let cal = Calendar.current
        var best: (date: Date, title: String)?

        for r in store.reminders where r.enabled {
            var candidate: Date?
            if r.mode == .interval {
                candidate = nextAt[r.id]
            } else {
                for hhmm in r.times {
                    let parts = hhmm.split(separator: ":").compactMap { Int($0) }
                    guard parts.count == 2 else { continue }
                    var comps = cal.dateComponents([.year, .month, .day], from: now)
                    comps.hour = parts[0]
                    comps.minute = parts[1]
                    comps.second = 0
                    guard var target = cal.date(from: comps) else { continue }
                    if target <= now {
                        target = cal.date(byAdding: .day, value: 1, to: target) ?? target
                    }
                    if candidate == nil || target < candidate! {
                        candidate = target
                    }
                }
            }
            if let t = candidate, best == nil || t < best!.date {
                best = (t, r.title)
            }
        }
        guard let b = best else { return nil }
        return "\(b.title) \(hm(b.date))"
    }

    /// 立即入队展示（避免重复入队同一条提醒）
    func enqueue(_ reminder: ReminderItem) {
        if current?.id == reminder.id || queue.contains(where: { $0.id == reminder.id }) {
            return
        }
        queue.append(reminder)
        showNext()
    }

    /// 立即测试某条提醒
    func triggerTest(_ reminder: ReminderItem) {
        var testItem = ConfigStore.sanitizeReminder(reminder)
        testItem.id = "test-\(testItem.id)-\(Int(Date().timeIntervalSince1970 * 1000))"
        enqueue(testItem)
    }

    private func showNext() {
        guard !isShowingOverlay, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        current = next
        isShowingOverlay = true
        onShowReminder?(next)
    }

    /// 浮层关闭后释放状态并检查队列下一项
    func notifyOverlayClosed(snooze: Bool) {
        let finished = current
        current = nil
        isShowingOverlay = false

        if snooze, let r = finished {
            let delay = TimeInterval(store.settings.snoozeMin * 60)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor in self?.enqueue(r) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            Task { @MainActor in self?.showNext() }
        }
    }
}
