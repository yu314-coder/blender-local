import Foundation
import simd

/// Blender's turntable camera: the view orbits a pivot point, and Z stays up
/// no matter how far the view is tumbled. This is what makes navigation feel
/// like Blender rather than like a generic 3D viewer.
public struct ViewportCamera {
    /// The orbit pivot — Blender's "view location".
    public var target: SIMD3<Float> = .zero
    public var distance: Float = 11
    /// Rotation about the world Z axis, radians.
    public var azimuth: Float = .pi / 5.2
    /// Angle above the XY plane, radians. Clamped just short of the poles so
    /// the up vector never degenerates.
    public var elevation: Float = .pi / 6.4
    /// A turn about the view's own axis, radians (`view3d.view_roll`): the
    /// view's right and up turned counter-clockwise on screen by it, so the
    /// scene turns clockwise — Blender's Roll Right adds 15°, Shift+Numpad 6
    /// (measured in 5.2.1 from Front: world X went to screen (0.966, -0.259)).
    /// An axis view (Numpad 1, 3, 7) puts it back to 0; orbiting keeps it.
    public var roll: Float = 0

    /// Blender's default 50 mm lens on a 36 mm sensor: 2·atan(18/50) ≈ 39.6°.
    public var fovY: Float = 2 * atan(18.0 / 50.0)
    /// The clip start: 0.05 m, and a tenth of the distance once that is less,
    /// so what the view closes in on is never cut away. Blender keeps its
    /// 0.01 m and leaves lowering it to the user; here nothing asks for it.
    public var near: Float { min(0.05, distance * 0.1) }
    public var far: Float = 1000

    /// How near and how far zooming goes. The near end is Blender's
    /// (`ED_view3d_dist_soft_min_get`: a thousandth of the grid's 1 m). It was
    /// 0.4 m, which kept small objects small (blender-local issue 19).
    public static let distanceRange: ClosedRange<Float> = 0.001...500
    /// Blender's nearest distance for a perspective view it frames itself:
    /// one and a half times its default clip start, 0.01 m.
    public static let nearestFramed: Float = 0.015

    public static func clampedDistance(_ d: Float) -> Float {
        min(max(d, distanceRange.lowerBound), distanceRange.upperBound)
    }

    /// Numpad 5 in Blender. Orthographic drops the perspective divide, which is
    /// what makes the axis views usable for modelling.
    public var isOrthographic = false

    /// The named viewpoints on Blender's numpad.
    public enum Viewpoint: String, CaseIterable, Identifiable {
        case top, bottom, front, back, right, left
        public var id: String { rawValue }

        public var label: String { rawValue.capitalized }

        /// The view from the other end of the same axis: Blender's navigation
        /// gizmo goes there when the axis facing the viewer is clicked.
        public var opposite: Viewpoint {
            switch self {
            case .top: return .bottom
            case .bottom: return .top
            case .front: return .back
            case .back: return .front
            case .right: return .left
            case .left: return .right
            }
        }

        /// The numpad key Blender binds it to, shown in the menu as Blender
        /// shows it.
        public var shortcut: String {
            switch self {
            case .top:    return "Numpad 7"
            case .bottom: return "Ctrl Numpad 7"
            case .front:  return "Numpad 1"
            case .back:   return "Ctrl Numpad 1"
            case .right:  return "Numpad 3"
            case .left:   return "Ctrl Numpad 3"
            }
        }

        /// `bpy.ops.view3d.view_axis(type=…)`.
        public var bpyType: String { rawValue.uppercased() }
    }

    /// Straight up and straight down, exactly.
    ///
    /// This used to stop 0.02 rad short — 1.1° — because the view was built by
    /// crossing the view direction with world Z, and looking straight down
    /// makes that cross product zero. Top and Bottom were therefore never quite
    /// top and bottom. The camera's axes now come from its angles instead (see
    /// `right` and `trueUp`), which have an answer at the poles.
    private static let poleLimit: Float = .pi / 2

    public init() {}

