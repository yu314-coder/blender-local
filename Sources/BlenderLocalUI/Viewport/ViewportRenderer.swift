import Foundation
import Metal
import MetalKit
import simd

/// Matches `struct Uniforms` in Shaders.metal. Every member is 16-byte aligned,
/// so the Swift and MSL layouts agree without explicit padding.
struct Uniforms {
    var viewProjection: simd_float4x4
    var model: simd_float4x4
    var normalMatrix: simd_float4x4
    var baseColor: SIMD4<Float>
    var params: SIMD4<Float>
}

/// Matches `struct PBRUniforms` in Shaders.metal.
struct PBRUniforms {
    var viewProjection: simd_float4x4
    var model: simd_float4x4
    var normalMatrix: simd_float4x4
    var baseColor: SIMD4<Float>
    var emission: SIMD4<Float>
    var params: SIMD4<Float>
    var cameraPos: SIMD4<Float>
}

/// Matches `struct VolumeUniforms` in Shaders.metal.
struct VolumeUniforms {
    var inverseModel: simd_float4x4 = matrix_identity_float4x4
    var boundsMin: SIMD4<Float> = .zero
    var invSize: SIMD4<Float> = .zero
}

/// Matches `struct GridIn`.
struct GridVertex {
    var position: SIMD3<Float>
    var color: SIMD4<Float>
}

/// Draws the 3D viewport in Blender's Solid shading mode.
///
/// Order matters: the grid goes down first without writing depth, then the
/// selection outlines, then the shaded surfaces on top — which is how the
/// inverted hull ends up visible only around each silhouette.
final class ViewportRenderer: NSObject, MTKViewDelegate {

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var meshPipeline: MTLRenderPipelineState!
    /// Same shader, alpha-blended, for Blender's X-Ray.
    private var meshXrayPipeline: MTLRenderPipelineState!
    private var outlinePipeline: MTLRenderPipelineState!
    private var gridPipeline: MTLRenderPipelineState!
    /// Edit-mode vertex dots.
    private var pointPipeline: MTLRenderPipelineState!
    /// Material Preview's metallic/roughness shading.
    private var pbrPipeline: MTLRenderPipelineState!
    /// Per-vertex colour, for Vertex Paint and Weight Paint.
    private var attributePipeline: MTLRenderPipelineState!
    /// The same four, for a mesh Blender shades by its faces' or its
    /// corners' normals (`MeshData.shadingDomain`), drawn corner by corner.
    private var meshShadedPipeline: MTLRenderPipelineState!
    private var meshShadedXrayPipeline: MTLRenderPipelineState!
    private var pbrShadedPipeline: MTLRenderPipelineState!
    private var attributeShadedPipeline: MTLRenderPipelineState!
    private var depthState: MTLDepthStencilState!
    private var gridDepthState: MTLDepthStencilState!
    /// Always passes and never writes: for overlays that must stay on top.
    private var overlayDepthState: MTLDepthStencilState!
    /// Passes at equal depth, for geometry drawn exactly on top of geometry
    /// already in the buffer — a `.less` test rejects a coplanar overlay
    /// outright, which is why the selected-face fill drew nothing at first.
    private var coplanarDepthState: MTLDepthStencilState!

    private var gridBuffer: MTLBuffer?
    private var gridVertexCount = 0

    /// Scratch buffers for overlay geometry that is rebuilt every frame.
    ///
    /// `setVertexBytes` is capped at 4 KB. The transform gizmo is well past
    /// that — the rotate rings alone come to 48 KB — and exceeding the cap is
    /// undefined: the simulator tolerated it and the device did not, which is
    /// why selecting Move, Rotate or Scale crashed on hardware while every
    /// simulator sweep passed.
    ///
    /// Three buffers in rotation, because the GPU may still be reading last
    /// frame's while this frame is being written.
    private var overlayBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var overlayCapacities = [0, 0, 0]
    private var overlaySlot = 0

    /// Vertex buffers a sculpt chunk replaced, still perhaps being drawn, and
    /// those the GPU is done with (`recycleVertexBuffers`).
    private var retiredVertexBuffers: [(BKObject.ID, MTLBuffer)] = []
    private var spareVertexBuffers: [(BKObject.ID, MTLBuffer)] = []
    private var lastVertexMove: CFTimeInterval = 0

    private struct MeshBuffers {
        var vertex: MTLBuffer
        /// Nil for a mesh with no faces — a wire circle, an unfilled curve —
        /// which is drawn by its edges alone (`drawWires`).
        var index: MTLBuffer?
        var count: Int
        /// Blender's face or corner normals (`MeshData.shadingNormals`), and
        /// which (`shadingDomain`); nil for a mesh Blender shades by its
        /// vertex normals, drawn indexed as before.
        var shading: MTLBuffer?
        var shadingDomain: UInt32
        var edges: MTLBuffer?
        var edgeCount: Int
        /// Only the edges Blender has, for edit mode's wireframe.
        var realEdges: MTLBuffer?
        var realEdgeCount: Int
        /// Blender's seam edges, two vertex indices each, drawn in edit mode.
        var seams: MTLBuffer?
        var seamCount: Int
        /// The vertices edit mode gives a dot, when Blender has hidden some;
        /// nil means all of them.
        var shownVertices: MTLBuffer?
        var shownVertexCount: Int
        var hiddenVertexCount: Int
        var version: Int
        /// `BKObject.topologyVersion` when these were made.
        var topology: Int
    }

    /// Keyed by object, not by primitive kind: a modifier stack makes each
    /// object's mesh its own, and `meshVersion` tells us when to re-upload.
    private var meshCache: [UUID: MeshBuffers] = [:]
    /// Edit mode's overlay buffers for an object whose cage is not the mesh
    /// drawn — the simulator's, under a Swift modifier stack (`editCage`).
    private var cageCache: [UUID: MeshBuffers] = [:]
    private var resultCache: [UUID: MeshBuffers] = [:]
    /// Painted textures, re-uploaded when the image's version changes.
    private var textureCache: [UUID: (texture: MTLTexture, version: Int)] = [:]
    /// Material patterns on the GPU, by their key (`MaterialVolumes`).
    private var volumeTextures: [String: MTLTexture] = [:]
    /// Each object's bounding box in its own space, for Generated coordinates.
    private var boundsCache: [UUID: (version: Int, min: SIMD3<Float>, size: SIMD3<Float>)] = [:]
    private var attributeCache: [UUID: (buffer: MTLBuffer, version: Int)] = [:]
    private var maskCache: [UUID: (buffer: MTLBuffer, version: Int)] = [:]
    /// Each object's face-set colours, one per triangle (`BKObject.sculptTints`).
    private var tintCache: [UUID: (buffer: MTLBuffer, version: Int)] = [:]

    private func tintBuffer(for obj: BKObject) -> MTLBuffer? {
        guard let tints = obj.drawnSculptTints else { return nil }
        let version = obj.sculptMaskVersion &* 31 &+ obj.topologyVersion
        if let cached = tintCache[obj.id], cached.version == version { return cached.buffer }
        guard let buffer = device.makeBuffer(bytes: tints, length: MemoryLayout<Float>.stride * tints.count,
                                             options: .storageModeShared) else { return nil }
        tintCache[obj.id] = (buffer, version)
        return buffer
    }
    private(set) var linearSampler: MTLSamplerState!
    private var environmentSampler: MTLSamplerState!
    /// Texture Paint's images and the per-corner UVs they are drawn through.
    private lazy var texturePaint = TexturePaintRenderer(device: device)

    /// Blender's grid extends 1 km; matching that would fade to nothing on a
    /// tablet, so it is sized to a comfortable working area.
    private let gridExtent: Float = 20

    var scene: BKScene
    var camera: ViewportCamera
    /// Draw Mode's stroke under the finger, before Blender has it
    /// (GreasePencilPass.swift); set by the 3D View's coordinator, so no
    /// SwiftUI view redraws for it.
    var gpLiveStroke = GPLiveStroke()
    var shading: ViewportShading = .solid {
        didSet {
            // The patterns' textures are Material Preview's alone.
            if shading != .material, !volumeTextures.isEmpty { volumeTextures = [:] }
            // Blender's picture is Rendered's alone (RenderedPass.swift).
            if oldValue == .rendered, shading != .rendered { leaveRendered() }
        }
    }
    /// Where Rendered shading's picture comes from: Blender, through the
    /// bridge. Nil in the simulator's stand-in, which has no render engine;
    /// Rendered then draws as Solid.
    var renderedSource: RenderedSource?
    var options = ViewportOptions()
    /// Which transform gizmo to draw, or nil for none. Set from the active
    /// toolbar tool.
    var gizmoMode: TransformGizmo.Mode?
    /// The handle under the finger or hovering Pencil, drawn in white.
    var gizmoHighlight: TransformGizmo.Handle?
    /// A second gizmo drawn with the first (Sculpt Mode's Transform tool), and
    /// whether the highlighted handle is its.
    var gizmoSecondMode: TransformGizmo.Mode?
    var gizmoHighlightSecond = false
    /// The highlighted handle is one of the Transform tool's scale boxes.
    var gizmoHighlightBoxes = false
    /// The view's size in points. `drawableSize` is in pixels, and the gizmo
    /// must be sized in the same units the touch handlers hit-test in or the
    /// handles land where they are not drawn.
    ///
    /// Read from the view at the top of every `draw`, not pushed in from
    /// SwiftUI: `updateUIView` can run before the view has been laid out, and
    /// when it does not run again the value stays (0, 0). A zero height made
    /// the gizmo about 700 metres across — built, drawn, and entirely outside
    /// the frame, which looked exactly like a gizmo that was never drawn.
    private(set) var pointSize: CGSize = .zero
    #if DEBUG
    /// What the last frame cleared to and its width in pixels, which a DEBUG
    /// capture repeats (`captureFrame`).
    private var lastClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    private var lastDrawableWidth: CGFloat = 0
    #endif

    init?(device: MTLDevice, scene: BKScene, camera: ViewportCamera) {
        LaunchTrace.once("viewport renderer: making")
        defer { LaunchTrace.once("viewport renderer: made") }
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.scene = scene
        self.camera = camera
        super.init()
        guard buildPipelines() else { return nil }
        buildGrid()
    }

    // MARK: setup

    private func buildPipelines() -> Bool {
        guard let library = device.makeDefaultLibrary() else { return false }

        func pipeline(_ vertexFn: String, _ fragmentFn: String, blend: Bool) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertexFn)
            d.fragmentFunction = library.makeFunction(name: fragmentFn)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.depthAttachmentPixelFormat = .depth32Float
            if blend {
                let a = d.colorAttachments[0]!
                a.isBlendingEnabled = true
                a.rgbBlendOperation = .add
                a.alphaBlendOperation = .add
                a.sourceRGBBlendFactor = .sourceAlpha
                a.sourceAlphaBlendFactor = .sourceAlpha
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }

