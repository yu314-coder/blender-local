import SwiftUI

/// The curve widget of RGB Curves, Vector Curves and Float Curve, in the
/// Node panel: the curve over its grid, its points to drag, a tap on empty
/// ground for a new point, and Blender's buttons under it — the channel,
/// the point's handle type, Delete Points, Reset Curve. A brush's curves are
/// drawn with it too (`SculptBrushPanelsView`), with the presets Blender has
/// for them in place of Reset Curve.
///
/// The line drawn is Blender's own evaluation of the curve
/// (`CurveMapping.evaluate`), read after every change; while a point is
/// dragged only the point moves, and the line follows when the finger lifts.
struct NodeCurveEditor: View {
    /// What a touch on the widget asks for, of the curve it shows.
    enum Edit {
        case move(Int, curve: Int, x: Double, y: Double)
        case add(curve: Int, x: Double, y: Double)
        case remove(Int, curve: Int)
        case handle(Int, curve: Int, to: String)
        case reset(curve: Int)
    }

    var curves: NodeTreeState.Curves
    var resets: Bool
    var edit: (Edit) -> Void

    init(curves: NodeTreeState.Curves, resets: Bool, edit: @escaping (Edit) -> Void) {
        self.curves = curves
        self.resets = resets
        self.edit = edit
    }

    /// A node's curves: each edit is one of its commands.
    init(curves: NodeTreeState.Curves, node: String, material: String, editing: Bool,
         send: @escaping (MaterialBpy.Command) -> Void) {
        self.init(curves: curves, resets: true) { edit in
            switch edit {
            case .move(let index, let curve, let x, let y):
                send(ShaderEditorBpy.curveMove(index, curve: curve, x: x, y: y, node: node, material: material,
                                               editing: editing))
            case .add(let curve, let x, let y):
                send(ShaderEditorBpy.curveAdd(curve: curve, x: x, y: y, node: node, material: material,
                                              editing: editing))
            case .remove(let index, let curve):
                send(ShaderEditorBpy.curveRemove(index, curve: curve, node: node, material: material,
                                                 editing: editing))
            case .handle(let index, let curve, let handle):
                send(ShaderEditorBpy.curveHandle(index, curve: curve, to: handle, node: node, material: material,
                                                 editing: editing))
            case .reset(let curve):
                send(ShaderEditorBpy.curveReset(curve: curve, node: node, material: material, editing: editing))
            }
        }
    }

    @State private var channel: Int?
    @State private var active = 0
    @State private var drag: (index: Int, x: Double, y: Double)?

    private static let handles = [("AUTO", "Auto Handle"), ("AUTO_CLAMPED", "Auto Clamped Handle"),
                                  ("VECTOR", "Vector Handle")]

    private var shown: Int { min(max(channel ?? order.first ?? 0, 0), curves.curves.count - 1) }
    private var curve: NodeTreeState.Curves.Curve { curves.curves[shown] }
    private var clip: (x0: Double, y0: Double, x1: Double, y1: Double) {
        let c = curves.clip
        return c.count == 4 && c[2] > c[0] && c[3] > c[1] ? (c[0], c[1], c[2], c[3]) : (0, 0, 1, 1)
    }

    /// Blender's order on the widget: C first for RGB Curves, as stored otherwise.
    private var order: [Int] {
        let all = Array(curves.labels.indices)
        if let c = curves.labels.firstIndex(of: "C") { return [c] + all.filter { $0 != c } }
        return all
    }

    private func tint(_ label: String) -> Color {
        switch label {
        case "R", "X": return Color(red: 0.95, green: 0.35, blue: 0.35)
        case "G", "Y": return Color(red: 0.45, green: 0.85, blue: 0.4)
        case "B", "Z": return Color(red: 0.4, green: 0.6, blue: 1.0)
        default: return BTheme.text
        }
    }