    public var eye: SIMD3<Float> {
        let ce = cos(elevation), se = sin(elevation)
        let offset = SIMD3(ce * sin(azimuth), -ce * cos(azimuth), se)
        return target + offset * distance
    }

    /// World Z is up — Blender's convention, and the reason models exported
    /// from it look "rotated" in Y-up engines.
    public var up: SIMD3<Float> { SIMD3(0, 0, 1) }

    /// Built on the camera's own up rather than world Z. Wherever world Z would
    /// work the two give the same matrix; at the poles only this one exists.
    public var viewMatrix: simd_float4x4 {
        .lookAt(eye: eye, center: target, up: trueUp)
    }

    public func projectionMatrix(aspect: Float) -> simd_float4x4 {
        let a = max(aspect, 0.01)
        guard isOrthographic else {
            return .perspective(fovY: fovY, aspect: a, near: near, far: far)
        }
        // Match the framing of the perspective view at the pivot distance, so
        // toggling does not jump the scene's apparent size.
        let halfHeight = distance * tan(fovY * 0.5)
        return .orthographic(halfWidth: halfHeight * a, halfHeight: halfHeight,
                             near: -far, far: far)
    }

    /// Blender's numpad views. Orthographic is switched on, as Blender does,
    /// because an axis view in perspective is not much use for modelling.
    public mutating func snap(to viewpoint: Viewpoint) {
        switch viewpoint {
        case .top:    azimuth = 0;         elevation = Self.poleLimit
        case .bottom: azimuth = 0;         elevation = -Self.poleLimit
        case .front:  azimuth = 0;         elevation = 0
        case .back:   azimuth = .pi;       elevation = 0
        case .right:  azimuth = .pi / 2;   elevation = 0
        case .left:   azimuth = -.pi / 2;  elevation = 0
        }
        roll = 0
        isOrthographic = true
    }

    /// The numpad view this camera is looking along, if it is one: Blender
    /// names such a view "Top Orthographic", not "User Orthographic".
    public var axisView: Viewpoint? {
        guard abs(roll) < 1e-4 else { return nil }
        return Viewpoint.allCases.first { viewpoint in
            var turned = self
            turned.snap(to: viewpoint)
            let around = (azimuth - turned.azimuth).remainder(dividingBy: 2 * .pi)
            return abs(elevation - turned.elevation) < 1e-4
                && (abs(around) < 1e-4 || viewpoint == .top || viewpoint == .bottom)
        }
    }

    public func viewProjection(aspect: Float) -> simd_float4x4 {
        projectionMatrix(aspect: aspect) * viewMatrix
    }

    /// Camera basis vectors, used to pan in screen space.
    ///
    /// Written from the angles, so they exist looking straight down: right is
    /// the azimuth's own horizontal, and up is what is left of the view once
    /// right and the view direction are taken out.
    public var right: SIMD3<Float> {
        let r = uprightRight
        guard roll != 0 else { return r }
        return r * cos(roll) + uprightUp * sin(roll)
    }
    public var trueUp: SIMD3<Float> {
        let u = uprightUp
        guard roll != 0 else { return u }
        return u * cos(roll) - uprightRight * sin(roll)
    }

    /// Right and up before the roll: the turntable's own.
    var uprightRight: SIMD3<Float> { SIMD3(cos(azimuth), sin(azimuth), 0) }
    var uprightUp: SIMD3<Float> {
        let ce = cos(elevation), se = sin(elevation)
        return SIMD3(-se * sin(azimuth), se * cos(azimuth), ce)
    }

    /// The view turned to `right`, `up` and `back` (world axes, `back`
    /// toward the eye), about the same centre at the same distance: the
    /// angles that give `back`, and the roll that turns the turntable's right
    /// onto `right`. Straight up or down the azimuth takes the roll's place.
    public mutating func orient(right: SIMD3<Float>, back: SIMD3<Float>) {
        let b = simd_normalize(back)
        guard b.x.isFinite else { return }
        elevation = asin(min(max(b.z, -1), 1))
        if abs(b.z) > 1 - 1e-6 {
            elevation = b.z > 0 ? .pi / 2 : -.pi / 2
            // At the pole the turntable's right is (cos a, sin a, 0): any
            // right in the ground plane is one.
            azimuth = atan2(right.y, right.x)
            roll = 0
            return
        }
        azimuth = atan2(b.x, -b.y)
        let r0 = uprightRight, u0 = uprightUp
        roll = atan2(simd_dot(right, u0), simd_dot(right, r0))
        if abs(roll) < 1e-6 { roll = 0 }
    }

