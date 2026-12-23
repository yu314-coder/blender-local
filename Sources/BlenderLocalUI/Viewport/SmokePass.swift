import Foundation
import Metal
import ObjectiveC
import simd

/// Matches `struct SmokeUniforms` in Smoke.metal.
struct SmokeUniforms {
    var viewProjection: simd_float4x4
    var model: simd_float4x4
    var inverseModel: simd_float4x4
    var eye: SIMD4<Float>
    var forward: SIMD4<Float>
    var settings: SIMD4<Float>
}

/// Draws the smoke of gas Fluid domains (`BKScene.smokeVolumes`): each
/// domain's box, its front faces marched through the density grid, blended
/// over the surfaces behind it and hidden by those in front of the box.
final class SmokePass {
    private let pipeline: MTLRenderPipelineState
    private let boxPipeline: MTLRenderPipelineState
    private let boxDepth: MTLDepthStencilState
    private let depth: MTLDepthStencilState
    private var textures: [String: (texture: MTLTexture, stamp: String)] = [:]

    /// The unit cube's 12 triangles, counter-clockwise seen from outside.
    private static let corners: [Float] = {
        let p: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                 SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        let faces = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        var out: [Float] = []
        for f in faces {
            for k in [0, 1, 2, 0, 2, 3] { let v = p[f[k]]; out += [v.x, v.y, v.z] }
        }
        return out
    }()

    init?(device: MTLDevice) {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "smoke_vertex"),
              let fragment = library.makeFunction(name: "smoke_fragment") else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = vertex
        d.fragmentFunction = fragment
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        d.depthAttachmentPixelFormat = .depth32Float
        let blend = d.colorAttachments[0]!
        blend.isBlendingEnabled = true
        blend.sourceRGBBlendFactor = .one
        blend.sourceAlphaBlendFactor = .one
        blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .lessEqual
        state.isDepthWriteEnabled = false
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d),
              let depth = device.makeDepthStencilState(descriptor: state) else { return nil }
        self.pipeline = pipeline
        self.depth = depth
        let box = MTLRenderPipelineDescriptor()
        box.vertexFunction = vertex
        box.fragmentFunction = library.makeFunction(name: "smoke_box_fragment")
        box.colorAttachments[0].pixelFormat = .bgra8Unorm
        box.depthAttachmentPixelFormat = .depth32Float
        let tested = MTLDepthStencilDescriptor()
        tested.depthCompareFunction = .lessEqual
        tested.isDepthWriteEnabled = true
        guard let boxPipeline = try? device.makeRenderPipelineState(descriptor: box),
              let boxDepth = device.makeDepthStencilState(descriptor: tested) else { return nil }
        self.boxPipeline = boxPipeline
        self.boxDepth = boxDepth
    }

    /// The box's 12 edges, two corners each.
    private static let edges: [Float] = {
        let p: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                                 SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        let pairs = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        return pairs.flatMap { [p[$0.0].x, p[$0.0].y, p[$0.0].z, p[$0.1].x, p[$0.1].y, p[$0.1].z] }
    }()

    /// Each domain's box in `colour(volume)`, before its smoke.
    func drawBoxes(_ volumes: [SmokeVolume], encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4,
                   colour: (SmokeVolume) -> SIMD3<Float>) {
        encoder.setRenderPipelineState(boxPipeline)
        encoder.setDepthStencilState(boxDepth)
        encoder.setCullMode(.none)
        for volume in volumes {
            guard let model = volume.model else { continue }
            var uniforms = SmokeUniforms(viewProjection: viewProjection, model: model, inverseModel: model.inverse,
                                         eye: .zero, forward: SIMD4(colour(volume), 0), settings: .zero)
            var edges = Self.edges
            encoder.setVertexBytes(&edges, length: MemoryLayout<Float>.stride * edges.count, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SmokeUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SmokeUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 24)
        }
    }

    func draw(_ volumes: [SmokeVolume], encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4,
              eye: SIMD3<Float>, forward: SIMD3<Float>, orthographic: Bool) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        for volume in volumes {
            guard let texture = texture(for: volume, device: encoder.device), let model = volume.model else { continue }
            var uniforms = SmokeUniforms(viewProjection: viewProjection, model: model, inverseModel: model.inverse,
                                         eye: SIMD4(eye, orthographic ? 1 : 0), forward: SIMD4(forward, 0),
                                         settings: SIMD4(volume.thickness, 0, 0, 0))
            var corners = Self.corners
            encoder.setVertexBytes(&corners, length: MemoryLayout<Float>.stride * corners.count, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SmokeUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SmokeUniforms>.stride, index: 1)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36)
        }
        encoder.setCullMode(.none)
        textures = textures.filter { entry in volumes.contains { $0.file == entry.key } }
    }

    private func texture(for volume: SmokeVolume, device: MTLDevice) -> MTLTexture? {
        if let cached = textures[volume.file], cached.stamp == volume.stamp { return cached.texture }
        guard volume.res.count == 3, volume.res.allSatisfy({ $0 > 0 && $0 <= 512 }),
              let data = try? Data(contentsOf: URL(fileURLWithPath: volume.file)),
              data.count == volume.res[0] * volume.res[1] * volume.res[2] else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .r8Unorm
        d.width = volume.res[0]; d.height = volume.res[1]; d.depth = volume.res[2]
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        data.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake3D(0, 0, 0, d.width, d.height, d.depth), mipmapLevel: 0, slice: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: d.width, bytesPerImage: d.width * d.height)
        }
        textures[volume.file] = (texture, volume.stamp)
        return texture
    }

    fileprivate static var association: UInt8 = 0
}

