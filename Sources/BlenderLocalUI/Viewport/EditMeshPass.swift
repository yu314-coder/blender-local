import Foundation
import Metal
import simd

/// Matches `struct EditMeshUniforms` in EditMesh.metal.
struct EditMeshUniforms {
    var viewProjection, model, normal: simd_float4x4
    var selected, plain, active, eye, screen: SIMD4<Float>
    var flags: SIMD4<UInt32>
}

/// Blender's colours for these lines, linear. Blender Dark and Blender Light
/// have the same ones but for the unselected faces' (userdef_default_theme.c,
/// Blender_Light.xml).
enum EditMeshColour {
    static let plain = linear(0x000000)           // Wire Edit, Vertex
    static let vertex = linear(0xFF7A00)          // Vertex Select
    static let edge = linear(0xFF9900)            // Edge Select
    static let edgeMode = linear(0xFFD800)        // Edge Mode Select
    static let face = linear(0xFFA300, 0.2)       // Face Select
    static let faceMode = linear(0xFFB700, 0.2)   // Face Mode Select
    static let active = linear(0xFFFFFF)          // Active Vert/Edge/Face
    static let seam = linear(0xDB2512)            // Edge Seam
    static let plainFace = linear(0xFFFFFF, 2 / 255), plainFaceLight = linear(0x000000, 18 / 255)   // Face
    static let activeObject = linear(0xFFA028)    // Active Object
    static let selectedObject = linear(0xED5700)  // Object Selected
    static let hoveredObject = linear(0x734812)   // The app's own: Active Object at 45% over black

    /// The active face: half of a selected one's colour and half of the
    /// active colour (`EDIT_MESH_face_color`).
    static let activeFace: SIMD4<Float> = {
        var c = (faceMode + active) / 2
        c.w = faceMode.w
        return c
    }()

    static func linear(_ hex: UInt32, _ alpha: Float = 1) -> SIMD4<Float> {
        func channel(_ shift: UInt32) -> Float {
            let s = Float((hex >> shift) & 0xFF) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return SIMD4(channel(16), channel(8), channel(0), alpha)
    }

    /// The view's own background, by the curve the shader reads the screen
    /// with (`toLinear`).
    static func background(_ c: MTLClearColor) -> SIMD4<Float> {
        SIMD4(Float(pow(c.red, 2.2)), Float(pow(c.green, 2.2)), Float(pow(c.blue, 2.2)), 1)
    }
}

/// Where a mesh in Edit Mode is drawn.
struct EditMeshView {
    var viewProjection, model, normal: simd_float4x4
    /// Where the view is from; in an orthographic one, w 0, which way.
    var eye: SIMD4<Float>
    var pixels: SIMD2<Float>
    var pixelsPerPoint: Float
    /// How much nearer than its surface an edge is drawn, in clip depth: an
    /// eighth of a percent of the way to it, and in an orthographic view half
    /// a percent of the view's distance (`GPU_polygon_offset_calc`).
    var nearer: Float

    init(camera: ViewportCamera, viewProjection: simd_float4x4, model: simd_float4x4, pixels: CGSize,
         pixelsPerPoint: Float) {
        self.viewProjection = viewProjection
        self.model = model
        normal = model.inverse.transpose
        eye = camera.isOrthographic ? SIMD4(camera.eye - camera.target, 0) : SIMD4(camera.eye, 1)
        self.pixels = SIMD2(Float(pixels.width), Float(pixels.height))
        self.pixelsPerPoint = pixelsPerPoint
        nearer = camera.isOrthographic ? 0.005 * camera.distance / (2 * camera.far)
            : 0.00125 * camera.near * camera.far / (camera.far - camera.near)
    }
}

/// An object's wireframe, in the renderer's buffers.
struct ObjectWire {
    /// What `edges` counts in, when its ends are not vertices but corners of
    /// the mesh's faces (`MeshData.faceEnds`): the index buffer, and the
    /// normals those faces are shaded with, nil for the vertices' own.
    struct Faces {
        var corners: MTLBuffer
        var shading: MTLBuffer?
        var domain: UInt32
    }

