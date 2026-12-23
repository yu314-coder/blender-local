import MetalKit
import simd

/// Where the 3D View gets Blender's picture for Rendered shading: the bridge,
/// handed to the renderer by the view that owns both.
struct RenderedSource {
    /// Changes when Blender's scene may have.
    let revision: () -> String
    /// The view's number, then its camera and its size in pixels.
    let frame: (Int, SculptCamera, Int, Int) -> RenderedAnswer
    /// The view of that number left Rendered shading, or went away.
    let stop: (Int) -> Void
    /// Blender drew nothing and says why: shown once, on the banner.
    let refused: (String) -> Void
}

/// Viewport Shading ▸ Rendered. Blender draws the view with the scene's
/// render engine (`_blenderkit_rendered`); this keeps that picture as a
/// texture and draws it over the whole view, under the app's overlays.
///
/// A picture is asked for when the camera, the view's size or Blender's
/// scene changed, on each of the next frames while the engine settles (its
/// samples, and shaders that compile after the first draw), and a few times
/// a second after that.
final class RenderedPass {
    /// The longer side Blender draws, in pixels: an iPad Pro's view is 2732
    /// across, and Eevee at that size is four times the work of half of it.
    static let maxSide = 2048
    /// Frames asked for one after another after a change.
    static let settleFrames = 40
    /// After that, one frame in this many.
    static let idleEvery = 20

    private struct Key: Equatable {
        var view: simd_float4x4
        var fovY: Float
        var orthographic: Bool
        var width: Int
        var height: Int
        var revision: String
    }

    /// Which of the app's 3D Views this is, to Blender: each has its own
    /// picture there (a Quad View is four).
    let view: Int = {
        RenderedPass.views += 1
        return RenderedPass.views
    }()
    private static var views = 0

    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private var texture: MTLTexture?
    private var key: Key?
    private var sinceChange = 0
    /// Why Blender drew nothing, for the view to show.
    private(set) var refusal: String?

    init?(device: MTLDevice) {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "rendered_vertex"),
              let fragment = library.makeFunction(name: "rendered_fragment") else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = vertex
        d.fragmentFunction = fragment
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        d.depthAttachmentPixelFormat = .depth32Float
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .always
        ds.isDepthWriteEnabled = false
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d),
              let depth = device.makeDepthStencilState(descriptor: ds),
              let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
        self.pipeline = pipeline
        self.depth = depth
        self.sampler = sampler
    }

    var hasPicture: Bool { texture != nil }

    /// Asks Blender for a picture if one is due.
    func refresh(source: RenderedSource, camera: ViewportCamera, drawable: CGSize, device: MTLDevice) {
        let longer = max(drawable.width, drawable.height)
        guard longer >= 8 else { return }
        let scale = min(1, CGFloat(Self.maxSide) / longer)
        let width = max(8, Int((drawable.width * scale).rounded()))
        let height = max(8, Int((drawable.height * scale).rounded()))
        let now = Key(view: camera.viewMatrix, fovY: camera.fovY, orthographic: camera.isOrthographic,
                      width: width, height: height, revision: source.revision())
        if now != key {
            key = now
            sinceChange = 0
        } else {
            sinceChange += 1
            if sinceChange > Self.settleFrames, sinceChange % Self.idleEvery != 0 { return }
        }
        let asked = SculptCamera(target: camera.target, distance: camera.distance,
                                 azimuth: camera.azimuth, elevation: camera.elevation,
                                 fovY: camera.fovY, orthographic: camera.isOrthographic,
                                 near: camera.near, far: camera.far, roll: camera.roll)
        // Blender's Metal read-back leaves a picture's worth of temporary
        // objects behind each call (10 MB at 2048 x 1241); the pool frees
        // them here, once the bytes are in the texture.
        autoreleasepool { take(source.frame(view, asked, width, height), source: source, device: device) }
    }

    private func take(_ answer: RenderedAnswer, source: RenderedSource, device: MTLDevice) {
        switch answer {
        case .busy:
            break
        case .refused(let why):
            if why != refusal {
                // Not from inside the view's draw: the banner is SwiftUI's.
                DispatchQueue.main.async { source.refused(why) }
            }
            refusal = why
            texture = nil
        case .picture(let picture):
            refusal = nil
            if texture?.width != picture.width || texture?.height != picture.height {
                let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: picture.width,
                                                                  height: picture.height, mipmapped: false)
                td.usage = .shaderRead
                texture = device.makeTexture(descriptor: td)
            }
            texture?.replace(region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0,
                             withBytes: picture.bytes, bytesPerRow: picture.width * 4)
        }
    }

    /// Draws the picture over the whole view. False when there is none yet.
    func draw(_ encoder: MTLRenderCommandEncoder) -> Bool {
        guard let texture else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        return true
    }

    /// The view left Rendered shading.
    func forget() {
        texture = nil
        key = nil
        refusal = nil
        sinceChange = 0
    }

    fileprivate static var association: UInt8 = 0
}

extension ViewportRenderer {
    func renderedPass(device: MTLDevice) -> RenderedPass? {
        let stored = objc_getAssociatedObject(self, &RenderedPass.association)
        if let pass = stored as? RenderedPass { return pass }
        guard stored == nil else { return nil }
        let pass = RenderedPass(device: device)
        if pass == nil { print("[Blender Local] the Rendered shading pipeline did not build") }
        objc_setAssociatedObject(self, &RenderedPass.association, pass ?? NSNull(),
                                 .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return pass
    }

    /// The pass, if this view has drawn in Rendered shading.
    var existingRenderedPass: RenderedPass? {
        objc_getAssociatedObject(self, &RenderedPass.association) as? RenderedPass
    }
}
