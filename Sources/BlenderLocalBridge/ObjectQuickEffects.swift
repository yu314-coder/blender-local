import Foundation

/// Blender's Object ▸ Quick Effects (`VIEW3D_MT_object_quick_effects`), in its
/// order: Quick Fur, Quick Smoke and Quick Liquid. Its Quick Explode makes a
/// particle system, which the app does not draw, and is left out.
///
/// The three are Blender's own operators (`object_quick_effects.py`), read and
/// run in desktop 5.2.1: Quick Fur leaves the new hair selected and active,
/// the other two the domain they make round the selected meshes. What each
/// needs of the scene is checked first and refused in words
/// (`_blenderkit_objectops`), and Quick Fur's hairs are priced like any other
/// geometry (`_blenderkit_budget.price_quick_fur`).
public enum QuickEffect: String, CaseIterable, Sendable {
    case fur, smoke, liquid

    /// The operator's own name: the menu row, the redo panel and the undo step.
    public var label: String {
        switch self {
        case .fur:    return "Quick Fur"
        case .smoke:  return "Quick Smoke"
        case .liquid: return "Quick Liquid"
        }
    }
}

public extension LastOperator {

    /// One of Quick Effects, undone and run again by the redo panel: each
    /// changes the meshes it is given as well as making something new.
    static func quickEffect(_ effect: QuickEffect) -> LastOperator {
        switch effect {
        case .fur:    return quickFur()
        case .smoke:  return quickSmoke()
        case .liquid: return quickLiquid()
        }
    }

    /// `object.quick_fur`: hair on each selected mesh, as many hairs as its
    /// Density says whatever the mesh's size (1,000, 10,000 or 100,000), grown
    /// by Blender's own hair node groups. A mesh with no UV map is left out,
    /// and the banner says which.
    private static func quickFur() -> LastOperator {
        let densities = [Parameter.Option("LOW", "Low"), Parameter.Option("MEDIUM", "Medium"),
                         Parameter.Option("HIGH", "High")]
        // A hair is a thousandth of a metre wide: four places would not hold
        // what the field's smallest step makes of it.
        var radius = Parameter(key: "radius", label: "Hair Radius", kind: .float, value: 0.001,
                               softMin: 0.0001, softMax: 0.1, step: 0.0001, unit: .fineMeters)
        radius.places = 6
        var op = LastOperator(
            name: QuickEffect.fur.label, call: "bpy.ops.object.quick_fur",
            parameters: [
                Parameter(key: "density", label: "Density", kind: .choice(densities),
                          value: 1, softMin: 0, softMax: 2, step: 0.02),
                Parameter(key: "length", label: "Length", kind: .float, value: 0.1,
                          softMin: 0.01, softMax: 10, step: 0.001),
                radius,
                Parameter(key: "view_percentage", label: "View Percentage", kind: .float, value: 1,
                          softMin: 0, softMax: 1, step: 0.005, unit: .none),
                switched("apply_hair_guides", "Apply Hair Guides", on: true),
                switched("use_noise", "Noise", on: true),
                switched("use_frizz", "Frizz", on: true),
            ],
            restoration: .throughBlenderUndo)
        op.beforehand = "import _blenderkit_objectops as _bk_ops\n_bk_said = _bk_ops.quick_fur(_bk_prev_mode)"
        op.afterward = "_bk_ops.say(_bk_said)"
        op.rerunsOnRelease = true
        return op
    }

    /// `object.quick_smoke`: the selected meshes give off smoke inside a new
    /// "Smoke Domain", which the Physics tab bakes and the 3D View plays.
    private static func quickSmoke() -> LastOperator {
        let styles = [Parameter.Option("SMOKE", "Smoke"), Parameter.Option("FIRE", "Fire"),
                      Parameter.Option("BOTH", "Smoke & Fire")]
        return fluid(.smoke, call: "bpy.ops.object.quick_smoke", parameters: [
            Parameter(key: "style", label: "Smoke Style", kind: .choice(styles),
                      value: 0, softMin: 0, softMax: 2, step: 0.02),
            switched("show_flows", "Render Smoke Objects", on: false),
        ])
    }

    /// `object.quick_liquid`: the selected meshes become liquid inside a new
    /// "Liquid Domain".
    private static func quickLiquid() -> LastOperator {
        fluid(.liquid, call: "bpy.ops.object.quick_liquid",
              parameters: [switched("show_flows", "Render Liquid Objects", on: false)])
    }

    private static func fluid(_ effect: QuickEffect, call: String, parameters: [Parameter]) -> LastOperator {
        var op = LastOperator(name: effect.label, call: call, parameters: parameters,
                              restoration: .throughBlenderUndo)
        op.beforehand = "import _blenderkit_objectops as _bk_ops\n"
            + "_bk_ops.quick_fluid('\(effect.label)', _bk_prev_mode)"
        return op
    }

    /// `object.curves_empty_hair_add`, Add ▸ Curve ▸ Empty Hair: a hair curves
    /// object with no hairs yet, on the active mesh, for its Sculpt Mode's Add
    /// and Density brushes to fill. It changes the mesh as well — a Capture
    /// Rest Geometry modifier, and its rest positions kept — so it is undone
    /// rather than removed.
    internal static func addEmptyHair() -> LastOperator {
        var op = LastOperator(name: "Add Empty Curves", call: "bpy.ops.object.curves_empty_hair_add",
                              parameters: [], restoration: .throughBlenderUndo)
        op.beforehand = "import _blenderkit_objectops as _bk_ops\n_bk_ops.empty_hair(_bk_prev_mode)"
        return op
    }

    /// A true-or-false argument, as the panel's Off and On.
    private static func switched(_ key: String, _ label: String, on: Bool) -> Parameter {
        Parameter(key: key, label: label,
                  kind: .literal([Parameter.Option("False", "Off"), Parameter.Option("True", "On")]),
                  value: on ? 1 : 0, softMin: 0, softMax: 1, step: 0.02)
    }
}
