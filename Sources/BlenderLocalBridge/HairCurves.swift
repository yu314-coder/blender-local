import Foundation
import Metal
import simd

// The strands of a Curves (hair) object, or of a mesh whose Geometry Nodes grow
// some, as the 3D View draws them. Written only by the mirror
// (`_blenderkit_hair.push`, `bk_sync_hair`).

/// One strand of the table the GPU reads (`struct HairStrand`, Shaders.metal):
/// 8 bytes.
public struct HairStrand: Equatable, Sendable {
    /// Its first point in the points, and how many it has: 2 or more.
    public var first: UInt32
    public var points: UInt16
    /// Workbench's random number for the curve (`integer_noise`), 0 to 2, in
    /// 1/32768ths.
    public var noise: UInt16

    public init(first: UInt32, points: UInt16, noise: UInt16) {
        self.first = first; self.points = points; self.noise = noise
    }
}

/// Bytes kept in whole pages of their own, so a Metal buffer can be made over
/// them with no copy (`makeBuffer(bytesNoCopy:)` takes mapped pages, not
/// malloc's), and the four renderers of a Quad View share the one.
public final class HairPages: @unchecked Sendable {
    public let base: UnsafeMutableRawPointer
    /// The bytes used, and the bytes held: whole pages.
    public let count: Int, capacity: Int

    init?(copying bytes: UnsafeRawBufferPointer) {
        guard let from = bytes.baseAddress, !bytes.isEmpty else { return nil }
        let page = Int(getpagesize())
        let room = (bytes.count + page - 1) / page * page
        guard let made = mmap(nil, room, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              made != MAP_FAILED
        else { return nil }
        memcpy(made, from, bytes.count)
        base = made
        count = bytes.count
        capacity = room
    }

    deinit { munmap(base, capacity) }
}

/// One object's strands. Never changed once made: what a stroke moves is a new
/// one that shares the table, since the GPU may still be reading the old.
public final class HairStrands: @unchecked Sendable {
    /// Render ▸ Curves ▸ Shape: how every engine draws hair.
    public enum Shape: String, Sendable { case strand = "STRAND", strip = "STRIP", cylinder = "CYLINDER" }

    /// `SIMD4<Float>` a point: its place in the object's space, and its radius.
    public let points: HairPages
    /// `HairStrand` a strand, in display order: every beginning of it is
    /// spread evenly over the surface, so drawing fewer strands is drawing
    /// the first of them.
    public let table: HairPages
    /// Sculpt Mode's selection, a byte a point (0 not selected, 255 selected);
    /// nil where all of it is.
    public let selection: HairPages?
    public let pointCount: Int, strandCount: Int
    /// Blender's strands, before the display limit.
    public let total: Int
    /// The bounds of every strand, before the limit, in the object's space.
    public let low: SIMD3<Float>, high: SIMD3<Float>
    /// The mean length of a strand, in the object's space.
    public let length: Float
    public let shape: Shape
    /// Poly curves: straight from point to point.
    public let isStraight: Bool
    /// The points of the strand that has the most.
    public let mostPoints: Int

    fileprivate init(points: HairPages, table: HairPages, selection: HairPages?, record: HairRecord, mostPoints: Int) {
        self.points = points
        self.table = table
        self.selection = selection
        pointCount = points.count / MemoryLayout<SIMD4<Float>>.stride
        strandCount = table.count / MemoryLayout<HairStrand>.stride
        total = record.total
        low = record.bound(record.low)
        high = record.bound(record.high)
        length = record.length ?? 0
        shape = Shape(rawValue: record.shape ?? "") ?? .strand
        isStraight = record.straight ?? false
        self.mostPoints = mostPoints
    }

    /// The point `index`, for picking and tests.
    public func point(_ index: Int) -> SIMD4<Float> {
        points.base.load(fromByteOffset: index * 16, as: SIMD4<Float>.self)
    }

    public func strand(_ index: Int) -> HairStrand {
        table.base.load(fromByteOffset: index * 8, as: HairStrand.self)
    }

