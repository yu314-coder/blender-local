import UIKit
import MetalKit
import simd

/// A stroke with Blender's own sculpt brush, in progress in one viewport.
///
/// The points go to `bpy.ops.sculpt.brush_stroke` in chunks while the finger
/// moves (`BpyBridge.sculptChunk`), each one replaying the stroke so far as one
/// of Blender's strokes and mirroring the object back, so the 3D View shows
/// Blender's result as it happens and what is kept when the finger lifts is
/// what was shown. When a chunk goes is `SculptStreamPolicy`'s decision.
final class SculptStrokeInput {
    /// Touching Blender's brush: from touch down to lift.
    private(set) var isStroking = false
    /// The touch came down and Blender refused the stroke: the rest of the
    /// touch does nothing, rather than asking again on every move.
    private(set) var isRefused = false
    private var pending: [SculptPoint] = []
    private var policy = SculptStreamPolicy()
    private var started: CFTimeInterval = 0
    private weak var bridge: BpyBridge?
    /// An Airbrush stroke: Blender's timer makes its dabs, so a finger held
    /// still keeps saying where it is and for how long (`_airbrush`).
    private var held: Timer?
    private var latest: (point: CGPoint, pressure: Float)?
    /// What each chunk cost, for the log line when the stroke ends.
    private(set) var results: [SculptChunkResult] = []
    private(set) var wallMs: [Double] = []
    private(set) var lastEnd: SculptStrokeEnd?
    /// What ending the stroke cost: on a Multires level, where the stroke is
    /// made when it ends, Blender's stroke and the level read back.
    private(set) var endMs: Double = 0
    /// The drag that touched down in Sculpt Mode: it owns everything from
    /// touch down to lift, the stroke and whatever is left of the drag after
    /// the stroke ends. Nil between drags.
    var owner: ObjectIdentifier?
    /// A finger's drag on hair's Sculpt Mode that came down beside the hair:
    /// it turns the view until it lifts.
    var orbiter: ObjectIdentifier?

    deinit {
        // A view torn down under a stroke (its workspace closed) ends it, so
        // the session is not left holding every command for a stroke whose
        // lift will never come. What it made is kept, as one step.
        held?.invalidate()
        if isStroking, Thread.isMainThread { _ = bridge?.sculptEnd() }
        cursor?.removeFromSuperlayer()
    }

    /// Starts a stroke. False, with Blender's reason on the banner, when it
    /// refused.
    func begin(object: String, camera: ViewportCamera, viewSize: CGSize, mode: SculptStrokeMode,
               kind: BpyBridge.BrushStroke = .sculpt, airbrush: Bool = false, bridge: BpyBridge) -> Bool {
        results = []; wallMs = []; pending = []; lastEnd = nil
        held?.invalidate(); held = nil; latest = nil
        policy = SculptStreamPolicy()
        started = CACurrentMediaTime()
        self.bridge = bridge
        let camera = SculptCamera(target: camera.target, distance: camera.distance,
                                  azimuth: camera.azimuth, elevation: camera.elevation,
                                  fovY: camera.fovY, orthographic: camera.isOrthographic,
                                  near: camera.near, far: camera.far, roll: camera.roll)
        guard bridge.sculptBegin(object: object, camera: camera,
                                 viewWidth: Float(viewSize.width), viewHeight: Float(viewSize.height),
                                 mode: mode, kind: kind) != nil
        else {
            isRefused = true
            return false
        }
        isStroking = true
        isRefused = false
        if airbrush {
            held = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                guard let self, self.isStroking, let latest = self.latest else { return }
                self.add(latest.point, pressure: latest.pressure)
            }
        }
        return true
    }

    /// One more point of the stroke, in the 3D View's points.
    func add(_ point: CGPoint, pressure: Float) {
        guard isStroking else { return }
        let now = CACurrentMediaTime()
        latest = (point, pressure)
        pending.append(SculptPoint(x: Float(point.x), y: Float(point.y),
                                   pressure: pressure, time: now - started))
        if policy.shouldSend(at: now, pending: pending.count) { send(at: now) }
    }

    /// Sends what is waiting. False when Blender refused it, which ends the
    /// stroke: what it made so far is kept.
    @discardableResult
    private func send(at now: CFTimeInterval) -> Bool {
        guard let bridge, !pending.isEmpty else { return true }
        let points = pending
        pending = []
        let before = CACurrentMediaTime()
        let result = bridge.sculptChunk(points)
        let cost = CACurrentMediaTime() - before
        policy.sent(at: now, cost: cost)
        wallMs.append(cost * 1000)
        guard let result else {
            _ = finish(afterRefusal: true)
            isRefused = true
            return false
        }
        results.append(result)
        return true
    }

    /// Ends the stroke: the rest goes to Blender, and the history records it
    /// as one step. `afterRefusal`: Blender has just refused a chunk, and
    /// the rest is not sent (`BpyBridge.sculptEnd`).
    @discardableResult
    func finish(afterRefusal: Bool = false) -> SculptStrokeEnd? {
        guard isStroking else {
            isRefused = false
            return nil
        }
        if let latest, held != nil, !afterRefusal { add(latest.point, pressure: latest.pressure) }
        held?.invalidate(); held = nil
        if !afterRefusal, !pending.isEmpty { send(at: CACurrentMediaTime()) }
        guard isStroking else { return lastEnd }
        isStroking = false
        let ending = CACurrentMediaTime()
        lastEnd = bridge?.sculptEnd(afterRefusal: afterRefusal)
        endMs = (CACurrentMediaTime() - ending) * 1000
        return lastEnd
    }

    /// A refused touch has lifted: the next one may try again.
    func reset() {
        isRefused = false
    }

    /// Blender's brush circle under the finger: Blender's Size, a diameter
    /// in its region's pixels, drawn in the 3D View's points at the scale the
    /// stroke is sent at (`SculptState.regionScale`).
    private var cursor: CAShapeLayer?

    func showCursor(at point: CGPoint, diameter: CGFloat, in view: UIView) {
        let layer = cursor ?? {
            let made = CAShapeLayer()
            made.fillColor = UIColor.clear.cgColor
            made.strokeColor = UIColor.white.withAlphaComponent(0.75).cgColor
            made.lineWidth = 1
            view.layer.addSublayer(made)
            cursor = made
            return made
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = UIBezierPath(ovalIn: CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                                                 width: diameter, height: diameter)).cgPath
        CATransaction.commit()
    }

    func hideCursor() {
        cursor?.removeFromSuperlayer()
        cursor = nil
    }
}

/// Where a drag that may be sculpting has got to.
enum SculptDragPhase {
    case began(touchedDown: CGPoint)
    case changed, ended, cancelled
}

extension MetalViewportView.Coordinator {

    /// Whether drags and taps in this view stroke with Blender's brush: Sculpt
    /// Mode, Weight Paint or Vertex Paint with the real Blender behind the
    /// bridge. The interface's mode is Blender's in all three (the mirror
    /// reports it), and the paint modes' strokes stream exactly as sculpt
    /// strokes do (`_blenderkit_vwpaint`).
    var sculptsInBlender: Bool {
        (parent.scene.mode == .sculpt || paintsInBlender || sculptsGreasePencil || sculptsHair)
            && parent.bridge?.sculptsInBlender == true
    }

    /// A Grease Pencil object's Sculpt Mode with its Brush tool in hand: the
    /// drag is a stroke of Blender's `grease_pencil.sculpt_paint`
    /// (`_blenderkit_gpsculpt`). With Cursor in hand it is not.
    var sculptsGreasePencil: Bool {
        parent.scene.mode == .sculptGreasePencil && parent.tool == .gpSculpt
            && parent.bridge?.sculptsInBlender == true
    }

    /// Hair's Sculpt Mode with one of its brush tools in hand: the drag is a
    /// stroke of Blender's `sculpt_curves.brush_stroke`
    /// (`_blenderkit_curvesculpt`). The Annotate tools draw instead.
    var sculptsHair: Bool {
        parent.scene.mode == .sculptCurves && parent.tool.curvesTool != nil
            && parent.bridge?.sculptsInBlender == true
    }

    /// Weight Paint or Vertex Paint, Blender's own: on the simulator's
    /// stand-in the Swift brushes paint the display cache instead
    /// (`vertexPaintDab`).
    var paintsInBlender: Bool {
        (parent.scene.mode == .weightPaint || parent.scene.mode == .vertexPaint)
            && parent.bridge?.sculptsInBlender == true
    }

