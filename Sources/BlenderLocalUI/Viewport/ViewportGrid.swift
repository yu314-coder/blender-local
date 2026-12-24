import Foundation
import Metal
import simd

/// Matches `struct ViewportGridUniforms` in ViewportGrid.metal.
struct ViewportGridUniforms {
    var viewProjection: simd_float4x4
    var line, emphasis, axisX, axisY, axisZ: SIMD4<Float>
    var eye, back, place, scale, axisCentre, viewport: SIMD4<Float>
    var stepsLow, stepsHigh: SIMD4<Float>
    var flags: SIMD4<UInt32>
}

/// Blender's grid and axis colours, linear, as its overlay engine makes them
/// from the theme (`overlay_instance.cc`, "Grid"): the lines ten lighter than
/// the theme's Grid; the thicker lines its Grid Major, lighter where the grid
/// is lighter than the background and darker where it is not; an axis 15% Grid
/// and 85% its own colour, shifted by Grid Axis Brightness.
struct ViewportGridColours: Equatable {
    var line, emphasis, axisX, axisY, axisZ: SIMD4<Float>

    /// `grid`, `major`: RGBA bytes. `brightness`: `grid_axis_brightness`.
    init(grid: SIMD4<Int>, major: SIMD4<Int>, back: SIMD3<Int>, brightness: Float,
         axes: [SIMD3<Int>] = [SIMD3(0xFF, 0x33, 0x52), SIMD3(0x8B, 0xDC, 0x00), SIMD3(0x28, 0x90, 0xFF)]) {
        func linear(_ c: SIMD4<Int>, _ offset: Int) -> SIMD4<Float> {
            func channel(_ v: Int) -> Float {
                let s = Float(min(max(v + offset, 0), 255)) / 255
                return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return SIMD4(channel(c.x), channel(c.y), channel(c.z), Float(c.w) / 255)
        }
        line = linear(grid, 10)
        let lit = [grid.x, grid.y, grid.z].reduce(Float(0)) { $0 + Float(min(max($1 + 10, 0), 255)) / 255 }
        emphasis = linear(major, lit + 0.12 > Float(back.x + back.y + back.z) / 255 ? 20 : -10)
        let shift = Int((brightness * 2 - 1) * 255)
        func axis(_ c: SIMD3<Int>) -> SIMD4<Float> {
            func blend(_ g: Int, _ a: Int) -> Int { Int((0.15 * Float(g) + 0.85 * Float(a)).rounded(.down)) }
            return linear(SIMD4(blend(grid.x, c.x), blend(grid.y, c.y), blend(grid.z, c.z), blend(grid.w, 255)), shift)
        }
        axisX = axis(axes[0]); axisY = axis(axes[1]); axisZ = axis(axes[2])
    }

    /// Blender Dark (userdef_default_theme.c) and Blender Light
    /// (Blender_Light.xml).
    static let dark = Self(grid: SIMD4(0x54, 0x54, 0x54, 0x80), major: SIMD4(0x54, 0x54, 0x54, 0xFF),
                           back: SIMD3(0x3D, 0x3D, 0x3D), brightness: 0.46)
    static let light = Self(grid: SIMD4(0, 0, 0, 0x33), major: SIMD4(0, 0, 0, 0x66),
                            back: SIMD3(0x64, 0x64, 0x64), brightness: 0.58)
}

/// The 3D View's grid for a camera: which plane it lies on, how far apart its
/// lines are and where they are centred, by Blender's rules
/// (`Grid::init_v3d`, overlay_grid.hh).
///
/// In a straight orthographic view (Numpad 1, 3, 7) the grid stands in the
/// view's own plane, behind everything, and its lines get finer the nearer the
/// view is, down to the scene's smallest unit. In any other view it is the
/// ground, and its finest lines are the base unit apart (`GridSteps`).
struct ViewportGrid {
    /// The world plane the lines lie on.
    enum Plane: UInt32 { case ground = 0, front = 1, side = 2 }

    var plane = Plane.ground
    /// A view straight along an axis, orthographic.
    var straight = false
    var perspective = true
    /// X 1, Y 2, Z 4. Blender's 3D View starts with X and Y.
    var axes: UInt32 = 3
    var steps: [Float]
    /// Which step the finest lines have, and how far on the way to the next.
    var level: Float = 0
    /// The grid's centre on its plane, and how far its lines may reach.
    var centre = SIMD2<Float>.zero
    var reach = SIMD2<Float>.zero
    /// The eye, as far away as Blender's would be for the same picture: what
    /// the axis lines are centred on and fade away from.
    var axisCentre = SIMD3<Float>.zero
    /// The lines each way at each of the three levels.
    var lines = 301
    /// A pixel's size in the scene, for an orthographic view.
    var pixel: Float = 0

