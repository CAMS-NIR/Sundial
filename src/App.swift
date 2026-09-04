// Sundial — a desktop pet that shows Claude Code usage and session state
// This file was split out of main.swift

import AppKit
import Foundation
import ServiceManagement

// MARK: - Window

/// By default the glass view keeps hit testing to itself, which breaks dragging,
/// double-clicking and click-to-mark-read entirely.
/// So forward into contentView; fall back to super when that misses (blank areas still
/// return self, so performDrag keeps working).
@available(macOS 26.0, *)
final class PetGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let content = contentView, let sv = content.superview else {
            return super.hitTest(point)
        }
        let local = convert(point, from: superview)
        if let hit = content.hitTest(convert(local, to: sv)) { return hit }
        return super.hitTest(point)
    }
}

final class PetWindow: NSWindow {
    // Never becomes key: clicking it doesn't steal focus from the current app, so it never draws that focus ring.
    // Dragging, double-clicking and the right-click menu don't depend on key state; the login field is a separate NSAlert window and is unaffected.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = PetModel()
    var window: PetWindow!
    var petView: PetView!
    var fetcher: UsageFetcher!
    var animTimer: Timer?
    var fetchTimer: Timer?
    let watcher = ActivityWatcher()
    /// The wrist copy: writes a digest of the model to iCloud for the watch app. Off in builds
    /// without the iCloud entitlement (see Wrist.swift).
    let wrist = WristPublisher()
    var activityTimer: Timer?
    private var activityPolling = false
    /// The other sun, if it is running. Both builds broadcast on the same channel, so this is how
    /// the Claude and Codex pets find each other across two processes.
    private lazy var neighbour: Neighbour = {
        let n = Neighbour(me: "claude")
        n.onChange = { [weak self] in self?.petView?.needsDisplay = true }
        return n
    }()

    private var anchorTopY: CGFloat?       // top edge position the user chose for the window
    private var anchorLeftX: CGFloat?      // left edge position the user chose for the window
    private var hoverSince: Date?          // when the hover started; linger long enough and we count it as you having seen it
    private var seenWhileHovering = Set<String>()
    private var glassAny: NSView?          // NSGlassEffectView (macOS 26+)
    private var fallbackEffectView: NSVisualEffectView?
    private var statusItem: NSStatusItem?      // menu bar entry point: the way back when the window can't be found
    private var statusSpin: CGFloat = 0        // rotation angle of the little sun in the status bar
    private var statusTimer: Timer?

    static let expandedRadius: CGFloat = 26   // corner radius when expanded; when collapsed the radius turns it into a circle

    @available(macOS 26.0, *)
    private var glassView: NSGlassEffectView? {
        get { glassAny as? NSGlassEffectView }
        set { glassAny = newValue }
    }
    private var adjustingHeight = false    // don't treat a programmatic height change as a user drag

