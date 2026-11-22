import AppKit
import RemoteProtocol

/// Turns button masks into tap / hold / double / repeat / push-to-talk actions.
final class ButtonMapper {
    var config: Config
    var enabled = true
    var run: (Action) -> Void = { _ in }
    var dictationDown: (ButtonName, Bool) -> Void = { _, _ in }
    var dictationUp: (ButtonName) -> Void = { _ in }
    /// Tap / toggle modes: (button, submit, autoStop).
    var dictationTap: (ButtonName, Bool, Bool) -> Void = { _, _, _ in }
    /// nil = no recent touch data; "" = centre; otherwise "Up" / "Down" / "Left" / "Right".
    var clickRegion: () -> String? = { "" }
    /// Whether touch data should be flowing (capture daemon connected).
    var touchAvailable: () -> Bool = { false }
    /// In mouse mode the touchpad click becomes a left mouse button.
    var mouseMode: () -> Bool = { false }
    var mouseButton: (Bool) -> Void = { _ in }

    private struct Press { var binding: ButtonBinding; var holdFired = false; var timer: Timer?; var ptt = false; var mouse = false; var consumed = false }
    private var mask: SiriRemote.Buttons = []
    private var presses: [ButtonName: Press] = [:]
    private var pendingTaps: [ButtonName: DispatchWorkItem] = [:]

    init(config: Config) { self.config = config }

    private var frontApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    func update(_ new: SiriRemote.Buttons) {
        let old = mask
        mask = new
        for b in ButtonName.allCases {
            let was = old.rawValue & b.bit != 0, now = new.rawValue & b.bit != 0
            if now && !was { down(b) } else if was && !now { up(b) }
        }
    }

    private func down(_ b: ButtonName) {
        guard enabled else { return }
        if b == .click, mouseMode() {
            presses[b] = Press(binding: ButtonBinding(), mouse: true)
            mouseButton(true)
            return
        }
        let app = frontApp
        var binding = config.binding(for: b, app: app) ?? ButtonBinding()
        if b == .click, touchAvailable() {
            guard let region = clickRegion() else {
                // No touch frames yet, e.g. the press that wakes a sleeping remote. Don't guess.
                Log.info("click ignored: no touch data yet (remote waking?)")
                return
            }
            if !region.isEmpty, let edge = config.gesture("click" + region, app: app) { binding = ButtonBinding(tap: edge) }
            Log.info("click \(region.isEmpty ? "centre" : region) in \(app ?? "?") -> \(binding.tap.map { "\($0)" } ?? "nothing")")
        }
        var p = Press(binding: binding)
        if let d = binding.dictation, case let .dictate(submit) = d {
            switch config.dictationMode.lowercased() {
            case "tap", "toggle":
                p.consumed = true
                presses[b] = p
                dictationTap(b, submit, config.dictationMode.lowercased() == "tap")
            default:
                p.ptt = true
                presses[b] = p
                dictationDown(b, submit)
            }
            return
        }
        if binding.repeat, let tap = binding.tap {
            run(tap)
            p.timer = Timer.scheduledTimer(withTimeInterval: config.holdSeconds, repeats: false) { [weak self] _ in
                guard let self, self.presses[b] != nil else { return }
                self.presses[b]?.timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in self?.run(tap) }
            }
        } else if let hold = binding.hold {
            p.timer = Timer.scheduledTimer(withTimeInterval: config.holdSeconds, repeats: false) { [weak self] _ in
                guard let self, self.presses[b] != nil else { return }
                self.presses[b]?.holdFired = true
                if case let .dictate(submit) = hold {
                    self.presses[b]?.ptt = true
                    self.dictationDown(b, submit)
                } else {
                    self.run(hold)
                }
            }
        }
        presses[b] = p
    }

    private func up(_ b: ButtonName) {
        guard let p = presses.removeValue(forKey: b) else { return }
        p.timer?.invalidate()
        if p.mouse { mouseButton(false); return }
        if p.consumed { return }
        if p.ptt { dictationUp(b); return }
        if p.binding.repeat || p.holdFired { return }
        guard let tap = p.binding.tap else { return }
        if let double = p.binding.double {
            if let pending = pendingTaps.removeValue(forKey: b) { pending.cancel(); run(double); return }
            let work = DispatchWorkItem { [weak self] in self?.pendingTaps[b] = nil; self?.run(tap) }
            pendingTaps[b] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + config.doubleTapSeconds, execute: work)
        } else {
            run(tap)
        }
    }

    /// Release everything (e.g. when the remote disconnects mid-press).
    func reset() {
        for (b, p) in presses {
            p.timer?.invalidate()
            if p.ptt { dictationUp(b) }
            if p.mouse { mouseButton(false) }
        }
        presses.removeAll()
        mask = []
    }
}