    var vertices: MTLBuffer
    /// Two ends an edge, and how many edges to draw of them.
    var edges: MTLBuffer
    var count: Int
    var faces: Faces?
    /// Linear. `rim` is the colour of an edge whose surface is seen edge-on,
    /// and one that faces the view goes 0.35 of the way to `facing`; nil for
    /// an object with no faces, all of it in `rim`.
    var rim: SIMD4<Float>
    var facing: SIMD4<Float>?
    var view: EditMeshView
    /// Over everything drawn so far.
    var inFront = false
}

/// A mesh in Edit Mode, in the renderer's buffers.
struct EditMeshBuffers {
    var vertices: MTLBuffer
    /// Two vertex numbers an edge.
    var edges: MTLBuffer?
    var seams: MTLBuffer?
    var seamEnds = 0
    /// The vertices that get a dot: the first `dotCount`, or where Blender
    /// has hidden some, those `dots` names.
    var dots: MTLBuffer?
    var dotCount = 0
    /// The mesh's surface, in X-Ray and Wireframe: what is behind it is drawn
    /// too, at half strength. Its depth is left in the depth buffer.
    var surface: (vertices: MTLBuffer, corners: MTLBuffer)?
}

/// What of a mesh is selected, in the buffers the pass draws it from. They
/// are made again when the selection or the mesh changes and not each frame:
/// that took tens of milliseconds on a dense mesh with everything selected.
struct EditMeshSelection {
    private(set) var mode = MeshSelectMode.vertex
    fileprivate private(set) var edges = EditMeshEdges(), loose = EditMeshEdges()
    /// The corners of the selected triangles, of the active face's, and of
    /// all others where those have a colour too.
    fileprivate private(set) var faces: MTLBuffer?, activeFace: MTLBuffer?, plainFaces: MTLBuffer?
    /// A byte a vertex, in Vertex select mode.
    fileprivate private(set) var vertices: MTLBuffer?

    private var selection = EditSelection()
    private var list: MTLBuffer?, counts: [Int] = [], real = Set<Int>()
    private var plain: [UInt8] = [], looseEnds: [UInt32] = [], tintsAll = false

    /// `edges`: the buffer `cage.edges` is in. `wireframe`: Wireframe shading,
    /// where every face has a faint colour, as in Face select mode.
    mutating func follow(_ selection: EditSelection, mode: MeshSelectMode, wireframe: Bool, cage: MeshData,
                         edges list: MTLBuffer?, topology: EditTopology?, device: MTLDevice) {
        let counts = [cage.vertices.count, cage.edges.count, cage.indices.count,
                      topology?.blenderEdges.count ?? 0, topology?.hiddenVertices.count ?? 0]
        // Blender's edges, not the diagonals triangulation left in the
        // viewport's own list: a cube edited in Blender has twelve.
        let real = topology?.realEdges ?? []
        let sameMesh = self.list === list && self.counts == counts && self.real == real
        let tintsAll = wireframe || mode == .face
        let same = sameMesh && self.mode == mode && self.tintsAll == tintsAll && self.selection.matches(selection)
        // The same sets in new storage compare element by element once, and
        // by identity from the next frame on.
        (self.real, self.selection) = (real, selection)
        if same { return }
        (self.mode, self.tintsAll) = (mode, tintsAll)
        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            values.withUnsafeBytes { bytes in
                bytes.baseAddress.flatMap { bytes.isEmpty ? nil : device.makeBuffer(bytes: $0, length: bytes.count) }
            }
        }
        // What the mirror numbered: for a mesh that has changed since, its
        // polygons and Blender's edge numbers name something else.
        let known = topology.flatMap { $0.describes(cage) ? $0 : nil }
        if !sameMesh {
            self.list = list
            self.counts = counts
            plain = [UInt8](repeating: real.isEmpty ? 1 : 0, count: cage.edges.count / 2)
            for e in real where e >= 0 && e < plain.count { plain[e] = 1 }
            looseEnds = known.map { Self.looseEdges($0, cage: cage) } ?? []
            loose.ends = buffer(looseEnds)
            edges.ends = list
        }

