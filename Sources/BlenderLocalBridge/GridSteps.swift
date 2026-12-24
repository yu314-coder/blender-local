import Foundation

/// How far apart Blender's grid lines are, and what it calls that distance.
///
/// The 3D View's grid follows the scene's units (`view3d_grid_steps_ex`,
/// view3d_draw.cc): with Metric or Imperial each step is the next larger unit
/// of the system; with None each is `overlay.grid_subdivisions` times the one
/// before. A view straight along an axis starts at the smallest unit there
/// is. Any other view, perspective included, starts at the system's base unit
/// (metres, feet): Blender draws nothing finer there, however near it is,
/// unless Viewport Overlays ▸ Scale is made smaller.
///
/// Held to desktop Blender's pixels by scripts/run-grid-blender-check.sh.
public struct GridSteps: Equatable, Sendable {
    /// Eight distances, the finest first.
    public let steps: [Float]
    /// How many of them are units of the system; the rest are each ten times
    /// the one before.
    public let unitCount: Int
    private let names: [String]
    private let grid: Float

    static let metricNames = ["Kilometers", "100 Meters", "10 Meters", "Meters",
                              "10 Centimeters", "Centimeters", "Millimeters", "Micrometers"]
    static let imperialNames = ["Miles", "Furlongs", "Chains", "Yards", "Feet", "Inches", "Thou"]

    /// `axisView`: the view looks straight along an axis (Numpad 1, 3, 7),
    /// orthographic or not.
    public init(units: UnitSettings, axisView: Bool) {
        let count = 8
        let grid = units.grid.isFinite && units.grid > 0 ? units.grid : 1
        self.grid = grid
        guard let system = BlenderUnits.collection(units.system, .length) else {
            let subdivisions = Float(max(units.gridSubdivisions, 1))
            // Three more subdivisions for a straight view.
            var step = axisView ? grid / (subdivisions * subdivisions * subdivisions) : grid
            var steps: [Float] = []
            for _ in 0..<count { steps.append(step); step *= subdivisions }
            // A single subdivision would repeat one distance eight times.
            for i in 1..<count where steps[i] == steps[i - 1] { steps[i] = steps[i - 1] * 10 }
            self.steps = steps
            unitCount = count
            names = []
            return
        }
        let scale = grid / (units.scaleLength.isFinite && units.scaleLength > 0 ? units.scaleLength : 1)
        // The tables run from the largest unit down.
        let used = axisView ? system.units.count : system.base + 1
        var steps = (0..<used).map { Float(system.units[used - 1 - $0].scalar) * scale }
        while steps.count < count { steps.append(steps[steps.count - 1] * 10) }
        self.steps = steps
        unitCount = used
        names = Array((units.system == .imperial ? Self.imperialNames : Self.metricNames).prefix(used))
    }

    /// Viewport Overlays ▸ Guides ▸ Scale (`View3DOverlay.grid_scale`), on the
    /// 3D View Blender has.
    public static func scalePython(_ value: Float) -> String {
        "import _blenderkit_cursor\n_blenderkit_cursor.set_grid_scale(\(value))"
    }

    /// The line Blender writes under the view's name in a straight
    /// orthographic view (`draw_grid_unit_name`): the unit of the finest step
    /// larger than a tenth of what it takes as the grid's distance. Nil
    /// without a unit system. `translate` gives the unit's name in the
    /// interface's language.
    ///
    /// `pointsPerUnit`: how many points on screen one unit of the scene takes.
    public func unitText(pointsPerUnit: Float, translate: (String) -> String = { $0 }) -> String? {
        guard !names.isEmpty, pointsPerUnit > 0 else { return nil }
        // `12.0f / (region->sizex * rv3d->winmat[0][0])`: winmat's scale is
        // two over the view's width, so this is six points' worth.
        let least = 6 / pointsPerUnit
        let index = (0..<unitCount).first { steps[$0] > least } ?? unitCount - 1
        let name = translate(names[unitCount - 1 - index])
        return grid == 1 ? name : name + " \u{D7} " + String(format: "%.4g", grid)
    }
}