    /// The place on the first `strands` strands nearest `tap`, both in points
    /// of a view `size` large with its origin at the top left, and no farther
    /// than `within`. `toClip` takes the object's space to the view.
    public func nearest(to tap: SIMD2<Float>, toClip: simd_float4x4, size: SIMD2<Float>, within: Float,
                        strands: Int? = nil) -> (distance: Float, place: SIMD3<Float>)? {
        guard reaches(tap, toClip: toClip, size: size, within: within) else { return nil }
        let all = points.base.assumingMemoryBound(to: SIMD4<Float>.self)
        let shown = table.base.assumingMemoryBound(to: HairStrand.self)
        var best = within
        var found: SIMD3<Float>?
        for i in 0 ..< min(strands ?? strandCount, strandCount) {
            let s = shown[i]
            var last: (at: SIMD2<Float>, place: SIMD3<Float>)?
            for k in 0 ..< Int(s.points) {
                let p = all[Int(s.first) + k]
                let place = SIMD3(p.x, p.y, p.z)
                let clip = toClip * SIMD4(place, 1)
                guard clip.w > 1e-6 else { last = nil; continue }
                let at = SIMD2((clip.x / clip.w + 1) / 2 * size.x, (1 - clip.y / clip.w) / 2 * size.y)
                if let from = last {
                    let along = at - from.at
                    let span = simd_length_squared(along)
                    let t = span > 1e-12 ? min(1, max(0, simd_dot(tap - from.at, along) / span)) : 0
                    let distance = simd_distance(tap, from.at + along * t)
                    if distance < best {
                        best = distance
                        found = from.place + (place - from.place) * t
                    }
                }
                last = (at, place)
            }
        }
        return found.map { (best, $0) }
    }

    /// Whether the tap is within reach of the bounds as they are drawn. The
    /// bounds of curves are theirs at the points; a bent strand strays a
    /// little past them, which `within` covers.
    private func reaches(_ tap: SIMD2<Float>, toClip: simd_float4x4, size: SIMD2<Float>, within: Float) -> Bool {
        var least = SIMD2<Float>(repeating: .infinity), most = SIMD2<Float>(repeating: -.infinity)
        for corner in corners {
            let clip = toClip * SIMD4(corner, 1)
            // A corner behind the eye: its place says nothing.
            guard clip.w > 1e-6 else { return true }
            let at = SIMD2((clip.x / clip.w + 1) / 2 * size.x, (1 - clip.y / clip.w) / 2 * size.y)
            least = simd_min(least, at)
            most = simd_max(most, at)
        }
        return tap.x >= least.x - within && tap.y >= least.y - within
            && tap.x <= most.x + within && tap.y <= most.y + within
    }

    /// The eight corners of its bounds, in the object's space.
    public var corners: [SIMD3<Float>] {
        (0 ..< 8).map { i in
            SIMD3(i & 1 == 0 ? low.x : high.x, i & 2 == 0 ? low.y : high.y, i & 4 == 0 ? low.z : high.z)
        }
    }
}

/// What the panels say of an object's hair: small, and observed.
public struct HairInfo: Equatable, Sendable {
    /// As Blender evaluated it, and the strands the 3D View was handed.
    public var strands = 0, points = 0, shown = 0
    /// The mesh it grows on, and the UV map it is attached by. Empty for none.
    public var surface = "", uvMap = ""
    /// Its data-block's name; empty for a mesh's own hair.
    public var data = ""

    public init() {}
}

/// The JSON beside the buffers (`_blenderkit_hair.push`).
struct HairRecord: Decodable {
    var kind: String
    var total: Int
    var points: Int?, shown: Int?
    var surface: String?, uv_map: String?, data: String?
    var shape: String?, straight: Bool?
    var low: [Float]?, high: [Float]?
    var length: Float?
    /// "all" selected, "sent" with this record, or "keep" what is there.
    var selection: String?

    func bound(_ values: [Float]?) -> SIMD3<Float> {
        guard let values, values.count == 3, values.allSatisfy(\.isFinite) else { return .zero }
        return SIMD3(values[0], values[1], values[2])
    }

    var info: HairInfo {
        var info = HairInfo()
        info.strands = total
        info.points = points ?? 0
        info.shown = shown ?? 0
        info.surface = surface ?? ""
        info.uvMap = uv_map ?? ""
        info.data = data ?? ""
        return info
    }
}

/// How much hair the 3D View draws of one object.
public enum HairDisplay {
    public struct Limit: Equatable, Sendable {
        public var strands: Int, points: Int
        /// The most samples of a strand (`samples(own:pixels:most:)`).
        public var samples: Int

        public init(strands: Int, points: Int, samples: Int) {
            self.strands = strands; self.points = points; self.samples = samples
        }
    }

    /// By the memory iPadOS gives the app and the GPU: Quick Fur at Medium
    /// (10,000 strands) is never thinned, High (100,000) is on smaller iPads.
    /// Under 2 GB is a 3 GB iPad, about 5 GB an 8 GB one (`CyclesMemory`); 0
    /// is a Mac, where nothing ends an app for its memory. A GPU before
    /// Apple 7 (A14) draws a step less.
    public static func limit(budget: UInt64, apple7: Bool) -> Limit {
        let steps = [Limit(strands: 15_000, points: 500_000, samples: 12),
                     Limit(strands: 30_000, points: 1_000_000, samples: 12),
                     Limit(strands: 60_000, points: 2_000_000, samples: 12),
                     Limit(strands: 100_000, points: 4_000_000, samples: 23)]
        let gb = Double(budget) / 1_073_741_824
        let step = budget == 0 || gb >= 4.5 ? 3 : gb >= 3.2 ? 2 : gb >= 2 ? 1 : 0
        return steps[apple7 ? step : max(0, step - 1)]
    }

