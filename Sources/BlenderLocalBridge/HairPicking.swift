import CoreGraphics
import Foundation
import simd

// Taking hair by its strands: under a tap (`HairStrands.hit`), and inside a
// region Box, Circle or Lasso Select sweeps (`HairStrands.touched`). A strand
// is a line, and most of a hair object's bounds is the space between them.

/// Where a tap meets an object's strands.
public struct HairHit: Equatable, Sendable {
    /// How far the strand is from the tap, in points of the view, and how far
    /// in front of the eye, in world units.
    public var distance: Float, depth: Float

    public init(distance: Float, depth: Float) {
        self.distance = distance
        self.depth = depth
    }

    /// A fingertip does not aim closer than this many points, so of strands
    /// about as near to it the one in front is taken.
    static let aim: Float = 4

    /// Whether a tap takes this one rather than `other`.
    public func isBetter(than other: HairHit) -> Bool {
        let ring = (distance / Self.aim).rounded(.down), theirs = (other.distance / Self.aim).rounded(.down)
        return ring == theirs ? depth < other.depth : ring < theirs
    }
}

/// How a view shows one object's strands: what picking needs of a camera.
public struct HairAim {
    /// Takes the object's space to the view's clip space.
    let toClip: simd_float4x4
    /// Its product with a point of the object's space (w 1) is how far in
    /// front of the eye the point is.
    let depth: SIMD4<Float>
    /// The view, in points, its origin at the top left.
    let size: SIMD2<Float>
    /// Points of the view for a world unit at a distance of 1.
    let pointsPerUnit: Float
    let isPerspective: Bool
    /// World units for a unit of the object's space.
    let scale: Float

    public init(view: OverlayView, model: simd_float4x4) {
        toClip = view.viewProjection * model
        let ahead = -view.back
        depth = SIMD4(simd_dot(ahead, model.columns.0.xyz), simd_dot(ahead, model.columns.1.xyz),
                      simd_dot(ahead, model.columns.2.xyz), simd_dot(ahead, model.columns.3.xyz - view.eye))
        size = SIMD2(Float(view.size.width), Float(view.size.height))
        // Up the view: the length of clip y for a world unit across it.
        let m = view.viewProjection
        pointsPerUnit = simd_length(SIMD3(m.columns.0.y, m.columns.1.y, m.columns.2.y)) * size.y / 2
        isPerspective = view.isPerspective
        let lengths = SIMD3(simd_length_squared(model.columns.0.xyz), simd_length_squared(model.columns.1.xyz),
                            simd_length_squared(model.columns.2.xyz))
        scale = (lengths.sum() / 3).squareRoot()
    }

    /// Points of the view for a world unit that far in front of the eye.
    func points(at depth: Float) -> Float { isPerspective ? pointsPerUnit / max(depth, 1e-6) : pointsPerUnit }

    /// Where a point of the object's space is in the view; nil behind the eye.
    @inline(__always)
    func place(_ p: SIMD4<Float>) -> SIMD2<Float>? {
        let clip = toClip * SIMD4(p.x, p.y, p.z, 1)
        guard clip.w > 1e-6 else { return nil }
        return SIMD2((clip.x / clip.w + 1) / 2 * size.x, (1 - clip.y / clip.w) / 2 * size.y)
    }

    @inline(__always)
    func distance(_ p: SIMD4<Float>) -> Float { simd_dot(depth, SIMD4(p.x, p.y, p.z, 1)) }
}

