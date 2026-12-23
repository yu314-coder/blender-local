import Foundation
import Metal
import ObjectiveC
import simd

/// Matches `struct HairUniforms` in Shaders.metal.
struct HairUniforms {
    var viewProjection: simd_float4x4
    var model: simd_float4x4
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var back: SIMD4<Float>
    var eye: SIMD4<Float>
    var colour = SIMD4<Float>.zero
    var size = SIMD4<Float>.zero
    var surface = SIMD4<Float>(0, 0, 1, 0)
    var sculpt = SIMD4<Float>.zero
    var drawn = SIMD4<UInt32>.zero
}

/// The flags of `HairUniforms.drawn.y` (`hair_straight` and the rest).
private struct HairFlags: OptionSet {
    let rawValue: UInt32
    static let straight = HairFlags(rawValue: 1)
    static let flat = HairFlags(rawValue: 2)
    static let picks = HairFlags(rawValue: 4)
    static let seeThrough = HairFlags(rawValue: 8)
    static let cylinder = HairFlags(rawValue: 16)
    static let veil = HairFlags(rawValue: 32)
    static let cage = HairFlags(rawValue: 64)
}

/// One object's strands as a frame draws them.
struct HairItem {
    var hair: HairStrands
    var model: simd_float4x4
    /// What Solid draws a surface with: scene-linear.
    var colour = SIMD3<Float>(repeating: 0.8)
    var roughness: Float = 0.4
    var metallic: Float = 0
    /// Wireframe's colour of the object, as the screen shows it.
    var wire = SIMD3<Float>(repeating: 0.55)
    /// The colour round a selected or hovered object, alpha its strength.
    var outline: SIMD4<Float>?
    /// The object Sculpt Mode is on: what is selected shows.
    var sculpted = false
    /// Viewport Display ▸ In Front.
    var inFront = false
    /// Displays As Wire: Blender draws nothing of such hair but the outline it
    /// has while selected.
    var onlyOutline = false
}

/// Where a frame looks at the strands from.
struct HairView {
    let viewProjection: simd_float4x4
    /// The view's axes in world space; `back` is towards the viewer.
    let right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>
    let eye: SIMD3<Float>
    let isPerspective: Bool
    /// The picture, in pixels, and how many of them make a point.
    let size: SIMD2<Float>
    let pixelsPerPoint: Float
    /// World units under one pixel, for each unit of clip space's w.
    let pixel: Float

    init(view: simd_float4x4, projection: simd_float4x4, size: SIMD2<Float>, pixelsPerPoint: Float) {
        let inverse = view.inverse
        func axis(_ column: SIMD4<Float>) -> SIMD3<Float> { simd_normalize(SIMD3(column.x, column.y, column.z)) }
        viewProjection = projection * view
        right = axis(inverse.columns.0)
        up = axis(inverse.columns.1)
        back = axis(inverse.columns.2)
        eye = SIMD3(inverse.columns.3.x, inverse.columns.3.y, inverse.columns.3.z)
        isPerspective = abs(projection.columns.3.w) < 1e-6
        self.size = simd_max(size, SIMD2(repeating: 1))
        self.pixelsPerPoint = pixelsPerPoint
        pixel = 2 / (max(abs(projection.columns.1.y), 1e-12) * self.size.y)
    }
}

/// How much of an object's strands a frame draws: less of what is small on the
/// screen.
struct HairDetail: Equatable {
    /// The first of the table, and the places along each.
    var strands: Int, samples: Int

    /// The strands drawn would lie this many deep if they were spread evenly
    /// over the object's place on the screen. Past that another one is hidden
    /// by the rest, or lies in a pixel that already has one.
    static let layers: Float = 16