    // MARK: navigation

    /// Middle-mouse-drag on desktop; one-finger drag here.
    public mutating func orbit(dx: Float, dy: Float) {
        azimuth += dx
        elevation = min(max(elevation + dy, -Self.poleLimit), Self.poleLimit)
    }

    /// App-only preference, Preferences ▸ Navigation ▸ Reverse Orbit.
    public static let reverseOrbitKey = "bl_reverse_orbit"

    /// A drag across the screen, in points scaled to radians, right and down
    /// positive. Blender's turntable (`viewrotate_apply`) turns the scene with
    /// the pointer: dragging right turns it about world Z so the near side
    /// goes right, which moves the eye left, and dragging down brings the eye
    /// up. Until 1.2 the horizontal half ran the other way here. Reverse Orbit
    /// turns the eye with the finger instead, on both axes.
    public mutating func orbitDrag(dx: Float, dy: Float) {
        if UserDefaults.standard.bool(forKey: Self.reverseOrbitKey) {
            orbit(dx: dx, dy: -dy)
        } else {
            orbit(dx: -dx, dy: dy)
        }
    }

    /// Shift+middle-drag on desktop; two-finger drag here. Panning scales with
    /// distance so the scene tracks the finger at any zoom level.
    public mutating func pan(dx: Float, dy: Float) {
        let scale = distance * 0.0016
        target += right * (-dx * scale) + trueUp * (dy * scale)
    }

    /// Scroll wheel on desktop; pinch here.
    public mutating func dolly(factor: Float) {
        distance = Self.clampedDistance(distance * factor)
    }

    /// `View > Frame All` (Home). Fits every object the viewport draws.
    ///
    /// Hidden objects are left out, as Blender's View All leaves them out
    /// (`BASE_VISIBLE` in view3d_all_exec). Measured in desktop 5.2.1 through
    /// a 3D View override, a 2 m cube and a 100 m plane: distance 160.4 with
    /// both shown, 3.208 with the plane hidden by H or disabled in viewports,
    /// and with everything hidden the view stayed where it was. This counted
    /// every object once, and since a hidden object keeps the mesh it was last
    /// drawn with (`SceneMirror.merge`), hiding the ground and pressing Home
    /// zoomed out to the ground: 294.66 against 7.22 in round 2's review.
    ///
    /// An object with no vertices here (an empty, a camera, a light) counts
    /// by its origin, as `BKE_object_minmax` counts an empty.
    public mutating func frameAll(_ objects: [BKObject]) {
        guard !objects.isEmpty else {
            target = .zero; distance = 11; return
        }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        for obj in objects where obj.visible {
            if obj.hair != nil {
                let b = obj.worldBounds
                lo = min(lo, b.min); hi = max(hi, b.max)
                found = true
                continue
            }
            let m = obj.modelMatrix
            if obj.mesh.vertices.isEmpty {
                let w = m.columns.3.xyz
                lo = min(lo, w); hi = max(hi, w)
            }
            for v in obj.mesh.vertices {
                let w = (m * SIMD4(v.position, 1)).xyz
                lo = min(lo, w); hi = max(hi, w)
            }
            found = true
        }
        // Nothing drawn: Blender's View All returns FINISHED and moves nothing.
        guard found else { return }
        if lo == hi, let box = LocalViewFraming.box(of: objects.filter(\.visible)) { (lo, hi) = box }
        frame(lo: lo, hi: hi)
    }