    /// This device's. `-hair-limit <strands>` (Debug) stands in for a smaller
    /// one's.
    public static let current: Limit = {
        var most = limit(budget: CyclesMemory.processBudget(),
                         apple7: MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) ?? false)
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-hair-limit"), i + 1 < args.count, let strands = Int(args[i + 1]) {
            most.strands = max(1, strands)
        }
        #endif
        return most
    }()

    /// How many places along a strand of `own` points to draw it at, `pixels`
    /// long on the screen. At its own count each is one of its points, which
    /// frizz and curls need: the farthest a drawn strand strayed from
    /// Blender's curve was 0.75% of its length with frizz at 12 samples, 1.7%
    /// at 16 and 4.4% at 8.
    public static func samples(own: Int, pixels: Float, most: Int) -> Int {
        if pixels < 15 { return min(6, most) }
        if pixels < 25 { return min(8, most) }
        let whole = max(own, 7)
        if pixels > 250, 2 * whole - 1 <= most { return 2 * whole - 1 }
        return min(whole, most)
    }
}

// MARK: - On the object

public extension BKObject {
    /// A Curves object: hair, Blender's newer kind.
    var isHairCurves: Bool { blenderType == "CURVES" }

    /// Installs what `sync_hair` carried: 1 when it was taken, 0 when the
    /// record keeps something neither `previous` — the object of that name on
    /// screen when the pass began — nor this one has, -1 for anything
    /// malformed.
    @discardableResult
    func installHair(record text: String, points: UnsafeRawBufferPointer, strands: UnsafeRawBufferPointer,
                     selection: UnsafeRawBufferPointer, previous: BKObject? = nil) -> Int32 {
        guard let record = try? JSONDecoder().decode(HairRecord.self, from: Data(text.utf8)), record.total >= 0
        else { return -1 }
        let old = (previous ?? self).hair
        switch record.kind {
        case "none":
            setHair(nil, info: record.info)
            return 1
        case "keep":
            guard let old else { return 0 }
            guard points.isEmpty || points.count == old.points.count else { return 0 }
            guard let place = points.isEmpty ? old.points : HairPages(copying: points) else { return -1 }
            let picked: HairPages?
            switch record.selection {
            case "sent":
                guard selection.count == old.pointCount, let sent = HairPages(copying: selection) else { return -1 }
                picked = sent
            case "keep":
                picked = old.selection
            default:
                picked = nil
            }
            if place === old.points, picked === old.selection, record.shape == nil || record.shape == old.shape.rawValue {
                setHair(old, info: record.info, version: previous?.hairVersion)
            } else {
                setHair(HairStrands(points: place, table: old.table, selection: picked, record: record,
                                    mostPoints: old.mostPoints), info: record.info)
            }
            return 1
        case "full":
            let count = points.count / 16
            guard points.count == count * 16, !strands.isEmpty, strands.count % 8 == 0,
                  let most = Self.longest(strands, among: count),
                  let place = HairPages(copying: points), let table = HairPages(copying: strands)
            else { return -1 }
            var picked: HairPages?
            if record.selection == "sent" {
                guard selection.count == count, let sent = HairPages(copying: selection) else { return -1 }
                picked = sent
            }
            setHair(HairStrands(points: place, table: table, selection: picked, record: record, mostPoints: most),
                    info: record.info)
            return 1
        default:
            return -1
        }
    }

    /// The points of the longest strand of a table; nil for one with a strand
    /// of fewer than two, or that reaches past `count`: the shader reads what
    /// the table says without asking.
    private static func longest(_ strands: UnsafeRawBufferPointer, among count: Int) -> Int? {
        var most = 0
        for at in stride(from: 0, to: strands.count, by: 8) {
            let first = Int(strands.loadUnaligned(fromByteOffset: at, as: UInt32.self))
            let points = Int(strands.loadUnaligned(fromByteOffset: at + 4, as: UInt16.self))
            guard points >= 2, first + points <= count else { return nil }
            most = max(most, points)
        }
        return most
    }

    /// The strands and what the panels say of them, each set only when it
    /// changed; `version` is the one the strands had on the object they are
    /// kept from.
    private func setHair(_ strands: HairStrands?, info: HairInfo, version: Int? = nil) {
        if hairInfo != info { hairInfo = info }
        guard hair !== strands else { return }
        hair = strands
        hairVersion = version ?? (hairVersion &+ 1)
    }

    /// The mirror's merge: from the object a pass made onto the one on screen.
    func takeHair(from fresh: BKObject) {
        if hairInfo != fresh.hairInfo { hairInfo = fresh.hairInfo }
        guard hair !== fresh.hair else { return }
        hair = fresh.hair
        hairVersion &+= 1
    }
}
