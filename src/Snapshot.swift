// Sundial — the wrist copy.
//
// What the Mac writes to iCloud and the watch reads back. This file is compiled into the macOS
// app, the watchOS app and the watch widget, so it imports Foundation only: no AppKit, no
// UsageRow, no PetModel. Anything the watch needs to know has to be spelled out here as plain
// values.
//
// The watch has no route to the Mac's Keychain or to ~/.claude. It cannot fetch usage itself
// (the sign-in flow pastes a code from a browser, which a watch does not have) and it cannot see
// the transcripts at all. So the Mac stays the only reader of both, and ships a digest through
// iCloud's key-value store. Percentages, reset times, session titles and context figures cross
// over; **the OAuth token never does**.

import Foundation

struct WristSnapshot: Codable, Equatable {
    /// Bump when the shape changes in a way an older watch app could misread. The watch refuses
    /// snapshots from a newer format rather than guessing.
    static let formatVersion = 1
    /// The one key in the key-value store. Everything is a single JSON blob under it, so a partial
    /// sync can never show new allowances beside old sessions.
    static let kvKey = "wrist.snapshot"
    /// The store identifier is the same string in all three entitlements files: the Mac app, the
    /// watch app and the widget all open `$(TeamIdentifierPrefix)com.cams-nir.sundial`. Anything
    /// else and the three are looking at three different stores, silently.

    struct Allowance: Codable, Equatable {
        /// Kept as the English matching key (`5 hours`, `Weekly · Opus`, `DeepSeek`) exactly like
        /// `UsageRow.label`, and for the same reason: the watch decides which dial gets which
        /// allowance by matching on it, and translates only for display.
        var label: String
        var percent: Int
        var resetAt: Date?
        /// Text for the middle of the dial when a percentage is not the useful number (DeepSeek's
        /// balance is money). nil means the ordinary "N%".
        var display: String?
        var detail: String?
    }

    struct Session: Codable, Equatable {
        var id: String
        var title: String
        var busy: Bool
        var waiting: Bool
        var background: Bool
        var stalled: Bool
        var unread: Bool
        /// When the current turn started. The watch works out the elapsed time itself, so the
        /// Mac does not have to rewrite the store once a second to keep a timer moving.
        var since: Date?
        var ctxTokens: Int
        var ctxLimit: Int
    }

    var version: Int = WristSnapshot.formatVersion
    /// When the Mac wrote this. The watch shows the age, and past a few minutes says so plainly:
    /// a Mac that has gone to sleep stops writing, and a frozen figure presented as current would
    /// be a lie.
    var writtenAt: Date
    /// The Mac's name, so a person with two Macs knows which one is talking.
    var host: String
    var tier: String
    var allowances: [Allowance]
    var sessions: [Session]
    /// The Mac has no usable token. The watch says "sign in on the Mac" instead of showing two
    /// empty dials.
    var needsLogin: Bool
    /// First line of the Mac's usage error, if any. The Mac's own messages say things like
    /// "double-click to retry", which mean nothing on a wrist, so only the first line crosses.
    var usageError: String?

    /// What "has anything changed" means for the publisher: everything except the timestamp,
    /// with context figures rounded to whole percent. A running turn moves `ctxTokens` on every
    /// poll, and the store is not a channel for a number that changes several times a second;
    /// the watch draws a small arc where a fraction of a percent is invisible anyway.
    func sameContent(as other: WristSnapshot) -> Bool {
        coarse() == other.coarse()
    }

    private func coarse() -> WristSnapshot {
        var c = self
        c.writtenAt = .distantPast
        c.sessions = sessions.map {
            var s = $0
            let unit = s.ctxLimit > 0 ? max(1, s.ctxLimit / 100) : 10_000
            s.ctxTokens = (s.ctxTokens / unit) * unit
            return s
        }
        return c
    }

    // MARK: Which allowance goes on which dial

    /// Mirrors `PetModel.ringRows` on the Mac: left dial is the five-hour allowance, right dial is
    /// whichever weekly limit is under the most pressure. DeepSeek reports one figure and takes
    /// the right dial alone. Duplicated here rather than shared because `PetModel` imports AppKit.
    var dials: (left: Allowance?, right: Allowance?) {
        if let ds = allowances.first(where: { $0.label == "DeepSeek" }) { return (nil, ds) }
        let left = allowances.first { $0.label.contains("5 hours") } ?? allowances.first
        let weeklies = allowances.filter { $0.label.hasPrefix("Weekly") }
        let right = weeklies.max { $0.percent < $1.percent }
            ?? allowances.first { $0.label != left?.label }
        return (left, right)
    }

    /// How old the snapshot is, in seconds, never negative (clocks on two devices disagree).
    func age(now: Date = Date()) -> TimeInterval { max(0, now.timeIntervalSince(writtenAt)) }

    // MARK: Wire format

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func encoded() throws -> Data { try Self.encoder.encode(self) }

    /// nil for anything that is not a snapshot this version understands. A newer format is
    /// refused outright: guessing at fields would show wrong numbers with full confidence.
    static func decode(_ data: Data) -> WristSnapshot? {
        guard let s = try? decoder.decode(WristSnapshot.self, from: data),
              s.version <= formatVersion else { return nil }
        return s
    }
}