extension SmokeVolume {
    /// The unit cube to the domain's box in the world.
    var model: simd_float4x4? {
        guard matrix.count == 16, lo.count == 3, hi.count == 3 else { return nil }
        let world = simd_float4x4(SIMD4(matrix[0], matrix[1], matrix[2], matrix[3]),
                                  SIMD4(matrix[4], matrix[5], matrix[6], matrix[7]),
                                  SIMD4(matrix[8], matrix[9], matrix[10], matrix[11]),
                                  SIMD4(matrix[12], matrix[13], matrix[14], matrix[15]))
        let size = SIMD3(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2])
        guard size.x > 0, size.y > 0, size.z > 0 else { return nil }
        let box = simd_float4x4(SIMD4(size.x, 0, 0, 0), SIMD4(0, size.y, 0, 0), SIMD4(0, 0, size.z, 0),
                                SIMD4(lo[0], lo[1], lo[2], 1))
        return world * box
    }
}

extension ViewportRenderer {
    func drawSmoke(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4) {
        let volumes = scene.smokeVolumes
        guard !volumes.isEmpty, let pass = smokePass(device: encoder.device) else { return }
        let eye = camera.eye
        pass.drawBoxes(volumes, encoder: encoder, viewProjection: viewProjection) { volume in
            guard let obj = scene.objects.first(where: { $0.name == volume.name }) else { return .zero }
            if obj.id == scene.activeID, scene.selection.contains(obj.id) { return SIMD3(1.000, 0.627, 0.157) }
            return scene.selection.contains(obj.id) ? SIMD3(0.929, 0.341, 0.000) : .zero
        }
        pass.draw(volumes, encoder: encoder, viewProjection: viewProjection, eye: eye,
                  forward: simd_normalize(camera.target - eye), orthographic: camera.isOrthographic)
    }

    private func smokePass(device: MTLDevice) -> SmokePass? {
        let stored = objc_getAssociatedObject(self, &SmokePass.association)
        if let pass = stored as? SmokePass { return pass }
        guard stored == nil else { return nil }
        let pass = SmokePass(device: device)
        if pass == nil { print("[Blender Local] the smoke pipeline did not build") }
        objc_setAssociatedObject(self, &SmokePass.association, pass ?? NSNull(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return pass
    }
}