    static let winW: CGFloat = 198
    static let winH: CGFloat = 182   // initial (loading) height; after that it adapts to the content
    static let posKey = "PetWindowTopLeft"
    private var loginInProgress = false   // only read and written on the main thread, so concurrent logins can't overwrite each other

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Under .accessory there is no menu bar, but ⌘X/C/V/A need a main menu before they
        // can be routed to the first responder; without it you can't paste the authorisation
        // code into the login box. The target of these menu items must be left empty so they travel the responder chain.
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem())
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: L("Cut", "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy", "复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste", "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All", "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu

        window = PetWindow(contentRect: NSRect(x: 0, y: 0,
                                               width: Self.winW, height: Self.winH),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        // No system shadow: the window is constantly stretching and reshaping, and the shadow
        // leaves behind a black rectangular outline.
        // Liquid Glass comes with its own edge highlight and sense of depth, so it floats fine without one.
        // No system shadow: the window is constantly stretching and reshaping, and the shadow
        // leaves behind a black rectangular outline;
        // the glass has its own edge highlight, which is enough to make it float
        window.hasShadow = false
        // Don't pin the appearance: follow the system light/dark switch, and let the text use the labelColor family so it flips automatically
        window.level = Self.abovePopups ? .statusBar : .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = false

        petView = PetView(model: model)
        petView.frame = NSRect(x: 0, y: 0, width: Self.winW, height: Self.winH)
        petView.autoresizingMask = [.width, .height]
        petView.focusRingType = .none

        // The card itself = the system's Liquid Glass.
        //
        // About contentView: WWDC25 session 310 asks you to put the content inside
        // contentView and let AppKit handle legibility for you. Measured (A/B over the
        // same background): the moment contentView is set, AppKit adds a legibility
        // backing behind the dense text that fills the whole card, and the glass is
        // flattened into an almost opaque dark slab — nothing behind it comes through
        // at all, the refraction is gone, and with it any sense of liquid glass.
        //
        // So we stack sibling views instead and get the real glass look back; the price is
        // that legibility becomes our own problem, which is solved by semantic colours
        // (the labelColor family, which flips automatically with light/dark) plus measured contrast.
        if #available(macOS 26.0, *) {
            let root = NSView(frame: NSRect(x: 0, y: 0,
                                            width: Self.winW, height: Self.winH))
            root.autoresizingMask = [.width, .height]

            let glass = PetGlassView(
                frame: NSRect(x: 0, y: 0, width: Self.winW, height: Self.winH))
            glass.style = Self.clearGlass ? .clear : .regular
            glass.cornerRadius = Self.expandedRadius
            glass.autoresizingMask = [.width, .height]
            root.addSubview(glass)
            root.addSubview(petView, positioned: .above, relativeTo: glass)
            glassView = glass
            window.contentView = root
        } else {
            let ve = NSVisualEffectView(
                frame: NSRect(x: 0, y: 0, width: Self.winW, height: Self.winH))
            ve.material = .hudWindow
            ve.blendingMode = .behindWindow
            ve.state = .active
            ve.wantsLayer = true
            ve.layer?.cornerRadius = Self.expandedRadius
            ve.layer?.cornerCurve = .continuous
            ve.layer?.masksToBounds = true
            ve.autoresizingMask = [.width, .height]

            // petView must be a sibling of the blur view: as a subview, hiding the blur for
            // "Reduce transparency" would hide the whole interface with it and the app would simply disappear
            let root = NSView(frame: NSRect(x: 0, y: 0,
                                            width: Self.winW, height: Self.winH))
            root.autoresizingMask = [.width, .height]
            root.addSubview(ve)
            root.addSubview(petView, positioned: .above, relativeTo: ve)
            window.contentView = root
            fallbackEffectView = ve
        }

        applyStatusIcon()
        restorePosition()
        window.orderFrontRegardless()

        fetcher = UsageFetcher(model: model)
        fetcher.onUpdate = { [weak self] in
            guard let self else { return }
            self.adjustWindowHeight()
            self.petView.needsDisplay = true
            self.wrist.publish(self.model)
        }

        applyAccessibilitySettings()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.applyAccessibilitySettings()
            }
        // Stop and restart the animation when the displays sleep / wake; don't burn power for nothing on a black screen
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
                [weak self] _ in
                guard let self else { return }
                self.screensAsleep = true
                self.setAnimating(false, fps: 0)
                // The disk polling is **not** stopped outright any more. A dark screen used to mean
                // nobody was looking; with the wrist copy it does not, and stopping the poll while the
                // usage fetch carried on writing produced the worst possible combination — session
                // state frozen at the moment the screen went dark, under a timestamp that kept
                // refreshing, so the watch showed a finished turn as still thinking with the timer
                // climbing, and its own "the Mac has gone quiet" guard never fired because the Mac had
                // not. startActivityTimer drops to the slow rate instead, or stops if nothing is listening.
                self.startActivityTimer()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                guard let self else { return }
                self.screensAsleep = false
                self.updateAnimationState()
                self.startActivityTimer()
            }

        updateAnimationState()

        let fetch = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            self?.fetcher.tick()
        }
        fetch.tolerance = 3            // let the system coalesce wake-ups, which saves power
        RunLoop.main.add(fetch, forMode: .common)
        fetchTimer = fetch
        fetcher.tick()

        startActivityTimer()
        pollActivity()

        petView.onRightClick = { [weak self] event in self?.showMenu(event) }
        petView.onDoubleClick = { [weak self] in
            guard let self else { return }
            if self.model.needsLogin { self.startLogin() } else { self.fetcher.forceRefresh() }
        }
        Self.applyLanguage()                      // before anything draws
        model.minimised = Self.minimised          // restore the persisted state on launch
        petView.onToggleMinimised = { [weak self] in self?.toggleMinimised() }
        petView.onDragEnded = { [weak self] in self?.snapToNeighbour() }
        announcePosition()
        petView.onMarkRead = { [weak self] id in
            guard let self else { return }
            self.watcher.markRead(id)
            if let i = self.model.sessions.firstIndex(where: { $0.id == id }) {
                self.model.sessions[i].unread = false
            }
            self.adjustWindowHeight()
            self.petView.needsDisplay = true
        }
        // Adjust the window height every frame to follow the expansion progress, which gives a continuous stretch animation
        petView.onHoverProgress = { [weak self] in self?.adjustWindowHeight() }
        petView.onHoverChange = { [weak self] hovering in
            guard let self, self.model.hovered != hovering else { return }
            self.model.hovered = hovering
            self.hoverSince = hovering ? Date() : nil
            if !hovering { self.flushSeen() }   // when the mouse moves away, mark what you just looked at as read
            self.petView.needsDisplay = true
        }

        NotificationCenter.default.addObserver(self, selector: #selector(windowMoved),
                                               name: NSWindow.didMoveNotification,
                                               object: window)
    }

    /// Height when fully expanded: top row (sun + gauges) + session blocks + (on hover) detail rows
    private func expandedHeight() -> CGFloat {
        var h: CGFloat = 10 + PetView.topRowH + 2   // card top padding + top row
        if model.loading {
            h += 28
        } else if model.rows.isEmpty, model.errorMsg != nil,
                  (petView?.blocksHeight ?? 0) <= 0 {
            // Only when there aren't even any session blocks does the error message get the whole card to itself
            h += 56 + (model.needsLogin ? 36 : 0)
        } else {
            // Use the continuously varying height from the view; you can't just count the
            // blocks, because the count is discrete — the moment the last block disappears
            // the window drops 50pt in a single frame and all the easing is wasted
            h += petView?.resetLineHeight ?? 0
            h += petView?.blocksHeight ?? 0
            // The detail area's height is interpolated continuously against the expansion progress, so the window can stretch smoothly
            let p = petView?.hoverProgress ?? 0
            if p > 0.001 {
                let detailH = PetView.blockGap + 2 + 19
                    + CGFloat(min(model.rows.count, 5)) * 15 + 18
                h += detailH * p
            }
        }
        return h + 10                               // card bottom padding
    }

    /// The actual window size: interpolated by expansion progress between "just the sun" and "the full card"
    func desiredSize() -> NSSize {
        let e = petView?.expandProgress ?? 1
        let side = PetView.compactSide
        return NSSize(width: side + (Self.winW - side) * e,
                      height: side + (expandedHeight() - side) * e)
    }

    func adjustWindowHeight() {
        let size = desiredSize()
        let f = window.frame
        // The glass shape and tint must be updated **before** the guard: waiting for input
        // doesn't change the window size (the session is still busy, so blocks are neither
        // added nor removed), the guard would return straight away, and so "the glass lights
        // up while it waits for you to choose" wouldn't light up when it should; and once
        // some other size change had painted it on, it would equally fail to go back after
        // the wait ended, potentially hanging around until the unread entry expires (10 minutes).
        applyGlassShape(for: f.size)
        guard abs(f.height - size.height) > 0.25
            || abs(f.width - size.width) > 0.25 else { return }
        if anchorTopY == nil { anchorTopY = f.maxY }
        if anchorLeftX == nil { anchorLeftX = f.minX }
        var newY = anchorTopY! - size.height   // top edge anchored where the user put it, stretches downwards
        var newX = anchorLeftX!                // left edge anchored, expands to the right
        if let screen = window.screen ?? NSScreen.main {
            let vf = screen.visibleFrame
            newY = max(newY, vf.minY)                       // when up against the bottom, push upwards for the time being
            newX = min(newX, vf.maxX - size.width)          // when up against the right, give way to the left
            newX = max(newX, vf.minX)
        }
        adjustingHeight = true
        window.setFrame(NSRect(x: newX, y: newY,
                               width: size.width, height: size.height), display: true)
        adjustingHeight = false
        // The sun slides within the window as the card opens and closes, so its screen position
        // changes without the window being dragged. Without this the neighbour's idea of where this
        // sun is would be a frame or two out of date every time the pointer arrives.
        announcePosition()
        applyGlassShape(for: size)
        // setFrame won't send a make-up mouseExited on behalf of a stationary cursor: recalibrate the hover state by hand after the window shrinks
        if model.hovered, !window.frame.contains(NSEvent.mouseLocation) {
            model.hovered = false
            petView.needsDisplay = true
            adjustWindowHeight()
        }
    }

    /// The mouse resting on the pet for a full 1.2 seconds = you have seen these notifications;
    /// note them down first and only clear them once the mouse moves away, so that blocks don't vanish right under your nose
    private func noteSeenWhileHovering() {
        guard model.hovered, let since = hoverSince,
              Date().timeIntervalSince(since) >= 1.2 else { return }
        for s in model.sessions where s.unread { seenWhileHovering.insert(s.id) }
    }

    /// Once the mouse has left, clear all the unread items you just looked at in one go
    private func flushSeen() {
        guard !seenWhileHovering.isEmpty else { return }
        for id in seenWhileHovering {
            watcher.markRead(id)
            if let i = model.sessions.firstIndex(where: { $0.id == id }) {
                model.sessions[i].unread = false
            }
        }
        seenWhileHovering.removeAll()
        adjustWindowHeight()
        petView.needsDisplay = true
    }

    /// Expanded, it's a glass card with continuous corners; fully collapsed, **the whole slab of glass leaves the stage**
    /// and only a sun is left floating on the desktop.
    /// When it's idle there's no information to carry, so that backing is pure surplus.
    /// When a session is waiting for your input, give the glass a touch of warm colour so it "lights up" by itself
    private func applyGlassShape(for size: NSSize) {
        let e = petView?.expandProgress ?? 1
        let compactR = min(size.width, size.height) / 2
        let radius = compactR + (Self.expandedRadius - compactR) * e
        let waiting = model.sessions.contains { $0.waiting }
        // No tint normally, so the glass follows the system light/dark; tint it warm as a hint while waiting for input
        let tint: NSColor? = waiting ? NSColor.coralDeep.withAlphaComponent(0.24) : nil
        // The glass leaves the stage before the window does: if it only began to fade once the
        // window had already shrunk to sun size, you'd see an obvious round patch of colour
        // simply snap out of existence. Finish it before 0.45, in the same rhythm as the gauges fading out
        let glassAlpha = easeInOut(max(0, min(1, e / 0.45)))
        let noGlass = petView?.reduceTransparency ?? false   // with "Reduce transparency" the glass ought to step aside anyway

        if #available(macOS 26.0, *) {
            guard let g = glassView else { return }
            g.cornerRadius = radius
            if g.tintColor != tint { g.tintColor = tint }
            if abs(g.alphaValue - glassAlpha) > 0.002 { g.alphaValue = glassAlpha }
            // Belt and braces: in case NSGlassEffectView doesn't honour alphaValue (it's a new
            // control in macOS 26 and isn't guaranteed to respond the way an ordinary NSView
            // does), at least make sure it really is gone at the end
            let gone = glassAlpha < 0.01
            if g.isHidden != (gone || noGlass) { g.isHidden = gone || noGlass }
        } else if let ve = fallbackEffectView {
            ve.layer?.cornerRadius = radius
            if abs(ve.alphaValue - glassAlpha) > 0.002 { ve.alphaValue = glassAlpha }
            let gone = glassAlpha < 0.01
            if ve.isHidden != (gone || noGlass) { ve.isHidden = gone || noGlass }
        }
    }

    // MARK: Accessibility and power use

    private var animating = false

    /// Read the system accessibility preferences, pass them on to the view and stop the animation where needed
    func applyAccessibilitySettings() {
        let ws = NSWorkspace.shared
        petView.reduceMotion = ws.accessibilityDisplayShouldReduceMotion
        petView.increaseContrast = ws.accessibilityDisplayShouldIncreaseContrast
        let reduceTransparency = ws.accessibilityDisplayShouldReduceTransparency
        petView.reduceTransparency = reduceTransparency
        if #available(macOS 26.0, *) {
            // with "Reduce transparency" the glass must give way to an opaque background
            glassView?.isHidden = reduceTransparency
        }
        fallbackEffectView?.isHidden = reduceTransparency
        updateAnimationState()
        adjustWindowHeight()
        petView.needsDisplay = true
    }

    /// Animate the mascot whenever it's visible; full frame rate while interacting or busy, a lower frame rate for plain breathing and blinking to save power
    func updateAnimationState() {
        let visible = NSApp.occlusionState.contains(.visible) && !screensAsleep
        guard visible else { setAnimating(false, fps: 0); return }
        setAnimating(true, fps: petView.needsFullFrameRate ? 60 : 24)
    }

    private var animFPS: Double = 0
    private var screensAsleep = false

    func setAnimating(_ on: Bool, fps: Double) {
        guard on != animating || fps != animFPS else { return }
        animating = on
        animFPS = on ? fps : 0
        animTimer?.invalidate()
        animTimer = nil
        guard on, fps > 0 else { return }
        let dt = 1.0 / fps
        let anim = Timer(timeInterval: dt, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.petView.advance(CGFloat(dt))
            // Switch frame rate automatically when the state changes (a round of thinking starting or finishing, say)
            let want: Double = self.petView.needsFullFrameRate ? 60 : 24
            if want != self.animFPS { self.updateAnimationState() }
        }
        anim.tolerance = dt / 4
        RunLoop.main.add(anim, forMode: .common)
        animTimer = anim
    }

    /// Three cadences, chosen by who can actually see the result:
    ///   on screen                        0.8 s — the card is being looked at
    ///   off screen, display awake        5.0 s — cuts disk I/O; a glance is one hover away
    ///   display asleep, watch listening   15 s — nothing to draw here, but the wrist copy is still
    ///                                           being read. There is no point going faster than the
    ///                                           rate that copy is written at (WristPublisher.minInterval):
    ///                                           anything found sooner could not be passed on anyway.
    ///   display asleep, nothing listening  off — what this did before there was a watch
    private func startActivityTimer() {
        activityTimer?.invalidate()
        activityTimer = nil
        let interval: TimeInterval, tol: TimeInterval
        if screensAsleep {
            guard wrist.enabled else { return }
            (interval, tol) = (WristPublisher.minInterval, 5)
        } else if NSApp.occlusionState.contains(.visible) {
            (interval, tol) = (0.8, 0.2)
        } else {
            (interval, tol) = (5.0, 1.5)
        }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.pollActivity()
        }
        t.tolerance = tol
        RunLoop.main.add(t, forMode: .common)
        activityTimer = t
    }

    func applicationDidChangeOcclusionState(_ notification: Notification) {
        updateAnimationState()
        startActivityTimer()
    }

    private func pollActivity() {
        noteSeenWhileHovering()
        guard !activityPolling else { return }
        activityPolling = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            self.watcher.poll()
            let s = self.watcher.sessions
            DispatchQueue.main.async {
                self.activityPolling = false
                self.model.sessions = s
                self.adjustWindowHeight()   // a change in the number of session blocks changes the height
                self.petView.needsDisplay = true
                self.wrist.publish(self.model)
            }
        }
    }

    @objc func windowMoved() {
        announcePosition()
        guard !adjustingHeight else { return }   // programmatic resizing doesn't count as a drag
        anchorTopY = window.frame.maxY
        anchorLeftX = window.frame.minX
        let f = window.frame
        // Store the top-left corner: the height varies with the content, so storing the bottom edge would make it creep upwards on every restart
        UserDefaults.standard.set([f.origin.x, f.maxY], forKey: Self.posKey)
    }

    // MARK: The other sun

    /// Where this sun is on screen, for the neighbour to line itself up against.
    ///
    /// The conversion goes through the window rather than adding offsets by hand: PetView is
    /// flipped, so its y grows downwards while the screen's grows upwards, and `convert(_:to: nil)`
    /// is the one step that gets that right without the sign having to be remembered here.
    private func announcePosition() {
        guard let petView, window != nil else { return }
        let inWindow = petView.convert(petView.sunCentreInView, to: nil)
        neighbour.announce(sunCentre: window.convertPoint(toScreen: inWindow),
                           frame: window.frame)
    }

    /// Called when a drag finishes. If it landed near the other sun, slide into place beside it.
    private func snapToNeighbour() {
        guard let petView else { return }
        let inWindow = petView.convert(petView.sunCentreInView, to: nil)
        let sun = window.convertPoint(toScreen: inWindow)
        guard let target = neighbour.snapTarget(for: window.frame, sunCentre: sun) else { return }

        var origin = target
        // Never snap itself off the edge of the screen. The neighbour may be hard against a corner,
        // and lining up with it would otherwise push this one out of reach.
        if let vf = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX), vf.maxX - window.frame.width)
            origin.y = min(max(origin.y, vf.minY), vf.maxY - window.frame.height)
        }
        guard abs(origin.x - window.frame.minX) > 0.5 || abs(origin.y - window.frame.minY) > 0.5 else { return }

        // Animated, not teleported: the point of a magnet is that you feel it pull. 0.16s is long
        // enough to read as movement and short enough not to feel like the window is arguing.
        adjustingHeight = true          // this is not the user moving it; don't overwrite the anchor
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrameOrigin(origin)
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.adjustingHeight = false
            // The snapped position is where the window now lives, so it has to become the anchor the
            // card grows from and the position remembered for next launch — otherwise the first
            // hover after a snap would throw it back to where the drag happened to end.
            self.anchorTopY = self.window.frame.maxY
            self.anchorLeftX = self.window.frame.minX
            UserDefaults.standard.set([self.window.frame.origin.x, self.window.frame.maxY],
                                      forKey: Self.posKey)
            self.announcePosition()
        })
    }

    func restorePosition() {
        var topLeft: NSPoint?
        if let arr = UserDefaults.standard.array(forKey: Self.posKey) as? [Double],
           arr.count == 2 {
            topLeft = NSPoint(x: arr[0], y: arr[1])
        } else if let arr = UserDefaults.standard.array(forKey: "PetWindowOrigin") as? [Double],
                  arr.count == 2 {
            topLeft = NSPoint(x: arr[0], y: arr[1] + 182)   // the old version stored the bottom-left corner; migrate it once
            UserDefaults.standard.removeObject(forKey: "PetWindowOrigin")
        }
        var origin: NSPoint?
        if let tl = topLeft {
            let candidate = NSRect(x: tl.x, y: tl.y - Self.winH,
                                   width: Self.winW, height: Self.winH)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(candidate) }) {
                origin = candidate.origin
                anchorTopY = tl.y
                anchorLeftX = tl.x
            }
        }
        if origin == nil, let screen = NSScreen.main {
            let vf = screen.visibleFrame
            origin = NSPoint(x: vf.maxX - Self.winW - 24, y: vf.minY + 60)
        }
        window.setFrameOrigin(origin ?? NSPoint(x: 100, y: 100))
        if anchorTopY == nil { anchorTopY = window.frame.maxY }
        if anchorLeftX == nil { anchorLeftX = window.frame.minX }
    }

    // MARK: Right-click menu

    /// Menu bar icon: with no Dock icon, this is the only reliable way in —
    /// whether the window got dragged onto a display that has since been unplugged, or the user forgot what that sun was, this brings it back.
    static var showStatusIcon: Bool {
        // On by default: it's the only fallback when the window can't be found, and nobody should be left with no way in the moment they install it
        get { UserDefaults.standard.object(forKey: "PetShowStatusIcon") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "PetShowStatusIcon") }
    }

    @objc func toggleStatusIcon() {
        Self.showStatusIcon.toggle()
        // Act on the next turn of the run loop: this item may well have been clicked from the
        // status bar's own menu, and pulling the host statusItem apart before the menu has finished closing is not safe
        DispatchQueue.main.async { [weak self] in self?.applyStatusIcon() }
    }

    /// Set up or tear down the menu bar icon. Stop the timer along with it when tearing down —
    /// leave it running and every 1/12 second it's still working out the rotation angle and still redrawing the icon, only with nobody able to see it
    private func applyStatusIcon() {
        if Self.showStatusIcon {
            if statusItem == nil { setUpStatusItem() }
        } else if let item = statusItem {
            statusTimer?.invalidate()
            statusTimer = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusSpin = 0
        }
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = statusSunImage(spin: 0, asleep: true)
        item.button?.image?.accessibilityDescription = "Sundial"
        item.button?.toolTip = "Sundial"
        item.menu = buildMenu(forStatusItem: true)
        // The sun in the status bar spins along while a session is running; when idle it stays
        // put rather than burning power for nothing.
        // 12fps is plenty for an icon this small in the menu bar; any higher and you can't tell the difference
        let t = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            guard let self, let btn = self.statusItem?.button else { return }
            let busy = self.model.anyBusy && !self.model.asleep
            guard busy || self.statusSpin != 0 else { return }
            if busy {
                self.statusSpin += 0.9 / 12
                while self.statusSpin > .pi * 2 { self.statusSpin -= .pi * 2 }
            } else {
                self.statusSpin = 0          // straighten it up when it stops, so it isn't left frozen at an angle
            }
            btn.image = statusSunImage(spin: self.statusSpin, asleep: !busy)
            btn.image?.accessibilityDescription = "Sundial"
        }
        RunLoop.main.add(t, forMode: .common)
        t.tolerance = 0.02
        statusTimer = t
        item.menu?.delegate = self
        statusItem = item
    }

    /// Move the pet back into the visible area of the main screen
    @objc func recenterWindow() {
        guard let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let f = window.frame
        anchorLeftX = vf.maxX - f.width - 24
        window.setFrameOrigin(NSPoint(x: anchorLeftX!, y: vf.minY + 60))
        anchorTopY = window.frame.maxY   // use the real top edge after the move, so the next resize doesn't jump
        window.orderFrontRegardless()
        windowMoved()
    }

    /// The right-click menu and the menu bar menu share one set of items
    func buildMenu(forStatusItem: Bool) -> NSMenu {
        let menu = NSMenu()
        // Version number right at the top of the menu: when someone reports a problem, the first thing you can ask is "what does the menu say".
        // Taken from Info.plist, which build.sh in turn fills in from VERSION at the repo root — a single source of truth
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "?"
        let title = NSMenuItem(title: "Sundial \(ver)", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        let loggedIn = fetcher?.hasToken ?? false
        menu.addItem(withTitle: loggedIn ? L("Sign in to Claude account again…", "重新登录 Claude 账号…") : L("Sign in to Claude account…", "登录 Claude 账号…"),
                     action: #selector(startLogin), keyEquivalent: "")
        if loggedIn {
            menu.addItem(withTitle: L("Sign out", "退出登录"), action: #selector(signOut), keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Refresh now", "立即刷新"), action: #selector(refreshNow), keyEquivalent: "")
        // The equivalent of hovering by another route: see the breakdown without holding the mouse over the window
        let det = NSMenuItem(title: L("Keep usage breakdown open", "固定展开用量明细"), action: #selector(toggleDetails),
                             keyEquivalent: "")
        det.state = model.detailsPinned ? .on : .off
        menu.addItem(det)
        menu.addItem(withTitle: L("Open the web usage page", "打开网页版用量"), action: #selector(openWeb), keyEquivalent: "")
        if forStatusItem {
            menu.addItem(withTitle: L("Bring the pet back to the centre", "把桌宠移回屏幕中央"), action: #selector(recenterWindow),
                         keyEquivalent: "")
        }
        menu.addItem(.separator())
        let cg = NSMenuItem(title: L("Clearer glass", "更通透的玻璃"), action: #selector(toggleClearGlass),
                            keyEquivalent: "")
        cg.state = Self.clearGlass ? .on : .off
        menu.addItem(cg)
        let top = NSMenuItem(title: L("Keep above other windows", "始终置于其他窗口之上"), action: #selector(toggleAbovePopups),
                             keyEquivalent: "")
        top.state = Self.abovePopups ? .on : .off
        menu.addItem(top)
        let sb = NSMenuItem(title: L("Show the menu bar icon", "显示菜单栏图标"), action: #selector(toggleStatusIcon),
                            keyEquivalent: "")
        sb.state = Self.showStatusIcon ? .on : .off
        menu.addItem(sb)
        // Also in the menu, not only as the button on the card: once minimised there is no card to
        // put a button on, and a user who has not discovered that clicking the sun restores it would
        // otherwise be stuck
        let mini = NSMenuItem(title: Self.minimised ? L("Restore the card", "恢复卡片") : L("Minimise to just the sun", "最小化为一颗太阳"),
                              action: #selector(toggleMinimised), keyEquivalent: "")
        menu.addItem(mini)
        let langItem = NSMenuItem(title: L("Language", "语言"), action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        for (title, sel, tag) in [
            (L("Follow the system", "跟随系统"), #selector(setLanguageAuto), ""),
            ("English", #selector(setLanguageEnglish), "en"),
            ("简体中文", #selector(setLanguageChinese), "zh"),
        ] {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.state = Self.languageChoice == tag ? .on : .off
            it.target = self
            langMenu.addItem(it)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)
        let auto = NSMenuItem(title: L("Launch at login", "登录时自动启动"), action: #selector(toggleAutostart),
                              keyEquivalent: "")
        auto.state = autostartEnabled ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit Sundial", "退出 Sundial"), action: #selector(quit), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        // We can't swap out statusItem.menu here (it's the very one being opened) — rebuild the items in place
        menu.removeAllItems()
        for item in buildMenu(forStatusItem: true).items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }

    @objc func toggleDetails() {
        model.detailsPinned.toggle()
        adjustWindowHeight()
        petView.needsDisplay = true
    }

    func showMenu(_ event: NSEvent) {
        NSMenu.popUpContextMenu(buildMenu(forStatusItem: false), with: event, for: petView)
    }

    /// Always-on-top level: .floating by default; raised to .statusBar (25) once enabled.
    /// Not .popUpMenu (101) — that would cover the menu bar, and would also cover this app's own modal login box (the modal level is only 8).
    /// Glass clarity: false = regular (frosted, legible over any background); true = clear (more
    /// transparent; Apple recommends it only over rich media backgrounds, and legibility drops when there's a lot of text)
    /// Folded down to just the sun and kept there. Persisted, like the other switches: if you
    /// deliberately got the card out of the way, having it come back on the next launch would be
    /// the app overriding a decision you already made.
    /// "" = follow the system, otherwise "en" / "zh". Stored as a string rather than a Bool because
    /// "follow the system" is a genuine third state, not the absence of a choice: a user who has
    /// never touched this should track their system, and one who has should not be overridden by it.
    static var languageChoice: String {
        get { UserDefaults.standard.string(forKey: "PetLanguage") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "PetLanguage") }
    }

    static func applyLanguage() {
        appLang = Lang(rawValue: Self.languageChoice) ?? .systemDefault
    }

    @objc func setLanguageAuto()    { Self.languageChoice = "";   languageChanged() }
    @objc func setLanguageEnglish() { Self.languageChoice = "en"; languageChanged() }
    @objc func setLanguageChinese() { Self.languageChoice = "zh"; languageChanged() }

    private func languageChanged() {
        Self.applyLanguage()
        // The accessibility element tree is built from the same strings, so it has to be discarded
        // rather than updated in place — see the note in PetView about only rebuilding when the set
        // of elements changes
        petView.needsDisplay = true
        adjustWindowHeight()
        statusItem?.menu = buildMenu(forStatusItem: true)
        statusItem?.menu?.delegate = self
    }

    static var minimised: Bool {
        get { UserDefaults.standard.bool(forKey: "PetMinimised") }
        set { UserDefaults.standard.set(newValue, forKey: "PetMinimised") }
    }

    @objc func toggleMinimised() {
        Self.minimised.toggle()
        model.minimised = Self.minimised
        petView.needsDisplay = true
        adjustWindowHeight()
    }

    static var clearGlass: Bool {
        get { UserDefaults.standard.bool(forKey: "PetClearGlass") }
        set { UserDefaults.standard.set(newValue, forKey: "PetClearGlass") }
    }

    @objc func toggleClearGlass() {
        Self.clearGlass.toggle()
        if #available(macOS 26.0, *) {
            glassView?.style = Self.clearGlass ? .clear : .regular
        }
        petView.needsDisplay = true
    }

    static var abovePopups: Bool {
        get { UserDefaults.standard.bool(forKey: "PetAbovePopups") }
        set { UserDefaults.standard.set(newValue, forKey: "PetAbovePopups") }
    }

    @objc func toggleAbovePopups() {
        Self.abovePopups.toggle()
        window.level = Self.abovePopups ? .statusBar : .floating
        window.orderFrontRegardless()
    }

    @objc func refreshNow() { fetcher.forceRefresh() }

    @objc func openWeb() {
        NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!)
    }

    @objc func quit() { NSApp.terminate(nil) }

    // MARK: Login

    @objc func signOut() {
        fetcher.signOutByUser()
        model.needsLogin = true
        model.rows = []
        model.tier = ""
        model.errorMsg = L("Signed out\nDouble-click me to sign in again", "已退出登录\n双击我重新登录")
        model.asleep = true
        model.loading = false
        adjustWindowHeight()
        petView.needsDisplay = true
    }

    /// Reuse the same verifier for the whole run: if a new one were generated on every click of
    /// Log in, a code the user copied from the previous authorisation page (and browsers very
    /// readily keep old tabs around) would never match, which shows up as "login keeps failing".
    /// Only discard it and start afresh once login has succeeded.
    private var loginVerifier: String?

    @objc func startLogin() {
        guard !loginInProgress else { return }   // only read and written on the main thread
        loginInProgress = true
        let verifier = loginVerifier ?? OAuth.newVerifier()
        loginVerifier = verifier
        guard let url = OAuth.authorizeURL(verifier: verifier) else {
            loginInProgress = false
            return
        }
        NSWorkspace.shared.open(url)
        // Wait for the browser to come up before showing the input box, to avoid stealing focus
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.promptForCode(verifier: verifier)
        }
    }

    private func promptForCode(verifier: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("Connect your Claude account", "连接 Claude 账号")
        alert.informativeText = """
        Your browser has opened Claude's authorisation page. Sign in there and approve.
        Then paste the code it gives you below (the whole address-bar URL works too).

        Note: if an older authorisation page is still open, use the one that has just
        opened — a code from the old page will not work.
        """
        alert.addButton(withTitle: L("Finish signing in", "完成登录"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        field.placeholderString = L("Paste the authorisation code here", "在此粘贴授权码")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        var response: NSApplication.ModalResponse = .cancel
        withLoweredWindow { response = alert.runModal() }   // don't sit on top of our own login box
        guard response == .alertFirstButtonReturn else {
            loginInProgress = false
            return
        }

        let pasted = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else {
            loginInProgress = false
            return
        }

        model.loading = true
        model.errorMsg = nil
        adjustWindowHeight()
        petView.needsDisplay = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let token = try exchangeCode(pasted, verifier: verifier)
                let saved = TokenStore.save(token)
                DispatchQueue.main.async {
                    self.loginInProgress = false
                    self.loginVerifier = nil     // only swap in a new one once it has succeeded
                    self.fetcher.adoptToken(token)
                    self.model.needsLogin = false
                    self.model.errorMsg = nil
                    self.model.asleep = false
                    self.fetcher.forceRefresh()
                    if !saved { self.warn("Signed in, but the token could not be saved to the Keychain. You may have to sign in again next time.") }
                }
            } catch {
                let text = oauthErrorText(error)
                DispatchQueue.main.async {
                    self.loginInProgress = false
                    self.model.loading = false
                    if !self.fetcher.hasToken {   // don't flip a login that already succeeded back to logged-out
                        self.model.needsLogin = true
                        self.model.rows = []      // without clearing this, the login card and its button won't render
                        self.model.tier = ""
                        self.model.errorMsg = L("Sign-in failed\nDouble-click me to retry", "登录失败\n双击我重试")
                        self.model.asleep = true
                        self.adjustWindowHeight()
                    }
                    self.petView.needsDisplay = true
                    self.warn(text, title: L("Sign-in failed", "登录失败"))
                }
            }
        }
    }

    private func warn(_ text: String, title: String = L("Notice", "提示")) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: L("OK", "好"))
        NSApp.activate(ignoringOtherApps: true)
        withLoweredWindow { _ = a.runModal() }
    }

    /// Drop the pet back to the normal window level while a modal is up, otherwise, being always on top, it sits over the dialog
    func withLoweredWindow(_ body: () -> Void) {
        let saved = window.level
        window.level = .normal
        defer { window.level = saved }
        body()
    }

    // MARK: Launch at login

    // Launch at login: use SMAppService (the official API, macOS 13+),
    // a hand-written LaunchAgent plist points at the old path, breaks once the app is moved, and isn't managed by the system's Login Items either
    var autostartEnabled: Bool { SMAppService.mainApp.status == .enabled }

    @objc func toggleAutostart() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    warn("Allow Sundial to open at login under System Settings › General › Login Items.", title: L("One thing to confirm", "需要你确认"))
                }
            }
        } catch {
            warn("Could not change the launch-at-login setting: \(error.localizedDescription)", title: L("Setting failed", "设置失败"))
        }
    }

}
