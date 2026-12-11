import SwiftUI
import MetalKit

/// Sculpt Mode's Box, Lasso and Line tools: Mask, Hide, Face Set, Trim and
/// Line Project. A drag draws the shape — with the rectangle and outline the
/// select tools draw — and when it lifts Blender's own gesture operator runs
/// over it, aimed as a stroke is (`_blenderkit_sculpt.gesture`).
extension MetalViewportView.Coordinator {
    /// Whether the drag was one of the gesture tools', and is dealt with.
    func handleSculptGesture(_ g: UIPanGestureRecognizer) -> Bool {
        guard let view, parent.scene.mode == .sculpt, parent.tool.isSculptTool,
              parent.bridge != nil, parent.scene.active != nil else { return false }
        if let transform = parent.tool.sculptTransform { return sculptTransformDrag(g, kind: transform, in: view) }
        if parent.tool == .meshFilter || parent.tool == .colorFilter || parent.tool == .clothFilter {
            return sculptFilterDrag(g, in: view)
        }
        // Edit Face Set and Mask by Color take taps: a drag with one in hand
        // is not a brush stroke.
        guard let kind = parent.tool.sculptGesture else { return true }
        // Polyline tools take taps, one per corner (`polylineTap`); a drag
        // with one in hand draws nothing.
        if kind.shape == "POLYLINE" { return true }
        let here = g.location(in: view)
        switch g.state {
        case .began:
            let travelled = g.translation(in: view)
            let start = CGPoint(x: here.x - travelled.x, y: here.y - travelled.y)
            regionGesture = RegionGesture(tool: parent.tool, points: [start, here], action: nil)
            showSculptGesture(kind.shape)
        case .changed:
            guard var gesture = regionGesture else { return true }
            if kind.shape == "LASSO" {
                if let last = gesture.points.last, hypot(here.x - last.x, here.y - last.y) >= 3 {
                    gesture.points.append(here)
                }
            } else {
                gesture.points = [gesture.points[0], here]
            }
            regionGesture = gesture
            showSculptGesture(kind.shape)
        case .ended:
            let points = regionGesture?.points ?? []
            clearSculptGesture()
            guard points.count >= 2,
                  let first = points.first, let last = points.last,
                  kind.shape == "LASSO" ? points.count >= 3 : hypot(last.x - first.x, last.y - first.y) > 4
            else { return true }
            runSculptGesture(kind, points: points, in: view,
                             modifiers: ScreenModifiers.shared.merged(g.modifierFlags))
        case .cancelled, .failed:
            clearSculptGesture()
        default:
            break
        }
        return true
    }

