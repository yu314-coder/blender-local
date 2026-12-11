import SwiftUI
import MetalKit
import simd

/// The UV Editor's mesh, drawn by Metal. The UVs go to the GPU once per read
/// of the mesh; a pan, a zoom or a drag sends a few uniforms, and the drag's
/// matrix is applied in the vertex shader.
struct UVMetalView: UIViewRepresentable {
    var state: UVEditState?
    /// Changes when `state` does.
    var stamp: Int
    /// The 0-1 UV square in the view, in points.
    var square: CGRect
    var preview: UVTransform?

    func makeUIView(context: Context) -> Surface {
        let view = Surface(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.sampleCount = 4
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isUserInteractionEnabled = false
        view.delegate = view
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.stamp != stamp || view.mesh == nil {
            view.stamp = stamp
            view.mesh = state.flatMap { $0.mapName == nil ? nil : UVMesh(state: $0, device: view.device) }
        }
        view.square = square
        view.preview = preview
        view.setNeedsDisplay()
    }

    struct Uniforms {
        var viewport = SIMD2<Float>(1, 1)
        var origin = SIMD2<Float>(0, 0)
        var side: Float = 1
        var width: Float = 1
        var mask: UInt32 = 0
        var hasPreview: UInt32 = 0
        var colorA = SIMD4<Float>(0, 0, 0, 0)
        var colorB = SIMD4<Float>(0, 0, 0, 0)
        var m = SIMD4<Float>(1, 0, 0, 1)
        var t = SIMD2<Float>(0, 0)
        var pad = SIMD2<Float>(0, 0)
    }

    /// One mesh's buffers: a corner per face corner, the faces as triangles,
    /// and the edges and dots sorted by how they are drawn.
    final class UVMesh {
        /// The face is selected: a bit the canvas adds to every corner of it.
        static let cornerOfSelectedFace: UInt32 = 32

        let corners: MTLBuffer
        let triangles: MTLBuffer?
        let triangleIndexCount: Int
        let edges: MTLBuffer?
        /// Plain, seam, selected: counts of edges, in that order in `edges`.
        let edgeCounts: [Int]
        let dots: MTLBuffer?
        /// Unselected, selected, pinned.
        let dotCounts: [Int]

        init?(state: UVEditState, device: MTLDevice?) {
            guard let device, state.cornerCount > 0 else { return nil }
            let count = state.cornerCount
            guard let corners = device.makeBuffer(length: count * 12, options: .storageModeShared) else { return nil }
            let raw = corners.contents()
            var indices: [UInt32] = []
            indices.reserveCapacity(max(0, count - 2 * state.faceCount) * 3)
            var plain: [SIMD2<UInt32>] = [], seams: [SIMD2<UInt32>] = [], chosen: [SIMD2<UInt32>] = []
            plain.reserveCapacity(count)
            var dots: [UInt32] = [], chosenDots: [UInt32] = [], pins: [UInt32] = []
            let vertexMode = state.mode == .vertex
            if vertexMode { dots.reserveCapacity(count) }
            for f in 0..<state.faceCount {
                let range = state.corners(of: f)
                guard range.count >= 3 else { continue }
                let faceBit = state.flags[range.lowerBound] & UVEditState.faceSelected != 0
                    ? Self.cornerOfSelectedFace : 0
                for c in range {
                    let flags = state.flags[c]
                    let at = raw + c * 12
                    at.storeBytes(of: state.uvs[c].x, as: Float.self)
                    (at + 4).storeBytes(of: state.uvs[c].y, as: Float.self)
                    (at + 8).storeBytes(of: UInt32(flags) | faceBit, as: UInt32.self)
                    let edge = SIMD2(UInt32(c), UInt32(state.next(c, in: f)))
                    if flags & UVEditState.seam != 0 {
                        seams.append(edge)
                    } else if flags & UVEditState.edgeSelected != 0 {
                        chosen.append(edge)
                    } else {
                        plain.append(edge)
                    }
                    if flags & UVEditState.pinned != 0 {
                        pins.append(UInt32(c))
                    } else if vertexMode {
                        if flags & UVEditState.selected != 0 { chosenDots.append(UInt32(c)) } else { dots.append(UInt32(c)) }
                    }
                }
                let first = UInt32(range.lowerBound)
                for c in (range.lowerBound + 1)..<(range.upperBound - 1) {
                    indices.append(first); indices.append(UInt32(c)); indices.append(UInt32(c + 1))
                }
            }
            self.corners = corners
            triangleIndexCount = indices.count
            triangles = indices.isEmpty ? nil
                : device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared)
            edgeCounts = [plain.count, seams.count, chosen.count]
            let allEdges = plain + seams + chosen
            edges = allEdges.isEmpty ? nil
                : device.makeBuffer(bytes: allEdges, length: allEdges.count * 8, options: .storageModeShared)
            dotCounts = [dots.count, chosenDots.count, pins.count]
            let allDots = dots + chosenDots + pins
            self.dots = allDots.isEmpty ? nil
                : device.makeBuffer(bytes: allDots, length: allDots.count * 4, options: .storageModeShared)
        }
    }