    /// Nil where the object is not in the view.
    ///
    /// The strands follow the size smoothly, so while the view moves they come
    /// and go one at a time and nothing jumps. The places have steps
    /// (`HairDisplay.samples`): a strand of few points may use more places
    /// than the device's limit when few strands are drawn, so that a few long
    /// curves of many points keep their shape.
    init?(_ hair: HairStrands, model: simd_float4x4, view: HairView, limit: HairDisplay.Limit) {
        guard hair.strandCount > 0 else { return nil }
        let toClip = view.viewProjection * model
        var least = SIMD2<Float>(repeating: .infinity), most = SIMD2<Float>(repeating: -.infinity)
        var outside: UInt8 = 0xFF
        var nearest = Float.infinity, middle: Float = 0
        var behind = false
        for corner in hair.corners {
            let clip = toClip * SIMD4(corner, 1)
            // A bent strand strays a little past the bounds of its points.
            let room = abs(clip.w) * 0.1
            outside &= (clip.x + clip.w < -room ? 1 : 0) | (clip.w - clip.x < -room ? 2 : 0)
                | (clip.y + clip.w < -room ? 4 : 0) | (clip.w - clip.y < -room ? 8 : 0)
                | (clip.z < 0 ? 16 : 0)
            nearest = min(nearest, clip.w)
            middle += clip.w / 8
            guard clip.w > 1e-5 else { behind = true; continue }
            let at = SIMD2(clip.x, clip.y) / clip.w * view.size / 2
            least = simd_min(least, at)
            most = simd_max(most, at)
        }
        guard outside == 0 else { return nil }
        let long = hair.length * Self.scale(of: model)
        var pixels = Float.infinity
        strands = hair.strandCount
        if !behind, long.isFinite {
            pixels = long / (view.pixel * nearest)
            let box = simd_max(most - least, SIMD2(repeating: 1))
            let enough = Self.layers * box.x * box.y / max(long / (view.pixel * middle), 1)
            if enough < Float(hair.strandCount) { strands = min(hair.strandCount, max(256, Int(enough.rounded(.up)))) }
        }
        samples = HairDisplay.samples(own: hair.mostPoints, pixels: pixels,
                                      most: max(limit.samples, limit.strands * limit.samples / strands))
    }

    /// What Blender multiplies a radius by: the mean of the object's scales.
    static func scale(of model: simd_float4x4) -> Float {
        func squared(_ c: SIMD4<Float>) -> Float { simd_length_squared(SIMD3(c.x, c.y, c.z)) }
        return ((squared(model.columns.0) + squared(model.columns.1) + squared(model.columns.2)) / 3).squareRoot()
    }
}

/// The Metal buffers over one object's strands: its own pages, with no copy of
/// them, made the first time a view draws them. The four views of a Quad View
/// share them, and strands a stroke moved share the table with those before.
///
/// They go with the strands (`HairStrands` holds them): the pages stay until
/// the GPU has drawn the last frame that reads them.
final class HairBuffers {
    let points: MTLBuffer, table: MTLBuffer, selection: MTLBuffer?
    private let held: [Pages]

    /// One buffer, which keeps its pages.
    private final class Pages {
        let buffer: MTLBuffer

        init?(_ pages: HairPages, device: MTLDevice) {
            guard let made = device.makeBuffer(bytesNoCopy: pages.base, length: pages.capacity,
                                               options: .storageModeShared,
                                               deallocator: { _, _ in withExtendedLifetime(pages) {} })
            else { return nil }
            buffer = made
        }
    }

    /// The buffer over some pages while anything holds it. Weak: the buffer
    /// keeps the pages, so the pages must not keep the buffer.
    private final class Shared { weak var pages: Pages? }

    private static var strandsKey: UInt8 = 0, pagesKey: UInt8 = 0

    private init?(_ hair: HairStrands, device: MTLDevice) {
        func over(_ pages: HairPages) -> Pages? {
            if let shared = objc_getAssociatedObject(pages, &Self.pagesKey) as? Shared, let made = shared.pages {
                return made
            }
            guard let made = Pages(pages, device: device) else { return nil }
            let shared = Shared()
            shared.pages = made
            objc_setAssociatedObject(pages, &Self.pagesKey, shared, .OBJC_ASSOCIATION_RETAIN)
            return made
        }
        guard let points = over(hair.points), let table = over(hair.table) else { return nil }
        self.points = points.buffer
        self.table = table.buffer
        var held = [points, table]
        if let pages = hair.selection {
            guard let picked = over(pages) else { return nil }
            selection = picked.buffer
            held.append(picked)
        } else {
            selection = nil
        }
        self.held = held
    }

