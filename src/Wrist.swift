// Sundial — publishing the wrist copy from the Mac.
//
// Takes the state the pet already has (`PetModel`: allowances from the usage endpoint, sessions
// from the transcripts) and writes a digest to iCloud's key-value store, where the watch app
// picks it up. See Snapshot.swift for why the watch cannot fetch any of this itself.
//
// Why the key-value store and not CloudKit or a server of our own: it needs no server, no
// account of ours, and nothing for another person to configure — their Mac writes to their
// Apple ID, their watch reads from it. The cost is that it only works in a build signed with the
// iCloud entitlement, which is the Xcode build in src-watch/, not the swiftc build in build.sh.
// A build without the entitlement must not touch the store at all: `NSUbiquitousKeyValueStore`
// logs a complaint and syncs nothing, and there is no point paying for a JSON encode every poll
// to feed it. So the entitlement is checked once at launch and the whole thing switches off.

import Foundation
import Security

final class WristPublisher {
    /// The store is meant for data that changes now and then, not a stream, and Apple throttles
    /// apps that write continuously. Session state can change several times a second while the
    /// pet is polling at 0.8 s, so writes are held to this spacing regardless.
    static let minInterval: TimeInterval = 15
    /// Rewrite even an unchanged snapshot this often, so `writtenAt` keeps moving and the watch
    /// can tell a quiet Mac from a Mac that has gone away.
    static let heartbeat: TimeInterval = 300

    static let entitlementKey = "com.apple.developer.ubiquity-kvstore-identifier"

    private let store: NSUbiquitousKeyValueStore?
    private var last: WristSnapshot?
    private var lastWrite = Date.distantPast

    /// True when this build carries the iCloud entitlement, i.e. it was signed through the Xcode
    /// project. Read once; entitlements do not change while a process runs.
    static let entitled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, entitlementKey as CFString, nil)
        guard let s = value as? String else { return false }
        return !s.isEmpty
    }()

    var enabled: Bool { store != nil }

    init() {
        store = Self.entitled ? NSUbiquitousKeyValueStore.default : nil
        // Pull whatever is already in the cloud so the first write does not fight a stale copy.
        store?.synchronize()
        // One line either way, so `log show --predicate 'process == "Sundial"'` settles the first
        // question anyone debugging the watch will have: is this build even trying?
        NSLog(store == nil ? "wrist: no iCloud entitlement in this build; the watch copy is off"
                           : "wrist: iCloud key-value store open")
    }

    /// Build the digest from the model. Only what the watch shows crosses over: all sessions
    /// the pet itself would show (running, or finished and not yet looked at), and every
    /// allowance row.
    static func snapshot(from model: PetModel, host: String, now: Date = Date()) -> WristSnapshot {
        let rows = model.rows.map {
            WristSnapshot.Allowance(label: $0.label, percent: $0.percent, resetAt: $0.resetAt,
                                    display: $0.display, detail: $0.detail)
        }
        let sessions = model.sessions.filter { $0.busy || $0.unread }.prefix(6).map {
            WristSnapshot.Session(id: $0.id, title: $0.title, busy: $0.busy, waiting: $0.waiting,
                                  background: $0.background, stalled: $0.stalled,
                                  unread: $0.unread, since: $0.since,
                                  ctxTokens: $0.ctxTokens, ctxLimit: $0.ctxLimit)
        }
        // Only the first line: the rest is advice about clicking things on the Mac.
        let err = model.errorMsg?.split(separator: "\n").first.map(String.init)
        return WristSnapshot(writtenAt: now, host: host, tier: model.tier,
                             allowances: rows, sessions: Array(sessions),
                             needsLogin: model.needsLogin, usageError: err)
    }

    /// Called from the main thread whenever the model may have changed. Cheap when nothing has:
    /// the snapshot is built and compared, and the store is only written when the content
    /// differs (or the heartbeat is due) and the spacing allows.
    func publish(_ model: PetModel, now: Date = Date()) {
        guard let store else { return }
        let snap = Self.snapshot(from: model, host: Self.hostName, now: now)
        let changed = last.map { !$0.sameContent(as: snap) } ?? true
        guard Self.shouldWrite(changed: changed, sinceLast: now.timeIntervalSince(lastWrite))
        else { return }
        guard let data = try? snap.encoded() else { return }
        store.set(data, forKey: WristSnapshot.kvKey)
        store.synchronize()
        if last == nil { NSLog("wrist: first copy written, %d bytes", data.count) }
        last = snap
        lastWrite = now
    }

    /// The write policy on its own, so it can be checked without a store: a change goes out
    /// once the spacing allows; an unchanged snapshot goes out only as a heartbeat.
    static func shouldWrite(changed: Bool, sinceLast: TimeInterval) -> Bool {
        (changed && sinceLast >= minInterval) || sinceLast >= heartbeat
    }

    private static let hostName: String = {
        let n = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return n.isEmpty ? "Mac" : n
    }()
}
