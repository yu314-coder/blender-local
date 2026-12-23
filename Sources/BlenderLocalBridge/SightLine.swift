import simd

public extension simd_float4x4 {
    /// The line of sight through a point of the view, for a view-projection
    /// matrix with Metal's depth range: where it starts and its direction.
    ///
    /// The direction is where the two planes of the point's column and row
    /// meet, which leaves the clip planes out of it. Taking the far plane's
    /// point less the near one's through a float inverse was off by more the
    /// further apart the two are: 12 px on an 800 px view 1 mm from what it
    /// looks at (measured, the target 6 m from the world's origin).
    ///
    /// It starts at the near plane. An orthographic view's is a kilometre
    /// back, and a float that far out has steps of 0.06 mm: at a distance of
    /// 1 cm that is 30 px, at 1 mm 300. There it starts nearer once the view
    /// is that close, and never under 20 m in front of the view's middle.
    func sightLine(atNDC ndc: SIMD2<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        let m = simd_double4x4(SIMD4<Double>(columns.0), SIMD4<Double>(columns.1),
                               SIMD4<Double>(columns.2), SIMD4<Double>(columns.3))
        func row(_ i: Int) -> SIMD3<Double> { SIMD3(m.columns.0[i], m.columns.1[i], m.columns.2[i]) }
        let x = Double(ndc.x), y = Double(ndc.y)
        let across = row(3)
        let line = simd_cross(row(1) - y * across, row(0) - x * across)
        guard simd_length_squared(line) > 0, line.x.isFinite, line.y.isFinite, line.z.isFinite else { return nil }
        let direction = simd_normalize(line)
        let inverse = m.inverse
        func point(_ depth: Double) -> SIMD3<Double>? {
            let p = inverse * SIMD4(x, y, depth, 1)
            guard abs(p.w) > 1e-12 else { return nil }
            let at = SIMD3(p.x, p.y, p.z) / p.w
            return at.x.isFinite && at.y.isFinite && at.z.isFinite ? at : nil
        }
        if across == .zero {
            let halfHeight = 1 / simd_length(row(1)), halfDepth = 0.5 / simd_length(row(2))
            let back = max(halfHeight * 5000, 20)
            if back < halfDepth, let middle = point(0.5) {
                return (SIMD3<Float>(middle - direction * back), SIMD3<Float>(direction))
            }
        }
        guard let start = point(0) else { return nil }
        return (SIMD3<Float>(start), SIMD3<Float>(direction))
    }
}