    /// Nil when Metal makes none: the object's strands are then not drawn.
    static func over(_ hair: HairStrands, device: MTLDevice) -> HairBuffers? {
        if let made = objc_getAssociatedObject(hair, &strandsKey) as? HairBuffers, made.points.device === device {
            return made
        }
        guard let made = HairBuffers(hair, device: device) else { return nil }
        objc_setAssociatedObject(hair, &strandsKey, made, .OBJC_ASSOCIATION_RETAIN)
        return made
    }
}

/// Draws the strands of Curves objects, and of meshes whose Geometry Nodes
/// grow some.
///
/// A pass of its own beside the renderer, as Grease Pencil's is. Its pipelines
/// are made the first time each is needed; one that does not build costs that
/// one way of drawing and nothing else. Nothing here is done per strand: a
/// frame sets one block of uniforms for an object and draws its strands as
/// instances.
final class HairPass {
    /// How the 3D View shows its surfaces.
    enum Style { case wireframe, solid, xray, preview, rendered }

    /// The pipelines: `Xray` and `ribbon` mix with the picture themselves,
    /// `Blend` lays the overlays of Sculpt Mode on it, `Mark` writes alpha
    /// (and depth) alone.
    private enum Kind {
        case strand, strandXray, strandBlend, strandMark
        case ribbon, ribbonBlend, ribbonMark
        case preview, rim, restore
    }

    /// Blender's X-Ray draws hair at 0.3 of a surface's alpha, which is 0.4.
    static let xrayAlpha: Float = 0.12
    /// Viewport Overlays ▸ Sculpt ▸ Selection and Curves Cage, as a new 3D
    /// View has them.
    static let selectionOpacity: Float = 0.75, cageOpacity: Float = 0.5
    /// The most strands of an object that get an outline: beside this many the
    /// rest add nothing to it.
    static let outlined = 20_000

    /// What the passes since `beginFrame` asked the GPU for.
    struct Cost: Equatable {
        var strands = 0, vertices = 0, outlineVertices = 0
    }
    private(set) var cost = Cost()
    #if DEBUG
    var reported = Cost()
    #endif

    private let device: MTLDevice
    private let library: MTLLibrary
    private var pipelines: [Kind: MTLRenderPipelineState] = [:]
    private var failed: Set<Kind> = []
    /// `write` draws surfaces, `test` the see-through, `over` what lies on a
    /// surface drawn before, `all` everywhere.
    private let write: MTLDepthStencilState, test: MTLDepthStencilState
    private let over: MTLDepthStencilState, all: MTLDepthStencilState

    init?(device: MTLDevice, library: MTLLibrary? = nil) {
        guard let library = library ?? device.makeDefaultLibrary() else { return nil }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let write = depth(.less, writes: true), let test = depth(.less, writes: false),
              let over = depth(.lessEqual, writes: false), let all = depth(.always, writes: false)
        else { return nil }
        self.device = device
        self.library = library
        self.write = write
        self.test = test
        self.over = over
        self.all = all
    }

    func beginFrame() { cost = Cost() }

    private func pipeline(_ kind: Kind) -> MTLRenderPipelineState? {
        if let made = pipelines[kind] { return made }
        guard !failed.contains(kind) else { return nil }
        let d = MTLRenderPipelineDescriptor()
        let vertex: String, fragment: String
        switch kind {
        case .strand, .strandBlend, .strandMark: (vertex, fragment) = ("hair_strand_vertex", "hair_strand_fragment")
        case .strandXray: (vertex, fragment) = ("hair_strand_vertex", "hair_strand_xray_fragment")
        case .ribbon: (vertex, fragment) = ("hair_ribbon_vertex", "hair_ribbon_fragment")
        case .ribbonBlend, .ribbonMark: (vertex, fragment) = ("hair_ribbon_vertex", "hair_ribbon_flat_fragment")
        case .preview: (vertex, fragment) = ("hair_preview_vertex", "pbr_fragment")
        case .rim: (vertex, fragment) = ("hair_ribbon_vertex", "hair_rim_fragment")
        case .restore: (vertex, fragment) = ("hair_restore_vertex", "hair_restore_fragment")
        }
        d.vertexFunction = library.makeFunction(name: vertex)
        d.fragmentFunction = library.makeFunction(name: fragment)
        d.depthAttachmentPixelFormat = .depth32Float
        let target = d.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        switch kind {
        case .strandBlend, .ribbonBlend:
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .sourceAlpha
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .strandMark, .ribbonMark, .restore:
            target.writeMask = .alpha
        default:
            break
        }
        do {
            guard d.vertexFunction != nil, d.fragmentFunction != nil else { throw HairError.missing(vertex, fragment) }
            let made = try device.makeRenderPipelineState(descriptor: d)
            pipelines[kind] = made
            return made
        } catch {
            failed.insert(kind)
            print("[Blender Local] the hair pipeline \(kind) did not build: \(error)")
            return nil
        }
    }