    /// A finger or Pencil drag in Blender's Sculpt Mode: the whole stroke, from
    /// touch down to lift. Returns false, having done nothing, otherwise.
    /// `finger`: hair's thin, so a finger that comes down beside it turns the
    /// view, where the Pencil strokes.
    func handleBlenderSculpt(_ g: UIPanGestureRecognizer, pressure: Float, finger: Bool = false) -> Bool {
        guard let view else { return false }
        let id = ObjectIdentifier(g)
        if sculptInput.orbiter == id {
            if g.state != .began && g.state != .changed { sculptInput.orbiter = nil }
            if g.state != .began { return false }
            sculptInput.orbiter = nil
        }
        if finger, g.state == .began, sculptInput.owner == nil, sculptsHair {
            let now = g.location(in: view), travelled = g.translation(in: view)
            if hairFingerOrbits(from: CGPoint(x: now.x - travelled.x, y: now.y - travelled.y), in: view) {
                sculptInput.orbiter = id
                return false
            }
        }
        let phase: SculptDragPhase
        switch g.state {
        case .began:
            // A pan is recognised only once the touch has travelled a little;
            // the stroke starts where it came down, as Blender's does.
            let now = g.location(in: view)
            let travelled = g.translation(in: view)
            phase = .began(touchedDown: CGPoint(x: now.x - travelled.x, y: now.y - travelled.y))
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled, .failed: phase = .cancelled
        default: return sculptInput.owner != nil || sculptsInBlender
        }
        return sculptDrag(phase, at: g.location(in: view), pressure: pressure, owner: id, in: view,
                          modifiers: g.modifierFlags)
    }

