// Sundial for the wrist — reading the copy the Mac left in iCloud.
//
// Shared by the watch app and the widget: both open the same key-value store and decode the same
// single key. Nothing here talks to Anthropic or to the Mac; the store is the only source.

import Foundation

enum WristReader {
    /// Set in the simulator (`SIMCTL_CHILD_SUNDIAL_SAMPLE=1`) to show made-up figures. iCloud does
    /// not sync into a simulator that is not signed in, so this is how the interface is looked at.
    static var sampleRequested: Bool {
        ProcessInfo.processInfo.environment["SUNDIAL_SAMPLE"] != nil
    }

    /// What is in the store right now, after asking it to pull. `synchronize()` only schedules
    /// the pull; a change that lands later arrives through
    /// `NSUbiquitousKeyValueStore.didChangeExternallyNotification`.
    static func read(store: NSUbiquitousKeyValueStore = .default) -> WristSnapshot? {
        if sampleRequested { return WristSample.snapshot }
        store.synchronize()
        guard let data = store.data(forKey: WristSnapshot.kvKey) else { return nil }
        return WristSnapshot.decode(data)
    }
}

/// Text helpers used by both the app and the widget. Follows the watch's own language, not the
/// Mac's menu setting: the Mac's choice never crosses over, and a watch in Chinese ought to read
/// as Chinese regardless.
enum WL {
    static let zh: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    static func t(_ en: String, _ zh: String) -> String { Self.zh ? zh : en }

    /// The allowance label for display. `label` itself stays English, it is the matching key.
    static func label(_ key: String) -> String {
        if key == "DeepSeek" { return t("Spent today", "今日花费") }
        if !zh { return key }
        if key == "5 hours" { return "5 小时" }
        if key == "Weekly · all models" { return "每周 · 全部模型" }
        if key.hasPrefix("Weekly · ") { return "每周 · " + key.dropFirst("Weekly · ".count) }
        return key
    }

    /// Short form for the tight places: "5h" / "Wk" / "Opus".
    static func shortLabel(_ key: String) -> String {
        if key == "DeepSeek" { return "DS" }
        if key == "5 hours" { return t("5h", "5小时") }
        if key == "Weekly · all models" { return t("Wk", "每周") }
        if key.hasPrefix("Weekly · ") { return String(key.dropFirst("Weekly · ".count)) }
        return key
    }

    /// Reset time in the compact form the Mac uses: "4h32m" / "Thu 14:00".
    static func reset(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "" }
        let secs = d.timeIntervalSince(now)
        if secs <= 0 { return t("soon", "即将") }
        if secs < 24 * 3600 {
            let h = Int(secs) / 3600, m = (Int(secs) % 3600) / 60
            return h > 0 ? "\(h)h\(m)m" : "\(m)m"
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: zh ? "zh_CN" : "en_GB")
        f.dateFormat = "EEE HH:mm"
        return f.string(from: d)
    }

    /// 468243 → "468.2k", same as the Mac.
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }

    /// "just now" / "3 min ago" / "2 h ago".
    static func age(_ secs: TimeInterval) -> String {
        if secs < 90 { return t("just now", "刚刚") }
        if secs < 3600 { return t("\(Int(secs / 60)) min ago", "\(Int(secs / 60)) 分钟前") }
        if secs < 48 * 3600 { return t("\(Int(secs / 3600)) h ago", "\(Int(secs / 3600)) 小时前") }
        return t("\(Int(secs / 86400)) d ago", "\(Int(secs / 86400)) 天前")
    }

    /// One line describing what a session is doing, in the Mac's order of precedence.
    static func status(_ s: WristSnapshot.Session) -> String {
        if s.waiting { return t("Waiting for you", "等你回答") }
        if s.stalled { return t("Not responding", "没有回应") }
        if s.background { return t("Background task", "后台任务") }
        if s.busy { return t("Thinking", "正在思考") }
        if s.unread { return t("Finished · unread", "已完成 · 未读") }
        return t("Idle", "空闲")
    }
}

/// Past this age the figures are shown as history, not as the present. The Mac writes at least
/// every five minutes while awake (WristPublisher.heartbeat), so anything older means the Mac is
/// asleep, offline, or Sundial is not running there.
let wristStaleAfter: TimeInterval = 8 * 60