    final class Surface: MTKView, MTKViewDelegate {
        var stamp = -1
        var mesh: UVMesh?
        var square = CGRect.zero
        var preview: UVTransform?
        private var queue: MTLCommandQueue?
        private var back: MTLRenderPipelineState?
        private var faces: MTLRenderPipelineState?
        private var lines: MTLRenderPipelineState?
        private var points: MTLRenderPipelineState?
        private var built = false

        private func build() {
            built = true
            guard let device, let library = device.makeDefaultLibrary() else { return }
            queue = device.makeCommandQueue()
            func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.rasterSampleCount = sampleCount
                let a = d.colorAttachments[0]!
                a.pixelFormat = colorPixelFormat
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try? device.makeRenderPipelineState(descriptor: d)
            }
            back = pipeline("uv_back_vertex", "uv_back_fragment")
            faces = pipeline("uv_face_vertex", "uv_fragment")
            lines = pipeline("uv_edge_vertex", "uv_fragment")
            points = pipeline("uv_dot_vertex", "uv_fragment")
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { setNeedsDisplay() }

        private static func colour(_ hex: UInt32, _ alpha: Float) -> SIMD4<Float> {
            let r = Float((hex >> 16) & 0xFF) / 255, g = Float((hex >> 8) & 0xFF) / 255, b = Float(hex & 0xFF) / 255
            return SIMD4(r * alpha, g * alpha, b * alpha, alpha)
        }

        func draw(in view: MTKView) {
            if !built { build() }
            guard bounds.width > 0, bounds.height > 0, let queue, let back,
                  let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let commands = queue.makeCommandBuffer(),
                  let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            var u = Uniforms()
            u.viewport = SIMD2(Float(bounds.width), Float(bounds.height))
            u.origin = SIMD2(Float(square.minX), Float(square.minY))
            u.side = Float(max(square.width, 1e-3))
            if let p = preview {
                u.hasPreview = 1
                u.m = SIMD4(p.a, p.b, p.c, p.d)
                u.t = SIMD2(p.tx, p.ty)
            }
            func send(_ change: (inout Uniforms) -> Void) {
                var copy = u
                change(&copy)
                encoder.setVertexBytes(&copy, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&copy, length: MemoryLayout<Uniforms>.stride, index: 1)
            }
            encoder.setRenderPipelineState(back)
            send { _ in }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            if let mesh, let faces, let lines, let points {
                encoder.setVertexBuffer(mesh.corners, offset: 0, index: 0)
                // Blender's UV Editor: faces tinted, the selected ones in the
                // selection colour; edges light, selected edges and vertices
                // orange, seams red, pinned UVs red.
                if let triangles = mesh.triangles {
                    encoder.setRenderPipelineState(faces)
                    send {
                        $0.mask = UVMesh.cornerOfSelectedFace
                        $0.colorA = Self.colour(0x4772B3, 0.10)
                        $0.colorB = Self.colour(0xFFA000, 0.22)
                    }
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.triangleIndexCount,
                                                  indexType: .uint32, indexBuffer: triangles, indexBufferOffset: 0)
                }
                if let edges = mesh.edges {
                    encoder.setRenderPipelineState(lines)
                    let looks: [(SIMD4<Float>, Float)] = [(Self.colour(0x9FB4D0, 0.75), 0.8),
                                                          (Self.colour(0xDB2512, 1), 1.6),
                                                          (Self.colour(0xFFA000, 1), 1.4)]
                    var start = 0
                    for (count, look) in zip(mesh.edgeCounts, looks) {
                        defer { start += count }
                        guard count > 0 else { continue }
                        send { $0.colorA = look.0; $0.width = look.1 }
                        encoder.setVertexBuffer(edges, offset: start * 8, index: 2)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
                    }
                }
                if let dots = mesh.dots {
                    encoder.setRenderPipelineState(points)
                    let looks: [(SIMD4<Float>, Float)] = [(Self.colour(0x000000, 0.85), 4),
                                                          (Self.colour(0xFF7A00, 1), 4),
                                                          (Self.colour(0xFF0000, 1), 6)]
                    var start = 0
                    for (count, look) in zip(mesh.dotCounts, looks) {
                        defer { start += count }
                        guard count > 0 else { continue }
                        send { $0.colorA = look.0; $0.width = look.1 }
                        encoder.setVertexBuffer(dots, offset: start * 4, index: 2)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
                    }
                }
            }
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }
    }
}