    /// Whether a finger that came down at `point` is beside the hair being
    /// sculpted and the mesh it grows on (`CurvesSculptTools.fingerOrbits`).
    func hairFingerOrbits(from point: CGPoint, in view: MTKView) -> Bool {
        guard let object = parent.scene.active, let renderer, view.bounds.width > 0, view.bounds.height > 0 else { return false }
        let size = SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))
        let down = SIMD2<Float>(Float(point.x), Float(point.y))
        let aspect = size.x / size.y
        let state = parent.scene.curvesSculpt
        return CurvesSculptTools.fingerOrbits(
            from: down, strands: object.hair,
            toClip: parent.camera.viewProjection(aspect: aspect) * object.modelMatrix, view: size,
            reach: (state?.brushDiameter(viewWidth: size.x, viewHeight: size.y) ?? 0) / 2,
            overSurface: {
                guard let name = state?.surface, !name.isEmpty,
                      let surface = parent.scene.objects.first(where: { $0.name == name }), surface.visible else { return false }
                return renderer.surfaceHit(ndc: SIMD2(down.x / size.x * 2 - 1, 1 - down.y / size.y * 2),
                                           aspect: aspect, on: surface) != nil
            })
    }

    /// One moment of a drag that may be sculpting: what `handleBlenderSculpt`
    /// sends for a finger or the Pencil, and the DEBUG hooks for theirs.
    ///
    /// The drag that touched down in Sculpt Mode owns the stroke until it
    /// lifts, whatever happens meanwhile. It used to be asked again on every
    /// move whether the scene was in Sculpt Mode, and when it no longer was —
    /// Sculpt Mode left under the finger — the stroke was never ended: two-
    /// finger pan, pinch and scroll stayed held for a stroke still "in
    /// progress", the brush circle stayed on screen, the rest of the drag
    /// orbited the view, and the stroke's undo steps were never recorded
    /// (round 1's review of sculpting). Now a stroke whose mode has gone ends
    /// at once, kept, and the rest of its drag does nothing. A second drag
    /// while one is down (a finger during a Pencil stroke) does nothing too.
    func sculptDrag(_ phase: SculptDragPhase, at point: CGPoint, pressure: Float,
                    owner: ObjectIdentifier, in view: MTKView, modifiers: UIKeyModifierFlags = []) -> Bool {
        if let current = sculptInput.owner {
            guard current == owner else { return true }
            switch phase {
            case .began, .changed:
                if sculptInput.isStroking && !sculptsInBlender {
                    endBlenderSculpt(keepingDrag: true)
                } else {
                    sculptInput.add(point, pressure: pressure)
                    showSculptCursor(at: point, in: view)
                }
            case .ended:
                if sculptsInBlender { sculptInput.add(point, pressure: pressure) }
                endBlenderSculpt()
            case .cancelled:
                // Interrupted, but what it sculpted still happened, and is kept.
                endBlenderSculpt()
            }
            return true
        }
        guard sculptsInBlender else { return false }
        if case .began(let touchedDown) = phase {
            sculptInput.owner = owner
            beginBlenderSculpt(at: touchedDown, in: view, pressure: pressure, modifiers: modifiers)
            sculptInput.add(point, pressure: pressure)
            showSculptCursor(at: point, in: view)
        }
        // The rest of a drag that began before Sculpt Mode is held, as it was.
        return true
    }

    /// A tap in Blender's Sculpt Mode: one dab, a stroke of its own — not
    /// while a drag's stroke is down, which owns Blender until it lifts.
    func tapBlenderSculpt(at point: CGPoint, in view: MTKView, modifiers: UIKeyModifierFlags = []) -> Bool {
        if sculptInput.owner != nil { return true }
        guard sculptsInBlender else { return false }
        beginBlenderSculpt(at: point, in: view, pressure: 1, modifiers: modifiers)
        endBlenderSculpt()
        return true
    }

    /// `modifiers`: the keyboard's, to which the toolbar's are added: Ctrl
    /// turns the brush round and Shift smooths, as in Blender's keymaps.
    func beginBlenderSculpt(at point: CGPoint, in view: MTKView, pressure: Float,
                            modifiers: UIKeyModifierFlags = []) {
        guard let bridge = parent.bridge, let object = parent.scene.active else { return }
        let keys = ScreenModifiers.shared.merged(modifiers)
        let held = SculptStrokeMode.held(control: keys.contains(.control), shift: keys.contains(.shift))
        if sculptsHair {
            guard sculptInput.begin(object: object.name, camera: parent.camera, viewSize: view.bounds.size,
                                    mode: held, kind: .curvesSculpt, bridge: bridge) else { return }
            parent.scene.beginViewportDrag(.brush, "Sculpt  \(parent.scene.curvesSculpt?.brush ?? "Brush")")
            sculptInput.add(point, pressure: pressure)
            return
        }
        if sculptsGreasePencil {
            guard sculptInput.begin(object: object.name, camera: parent.camera, viewSize: view.bounds.size,
                                    mode: held, kind: .gpSculpt, bridge: bridge) else { return }
            parent.scene.beginViewportDrag(.brush, "Sculpt  \(parent.scene.greasePencilSculpt?.brush ?? "Brush")")
            sculptInput.add(point, pressure: pressure)
            return
        }
        let painting = paintsInBlender
        if painting, let sample = parent.scene.paintSample {
            // Sample Color / Sample Weight: this touch reads, and paints nothing.
            parent.scene.paintSample = nil
            let c = parent.camera
            let camera = SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                      elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                      near: c.near, far: c.far, roll: c.roll)
            bridge.run(PaintModeBpy.sample(object: object.name, camera: camera,
                                           viewWidth: Float(view.bounds.width), viewHeight: Float(view.bounds.height),
                                           x: Float(point.x), y: Float(point.y), group: sample == .group))
            parent.scene.paintBlender = bridge.paintState()
            return
        }
        let kind: BpyBridge.BrushStroke = painting ? .paint(parent.scene.mode) : .sculpt
        // The header's Subtract is held Ctrl, so Ctrl with it adds.
        let mode: SculptStrokeMode = painting || held == .smooth || !parent.scene.sculpt.invert
            ? held : held == .invert ? .normal : .invert
        guard sculptInput.begin(object: object.name, camera: parent.camera,
                                viewSize: view.bounds.size, mode: mode, kind: kind,
                                 airbrush: (painting ? parent.scene.paintBlender?.strokeMethod
                                                     : parent.scene.sculptBlender?.strokeMethod) == "AIRBRUSH",
                                 bridge: bridge) else { return }
        parent.scene.beginViewportDrag(.brush, painting
            ? "\(parent.scene.mode.label)  \(parent.scene.paintBlender?.brush ?? "Brush")"
            : "Sculpt  \(parent.scene.sculptBlender?.brush ?? "Brush")")
        sculptInput.add(point, pressure: pressure)
    }

    private func showSculptCursor(at point: CGPoint, in view: UIView) {
        guard sculptInput.isStroking, let diameter = sculptCursorDiameter(in: view) else { return }
        sculptInput.showCursor(at: point, diameter: diameter, in: view)
    }

    /// Blender's Size for the brush in hand, in the 3D View's points.
    private func sculptCursorDiameter(in view: UIView) -> CGFloat? {
        let width = Float(view.bounds.width), height = Float(view.bounds.height)
        let scene = parent.scene
        if scene.mode == .sculptCurves {
            return scene.curvesSculpt?.brushDiameter(viewWidth: width, viewHeight: height).map { CGFloat($0) }
        }
        let size: Int?, scale: Float
        if scene.mode == .sculptGreasePencil {
            size = scene.greasePencilSculpt?.size
            scale = scene.greasePencilSculpt?.regionScale(viewWidth: width, viewHeight: height) ?? 1
        } else if paintsInBlender {
            size = scene.paintBlender?.size
            scale = scene.paintBlender?.regionScale(viewWidth: width, viewHeight: height) ?? 1
        } else {
            size = scene.sculptBlender?.size
            scale = scene.sculptBlender?.regionScale(viewWidth: width, viewHeight: height) ?? 1
        }
        return size.map { CGFloat(Float($0) / scale) }
    }

    /// The brush's circle under a Pencil or a pointer that hovers, nil when it
    /// has left. False when no brush is in hand.
    func hoverBlenderBrush(at point: CGPoint?, in view: UIView) -> Bool {
        guard sculptsInBlender, parent.tool.sculptGesture == nil else { return false }
        guard sculptInput.owner == nil else { return true }
        if let point, let diameter = sculptCursorDiameter(in: view) {
            sculptInput.showCursor(at: point, diameter: diameter, in: view)
        } else {
            sculptInput.hideCursor()
        }
        return true
    }

    /// Ends the stroke, kept. `keepingDrag`: the drag goes on, owning the
    /// view until it lifts, with nothing left to do.
    func endBlenderSculpt(keepingDrag: Bool = false) {
        if !keepingDrag { sculptInput.owner = nil }
        sculptInput.hideCursor()
        parent.scene.endViewportDrag(.brush)
        guard let end = sculptInput.finish() else {
            sculptInput.reset()
            return
        }
        sculptInput.reset()
        if parent.scene.mode == .sculpt, let name = parent.scene.active?.name {
            parent.scene.sculptReach = end.under.flatMap { $0 < 12 ? (name, $0) : nil }
            print("[bk-sculpt] vertices under the brush at the start: \(end.under.map(String.init) ?? "not counted")")
        }
        let wall = sculptInput.wallMs
        let chunks = sculptInput.results
        // One line per stroke, for measuring what a chunk costs on device:
        // Blender's stroke and mirror inside the chunk, and the whole call.
        let median = { (v: [Double]) -> Double in v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        print(String(format: "[bk-sculpt] %@ %@: %ld chunks, %ld dabs, %ld undo steps (%@), %ld cut(s); "
                     + "chunk ms median %.1f max %.1f (Blender stroke %.1f, mirror %.1f); "
                     + "end %.1f ms (Blender stroke %.1f, mirror %.1f)",
                     end.strategy, (paintsInBlender ? parent.scene.paintBlender?.brush
                                    : parent.scene.mode == .sculptCurves ? parent.scene.curvesSculpt?.brush
                                    : parent.scene.sculptBlender?.brush) ?? "?", end.chunks, end.dabs,
                     end.pushed, end.counted ? "counted on Blender's stack" : "counted by chunk",
                     end.cuts, median(wall), wall.max() ?? 0,
                     median(chunks.map(\.strokeMs)), median(chunks.map(\.mirrorMs)),
                     sculptInput.endMs, end.strategy == "deferred" ? end.strokeMs.last ?? 0 : 0,
                     end.strategy == "deferred" ? end.mirrorMs.last ?? 0 : 0))
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-sculpt-stroke") || arguments.contains("-vwpaint-stroke") {
            print("[bk-sculpt] chunks (dabs replayed, applied, undo ms, run ms, mirror ms): " + chunks.map {
                String(format: "%ld %@ %.1f %.1f %.1f", $0.dabs, $0.applied ? "y" : "n",
                       $0.undoMs ?? 0, $0.runMs ?? 0, $0.mirrorMs)
            }.joined(separator: " | "))
        }
        #endif
        fflush(stdout)
    }

    #if DEBUG
    /// `-sculpt-stroke`: one stroke across the active object in Blender's
    /// Sculpt Mode, fed at 60 points a second through `beginBlenderSculpt`,
    /// `SculptStrokeInput.add` and `endBlenderSculpt` — the calls a finger's
    /// drag makes — once a `-eval64` script has finished. `-sculpt-brush <name>`
    /// picks a brush first, through the header's call; `-sculpt-stroke-points
    /// <n>` (default 60) and `-sculpt-stroke-span <fraction of the view's
    /// width>` (default 0.3) shape it; `-sculpt-undo` then undoes and redoes
    /// it through the top bar's calls, printing what each left.
    /// `-paint-menu-check`: once Blender is in Vertex Paint or Weight Paint,
    /// runs each Paint-menu row as the menu sends it, then Sample Color /
    /// Sample Weight / Sample Group at the 3D View's centre, printing what
    /// each left.
    func paintMenuCheckIfRequested(tries: Int = 120) {
        guard ProcessInfo.processInfo.arguments.contains("-paint-menu-check"), tries > 0 else { return }
        guard let view, view.bounds.width > 0, let bridge = parent.bridge, !bridge.isRunningScript,
              parent.scene.mode == .vertexPaint || parent.scene.mode == .weightPaint,
              parent.scene.active != nil, parent.scene.paintBlender != nil
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.paintMenuCheckIfRequested(tries: tries - 1) }
            return
        }
        let centre = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        func banner() -> String { bridge.report.map { "\($0.operation): \($0.message)" } ?? "none" }
        if parent.scene.mode == .vertexPaint {
            let mean = """
                import numpy as _np
                _bk_c = bpy.context.object.data.color_attributes.active_color
                _bk_a = _np.empty(len(_bk_c.data) * 4, dtype=_np.float32); _bk_c.data.foreach_get('color', _bk_a)
                print(_np.round(_bk_a.reshape(-1, 4).mean(axis=0), 3).tolist(), _np.round(_bk_a.reshape(-1, 4).std(axis=0), 3).tolist())
                """
            for row in LastOperator.vertexPaintRows.compactMap({ $0 }) {
                let outcome = bridge.perform(row.op)
                print("[bk] paint-menu \(row.label): \(outcome.succeeded ? "ok" : "FAILED \(outcome.error ?? "")") "
                      + "mean,std \(bridge.capture(mean)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?") "
                      + "undo '\(bridge.debugSession.backendHistory.undoLabel ?? "?")'")
            }
            parent.scene.paintSample = .value
            beginBlenderSculpt(at: centre, in: view, pressure: 1)
            print("[bk] paint-menu Sample Color: \(parent.scene.paintBlender?.color ?? []) banner \(banner())")
        } else {
            parent.scene.paintSample = .value
            beginBlenderSculpt(at: centre, in: view, pressure: 1)
            print("[bk] paint-menu Sample Weight: \(parent.scene.paintBlender?.weight ?? -1) banner \(banner())")
            parent.scene.paintSample = .group
            beginBlenderSculpt(at: centre, in: view, pressure: 1)
            print("[bk] paint-menu Sample Group: \(parent.scene.paintBlender?.group ?? "?") banner \(banner())")
        }
        print("[bk] paint-menu: done stroking \(sculptInput.isStroking)")
        fflush(stdout)
    }

    func sculptLaunchStrokeIfRequested(tries: Int = 120) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-sculpt-stroke") else { return }
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        // `-sculpt-stroke-delay <s>`: the first look is that late, for a launch
        // whose scene is already in Sculpt Mode before its `-eval64` script runs.
        if tries == 120, let late = Double(value("-sculpt-stroke-delay") ?? ""), late > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + late) {
                self.sculptLaunchStrokeIfRequested(tries: 119)
            }
            return
        }
        guard tries > 0 else {
            print("[bk] sculpt-stroke: never reached Blender's Sculpt Mode with an object")
            fflush(stdout)
            return
        }
        // The sculpt header fills `sculptBlender` from Blender once it is on
        // screen, which is what the hook waits for: the header's own read.
        guard let view, view.bounds.width > 0, let bridge = parent.bridge,
              !bridge.isRunningScript, parent.scene.mode == .sculpt,
              let object = parent.scene.active, parent.scene.sculptBlender != nil
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.sculptLaunchStrokeIfRequested(tries: tries - 1)
            }
            return
        }
        // `-sculpt-ops a,b,...`: the header's operations first, each sent as
        // SculptHeader sends it — `dyntopo-on`, `dyntopo-off`, `remesh`,
        // `voxel-<size>`, `multires`, `mask-fill`, `mask-invert`, `mask-clear`,
        // `facesets-loose`, `facesets-from-mask`, `size-<px>`, `strength-<v>`,
        // and `labelled` (a labelled change with a memfile step of its own).
        for op in (value("-sculpt-ops") ?? "").split(separator: ",").map(String.init) {
            let command: (String, String?)?
            switch op {
            case "dyntopo-on":         command = (SculptBpy.dyntopo(true), SculptBpy.dyntopoUndo)
            case "dyntopo-off":        command = (SculptBpy.dyntopo(false), SculptBpy.dyntopoUndo)
            case "remesh":             command = (SculptBpy.voxelRemesh, SculptBpy.voxelRemeshUndo)
            case "multires":           command = (SculptBpy.multiresSubdivide, SculptBpy.multiresSubdivideUndo)
            case "mask-fill":          command = (SculptBpy.mask(.fill), SculptBpy.maskUndo)
            case "mask-invert":        command = (SculptBpy.mask(.invert), SculptBpy.maskUndo)
            case "mask-clear":         command = (SculptBpy.mask(.clear), SculptBpy.maskUndo)
            case "facesets-loose":     command = (SculptBpy.faceSetsInit(.looseParts), SculptBpy.faceSetsInitUndo)
            case "facesets-from-mask": command = (SculptBpy.faceSetFromMask, SculptBpy.faceSetFromMaskUndo)
            // A labelled change made in Sculpt Mode, as a Properties field
            // makes one: a memfile step of the history's own on top of the
            // sculpt steps (round 3's Dynamic Topology case).
            case "labelled":           command = ("bpy.context.view_layer.update()", "Labelled Change")
            default:
                if op.hasPrefix("voxel-"), let v = Float(op.dropFirst(6)) {
                    command = (SculptBpy.setVoxelSize(v), nil)
                } else if op.hasPrefix("size-"), let v = Int(op.dropFirst(5)) {
                    command = (SculptBpy.setSize(v), nil)
                } else if op.hasPrefix("strength-"), let v = Float(op.dropFirst(9)) {
                    command = (SculptBpy.setStrength(v), nil)
                } else if op.hasPrefix("gesture-") {
                    // `gesture-<TOOL>-<SHAPE>[-invert]`: a toolbar gesture tool
                    // over the middle of the view, as its drag sends it.
                    let parts = op.dropFirst(8).split(separator: "-").map(String.init)
                    let size = self.view?.bounds.size ?? CGSize(width: 770, height: 734)
                    let w = size.width, h = size.height
                    let shape = parts.count > 1 ? parts[1] : "BOX"
                    let points: [CGPoint] = shape == "POLYLINE"
                        ? [CGPoint(x: w * 0.5, y: h * 0.3), CGPoint(x: w * 0.62, y: h * 0.55), CGPoint(x: w * 0.38, y: h * 0.55)]
                        : shape == "LINE"
                        ? [CGPoint(x: w * 0.3, y: h * 0.5), CGPoint(x: w * 0.7, y: h * 0.52)]
                        : shape == "LASSO"
                        ? [CGPoint(x: w * 0.42, y: h * 0.4), CGPoint(x: w * 0.58, y: h * 0.4),
                           CGPoint(x: w * 0.58, y: h * 0.6), CGPoint(x: w * 0.42, y: h * 0.6)]
                        : [CGPoint(x: w * 0.42, y: h * 0.4), CGPoint(x: w * 0.58, y: h * 0.6)]
                    let c = parent.camera
                    let camera = SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                              elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                              near: c.near, far: c.far, roll: c.roll)
                    command = (SculptBpy.gesture(tool: parts.first ?? "MASK", shape: shape, points: points,
                                                 camera: camera, viewWidth: Float(w), viewHeight: Float(h),
                                                 invert: parts.contains("invert"), trimMode: "DIFFERENCE"), op)
                } else if op.hasPrefix("menu-") {
                    // `menu-<key>`: a row of the Sculpt, Mask or Face Sets menu.
                    command = (SculptBpy.menu(String(op.dropFirst(5))), op)
                } else if op.hasPrefix("visibility-") {
                    command = (SculptBpy.visibility(String(op.dropFirst(11))), op)
                } else if op.hasPrefix("fdrag-") || op.hasPrefix("cdrag-") {
                    // Mesh Filter or Color Filter by its drag, 300 points
                    // right in 15 moves, shown twice on the way.
                    let type = String(op.dropFirst(6))
                    let xs = (0...15).map { CGFloat(300 + 20 * $0) }
                    let mesh = op.hasPrefix("fdrag-")
                    let fill = SIMD3<Float>(0.9, 0.2, 0.1)
                    for (i, upto) in [6, 11].enumerated() {
                        let part = Array(xs.prefix(upto))
                        let shown = bridge.sculptTransformPreview(
                            mesh ? SculptBpy.meshFilterPreview(type, strength: 1, xs: part)
                                 : SculptBpy.colorFilterPreview(type, strength: 1, fill: fill, drag: part[upto - 1] - part[0]),
                            first: i == 0)
                        print("[bk] sculpt-filter preview \(type) \(upto): "
                              + (shown.map { "pushed \($0.pushed), \($0.ms) ms" } ?? "refused"))
                    }
                    command = mesh ? (SculptBpy.meshFilterDrag(type, strength: 1, xs: xs), SculptBpy.meshFilterUndo)
                                   : (SculptBpy.colorFilterDrag(type, strength: 1, fill: fill, drag: 300), SculptBpy.colorFilterUndo)
                } else if op.hasPrefix("filter-") {
                    command = (SculptBpy.meshFilter(String(op.dropFirst(7)), strength: 1), SculptBpy.meshFilterUndo)
                } else if op.hasPrefix("colorfilter-") || op.hasPrefix("fsedit-") || op == "maskbycolor" || op.hasPrefix("xform-")
                            || op.hasPrefix("kdrag-") || op.hasPrefix("gz-") {
                    // The toolbar's Color Filter, Edit Face Set, Mask by Color
                    // and Move/Rotate/Scale, as the header and the view send them.
                    let size = self.view?.bounds.size ?? CGSize(width: 770, height: 734)
                    let w = Float(size.width), h = Float(size.height)
                    let middle = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    let c = parent.camera
                    let camera = SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                              elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                              near: c.near, far: c.far, roll: c.roll)
                    if op.hasPrefix("gz-") {
                        // `gz-<KIND>-<axis>`: the gizmo's axis handle dragged
                        // 60 points along itself (a quarter turn's worth for
                        // Rotate), as `sculptTransformDrag` resolves it.
                        let parts = op.split(separator: "-").map(String.init)
                        let kind = parts.count > 1 ? parts[1] : "MOVE"
                        let axis = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
                        let mode: TransformGizmo.Mode = kind == "ROTATE" ? .rotate : kind == "SCALE" ? .scale : .translate
                        parent.scene.sculptBlender = bridge.sculptState()
                        guard let g = TransformGizmo.make(mode: mode, scene: parent.scene, options: parent.options,
                                                          camera: parent.camera, size: size) else {
                            print("[bk] sculpt-op \(op): no gizmo (pivot \(parent.scene.sculptBlender?.pivot ?? []))"); continue
                        }
                        let projection = TransformGizmo.Projection(camera: parent.camera, size: size)
                        guard let centre = projection.project(g.origin),
                              let tip = projection.project(g.origin + g.axes[axis] * g.radius) else { continue }
                        var start = CGPoint(x: centre.x + (tip.x - centre.x) * 0.8, y: centre.y + (tip.y - centre.y) * 0.8)
                        let length = max(hypot(tip.x - centre.x, tip.y - centre.y), 1)
                        var end = CGPoint(x: start.x + (tip.x - centre.x) / length * 60, y: start.y + (tip.y - centre.y) / length * 60)
                        if mode == .rotate {
                            // A point on the ring, swept a quarter turn about the centre on screen.
                            start = CGPoint(x: centre.x + 80, y: centre.y)
                            end = CGPoint(x: centre.x, y: centre.y - 80)
                        }
                        let handle = TransformGizmo.Handle.axis(axis)
                        let hit = g.hitTest(start, projection: projection)
                        let session = TransformGizmo.beginSession(handle: handle, at: start, gizmo: g, scene: parent.scene,
                                                                  camera: parent.camera, size: size, options: parent.options)
                        guard let result = TransformGizmo.resolve(session, at: end) else {
                            print("[bk] sculpt-op \(op): the drag resolved to nothing"); continue
                        }
                        let value: SculptBpy.SculptGizmoValue
                        switch result {
                        case .translate(let v): value = .move(v)
                        case .rotate(let a, let angle, _): value = .rotate(axis: a, angle: angle)
                        case .scale(let f): value = .scale(f, axes: g.axes)
                        }
                        print("[bk] sculpt-gizmo \(kind) axis \(axis): hit \(String(describing: hit)), pivot \(g.origin), value \(value)")
                        command = (SculptBpy.transform(kind, from: start, to: end, camera: camera, viewWidth: w, viewHeight: h,
                                                       value: value), kind.capitalized)
                    } else if op.hasPrefix("kdrag-") {
                        // Cloth Filter by its drag from the middle, 300
                        // points right in 15 moves, shown once on the way.
                        let filter = SculptBpy.ClothFilter(type: String(op.dropFirst(6)), strength: 1, axes: ["X", "Y", "Z"],
                                                           orientation: "LOCAL", mass: 1, damping: 0,
                                                           faceSets: false, collisions: false)
                        let xs = (0...15).map { middle.x + CGFloat(20 * $0) }
                        let shown = bridge.sculptTransformPreview(
                            SculptBpy.clothFilterPreview(filter, start: middle, xs: Array(xs.prefix(8)), camera: camera,
                                                         viewWidth: w, viewHeight: h), first: true)
                        print("[bk] sculpt-filter preview cloth \(filter.type): "
                              + (shown.map { "pushed \($0.pushed), \($0.ms) ms" } ?? "refused"))
                        command = (SculptBpy.clothFilterDrag(filter, start: middle, xs: xs, camera: camera,
                                                             viewWidth: w, viewHeight: h), SculptBpy.clothFilterUndo)
                    } else if op.hasPrefix("colorfilter-") {
                        command = (SculptBpy.colorFilter(String(op.dropFirst(12)), strength: 1, fill: SIMD3<Float>(0.9, 0.2, 0.1)),
                                   SculptBpy.colorFilterUndo)
                    } else if op.hasPrefix("fsedit-") {
                        command = (SculptBpy.faceSetEdit(at: middle, camera: camera, viewWidth: w, viewHeight: h,
                                                         mode: String(op.dropFirst(7)), modifyHidden: false),
                                   SculptBpy.faceSetEditUndo)
                    } else if op == "maskbycolor" {
                        command = (SculptBpy.maskByColor(at: middle, camera: camera, viewWidth: w, viewHeight: h,
                                                         threshold: 0.35, contiguous: false, invert: false, preserve: false),
                                   SculptBpy.maskByColorUndo)
                    } else {
                        let kind = String(op.dropFirst(6))
                        // The drag as the finger makes it: shown part way
                        // three times, then made.
                        let a = CGPoint(x: middle.x + 80, y: middle.y), b = CGPoint(x: middle.x + 140, y: middle.y - 60)
                        for (i, t) in [0.3, 0.6, 1.0].enumerated() {
                            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                            let shown = bridge.sculptTransformPreview(
                                SculptBpy.transformPreview(kind, from: a, to: p, camera: camera,
                                                           viewWidth: w, viewHeight: h),
                                first: i == 0)
                            print("[bk] sculpt-transform preview \(kind) \(t): "
                                  + (shown.map { "pushed \($0.pushed), \($0.ms) ms, pivot \($0.pivot ?? [])" } ?? "refused"))
                        }
                        command = (SculptBpy.transform(kind, from: CGPoint(x: middle.x + 80, y: middle.y),
                                                       to: CGPoint(x: middle.x + 140, y: middle.y - 60), camera: camera,
                                                       viewWidth: w, viewHeight: h), kind.capitalized)
                    }
                } else if op.hasPrefix("py64-"), let data = Data(base64Encoded: String(op.dropFirst(5))),
                          let source = String(data: data, encoding: .utf8) {
                    // `py64-<base64>`: Python on the main thread, between the others.
                    command = (source, nil)
                } else if op.hasPrefix("brush-") {
                    command = (SculptBpy.activate(String(op.dropFirst(6))), nil)
                } else {
                    command = nil
                }
            }
            guard let command else { print("[bk] sculpt-op \(op): unknown"); continue }
            let outcome = bridge.run(command.0, undo: command.1)
            let state = bridge.sculptState()
            print("[bk] sculpt-op \(op): " + (outcome.succeeded ? "ran" : "REFUSED: \(outcome.error ?? "")")
                  + "; Blender: \(state?.vertices ?? -1) verts, dyntopo \(state?.dyntopo ?? false), "
                  + "masked \(state?.masked ?? -1), face sets \(state?.faceSets ?? -1), "
                  + "multires \(state?.multires.map { "\($0.totalLevels) levels" } ?? "none"), "
                  + "size \(state?.size ?? -1), strength \(state?.strength ?? -1); "
                  + "\(parent.scene.active?.mesh.vertices.count ?? -1) verts drawn")
            fflush(stdout)
        }
        if let brush = value("-sculpt-brush") {
            let outcome = bridge.run(SculptBpy.activate(brush))
            print("[bk] sculpt-stroke: brush \(brush) "
                  + (outcome.succeeded ? "active" : "REFUSED: \(outcome.error ?? "")"))
        }
        // The header reads Blender again when the history's revision moves,
        // in a task of its own: the stroke waits for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.sculptLaunchStroke(object: object, view: view, bridge: bridge)
        }
    }

    private func sculptLaunchStroke(object: BKObject, view: MTKView, bridge: BpyBridge, repeats: Int? = nil) {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        // `-sculpt-repeat <n>`: n strokes one after another, each over the
        // last one's Sculpt step (the case a stroke's anchor is left out
        // for, `_below_is_sculpt_step`); `-sculpt-undo` then follows the last.
        let repeats = repeats ?? max(1, Int(value("-sculpt-repeat") ?? "") ?? 1)
        print("[bk] sculpt-stroke: the header shows \(parent.scene.sculptBlender?.brush ?? "?"), "
              + "size \(parent.scene.sculptBlender?.size ?? -1) px, strength "
              + "\(parent.scene.sculptBlender?.strength ?? -1), as it read them from Blender")
        guard !args.contains("-sculpt-header-only") else { fflush(stdout); return }
        // Frame Selected first, as a reader would before sculpting: the view
        // at launch frames the whole scene, where a 100 px brush covers the
        // dinosaur's whole body.
        if !args.contains("-sculpt-no-frame") { _ = parent.camera.frameSelected(in: parent.scene) }
        let count = Int(value("-sculpt-stroke-points") ?? "") ?? 60
        let span = CGFloat(Double(value("-sculpt-stroke-span") ?? "") ?? 0.3)
        // Across the middle of the object as the 3D View shows it.
        let bounds = view.bounds
        let world = object.worldBounds
        let centre = (world.min + world.max) / 2
        let clip = parent.camera.viewProjection(aspect: Float(bounds.width / bounds.height))
            * SIMD4(centre, 1)
        let screen = CGPoint(x: CGFloat((clip.x / clip.w + 1) / 2) * bounds.width,
                             y: CGFloat((1 - clip.y / clip.w) / 2) * bounds.height)
        var from = CGPoint(x: screen.x - bounds.width * span / 2, y: screen.y)
        var to = CGPoint(x: screen.x + bounds.width * span / 2, y: screen.y + bounds.height * 0.02)
        // `-sculpt-stroke-path x0;y0;x1;y1`: from and to in whole points off
        // the view's centre, every point between rounded to a whole one too,
        // so desktop Blender's mouse can be sent through the same places.
        let path = (value("-sculpt-stroke-path") ?? "").split(separator: ";").compactMap { Double($0) }
        let whole = path.count == 4
        if whole {
            let mid = CGPoint(x: (bounds.width / 2).rounded(.down), y: (bounds.height / 2).rounded(.down))
            from = CGPoint(x: mid.x + path[0], y: mid.y + path[1])
            to = CGPoint(x: mid.x + path[2], y: mid.y + path[3])
        }
        // `-sculpt-demo`: each repeat on a line of its own, back and forth.
        if args.contains("-sculpt-demo") {
            let row = CGFloat((repeats * 3) % 7 - 3) * bounds.height * 0.05
            let tilt = CGFloat(repeats % 3 - 1) * bounds.height * 0.07
            from.y += row - tilt
            to.y += row + tilt
            if repeats % 2 == 0 { swap(&from, &to) }
        }
        let before = object.mesh.vertices.map(\.position)
        print("[bk] sculpt-stroke: \(object.name), \(before.count) verts drawn, brush "
              + "\(parent.scene.sculptBlender?.brush ?? "?") of \(bridge.sculptBrushes().count) Essentials, "
              + "size \(parent.scene.sculptBlender?.size ?? -1) px, Blender's undo stack "
              + "\(parent.scene.sculptBlender?.undoStack.map(String.init) ?? "unreadable"), "
              + "from \(from) to \(to), \(count) points, in a \(bounds.width) x \(bounds.height) view; "
              + "camera target \(parent.camera.target) distance \(parent.camera.distance) "
              + "azimuth \(parent.camera.azimuth) elevation \(parent.camera.elevation) ortho \(parent.camera.isOrthographic)")
        fflush(stdout)
        // Fed through `sculptDrag`, the state machine a finger's drag runs,
        // with a drag of its own to own the stroke.
        let drag = ObjectIdentifier(self)
        _ = sculptDrag(.began(touchedDown: from), at: from, pressure: 1, owner: drag, in: view)
        guard sculptInput.isStroking else {
            print("[bk] sculpt-stroke: REFUSED — banner: "
                  + (bridge.report.map { "\($0.operation): \($0.message)" } ?? "none"))
            _ = sculptDrag(.ended, at: from, pressure: 1, owner: drag, in: view)
            fflush(stdout)
            return
        }
        // `-sculpt-midstroke <what>`: half way through the stroke, what a
        // reader could do with the other hand — `undo` (the top bar's Undo),
        // `mask` (the header's Mask ▸ Fill), `leave` (Leave Sculpt Mode) — or
        // `mode`, the interface's mode leaving Sculpt Mode under the finger
        // without any of the app's controls, as a mirror report would. Prints
        // what each left: refused or not, the history, the drag's state.
        let midstroke = value("-sculpt-midstroke")
        var step = 1
        var historyBefore = ""
        func next() {
            guard step <= count else {
                let azimuth = parent.camera.azimuth
                _ = sculptDrag(.ended, at: to, pressure: 1, owner: drag, in: view)
                report(before: before, object: object, label: "after the stroke")
                // The step the history recorded the stroke as, and Blender's
                // own name for it on its stack: the two are to be one.
                let blenderStep = bridge.capture("""
                    import _blenderkit_undo as _bk_u
                    print(next((_r[2] for _r in reversed(_bk_u.blender_steps() or []) if _r[3]), '?'))
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                print("[bk] sculpt-stroke history step '\(parent.bridge?.debugSession.backendHistory.undoLabel ?? "?")', "
                      + "Blender's step '\(blenderStep)', the stroke's end named it '\(sculptInput.lastEnd?.step ?? "nothing")'")
                if midstroke != nil {
                    print("[bk] sculpt-midstroke after the lift: stroking \(sculptInput.isStroking), "
                          + "drag owned \(sculptInput.owner != nil), bridge stroke \(bridge.sculptStrokeActive), "
                          + "session held \(parent.bridge?.debugSession.sculptStrokeOpen ?? true), "
                          + "camera azimuth moved \(parent.camera.azimuth != azimuth), "
                          + "history \(historyBefore) -> undo '\(parent.bridge?.debugSession.backendHistory.undoLabel ?? "?")'")
                    let open = bridge.capture("import _blenderkit_sculpt\nprint(_blenderkit_sculpt._stroke is None)")
                    print("[bk] sculpt-midstroke: Blender's stroke closed \(open ?? "?")")
                }
                if repeats > 1 {
                    let target = parent.scene.objects.first { $0.name == object.name } ?? object
                    print("[bk] sculpt-stroke: \(repeats - 1) more")
                    fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        self.sculptLaunchStroke(object: target, view: view, bridge: bridge, repeats: repeats - 1)
                    }
                    return
                }
                if args.contains("-sculpt-undo") { undoAndRedo(before: before, object: object) }
                // `-sculpt-after64 <base64>`: Python on the main thread once the stroke is in.
                if let i = args.firstIndex(of: "-sculpt-after64"), i + 1 < args.count,
                   let data = Data(base64Encoded: args[i + 1]), let source = String(data: data, encoding: .utf8) {
                    _ = bridge.run(source)
                    let active = self.parent.scene.active
                    print("[bk] after: \(active?.name ?? "-") mask \(active?.sculptMask.count ?? -1) "
                          + "max \(active?.sculptMask.max() ?? -1) colours \(active?.vertexColours.count ?? -1) "
                          + "verts \(active?.mesh.vertices.count ?? -1) "
                          + "normal z min \(active?.mesh.vertices.map { $0.normal.z }.min() ?? -9)")
                }
                // `-sculpt-capture <name>`: the frame the 3D View draws now, as its
                // own pixels (Documents/sculpt_cmp/<name>.png), for comparing with a
                // desktop screenshot: a capture of the window passes through the
                // display's colour management.
                if let name = value("-sculpt-capture") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        if let frame = self.renderer?.captureFrame(scale: 1) {
                            let folder = SceneDocument.documentsURL
                                .appendingPathComponent("sculpt_cmp")
                            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            Self.writePNG(frame.rgba, width: frame.width, height: frame.height,
                                          to: folder.appendingPathComponent(name + ".png"))
                            print("[bk] sculpt-capture: \(frame.width) x \(frame.height)")
                            fflush(stdout)
                        }
                    }
                }
                print("[bk] sculpt-stroke done")
                fflush(stdout)
                return
            }
            if step == count / 2, let midstroke { interrupt(midstroke, bridge: bridge) }
            if step == count / 2 - 1 {
                historyBefore = "'\(parent.bridge?.debugSession.backendHistory.undoLabel ?? "?")'"
            }
            let t = CGFloat(step) / CGFloat(count)
            let azimuth = parent.camera.azimuth
            var at = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            if whole { at = CGPoint(x: from.x + ((to.x - from.x) * t).rounded(), y: from.y + ((to.y - from.y) * t).rounded()) }
            _ = sculptDrag(.changed, at: at, pressure: 1, owner: drag, in: view)
            if midstroke == "mode", step > count / 2, parent.camera.azimuth != azimuth {
                print("[bk] sculpt-midstroke: the rest of the drag ORBITED the view")
            }
            step += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { next() }
    }

    private func interrupt(_ what: String, bridge: BpyBridge) {
        guard let session = parent.bridge?.debugSession else { return }
        let before = session.backendHistory.undoLabel
        bridge.dismissReport(bridge.report?.id ?? -1)
        switch what {
        case "undo":
            session.performUndo()
        case "mask":
            bridge.run(SculptBpy.mask(.fill), undo: SculptBpy.maskUndo)
        case "leave":
            bridge.run(SculptBpy.leave, undo: SculptBpy.modeUndo)
        case "mode":
            parent.scene.setMode(.object)
        default:
            print("[bk] sculpt-midstroke \(what): unknown")
        }
        print("[bk] sculpt-midstroke \(what): stroking \(sculptInput.isStroking), history '\(before)' -> "
              + "'\(session.backendHistory.undoLabel)', banner: "
              + (bridge.report.map { "\($0.operation): \($0.message)" } ?? "none")
              + ", console: \(session.console.last?.text ?? "")")
        fflush(stdout)
    }

    /// `-vwpaint-stroke`: one stroke across the active object in Blender's
    /// Weight Paint or Vertex Paint, fed at 60 points a second through
    /// `sculptDrag` — the state machine a finger's drag runs — once the scene
    /// is in one of them and the header has read Blender's settings.
    /// `-vwpaint-ops a,b,…` sends the header's settings first, as its controls
    /// send them: `brush-<name>` (an underscore for a space), `tool-<BRUSH|BLUR|
    /// AVERAGE|SMEAR>`, `size-<px>`, `strength-<v>`, `weight-<v>`,
    /// `color-<r>-<g>-<b>`, `blend-<ID>`. `-vwpaint-points <n>` (default 60)
    /// and `-vwpaint-span <fraction>` (0.3) shape the stroke; `-vwpaint-undo`
    /// then undoes and redoes it through the top bar's calls. After each,
    /// what the 3D View draws is printed beside what Blender holds.
    func vwPaintLaunchStrokeIfRequested(tries: Int = 120) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-vwpaint-stroke") else { return }
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        guard tries > 0 else {
            print("[bk] vwpaint-stroke: never reached Blender's Weight Paint or Vertex Paint with an object")
            fflush(stdout)
            return
        }
        guard let view, view.bounds.width > 0, let bridge = parent.bridge, !bridge.isRunningScript,
              paintsInBlender, let object = parent.scene.active, parent.scene.paintBlender != nil
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.vwPaintLaunchStrokeIfRequested(tries: tries - 1)
            }
            return
        }
        for op in (value("-vwpaint-ops") ?? "").split(separator: ",").map(String.init) {
            let parts = op.split(separator: "-", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { print("[bk] vwpaint-op \(op): unknown"); continue }
            let python: String?
            switch parts[0] {
            case "brush":    python = PaintModeBpy.activate(parts[1].replacingOccurrences(of: "_", with: " "))
            case "tool":     python = PaintTool(rawValue: parts[1]).map(PaintModeBpy.setTool)
            case "size":     python = Int(parts[1]).map(PaintModeBpy.setSize)
            case "strength": python = Float(parts[1]).map(PaintModeBpy.setStrength)
            case "weight":   python = Float(parts[1]).map(PaintModeBpy.setWeight)
            case "blend":    python = PaintModeBpy.setBlend(parts[1])
            case "color":
                let c = parts[1].split(separator: "-").compactMap { Float($0) }
                python = c.count == 3 ? PaintModeBpy.setColor(SIMD3(c[0], c[1], c[2])) : nil
            default:         python = nil
            }
            guard let python else { print("[bk] vwpaint-op \(op): unknown"); continue }
            let outcome = bridge.run(python)
            parent.scene.paintBlender = bridge.paintState()
            let state = parent.scene.paintBlender
            print("[bk] vwpaint-op \(op): " + (outcome.succeeded ? "ran" : "REFUSED: \(outcome.error ?? "")")
                  + "; Blender: \(state?.mode ?? "?") brush \(state?.brush ?? "?") tool \(state?.tool ?? "?") "
                  + "size \(state?.size ?? -1) strength \(state?.strength ?? -1) weight \(state?.weight ?? -1) "
                  + "color \(state?.color ?? []) (Blender holds \(state?.colorHeld ?? []), "
                  + "\(state?.colorSpace ?? "?")) blend \(state?.blend ?? "?")")
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.vwPaintLaunchStroke(object: object, view: view, bridge: bridge)
        }
    }

    private func vwPaintLaunchStroke(object: BKObject, view: MTKView, bridge: BpyBridge) {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        _ = parent.camera.frameSelected(in: parent.scene)
        // `-vwpaint-passes <n>`: back and forth n times (the points each
        // way), so the stroke goes over itself as a long stroke does.
        let passes = max(1, Int(value("-vwpaint-passes") ?? "") ?? 1)
        let count = (Int(value("-vwpaint-points") ?? "") ?? 60) * passes
        let span = CGFloat(Double(value("-vwpaint-span") ?? "") ?? 0.3)
        let bounds = view.bounds
        let world = object.worldBounds
        let clip = parent.camera.viewProjection(aspect: Float(bounds.width / bounds.height))
            * SIMD4((world.min + world.max) / 2, 1)
        let screen = CGPoint(x: CGFloat((clip.x / clip.w + 1) / 2) * bounds.width,
                             y: CGFloat((1 - clip.y / clip.w) / 2) * bounds.height)
        var from = CGPoint(x: screen.x - bounds.width * span / 2, y: screen.y)
        var to = CGPoint(x: screen.x + bounds.width * span / 2, y: screen.y + bounds.height * 0.02)
        // `-sculpt-stroke-path x0;y0;x1;y1`: from and to in whole points off
        // the view's centre, every point between rounded to a whole one too,
        // so desktop Blender's mouse can be sent through the same places.
        let path = (value("-sculpt-stroke-path") ?? "").split(separator: ";").compactMap { Double($0) }
        let whole = path.count == 4
        if whole {
            let mid = CGPoint(x: (bounds.width / 2).rounded(.down), y: (bounds.height / 2).rounded(.down))
            from = CGPoint(x: mid.x + path[0], y: mid.y + path[1])
            to = CGPoint(x: mid.x + path[2], y: mid.y + path[3])
        }
        let state = parent.scene.paintBlender
        print("[bk] vwpaint-stroke: \(object.name) in \(parent.scene.mode.label), brush \(state?.brush ?? "?") "
              + "of \(bridge.paintBrushes().count) Essentials, size \(state?.size ?? -1) px, strength "
              + "\(state?.strength ?? -1), group \(state?.group ?? "none"), from \(from) to \(to), \(count) points"
              + (passes > 1 ? " in \(passes) passes, each \(bounds.height * 0.01) lower" : ""))
        let c = parent.camera
        print("[bk] vwpaint-stroke camera: " + SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                                          elevation: c.elevation, fovY: c.fovY,
                                                          orthographic: c.isOrthographic,
                                                          near: c.near, far: c.far, roll: c.roll).python
              + String(format: " view (%.3f, %.3f)", bounds.width, bounds.height))
        vwPaintReport(object: object, bridge: bridge, label: "before the stroke")
        let drag = ObjectIdentifier(self)
        _ = sculptDrag(.began(touchedDown: from), at: from, pressure: 1, owner: drag, in: view)
        guard sculptInput.isStroking else {
            print("[bk] vwpaint-stroke: REFUSED — banner: "
                  + (bridge.report.map { "\($0.operation): \($0.message)" } ?? "none"))
            _ = sculptDrag(.ended, at: from, pressure: 1, owner: drag, in: view)
            fflush(stdout)
            return
        }
        var step = 1
        func next() {
            // Where step s of the stroke is: pass s / per, there and back.
            let per = count / passes
            func at(_ s: Int) -> CGPoint {
                let pass = min((s - 1) / per, passes - 1)
                var t = CGFloat(s - pass * per) / CGFloat(per)
                if pass % 2 == 1 { t = 1 - t }
                return CGPoint(x: from.x + (to.x - from.x) * t,
                               y: from.y + (to.y - from.y) * t + bounds.height * 0.01 * CGFloat(pass))
            }
            guard step <= count else {
                _ = sculptDrag(.ended, at: at(count), pressure: 1, owner: drag, in: view)
                let target = parent.scene.objects.first { $0.name == object.name } ?? object
                vwPaintReport(object: target, bridge: bridge, label: "after the stroke")
                print("[bk] vwpaint-stroke history step '\(bridge.debugSession.backendHistory.undoLabel)', "
                      + "the stroke's end named it '\(sculptInput.lastEnd?.step ?? "nothing")', "
                      + "\(sculptInput.lastEnd?.pushed ?? -1) of Blender's steps")
                if args.contains("-vwpaint-undo") {
                    bridge.debugSession.performUndo()
                    vwPaintReport(object: parent.scene.objects.first { $0.name == object.name } ?? object,
                                  bridge: bridge, label: "after Undo")
                    bridge.debugSession.performRedo()
                    vwPaintReport(object: parent.scene.objects.first { $0.name == object.name } ?? object,
                                  bridge: bridge, label: "after Redo")
                }
                print("[bk] vwpaint-stroke done")
                fflush(stdout)
                return
            }
            _ = sculptDrag(.changed, at: at(step), pressure: 1, owner: drag, in: view)
            step += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { next() }
    }

    /// What the 3D View draws of `object` in the paint mode — the values the
    /// mirror handed it — beside what Blender holds, read from Blender now.
    private func vwPaintReport(object: BKObject, bridge: BpyBridge, label: String) {
        let weight = parent.scene.mode == .weightPaint
        let drawn: [Float] = weight ? object.vertexWeights
            : object.vertexColours.flatMap { [$0.x, $0.y, $0.z, $0.w] }
        let read = bridge.capture("""
            import json, _blenderkit_vwpaint as _bk_vw
            from array import array as _bk_array
            _bk_o = bpy.context.view_layer.objects.active
            _bk_d = _bk_vw.values(_bk_o) or b''
            _bk_a = _bk_array('f')
            _bk_a.frombytes(_bk_d)
            print(json.dumps([round(_bk_x, 6) for _bk_x in _bk_a]))
            """).flatMap { SculptJSON.last([Float].self, in: $0) } ?? []
        let marked: ([Float]) -> Int = { values in
            weight ? values.filter { $0 > 1e-6 }.count
                : stride(from: 0, to: values.count - 3, by: 4).filter {
                    abs(values[$0] - 1) + abs(values[$0 + 1] - 1) + abs(values[$0 + 2] - 1) > 1e-4 }.count
        }
        let apart = drawn.count == read.count
            ? zip(drawn, read).map { abs($0 - $1) }.max() ?? 0 : Float.infinity
        // The darkest colour painted (sRGB, what the 3D View draws), drawn
        // and held: a picked colour, painted at full strength, shows there.
        let darkest: ([Float]) -> String = { values in
            let start = stride(from: 0, to: values.count - 3, by: 4).min {
                values[$0] + values[$0 + 1] + values[$0 + 2] < values[$1] + values[$1 + 1] + values[$1 + 2]
            }
            return start.map { String(format: "(%.4f, %.4f, %.4f)", values[$0], values[$0 + 1], values[$0 + 2]) }
                ?? "none"
        }
        print(String(format: "[bk] vwpaint-stroke %@: the 3D View draws %ld %@ on %ld of %ld vertices; "
                     + "Blender holds %ld on %ld; drawn and held at most %.6f apart",
                     label, drawn.count / (weight ? 1 : 4), weight ? "weights" : "colours",
                     marked(drawn), object.mesh.vertices.count, read.count / (weight ? 1 : 4), marked(read),
                     apart) + (weight ? "" : "; darkest drawn \(darkest(drawn)), held \(darkest(read))"))
        fflush(stdout)
    }

    /// How far the drawn mesh moved from `before`, the mirror's copy of
    /// Blender's evaluated mesh.
    private func report(before: [SIMD3<Float>], object: BKObject, label: String) {
        let now = object.mesh.vertices.map(\.position)
        func box(_ v: [SIMD3<Float>]) -> String {
            let lo = v.reduce(SIMD3<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
            let hi = v.reduce(SIMD3<Float>(repeating: -.greatestFiniteMagnitude)) { simd_max($0, $1) }
            return String(format: "(%.3f %.3f %.3f)-(%.3f %.3f %.3f)", lo.x, lo.y, lo.z, hi.x, hi.y, hi.z)
        }
        print("[bk] sculpt-stroke \(label): local bounds before \(box(before)), now \(box(now)); "
              + "the viewport draws a mask on \(object.drawnSculptMask?.filter { $0 > 0 }.count ?? 0) verts")
        // The normals it is shaded with, which a stroke's chunk carries
        // (`_blenderkit_anim.push_mesh`), against Blender's.
        if let bridge = parent.bridge {
            print("[bk] sculpt-stroke \(label): \(object.shadingReport(bridge))")
        }
        guard now.count == before.count else {
            print("[bk] sculpt-stroke \(label): \(before.count) -> \(now.count) verts drawn")
            return
        }
        var moved = 0
        var most: Float = 0
        for (a, b) in zip(before, now) {
            let d = simd_distance(a, b)
            if d > 1e-6 { moved += 1 }
            most = max(most, d)
        }
        // Dynamic topology gives its vertices back in another order after an
        // Undo, so a mesh that moved by index is compared as a set as well.
        let key = { (p: SIMD3<Float>) -> [Float] in [p.x, p.y, p.z] }
        let sortedBefore = before.map(key).sorted { $0.lexicographicallyPrecedes($1) }
        let sortedNow = now.map(key).sorted { $0.lexicographicallyPrecedes($1) }
        let asSet = zip(sortedBefore, sortedNow).map { zip($0, $1).map { abs($0 - $1) }.max() ?? 0 }.max() ?? 0
        print(String(format: "[bk] sculpt-stroke %@: %ld of %ld drawn verts of %@ moved, at most %.4f; "
                     + "as a set of positions, at most %.4f apart",
                     label, moved, now.count, object.name, most, asSet))
        fflush(stdout)
    }

    /// `-standin-dab <n>`: in a 3D View that cannot reach Blender's brush
    /// (no bridge: the Scripting tab's), once the scene is in Sculpt Mode
    /// with an object, `n` taps through `standInSculptTap` — what a tap
    /// calls — and `n` dabs through `sculptDab`, what a drag calls on every
    /// move, at the object's centre on screen. Prints what each left drawn.
    /// In Weight Paint or Vertex Paint, `n` moves and the end of a drag
    /// through `standInPaintDrag`, what a drag's moves call there, printing
    /// whether each kept the drag and what the 3D View then draws.
    func standInDabLaunchIfRequested(tries: Int = 120) {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "-standin-dab") else { return }
        let count = flag + 1 < args.count ? Int(args[flag + 1]) ?? 4 : 4
        guard tries > 0 else {
            print("[bk] standin-dab: never reached Sculpt Mode with an object in a view without the bridge")
            fflush(stdout)
            return
        }
        let painting = parent.scene.mode == .weightPaint || parent.scene.mode == .vertexPaint
        guard let view, view.bounds.width > 0, !sculptsInBlender, parent.bridge == nil,
              parent.scene.mode == .sculpt || painting, let object = parent.scene.active
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.standInDabLaunchIfRequested(tries: tries - 1)
            }
            return
        }
        let bounds = view.bounds
        let world = object.worldBounds
        let clip = parent.camera.viewProjection(aspect: Float(bounds.width / bounds.height))
            * SIMD4((world.min + world.max) / 2, 1)
        let point = CGPoint(x: CGFloat((clip.x / clip.w + 1) / 2) * bounds.width,
                            y: CGFloat((1 - clip.y / clip.w) / 2) * bounds.height)
        let start = object.mesh.vertices.count
        print("[bk] standin-dab: \(object.name), \(start) verts drawn, evaluated \(object.meshIsEvaluated), "
              + "modifiers \(object.modifiers.map(\.kind.rawValue)), at \(point) in \(bounds.size)")
        if painting {
            let drawn = { () -> String in
                let weights = object.vertexWeights.filter { $0 > 1e-6 }.count
                let colours = object.vertexColours.filter {
                    abs($0.x - 1) + abs($0.y - 1) + abs($0.z - 1) > 1e-4 }.count
                return "\(weights) weighted, \(colours) coloured, texture version \(object.textureVersion)"
            }
            let before = drawn()
            var moves: [String] = []
            for i in 0..<count {
                let kept = standInPaintDrag(.changed, at: CGPoint(x: point.x + CGFloat(i), y: point.y), in: view)
                moves.append(kept ? "painted" : "orbits")
            }
            let ended = standInPaintDrag(.ended, at: point, in: view)
            print("[bk] standin-dab \(parent.scene.mode.label) drag moves: " + moves.joined(separator: ", ")
                  + "; end \(ended ? "kept" : "orbits")")
            print("[bk] standin-dab done: before \(before); after \(drawn())")
            fflush(stdout)
            return
        }
        var taps: [String] = []
        for _ in 0..<count {
            let installed = standInSculptTap(at: point, in: view)
            taps.append("\(installed ? "dab" : "refused") \(object.mesh.vertices.count)")
        }
        var drags: [String] = []
        for i in 0..<count {
            let installed = sculptDab(at: CGPoint(x: point.x + CGFloat(i), y: point.y), in: view,
                                      delta: SIMD2(1, 0))
            drags.append("\(installed ? "dab" : "refused") \(object.mesh.vertices.count)")
        }
        print("[bk] standin-dab taps: " + taps.joined(separator: ", "))
        print("[bk] standin-dab drag moves: " + drags.joined(separator: ", "))
        print("[bk] standin-dab done: \(start) -> \(object.mesh.vertices.count) verts drawn")
        fflush(stdout)
    }

    private func undoAndRedo(before: [SIMD3<Float>], object: BKObject) {
        guard let session = parent.bridge?.debugSession else { return }
        session.performUndo()
        let target = parent.scene.objects.first { $0.name == object.name } ?? object
        report(before: before, object: target, label: "after Undo (from the start)")
        print("[bk] sculpt-stroke: after Undo Blender is in \(parent.scene.mode.bpyMode), Dynamic Topology "
              + "\(parent.bridge?.sculptState()?.dyntopo.map { $0 ? "on" : "off" } ?? "?"), "
              + "\(parent.bridge?.sculptState()?.vertices ?? -1) vertices in Blender")
        session.performRedo()
        let again = parent.scene.objects.first { $0.name == object.name } ?? object
        report(before: before, object: again, label: "after Redo (from the start)")
        print("[bk] sculpt-stroke: after Redo Dynamic Topology "
              + "\(parent.bridge?.sculptState()?.dyntopo.map { $0 ? "on" : "off" } ?? "?"), "
              + "\(parent.bridge?.sculptState()?.vertices ?? -1) vertices in Blender")
        // `-sculpt-undo-depth <n>`: then n Undos and n Redos through the top
        // bar's calls, past whatever the `-sculpt-ops` made before the stroke
        // (a `labelled` change's memfile step, round 3's Dynamic Topology
        // case), each printed with the history's label and Blender's state.
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-sculpt-undo-depth"), i + 1 < args.count,
              let depth = Int(args[i + 1]), depth > 0 else { return }
        for (label, step) in [("Undo", { session.performUndo() }), ("Redo", { session.performRedo() })] {
            for k in 1...depth {
                step()
                let state = parent.bridge?.sculptState()
                print("[bk] sculpt-stroke: \(label) \(k) of \(depth): history at '\(session.backendHistory.undoLabel)', "
                      + "Blender in \(parent.scene.mode.bpyMode), Dynamic Topology "
                      + "\(state?.dyntopo.map { $0 ? "on" : "off" } ?? "?"), \(state?.vertices ?? -1) vertices in "
                      + "Blender, \(parent.scene.objects.first { $0.name == object.name }?.mesh.vertices.count ?? -1) drawn")
            }
        }
    }
    #endif
}