    /// `View > Frame Selected` (numpad period). Fits the selected objects, or
    /// while editing the selected vertices. With nothing selected the view
    /// stays where it is, as Blender's does, and this returns false.
    @discardableResult
    public mutating func frameSelected(in scene: BKScene) -> Bool {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        if let (obj, cage) = scene.editedPoints {
            // A curve's or a lattice's selected control points.
            for w in cage.selectedWorld(model: obj.modelMatrix) {
                lo = min(lo, w); hi = max(hi, w)
                found = true
            }
        } else if scene.mode == .edit, let obj = scene.active {
            let m = obj.modelMatrix
            let cage = obj.editCage
            for i in scene.editSelection.vertices where i < cage.vertices.count {
                let w = (m * SIMD4(cage.vertices[i].position, 1)).xyz
                lo = min(lo, w); hi = max(hi, w)
                found = true
            }
        } else {
            let selected = scene.objects.filter { scene.selection.contains($0.id) }
            for obj in selected {
                let b = obj.worldBounds
                lo = min(lo, b.min); hi = max(hi, b.max)
                found = true
            }
            // A light, a camera or an empty alone is a point here; Blender
            // counts its scale around it (`BKE_object_minmax`).
            if lo == hi, let box = LocalViewFraming.box(of: selected) { (lo, hi) = box }
        }
        guard found else { return false }
        frame(lo: lo, hi: hi)
        return true
    }

    private mutating func frame(lo: SIMD3<Float>, hi: SIMD3<Float>) {
        target = (lo + hi) * 0.5
        let size = hi - lo
        // A single point, as one selected vertex is: an orthographic view
        // keeps its zoom, a perspective one goes to the nearest distance
        // (`view3d_from_minmax`).
        if isOrthographic, max(size.x, size.y, size.z) < 0.0001 { return }
        let fitted = length(size) * 0.5 / tan(fovY * 0.5) * 1.5
        distance = max(fitted, isOrthographic ? Self.distanceRange.lowerBound : Self.nearestFramed)
    }

    /// Whether `objects` sit badly in the current view — overflowing it,
    /// off to one side, or shrunk to a speck.
    ///
    /// Used after a script runs. Building something you cannot see is the
    /// commonest way for a script to look like it did nothing at all, and
    /// Blender's answer (press Home) assumes a keyboard.
    func framesPoorly(_ objects: [BKObject]) -> Bool {
        let visible = objects.filter { $0.visible && !$0.mesh.vertices.isEmpty }
        guard !visible.isEmpty else { return false }

        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for obj in visible {
            if obj.hair != nil {
                let b = obj.worldBounds
                lo = min(lo, b.min); hi = max(hi, b.max)
                continue
            }
            let m = obj.modelMatrix
            for v in obj.mesh.vertices {
                let w = (m * SIMD4(v.position, 1)).xyz
                lo = min(lo, w); hi = max(hi, w)
            }
        }
        let centre = (lo + hi) * 0.5
        let radius = max(length(hi - lo) * 0.5, 0.0001)
        // Half-height of the view at the pivot, in world units.
        let reach = max(distance * tan(fovY * 0.5), 0.0001)

        if radius > reach * 0.95 { return true }          // spills off the edges
        // `frameAll` leaves the ratio at 1/1.5 = 0.67, so anything under 0.3 is
        // well past "a little loose" — it is a model lost in empty grid, which
        // is what a script that built something small looks like.
        if radius < reach * 0.30 { return true }          // a speck in the middle
        if length(centre - target) > reach * 0.6 { return true }   // off to one side
        return false
    }

    // MARK: picking

    /// Turns a point in view coordinates into a world-space ray, so a tap can
    /// select an object.
    public func ray(atNDC ndc: SIMD2<Float>, aspect: Float) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        viewProjection(aspect: aspect).sightLine(atNDC: ndc) ?? (eye, normalize(target - eye))
    }
}

