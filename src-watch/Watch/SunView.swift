// Sundial for the wrist — the sun itself, between the two dials.
//
// The same creature as on the Mac (PetView.drawPet), drawn with Canvas from the same geometry and
// the same rules: the rays breathe towards whichever dial is tighter, and take that dial's colour
// at the tip; the body deepens with usage; the expression goes from a grin to a flat line to a
// frown, eyebrows arriving as it gets tense; ✖ eyes past the limit; grey, eyes shut and z's when
// nothing is running; a slow brightening pulse while a session waits for an answer.
//
// It is driven entirely by the clock, so it has no per-frame state to keep in step: every value is
// a function of `now` and of the moment the last state change happened. TimelineView pauses when
// the app leaves the screen, so it costs nothing while the wrist is down.

import SwiftUI

struct SunView: View {
    let snapshot: WristSnapshot?
    /// Dimmed, as the dials are, when the Mac has gone quiet.
    var dimmed = false

    private var busy: Bool { snapshot?.sessions.contains { $0.busy } ?? false }
    private var waiting: Bool { snapshot?.sessions.contains { $0.waiting } ?? false }
    private var asleep: Bool { !busy }
    private var maxPercent: Int { snapshot?.allowances.map { $0.percent }.max() ?? 0 }

    // Moments the state last changed, so the transitions ease instead of snapping.
    @State private var sleepChangedAt = Date.distantPast
    @State private var busyChangedAt = Date.distantPast
    @State private var deadChangedAt = Date.distantPast
    @State private var spinAtStop: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            Canvas { gc, size in
                draw(in: &gc, size: size, now: ctx.date)
            }
        }
        .onChange(of: asleep) { _, _ in sleepChangedAt = Date() }
        .onChange(of: busy) { _, isBusy in
            if !isBusy { spinAtStop = spin(now: Date(), busy: true) }
            busyChangedAt = Date()
        }
        .onChange(of: maxPercent >= 100) { _, _ in deadChangedAt = Date() }
        .opacity(dimmed ? 0.55 : 1)
        .accessibilityLabel(WL.t("The sun", "小太阳"))
        .accessibilityValue(asleep ? WL.t("dozing", "在打盹") : WL.t("awake", "醒着"))
    }

    // MARK: Time-derived state

    /// 0 → 1 over `duration` seconds after `since`, eased.
    private func ramp(since: Date, now: Date, duration: Double) -> Double {
        let x = now.timeIntervalSince(since) / duration
        return easeInOut(min(1, max(0, x)))
    }

    private func easeInOut(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    /// The ring of rays turns while a session is thinking, and settles on the nearest detent when
    /// it stops (nine-fold symmetry, so the settle is invisible; the idle pose is just well defined).
    private func spin(now: Date, busy: Bool) -> Double {
        let step = Double.pi * 2 / 9
        if busy {
            return spinAtStop + now.timeIntervalSince(busyChangedAt) * 0.9
        }
        let target = (spinAtStop / step).rounded() * step
        let k = ramp(since: busyChangedAt, now: now, duration: 0.5)
        return spinAtStop + (target - spinAtStop) * k
    }

    // MARK: Drawing

    private func draw(in gc: inout GraphicsContext, size: CGSize, now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        // Scale: the Mac draws at 0.44 in an 88 pt square; the watch box is smaller and the rays
        // may reach past it (the canvas does not clip), so the body stays a little under the box.
        let s = size.width / 130
        let cx = size.width / 2, cy = size.height / 2

        let sTarget: Double = asleep ? 1 : 0
        let sT = sTarget + (1 - 2 * sTarget) * (1 - ramp(since: sleepChangedAt, now: now, duration: 0.6))
        let deadTarget: Double = maxPercent >= 100 ? 1 : 0
        let deadT = deadTarget + (1 - 2 * deadTarget) * (1 - ramp(since: deadChangedAt, now: now, duration: 0.6))
        let stress = min(1, max(0, Double(maxPercent) / 100))
        let breathe = 1 + 0.022 * sin(t * (1.6 - 0.6 * sT))
        let waitingPulse = waiting && !asleep ? 0.5 + 0.5 * sin(t * 2.6) : 0

        // Colours, blended exactly as the Mac blends them.
        var light = mix(Palette.coralLight, Palette.sleepLight, sT)
        var deep = mix(Palette.coralDeep, Palette.sleepDeep, sT)
        if waitingPulse > 0.001 {
            light = mix(light, Palette.glowLeft, waitingPulse * 0.55)
            deep = mix(deep, Palette.glowLeft, waitingPulse * 0.40)
        }
        let tint = pow(stress, 1.2) * (0.62 + 0.13 * sT)
        let deepenTo = mix(Palette.sunDeepen, Palette.sleepDeepen, sT)
        let bodyLight = mix(light, deepenTo, tint * 0.4)
        let bodyDeep = mix(deep, deepenTo, tint)

        // Which dial pulls which side, and how hard (PetView.gaugePull).
        let dials = snapshot?.dials
        var sides: [(angle: Double, glow: RGB, amount: Double, pull: Double, rate: Double)] = []
        for (angle, row, glow) in [(Double.pi, dials?.left, Palette.glowLeft), (0.0, dials?.right, Palette.glowRight)] {
            guard let row else { continue }
            let pct = Double(row.percent)
            let u = min(1, max(0, pct / 100))
            let k = 0.4 + 0.6 * min(1, max(0, (pct - 15) / 75))
            sides.append((angle, mix(glow, Palette.sleepDeep, 0.25 * sT), pow(u, 0.75), k, 0.9 + 1.1 * u))
        }
        let gaugeMaxPull = 9.5 * s / 0.44, rayPullCap = 18 * s / 0.44
        let spinNow = spin(now: now, busy: busy && !asleep)

        // Rays
        for i in 0..<9 {
            let angle = Double(i) / 9 * 2 * .pi + .pi / 8 + spinNow
            var pull = 0.0
            for side in sides {
                let delta = wrapPi(angle - side.angle)
                let breath = 0.08 + 0.92 * sin(t * side.rate + (side.angle == 0 ? .pi : 0))
                pull += gaugeMaxPull * side.pull * breath * pow(max(0, cos(delta)), 1.4)
            }
            pull = min(pull, rayPullCap)
            let wobble = (1 - sT) * 2.2 * s * sin(t * 1.9 + Double(i) * 1.3)
            let inner = 21 * s
            let outer = max(inner + 4 * s, (49 * s + wobble) * breathe + pull)
            let w = 16.5 * s * (1 + 0.2 * max(0, pull) / gaugeMaxPull)
            var tip = bodyDeep
            for side in sides {
                let a = pow(max(0, cos(wrapPi(angle - side.angle))), 0.5) * side.amount
                guard a > 0.01 else { continue }
                let reach = min(1, max(0, pull / gaugeMaxPull))
                tip = mix(tip, side.glow, min(0.95, a * (0.72 + 0.28 * reach)))
            }
            let rect = CGRect(x: inner, y: -w / 2, width: outer - inner, height: w)
            let path = Path(roundedRect: rect, cornerRadius: w / 2)
                .applying(CGAffineTransform(rotationAngle: angle)
                    .concatenating(CGAffineTransform(translationX: cx, y: cy)))
            // The tint gathers at the far end; the root keeps the body colour.
            let start = CGPoint(x: cx + cos(angle) * inner, y: cy + sin(angle) * inner)
            let end = CGPoint(x: cx + cos(angle) * outer, y: cy + sin(angle) * outer)
            gc.fill(path, with: .linearGradient(
                Gradient(stops: [.init(color: bodyDeep.color, location: 0),
                                 .init(color: bodyDeep.color, location: 0.32),
                                 .init(color: tip.color, location: 1)]),
                startPoint: start, endPoint: end))
        }

        // Body: light at the top, dark at the bottom.
        let r = 30 * s * breathe
        let body = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        gc.fill(body, with: .linearGradient(
            Gradient(colors: [bodyLight.color, bodyDeep.color]),
            startPoint: CGPoint(x: cx, y: cy - r), endPoint: CGPoint(x: cx, y: cy + r)))

        // Face
        let face = Palette.faceDark.color
        let worry = min(1, max(0, (stress - 0.5) / 0.35))
        let eyeY = cy - 2 * s
        // A blink now and then; stateless, from the clock.
        let blinkPhase = fmod(t, 4.3)
        let lidClose = blinkPhase < 0.16 ? easeInOut(1 - abs(blinkPhase / 0.16 - 0.5) * 2) : 0
        let lid = max(lidClose, sT)
        let arcAlpha = easeInOut(max(0, (lid - 0.62) / 0.38))
        for dx in [-12.0 * s, 12.0 * s] {
            let ex = cx + dx
            let h = 6 * s * (1 - lid)
            if h > 0.2, arcAlpha < 1, deadT < 1 {
                gc.fill(Path(ellipseIn: CGRect(x: ex - 2.4 * s, y: eyeY - h / 2, width: 4.8 * s, height: h)),
                        with: .color(face.opacity((1 - arcAlpha) * (1 - deadT))))
            }
            if arcAlpha > 0.01, deadT < 1 {
                var p = Path()
                p.move(to: CGPoint(x: ex - 3 * s, y: eyeY))
                p.addCurve(to: CGPoint(x: ex + 3 * s, y: eyeY),
                           control1: CGPoint(x: ex - 1.5 * s, y: eyeY + 2.4 * s),
                           control2: CGPoint(x: ex + 1.5 * s, y: eyeY + 2.4 * s))
                gc.stroke(p, with: .color(face.opacity(arcAlpha * (1 - deadT))),
                          style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
            }
            if deadT > 0.01 {
                let rr = 3.2 * s
                var x = Path()
                x.move(to: CGPoint(x: ex - rr, y: eyeY - rr)); x.addLine(to: CGPoint(x: ex + rr, y: eyeY + rr))
                x.move(to: CGPoint(x: ex - rr, y: eyeY + rr)); x.addLine(to: CGPoint(x: ex + rr, y: eyeY - rr))
                gc.stroke(x, with: .color(face.opacity(deadT)),
                          style: StrokeStyle(lineWidth: 1.9 * s, lineCap: .round))
            }
        }

        // Eyebrows: "/ \" as it gets tense.
        if worry * (1 - sT) > 0.02 {
            let lift = 2.4 * s * worry
            let browY = eyeY - 6.5 * s
            for dx in [-12.0 * s, 12.0 * s] {
                let ex = cx + dx
                let innerX = dx < 0 ? ex + 3.2 * s : ex - 3.2 * s
                let outerX = dx < 0 ? ex - 3.2 * s : ex + 3.2 * s
                var b = Path()
                b.move(to: CGPoint(x: outerX, y: browY + lift))
                b.addLine(to: CGPoint(x: innerX, y: browY - lift))
                gc.stroke(b, with: .color(face.opacity(worry * (1 - sT))),
                          style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round))
            }
        }

        // Mouth: grin, flat line, frown; a small "o" while dozing.
        let my = cy + 6.5 * s
        if sT > 0.01 {
            let o = Path(ellipseIn: CGRect(x: cx - 2 * s, y: my - 0.5 * s, width: 4 * s, height: 5 * s))
            gc.stroke(o, with: .color(face.opacity(sT)), style: StrokeStyle(lineWidth: 1.4 * s))
        }
        var mouth = Path()
        if stress < 0.5 {
            let grin = 4.9 * s
            mouth.move(to: CGPoint(x: cx - 6.4 * s, y: my - 1.2 * s))
            mouth.addCurve(to: CGPoint(x: cx + 6.4 * s, y: my - 1.2 * s),
                           control1: CGPoint(x: cx - 4.8 * s, y: my + grin),
                           control2: CGPoint(x: cx + 4.8 * s, y: my + grin))
        } else if stress < 0.8 {
            mouth.move(to: CGPoint(x: cx - 4.2 * s, y: my + 1.6 * s))
            mouth.addLine(to: CGPoint(x: cx + 4.2 * s, y: my + 1.6 * s))
        } else {
            mouth.move(to: CGPoint(x: cx - 5.6 * s, y: my + 4.0 * s))
            mouth.addCurve(to: CGPoint(x: cx + 5.6 * s, y: my + 4.0 * s),
                           control1: CGPoint(x: cx - 4.2 * s, y: my - 0.6 * s),
                           control2: CGPoint(x: cx + 4.2 * s, y: my - 0.6 * s))
        }
        gc.stroke(mouth, with: .color(face.opacity(1 - sT)),
                  style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round))

        // z's drifting off while dozing.
        if sT > 0.01 {
            for i in 0..<3 {
                let phase = fmod(t * 0.42 + Double(i) * 0.33, 1.0)
                let fade = easeInOut(phase < 0.5 ? phase * 2 : (1 - phase) * 2)
                let size = (9 + Double(i) * 2) * s / 0.44 * 0.8
                let zx = cx + 26 * s + Double(i) * 9 * s + phase * 6 * s / 0.44
                let zy = cy - 24 * s - phase * 18 * s / 0.44 - Double(i) * 6 * s
                let text = Text("z").font(.system(size: size, weight: .bold))
                gc.draw(text.foregroundColor(face.opacity(fade * 0.55 * sT)),
                        at: CGPoint(x: zx + 1, y: zy + 1), anchor: .center)
                gc.draw(text.foregroundColor(.white.opacity(fade * 0.8 * sT)),
                        at: CGPoint(x: zx, y: zy), anchor: .center)
            }
        }
    }

    private func wrapPi(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 2 * .pi)
        if x > .pi { x -= 2 * .pi }
        if x < -.pi { x += 2 * .pi }
        return x
    }

    // MARK: Colours

    struct RGB {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
    }

    private func mix(_ a: RGB, _ b: RGB, _ f: Double) -> RGB {
        let k = min(1, max(0, f))
        return RGB(r: a.r + (b.r - a.r) * k, g: a.g + (b.g - a.g) * k, b: a.b + (b.b - a.b) * k)
    }

    /// The Mac palette (Theme.swift), dark-mode variants where they differ.
    enum Palette {
        static let coralLight  = RGB(r: 0.914, g: 0.596, b: 0.451)
        static let coralDeep   = RGB(r: 0.769, g: 0.404, b: 0.271)
        static let sleepLight  = RGB(r: 0.686, g: 0.663, b: 0.639)
        static let sleepDeep   = RGB(r: 0.549, g: 0.525, b: 0.502)
        static let sleepDeepen = RGB(r: 0.302, g: 0.278, b: 0.259)
        static let sunDeepen   = RGB(r: 0.545, g: 0.157, b: 0.114)
        static let faceDark    = RGB(r: 0.145, g: 0.106, b: 0.086)
        static let glowLeft    = RGB(r: 1.000, g: 0.855, b: 0.573)
        static let glowRight   = RGB(r: 1.000, g: 0.714, b: 0.733)
    }
}