        // The active face, a Blender polygon, and the edges drawn white: its
        // own, or the active edge.
        var polygon: Int?, white = Set<SIMD2<UInt32>>()
        if mode == .face, known != nil {
            if case .face(let f)? = selection.active { polygon = f } else { polygon = selection.activeFace }
        }
        if mode == .edge, case .edge(let e)? = selection.active, let ends = known?.blenderEdges, e >= 0, 2 * e + 1 < ends.count {
            white = [Self.side(ends[2 * e], ends[2 * e + 1])]
        }
        var triangles = [UInt8](repeating: 0, count: cage.indices.count / 3)   // 1 selected, 2 active
        for f in selection.faces where f >= 0 && f < triangles.count {
            guard let polygon, let known, Int(known.trianglePolygons[f]) == polygon else { triangles[f] = 1; continue }
            triangles[f] = 2
            // A side two of its triangles share is a diagonal.
            let c = cage.indices[3 * f...3 * f + 2]
            for (a, b) in zip(c, [c[c.startIndex + 1], c[c.startIndex + 2], c[c.startIndex]]) {
                let side = Self.side(a, b)
                if white.remove(side) == nil { white.insert(side) }
            }
        }
        func corners(_ state: UInt8) -> MTLBuffer? {
            var list: [UInt32] = []
            list.reserveCapacity(3 * triangles.lazy.filter { $0 == state }.count)
            for f in triangles.indices where triangles[f] == state {
                list.append(cage.indices[3 * f])
                list.append(cage.indices[3 * f + 1])
                list.append(cage.indices[3 * f + 2])
            }
            return buffer(list)
        }
        faces = corners(1)
        activeFace = polygon == nil ? nil : corners(2)
        plainFaces = tintsAll ? corners(0) : nil

        var states = plain, looseStates = [UInt8](repeating: 1, count: looseEnds.count / 2)
        var dots: [UInt8] = []
        if mode == .vertex {
            dots = [UInt8](repeating: 0, count: cage.vertices.count)
            for v in selection.vertices where v >= 0 && v < dots.count { dots[v] = 1 }
            if case .vertex(let v)? = selection.active, known != nil, v >= 0, v < dots.count { dots[v] = 2 }
        } else {
            for e in selection.edges where e >= 0 && e < states.count {
                states[e] = !white.isEmpty && white.contains(Self.side(cage.edges[2 * e], cage.edges[2 * e + 1])) ? 3 : 2
            }
            // The selection has no number for a loose edge: by its two ends.
            for e in looseStates.indices {
                let a = looseEnds[2 * e], b = looseEnds[2 * e + 1]
                guard selection.vertices.contains(Int(a)), selection.vertices.contains(Int(b)) else { continue }
                looseStates[e] = white.contains(Self.side(a, b)) ? 3 : 2
            }
        }
        edges.states = buffer(states)
        loose.states = buffer(looseStates)
        vertices = buffer(dots)
    }

    private static func side(_ a: UInt32, _ b: UInt32) -> SIMD2<UInt32> { SIMD2(min(a, b), max(a, b)) }

    /// Blender's edges no face uses, which a list made from triangles does
    /// not have. An edge only hidden faces use looks the same from here, so
    /// none are drawn while anything is hidden.
    private static func looseEdges(_ topology: EditTopology, cage: MeshData) -> [UInt32] {
        let all = topology.blenderEdges
        guard !topology.realEdges.isEmpty, all.count > 2 * topology.realEdges.count,
              topology.hiddenVertices.isEmpty else { return [] }
        var shown = [Bool](repeating: false, count: topology.polygonCount)
        for p in topology.trianglePolygons where Int(p) < shown.count { shown[Int(p)] = true }
        guard shown.allSatisfy({ $0 }) else { return [] }
        var used = Set<SIMD2<UInt32>>(minimumCapacity: cage.edges.count / 2)
        for e in 0..<cage.edges.count / 2 { used.insert(side(cage.edges[2 * e], cage.edges[2 * e + 1])) }
        var ends: [UInt32] = []
        for e in 0..<all.count / 2 where !used.contains(side(all[2 * e], all[2 * e + 1])) {
            let a = all[2 * e], b = all[2 * e + 1]
            if max(a, b) < cage.vertices.count { ends += [a, b] }
        }
        return ends
    }
}

/// Edges and a byte for each: 0 not drawn, 1 plain, 2 selected, 3 active.
private struct EditMeshEdges {
    var ends: MTLBuffer?, states: MTLBuffer?
}

/// Edit Mode's overlay on a mesh, as Blender's overlay engine draws it: the
/// selected faces, the edges, the vertices. And the wireframe of an object
/// that is not in Edit Mode.
final class EditMeshPass {
    private let surface, faces, edges, lines, wireLines, wireSides, dots: MTLRenderPipelineState
    private let test, write, behind, over: MTLDepthStencilState

    /// Past this many edges the GPU's own one-pixel lines are drawn: a ribbon
    /// is six vertices, and that many edges lie side by side on screen.
    static let ribbonLimit = 300_000