        // [[primitive_id]] in a fragment function is Apple GPU family 7's
        // (the A14) and later. On an older iPad the pipeline cannot be made,
        // and the 3D View would have no renderer: it takes the variant that
        // gets the triangle from the vertex function (Shaders.metal).
        var attributeFragment = "attribute_fragment"
        if ProcessInfo.processInfo.arguments.contains("-no-primitive-id")
            || pipeline("attribute_vertex", attributeFragment, blend: false) == nil {
            attributeFragment = "attribute_fragment_flat"
        }
        guard let mx = pipeline("mesh_vertex", "mesh_fragment", blend: true),
              let m = pipeline("mesh_vertex", "mesh_fragment", blend: false),
              let o = pipeline("outline_vertex", "outline_fragment", blend: false),
              let g = pipeline("grid_vertex", "grid_fragment", blend: true),
              let pt = pipeline("point_vertex", "point_fragment", blend: true),
              let pbr = pipeline("pbr_vertex", "pbr_fragment", blend: false),
              let attr = pipeline("attribute_vertex", attributeFragment, blend: false),
              let ms = pipeline("mesh_shaded_vertex", "mesh_fragment", blend: false),
              let msx = pipeline("mesh_shaded_vertex", "mesh_fragment", blend: true),
              let pbrs = pipeline("pbr_shaded_vertex", "pbr_fragment", blend: false),
              let attrs = pipeline("attribute_shaded_vertex", attributeFragment, blend: false)
        else { return false }
        meshShadedPipeline = ms; meshShadedXrayPipeline = msx
        pbrShadedPipeline = pbrs; attributeShadedPipeline = attrs
        attributePipeline = attr
        pointPipeline = pt
        pbrPipeline = pbr
        meshPipeline = m; meshXrayPipeline = mx; outlinePipeline = o; gridPipeline = g

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .notMipmapped
        sd.sAddressMode = .repeat
        sd.tAddressMode = .repeat
        linearSampler = device.makeSamplerState(descriptor: sd)
        // The environment image: across its mip levels, wrapping around the
        // horizon and not over the poles.
        let ed = MTLSamplerDescriptor()
        ed.minFilter = .linear; ed.magFilter = .linear; ed.mipFilter = .linear
        ed.sAddressMode = .repeat; ed.tAddressMode = .clampToEdge
        environmentSampler = device.makeSamplerState(descriptor: ed)

        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)

        // The grid is depth-tested against geometry but does not occlude it.
        let gd = MTLDepthStencilDescriptor()
        gd.depthCompareFunction = .less
        gd.isDepthWriteEnabled = false
        gridDepthState = device.makeDepthStencilState(descriptor: gd)

        let od = MTLDepthStencilDescriptor()
        od.depthCompareFunction = .always
        od.isDepthWriteEnabled = false
        overlayDepthState = device.makeDepthStencilState(descriptor: od)

        let cd = MTLDepthStencilDescriptor()
        cd.depthCompareFunction = .lessEqual
        cd.isDepthWriteEnabled = false
        coplanarDepthState = device.makeDepthStencilState(descriptor: cd)

        return true
    }

    /// Uploads per-frame overlay vertices and returns the buffer to draw from.
    ///
    /// Grows on demand and never shrinks: a gizmo that gains a few vertices
    /// should not cause an allocation every frame.
    private func overlayBuffer(_ verts: [GridVertex]) -> MTLBuffer? {
        guard !verts.isEmpty else { return nil }
        let needed = MemoryLayout<GridVertex>.stride * verts.count
        overlaySlot = (overlaySlot + 1) % overlayBuffers.count

        if overlayBuffers[overlaySlot] == nil || overlayCapacities[overlaySlot] < needed {
            let capacity = max(needed * 2, 64 * 1024)
            overlayBuffers[overlaySlot] = device.makeBuffer(length: capacity,
                                                            options: .storageModeShared)
            overlayCapacities[overlaySlot] = overlayBuffers[overlaySlot] == nil ? 0 : capacity
        }
        guard let buffer = overlayBuffers[overlaySlot] else { return nil }
        verts.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            buffer.contents().copyMemory(from: base, byteCount: needed)
        }
        return buffer
    }

    /// Blender's floor grid: 1 m lines, with the X and Y axes drawn in the
    /// standard red and green.
    private func buildGrid() {
        var verts: [GridVertex] = []
        let n = Int(gridExtent)
        let plain = SIMD4<Float>(0.33, 0.33, 0.33, 0.85)
        let axisX = SIMD4<Float>(0.898, 0.282, 0.416, 1.0)   // BTheme.axisX
        let axisY = SIMD4<Float>(0.482, 0.776, 0.161, 1.0)   // BTheme.axisY

        for i in -n...n {
            let f = Float(i)
            // Lines running along Y; the one at x == 0 is the Y axis.
            let cy = (i == 0) ? axisY : plain
            verts.append(GridVertex(position: SIMD3(f, -gridExtent, 0), color: cy))
            verts.append(GridVertex(position: SIMD3(f,  gridExtent, 0), color: cy))
            // Lines running along X; the one at y == 0 is the X axis.
            let cx = (i == 0) ? axisX : plain
            verts.append(GridVertex(position: SIMD3(-gridExtent, f, 0), color: cx))
            verts.append(GridVertex(position: SIMD3( gridExtent, f, 0), color: cx))
        }

        gridVertexCount = verts.count
        gridBuffer = device.makeBuffer(bytes: verts,
                                       length: MemoryLayout<GridVertex>.stride * verts.count,
                                       options: .storageModeShared)
    }

    /// Uploads an object's painted texture, reusing it until the image changes.
    private func texture(for obj: BKObject) -> MTLTexture? {
        guard let image = obj.texture else { return nil }
        if let cached = textureCache[obj.id], cached.version == image.version {
            return cached.texture
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: image.width, height: image.height,
            mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        image.pixels.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, image.width, image.height),
                        mipmapLevel: 0, withBytes: raw.baseAddress!,
                        bytesPerRow: image.width * 4)
        }
        textureCache[obj.id] = (tex, image.version)
        return tex
    }

    /// A pattern's 3D texture, uploaded the first time it is drawn; those the
    /// store let go are let go here.
    private func volumeTexture(_ key: String) -> MTLTexture? {
        if volumeTextures.count > MaterialVolumes.byKey.count {
            volumeTextures = volumeTextures.filter { MaterialVolumes.byKey[$0.key] != nil }
        }
        if let cached = volumeTextures[key] { return cached }
        guard let volume = MaterialVolumes.volume(key) else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba8Unorm_srgb
        d.width = volume.width; d.height = volume.height; d.depth = volume.depth
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        volume.bytes.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake3D(0, 0, 0, volume.width, volume.height, volume.depth),
                        mipmapLevel: 0, slice: 0, withBytes: raw.baseAddress!,
                        bytesPerRow: volume.width * 4, bytesPerImage: volume.width * volume.height * 4)
        }
        volumeTextures[key] = tex
        return tex
    }

    /// Binds slot `slot`'s pattern for the PBR fragment, or says there is none.
    private func bindVolume(for obj: BKObject, slot: Int, encoder: MTLRenderCommandEncoder) {
        var u = VolumeUniforms()
        var texture: MTLTexture?
        if !obj.materialLooks.isEmpty, let key = obj.materialLook(slot: slot).volume,
           let tex = volumeTexture(key) {
            let box: (min: SIMD3<Float>, size: SIMD3<Float>)
            if let cached = boundsCache[obj.id], cached.version == obj.meshVersion {
                box = (cached.min, cached.size)
            } else {
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                for v in obj.mesh.vertices { lo = simd_min(lo, v.position); hi = simd_max(hi, v.position) }
                if obj.mesh.vertices.isEmpty { lo = .zero; hi = .zero }
                box = (lo, hi - lo)
                boundsCache[obj.id] = (obj.meshVersion, box.min, box.size)
            }
            let inv = SIMD3<Float>(box.size.x > 1e-6 ? 1 / box.size.x : 0, box.size.y > 1e-6 ? 1 / box.size.y : 0,
                                   box.size.z > 1e-6 ? 1 / box.size.z : 0)
            u = VolumeUniforms(inverseModel: obj.modelMatrix.inverse,
                               boundsMin: SIMD4(box.min.x, box.min.y, box.min.z, 0),
                               invSize: SIMD4(inv.x, inv.y, inv.z, 1))
            texture = tex
        }
        encoder.setFragmentTexture(texture, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<VolumeUniforms>.stride, index: 2)
    }

    /// The PBR fragment with no pattern: what a pass that has none binds.
    static func bindNoVolume(_ encoder: MTLRenderCommandEncoder) {
        var u = VolumeUniforms()
        encoder.setFragmentTexture(nil, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<VolumeUniforms>.stride, index: 2)
    }

    /// One float4 per vertex: the colour attribute directly, or Blender's
    /// blue-to-red weight ramp. Rebuilt when the paint version changes.
    private func attributeBuffer(for obj: BKObject) -> MTLBuffer? {
        let key = obj.id
        let version = obj.textureVersion &* 31 &+ obj.meshVersion &+ (scene.mode == .weightPaint ? 1 : 0)
        if let cached = attributeCache[key], cached.version == version { return cached.buffer }

        obj.ensurePaintAttributes()
        let colours: [SIMD4<Float>]
        if scene.mode == .weightPaint {
            colours = (0..<obj.mesh.vertices.count).map { WeightRamp.colour(obj.vertexWeight(at: $0)) }
        } else {
            colours = (0..<obj.mesh.vertices.count).map { obj.vertexColour(at: $0) }
        }
        guard !colours.isEmpty,
              let buffer = device.makeBuffer(bytes: colours,
                                             length: MemoryLayout<SIMD4<Float>>.stride * colours.count,
                                             options: .storageModeShared)
        else { return nil }
        attributeCache[key] = (buffer, version)
        return buffer
    }

    /// A face set's colour: a saturated hue, as Blender's overlay picks one
    /// per set.
    private static func faceSetColour(hue: Float) -> SIMD3<Float> {
        let h = hue * 6, x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let rgb: SIMD3<Float>
        switch Int(h) {
        case 0: rgb = SIMD3(1, x, 0)
        case 1: rgb = SIMD3(x, 1, 0)
        case 2: rgb = SIMD3(0, 1, x)
        case 3: rgb = SIMD3(0, x, 1)
        case 4: rgb = SIMD3(x, 0, 1)
        default: rgb = SIMD3(1, 0, x)
        }
        // Saturation 0.6, value 0.9.
        return (rgb * 0.6 + SIMD3<Float>(repeating: 0.4)) * 0.9
    }

    /// One float4 per vertex for Sculpt Mode's surface: the colour attribute
    /// the Paint brushes paint (else `surface`), tinted by its face set and
    /// darkened by 0.75 of the mask — or nil when the object has none of the
    /// three to draw.
    private func maskBuffer(for obj: BKObject, surface: SIMD4<Float>) -> MTLBuffer? {
        let mask = obj.drawnSculptMask
        let painted = obj.vertexColours.count == obj.mesh.vertices.count && !obj.vertexColours.isEmpty
            ? obj.vertexColours : nil
        guard mask != nil || painted != nil else { return nil }
        let version = (obj.sculptMaskVersion &* 31 &+ obj.topologyVersion) &* 31 &+ obj.textureVersion
        if let cached = maskCache[obj.id], cached.version == version { return cached.buffer }
        // A mask value is 2 * face set + mask (`_blenderkit_sculpt.push_mask`):
        // the face set tints the surface as Blender's Face Sets overlay does
        // (a hue per set, the first one left white), and the mask darkens it.
        let count = obj.mesh.vertices.count
        let colours = (0..<count).map { i -> SIMD4<Float> in
            let value = mask?[i] ?? 0
            let set = Int(max(value, 0) / 2)
            let m = max(value, 0) - Float(set * 2)
            var base = SIMD3<Float>(surface.x, surface.y, surface.z)
            if let painted { base = SIMD3(painted[i].x, painted[i].y, painted[i].z) }
            if set > 1 {
                let hue = (Float(set) * 0.61803398875).truncatingRemainder(dividingBy: 1)
                let tint = Self.faceSetColour(hue: hue)
                base = base * 0.45 + tint * 0.55
            }
            let shade = 1 - 0.75 * min(max(m, 0), 1)
            return SIMD4(base.x * shade, base.y * shade, base.z * shade, 1)
        }
        guard !colours.isEmpty,
              let buffer = device.makeBuffer(bytes: colours,
                                             length: MemoryLayout<SIMD4<Float>>.stride * colours.count,
                                             options: .storageModeShared)
        else { return nil }
        maskCache[obj.id] = (buffer, version)
        return buffer
    }

    /// Edit mode's overlay — wire, seams, selection and dots — is drawn on
    /// the cage, the mesh the edit selection numbers, as Blender draws it on
    /// its edit mesh. On device, and with no Swift stack, that is the mesh.
    private func editBuffers(for obj: BKObject) -> MeshBuffers? {
        guard !obj.meshIsEvaluated, !obj.modifiers.isEmpty else { return buffers(for: obj) }
        if let cached = cageCache[obj.id], cached.version == obj.meshVersion { return cached }
        guard let entry = makeBuffers(for: obj, mesh: obj.editCage, realEdgeCount: 0, hiddenVertexCount: 0)
        else { return nil }
        cageCache[obj.id] = entry
        if cageCache.count > scene.objects.count * 2 {
            let live = Set(scene.objects.map(\.id))
            cageCache = cageCache.filter { live.contains($0.key) }
        }
        return entry
    }

    /// The surface of a mesh being edited under modifiers that rebuild it:
    /// what they make (`BKObject.editResult`), which Blender's Edit Mode
    /// draws under the cage. Nil for every other object, whose surface is
    /// its mesh.
    private func resultBuffers(for obj: BKObject) -> MeshBuffers? {
        guard scene.mode == .edit, let result = obj.editResult else { return nil }
        if let cached = resultCache[obj.id], cached.version == obj.editResultVersion { return cached }
        guard var entry = makeBuffers(for: obj, mesh: result, realEdgeCount: 0, hiddenVertexCount: 0,
                                      edges: false, overlays: false)
        else { return nil }
        entry.version = obj.editResultVersion
        resultCache[obj.id] = entry
        if resultCache.count > 4 {
            let live = Set(scene.objects.lazy.filter { $0.editResult != nil }.map(\.id))
            resultCache = resultCache.filter { live.contains($0.key) }
        }
        return entry
    }

    /// What an object's shaded surface is drawn from: `resultBuffers` for a
    /// mesh edited under such modifiers, and its own mesh otherwise.
    private func surfaceBuffers(for obj: BKObject) -> (buffers: MeshBuffers, isResult: Bool)? {
        if let result = resultBuffers(for: obj) { return (result, true) }
        return buffers(for: obj).map { ($0, false) }
    }

    private func buffers(for obj: BKObject) -> MeshBuffers? {
        // The real-edge list arrives with the edit-mode mirror, which can
        // happen without the mesh itself changing, so its size is part of what
        // makes a cached entry still the right one.
        let realEdgeCount = (obj.editTopology?.realEdges.count ?? 0) * 2
        // Hiding vertices changes neither the mesh's version nor its edges.
        let hiddenVertexCount = obj.editTopology?.hiddenVertices.count ?? 0
        // The edges go to the GPU when something draws them: Wireframe
        // shading, Edit Mode's overlay, a mesh with no faces. A Solid view
        // draws none, and a third of the triangles' own bytes sat there for
        // every mesh (9 MB for a 378,008-vertex one).
        let drawsEdges = obj.mesh.indices.isEmpty || shading == .wireframe || drawsAsWire(obj)
            || (scene.mode == .edit && obj.id == scene.activeID)
        if var cached = meshCache[obj.id], cached.version == obj.meshVersion,
           cached.realEdgeCount == realEdgeCount, cached.hiddenVertexCount == hiddenVertexCount {
            if drawsEdges, cached.edges == nil, !obj.mesh.edges.isEmpty {
                cached.edges = device.makeBuffer(bytes: obj.mesh.edges,
                                                 length: MemoryLayout<UInt32>.stride * obj.mesh.edges.count,
                                                 options: .storageModeShared)
                meshCache[obj.id] = cached
            }
            return cached
        }
        // Only the vertices moved (a sculpt stroke's chunk): the triangles,
        // edges and seams on the GPU are still this mesh's, and making them
        // again copied 15 MB a chunk beside the vertices' 18 on a
        // 378,008-vertex mesh. A new vertex buffer and not the old one
        // written over, which a frame still being drawn may be reading.
        if var moved = meshCache[obj.id], moved.topology == obj.topologyVersion,
           moved.realEdgeCount == realEdgeCount, moved.hiddenVertexCount == hiddenVertexCount,
           moved.count == obj.mesh.indices.count, moved.edgeCount == obj.mesh.edges.count,
           moved.vertex.length == MemoryLayout<MeshVertex>.stride * obj.mesh.vertices.count,
           let vb = movedVertexBuffer(for: obj, length: moved.vertex.length) {
            retiredVertexBuffers.append((obj.id, moved.vertex))
            if retiredVertexBuffers.count > 6 { retiredVertexBuffers.removeFirst() }
            moved.vertex = vb
            if drawsEdges, moved.edges == nil, !obj.mesh.edges.isEmpty {
                moved.edges = device.makeBuffer(bytes: obj.mesh.edges,
                                                length: MemoryLayout<UInt32>.stride * obj.mesh.edges.count,
                                                options: .storageModeShared)
            }
            // A flat mesh's faces (`.faceGeometry`) are the stroke's: the
            // buffer made for them at its first chunk serves every later one.
            if !(obj.mesh.shadingDomain == .faceGeometry && obj.mesh.shadingFits
                 && moved.shadingDomain == MeshData.ShadingDomain.faceGeometry.rawValue
                 && moved.shading?.length == 4 * obj.mesh.shadingFaces.count) {
                moved.shading = shadingBuffer(obj.mesh)
            }
            moved.shadingDomain = moved.shading == nil ? 0 : obj.mesh.shadingDomain.rawValue
            moved.version = obj.meshVersion
            meshCache[obj.id] = moved
            return moved
        }
        guard let entry = makeBuffers(for: obj, mesh: obj.mesh, realEdgeCount: realEdgeCount,
                                      hiddenVertexCount: hiddenVertexCount, edges: drawsEdges)
        else { return nil }
        meshCache[obj.id] = entry

        // Objects deleted from the scene would otherwise keep their buffers
        // alive for the lifetime of the renderer.
        if meshCache.count > scene.objects.count * 2 {
            let live = Set(scene.objects.map(\.id))
            meshCache = meshCache.filter { live.contains($0.key) }
        }
        return entry
    }

    /// A vertex buffer holding `obj`'s moved vertices: one the GPU has finished
    /// with when there is one, written over, and a new one otherwise. A
    /// stroke's chunks made and freed a whole buffer each (48 MB on a
    /// million vertices), every page of it faulted in before the copy.
    private func movedVertexBuffer(for obj: BKObject, length: Int) -> MTLBuffer? {
        lastVertexMove = CACurrentMediaTime()
        if let at = spareVertexBuffers.firstIndex(where: { $0.0 == obj.id && $0.1.length == length }) {
            let buffer = spareVertexBuffers.remove(at: at).1
            obj.mesh.vertices.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: length) }
            return buffer
        }
        return device.makeBuffer(bytes: obj.mesh.vertices, length: length, options: .storageModeShared)
    }

    /// Hands the vertex buffers a stroke replaced back for reuse once the GPU
    /// has drawn `commands`, the frame after the last that read them: one
    /// queue runs its frames in order. A second after the last chunk they are
    /// let go.
    private func recycleVertexBuffers(after commands: MTLCommandBuffer) {
        if !spareVertexBuffers.isEmpty, CACurrentMediaTime() - lastVertexMove > 1 { spareVertexBuffers.removeAll() }
        guard !retiredVertexBuffers.isEmpty else { return }
        let retired = retiredVertexBuffers
        retiredVertexBuffers.removeAll()
        commands.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, CACurrentMediaTime() - self.lastVertexMove <= 1 else { return }
                self.spareVertexBuffers.append(contentsOf: retired)
                if self.spareVertexBuffers.count > 2 {
                    self.spareVertexBuffers.removeFirst(self.spareVertexBuffers.count - 2)
                }
            }
        }
    }

    /// What the corner-by-corner draw reads at buffer 5: Blender's normals,
    /// or for `.faceGeometry` the faces the GPU works them out from. Nil for
    /// a mesh drawn by its vertex normals.
    private func shadingBuffer(_ mesh: MeshData) -> MTLBuffer? {
        guard mesh.shadingFits else { return nil }
        if mesh.shadingDomain == .faceGeometry {
            return device.makeBuffer(bytes: mesh.shadingFaces, length: 4 * mesh.shadingFaces.count,
                                     options: .storageModeShared)
        }
        return device.makeBuffer(bytes: mesh.shadingNormals,
                                 length: MemoryLayout<Float>.stride * mesh.shadingNormals.count,
                                 options: .storageModeShared)
    }

    /// `overlays` false for a mesh that is not the one Edit Mode numbers (a
    /// modifier result): none of the edit topology's lists are its own.
    private func makeBuffers(for obj: BKObject, mesh: MeshData, realEdgeCount: Int,
                             hiddenVertexCount: Int, edges: Bool = true,
                             overlays: Bool = true) -> MeshBuffers? {
        guard !mesh.vertices.isEmpty, !mesh.indices.isEmpty || !mesh.edges.isEmpty,
              let vb = device.makeBuffer(bytes: mesh.vertices,
                                         length: MemoryLayout<MeshVertex>.stride * mesh.vertices.count,
                                         options: .storageModeShared)
        else { return nil }
        let ib = mesh.indices.isEmpty ? nil
            : device.makeBuffer(bytes: mesh.indices,
                                length: MemoryLayout<UInt32>.stride * mesh.indices.count,
                                options: .storageModeShared)
        if !mesh.indices.isEmpty && ib == nil { return nil }

        let eb = mesh.edges.isEmpty || !edges ? nil
            : device.makeBuffer(bytes: mesh.edges,
                                length: MemoryLayout<UInt32>.stride * mesh.edges.count,
                                options: .storageModeShared)

        var real: [UInt32] = []
        if overlays, let topology = obj.editTopology, !topology.realEdges.isEmpty {
            real.reserveCapacity(realEdgeCount)
            for e in EditSelection.EdgeMatch.sorted(topology.realEdges) where e * 2 + 1 < mesh.edges.count {
                real += [mesh.edges[e * 2], mesh.edges[e * 2 + 1]]
            }
        }
        let rb = real.isEmpty ? nil
            : device.makeBuffer(bytes: real,
                                length: MemoryLayout<UInt32>.stride * real.count,
                                options: .storageModeShared)

        // Seams arrive with the mesh (`SceneMirror.installUVs`), and a change
        // to them is a new mesh version, so the cache key already covers them.
        let seamBuffer = mesh.seamEdges.isEmpty ? nil
            : device.makeBuffer(bytes: mesh.seamEdges,
                                length: MemoryLayout<UInt32>.stride * mesh.seamEdges.count,
                                options: .storageModeShared)

        // Blender's face or corner normals, when it shades this mesh by them.
        let shading = shadingBuffer(mesh)

        var shown: [UInt32] = []
        if overlays, let hidden = obj.editTopology?.hiddenVertices, !hidden.isEmpty {
            shown = mesh.vertices.indices.filter { !hidden.contains($0) }.map { UInt32($0) }
        }
        let sb = shown.isEmpty ? nil
            : device.makeBuffer(bytes: shown,
                                length: MemoryLayout<UInt32>.stride * shown.count,
                                options: .storageModeShared)

        return MeshBuffers(vertex: vb, index: ib, count: mesh.indices.count,
                           shading: shading, shadingDomain: shading == nil ? 0 : mesh.shadingDomain.rawValue,
                           edges: eb, edgeCount: mesh.edges.count,
                           realEdges: rb, realEdgeCount: real.count,
                           seams: seamBuffer, seamCount: seamBuffer == nil ? 0 : mesh.seamEdges.count,
                           shownVertices: sb, shownVertexCount: shown.count,
                           hiddenVertexCount: hiddenVertexCount,
                           version: obj.meshVersion, topology: obj.topologyVersion)
    }

    /// Draws `b`'s triangles with the pipeline bound: indexed, by the vertex
    /// normals, or — for a mesh Blender shades by its faces or corners —
    /// corner by corner with `shaded` bound in its place (the `*_shaded_vertex`
    /// functions), `resume` bound again afterwards.
    private func drawSurface(_ b: MeshBuffers, index: MTLBuffer, encoder: MTLRenderCommandEncoder,
                             shaded: MTLRenderPipelineState?, resume: MTLRenderPipelineState) {
        var vertexNormalsOnly = false
        #if DEBUG
        vertexNormalsOnly = Self.debugVertexNormalsOnly
        #endif
        guard let shading = b.shading, let shaded, !vertexNormalsOnly else {
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: b.count,
                                          indexType: .uint32, indexBuffer: index,
                                          indexBufferOffset: 0)
            return
        }
        encoder.setRenderPipelineState(shaded)
        encoder.setVertexBuffer(shading, offset: 0, index: 5)
        encoder.setVertexBuffer(index, offset: 0, index: 6)
        var domain = b.shadingDomain
        encoder.setVertexBytes(&domain, length: MemoryLayout<UInt32>.stride, index: 7)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: b.count)
        encoder.setRenderPipelineState(resume)
    }

    // MARK: material slots

    /// One slot's triangles, as indices of the vertex buffer (the indexed
    /// draw) and as corner numbers of the mesh's index buffer (the corner by
    /// corner draw `*_shaded_vertex` does): the same triangles either way.
    private struct SlotRun {
        let slot: Int
        let vertices: MTLBuffer
        let corners: MTLBuffer
        let count: Int
    }

    private var slotRunCache: [UUID: (mesh: Int, slots: Int, looks: Int, runs: [SlotRun])] = [:]

    /// The object's triangles by material slot, when it uses more than one
    /// (`BKObject.slotRuns`); nil when one look draws it all. Rebuilt when the
    /// mesh, the triangles' slots or the number of slots change.
    private func slotRuns(for obj: BKObject) -> [SlotRun]? {
        guard obj.materialLooks.count > 1, !obj.triangleSlots.isEmpty else { return nil }
        if let cached = slotRunCache[obj.id], cached.mesh == obj.topologyVersion,
           cached.slots == obj.materialSlotsVersion, cached.looks == obj.materialLooks.count {
            return cached.runs.isEmpty ? nil : cached.runs
        }
        let indices = obj.mesh.indices
        let runs: [SlotRun] = (obj.slotRuns() ?? []).compactMap { run in
            var vertices: [UInt32] = []
            var corners: [UInt32] = []
            vertices.reserveCapacity(run.triangles.count * 3)
            corners.reserveCapacity(run.triangles.count * 3)
            for t in run.triangles {
                for k in 0..<3 {
                    vertices.append(indices[3 * t + k])
                    corners.append(UInt32(3 * t + k))
                }
            }
            guard let vb = device.makeBuffer(bytes: vertices, length: MemoryLayout<UInt32>.stride * vertices.count,
                                             options: .storageModeShared),
                  let cb = device.makeBuffer(bytes: corners, length: MemoryLayout<UInt32>.stride * corners.count,
                                             options: .storageModeShared)
            else { return nil }
            return SlotRun(slot: run.slot, vertices: vb, corners: cb, count: vertices.count)
        }
        slotRunCache[obj.id] = (obj.topologyVersion, obj.materialSlotsVersion, obj.materialLooks.count, runs)
        if slotRunCache.count > scene.objects.count * 2 {
            let live = Set(scene.objects.map(\.id))
            slotRunCache = slotRunCache.filter { live.contains($0.key) }
        }
        return runs.isEmpty ? nil : runs
    }

    /// Draws each slot's triangles, `before` setting that slot's uniforms:
    /// indexed by vertex, or corner by corner with `shaded` for a mesh
    /// Blender shades by its faces or corners (as `drawSurface`).
    private func drawSlotted(_ runs: [SlotRun], _ b: MeshBuffers, index: MTLBuffer,
                             encoder: MTLRenderCommandEncoder, shaded: MTLRenderPipelineState?,
                             resume: MTLRenderPipelineState, before: (Int) -> Void) {
        var vertexNormalsOnly = false
        #if DEBUG
        vertexNormalsOnly = Self.debugVertexNormalsOnly
        #endif
        let byCorner = b.shading != nil && shaded != nil && !vertexNormalsOnly
        if byCorner, let shading = b.shading, let shaded {
            encoder.setRenderPipelineState(shaded)
            encoder.setVertexBuffer(shading, offset: 0, index: 5)
            encoder.setVertexBuffer(index, offset: 0, index: 6)
            var domain = b.shadingDomain
            encoder.setVertexBytes(&domain, length: MemoryLayout<UInt32>.stride, index: 7)
        }
        for run in runs {
            before(run.slot)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: run.count, indexType: .uint32,
                                          indexBuffer: byCorner ? run.corners : run.vertices,
                                          indexBufferOffset: 0)
        }
        if byCorner { encoder.setRenderPipelineState(resume) }
    }

    /// Solid's colour for a slot: its Viewport Display Color; under X-Ray in
    /// Material Preview, the surface's base colour. An object the mirror sent
    /// no slots for (the simulator's) keeps the colours it had.
    func solidColour(_ obj: BKObject, slot: Int) -> SIMD4<Float> {
        if obj.materialLooks.isEmpty {
            return shading == .material ? obj.color : SIMD4(0.80, 0.80, 0.80, 1)
        }
        let look = obj.materialLook(slot: slot)
        return shading == .material ? look.previewBase : look.solidColour
    }

    /// Material Preview's uniforms for one slot of `obj`: the slot's look,
    /// or — for an object the mirror sent no slots for — the app's own
    /// material, black when its graph is not connected.
    static func pbrUniforms(for obj: BKObject, slot: Int, viewProjection: simd_float4x4,
                            cameraDistance: Float, eye: SIMD3<Float>, textured: Bool) -> PBRUniforms {
        let base: SIMD4<Float>, emission: SIMD4<Float>, params: SIMD4<Float>
        if obj.materialLooks.isEmpty {
            let m = obj.material
            // An unconnected graph renders black in Blender; matching that
            // is what makes the node editor's link mean something.
            let connected = obj.shaderGraph.isConnected
            base = connected ? m.baseColor : SIMD4(0, 0, 0, 1)
            emission = SIMD4(m.emission.x, m.emission.y, m.emission.z, connected ? m.emissionStrength : 0)
            params = SIMD4(m.metallic, m.roughness, m.ior, cameraDistance)
        } else {
            let look = obj.materialLook(slot: slot)
            base = look.previewBase
            emission = look.previewEmission
            params = SIMD4(look.metallic, look.roughness, look.ior, cameraDistance)
        }
        return PBRUniforms(viewProjection: viewProjection, model: obj.modelMatrix,
                           normalMatrix: obj.modelMatrix.inverse.transpose,
                           baseColor: base, emission: emission, params: params,
                           // w flags whether a painted texture is bound.
                           cameraPos: SIMD4(eye.x, eye.y, eye.z, textured ? 1 : 0))
    }

    /// The World's Environment Texture for the Material Preview pass, or the
    /// studio lights (`lit` false, or the World has none).
    func bindEnvironment(_ encoder: MTLRenderCommandEncoder, lit: Bool) {
        let world = lit ? WorldEnvironment.current : (nil, WorldEnvironment.Uniforms())
        var uniforms = world.1
        encoder.setFragmentTexture(world.0, index: 2)
        encoder.setFragmentSamplerState(environmentSampler, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WorldEnvironment.Uniforms>.stride, index: 8)
    }

    // MARK: draw

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// True while the Render panel renders (`RenderingWorkspace`).
    ///
    /// The viewport draws at 60 fps whatever changes, and while Cycles or
    /// Eevee has the GPU each of those frames waits for a drawable in
    /// `-[CAMetalLayer nextDrawable]` on the main thread — the interface's
    /// hitches during a render (sampled in the app on an M4, November 15).
    /// So while a render runs a frame is drawn only when what it shows can
    /// have moved — the view orbited or zoomed, the drawable resized — and
    /// otherwise four times a second, which keeps everything else on screen
    /// too (the scene cannot be edited while Blender renders: the runtime is
    /// busy with the render).
    static var renderInProgress = false

    private struct ThrottleKey: Equatable {
        var view: simd_float4x4
        var width: CGFloat, height: CGFloat
    }
    private var lastThrottleKey: ThrottleKey?
    private var lastThrottledDraw: CFTimeInterval = 0

    /// Whether this frame can be left out while a render runs.
    private func skipsWhileRendering(_ view: MTKView) -> Bool {
        guard Self.renderInProgress else {
            lastThrottleKey = nil
            return false
        }
        let key = ThrottleKey(view: camera.viewMatrix,
                              width: view.drawableSize.width, height: view.drawableSize.height)
        let now = CACurrentMediaTime()
        if key == lastThrottleKey, now - lastThrottledDraw < 0.25 { return true }
        lastThrottleKey = key
        lastThrottledDraw = now
        return false
    }

    func draw(in view: MTKView) {
        LaunchTrace.once("viewport: first draw")
        defer { LaunchTrace.once("viewport: first draw done") }
        if skipsWhileRendering(view) { return }
        if shading == .rendered, let source = renderedSource, let pass = renderedPass(device: device) {
            pass.refresh(source: source, camera: camera, drawable: view.drawableSize, device: device)
        }
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        let began = CACurrentMediaTime()
        pointSize = view.bounds.size
        #if DEBUG
        lastClearColor = view.clearColor
        lastDrawableWidth = view.drawableSize.width
        #endif
        let frame = encodeFrame(encoder, size: view.drawableSize)
        drawMotionPaths(encoder, viewProjection: frame.viewProjection, drawableSize: view.drawableSize)
        recycleVertexBuffers(after: commands)
        // Test All Features reads a feature's time to this frame, and a drag's
        // frame times from these (`FrameClock`); when it is recording, the
        // time the frame reached the screen too.
        // The simulator's drawables have no presented handler; its frames
        // are timed as drawn.
        #if !targetEnvironment(simulator)
        if FrameClock.shared.wantsPresentedTimes {
            drawable.addPresentedHandler { FrameClock.shared.presented($0.presentedTime) }
        }
        #endif
        if frame.gizmo {
            drawGizmoAndFinish(encoder: encoder, commands: commands, drawable: drawable,
                               viewProjection: frame.viewProjection)
        } else {
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }
        FrameClock.shared.drew(began: began, ended: CACurrentMediaTime())
    }

    /// Blender's picture of this view is let go, here and in Blender.
    func leaveRendered() {
        guard let pass = existingRenderedPass else { return }
        pass.forget()
        renderedSource?.stop(pass.view)
    }

    /// Every visible surface's depth and no colour (alpha 0 through the
    /// blended pipeline, as X-Ray's outlines use it).
    private func drawSurfaceDepths(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        encoder.setRenderPipelineState(meshXrayPipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        for obj in scene.objects where obj.visible && !drawsAsWire(obj) {
            guard let drawn = surfaceBuffers(for: obj), let index = drawn.buffers.index else { continue }
            let b = drawn.buffers
            var u = Uniforms(viewProjection: viewProjection,
                             model: obj.modelMatrix,
                             normalMatrix: obj.modelMatrix.inverse.transpose,
                             baseColor: .zero,
                             params: SIMD4(0, camera.distance, 0, 0))
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: b.count,
                                          indexType: .uint32, indexBuffer: index,
                                          indexBufferOffset: 0)
        }
    }

    /// Everything a frame draws but the gizmo, into `encoder` at `size`
    /// pixels: the 3D View's own pass, and what a DEBUG capture reads back
    /// (`captureFrame`). Returns the view-projection it drew with, and
    /// whether the gizmo goes on top (not in Wireframe or X-Ray's own pass,
    /// which never drew one).
    private func encodeFrame(_ encoder: MTLRenderCommandEncoder,
                             size: CGSize) -> (viewProjection: simd_float4x4, gizmo: Bool) {
        let aspect = Float(size.width / max(size.height, 1))
        let viewProjection = camera.viewProjection(aspect: aspect)

        // MeshBuilder winds faces counter-clockwise when seen from outside,
        // whereas Metal treats clockwise as front-facing by default. Without
        // this the cull modes invert: the solid pass keeps interior faces and
        // the outline pass covers the whole object. Each object's own draw
        // sets it again for its matrix (`frontFacing`).
        encoder.setFrontFacing(.counterClockwise)

        // ---- Rendered shading: Blender's picture is the surfaces, the
        // world and the lights. The app's meshes are drawn for their depth
        // alone, so the grid and the outlines are hidden behind them as
        // they are behind Solid's surfaces.
        let rendered = shading == .rendered && renderedSource != nil
            && (renderedPass(device: device)?.draw(encoder) ?? false)
        if rendered {
            drawSurfaceDepths(encoder, viewProjection: viewProjection)
            drawHair(encoder, drawableSize: size, style: .rendered, over: false)
            encoder.setFrontFacing(.counterClockwise)
        }

        // ---- image empties' pictures with Depth Back: behind everything,
        // the grid included (ImageEmptyPass has Blender's order).
        let images = imageEmptyQuads()
        drawImageEmpties(images, pass: .back, encoder: encoder, viewProjection: viewProjection)
        encoder.setFrontFacing(.counterClockwise)

        // ---- grid (part of Blender's overlays)
        if let gridBuffer, options.showOverlays {
            var u = Uniforms(viewProjection: viewProjection,
                             model: matrix_identity_float4x4,
                             normalMatrix: matrix_identity_float4x4,
                             baseColor: .one,
                             params: SIMD4(gridExtent, 0, 0, 0))
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(gridDepthState)
            encoder.setVertexBuffer(gridBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gridVertexCount)
        }
        drawObjectOverlays(encoder, viewProjection: viewProjection, drawableSize: size)
        // Depth Default without Opacity: depth-written, before the surfaces.
        drawImageEmpties(images, pass: .scene, encoder: encoder, viewProjection: viewProjection)

        if shading == .wireframe {
            // Blender's wireframe draws every edge unshaded, with the
            // selection picked out in orange. Reuses the outline pipeline with
            // zero extrusion, since it already emits a flat colour.
            encoder.setRenderPipelineState(outlinePipeline)
            encoder.setDepthStencilState(gridDepthState)
            encoder.setCullMode(.none)
            let edited = scene.mode == .edit && !(scene.active?.editsPoints ?? true) ? scene.activeID : nil
            for obj in scene.objects where obj.visible && obj.id != edited {
                guard let b = buffers(for: obj), let edges = b.edges else { continue }
                let selected = scene.selection.contains(obj.id)
                let colour: SIMD4<Float> = selected
                    ? (obj.id == scene.activeID ? SIMD4(1.000, 0.627, 0.157, 1)
                                                : SIMD4(0.929, 0.341, 0.000, 1))
                    : SIMD4(0.55, 0.55, 0.55, 1)
                var u = Uniforms(viewProjection: viewProjection,
                                 model: obj.modelMatrix,
                                 normalMatrix: obj.modelMatrix.inverse.transpose,
                                 baseColor: colour,
                                 params: SIMD4(0, camera.distance, 0, 0))
                encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .line, indexCount: b.edgeCount,
                                              indexType: .uint32, indexBuffer: edges,
                                              indexBufferOffset: 0)
            }
            drawHair(encoder, drawableSize: size, style: .wireframe)
            drawEditOverlay(encoder, viewProjection: viewProjection)
            drawEditedPoints(encoder, viewProjection: viewProjection)
            drawGreasePencil(encoder, viewProjection: viewProjection, drawableSize: size)
            drawSmoke(encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .blended, encoder: encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .front, encoder: encoder, viewProjection: viewProjection)
            return (viewProjection, false)
        }

        // ---- selection outlines (back faces of a slightly inflated hull).
        // Solid shading draws them here and the surfaces over them. X-Ray's
        // surfaces are see-through and write no depth, so the hull showed
        // through them: a selected object was filled with the outline's
        // colour and hid whatever was behind it, a reference image included
        // (a GitHub report, December 9). There the outlines come after the
        // surfaces, each behind its own object's depth.
        func drawSelectionOutlines() {
            encoder.setRenderPipelineState(outlinePipeline)
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.front)
            for obj in scene.objects where obj.visible
                && (scene.selection.contains(obj.id) || obj.id == scene.hoveredID) {
                // A wire object has no hull to inflate; `drawWires` colours its
                // lines instead, as Blender does.
                guard !drawsAsWire(obj), let b = buffers(for: obj), let index = b.index else { continue }
                // Blender draws no outline round the object being sculpted or
                // painted. Here it ran across whatever a brush had pulled out.
                if obj.id == scene.activeID,
                   [.sculpt, .vertexPaint, .weightPaint, .texturePaint].contains(scene.mode) { continue }
                encoder.setFrontFacing(Self.frontFacing(obj.modelMatrix))
                let isActive = obj.id == scene.activeID
                let isSelected = scene.selection.contains(obj.id)
                // A hovered-but-unselected object gets a dimmer rim, so the Pencil
                // shows what it is about to hit without implying a selection.
                let colour: SIMD4<Float> = !isSelected
                    ? SIMD4(1.000, 0.627, 0.157, 0.45)
                    : (isActive ? SIMD4(1.000, 0.627, 0.157, 1)    // BTheme.active  #FFA028
                                : SIMD4(0.929, 0.341, 0.000, 1))   // BTheme.select  #ED5700
                encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                if options.xray {
                    // The surface's depth alone (alpha 0 through the blended
                    // pipeline), so the hull behind it is hidden as a solid
                    // surface hides it and only the rim is left.
                    var clear = Uniforms(viewProjection: viewProjection,
                                         model: obj.modelMatrix,
                                         normalMatrix: obj.modelMatrix.inverse.transpose,
                                         baseColor: .zero,
                                         params: SIMD4(0, camera.distance, 0, 0))
                    encoder.setRenderPipelineState(meshXrayPipeline)
                    encoder.setCullMode(.none)
                    encoder.setVertexBytes(&clear, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&clear, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: b.count,
                                                  indexType: .uint32, indexBuffer: index,
                                                  indexBufferOffset: 0)
                    encoder.setRenderPipelineState(outlinePipeline)
                    encoder.setCullMode(.front)
                }
                var u = Uniforms(viewProjection: viewProjection,
                                 model: obj.modelMatrix,
                                 normalMatrix: obj.modelMatrix.inverse.transpose,
                                 baseColor: colour,
                                 params: SIMD4(0.0018, camera.distance, 0, 0))
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: b.count,
                                              indexType: .uint32, indexBuffer: index,
                                              indexBufferOffset: 0)
            }
        }
        if !options.xray { drawSelectionOutlines() }
        // Its strands wrote their depth with the surfaces, above.
        if rendered { drawHair(encoder, drawableSize: size, style: .rendered, strands: false) }

        // Rendered's surfaces are in Blender's picture already.
        if !rendered {
        // ---- Material Preview: the real PBR pass
        if shading == .material && !options.xray {
            encoder.setRenderPipelineState(pbrPipeline)
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(Self.surfaceCull)
            bindEnvironment(encoder, lit: true)
            let eye = camera.eye
            for obj in scene.objects where obj.visible && !drawsAsWire(obj) {
                guard let drawn = surfaceBuffers(for: obj), let index = drawn.buffers.index else { continue }
                let b = drawn.buffers
                encoder.setFrontFacing(Self.frontFacing(obj.modelMatrix))
                Self.bindNoVolume(encoder)
                if texturePaint.drawMaterial(obj, vertices: b.vertex, encoder: encoder, viewProjection: viewProjection, eye: eye, cameraDistance: camera.distance, resume: pbrPipeline) { continue }
                // A modifier result has no UV map of its own here.
                let albedo = drawn.isResult ? nil : texture(for: obj)
                if albedo == nil { bindVolume(for: obj, slot: obj.soleSlot, encoder: encoder) }
                var u = Self.pbrUniforms(for: obj, slot: obj.soleSlot, viewProjection: viewProjection,
                                         cameraDistance: camera.distance, eye: eye, textured: albedo != nil)
                encoder.setFragmentTexture(albedo, index: 0)
                encoder.setFragmentSamplerState(linearSampler, index: 0)
                encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<PBRUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<PBRUniforms>.stride, index: 1)
                if !drawn.isResult, let runs = slotRuns(for: obj) {
                    // Each slot's faces with that slot's material, as
                    // Blender draws a mesh of several materials.
                    drawSlotted(runs, b, index: index, encoder: encoder, shaded: pbrShadedPipeline,
                                resume: pbrPipeline) { slot in
                        var su = Self.pbrUniforms(for: obj, slot: slot, viewProjection: viewProjection,
                                                  cameraDistance: camera.distance, eye: eye,
                                                  textured: albedo != nil)
                        if albedo == nil { self.bindVolume(for: obj, slot: slot, encoder: encoder) }
                        encoder.setVertexBytes(&su, length: MemoryLayout<PBRUniforms>.stride, index: 1)
                        encoder.setFragmentBytes(&su, length: MemoryLayout<PBRUniforms>.stride, index: 1)
                    }
                } else {
                    drawSurface(b, index: index, encoder: encoder, shaded: pbrShadedPipeline, resume: pbrPipeline)
                }
            }
            drawHair(encoder, drawableSize: size, style: .preview)
            drawWires(encoder, viewProjection: viewProjection)
            drawEditedPoints(encoder, viewProjection: viewProjection)
            drawGreasePencil(encoder, viewProjection: viewProjection, drawableSize: size)
            drawSmoke(encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .blended, encoder: encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .front, encoder: encoder, viewProjection: viewProjection)
            return (viewProjection, false)
        }

        // ---- vertex attribute display (Vertex Paint / Weight Paint)
        //
        // Blender replaces the surface shading in these modes so you see the
        // attribute you are painting rather than the material. Drawn instead of
        // the solid pass, not on top of it.
        if scene.mode == .vertexPaint || scene.mode == .weightPaint {
            encoder.setRenderPipelineState(attributePipeline)
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(Self.surfaceCull)
            for obj in scene.objects where obj.visible && !drawsAsWire(obj) {
                guard let b = buffers(for: obj), let index = b.index,
                      let colours = attributeBuffer(for: obj)
                else { continue }
                encoder.setFrontFacing(Self.frontFacing(obj.modelMatrix))
                var u = Uniforms(viewProjection: viewProjection,
                                 model: obj.modelMatrix,
                                 normalMatrix: obj.modelMatrix.inverse.transpose,
                                 baseColor: .one,
                                 params: SIMD4(0, camera.distance, 0, 1))   // w: the paint modes' own lighter shading
                encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setVertexBuffer(colours, offset: 0, index: 2)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBuffer(colours, offset: 0, index: 3)   // declared, not read here
                drawSurface(b, index: index, encoder: encoder, shaded: attributeShadedPipeline,
                            resume: attributePipeline)
            }
            drawHair(encoder, drawableSize: size, style: .solid)
            drawWires(encoder, viewProjection: viewProjection)
            drawGreasePencil(encoder, viewProjection: viewProjection, drawableSize: size)
            drawSmoke(encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .blended, encoder: encoder, viewProjection: viewProjection)
            drawImageEmpties(images, pass: .front, encoder: encoder, viewProjection: viewProjection)
            return (viewProjection, true)
        }

        // ---- shaded surfaces
        encoder.setRenderPipelineState(options.xray ? meshXrayPipeline : meshPipeline)
        // X-Ray draws every surface without writing depth, so back faces show
        // through the front ones — which is the point of it.
        encoder.setDepthStencilState(options.xray ? gridDepthState : depthState)
        encoder.setCullMode(options.xray ? .none : Self.surfaceCull)
        for obj in scene.objects where obj.visible && !drawsAsWire(obj) {
            guard let drawn = surfaceBuffers(for: obj), let index = drawn.buffers.index else { continue }
            let b = drawn.buffers
            encoder.setFrontFacing(Self.frontFacing(obj.modelMatrix))
            if texturePaint.drawSolid(obj, vertices: b.vertex, encoder: encoder, scene: scene, viewProjection: viewProjection, xray: options.xray, resume: options.xray ? meshXrayPipeline : meshPipeline) { continue }
            // Solid shading's colour is Blender's default colour type,
            // Material: each slot's Viewport Display Color (grey, 0.8, for
            // no material). Material Preview under X-Ray draws through here
            // with the surface's base colour.
            var surface = solidColour(obj, slot: obj.soleSlot)
            if options.xray { surface.w = 0.4 }
            var u = Uniforms(viewProjection: viewProjection,
                             model: obj.modelMatrix,
                             normalMatrix: obj.modelMatrix.inverse.transpose,
                             baseColor: surface,
                             params: SIMD4(0, camera.distance, 0, 0))
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            // Sculpt Mode's mask, drawn as Blender's mask overlay draws it:
            // the surface darkened where it is masked (overlay opacity 0.75,
            // Blender's default), with the same studio light as vertex paint.
            let masked = scene.mode == .sculpt && !options.xray ? maskBuffer(for: obj, surface: surface) : nil
            let surfacePipeline: MTLRenderPipelineState = options.xray ? meshXrayPipeline : meshPipeline
            if let masked {
                encoder.setRenderPipelineState(attributePipeline)
                encoder.setVertexBuffer(masked, offset: 0, index: 2)
                // Face sets: a colour per triangle, bound for the fragment
                // stage (params.z says so; the mask's buffer stands in where
                // there is none, since the stage declares one).
                let tints = tintBuffer(for: obj)
                var tinted = u
                tinted.params.z = tints == nil ? 0 : 1
                encoder.setFragmentBytes(&tinted, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBuffer(tints ?? masked, offset: 0, index: 3)
                drawSurface(b, index: index, encoder: encoder, shaded: attributeShadedPipeline,
                            resume: attributePipeline)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setRenderPipelineState(surfacePipeline)
            } else if !drawn.isResult, let runs = slotRuns(for: obj) {
                drawSlotted(runs, b, index: index, encoder: encoder,
                            shaded: options.xray ? meshShadedXrayPipeline : meshShadedPipeline,
                            resume: surfacePipeline) { slot in
                    var su = u
                    su.baseColor = solidColour(obj, slot: slot)
                    if options.xray { su.baseColor.w = 0.4 }
                    encoder.setVertexBytes(&su, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&su, length: MemoryLayout<Uniforms>.stride, index: 1)
                }
            } else {
                drawSurface(b, index: index, encoder: encoder,
                            shaded: options.xray ? meshShadedXrayPipeline : meshShadedPipeline,
                            resume: surfacePipeline)
            }
        }
        drawHair(encoder, drawableSize: size, style: options.xray ? .xray : .solid)
        }
        drawWires(encoder, viewProjection: viewProjection)

        // ---- edit mode: Blender overlays the mesh's own elements on top of
        // the shaded surface, so the geometry stays readable while editing.
        // A curve's or a lattice's Edit Mode draws its control points instead
        // (`drawControlCage`): the mesh overlay here would put a vertex dot on
        // every point of the tessellated wire, which Blender cannot select.
        drawEditOverlay(encoder, viewProjection: viewProjection)

        drawEditedPoints(encoder, viewProjection: viewProjection)
        // Grease Pencil strokes, depth-tested against the surfaces (and the
        // stroke being drawn, over everything).
        drawGreasePencil(encoder, viewProjection: viewProjection, drawableSize: size)

        // Depth Default with Opacity, blended over the surfaces back to front;
        // then Depth Front and In Front, over everything.
        drawSmoke(encoder, viewProjection: viewProjection)
        drawImageEmpties(images, pass: .blended, encoder: encoder, viewProjection: viewProjection)
        if options.xray { drawSelectionOutlines() }
        drawImageEmpties(images, pass: .front, encoder: encoder, viewProjection: viewProjection)

        // ---- 3D cursor: Blender draws a crosshair at it, and it is where new
        // objects spawn, so it has to be visible to be useful.
        if options.showOverlays {
            // Where a drag of the Cursor tool has it, until its commit comes
            // back through the mirror; turned as Blender holds it, and drawn
            // as Blender's overlay draws it, over everything (its pass has no
            // depth test) — `CursorGlyph`.
            let c = scene.cursorPreview ?? scene.cursor
            let verts = CursorGlyph.lines(location: c, rotation: CursorGlyph.rotation(scene.cursorState),
                                          view: OverlayView(camera: camera, size: pointSize))
                .map { GridVertex(position: $0.position, color: $0.colour) }
            var u = Uniforms(viewProjection: viewProjection,
                             model: matrix_identity_float4x4,
                             normalMatrix: matrix_identity_float4x4,
                             baseColor: .one,
                             params: SIMD4(camera.far, 0, 0, 0))
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setCullMode(.none)
            if let cursorBuffer = overlayBuffer(verts) {
                encoder.setVertexBuffer(cursorBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: verts.count)
            }
        }

        return (viewProjection, true)
    }

    #if DEBUG
    /// DEBUG launch hooks: the frame the 3D View draws, without its gizmo,
    /// read back as RGBA — how a check sees what is on screen while the
    /// Mac's screen is locked (round 4, group 8's image empties).
    /// `points` is the view's size in points (a fresh renderer has drawn
    /// nothing yet), `scale` pixels per point.
    func captureFrame(points: CGSize? = nil, scale: Int? = nil,
                      clear: MTLClearColor? = nil) -> (width: Int, height: Int, rgba: [UInt8])? {
        if let points { pointSize = points }
        if let clear { lastClearColor = clear }
        let scale = scale ?? (pointSize.width > 0 && lastDrawableWidth > 0
            ? max(1, Int((lastDrawableWidth / pointSize.width).rounded())) : 2)
        let width = max(1, Int(pointSize.width) * scale), height = max(1, Int(pointSize.height) * scale)
        let colourDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        colourDesc.usage = [.renderTarget, .shaderRead]
        colourDesc.storageMode = .shared
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private
        guard let colour = device.makeTexture(descriptor: colourDesc),
              let depth = device.makeTexture(descriptor: depthDesc),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = lastClearColor
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        _ = encodeFrame(encoder, size: CGSize(width: width, height: height))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        bgra.withUnsafeMutableBytes { raw in
            colour.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        for i in stride(from: 0, to: bgra.count, by: 4) { bgra.swapAt(i, i + 2) }
        return (width, height, bgra)
    }
    #endif

    // MARK: the active element

    /// Blender's active element, white over the selection: the last of its
    /// selection order (`EditSelection.history`), as the mirror read it back.
    /// Blender's theme draws the active vertex and edge in Active Vert/Edge
    /// (#FFFFFF) and fills the active face with it at alpha 0.2
    /// (`editmesh_active` #FFFFFF33, userdef_default_theme.c). Without it
    /// nothing on screen said where Pick Shortest Path, Next Active or Side
    /// of Active would start from. Only while the mirror's topology still
    /// describes the cage, which is what Blender's indices are into.
    private func drawActiveElement(_ encoder: MTLRenderCommandEncoder, object obj: BKObject,
                                   cage: MeshData, buffers b: MeshBuffers,
                                   viewProjection: simd_float4x4, normalMatrix: simd_float4x4) {
        let selection = scene.editSelection
        guard let topology = obj.editTopology, topology.describes(cage) else { return }
        let face: Int?
        switch selection.active {
        case .vertex(let v)? where v < cage.vertices.count && scene.selectMode == .vertex:
            var dot = Uniforms(viewProjection: viewProjection, model: obj.modelMatrix,
                               normalMatrix: normalMatrix, baseColor: SIMD4(1, 1, 1, 1),
                               params: SIMD4(7, camera.distance, 0, 0))
            encoder.setRenderPipelineState(pointPipeline)
            encoder.setDepthStencilState(gridDepthState)
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&dot, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&dot, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: v, vertexCount: 1)
            return
        case .edge(let e)? where 2 * e + 1 < topology.blenderEdges.count:
            let ends = [topology.blenderEdges[2 * e], topology.blenderEdges[2 * e + 1]]
            guard ends.allSatisfy({ Int($0) < cage.vertices.count }),
                  let ib = device.makeBuffer(bytes: ends, length: MemoryLayout<UInt32>.stride * 2,
                                             options: .storageModeShared) else { return }
            var lit = Uniforms(viewProjection: viewProjection, model: obj.modelMatrix,
                               normalMatrix: normalMatrix, baseColor: SIMD4(1, 1, 1, 1),
                               params: SIMD4(0, camera.distance, 0, 0))
            encoder.setRenderPipelineState(outlinePipeline)
            encoder.setDepthStencilState(coplanarDepthState)
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&lit, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&lit, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawIndexedPrimitives(type: .line, indexCount: 2, indexType: .uint32,
                                          indexBuffer: ib, indexBufferOffset: 0)
            encoder.setDepthStencilState(gridDepthState)
            return
        case .face(let f)?:
            face = f
        default:
            face = selection.activeFace
        }
        guard scene.selectMode == .face, let face else { return }
        var picked: [UInt32] = []
        for (t, p) in topology.trianglePolygons.enumerated() where Int(p) == face && 3 * t + 2 < cage.indices.count {
            picked += [cage.indices[3 * t], cage.indices[3 * t + 1], cage.indices[3 * t + 2]]
        }
        guard !picked.isEmpty,
              let ib = device.makeBuffer(bytes: picked, length: MemoryLayout<UInt32>.stride * picked.count,
                                         options: .storageModeShared) else { return }
        var fill = Uniforms(viewProjection: viewProjection, model: obj.modelMatrix,
                            normalMatrix: normalMatrix, baseColor: SIMD4(1, 1, 1, 0.2),
                            params: SIMD4(0, camera.distance, 0, 0))
        encoder.setRenderPipelineState(meshXrayPipeline)
        encoder.setDepthStencilState(coplanarDepthState)
        encoder.setCullMode(.back)
        encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
        encoder.setVertexBytes(&fill, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&fill, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: picked.count, indexType: .uint32,
                                      indexBuffer: ib, indexBufferOffset: 0)
    }

    // MARK: curve and lattice Edit Mode

    /// The edited curve's or lattice's cage, in every shading: Wireframe and
    /// Material Preview returned before the Solid pass drew it, while a tap
    /// still picked those points and the Move tool still dragged them.
    /// Edit Mode's overlay on the active mesh: Blender's edges, seams, the
    /// selected edges, faces and vertices, and the active element. Over the
    /// shaded surface, and in Wireframe shading over nothing: there the
    /// selection was not drawn at all and the whole mesh stayed orange
    /// (GitHub issue 4).
    private func drawEditOverlay(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        if scene.mode == .edit, let obj = scene.active, obj.visible, !obj.editsPoints,
           let b = editBuffers(for: obj), let edges = b.edges {
            // The cage: what the selection's indices name (`editBuffers`).
            let cage = obj.editCage
            let model = obj.modelMatrix
            let normalMatrix = model.inverse.transpose
            encoder.setFrontFacing(Self.frontFacing(model))

            // Wireframe over the surface, so every edge is visible — Blender's
            // edges, not the diagonals triangulation left in the viewport's own
            // edge list. A cube edited in Blender has twelve lines on it, and
            // this used to draw eighteen.
            var wire = Uniforms(viewProjection: viewProjection,
                                model: model, normalMatrix: normalMatrix,
                                baseColor: SIMD4(0.05, 0.05, 0.05, 0.9),
                                params: SIMD4(0, camera.distance, 0, 0))
            encoder.setRenderPipelineState(outlinePipeline)
            encoder.setDepthStencilState(gridDepthState)
            encoder.setCullMode(.none)
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&wire, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&wire, length: MemoryLayout<Uniforms>.stride, index: 1)
            if let real = b.realEdges, b.realEdgeCount > 0 {
                encoder.drawIndexedPrimitives(type: .line, indexCount: b.realEdgeCount,
                                              indexType: .uint32, indexBuffer: real,
                                              indexBufferOffset: 0)
            } else {
                encoder.drawIndexedPrimitives(type: .line, indexCount: b.edgeCount,
                                              indexType: .uint32, indexBuffer: edges,
                                              indexBufferOffset: 0)
            }

            // Seams, in Blender's Edge Seam colour (#DB2512), over the wire
            // and under the selection: a selected seam shows as selected, as
            // in Blender. Mark Seam used to change nothing on screen at all.
            if let seams = b.seams, b.seamCount > 0 {
                var seam = wire
                seam.baseColor = SIMD4(0.859, 0.145, 0.071, 1)
                encoder.setDepthStencilState(coplanarDepthState)
                encoder.setVertexBytes(&seam, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&seam, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .line, indexCount: b.seamCount,
                                              indexType: .uint32, indexBuffer: seams,
                                              indexBufferOffset: 0)
                encoder.setDepthStencilState(gridDepthState)
                encoder.setVertexBytes(&wire, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&wire, length: MemoryLayout<Uniforms>.stride, index: 1)
            }

            // Selected edges. Nothing was drawn for these at all, so in Edge
            // mode a tap that worked looked exactly like a tap that did not —
            // the whole mode appeared dead. Orange over the black wire, with a
            // dot at each end: a one-pixel line is thin to aim a finger at, and
            // the dots say which edge of the two meeting at a corner is the
            // selected one.
            let lit = editOverlayIndices(selection: scene.editSelection, cage: cage, edges: edges)
            if let ib = lit.edgeEnds, lit.edgeEndCount > 0 {
                var lit_ = wire
                lit_.baseColor = SIMD4(1.0, 0.627, 0.157, 1)   // BTheme.active
                encoder.setDepthStencilState(coplanarDepthState)
                encoder.setVertexBytes(&lit_, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&lit_, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .line, indexCount: lit.edgeEndCount,
                                              indexType: .uint32, indexBuffer: ib,
                                              indexBufferOffset: 0)
                if let dotsBuffer = lit.edgeDots, lit.edgeDotCount > 0 {
                    var dots = lit_
                    dots.params.x = 6
                    encoder.setRenderPipelineState(pointPipeline)
                    encoder.setVertexBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
                    // One call for every end: one call an end was 160,000
                    // calls a frame with a dense mesh all selected.
                    encoder.drawIndexedPrimitives(type: .point, indexCount: lit.edgeDotCount,
                                                  indexType: .uint32, indexBuffer: dotsBuffer,
                                                  indexBufferOffset: 0)
                    encoder.setRenderPipelineState(outlinePipeline)
                }
                encoder.setDepthStencilState(gridDepthState)
            }

            // Selected faces, tinted on top of the surface. Blender fills them
            // so a face selection is visible without hunting for orange dots at
            // its corners.
            do {
                if let ib = lit.faces, lit.faceCount > 0 {
                    var fill = Uniforms(viewProjection: viewProjection,
                                        model: model, normalMatrix: normalMatrix,
                                        baseColor: SIMD4(1.0, 0.63, 0.16, 0.45),
                                        params: SIMD4(0, camera.distance, 0, 0))
                    encoder.setRenderPipelineState(meshXrayPipeline)
                    encoder.setDepthStencilState(coplanarDepthState)
                    encoder.setCullMode(.back)
                    encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                    encoder.setVertexBytes(&fill, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&fill, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: lit.faceCount,
                                                  indexType: .uint32, indexBuffer: ib,
                                                  indexBufferOffset: 0)
                }
            }

            // Vertex dots. Blender shows them black when unselected and orange
            // when selected, so the two passes differ only in colour.
            if scene.selectMode == .vertex {
                var dots = Uniforms(viewProjection: viewProjection,
                                    model: model, normalMatrix: normalMatrix,
                                    baseColor: SIMD4(0.0, 0.0, 0.0, 1),
                                    params: SIMD4(5, camera.distance, 0, 0))
                encoder.setRenderPipelineState(pointPipeline)
                encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
                encoder.setVertexBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
                if b.hiddenVertexCount > 0 {
                    // Blender draws no dot for a hidden vertex.
                    if let shown = b.shownVertices, b.shownVertexCount > 0 {
                        encoder.drawIndexedPrimitives(type: .point, indexCount: b.shownVertexCount,
                                                      indexType: .uint32, indexBuffer: shown,
                                                      indexBufferOffset: 0)
                    }
                } else {
                    encoder.drawPrimitives(type: .point, vertexStart: 0,
                                           vertexCount: cage.vertices.count)
                }

                // Selected vertices, drawn one at a time so only they light up.
                if let ib = lit.vertices, lit.vertexCount > 0 {
                    var orange = dots
                    orange.baseColor = SIMD4(1.0, 0.627, 0.157, 1)   // BTheme.active
                    orange.params.x = 7
                    encoder.setVertexBytes(&orange, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&orange, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.drawIndexedPrimitives(type: .point, indexCount: lit.vertexCount,
                                                  indexType: .uint32, indexBuffer: ib,
                                                  indexBufferOffset: 0)
                }
            }
            drawActiveElement(encoder, object: obj, cage: cage, buffers: b,
                              viewProjection: viewProjection, normalMatrix: normalMatrix)
        }
    }

    /// The index buffers Edit Mode's selection is drawn from, kept until the
    /// selection or the cage changes.
    ///
    /// They were rebuilt in every frame — the selected edges sorted, each
    /// selected vertex and each edge end drawn with a call of its own — so a
    /// dense mesh with everything selected took tens of milliseconds a frame
    /// with nothing changing.
    private struct EditOverlayIndices {
        var selection = EditSelection()
        var cageEdges: MTLBuffer?
        var counts = (0, 0, 0)
        var edgeEnds: MTLBuffer?, edgeEndCount = 0
        var edgeDots: MTLBuffer?, edgeDotCount = 0
        var faces: MTLBuffer?, faceCount = 0
        var vertices: MTLBuffer?, vertexCount = 0
    }
    private var editOverlay = EditOverlayIndices()

    private func editOverlayIndices(selection: EditSelection, cage: MeshData, edges: MTLBuffer) -> EditOverlayIndices {
        let counts = (cage.edges.count, cage.indices.count, cage.vertices.count)
        if editOverlay.cageEdges === edges, editOverlay.counts == counts,
           editOverlay.selection.edges == selection.edges, editOverlay.selection.faces == selection.faces,
           editOverlay.selection.vertices == selection.vertices {
            // The same sets in new storage compare element by element once,
            // and by identity from the next frame on.
            editOverlay.selection = selection
            return editOverlay
        }
        var made = EditOverlayIndices()
        made.selection = selection
        made.cageEdges = edges
        made.counts = counts
        func buffer(_ indices: [UInt32]) -> MTLBuffer? {
            indices.isEmpty ? nil : device.makeBuffer(bytes: indices, length: MemoryLayout<UInt32>.stride * indices.count,
                                                      options: .storageModeShared)
        }
        var ends: [UInt32] = []
        ends.reserveCapacity(selection.edges.count * 2)
        var isEnd = [Bool](repeating: false, count: cage.vertices.count)
        var dots: [UInt32] = []
        for e in selection.edges {
            let base = e * 2
            guard base >= 0, base + 1 < cage.edges.count else { continue }
            for v in [cage.edges[base], cage.edges[base + 1]] {
                ends.append(v)
                if Int(v) < isEnd.count, !isEnd[Int(v)] { isEnd[Int(v)] = true; dots.append(v) }
            }
        }
        made.edgeEnds = buffer(ends); made.edgeEndCount = made.edgeEnds == nil ? 0 : ends.count
        made.edgeDots = buffer(dots); made.edgeDotCount = made.edgeDots == nil ? 0 : dots.count
        var picked: [UInt32] = []
        picked.reserveCapacity(selection.faces.count * 3)
        for f in selection.faces {
            let base = f * 3
            guard base >= 0, base + 2 < cage.indices.count else { continue }
            picked += [cage.indices[base], cage.indices[base + 1], cage.indices[base + 2]]
        }
        made.faces = buffer(picked); made.faceCount = made.faces == nil ? 0 : picked.count
        let chosen = selection.vertices.filter { $0 >= 0 && $0 < cage.vertices.count }.map { UInt32($0) }
        made.vertices = buffer(chosen); made.vertexCount = made.vertices == nil ? 0 : chosen.count
        editOverlay = made
        return made
    }

    private func drawEditedPoints(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        if let (obj, cage) = scene.editedPoints, obj.visible {
            drawControlCage(encoder, cage: cage, model: obj.modelMatrix, viewProjection: viewProjection)
        }
        drawCutPreview(encoder, viewProjection: viewProjection)
    }

    /// Loop Cut's ring and the Knife's path (`BKScene.cutPreview`), in every
    /// shading and over everything, as Blender draws its loop cut preview
    /// with the depth test off (`EDBM_preselect_edgering_draw`) in the
    /// theme's Gizmo Primary yellow. Only while it is still about the mesh on
    /// screen (`CutPreview.holds`).
    private func drawCutPreview(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        guard scene.mode == .edit, let preview = scene.cutPreview, preview.holds(for: scene.active) else { return }
        let yellow = SIMD4<Float>(0.961, 0.945, 0.302, 1)
        var u = Uniforms(viewProjection: viewProjection, model: matrix_identity_float4x4,
                         normalMatrix: matrix_identity_float4x4, baseColor: .one,
                         // The grid shader fades by distance from the world
                         // origin; a huge radius keeps these at full strength.
                         params: SIMD4(1e9, 0, 0, 0))
        encoder.setCullMode(.none)
        if !preview.lines.isEmpty, let buffer = overlayBuffer(preview.lines.map { GridVertex(position: $0, color: yellow) }) {
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: preview.lines.count)
        }
        guard !preview.points.isEmpty else { return }
        let vertices = preview.points.map { MeshVertex($0, SIMD3(0, 0, 1)) }
        guard let vertexBuffer = device.makeBuffer(bytes: vertices,
                                                   length: MemoryLayout<MeshVertex>.stride * vertices.count,
                                                   options: .storageModeShared) else { return }
        var dots = Uniforms(viewProjection: viewProjection, model: matrix_identity_float4x4,
                            normalMatrix: matrix_identity_float4x4, baseColor: yellow,
                            params: SIMD4(8, 0, 0, 0))
        encoder.setRenderPipelineState(pointPipeline)
        encoder.setDepthStencilState(overlayDepthState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: vertices.count)
    }

    /// The control points of the curve or lattice being edited, its handles
    /// and its grid (`ControlCageOverlay`), over everything: they are what a
    /// tap and the gizmo act on, and a point hidden behind the surface it
    /// bevels would be one nobody can reach.
    private func drawControlCage(_ encoder: MTLRenderCommandEncoder, cage: ControlCage,
                                 model: simd_float4x4, viewProjection: simd_float4x4) {
        guard cage.count > 0 else { return }
        let overlay = ControlCageOverlay(cage)
        let world = cage.positions.map { (model * SIMD4($0, 1)).xyz }
        var lines: [GridVertex] = []
        lines.reserveCapacity(overlay.lines.count * 2)
        for line in overlay.lines {
            lines.append(GridVertex(position: world[line.a], color: line.colour))
            lines.append(GridVertex(position: world[line.b], color: line.colour))
        }
        var u = Uniforms(viewProjection: viewProjection, model: matrix_identity_float4x4,
                         normalMatrix: matrix_identity_float4x4, baseColor: .one,
                         // The grid shader fades by distance from the world
                         // origin; a huge radius keeps these at full strength.
                         params: SIMD4(1e9, 0, 0, 0))
        encoder.setCullMode(.none)
        if let buffer = overlayBuffer(lines) {
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setDepthStencilState(overlayDepthState)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lines.count)
        }

        // The dots: one draw per colour, through an index buffer of the
        // visible points that wear it.
        let vertices = world.map { MeshVertex($0, SIMD3(0, 0, 1)) }
        guard let vertexBuffer = device.makeBuffer(bytes: vertices,
                                                   length: MemoryLayout<MeshVertex>.stride * vertices.count,
                                                   options: .storageModeShared) else { return }
        encoder.setRenderPipelineState(pointPipeline)
        encoder.setDepthStencilState(overlayDepthState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        for group in overlay.dots where !group.points.isEmpty {
            guard let ib = device.makeBuffer(bytes: group.points,
                                             length: MemoryLayout<UInt32>.stride * group.points.count,
                                             options: .storageModeShared) else { continue }
            var dots = Uniforms(viewProjection: viewProjection, model: matrix_identity_float4x4,
                                normalMatrix: matrix_identity_float4x4, baseColor: group.colour,
                                params: SIMD4(group.colour == ControlCageOverlay.selected ? 9 : 7, 0, 0, 0))
            encoder.setVertexBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&dots, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawIndexedPrimitives(type: .point, indexCount: group.points.count, indexType: .uint32,
                                          indexBuffer: ib, indexBufferOffset: 0)
        }
    }

    /// The gizmo overlay and the present/commit tail, shared by the solid
    /// path and the vertex-attribute path so neither can forget one of them.
    private func drawGizmoAndFinish(encoder: MTLRenderCommandEncoder,
                                    commands: MTLCommandBuffer,
                                    drawable: CAMetalDrawable,
                                    viewProjection: simd_float4x4) {
        // ---- transform gizmo
        //
        // Drawn last and with depth testing off, so it stays reachable even
        // when it is buried inside the model it is transforming. Blender does
        // the same: a gizmo you cannot grab is not a gizmo.
        for (index, mode) in [gizmoMode, gizmoSecondMode].enumerated() {
          if options.showGizmos, let mode,
           let gizmo = TransformGizmo.make(mode: mode, scene: scene, options: options,
                                           camera: camera, size: pointSize) {
            var verts = gizmo.triangles(eye: camera.eye,
                                        highlighted: !gizmoHighlightBoxes && (index == 1) == gizmoHighlightSecond
                                            ? gizmoHighlight : nil)
            if index == 0, gizmoSecondMode != nil {
                // Sculpt Mode's Transform: a scale box on each arrow's shaft.
                verts += gizmo.scaleBoxes(eye: camera.eye, highlighted: gizmoHighlightBoxes ? gizmoHighlight : nil)
            }
            if let vertexBuffer = overlayBuffer(verts) {
                var u = Uniforms(viewProjection: viewProjection,
                                 model: matrix_identity_float4x4,
                                 normalMatrix: matrix_identity_float4x4,
                                 baseColor: .one,
                                 // The grid shader fades by distance from the
                                 // world origin; a huge radius pins the gizmo
                                 // at full opacity wherever the object sits.
                                 params: SIMD4(1e9, 0, 0, 0))
                encoder.setRenderPipelineState(gridPipeline)
                encoder.setDepthStencilState(overlayDepthState)
                encoder.setCullMode(.none)
                encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts.count)
            }
          }
        }

        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()

    }


    // MARK: offscreen render

    /// Renders the scene to an image at an arbitrary size.
    ///
    /// This is the viewport's own PBR pass at higher resolution, not a render
    /// engine: no ray tracing, no shadows, no global illumination. It is closer
    /// in spirit to Eevee's rasteriser than to Cycles, and much simpler than
    /// either — worth saying, because "Render" implies more than this does.
    func renderOffscreen(width: Int, height: Int) -> [UInt8]? {
        let colourDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        colourDesc.usage = [.renderTarget, .shaderRead]
        colourDesc.storageMode = .shared

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private

        guard let colour = device.makeTexture(descriptor: colourDesc),
              let depth = device.makeTexture(descriptor: depthDesc),
              let commands = queue.makeCommandBuffer()
        else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        // Blender's default world grey, so the render is not on a viewport grid.
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.05,
                                                            blue: 0.05, alpha: 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setFrontFacing(.counterClockwise)
        encoder.setRenderPipelineState(pbrPipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.back)
        bindEnvironment(encoder, lit: false)

        let aspect = Float(width) / Float(max(height, 1))
        let viewProjection = camera.viewProjection(aspect: aspect)
        let eye = camera.eye

        // `hide_render` is honoured here and nowhere else: an object hidden
        // from renders still draws in the viewport, which is exactly what
        // separates the Outliner's camera column from its eye.
        for obj in scene.objects where obj.visible && !obj.hideRender {
            // Loose edges do not render in Blender either.
            guard let b = buffers(for: obj), let index = b.index else { continue }
            encoder.setFrontFacing(Self.frontFacing(obj.modelMatrix))
            let m = obj.material
            let connected = obj.shaderGraph.isConnected
            let albedo = texture(for: obj)
            var u = PBRUniforms(
                viewProjection: viewProjection,
                model: obj.modelMatrix,
                normalMatrix: obj.modelMatrix.inverse.transpose,
                baseColor: connected ? m.baseColor : SIMD4(0, 0, 0, 1),
                emission: SIMD4(m.emission.x, m.emission.y, m.emission.z,
                                connected ? m.emissionStrength : 0),
                params: SIMD4(m.metallic, m.roughness, m.ior, camera.distance),
                cameraPos: SIMD4(eye.x, eye.y, eye.z, albedo == nil ? 0 : 1))
            Self.bindNoVolume(encoder)
            encoder.setFragmentTexture(albedo, index: 0)
            encoder.setFragmentSamplerState(linearSampler, index: 0)
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<PBRUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<PBRUniforms>.stride, index: 1)
            // By Blender's face or corner normals where it shades by them, as
            // Material Preview does: a flat or custom-normal mesh rendered
            // smooth otherwise.
            drawSurface(b, index: index, encoder: encoder, shaded: pbrShadedPipeline, resume: pbrPipeline)
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()

        // Read back and swap BGRA to RGBA, which is what TextureImage holds.
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            colour.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes.swapAt(i, i + 2)
        }
        return bytes
    }

    /// Objects with edges and no faces — a wire circle, an unfilled curve,
    /// an edge-only mesh — drawn as lines, the only way they can be seen.
    ///
    /// Blender's colours for a wire object in object mode: the theme's Wire
    /// (black) when unselected, Object Selected and Active Object orange when
    /// selected, the same two the selection outline uses. Edit mode draws the
    /// active one's edges again on top, as it does for any mesh.
    /// A mesh whose faces Solid shading leaves out: a gas Fluid domain holding
    /// smoke (Blender's workbench skips a domain's surface for its volume, and
    /// the smoke pass outlines its box). Not the
    /// object being edited, whose faces the edit overlay stands on.
    func drawsAsWire(_ obj: BKObject) -> Bool {
        guard !obj.mesh.indices.isEmpty, !(scene.mode == .edit && obj.id == scene.activeID) else { return false }
        return scene.smokeVolumes.contains { $0.name == obj.name }
    }

    private func drawWires(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        // Blender's wireframe overlay draws these, and only Wireframe shading
        // (which draws every edge before this is reached) shows them with the
        // overlays hidden. See ObjectOverlayPicking.object, which takes them
        // by the same rule.
        guard options.showOverlays else { return }
        var pipelineSet = false
        // Those with In Front on go last and untested against depth, so an
        // armature's bones show through the mesh round them.
        // A smoke domain's box is the smoke pass's own (its mesh is Blender's triangulated bounds).
        let wires = scene.objects.filter { o in
            o.visible && (o.mesh.isWire || (drawsAsWire(o) && !scene.smokeVolumes.contains { $0.name == o.name })) }
        for obj in wires.filter({ !$0.inFront }) + wires.filter(\.inFront) {
            guard let b = buffers(for: obj), b.index == nil || drawsAsWire(obj), let edges = b.edges else { continue }
            if !pipelineSet {
                encoder.setRenderPipelineState(outlinePipeline)
                encoder.setCullMode(.none)
                pipelineSet = true
            }
            encoder.setDepthStencilState(obj.inFront ? overlayDepthState : depthState)
            let selected = scene.selection.contains(obj.id)
            let colour: SIMD4<Float> = selected
                ? (obj.id == scene.activeID ? SIMD4(1.000, 0.627, 0.157, 1)
                                            : SIMD4(0.929, 0.341, 0.000, 1))
                // Hover: the active orange at 45% over the wire's black, mixed
                // here. outlinePipeline does not blend, so an alpha of 0.45
                // was dropped and a hovered wire drew as the active object.
                : (obj.id == scene.hoveredID ? SIMD4(0.45, 0.282, 0.071, 1)
                                             : SIMD4(0, 0, 0, 1))
            var u = Uniforms(viewProjection: viewProjection,
                             model: obj.modelMatrix,
                             normalMatrix: obj.modelMatrix.inverse.transpose,
                             baseColor: colour,
                             params: SIMD4(0, camera.distance, 0, 0))
            encoder.setVertexBuffer(b.vertex, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawIndexedPrimitives(type: .line, indexCount: b.edgeCount,
                                          indexType: .uint32, indexBuffer: edges,
                                          indexBufferOffset: 0)
        }
    }

    // MARK: picking

    /// The winding Metal is to treat as front-facing for an object drawn
    /// with `model`. Blender's faces wind anticlockwise seen from outside,
    /// and a matrix with a negative determinant — a scale of -1 on one axis,
    /// or on all three — turns every face's winding round on screen. Blender
    /// flips its front face for such an object (its draw manager tests the
    /// object's negative scale), so a face turned towards the view is still
    /// the one drawn. This renderer kept anticlockwise for every object, and
    /// culled the faces towards the view of a mirrored object while its
    /// region select, which flips (`DepthBuffer`), took them (round 3's
    /// review).
    static func frontFacing(_ model: simd_float4x4) -> MTLWinding {
        #if DEBUG
        if debugOldWinding { return .counterClockwise }
        #endif
        return FaceWinding.isMirrored(model) ? .clockwise : .counterClockwise
    }

    /// What the surface passes (Solid, Material Preview, Weight and Vertex
    /// Paint) cull: nothing, as Blender's 3D View by default
    /// (`FaceWinding.cullsBackFaces` has the measurement); a material's own
    /// Backface Culling is off by default too. This renderer culled back
    /// faces in Solid mode, so an open mesh seen from behind drew nothing
    /// where Blender draws the face, while region select took it. A back
    /// face is lit from its own side (`facing_normal` in Shaders.metal), so
    /// the front face still matters (`frontFacing`).
    static var surfaceCull: MTLCullMode {
        #if DEBUG
        if debugCullBackFaces { return .back }
        #endif
        return FaceWinding.cullsBackFaces ? .back : .none
    }

    #if DEBUG
    /// `-object-ops culling:old`: back faces culled, as this renderer did
    /// before (`surfaceCull`), the in-app negative control for
    /// `-textimage-ops capture:`; `culling:blender` puts Blender's back.
    nonisolated(unsafe) static var debugCullBackFaces = false

    /// `-object-ops winding:old`: the rule this renderer had before the flip,
    /// anticlockwise for every object, so the app itself can show what the
    /// flip changes (`render-stats` before and after); `winding:blender`
    /// puts the flip back.
    nonisolated(unsafe) static var debugOldWinding = false

    /// `-object-ops shading:old`: every surface drawn by its vertex normals,
    /// as this renderer drew it before Blender's face and corner normals were
    /// carried (`drawSurface`), the in-app negative control for `view-stats`;
    /// `shading:blender` puts Blender's back.
    nonisolated(unsafe) static var debugVertexNormalsOnly = false
    #endif

    /// Ray-casts into the scene and returns the nearest object under the point.
    /// The meshes are tested by `ObjectPicker`, in world distance, and hair by
    /// its strands (`hairHitTest`, which has what `hovering` and `cycles` do).
    func hitTest(ndc: SIMD2<Float>, aspect: Float, hovering: Bool = false, cycles: Bool = true) -> BKObject? {
        if let overlay = overlayHitTest(ndc: ndc) { return overlay }
        if let strokes = greasePencilHitTest(ndc: ndc, aspect: aspect) { return strokes }
        let (origin, direction) = camera.ray(atNDC: ndc, aspect: aspect)
        let mesh = ObjectPicker.nearest(in: scene.objects, origin: origin, direction: direction)
        return hairHitTest(ndc: ndc, aspect: aspect, over: mesh, hovering: hovering, cycles: cycles) ?? mesh
    }

    /// Picks a mesh element on the active object, for edit mode.
    ///
    /// The choosing is `MeshPicker`'s, which measures in points rather than in
    /// clip space so the radius is a fingertip and the same size in both
    /// directions; this puts the tap into the object's own space for it.
    func hitTestElement(ndc: SIMD2<Float>, aspect: Float, mode: MeshSelectMode,
                        viewSize: SIMD2<Float>) -> MeshPicker.Hit {
        guard let obj = scene.active else { return MeshPicker.Hit() }
        let model = obj.modelMatrix
        let inv = model.inverse
        let (origin, direction) = camera.ray(atNDC: ndc, aspect: aspect)
        let localRay = (origin: (inv * SIMD4(origin, 1)).xyz,
                        direction: normalize((inv * SIMD4(direction, 0)).xyz))
        // On the cage, as Blender picks on its edit mesh: in the simulator the
        // Swift stack's output numbers its vertices differently — a Mirror
        // with Bisect renumbered 22 of the first 24, and a drag moved a hidden
        // base vertex instead of the one tapped (round 2's review).
        return MeshPicker.pick(mesh: obj.editCage, topology: obj.editTopology, mode: mode,
                               ndc: ndc, viewSize: viewSize,
                               viewProjection: camera.viewProjection(aspect: aspect) * model,
                               eye: (inv * SIMD4(camera.eye, 1)).xyz,
                               viewDirection: camera.isOrthographic ? localRay.direction : nil,
                               ray: localRay)
    }

    /// The nearest point where a ray meets one object's surface, in that
    /// object's local space, with the face normal there. Sculpting needs both.
    func surfaceHit(ndc: SIMD2<Float>, aspect: Float,
                    on obj: BKObject) -> (localPoint: SIMD3<Float>, normal: SIMD3<Float>)? {
        let (origin, direction) = camera.ray(atNDC: ndc, aspect: aspect)
        let model = obj.modelMatrix
        let inv = model.inverse
        let lo = (inv * SIMD4(origin, 1)).xyz
        let ld = normalize((inv * SIMD4(direction, 0)).xyz)

        let mesh = obj.mesh
        var best: (t: Float, normal: SIMD3<Float>)?
        var i = 0
        while i + 2 < mesh.indices.count {
            let a = mesh.vertices[Int(mesh.indices[i])].position
            let b = mesh.vertices[Int(mesh.indices[i + 1])].position
            let c = mesh.vertices[Int(mesh.indices[i + 2])].position
            if let t = rayTriangle(lo, ld, a, b, c), t > 0 {
                if best == nil || t < best!.t {
                    best = (t, normalize(cross(b - a, c - a)))
                }
            }
            i += 3
        }
        guard let best else { return nil }
        // Return the normal in world space; the caller maps it back.
        let worldNormal = normalize((model.inverse.transpose * SIMD4(best.normal, 0)).xyz)
        return (lo + ld * best.t, worldNormal)
    }

    /// Möller–Trumbore, two-sided so back faces still register a hit.
    private func rayTriangle(_ o: SIMD3<Float>, _ d: SIMD3<Float>,
                             _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float? {
        let e1 = b - a, e2 = c - a
        let p = cross(d, e2)
        let det = dot(e1, p)
        guard abs(det) > 1e-7 * length(e1) * length(e2) else { return nil }
        let invDet = 1 / det
        let t0 = o - a
        let u = dot(t0, p) * invDet
        guard u >= 0, u <= 1 else { return nil }
        let q = cross(t0, e1)
        let v = dot(d, q) * invDet
        guard v >= 0, u + v <= 1 else { return nil }
        return dot(e2, q) * invDet
    }
}