public extension ViewportCamera {
    /// Shift+Numpad 1, 3 and 7 (Ctrl for the other side): the axis view
    /// turned with the active element — `view3d.view_axis(align_active=True)`,
    /// whose view is the axis view's times the inverse of the active's
    /// orientation (`axis_set_view`; measured in 5.2.1: Front aligned to an
    /// object turned (0.3, 0.2, 0.7) has its X for right, its Z for up and its
    /// -Y toward the eye). `axes`: the active's world axes, as columns. The
    /// centre and the distance stay; so does the projection, which Blender
    /// takes from its last axis view.
    mutating func align(_ viewpoint: Viewpoint, to axes: simd_float3x3) {
        var axis = ViewportCamera()
        axis.snap(to: viewpoint)
        orient(right: axes * axis.right, back: axes * simd_normalize(axis.eye - axis.target))
    }

    /// Shift+Numpad 4 and 6: Roll Left and Roll Right by `angle` (Blender's
    /// 15°, Preferences ▸ Navigation ▸ Rotation Angle), the scene turning
    /// counter-clockwise and clockwise.
    mutating func roll(by angle: Float) {
        var r = roll + angle
        r = r.truncatingRemainder(dividingBy: 2 * .pi)
        if r > .pi { r -= 2 * .pi } else if r <= -.pi { r += 2 * .pi }
        roll = abs(r) < 1e-6 ? 0 : r
    }
}

public extension ViewportCamera {
    /// The rotation Blender gives an object it aligns to this view: its X, Y
    /// and Z are the view's right, up and back, so the object looks the way
    /// the view looks (`ED_object_rotation_from_view`).
    var objectRotation: simd_float3x3 {
        let ce = cos(elevation), se = sin(elevation)
        let back = SIMD3(ce * sin(azimuth), -ce * cos(azimuth), se)
        return simd_float3x3(right, trueUp, back)
    }
}

public extension ViewportCamera {
    /// Whether the view still stands where it was put. Blender leaves camera
    /// view as soon as you orbit; this is how that is noticed, without the
    /// viewport having to report every drag.
    func stillAt(_ other: ViewportCamera) -> Bool {
        abs(azimuth - other.azimuth) < 1e-5 && abs(elevation - other.elevation) < 1e-5
            && abs(roll - other.roll) < 1e-5
            && abs(distance - other.distance) < 1e-4 && abs(fovY - other.fovY) < 1e-5
            && simd_distance(target, other.target) < 1e-4
            && isOrthographic == other.isOrthographic
    }

    /// The 3D View as a camera Blender can render through.
    var renderCamera: RenderRequest.ViewCamera {
        RenderRequest.ViewCamera(location: eye,
                                 rotation: ObjectAddition.eulerXYZ(objectRotation),
                                 fovY: fovY,
                                 isOrthographic: isOrthographic,
                                 orthoScale: 2 * distance * tan(fovY * 0.5))
    }

    /// Looks through a camera object: the view moves to where it is, faces the
    /// way it faces, and shows what it shows from top to bottom. A viewport
    /// wider than the frame shows more to the sides, as Blender's does around
    /// the camera's border.
    ///
    /// The pivot keeps its distance ahead of the view, so orbiting afterwards
    /// turns around what the camera was pointed at rather than snapping back.
    mutating func look(through object: BKObject) -> Bool {
        guard case .camera(let display)? = object.overlayDisplay else { return false }
        let m = object.modelMatrix
        let back = simd_normalize(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        guard back.x.isFinite, simd_length(back) > 0.5 else { return false }
        // Its rolled cameras too: the view takes the camera's X for its right.
        let x = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        roll = 0
        orient(right: simd_length(x) > 1e-6 ? simd_normalize(x) : uprightRight, back: back)
        fovY = min(max(display.verticalAngle, 0.02), 3.0)
        isOrthographic = display.projection == .orthographic
        if isOrthographic {
            distance = max(display.verticalExtent / 2 / tan(fovY * 0.5), 0.01)
        }
        target = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) - back * distance
        return true
    }
}

public extension OverlayView {
    /// The overlay view for this camera in a viewport `size` points across.
    init(camera: ViewportCamera, size: CGSize) {
        self.init(view: camera.viewMatrix,
                  projection: camera.projectionMatrix(aspect: Float(size.width / max(size.height, 1))),
                  size: size)
    }
}
