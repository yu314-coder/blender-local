import Foundation

// Vertex Paint's Paint menu (`VIEW3D_MT_paint_vertex`, 5.2.1) and the two
// rows of Weight Paint's Weights menu that take a value, each by Blender's
// label and operator, through `perform` so its settings are Blender's redo
// panel. The defaults are the operators' own (rna, `bl_operators/
// vertexpaint_dirt.py`).

public extension LastOperator {

    private static func check(_ key: String, _ label: String, _ on: Bool) -> Parameter {
        Parameter(key: key, label: label,
                  kind: .literal([Parameter.Option("False", "Off"), Parameter.Option("True", "On")]),
                  value: on ? 1 : 0, softMin: 0, softMax: 1, step: 0.02)
    }

    private static func factor(_ key: String, _ label: String, _ value: Double,
                               _ lo: Double, _ hi: Double, step: Double = 0.01) -> Parameter {
        Parameter(key: key, label: label, kind: .float, value: value,
                  softMin: lo, softMax: hi, step: step, unit: NumberFieldUnit.none)
    }

    private static func paintRow(_ name: String, _ call: String, _ parameters: [Parameter] = []) -> LastOperator {
        var op = LastOperator(name: name, call: "bpy.ops." + call, parameters: parameters,
                              restoration: .throughBlenderUndo)
        // Their poll is Vertex Paint on the active mesh (`vertex_paint_mode_poll`).
        op.modeOverride = "VERTEX_PAINT"
        return op
    }

    /// The Paint menu's rows, in Blender's order; nil is a separator.
    static var vertexPaintRows: [(label: String, op: LastOperator)?] {
        [
            ("Smooth Vertex Colors", paintRow("Smooth Vertex Colors", "paint.vertex_color_smooth")),
            ("Dirty Vertex Colors", paintRow("Dirty Vertex Colors", "paint.vertex_color_dirt", [
                factor("blur_strength", "Blur Strength", 1, 0.01, 1),
                Parameter(key: "blur_iterations", label: "Blur Iterations", kind: .integer, value: 1,
                          softMin: 0, softMax: 40, step: 1),
                Parameter(key: "clean_angle", label: "Highlight Angle", kind: .float, value: .pi,
                          softMin: 0, softMax: .pi, step: 0.005, unit: .degrees),
                Parameter(key: "dirt_angle", label: "Dirt Angle", kind: .float, value: 0,
                          softMin: 0, softMax: .pi, step: 0.005, unit: .degrees),
                check("dirt_only", "Dirt Only", false),
                check("normalize", "Normalize", true),
            ])),
            ("Vertex Color from Weight", paintRow("Vertex Color from Weight", "paint.vertex_color_from_weight")),
            nil,
            ("Invert", paintRow("Vertex Paint Invert", "paint.vertex_color_invert")),
            ("Levels", paintRow("Vertex Paint Levels", "paint.vertex_color_levels", [
                factor("offset", "Offset", 0, -1, 1),
                factor("gain", "Gain", 1, 0, 10),
            ])),
            ("Hue/Saturation/Value", paintRow("Vertex Paint Hue/Saturation/Value", "paint.vertex_color_hsv", [
                factor("h", "Hue", 0.5, 0, 1),
                factor("s", "Saturation", 1, 0, 2),
                factor("v", "Value", 1, 0, 2),
            ])),
            ("Brightness/Contrast", paintRow("Vertex Paint Brightness/Contrast",
                                             "paint.vertex_color_brightness_contrast", [
                factor("brightness", "Brightness", 0, -100, 100, step: 1),
                factor("contrast", "Contrast", 0, -100, 100, step: 1),
            ])),
            nil,
            ("Set Vertex Colors", paintRow("Set Vertex Colors", "paint.vertex_color_set", [
                check("use_alpha", "Affect Alpha", true),
            ])),
        ]
    }
}

// Curve ▸ Control Points ▸ Tilt and Curve ▸ Transform ▸ Radius: drags in
// Blender (Ctrl T, Alt S) whose amount its redo panel then holds. Here the
// row runs the operator and the panel's number is the drag.
public extension LastOperator {

    private static func curveRow(_ name: String, _ call: String, _ parameter: Parameter) -> LastOperator {
        var op = LastOperator(name: name, call: call, parameters: [parameter], restoration: .throughBlenderUndo)
        op.modeOverride = "EDIT"
        op.within = "_blenderkit_context.temp_override_view3d(\(Bpy.quote(name)))"
        return op
    }

    /// `transform.tilt`: the selected points' tilt, turned by Angle.
    static func curveTilt(angle: Double = 0) -> LastOperator {
        curveRow("Tilt", "bpy.ops.transform.tilt",
                 Parameter(key: "value", label: "Angle", kind: .float, value: angle,
                           softMin: -2 * .pi, softMax: 2 * .pi, step: 0.005, unit: .degrees))
    }

    /// `transform.transform(mode='CURVE_SHRINKFATTEN')`: the selected points'
    /// radius, multiplied by the factor.
    static func curveRadius(factor: Double = 1) -> LastOperator {
        curveRow("Radius",
                 "(lambda value: bpy.ops.transform.transform(mode='CURVE_SHRINKFATTEN', value=(value, 0, 0, 0)))",
                 Parameter(key: "value", label: "Radius", kind: .float, value: factor,
                           softMin: 0, softMax: 10, step: 0.01, unit: NumberFieldUnit.none))
    }
}