    /// `library` is the app's default one unless given — a host tool compiles
    /// EditMesh.metal itself.
    init?(device: MTLDevice, library: MTLLibrary? = nil) {
        guard let library = library ?? device.makeDefaultLibrary() else { return nil }
        /// Without `fragment`, depth alone.
        func pipeline(_ vertex: String, _ fragment: String?) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
            // No blending here: the shader reads the pixel and mixes with it.
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            if fragment == nil { d.colorAttachments[0].writeMask = [] }
            d.depthAttachmentPixelFormat = .depth32Float
            guard d.vertexFunction != nil, fragment == nil || d.fragmentFunction != nil else { return nil }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let surface = pipeline("edit_face_vertex", nil),
              let faces = pipeline("edit_face_vertex", "edit_face_fragment"),
              let edges = pipeline("edit_edge_vertex", "edit_edge_fragment"),
              let lines = pipeline("edit_line_vertex", "edit_edge_fragment"),
              let wireLines = pipeline("wire_line_vertex", "wire_fragment"),
              let wireSides = pipeline("wire_side_vertex", "wire_fragment"),
              let dots = pipeline("edit_dot_vertex", "edit_dot_fragment"),
              let test = depth(.lessEqual, writes: false), let write = depth(.lessEqual, writes: true),
              let behind = depth(.greater, writes: false), let over = depth(.always, writes: false) else { return nil }
        (self.surface, self.faces, self.edges, self.lines, self.dots) = (surface, faces, edges, lines, dots)
        (self.wireLines, self.wireSides) = (wireLines, wireSides)
        (self.test, self.write, self.behind, self.over) = (test, write, behind, over)
    }

    /// Of lines that cross, the nearer one is on top, as in Blender: every
    /// line first, then the soft pixel to each side of it, which hides
    /// nothing. `sides` false for so many edges that they lie side by side
    /// (`ribbonLimit`).
    func draw(_ wires: [ObjectWire], sides: Bool, encoder: MTLRenderCommandEncoder) {
        encoder.setCullMode(.none)
        for wire in wires where !wire.inFront { draw(wire, wireLines, write, encoder: encoder) }
        if sides { for wire in wires where !wire.inFront { draw(wire, wireSides, test, encoder: encoder) } }
        for wire in wires where wire.inFront {
            draw(wire, wireLines, over, encoder: encoder)
            if sides { draw(wire, wireSides, over, encoder: encoder) }
        }
    }

    private func draw(_ wire: ObjectWire, _ pipeline: MTLRenderPipelineState, _ depth: MTLDepthStencilState,
                      encoder: MTLRenderCommandEncoder) {
        let sides = pipeline === wireSides
        encoder.setVertexBuffer(wire.vertices, offset: 0, index: 0)
        set(pipeline, depth, view: wire.view, size: wire.view.pixelsPerPoint / 2, offset: wire.facing == nil ? 0 : 0.5,
            selected: wire.rim, plain: wire.facing ?? wire.rim,
            flags: SIMD4(wire.faces == nil ? 0 : 1, wire.facing == nil ? 0 : 1, wire.faces?.domain ?? 0, sides ? 1 : 0),
            encoder: encoder)
        encoder.setVertexBuffer(wire.edges, offset: 0, index: 2)
        // Both are declared, so bound, whether or not the flags have them read.
        encoder.setVertexBuffer(wire.faces?.shading ?? wire.edges, offset: 0, index: 5)
        encoder.setVertexBuffer(wire.faces?.corners ?? wire.edges, offset: 0, index: 6)
        encoder.drawPrimitives(type: sides ? .triangle : .line, vertexStart: 0, vertexCount: wire.count * (sides ? 6 : 2))
    }