    /// `size`: the view in points. `pixels`: the same in pixels.
    init(camera: ViewportCamera, units: UnitSettings, size: CGSize, pixels: CGSize) {
        let axisView = camera.axisView
        let projection = camera.projectionMatrix(aspect: Float(size.width / max(size.height, 1)))
        let scaleX = projection.columns.0.x, scaleY = projection.columns.1.y
        let eye = camera.eye, back = simd_normalize(eye - camera.target)
        steps = GridSteps(units: units, axisView: axisView != nil).steps
        perspective = !camera.isOrthographic
        straight = !perspective && axisView != nil

        let distance: Float
        if perspective {
            // Between the height above the ground and the way to it along the
            // view: |z / b.z| at |b.z| = 1 to |z| at the horizon, which comes
            // to this.
            distance = abs(eye.z) * (2 - abs(back.z))
        } else if straight {
            // Sixty points' worth of the scene, whatever the view shows.
            distance = 120 / (Float(size.width) * scaleX)
        } else {
            // Blender's view distance, which its 50 mm view shows 0.72 of on
            // either side of the centre, along the longer side.
            distance = Self.viewDistance(scaleX: scaleX, scaleY: scaleY)
        }
        axisCentre = perspective ? eye
            : camera.target + back * Self.viewDistance(scaleX: scaleX, scaleY: scaleY)

        switch axisView {
        case .front?, .back?:
            centre = SIMD2(eye.x, eye.z)
            if straight { plane = .front; axes &= 1 | 4 }
        case .right?, .left?:
            centre = SIMD2(eye.y, eye.z)
            if straight { plane = .side; axes &= 2 | 4 }
        case .top?, .bottom?:
            centre = SIMD2(eye.x, eye.y)
            if straight { axes &= 1 | 2 }
        case nil:
            // Where the view's middle meets the ground.
            let at = perspective ? eye - back * distance
                : (abs(back.z) > 1e-6 ? eye - back * (eye.z / back.z) : eye)
            centre = SIMD2(at.x, at.y)
        }

        for i in 0..<steps.count {
            let current = steps[i], next = i < steps.count - 1 ? steps[i + 1] : current * 10
            if next >= distance || i == steps.count - 1 {
                level = Float(i) + (next > current ? (distance - current) / (next - current) : 0)
                break
            }
        }
        lines = perspective ? 151 : 301
        reach = perspective ? SIMD2(repeating: camera.far) : SIMD2(4 / scaleX, 4 / scaleY)
        pixel = 2 * max(1 / scaleX, 1 / scaleY) / Float(max(pixels.width, pixels.height, 1))
    }

    /// `RegionView3D.dist` of the orthographic view that shows as much.
    static func viewDistance(scaleX: Float, scaleY: Float) -> Float { max(1 / scaleX, 1 / scaleY) / 0.72 }

    /// Three axis lines and three levels both ways, two triangles each.
    var vertexCount: Int { (3 + 3 * 2 * lines) * 6 }

    /// How many times it is drawn, each fainter and nearer: what fades it out
    /// where a surface covers it (ViewportGrid.metal).
    var turns: Int { perspective ? 4 : 1 }

    func uniforms(camera: ViewportCamera, viewProjection: simd_float4x4, pixels: CGSize, pixelsPerPoint: Float,
                  colours: ViewportGridColours) -> ViewportGridUniforms {
        let eye = camera.eye, back = simd_normalize(eye - camera.target)
        return ViewportGridUniforms(
            viewProjection: viewProjection,
            line: colours.line, emphasis: colours.emphasis,
            axisX: colours.axisX, axisY: colours.axisY, axisZ: colours.axisZ,
            eye: SIMD4(eye, camera.far), back: SIMD4(back, perspective ? 1 : 0),
            place: SIMD4(centre.x, centre.y, reach.x, reach.y),
            scale: SIMD4(level, pixel, pixelsPerPoint, camera.near),
            axisCentre: SIMD4(axisCentre, 0),
            viewport: SIMD4(Float(pixels.width), Float(pixels.height), 0, 0),
            stepsLow: SIMD4(steps[0], steps[1], steps[2], steps[3]),
            stepsHigh: SIMD4(steps[4], steps[5], steps[6], steps[7]),
            flags: SIMD4(UInt32(lines), plane.rawValue, axes, straight ? 1 : 0))
    }
}

/// Draws the grid: a pipeline and a depth state of its own.
final class ViewportGridPass {
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState

    /// `library` is the app's default one unless given — a host tool compiles
    /// ViewportGrid.metal itself.
    init?(device: MTLDevice, library: MTLLibrary? = nil) {
        guard let library = library ?? device.makeDefaultLibrary() else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "viewport_grid_vertex")
        d.fragmentFunction = library.makeFunction(name: "viewport_grid_fragment")
        // No blending here: the shader reads the pixel and mixes with it.
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        d.depthAttachmentPixelFormat = .depth32Float
        guard d.vertexFunction != nil, d.fragmentFunction != nil,
              let pipeline = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        // Hidden by the surfaces drawn before it, and hiding nothing itself.
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = false
        guard let depth = device.makeDepthStencilState(descriptor: state) else { return nil }
        self.pipeline = pipeline
        self.depth = depth
    }

    func draw(_ grid: ViewportGrid, uniforms: ViewportGridUniforms, encoder: MTLRenderCommandEncoder) {
        var u = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&u, length: MemoryLayout<ViewportGridUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<ViewportGridUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: grid.vertexCount, instanceCount: grid.turns)
    }
}
