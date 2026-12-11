import CoreGraphics
import Foundation

/// A stroke of Blender's annotations, as the 3D View draws it
/// (`_blenderkit_annotate.strokes`).
public struct AnnotationStroke: Decodable, Equatable, Sendable {
    /// The layer's colour, opacity and thickness in pixels.
    public var c: [Float]
    public var o: Float
    public var t: Int
    /// World-space points.
    public var p: [[Float]]

    public static func parse(_ text: String) -> [AnnotationStroke]? {
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("[") }),
              let data = String(line).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([AnnotationStroke].self, from: data)
    }
}

/// The strings that run Blender's Annotate tools (`_blenderkit_annotate`).
public enum AnnotateBpy {
    /// Blender's name for the step.
    public static let undo = "Annotation Draw"
    public static let query = "import json, _blenderkit_annotate\nprint(json.dumps(_blenderkit_annotate.strokes()))"

    /// `mode`: DRAW, DRAW_STRAIGHT, DRAW_POLY or ERASER.
    public static func draw(_ points: [CGPoint], camera: SculptCamera, viewWidth: Float, viewHeight: Float,
                            mode: String) -> String {
        "import _blenderkit_annotate\n_blenderkit_annotate.draw(["
            + points.map { String(format: "(%.2f, %.2f)", $0.x, $0.y) }.joined(separator: ", ")
            + "], \(camera.python), " + String(format: "(%.3f, %.3f)", viewWidth, viewHeight) + ", mode='\(mode)')"
    }
}

public extension ActiveTool {
    /// The mode Blender's `gpencil.annotate` runs for this tool.
    var annotateMode: String? {
        switch self {
        case .annotate:       return "DRAW"
        case .annotateLine:   return "DRAW_STRAIGHT"
        case .annotatePolygon: return "DRAW_POLY"
        case .annotateEraser: return "ERASER"
        default:              return nil
        }
    }
}
