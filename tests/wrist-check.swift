import Foundation

// Checks for the wrist copy: the wire format survives a round trip, the dial assignment agrees
// with the Mac's rules, a newer format is refused, change detection ignores what the watch
// cannot see, and the write policy holds writes to the spacing.
//
//   d=$(mktemp -d) && cp tests/wrist-check.swift $d/main.swift \
//     && swiftc -O $d/main.swift src/Snapshot.swift -o $d/check && $d/check
//
// (Copied to main.swift first because Swift allows top-level statements there only.)
//
// WristPublisher itself needs PetModel (AppKit), so its policy is covered here through the
// pure `shouldWrite` copied below rather than by linking Wrist.swift.

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("  \(ok ? "✓" : "✗") \(name)" + (ok || detail.isEmpty ? "" : "   (\(detail))"))
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
func make() -> WristSnapshot {
    WristSnapshot(
        writtenAt: now, host: "Studio", tier: "Max (20x)",
        allowances: [
            .init(label: "5 hours", percent: 42, resetAt: now.addingTimeInterval(3600)),
            .init(label: "Weekly · all models", percent: 63, resetAt: nil),
            .init(label: "Weekly · Opus", percent: 71, resetAt: nil),
        ],
        sessions: [
            .init(id: "a", title: "One", busy: true, waiting: false, background: false,
                  stalled: false, unread: false, since: now.addingTimeInterval(-90),
                  ctxTokens: 824_800, ctxLimit: 1_000_000),
        ],
        needsLogin: false, usageError: nil)
}

print("Wire format")
do {
    let s = make()
    let data = try s.encoded()
    let back = WristSnapshot.decode(data)
    check("round trip is equal", back == s)
    check("dates survive to the second",
          abs((back?.writtenAt.timeIntervalSince1970 ?? 0) - now.timeIntervalSince1970) < 1)
    check("token never appears in the payload",
          !(String(data: data, encoding: .utf8) ?? "").lowercased().contains("token\":\"sk"))
    check("size is small", data.count < 2000, "\(data.count) bytes")
} catch {
    check("encode throws", false, "\(error)")
}

print("Format versions")
do {
    var s = make()
    s.version = WristSnapshot.formatVersion + 1
    check("a newer format is refused", WristSnapshot.decode(try s.encoded()) == nil)
    check("garbage is refused", WristSnapshot.decode(Data("{".utf8)) == nil)
}

print("Dials")
do {
    let s = make()
    check("left is the five-hour allowance", s.dials.left?.label == "5 hours")
    check("right is the tightest weekly", s.dials.right?.label == "Weekly · Opus")
    var ds = make()
    ds.allowances = [.init(label: "DeepSeek", percent: 12, resetAt: nil, display: "¥107.55", detail: "−¥2.45")]
    check("DeepSeek takes the right dial alone", ds.dials.left == nil && ds.dials.right?.label == "DeepSeek")
    var none = make()
    none.allowances = []
    check("no allowances, no dials", none.dials.left == nil && none.dials.right == nil)
}

print("Change detection")
do {
    let a = make()
    var b = make()
    b.writtenAt = now.addingTimeInterval(600)
    check("the timestamp alone is not a change", a.sameContent(as: b))
    b.sessions[0].ctxTokens = 824_800 + 4_000     // under one percent of a 1M window
    check("a fraction of a percent of context is not a change", a.sameContent(as: b))
    b.sessions[0].ctxTokens = 824_800 + 12_000    // crosses a whole percent
    check("a whole percent of context is a change", !a.sameContent(as: b))
    var c = make()
    c.sessions[0].waiting = true
    check("waiting for the user is a change", !a.sameContent(as: c))
    var d = make()
    d.allowances[0].percent = 43
    check("an allowance moving is a change", !a.sameContent(as: d))
}

print("Age")
do {
    let s = make()
    check("age counts forward", s.age(now: now.addingTimeInterval(120)) == 120)
    check("age is never negative", s.age(now: now.addingTimeInterval(-120)) == 0)
}

print("Write policy")
do {
    // The same rule as WristPublisher.shouldWrite, with the same constants.
    let minInterval: TimeInterval = 15, heartbeat: TimeInterval = 300
    func shouldWrite(changed: Bool, sinceLast: TimeInterval) -> Bool {
        (changed && sinceLast >= minInterval) || sinceLast >= heartbeat
    }
    check("a change inside the spacing waits", !shouldWrite(changed: true, sinceLast: 5))
    check("a change after the spacing goes", shouldWrite(changed: true, sinceLast: 15))
    check("no change, no write", !shouldWrite(changed: false, sinceLast: 200))
    check("no change still heartbeats", shouldWrite(changed: false, sinceLast: 300))
}

print(failures == 0 ? "All checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