public extension HairStrands {
    /// The strand a tap takes of the first `strands`: within `reach` points of
    /// it, and not hidden by a surface `wall` in front of the eye; of several
    /// the nearest to the tap, and of those as near as one can aim the nearest
    /// to the eye.
    ///
    /// A strand beside the tap may lie a little deeper than the surface under
    /// it and still be seen, on a surface that slopes away: it may be deeper
    /// by the reach, and on the surface it grows on (`rooted`) by a quarter of
    /// a strand's length.
    ///
    /// `ribbons` says the strands are drawn as wide as their radius; a tap on
    /// one is then on it, however far its middle is.
    func hit(at tap: SIMD2<Float>, aim: HairAim, reach: Float, wall: Float = .infinity, rooted: Bool = false,
             ribbons: Bool = false, strands: Int? = nil) -> HairHit? {
        guard reaches(tap, aim: aim, within: reach, ribbons: ribbons) else { return nil }
        let beside = wall.isFinite ? reach / aim.points(at: wall) : 0
        let deepest = wall + (rooted ? max(beside, length * aim.scale / 4) : beside)
        let all = points.base.assumingMemoryBound(to: SIMD4<Float>.self)
        let shown = table.base.assumingMemoryBound(to: HairStrand.self)
        var best: HairHit?
        for i in 0 ..< min(strands ?? strandCount, strandCount) {
            let s = shown[i]
            var last: (at: SIMD2<Float>, point: SIMD4<Float>)?
            for k in 0 ..< Int(s.points) {
                let p = all[Int(s.first) + k]
                guard let at = aim.place(p) else { last = nil; continue }
                if let from = last {
                    let along = at - from.at
                    let span = simd_length_squared(along)
                    let t = span > 1e-12 ? min(1, max(0, simd_dot(tap - from.at, along) / span)) : 0
                    var distance = simd_distance(tap, from.at + along * t)
                    // Far from every ribbon's edge too: most of them.
                    if distance <= reach || ribbons {
                        let place = from.point + (p - from.point) * t
                        let depth = aim.distance(place)
                        if ribbons { distance = max(0, distance - place.w * aim.scale * aim.points(at: depth)) }
                        if distance <= reach, depth <= deepest {
                            let hit = HairHit(distance: distance, depth: depth)
                            if best.map(hit.isBetter) ?? true { best = hit }
                        }
                    }
                }
                last = (at, p)
            }
        }
        return best
    }

    /// Whether the tap is within reach of the bounds as they are drawn.
    private func reaches(_ tap: SIMD2<Float>, aim: HairAim, within: Float, ribbons: Bool) -> Bool {
        guard let box = drawn(aim) else { return true }
        // A ribbon as wide as the bounds are across: nothing is wider.
        let room = within + (ribbons ? simd_reduce_max(box.high - box.low) / 2 : 0)
        return tap.x >= box.low.x - room && tap.y >= box.low.y - room
            && tap.x <= box.high.x + room && tap.y <= box.high.y + room
    }

    /// The bounds as the view shows them, in points; nil where a corner is
    /// behind the eye, whose place says nothing.
    private func drawn(_ aim: HairAim) -> (low: SIMD2<Float>, high: SIMD2<Float>)? {
        var least = SIMD2<Float>(repeating: .infinity), most = SIMD2<Float>(repeating: -.infinity)
        for corner in corners {
            guard let at = aim.place(SIMD4(corner, 0)) else { return nil }
            least = simd_min(least, at)
            most = simd_max(most, at)
        }
        return (least, most)
    }

    /// Whether the region covers any part of the strands, looking at about
    /// `most` of their points: fewer along a strand before fewer strands, and
    /// always its root and its tip.
    func touched(by region: SelectionRegion, aim: HairAim, most: Int = 20_000) -> Bool {
        let bounds = region.bounds
        guard region.isUsable, !bounds.isNull else { return false }
        let low = SIMD2(Float(bounds.minX), Float(bounds.minY)), high = SIMD2(Float(bounds.maxX), Float(bounds.maxY))
        if let box = drawn(aim), box.high.x < low.x - 2 || box.high.y < low.y - 2
            || box.low.x > high.x + 2 || box.low.y > high.y + 2 { return false }
        let places = max(4, most / max(strandCount, 1))
        let all = points.base.assumingMemoryBound(to: SIMD4<Float>.self)
        let shown = table.base.assumingMemoryBound(to: HairStrand.self)
        var left = most
        for i in 0 ..< strandCount {
            guard left > 0 else { return false }
            let s = shown[i]
            let segments = min(Int(s.points), places) - 1
            left -= segments + 1
            var last: SIMD2<Float>?
            for k in 0 ... segments {
                let p = all[Int(s.first) + k * (Int(s.points) - 1) / segments]
                guard let at = aim.place(p) else { last = nil; continue }
                if let from = last {
                    let least = simd_min(from, at), farthest = simd_max(from, at)
                    if farthest.x >= low.x, farthest.y >= low.y, least.x <= high.x, least.y <= high.y,
                       region.touches(CGPoint(x: CGFloat(from.x), y: CGFloat(from.y)),
                                      CGPoint(x: CGFloat(at.x), y: CGFloat(at.y))) {
                        return true
                    }
                }
                last = at
            }
        }
        return false
    }
}