    private enum HairError: Error { case missing(String, String) }

    /// How `style` draws strands of a shape: with lines, or with ribbons at
    /// least so many pixels wide to each side.
    private func look(_ shape: HairStrands.Shape, _ style: Style) -> (kind: Kind, ribbon: Bool, least: Float) {
        switch style {
        case .wireframe: return (.strand, false, 0.5)
        case .solid: return shape == .strand ? (.strand, false, 0.5) : (.ribbon, true, 0.5)
        case .xray: return shape == .strand ? (.strandXray, false, 0.5) : (.ribbon, true, 0.5)
        case .preview: return (.preview, true, 1)
        case .rendered: return (.ribbonMark, true, 0.625)
        }
    }

    /// The strands. A strand of an object that gets an outline leaves alpha 0
    /// behind it, which `drawOver` needs, except in X-Ray.
    ///
    /// `bindSurface` binds what `pbr_fragment` reads for an item, in Material
    /// Preview; its alpha is 0 there for one with an outline.
    func drawStrands(_ items: [HairItem], style: Style, view: HairView, encoder: MTLRenderCommandEncoder,
                     limit: HairDisplay.Limit = HairDisplay.current, bindSurface: (Int) -> Void = { _ in }) {
        for (index, item) in items.enumerated() where !item.onlyOutline {
            guard let detail = HairDetail(item.hair, model: item.model, view: view, limit: limit) else { continue }
            let look = look(item.hair.shape, style)
            var u = uniforms(item, detail, view, least: look.least)
            var flags = flags(item)
            let solid = SIMD4(item.colour, item.outline == nil ? 1 : 0)
            switch style {
            case .wireframe:
                flags.insert(.flat)
                u.colour = SIMD4(item.wire, 1)
            case .solid:
                u.colour = solid
            case .xray:
                // Fewer strands let as much through as all of them would.
                let share = Float(item.hair.strandCount) / Float(detail.strands)
                u.colour = SIMD4(item.colour, 1 - pow(1 - Self.xrayAlpha, share))
                flags.insert(.seeThrough)
            case .preview:
                bindSurface(index)
            case .rendered:
                flags.insert(.flat)
                u.colour = solid
            }
            if item.sculpted, style == .solid || style == .xray {
                u.sculpt.x = Self.selectionOpacity
                if !look.ribbon { u.sculpt.y = Self.cageOpacity }
            }
            guard draw(item, detail, look.kind, ribbon: look.ribbon, &u, flags, encoder,
                       depth: style == .wireframe || style == .xray ? test : write)
            else { continue }
            cost.strands += detail.strands
            cost.vertices += detail.samples * detail.strands * (look.ribbon ? 2 : 1)
        }
    }