    var body: some View {
        if curves.curves.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if curves.labels.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(order, id: \.self) { i in
                            Button { channel = i; active = 0 } label: {
                                Text(verbatim: curves.labels[i])
                                    .font(BTheme.Font.ui(12, weight: .semibold))
                                    .foregroundStyle(shown == i ? Color.white : tint(curves.labels[i]))
                                    .frame(width: 34, height: 30)
                                    .background(shown == i ? BTheme.select : BTheme.widget)
                                    .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
                GeometryReader { geo in plot(geo.size) }
                    .aspectRatio(1, contentMode: .fit)
                    .background(Color.black.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                HStack(spacing: 6) {
                    Menu {
                        ForEach(Self.handles, id: \.0) { handle in
                            Button(handle.1) { edit(.handle(active, curve: shown, to: handle.0)) }
                        }
                    } label: { tool("point.topleft.down.curvedto.point.bottomright.up", "Handle Type") }
                    Button {
                        edit(.remove(active, curve: shown))
                        active = max(active - 1, 0)
                    } label: { tool("xmark", "Delete Points") }
                        .disabled(curve.points.count <= 2)
                    if resets {
                        Button {
                            edit(.reset(curve: shown))
                            active = 0
                        } label: { tool("arrow.counterclockwise", "Reset Curve") }
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.plain)
                if curve.points.indices.contains(active) {
                    let p = curve.points[active]
                    Text(verbatim: String(format: "X %.3f   Y %.3f", drag?.x ?? p.x, drag?.y ?? p.y))
                        .font(BTheme.Font.mono(11)).foregroundStyle(BTheme.textDim)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func tool(_ symbol: String, _ name: String) -> some View {
        Image(systemName: symbol).font(.system(size: 13))
            .foregroundStyle(BTheme.text)
            .frame(width: 40, height: 32)
            .background(BTheme.widget)
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            .accessibilityLabel(name)
    }

    private func place(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        let c = clip
        return CGPoint(x: (x - c.x0) / (c.x1 - c.x0) * size.width,
                       y: (1 - (y - c.y0) / (c.y1 - c.y0)) * size.height)
    }

    private func value(_ p: CGPoint, _ size: CGSize) -> (x: Double, y: Double) {
        let c = clip
        let x = c.x0 + Double(p.x / max(size.width, 1)) * (c.x1 - c.x0)
        let y = c.y0 + Double(1 - p.y / max(size.height, 1)) * (c.y1 - c.y0)
        return (min(max(x, c.x0), c.x1), min(max(y, c.y0), c.y1))
    }

    private func nearest(_ p: CGPoint, _ size: CGSize) -> Int? {
        var best: (Int, CGFloat)?
        for (i, point) in curve.points.enumerated() {
            let at = place(point.x, point.y, size)
            let d = hypot(at.x - p.x, at.y - p.y)
            if d < 26, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    @ViewBuilder private func plot(_ size: CGSize) -> some View {
        let label = curves.labels.indices.contains(shown) ? curves.labels[shown] : ""
        Canvas { context, size in
            var grid = Path()
            for k in 1..<4 {
                let t = CGFloat(k) / 4
                grid.move(to: CGPoint(x: t * size.width, y: 0)); grid.addLine(to: CGPoint(x: t * size.width, y: size.height))
                grid.move(to: CGPoint(x: 0, y: t * size.height)); grid.addLine(to: CGPoint(x: size.width, y: t * size.height))
            }
            context.stroke(grid, with: .color(Color.white.opacity(0.09)), lineWidth: 1)
            let samples = curve.samples
            if samples.count > 1 {
                var line = Path()
                let c = clip
                for (i, y) in samples.enumerated() {
                    let x = c.x0 + (c.x1 - c.x0) * Double(i) / Double(samples.count - 1)
                    let at = place(x, y, size)
                    if i == 0 { line.move(to: at) } else { line.addLine(to: at) }
                }
                context.stroke(line, with: .color(tint(label).opacity(drag == nil ? 1 : 0.45)), lineWidth: 1.6)
            }
            for (i, point) in curve.points.enumerated() {
                let moved = drag?.index == i ? drag : nil
                let at = place(moved?.x ?? point.x, moved?.y ?? point.y, size)
                let box = CGRect(x: at.x - 4.5, y: at.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: box), with: .color(i == active ? Color.white : Color.black))
                context.stroke(Path(ellipseIn: box), with: .color(i == active ? BTheme.select : Color.white), lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                if drag == nil {
                    guard let i = nearest(g.startLocation, size) else { return }
                    active = i
                    drag = (i, curve.points[i].x, curve.points[i].y)
                }
                guard let held = drag, hypot(g.translation.width, g.translation.height) > 2 else { return }
                let v = value(g.location, size)
                drag = (held.index, v.x, v.y)
            }
            .onEnded { g in
                let moved = hypot(g.translation.width, g.translation.height) > 2
                if let held = drag {
                    if moved {
                        edit(.move(held.index, curve: shown, x: held.x, y: held.y))
                    }
                } else if !moved {
                    // A tap on empty ground: a new point there, as Ctrl-click adds one in Blender.
                    let v = value(g.location, size)
                    edit(.add(curve: shown, x: v.x, y: v.y))
                    active = curve.points.filter { $0.x < v.x }.count
                }
                drag = nil
            })
    }
}
