import Metal
import ObjectiveC
import SwiftUI
import simd

extension ViewportRenderer {
    private static var gridPassKey: UInt8 = 0

    /// The grid and the axis lines, part of Blender's overlays.
    func drawGrid(_ encoder: MTLRenderCommandEncoder, viewProjection: simd_float4x4, drawableSize: CGSize) {
        guard options.showOverlays, pointSize.width > 0, pointSize.height > 0,
              let pass = gridPass(device: encoder.device) else { return }
        let grid = ViewportGrid(camera: camera, units: scene.units, size: pointSize, pixels: drawableSize)
        pass.draw(grid, uniforms: grid.uniforms(camera: camera, viewProjection: viewProjection, pixels: drawableSize,
                                                pixelsPerPoint: Float(drawableSize.width / pointSize.width),
                                                colours: BTheme.preset == .dark ? .dark : .light),
                  encoder: encoder)
    }

    /// One pass a renderer. A pipeline that failed to build once will fail
    /// again, so it is asked for once.
    private func gridPass(device: MTLDevice) -> ViewportGridPass? {
        let stored = objc_getAssociatedObject(self, &Self.gridPassKey)
        if let pass = stored as? ViewportGridPass { return pass }
        guard stored == nil else { return nil }
        let pass = ViewportGridPass(device: device)
        if pass == nil { print("[Blender Local] the grid's pipeline did not build") }
        objc_setAssociatedObject(self, &Self.gridPassKey, pass ?? NSNull(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return pass
    }
}

/// Viewport Overlays ▸ Guides ▸ Scale: the 3D View's grid, that many times as
/// far apart. Written to Blender when the finger lifts.
struct GridScaleField: View {
    let value: Float
    let commit: (Float) -> Void
    @State private var draft: Float?

    /// Blender's own range for typing ends at 0; below a micrometre's worth
    /// there is nothing to draw.
    static let range: ClosedRange<Float> = 0.001...1000

    var body: some View {
        BNumberField("Scale", value: Binding(get: { draft ?? value }, set: { draft = Self.clamped($0) }),
                     step: 0.01,
                     commit: { v in
                         draft = nil
                         let wanted = Self.clamped(v)
                         if wanted != value { commit(wanted) }
                     })
    }

    static func clamped(_ v: Float) -> Float { v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : 1 }
}