    /// What lies over the strands, once every object's are drawn: Sculpt
    /// Mode's selection where the strands do not show it themselves, and the
    /// outlines.
    ///
    /// An outline is drawn only where no strand of an outlined object is, so
    /// it runs round the hair and through its gaps, as Blender's does, and
    /// not across it. The strands' alpha says where they are.
    func drawOver(_ items: [HairItem], style: Style, view: HairView, encoder: MTLRenderCommandEncoder,
                  limit: HairDisplay.Limit = HairDisplay.current) {
        guard style != .wireframe else { return }
        for item in items where item.sculpted {
            guard let detail = HairDetail(item.hair, model: item.model, view: view, limit: limit) else { continue }
            let look = look(item.hair.shape, style)
            guard look.ribbon else { continue }
            var u = uniforms(item, detail, view, least: look.least)
            if style == .preview || style == .rendered, item.hair.selection != nil {
                u.size.w = view.pixel * 0.5
                u.sculpt.x = Self.selectionOpacity
                draw(item, detail, .ribbonBlend, ribbon: true, &u, flags(item).union(.veil), encoder, depth: over)
            }
            u.size.w = view.pixel * 1.5
            u.sculpt.y = Self.cageOpacity
            draw(item, detail, .strandBlend, ribbon: false, &u, flags(item).union(.cage), encoder, depth: over)
        }

        let outlined = items.filter { $0.outline != nil }
        guard !outlined.isEmpty, pipeline(.rim) != nil, let restore = pipeline(.restore) else { return }
        var details = [HairDetail?]()
        for item in outlined {
            let detail = HairDetail(item.hair, model: item.model, view: view, limit: limit)
            details.append(detail)
            guard style == .xray || item.onlyOutline, let detail else { continue }
            let look = look(item.hair.shape, style)
            var u = uniforms(item, detail, view, least: look.least)
            u.size.w = view.pixel * 0.5
            draw(item, detail, look.ribbon ? .ribbonMark : .strandMark, ribbon: look.ribbon, &u,
                 flags(item).union(.flat), encoder, depth: over)
        }
        // Whole outlines before a hovered object's faint one: where two meet
        // the first drawn stays.
        for whole in [true, false] {
            for (item, detail) in zip(outlined, details) {
                guard let colour = item.outline, (colour.w >= 1) == whole, var detail else { continue }
                detail.strands = min(detail.strands, Self.outlined)
                var u = uniforms(item, detail, view, least: look(item.hair.shape, style).least)
                u.colour = colour
                u.size.z = view.pixel * view.pixelsPerPoint
                // The skin the strands grow from would hide half of it.
                u.size.w = u.size.z * 2
                draw(item, detail, .rim, ribbon: true, &u, flags(item), encoder, depth: test)
                cost.outlineVertices += detail.samples * detail.strands * 2
            }
        }
        encoder.setRenderPipelineState(restore)
        encoder.setDepthStencilState(all)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func flags(_ item: HairItem) -> HairFlags {
        var flags: HairFlags = []
        if item.hair.isStraight { flags.insert(.straight) }
        if item.hair.shape == .cylinder { flags.insert(.cylinder) }
        if item.sculpted, item.hair.selection != nil { flags.insert(.picks) }
        return flags
    }

    private func uniforms(_ item: HairItem, _ detail: HairDetail, _ view: HairView, least: Float) -> HairUniforms {
        var u = HairUniforms(viewProjection: view.viewProjection, model: item.model,
                             right: SIMD4(view.right, 0), up: SIMD4(view.up, 0), back: SIMD4(view.back, 0),
                             eye: view.isPerspective ? SIMD4(view.eye, 0) : SIMD4(view.back, 1))
        u.size.x = HairDetail.scale(of: item.model)
        u.size.y = view.pixel * least
        // Blender hands the light the root of it, in 8 bits.
        u.surface = SIMD4((max(item.roughness, 0).squareRoot() * 255).rounded() / 255, item.metallic,
                          item.inFront ? 0.001 : 1, 0)
        u.drawn.x = UInt32(detail.samples)
        return u
    }

    @discardableResult
    private func draw(_ item: HairItem, _ detail: HairDetail, _ kind: Kind, ribbon: Bool, _ u: inout HairUniforms,
                      _ flags: HairFlags, _ encoder: MTLRenderCommandEncoder, depth: MTLDepthStencilState) -> Bool {
        guard let state = pipeline(kind), let buffers = HairBuffers.over(item.hair, device: device) else { return false }
        u.drawn.y = flags.rawValue
        encoder.setRenderPipelineState(state)
        encoder.setDepthStencilState(depth)
        // The ribbons are made facing the viewer, in world space: an object
        // turned inside out by its scale does not turn them.
        encoder.setCullMode(.none)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBuffer(buffers.points, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<HairUniforms>.stride, index: 1)
        encoder.setVertexBuffer(buffers.table, offset: 0, index: 2)
        // Declared by every stage; read only under `picks`.
        encoder.setVertexBuffer(buffers.selection ?? buffers.table, offset: 0, index: 3)
        if kind != .preview { encoder.setFragmentBytes(&u, length: MemoryLayout<HairUniforms>.stride, index: 1) }
        encoder.drawPrimitives(type: ribbon ? .triangleStrip : .lineStrip, vertexStart: 0,
                               vertexCount: detail.samples * (ribbon ? 2 : 1), instanceCount: detail.strands)
        return true
    }
}