    private func runSculptGesture(_ kind: (tool: String, shape: String), points: [CGPoint], in view: UIView,
                                  modifiers: UIKeyModifierFlags) {
        let c = parent.camera
        let camera = SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                  elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                  near: c.near, far: c.far, roll: c.roll)
        let invert = parent.scene.sculpt.invert || modifiers.contains(.control)
        parent.bridge?.run(SculptBpy.gesture(tool: kind.tool, shape: kind.shape, points: points, camera: camera,
                                             viewWidth: Float(view.bounds.width),
                                             viewHeight: Float(view.bounds.height),
                                             invert: invert, trimMode: parent.scene.sculpt.trimMode),
                           undo: parent.tool.sculptGestureUndo)
        parent.scene.sculptBlender = parent.bridge?.sculptState()
    }

    /// A tap with a gesture tool in hand. The Polyline tools take a corner
    /// per tap, as Blender's take one per click; a tap on the first corner
    /// closes the outline and runs Blender's operator over it (Blender closes
    /// it with Enter or a double click). The Box, Lasso and Line tools take
    /// drags, and a tap with one of them does nothing — it used to dab the
    /// brush under the tool.
    func sculptGestureTap(at point: CGPoint, in view: UIView, modifiers: UIKeyModifierFlags) -> Bool {
        guard parent.scene.mode == .sculpt, parent.tool.isSculptTool,
              parent.bridge != nil, parent.scene.active != nil else { return false }
        guard let kind = parent.tool.sculptGesture else {
            sculptToolTap(at: point, in: view)
            return true
        }
        guard kind.shape == "POLYLINE" else { return true }
        var gesture = regionGesture?.tool == parent.tool ? regionGesture! : RegionGesture(tool: parent.tool, points: [], action: nil)
        if gesture.points.count >= 3, let first = gesture.points.first,
           hypot(point.x - first.x, point.y - first.y) <= 24 {
            let points = gesture.points
            clearSculptGesture()
            runSculptGesture(kind, points: points, in: view, modifiers: modifiers)
            return true
        }
        gesture.points.append(point)
        regionGesture = gesture
        // The outline so far, back to its first corner once it can close.
        parent.scene.selectionStroke = .lasso(gesture.points.count >= 3 ? gesture.points + [gesture.points[0]] : gesture.points)
        return true
    }

    private var sculptCamera: SculptCamera {
        let c = parent.camera
        return SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                            elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                            near: c.near, far: c.far, roll: c.roll)
    }

    /// Edit Face Set and Mask by Color: Blender's operator at the tap, as its
    /// tools run theirs at the click.
    private func sculptToolTap(at point: CGPoint, in view: UIView) {
        let s = parent.scene.sculpt
        let w = Float(view.bounds.width), h = Float(view.bounds.height)
        switch parent.tool {
        case .faceSetEdit:
            parent.bridge?.run(SculptBpy.faceSetEdit(at: point, camera: sculptCamera, viewWidth: w, viewHeight: h,
                                                     mode: s.faceSetEditMode, modifyHidden: s.faceSetModifyHidden),
                               undo: SculptBpy.faceSetEditUndo)
        case .maskByColor:
            parent.bridge?.run(SculptBpy.maskByColor(at: point, camera: sculptCamera, viewWidth: w, viewHeight: h,
                                                     threshold: s.maskThreshold, contiguous: s.maskContiguous,
                                                     invert: s.maskInvert, preserve: s.maskPreserve),
                               undo: SculptBpy.maskByColorUndo)
        case .colorFilter:
            // Blender's click with Fill: the colour at the tool's Strength.
            guard s.colorFilterType == "FILL" else { return }
            parent.bridge?.run(SculptBpy.colorFilter("FILL", strength: s.colorFilterStrength, fill: s.fillColour),
                               undo: SculptBpy.colorFilterUndo)
        default:
            return
        }
        parent.scene.sculptBlender = parent.bridge?.sculptState()
    }

    /// Mesh Filter and Color Filter: Blender's drag left or right, whose
    /// strength is the tool's by a thousandth for each point to the right
    /// (`sculpt_mesh_update_strength`), shown as it goes and made at the lift.
    private func sculptFilterDrag(_ g: UIPanGestureRecognizer, in view: UIView) -> Bool {
        let here = g.location(in: view)
        let s = parent.scene.sculpt
        let mesh = parent.tool == .meshFilter
        let cloth = parent.tool == .clothFilter
        let w = Float(view.bounds.width), h = Float(view.bounds.height)
        let clothFilter = SculptBpy.ClothFilter(type: s.clothFilterType, strength: s.clothFilterStrength,
                                                axes: s.clothForceAxis, orientation: s.clothOrientation,
                                                mass: s.clothMass, damping: s.clothDamping,
                                                faceSets: s.clothUseFaceSets, collisions: s.clothUseCollisions)
        func preview(_ xs: [CGFloat]) -> String {
            if cloth, let start = regionGesture?.points.first {
                return SculptBpy.clothFilterPreview(clothFilter, start: start, xs: xs, camera: sculptCamera,
                                                    viewWidth: w, viewHeight: h)
            }
            return mesh ? SculptBpy.meshFilterPreview(s.filterType, strength: s.filterStrength, xs: xs)
                 : SculptBpy.colorFilterPreview(s.colorFilterType, strength: s.colorFilterStrength,
                                                fill: s.fillColour, drag: xs[xs.count - 1] - xs[0])
        }
        switch g.state {
        case .began:
            let travelled = g.translation(in: view)
            let start = CGPoint(x: here.x - travelled.x, y: here.y - travelled.y)
            regionGesture = RegionGesture(tool: parent.tool, points: [start, here], action: nil)
            transformPreview = TransformPreview()
        case .changed:
            guard var gesture = regionGesture else { return true }
            gesture.points.append(here)
            regionGesture = gesture
            let now = CACurrentMediaTime()
            guard abs(here.x - gesture.points[0].x) > 4 || transformPreview.shown, now >= transformPreview.next
            else { return true }
            _ = parent.bridge?.sculptTransformPreview(preview(gesture.points.map(\.x)), first: !transformPreview.shown)
            let done = CACurrentMediaTime()
            transformPreview.next = done + min(done - now, 0.25) * 0.5
            transformPreview.shown = true
        case .ended:
            let xs = (regionGesture?.points ?? []).map(\.x)
            let start = regionGesture?.points.first
            let shown = transformPreview.shown
            clearSculptGesture()
            guard xs.count >= 2, shown || abs(xs[xs.count - 1] - xs[0]) > 4 else { return true }
            if cloth, let start {
                parent.bridge?.run(SculptBpy.clothFilterDrag(clothFilter, start: start, xs: xs, camera: sculptCamera,
                                                             viewWidth: w, viewHeight: h),
                                   undo: SculptBpy.clothFilterUndo)
            } else if mesh {
                parent.bridge?.run(SculptBpy.meshFilterDrag(s.filterType, strength: s.filterStrength, xs: xs),
                                   undo: SculptBpy.meshFilterUndo)
            } else {
                parent.bridge?.run(SculptBpy.colorFilterDrag(s.colorFilterType, strength: s.colorFilterStrength,
                                                             fill: s.fillColour, drag: xs[xs.count - 1] - xs[0]),
                                   undo: SculptBpy.colorFilterUndo)
            }
            parent.scene.sculptBlender = parent.bridge?.sculptState()
        case .cancelled, .failed:
            if transformPreview.shown { parent.bridge?.sculptTransformPreviewEnd() }
            clearSculptGesture()
        default:
            break
        }
        return true
    }

    /// Move, Rotate and Scale in Sculpt Mode, shown as the drag goes as
    /// Blender shows its own: each move of the finger makes Blender's
    /// transform so far in place of the one before
    /// (`_blenderkit_sculpt.transform_preview`), and the lift makes the one
    /// that stays, as one step. Rotate and Scale draw Blender's line from the
    /// pivot to the pointer.
    private func sculptTransformDrag(_ g: UIPanGestureRecognizer, kind tool: String, in view: UIView) -> Bool {
        if g.state == .began { sculptDragKind = nil }
        let here = g.location(in: view)
        let w = Float(view.bounds.width), h = Float(view.bounds.height)
        /// What the dragged handle of the gizmo has come to, for Blender.
        func handleValue(at point: CGPoint) -> SculptBpy.SculptGizmoValue? {
            guard let session = sculptGizmo, let result = TransformGizmo.resolve(session, at: point) else { return nil }
            switch result {
            case .translate(let v): return .move(v)
            case .rotate(let axis, let angle, _): return .rotate(axis: axis, angle: angle)
            case .scale(let f): return .scale(f, axes: session.gizmo.axes)
            }
        }
        defer { if g.state == .began { transformPreview.kind = sculptDragKind } }
        let kind = (g.state == .began ? nil : transformPreview.kind) ?? tool
        switch g.state {
        case .began:
            // From where the drag was taken for one, not from the press:
            // Blender's transform starts at the pointer as its drag begins
            // (measured in desktop 5.2.1: a 150 px drag in 10 px moves moved
            // the mesh by 140 px of it).
            regionGesture = RegionGesture(tool: parent.tool, points: [here, here], action: nil)
            transformPreview = TransformPreview()
            // A press on an arrow, a ring or a square of the gizmo holds the
            // drag to it, as Blender's gizmo does; the middle and anywhere
            // else are the free drag.
            let travelled = g.translation(in: view)
            let press = CGPoint(x: here.x - travelled.x, y: here.y - travelled.y)
            sculptGizmo = nil
            let projection = TransformGizmo.Projection(camera: parent.camera, size: view.bounds.size)
            if parent.tool == .sculptTransformTool,
               let boxes = TransformGizmo.make(mode: .scale, scene: parent.scene, options: parent.options,
                                               camera: parent.camera, size: view.bounds.size),
               let axis = boxes.scaleBoxHit(press, projection: projection) {
                // The Transform tool: a box on an arrow's shaft scales along it.
                sculptDragKind = "SCALE"
                sculptGizmo = TransformGizmo.beginSession(handle: .axis(axis), at: here, gizmo: boxes,
                                                          scene: parent.scene, camera: parent.camera,
                                                          size: view.bounds.size, options: parent.options)
                renderer?.gizmoHighlightBoxes = true
                renderer?.gizmoHighlight = .axis(axis)
            } else if parent.tool == .sculptTransformTool, gizmoHandle(at: press) == nil,
               let rings = TransformGizmo.make(mode: .rotate, scene: parent.scene, options: parent.options,
                                               camera: parent.camera, size: view.bounds.size),
               let ring = rings.hitTest(press, projection: TransformGizmo.Projection(camera: parent.camera,
                                                                                    size: view.bounds.size)) {
                // The Transform tool: a ring turns, an arrow or a square moves.
                sculptDragKind = "ROTATE"
                if ring != .screen {
                    sculptGizmo = TransformGizmo.beginSession(handle: ring, at: here, gizmo: rings,
                                                              scene: parent.scene, camera: parent.camera,
                                                              size: view.bounds.size, options: parent.options)
                }
                renderer?.gizmoHighlightSecond = true
                renderer?.gizmoHighlight = ring
            } else if let handle = gizmoHandle(at: press), handle != .screen,
               let mode = MetalViewportView.gizmoMode(for: parent.tool, scene: parent.scene),
               let gizmo = TransformGizmo.make(mode: mode, scene: parent.scene, options: parent.options,
                                               camera: parent.camera, size: view.bounds.size) {
                sculptGizmo = TransformGizmo.beginSession(handle: handle, at: here, gizmo: gizmo,
                                                          scene: parent.scene, camera: parent.camera,
                                                          size: view.bounds.size, options: parent.options)
                renderer?.gizmoHighlight = handle
            }
        case .changed:
            guard var gesture = regionGesture else { return true }
            gesture.points = [gesture.points[0], here]
            regionGesture = gesture
            let first = gesture.points[0]
            guard hypot(here.x - first.x, here.y - first.y) > 4 else { return true }
            let value = handleValue(at: here)
            if sculptGizmo != nil, value == nil { return true }
            // Blender is asked again once the screen has had as long as the
            // last one took, so the view keeps turning its frames.
            let now = CACurrentMediaTime()
            if now >= transformPreview.next {
                let begun = !transformPreview.shown
                let answer = parent.bridge?.sculptTransformPreview(
                    SculptBpy.transformPreview(kind, from: first, to: here, camera: sculptCamera,
                                               viewWidth: w, viewHeight: h, value: value),
                    first: begun)
                let done = CACurrentMediaTime()
                transformPreview.next = done + min(done - now, 0.25) * 0.5
                transformPreview.shown = true
                if let p = answer?.pivot, p.count == 2 { transformPreview.pivot = CGPoint(x: p[0], y: p[1]) }
            }
            if kind != "MOVE", sculptGizmo == nil, let pivot = transformPreview.pivot {
                parent.scene.selectionStroke = .lasso([pivot, here])
            }
        case .ended:
            let points = regionGesture?.points ?? []
            let shown = transformPreview.shown
            let value = points.last.flatMap { handleValue(at: $0) }
            let held = sculptGizmo != nil
            sculptGizmo = nil
            renderer?.gizmoHighlight = nil
            renderer?.gizmoHighlightSecond = false
            renderer?.gizmoHighlightBoxes = false
            clearSculptGesture()
            guard let first = points.first, let last = points.last, points.count >= 2,
                  hypot(last.x - first.x, last.y - first.y) > 4, !held || value != nil else {
                if shown { parent.bridge?.sculptTransformPreviewEnd() }
                return true
            }
            // The shown transform is taken back in the same evaluation.
            parent.bridge?.run(SculptBpy.transform(kind, from: first, to: last, camera: sculptCamera,
                                                   viewWidth: w, viewHeight: h, value: value),
                               undo: (kind == "ROTATE" ? ActiveTool.sculptRotate : kind == "SCALE" ? ActiveTool.sculptScale : ActiveTool.sculptMove).label)
            parent.scene.sculptBlender = parent.bridge?.sculptState()
        case .cancelled, .failed:
            if transformPreview.shown { parent.bridge?.sculptTransformPreviewEnd() }
            sculptGizmo = nil
            renderer?.gizmoHighlight = nil
            renderer?.gizmoHighlightSecond = false
            renderer?.gizmoHighlightBoxes = false
            clearSculptGesture()
        default:
            break
        }
        return true
    }

    private func showSculptGesture(_ shape: String) {
        guard let points = regionGesture?.points, let first = points.first, let last = points.last else { return }
        if shape == "BOX" {
            parent.scene.selectionBox = BoxSelect.rect(from: first, to: last)
        } else {
            parent.scene.selectionStroke = .lasso(shape == "LINE" ? [first, last] : points)
        }
    }

    func clearSculptGesture() {
        regionGesture = nil
        transformPreview = TransformPreview()
        parent.scene.selectionBox = nil
        parent.scene.selectionStroke = nil
    }
}
