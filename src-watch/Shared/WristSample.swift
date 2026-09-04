// Sundial for the wrist — made-up figures for the simulator, previews and widget placeholders.

import Foundation

enum WristSample {
    static var snapshot: WristSnapshot {
        let now = Date()
        return WristSnapshot(
            writtenAt: now.addingTimeInterval(-40),
            host: "Studio",
            tier: "Max (20x)",
            allowances: [
                .init(label: "5 hours", percent: 42, resetAt: now.addingTimeInterval(3 * 3600 + 7 * 60)),
                .init(label: "Weekly · all models", percent: 63, resetAt: now.addingTimeInterval(2.4 * 86400)),
                .init(label: "Weekly · Opus", percent: 71, resetAt: now.addingTimeInterval(2.4 * 86400)),
            ],
            sessions: [
                .init(id: "a", title: "Wire the wrist copy into iCloud", busy: true, waiting: false,
                      background: false, stalled: false, unread: false,
                      since: now.addingTimeInterval(-4 * 60 - 12), ctxTokens: 824_800, ctxLimit: 1_000_000),
                .init(id: "b", title: "Fix the snap geometry", busy: true, waiting: true,
                      background: false, stalled: false, unread: false,
                      since: now.addingTimeInterval(-38), ctxTokens: 131_000, ctxLimit: 1_000_000),
                .init(id: "c", title: "Release notes 1.4.0", busy: false, waiting: false,
                      background: false, stalled: false, unread: true,
                      since: nil, ctxTokens: 56_200, ctxLimit: 200_000),
            ],
            needsLogin: false, usageError: nil)
    }
}