public extension RegionSelect {
    /// The objects a region selects, hair by its strands: a box takes a hair
    /// object when any strand is in it, not when only its bounds are, and a
    /// circle or a lasso when it covers a strand or the origin. An object that
    /// also has a surface is taken by that as any other is. In the objects'
    /// order.
    static func objects(in region: SelectionRegion, of objects: [BKObject], view: OverlayView) -> [String] {
        let bySurface = objects.filter { $0.hair == nil || !$0.mesh.indices.isEmpty }.map {
            (name: $0.name, origin: $0.modelMatrix.columns.3.xyz, bounds: $0.surfaceBounds, visible: $0.visible)
        }
        var taken = Set(self.objects(in: region, objects: bySurface, viewProjection: view.viewProjection,
                                     size: view.size))
        for object in objects where object.visible && !taken.contains(object.name) {
            guard let hair = object.hair else { continue }
            if hair.touched(by: region, aim: HairAim(view: view, model: object.modelMatrix)) {
                taken.insert(object.name)
            } else if case .box = region {
                continue
            } else if let origin = view.project(object.modelMatrix.columns.3.xyz), inView(origin, view.size),
                      region.contains(origin) {
                taken.insert(object.name)
            }
        }
        return objects.map(\.name).filter(taken.contains)
    }
}

public extension BKObject {
    /// The edges of the box round its strands, in world space: what Display As
    /// Bounds draws of hair. Nil for an object without any.
    var hairBox: [(SIMD3<Float>, SIMD3<Float>)]? {
        guard let hair, hair.strandCount > 0 else { return nil }
        let model = modelMatrix
        let corners = hair.corners.map { (model * SIMD4($0, 1)).xyz }
        // Two corners share an edge when their numbers differ in one bit.
        return (0 ..< 8).flatMap { a in
            [1, 2, 4].filter { a & $0 == 0 }.map { (corners[a], corners[a | $0]) }
        }
    }

    /// The nearest edge of that box to a tap, no deeper than `wall`.
    func hitHairBox(at tap: SIMD2<Float>, view: OverlayView, reach: Float, wall: Float = .infinity) -> HairHit? {
        let point = CGPoint(x: CGFloat(tap.x), y: CGFloat(tap.y))
        var best: HairHit?
        for (a, b) in hairBox ?? [] {
            guard let edge = view.projectSegment(a, b) else { continue }
            let (distance, along) = ObjectOverlayPicking.closest(point, edge.start, edge.end)
            // How far along it is in the world: the far half looks shorter.
            let t = Float(along) * edge.wa / (edge.wb + Float(along) * (edge.wa - edge.wb))
            let depth = view.distance(edge.a + (edge.b - edge.a) * t)
            let hit = HairHit(distance: Float(distance), depth: depth)
            if hit.distance <= reach, depth <= wall, best.map(hit.isBetter) ?? true { best = hit }
        }
        return best
    }
}

extension BKObject {
    /// The world bounds of its surface alone, where strands grow on it too.
    var surfaceBounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard hair != nil, !mesh.vertices.isEmpty else { return worldBounds }
        let model = modelMatrix
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        for vertex in mesh.vertices {
            let p = (model * SIMD4(vertex.position, 1)).xyz
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        return (low, high)
    }
}
