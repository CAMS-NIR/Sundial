// Sundial for the wrist — the one screen.
//
// Top: the two dials, same sides and colours as the Mac. Then one card per session. At the bottom,
// which Mac this came from and how old it is. When the figures are older than a few minutes they
// are still shown, but under a plain notice, because a stale number that looks current is worse
// than no number.

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: WristStore

    var body: some View {
        NavigationStack {
            // Re-evaluated every 30 s so the ages and reset countdowns keep moving without any
            // timer of our own; the turn timers use Text's own `.timer` style and tick by themselves.
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                ScrollView {
                    if let s = store.snapshot {
                        Dashboard(snapshot: s, now: ctx.date)
                    } else {
                        WaitingView()
                    }
                }
            }
            .navigationTitle("Sundial")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel(WL.t("Refresh", "刷新"))
                }
            }
        }
    }
}

// MARK: - Nothing yet

struct WaitingView: View {
    var body: some View {
        VStack(spacing: 10) {
            SunGlyph(size: 44, asleep: true)
                .padding(.top, 8)
            Text(WL.t("Nothing from the Mac yet", "还没收到 Mac 的数据"))
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(WL.t("Run Sundial on the Mac, signed in to the same iCloud account. The first copy can take a minute or two to arrive.",
                      "请在 Mac 上运行 Sundial,并登录同一个 iCloud 账号。第一次同步可能要等一两分钟。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - The dashboard

struct Dashboard: View {
    let snapshot: WristSnapshot
    let now: Date

    private var stale: Bool { snapshot.age(now: now) > wristStaleAfter }

    var body: some View {
        VStack(spacing: 12) {
            if stale {
                Notice(icon: "moon.zzz.fill",
                       text: WL.t("\(snapshot.host) last wrote \(WL.age(snapshot.age(now: now)))",
                                  "\(snapshot.host) 最后更新于\(WL.age(snapshot.age(now: now)))"))
            }
            DialsRow(snapshot: snapshot, now: now, dimmed: stale)

            if snapshot.needsLogin {
                Notice(icon: "person.crop.circle.badge.exclamationmark",
                       text: WL.t("Sign in to Claude on the Mac to see usage",
                                  "在 Mac 上登录 Claude 后才能看到用量"))
            } else if snapshot.allowances.isEmpty, let err = snapshot.usageError {
                Notice(icon: "exclamationmark.triangle", text: err)
            }

            if snapshot.sessions.isEmpty {
                Text(WL.t("No session running", "没有会话在运行"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            } else {
                VStack(spacing: 8) {
                    // A session waiting for an answer goes to the top, as on the Mac.
                    ForEach(snapshot.sessions.sorted { $0.waiting && !$1.waiting }, id: \.id) { s in
                        SessionCard(session: s, dimmed: stale)
                    }
                }
            }

            Footer(snapshot: snapshot, now: now)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 8)
    }
}

struct Notice: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Dials

struct DialsRow: View {
    let snapshot: WristSnapshot
    let now: Date

    var dimmed = false

    var body: some View {
        let d = snapshot.dials
        // The sun sits between the dials as on the Mac; its rays may reach over them, which is the point.
        HStack(alignment: .top, spacing: 2) {
            if let l = d.left {
                Dial(allowance: l, side: .left, now: now).opacity(dimmed ? 0.55 : 1)
            }
            SunView(snapshot: snapshot, dimmed: dimmed)
                .frame(width: 66, height: 66)
                .zIndex(1)
            if let r = d.right {
                Dial(allowance: r, side: .right, now: now).opacity(dimmed ? 0.55 : 1)
            }
        }
        .frame(maxWidth: .infinity)
        if d.left == nil && d.right == nil && !snapshot.needsLogin {
            Text(WL.t("Usage unavailable", "用量不可用"))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// One allowance dial: a ring that fills clockwise from twelve o'clock, the figure in the middle,
/// the name and the reset time beneath. An overrun is drawn as a full ring with the real figure
/// (106%) in the middle, never clamped — same rule as the Mac.
struct Dial: View {
    let allowance: WristSnapshot.Allowance
    let side: WristStyle.Side
    let now: Date

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Ring(fraction: Double(allowance.percent) / 100, colour: WristStyle.dial(side), width: 6)
                Text(allowance.display ?? "\(allowance.percent)%")
                    .font(.system(size: allowance.display == nil ? 15 : 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
            }
            .frame(width: 64, height: 64)
            Text(WL.label(allowance.label))
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(allowance.detail ?? WL.reset(allowance.resetAt, now: now))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(WL.label(allowance.label)), \(allowance.display ?? "\(allowance.percent)%")")
    }
}

struct Ring: View {
    let fraction: Double
    let colour: Color
    let width: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(WristStyle.track, lineWidth: width)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(colour, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))   // start at twelve o'clock, run clockwise
        }
    }
}

// MARK: - Sessions

struct SessionCard: View {
    let session: WristSnapshot.Session
    let dimmed: Bool

    private var ctxFraction: Double {
        session.ctxLimit > 0 ? Double(session.ctxTokens) / Double(session.ctxLimit) : 0
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title.isEmpty ? WL.t("Untitled session", "未命名会话") : session.title)
                    .font(.system(.footnote, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 4) {
                    if session.waiting {
                        Circle().fill(.orange).frame(width: 6, height: 6)
                    } else if session.unread && !session.busy {
                        Circle().fill(WristStyle.coral).frame(width: 6, height: 6)
                    }
                    Text(WL.status(session))
                        .foregroundStyle(session.waiting ? .orange : .secondary)
                    if session.busy, let since = session.since {
                        Text("·").foregroundStyle(.tertiary)
                        // Counts up on its own; the Mac never has to rewrite the store for it.
                        Text(since, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            // The context dial: how full the window is, with the figure beneath.
            VStack(spacing: 2) {
                ZStack {
                    Ring(fraction: ctxFraction, colour: WristStyle.coral, width: 4)
                    Text("\(Int((ctxFraction * 100).rounded()))")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .monospacedDigit()
                }
                .frame(width: 30, height: 30)
                Text(WL.tokens(session.ctxTokens))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityLabel(WL.t("Context \(Int((ctxFraction * 100).rounded())) percent",
                                     "上下文已用 \(Int((ctxFraction * 100).rounded()))%"))
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .opacity(dimmed ? 0.55 : 1)
    }
}

// MARK: - Footer

struct Footer: View {
    let snapshot: WristSnapshot
    let now: Date

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 4) {
                if !snapshot.tier.isEmpty {
                    Text(snapshot.tier)
                    Text("·")
                }
                Text(snapshot.host).lineLimit(1)
            }
            Text(WL.age(snapshot.age(now: now)))
        }
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
        .padding(.top, 2)
    }
}

// MARK: - The sun

/// A small static sun, body and rays only, like the one in the Mac's menu bar.
struct SunGlyph: View {
    let size: CGFloat
    var asleep = false

    var body: some View {
        let colour = asleep ? Color(white: 0.55) : WristStyle.coral
        ZStack {
            ForEach(0..<9, id: \.self) { i in
                Capsule()
                    .fill(colour)
                    .frame(width: size * 0.13, height: size * 0.3)
                    .offset(y: -size * 0.36)
                    .rotationEffect(.degrees(Double(i) / 9 * 360 + 22.5))
            }
            Circle().fill(colour).frame(width: size * 0.5, height: size * 0.5)
        }
        .frame(width: size, height: size)
    }
}

#Preview {
    ContentView().environmentObject(WristStore())
}