/// One Euro filter (Casiez et al. 2012): heavy smoothing when the finger is nearly still,
/// little lag when it moves fast. Used to remove the touchpad's sensor jitter.
struct OneEuroFilter {
    var minCutoff: Double
    var beta: Double
    var derivativeCutoff = 1.0
    private var value: Double?
    private var derivative = 0.0
    private var lastTime: Double?

    init(minCutoff: Double, beta: Double) { self.minCutoff = minCutoff; self.beta = beta }

    mutating func reset() { value = nil; derivative = 0; lastTime = nil }

    mutating func callAsFunction(_ x: Double, at t: Double) -> Double {
        guard let previous = value, let lt = lastTime else { value = x; lastTime = t; return x }
        let dt = max(t - lt, 0.001)
        lastTime = t
        let dAlpha = Self.alpha(dt, derivativeCutoff)
        derivative = dAlpha * ((x - previous) / dt) + (1 - dAlpha) * derivative
        let a = Self.alpha(dt, minCutoff + beta * abs(derivative))
        let filtered = a * x + (1 - a) * previous
        value = filtered
        return filtered
    }

    private static func alpha(_ dt: Double, _ cutoff: Double) -> Double {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

/// The remote's touchpad (available while the capture daemon runs):
/// scrolling (with momentum) or swipe gestures, edge clicks, and a mouse mode that drives the pointer.
///
/// Measured behaviour this is tuned for: frames every ~15 ms; x resolves to 1/15 unit, y to whole units
/// (pad is ~0-107 x 0-101, y up); a resting finger wobbles +-1-2 units at pressure 2-3; a lift sends
/// frames with pressure 0; pressing to click ramps pressure to ~25+ over ~0.4 s and drags the reported
/// position 3-4 units before the click registers.
final class TouchController {
    enum Mode { case normal, mouse }

    var settings = TouchSettings()
    var mode: Mode = .normal {
        didSet {
            guard mode != oldValue else { return }
            stopMomentum()
            if buttonDown { setButton(false) }
            onModeChange?(mode)
        }
    }
    var onModeChange: ((Mode) -> Void)?
    var onSwipe: ((String) -> Void)?
    var logPositions = ProcessInfo.processInfo.environment["VOICEREMOTE_TOUCH_DEBUG"] != nil

    private struct Sample { let x: Double; let y: Double; let pressure: Int; let t: Double }
    private var touching = false
    private var start: Sample?
    private var history: [Sample] = []            // raw samples of the current touch
    private var lastSeen: (x: Double, y: Double, t: Double)?
    private var clicked = false
    private var scrolling = false
    private var fx = OneEuroFilter(minCutoff: 1.0, beta: 0.02)
    private var fy = OneEuroFilter(minCutoff: 1.0, beta: 0.02)
    private var lastFiltered: (x: Double, y: Double)?
    private var lift: DispatchWorkItem?
    private var scrollRemainder = (v: 0.0, h: 0.0)

    // momentum
    private var momentum: Timer?
    private var momentumVelocity = (v: 0.0, h: 0.0)     // px/s
    private var momentumLast = 0.0

    // mouse mode
    private var pointer: CGPoint?                        // sub-pixel virtual pointer
    private var pointerTrail: [(t: Double, p: CGPoint, pressure: Int)] = []
    private var buttonDown = false
    private var buttonDownAt: Sample?
    private var dragging = false
    private var frozenUntil = 0.0
    private var lastClick = (t: 0.0, point: CGPoint.zero, count: 0)

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func handle(_ fingers: [SiriRemote.Finger], _ buttons: SiriRemote.Buttons) {
        guard let f = fingers.first, f.pressure > 0 else { endTouch(); return }   // pressure 0 = lifted
        let t = now
        let sample = Sample(x: f.x, y: f.y, pressure: f.pressure, t: t)
        lastSeen = (f.x, f.y, t)
        if buttons.contains(.click) { clicked = true }
        if logPositions { Log.info(String(format: "touch x=%.1f y=%.0f p=%d n=%d%@", f.x, f.y, f.pressure, fingers.count, clicked ? " click" : "")) }
        scheduleLiftFallback()

        if !touching { beginTouch(sample, clicked: buttons.contains(.click)); return }
        history.append(sample)
        if history.count > 12 { history.removeFirst(history.count - 12) }

        let sx = fx(f.x, at: t), sy = fy(f.y, at: t)
        let previous = lastFiltered ?? (sx, sy)
        lastFiltered = (sx, sy)
        let dx = sx - previous.x, dy = sy - previous.y
        guard abs(dx) < 30, abs(dy) < 30 else { return }

        switch mode {
        case .mouse:
            if fingers.count >= 2 { scroll(dx: dx, dy: dy) } else { mouseMove(dx: dx, dy: dy, sample: sample) }
        case .normal:
            guard settings.swipe == "scroll", !clicked, let first = start else { return }
            if !scrolling {
                // Don't scroll while a finger rests or presses to click; start on a real drag.
                let displacement = hypot(f.x - first.x, f.y - first.y)
                let rawSpeed = history.count >= 2 ? hypot(f.x - history[history.count - 2].x, f.y - history[history.count - 2].y) : 0
                guard (displacement > 3 && rawSpeed >= 1) || displacement > 8 else { return }
                scrolling = true
            }
            scroll(dx: dx, dy: dy)
        }
    }

    private func beginTouch(_ s: Sample, clicked c: Bool) {
        stopMomentum()
        touching = true
        start = s
        history = [s]
        clicked = c
        scrolling = false
        fx.reset(); fy.reset()
        lastFiltered = (fx(s.x, at: s.t), fy(s.y, at: s.t))
        scrollRemainder = (0, 0)
    }

    /// Lift normally arrives as a pressure-0 frame; this only covers lost frames.
    private func scheduleLiftFallback() {
        lift?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endTouch() }
        lift = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func endTouch() {
        lift?.cancel()
        guard touching else { return }
        touching = false
        defer { history = []; start = nil; scrolling = false; lastFiltered = nil }
        if mode == .normal, settings.swipe == "scroll" {
            if scrolling, !clicked, settings.momentum { startMomentum() }
            return
        }
        guard mode == .normal, !clicked, let s = start, let l = history.last else { return }
        let dx = l.x - s.x, dy = l.y - s.y
        guard l.t - s.t < 1.2 else { return }
        if abs(dx) >= abs(dy), abs(dx) > 25 { onSwipe?(dx > 0 ? "swipeRight" : "swipeLeft") }
        else if abs(dy) > 20 { onSwipe?(dy > 0 ? "swipeUp" : "swipeDown") }
    }

    // MARK: scrolling

    private var scrollGain: Double { 9.0 * settings.scrollSpeed }

    /// Scroll by a touchpad delta (pad units). Keeps sub-pixel remainders so slow motion isn't lost.
    private func scroll(dx: Double, dy: Double) {
        let sign = settings.naturalScrolling ? 1.0 : -1.0
        // Pad y points up. Natural: finger up -> content up -> negative wheel value.
        postScroll(vertical: -dy * scrollGain * sign, horizontal: dx * scrollGain * sign)
    }

    private func postScroll(vertical: Double, horizontal: Double) {
        scrollRemainder.v += vertical
        scrollRemainder.h += horizontal
        let v = scrollRemainder.v.rounded(.towardZero), h = scrollRemainder.h.rounded(.towardZero)
        scrollRemainder.v -= v
        scrollRemainder.h -= h
        Pointer.scroll(vertical: v, horizontal: h)
    }

    private func startMomentum() {
        // Velocity from the last ~60 ms of raw samples (flicks are fastest right before lift-off).
        guard let last = history.last,
              let first = history.last(where: { last.t - $0.t >= 0.045 }) ?? history.first,
              last.t - first.t > 0.005 else { return }
        let dt = last.t - first.t
        let sign = settings.naturalScrolling ? 1.0 : -1.0
        var v = -(last.y - first.y) / dt * scrollGain * sign
        var h = (last.x - first.x) / dt * scrollGain * sign
        let speed = hypot(v, h)
        guard speed > 150 else { return }
        if speed > 8000 { v *= 8000 / speed; h *= 8000 / speed }
        // Keep momentum on the dominant axis so a vertical flick doesn't drift sideways.
        if abs(v) > 2 * abs(h) { h = 0 } else if abs(h) > 2 * abs(v) { v = 0 }
        momentumVelocity = (v, h)
        momentumLast = now
        momentum?.invalidate()
        momentum = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = self.now
            let dt = t - self.momentumLast
            self.momentumLast = t
            let decay = exp(-dt / 0.35)                        // time constant 350 ms, frame-rate independent
            self.momentumVelocity = (self.momentumVelocity.v * decay, self.momentumVelocity.h * decay)
            if hypot(self.momentumVelocity.v, self.momentumVelocity.h) < 25 { self.stopMomentum(); return }
            self.postScroll(vertical: self.momentumVelocity.v * dt, horizontal: self.momentumVelocity.h * dt)
        }
        RunLoop.main.add(momentum!, forMode: .common)
    }

    private func stopMomentum() {
        momentum?.invalidate()
        momentum = nil
        scrollRemainder = (0, 0)
    }

    // MARK: mouse mode

    private func mouseMove(dx: Double, dy: Double, sample: Sample) {
        let t = sample.t
        guard t >= frozenUntil else { return }
        if buttonDown, !dragging {
            // Hold still while clicked unless the finger clearly moves (then it's a drag).
            guard let d = buttonDownAt, hypot(sample.x - d.x, sample.y - d.y) > 5 else { return }
            dragging = true
        }
        // Pressing down to click: pressure climbs while the finger barely moves. Don't follow that drift.
        if !buttonDown, history.count >= 5 {
            let rise = sample.pressure - history[history.count - 5].pressure
            let travel = hypot(sample.x - history[history.count - 5].x, sample.y - history[history.count - 5].y)
            if rise >= 4 && travel < 4 { return }
        }
        let speed = hypot(dx, dy)                                    // filtered units per frame
        let gain = 6.0 * settings.mouseSpeed * min(max(0.45 + 0.45 * speed, 0.45), 4.0)
        var p = currentPointer()
        p.x += dx * gain
        p.y -= dy * gain                                             // screen y points down
        pointer = Pointer.move(to: p, dragging: buttonDown)
        pointerTrail.append((t, pointer!, sample.pressure))
        pointerTrail.removeAll { t - $0.t > 0.8 }
    }

    /// Our sub-pixel pointer, re-synced if the real mouse moved it.
    private func currentPointer() -> CGPoint {
        let real = Pointer.location
        if let p = pointer, hypot(p.x - real.x, p.y - real.y) < 2 { return p }
        return real
    }

    /// Touchpad click while in mouse mode.
    func setButton(_ down: Bool) {
        let t = now
        if down {
            // Undo drift from the press itself: go back to where the pointer was when pressure started rising.
            if let anchor = pressStartPosition(before: t) {
                let real = Pointer.location
                if hypot(anchor.x - real.x, anchor.y - real.y) < 40 { pointer = Pointer.move(to: anchor, dragging: false) }
            }
            buttonDown = true
            dragging = false
            buttonDownAt = history.last
            let p = Pointer.location
            let repeatClick = t - lastClick.t < 0.4 && hypot(p.x - lastClick.point.x, p.y - lastClick.point.y) < 8
            lastClick = (t, p, repeatClick ? lastClick.count + 1 : 1)
            Pointer.button(down: true, clickCount: lastClick.count)
        } else {
            buttonDown = false
            dragging = false
            Pointer.button(down: false, clickCount: lastClick.count)
            frozenUntil = t + 0.15                                   // releasing also wobbles the finger
        }
    }

    /// Pointer position just before the click's pressure ramp began: the last moment in the
    /// past 0.6 s where pressure was still near its resting minimum.
    private func pressStartPosition(before t: Double) -> CGPoint? {
        let recent = pointerTrail.filter { t - $0.t < 0.6 }
        guard let last = recent.last, let baseline = recent.map(\.pressure).min(),
              last.pressure > baseline + 2,
              let j = recent.lastIndex(where: { $0.pressure <= baseline + 2 }) else { return nil }
        return recent[j].p
    }

    /// Where the finger rests when the pad is clicked: "Up", "Down", "Left", "Right", "" for the centre,
    /// or nil when there is no recent touch data.
    func clickRegion() -> String? {
        guard let l = lastSeen, now - l.t < 0.6 else { return nil }
        let dx = l.x - 50, dy = l.y - 50
        guard max(abs(dx), abs(dy)) > 22 else { return "" }
        return abs(dx) > abs(dy) ? (dx > 0 ? "Right" : "Left") : (dy > 0 ? "Up" : "Down")
    }
}
