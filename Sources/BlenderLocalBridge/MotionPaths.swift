import Foundation
import simd

/// One object's motion path, as `_blenderkit_objpanels.record` hands it over:
/// Blender's points in world space, a frame each from `start`, and how its
/// Motion Paths panel says to draw them.
public struct MotionPath: Decodable, Equatable, Sendable {
    public let name: String
    public let start: Int
    /// Paths Type ▸ Around Frame: only `before` and `after` the current frame.
    public let around: Bool
    public let before: Int
    public let after: Int
    public let step: Int
    public let numbers: Bool
    public let highlight: Bool
    public let keyNumbers: Bool
    public let lines: Bool
    public let thickness: Int
    /// Custom Color's Before and After, or empty for the theme's.
    public let colors: [[Float]]
    public let keys: [Int]
    public let points: [Float]

    public static func parse(_ record: String) -> [MotionPath]? {
        if record.isEmpty { return [] }
        guard let paths = try? JSONDecoder().decode([MotionPath].self, from: Data(record.utf8)),
              paths.allSatisfy({ $0.points.count % 3 == 0 }) else { return nil }
        return paths
    }

    // Blender's dark theme: `before_current_frame`, `after_current_frame`,
    // the playhead, `vertex` and `vertex_select`.
    static let beforeColor = SIMD4<Float>(0xF2, 0x2E, 0x23, 255) / 255
    static let afterColor = SIMD4<Float>(0x78, 0xF2, 0x44, 255) / 255
    static let currentColor = SIMD4<Float>(0x47, 0x72, 0xB3, 255) / 255
    static let vertexColor = SIMD4<Float>(0, 0, 0, 1)
    static let keyColor = SIMD4<Float>(0xFF, 0x7A, 0x00, 255) / 255

    /// The frames drawn at `current` (overlay_motion_path.hh).
    public func shown(at current: Int) -> Range<Int> {
        let end = start + points.count / 3
        guard around else { return start..<end }
        let from = min(max(current - before, start), end), to = min(max(current + after + 1, start), end)
        return from..<max(from, to)
    }

    public func point(_ frame: Int) -> SIMD3<Float> {
        let i = (frame - start) * 3
        return SIMD3(points[i], points[i + 1], points[i + 2])
    }

    private func custom(_ index: Int) -> SIMD4<Float>? {
        guard colors.count == 2, colors[index].count >= 3 else { return nil }
        return SIMD4(colors[index][0], colors[index][1], colors[index][2], 1)
    }

    /// The path's line, then its points: `overlay_motion_path_line_vert.glsl`
    /// and `…_point_vert.glsl`, a dot a frame, larger each Step, orange at a
    /// key and largest where the playhead is.
    public func geometry(at current: Int, view: OverlayView) -> OverlayGeometry {
        var out = OverlayGeometry()
        let frames = shown(at: current)
        let past = custom(0), coming = custom(1)
        if lines, frames.count > 1 {
            for frame in frames.dropLast() {
                let color = frame < current ? past ?? Self.beforeColor : coming ?? Self.afterColor
                var line = OverlayGeometry.Line(a: point(frame), b: point(frame + 1), color: color)
                line.width = Float(max(thickness, 1))
                out.lines.append(line)
            }
        }
        let keyed = highlight ? Set(keys) : []
        let base = Float(max(thickness - 1, 1))
        var over: [OverlayGeometry.Line] = []
        for frame in frames {
            var size = base + ((frame - start) % max(step, 1) == 0 ? 4 : 2)
            var color = (frame < current ? past : coming) ?? Self.vertexColor
            if frame == current { size = base + 8; color = Self.currentColor }
            if keyed.contains(frame) { size = base + 5; color = Self.keyColor }
            // Blender counts these in pixels of its own; half of that is a
            // point here.
            size *= 0.5
            let p = point(frame), half = size / 2
            var dot = OverlayGeometry.Line(a: view.screenSpace(p, SIMD2(-half, 0)),
                                           b: view.screenSpace(p, SIMD2(half, 0)), color: color)
            dot.width = size
            if frame == current || keyed.contains(frame) { over.append(dot) } else { out.lines.append(dot) }
        }
        out.lines += over
        return out
    }

    /// Frame Numbers and Keyframe Numbers: which frames are labelled.
    public func labels(at current: Int) -> [(frame: Int, key: Bool)] {
        guard numbers || keyNumbers else { return [] }
        let frames = shown(at: current), keyed = Set(keys)
        return stride(from: frames.lowerBound, to: frames.upperBound, by: max(step, 1)).compactMap { frame in
            let key = keyed.contains(frame)
            if key, keyNumbers { return (frame, true) }
            guard numbers else { return nil }
            // Not where the object stands still: Blender leaves those out.
            if frame > frames.lowerBound, frame + 1 < frames.upperBound,
               point(frame) == point(frame - 1), point(frame) == point(frame + 1) { return nil }
            return (frame, false)
        }
    }
}
