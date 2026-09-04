// Sundial for the wrist — the complications.
//
// Four faces of the same figure. The circular and corner ones carry the five-hour dial alone; the
// rectangular one carries both dials and a line about the sessions; the inline one is a single
// line of text. WidgetKit decides when the timeline is reloaded (a budget of a few dozen times a
// day), so these are read as "about right", and the app is where the live picture is.

import SwiftUI
import WidgetKit

struct WristEntry: TimelineEntry {
    let date: Date
    let snapshot: WristSnapshot?
}

struct WristProvider: TimelineProvider {
    func placeholder(in context: Context) -> WristEntry {
        WristEntry(date: .now, snapshot: WristSample.snapshot)
    }

    func getSnapshot(in context: Context, completion: @escaping (WristEntry) -> Void) {
        let snap = context.isPreview ? WristSample.snapshot : WristReader.read()
        completion(WristEntry(date: .now, snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WristEntry>) -> Void) {
        let entry = WristEntry(date: .now, snapshot: WristReader.read())
        // The Mac writes about once a minute while things change; fifteen minutes is the
        // shortest interval WidgetKit will honour for long, and the app reloads the timeline
        // itself the moment iCloud reports a new value.
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }
}

struct SundialWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WristEntry

    private var snap: WristSnapshot? { entry.snapshot }
    private var left: WristSnapshot.Allowance? { snap?.dials.left }
    private var right: WristSnapshot.Allowance? { snap?.dials.right }
    private var stale: Bool { snap.map { $0.age(now: entry.date) > wristStaleAfter } ?? true }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryCorner: corner
            case .accessoryInline: inline
            default: rectangular
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }

    /// The five-hour dial, or the right-hand one when there is no five-hour allowance (DeepSeek).
    private var primary: WristSnapshot.Allowance? { left ?? right }

    private var circular: some View {
        Group {
            if let a = primary {
                Gauge(value: gaugeValue(a)) {
                    Text(WL.shortLabel(a.label))
                } currentValueLabel: {
                    Text(a.display ?? "\(a.percent)")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .minimumScaleFactor(0.6)
                }
                .gaugeStyle(.accessoryCircular)
                .tint(left != nil ? WristStyle.honey : WristStyle.apricot)
                .opacity(stale ? 0.6 : 1)
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    SunMark(size: 26)
                }
            }
        }
        .widgetAccentable()
    }

    private var corner: some View {
        Group {
            if let a = primary {
                Text(a.display ?? "\(a.percent)%")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .minimumScaleFactor(0.6)
                    .widgetLabel {
                        Gauge(value: gaugeValue(a)) { Text(WL.shortLabel(a.label)) }
                            .gaugeStyle(.accessoryLinear)
                            .tint(left != nil ? WristStyle.honey : WristStyle.apricot)
                    }
                    .opacity(stale ? 0.6 : 1)
            } else {
                SunMark(size: 22)
            }
        }
        .widgetAccentable()
    }

    private var inline: some View {
        Text(inlineText)
    }

    private var inlineText: String {
        guard let s = snap else { return WL.t("Sundial: nothing yet", "Sundial:暂无数据") }
        var parts: [String] = []
        if let l = left { parts.append("\(WL.shortLabel(l.label)) \(l.display ?? "\(l.percent)%")") }
        if let r = right { parts.append("\(WL.shortLabel(r.label)) \(r.display ?? "\(r.percent)%")") }
        let waiting = s.sessions.filter { $0.waiting }.count
        if waiting > 0 { parts.append(WL.t("\(waiting) waiting", "\(waiting) 个等你")) }
        return parts.isEmpty ? WL.t("No usage", "无用量") : parts.joined(separator: " · ")
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let s = snap {
                if let l = left { bar(l, colour: WristStyle.honey) }
                if let r = right { bar(r, colour: WristStyle.apricot) }
                HStack(spacing: 4) {
                    SunMark(size: 11)
                    Text(sessionLine(s))
                        .font(.caption2)
                        .foregroundStyle(stale ? .tertiary : .secondary)
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 6) {
                    SunMark(size: 16)
                    Text(WL.t("Nothing from the Mac yet", "还没收到 Mac 的数据"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetAccentable()
    }

    private func bar(_ a: WristSnapshot.Allowance, colour: Color) -> some View {
        HStack(spacing: 5) {
            Text(WL.shortLabel(a.label))
                .font(.caption2)
                .frame(width: 30, alignment: .leading)
                .lineLimit(1)
            Gauge(value: gaugeValue(a)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(colour)
            Text(a.display ?? "\(a.percent)%")
                .font(.system(.caption2, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .frame(width: 34, alignment: .trailing)
        }
        .opacity(stale ? 0.6 : 1)
    }

    private func sessionLine(_ s: WristSnapshot) -> String {
        if stale { return WL.t("Mac quiet · \(WL.age(s.age(now: entry.date)))", "Mac 安静 · \(WL.age(s.age(now: entry.date)))") }
        let running = s.sessions.filter { $0.busy }.count
        let waiting = s.sessions.filter { $0.waiting }.count
        let unread = s.sessions.filter { $0.unread && !$0.busy }.count
        var parts: [String] = []
        if waiting > 0 { parts.append(WL.t("\(waiting) waiting for you", "\(waiting) 个等你回答")) }
        if running > 0 { parts.append(WL.t("\(running) running", "\(running) 个在跑")) }
        if unread > 0 { parts.append(WL.t("\(unread) unread", "\(unread) 个未读")) }
        return parts.isEmpty ? WL.t("No session running", "没有会话在运行") : parts.joined(separator: " · ")
    }

    /// Gauges clamp to one turn; the figure beside them still says 106%.
    private func gaugeValue(_ a: WristSnapshot.Allowance) -> Double {
        max(0, min(1, Double(a.percent) / 100))
    }
}

/// The sun as a mark: body and rays, no face. Small enough to sit in a line of text.
struct SunMark: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            ForEach(0..<9, id: \.self) { i in
                Capsule()
                    .frame(width: size * 0.14, height: size * 0.3)
                    .offset(y: -size * 0.36)
                    .rotationEffect(.degrees(Double(i) / 9 * 360 + 22.5))
            }
            Circle().frame(width: size * 0.5, height: size * 0.5)
        }
        .foregroundStyle(WristStyle.coral)
        .frame(width: size, height: size)
    }
}

struct SundialWidget: Widget {
    let kind = "SundialWrist"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WristProvider()) { entry in
            SundialWidgetView(entry: entry)
        }
        .configurationDisplayName("Sundial")
        .description(WL.t("Claude Code allowance and sessions, from the Mac.",
                          "来自 Mac 的 Claude Code 用量与会话。"))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct SundialWidgetBundle: WidgetBundle {
    var body: some Widget {
        SundialWidget()
    }
}

#Preview("Rectangular", as: .accessoryRectangular) {
    SundialWidget()
} timeline: {
    WristEntry(date: .now, snapshot: WristSample.snapshot)
}