    /// `wireframe`: Wireframe shading, where the selected faces' colour is
    /// fainter. `light`: the Blender Light theme.
    func draw(_ mesh: EditMeshBuffers, _ selection: EditMeshSelection, wireframe: Bool, light: Bool = false,
              view: EditMeshView, encoder: MTLRenderCommandEncoder) {
        // From both sides, as a plane is seen; a solid mesh's far side is
        // behind its surface.
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        let picked = selection.mode == .face ? EditMeshColour.faceMode : EditMeshColour.face
        let plain = light ? EditMeshColour.plainFaceLight : EditMeshColour.plainFace
        for (corners, colour, strength) in [(selection.plainFaces, plain, Float(1)), (selection.faces, picked, wireframe ? 0.6 : 1),
                                            (selection.activeFace, EditMeshColour.activeFace, wireframe ? 0.6 : 1)] {
            guard let corners else { continue }
            set(faces, test, view: view, offset: 0.5, selected: colour, strength: strength, encoder: encoder)
            drawTriangles(corners, encoder: encoder)
        }
        if let surface = mesh.surface {
            encoder.setVertexBuffer(surface.vertices, offset: 0, index: 0)
            set(self.surface, write, view: view, offset: 0, selected: .zero, encoder: encoder)
            drawTriangles(surface.corners, encoder: encoder)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        }

        // What is behind first, so that what is in front is over it.
        for hidden in mesh.surface == nil ? [false] : [true, false] {
            // A seam shows on both sides of its edge, under it.
            let half = view.pixelsPerPoint / 2, depth = hidden ? behind : test, strength: Float = hidden ? 0.5 : 1
            drawEdges(EditMeshEdges(ends: mesh.seams), count: mesh.seamEnds / 2, size: half + max(half, 1),
                      colour: EditMeshColour.seam, depth, strength, view: view, encoder: encoder)
            for edges in [EditMeshEdges(ends: mesh.edges, states: selection.edges.states), selection.loose] {
                drawEdges(edges, vertices: selection.vertices, count: edges.states?.length ?? 0, size: half,
                          colour: selection.mode == .edge ? EditMeshColour.edgeMode : EditMeshColour.edge,
                          depth, strength, view: view, encoder: encoder)
            }
        }
        guard let states = selection.vertices, mesh.dotCount > 0 else { return }
        for hidden in mesh.surface == nil ? [false] : [true, false] {
            // Vertex Size 3, by the square root of 2 (`vertex_size_get`).
            set(dots, hidden ? behind : write, view: view, size: 3 * Float(2).squareRoot() * view.pixelsPerPoint,
                offset: 1.5, selected: EditMeshColour.vertex, strength: hidden ? 0.5 : 1, encoder: encoder)
            encoder.setVertexBuffer(states, offset: 0, index: 4)
            if let named = mesh.dots {
                encoder.drawIndexedPrimitives(type: .point, indexCount: mesh.dotCount, indexType: .uint32,
                                              indexBuffer: named, indexBufferOffset: 0)
            } else {
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: mesh.dotCount)
            }
        }
    }

    private func drawTriangles(_ corners: MTLBuffer, encoder: MTLRenderCommandEncoder) {
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: corners.length / 4, indexType: .uint32,
                                      indexBuffer: corners, indexBufferOffset: 0)
    }

    /// Without `states` every edge is in `colour`. With `vertices` an edge
    /// goes from a selected end's colour to the other's.
    private func drawEdges(_ list: EditMeshEdges, vertices: MTLBuffer? = nil, count: Int, size: Float,
                           colour: SIMD4<Float>, _ depth: MTLDepthStencilState, _ strength: Float, view: EditMeshView,
                           encoder: MTLRenderCommandEncoder) {
        guard let ends = list.ends, count > 0 else { return }
        let ribbons = count <= Self.ribbonLimit
        set(ribbons ? edges : lines, depth, view: view, size: size, offset: 1, selected: colour, strength: strength,
            flags: SIMD4(list.states == nil ? 0 : vertices == nil ? 1 : 2, 0, 0, 0), encoder: encoder)
        encoder.setVertexBuffer(ends, offset: 0, index: 2)
        // Declared, and not read where there is none.
        encoder.setVertexBuffer(list.states ?? ends, offset: 0, index: 3)
        encoder.setVertexBuffer(vertices ?? ends, offset: 0, index: 4)
        encoder.drawPrimitives(type: ribbons ? .triangle : .line, vertexStart: 0, vertexCount: count * (ribbons ? 6 : 2))
    }

    private func set(_ pipeline: MTLRenderPipelineState, _ depth: MTLDepthStencilState, view: EditMeshView,
                     size: Float = 0, offset: Float, selected: SIMD4<Float>, plain: SIMD4<Float> = EditMeshColour.plain,
                     strength: Float = 1, flags: SIMD4<UInt32> = .zero, encoder: MTLRenderCommandEncoder) {
        let fainter = SIMD4<Float>(1, 1, 1, strength)
        var u = EditMeshUniforms(viewProjection: view.viewProjection, model: view.model, normal: view.normal,
                                 selected: selected * fainter, plain: plain * fainter,
                                 active: EditMeshColour.active * fainter, eye: view.eye,
                                 screen: SIMD4(view.pixels.x, view.pixels.y, size, view.nearer * offset),
                                 flags: flags)
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBytes(&u, length: MemoryLayout<EditMeshUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<EditMeshUniforms>.stride, index: 1)
    }
}
