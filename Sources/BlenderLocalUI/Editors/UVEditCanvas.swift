import SwiftUI
import UIKit
import simd

/// Blender's UV Editor on a mesh in Edit Mode: the active UV map, selected and
/// moved by touch, Pencil or pointer.
///
/// UV Sync Selection is on, Blender's default: a tap here selects in the 3D
/// View too, and the selection is still one per face corner, so a UV on a
/// seam moves without its vertex's UVs on other islands. Move, Rotate and
/// Scale are previewed here and written by `_blenderkit_uvedit.transform`
/// with the same matrix. See that module for what was measured.
struct UVEditCanvas: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var close: (() -> Void)?

    /// The toolbar's tools, by Blender's names.
    enum Tool: String, CaseIterable, Identifiable {
        case selectBox = "Select Box", selectCircle = "Select Circle", selectLasso = "Select Lasso"
        case move = "Move", rotate = "Rotate", scale = "Scale"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .selectBox: return "rectangle.dashed"
            case .selectCircle: return "circle.dashed"
            case .selectLasso: return "lasso"
            case .move: return ActiveTool.move.icon
            case .rotate: return ActiveTool.rotate.icon
            case .scale: return ActiveTool.scale.icon
            }
        }
    }

    @State private var state: UVEditState?
    /// Counts the reads that changed `state`: the Metal view's cue to upload.
    @State private var stamp = 0
    /// The selection's bounds when a drag began, so each move does not walk the mesh.
    @State private var dragBounds: (min: SIMD2<Float>, max: SIMD2<Float>)?
    @State private var tool: Tool = .selectBox
    /// Points per UV unit over the fitted square, and the square's offset.
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var size: CGSize = .zero
    /// A drag in progress: the matrix it previews, and where it began.
    @State private var preview: UVTransform?
    @State private var dragStart: CGPoint?
    @State private var boxEnd: CGPoint?
    /// Where a Select Circle or Select Lasso drag has been, in view points.
    @State private var path: [CGPoint] = []
    /// Select Circle's radius in points: Blender's default 25 pixels.
    private static let circleRadius: CGFloat = 25
    @State private var readout: String?
    #if DEBUG
    @State private var testOpsStarted = false
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .topLeading) {
                UVMetalView(state: state, stamp: stamp, square: square(size), preview: preview)
                if tool == .selectBox, let a = dragStart, let b = boxEnd {
                    Canvas { context, _ in drawBox(&context, a, b) }.allowsHitTesting(false)
                }
                if tool == .selectCircle || tool == .selectLasso, !path.isEmpty {
                    Canvas { context, _ in drawPath(&context) }.allowsHitTesting(false)
                }
                UVTouchLayer(drag: drag, tap: tap, panned: { by in pan.width += by.x; pan.height += by.y },
                             zoomed: zoom(by:about:))
                toolbar.padding(6)
                if let readout {
                    Text(readout).font(BTheme.Font.mono(11)).foregroundStyle(BTheme.text)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(8).allowsHitTesting(false)
                }
                if let message = emptyMessage {
                    Text(message).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                }
            }
            .background(GeometryReader { geo in
                Color.clear.onAppear { size = geo.size }.onChange(of: geo.size) { _, s in size = s }
            })
            .clipped()
        }
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
    }

    // MARK: Reading

    private struct RefreshKey: Equatable {
        var revision: Int
        var running: Bool
        var object: String?
        var mode: InteractionMode
        var selectMode: MeshSelectMode
        var selected: [Int]
    }

    private var refreshKey: RefreshKey {
        let s = scene.editSelection
        return RefreshKey(revision: session.backendRevision, running: session.isRunning,
                          object: scene.active?.name, mode: scene.mode, selectMode: scene.selectMode,
                          selected: [s.vertices.count, s.edges.count, s.faces.count,
                                     s.vertices.reduce(0, ^), s.edges.reduce(0, ^), s.faces.reduce(0, ^)])
    }

    private func read() {
        guard let bridge, !session.isRunning else { return }
        guard let text = bridge.captureWithSelection(UVEditBpy.state),
              let parsed = UVEditState(json: text) else { return }
        if parsed != state { state = parsed; stamp += 1 }
        #if DEBUG
        if parsed.editing, parsed.mapName != nil, !testOpsStarted { testOpsStarted = true; runTestOps() }
        #endif
    }

    #if DEBUG
    /// `-uv-ops "tap:u:v[:shift|ctrl],tool:Move,drag:u0:v0:u1:v1,mirror:x,frame,zoom:k,undo,redo,pin,unpin,snap:pixels,all,run:weld"`:
    /// the canvas's own taps and drags at points of UV space, one every
    /// third of a second, each followed by what the canvas then holds.
    private static var testOpsRan = false
    private func runTestOps() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uv-ops"), i + 1 < args.count else { return }
        guard !Self.testOpsRan else { return }
        Self.testOpsRan = true
        let steps = args[i + 1].split(separator: ",").map(String.init)
        func at(_ u: String, _ v: String) -> CGPoint {
            point(SIMD2(Float(u) ?? 0, Float(v) ?? 0), square(size))
        }
        func step(_ k: Int) {
            guard k < steps.count else { print("[bk] uv-ops: done"); fflush(stdout); return }
            let parts = steps[k].split(separator: ":").map(String.init)
            var keys: UIKeyModifierFlags = []
            if parts.last == "shift" { keys = .shift }
            if parts.last == "ctrl" { keys = .control }
            switch parts[0] {
            case "tap" where parts.count >= 3: tap(at(parts[1], parts[2]), keys)
            case "tool" where parts.count >= 2: if let t = Tool(rawValue: parts[1]) { tool = t }
            case "drag" where parts.count >= 5:
                let a = at(parts[1], parts[2]), b = at(parts[3], parts[4])
                drag(.began, a, keys)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    drag(.changed, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), keys)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { drag(.ended, b, keys) }
                }
            case "path" where parts.count >= 5:
                // path:u:v:u:v:... — one drag through every point.
                let nums = parts.dropFirst().filter { Float($0) != nil }
                let pts = Swift.stride(from: 0, to: nums.count - 1, by: 2).map { at(nums[nums.startIndex + $0], nums[nums.startIndex + $0 + 1]) }
                drag(.began, pts[0], keys)
                for q in pts.dropFirst() { drag(.changed, q, keys) }
                drag(.ended, pts[pts.count - 1], keys)
            case "island" where parts.count >= 2:
                bridge?.run(UVEditBpy.setIsland(parts[1] == "on")); read()
            case "mode" where parts.count >= 2:
                if let m = MeshSelectMode(rawValue: parts[1]) { bridge?.run(Bpy.setSelectMode(m)); scene.selectMode = m; read() }
            case "mirror" where parts.count >= 2: mirror(parts[1] == "x" ? SIMD2(-1, 1) : SIMD2(1, -1))
            case "frame": frameAll()
            case "undo": session.performUndo(); read()
            case "redo": session.performRedo(); read()
            case "pin": run(UVEditBpy.pin(clear: false), "Pin")
            case "unpin": run(UVEditBpy.pin(clear: true), "Pin")
            case "snap" where parts.count >= 2: run(UVEditBpy.snap(parts[1]), "Snap Selection")
            case "all": runSelect(UVEditBpy.selectAll("SELECT"), "Select All")
            case "invert": runSelect(UVEditBpy.selectAll("INVERT"), "Select All")
            case "more": runSelect(UVEditBpy.more(less: false), "Select More")
            case "less": runSelect(UVEditBpy.more(less: true), "Select Less")
            case "linked": runSelect("bpy.ops.uv.select_linked()", "Select Linked")
            case "run" where parts.count >= 2: run("bpy.ops.uv." + parts[1] + "()", parts[1])
            case "zoom" where parts.count >= 2:
                zoom(by: CGFloat(Double(parts[1]) ?? 1), about: CGPoint(x: size.width / 2, y: size.height / 2))
            default: print("[bk] uv-ops \(steps[k]): no such step")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if let state {
                    let chosen = state.flags.indices.filter { state.moves($0) }
                    let b = state.selectionBounds
                    print("[bk] uv-ops \(steps[k]): tool \(tool.rawValue), \(chosen.count)/\(state.cornerCount) corners selected, "
                          + "pinned \(state.flags.filter { $0 & UVEditState.pinned != 0 }.count), "
                          + "bounds \(b.map { "\($0.min.x) \($0.min.y) – \($0.max.x) \($0.max.y)" } ?? "none"), zoom \(zoom), readout \(readout ?? "-")")
                }
                step(k + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { step(0) }
    }
    #endif

    private var emptyMessage: String? {
        guard let state else { return nil }
        if state.mapName == nil { return "No UV map on this mesh. UV ▸ Unwrap makes one." }
        return nil
    }

    // MARK: Header

    private var header: some View {
        BHeader {
            Image(systemName: "grid").font(.system(size: 11)).foregroundStyle(BTheme.textDim)
            Text("UV Editor").font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
            if state?.editing == true {
                selectModes
            }
            Menu("View") {
                Button("Frame All") { frameAll() }
            }.menuStyle(BlenderMenuStyle())
            Menu("Select") {
                Button("All") { runSelect(UVEditBpy.selectAll("SELECT"), "Select All") }
                Button("None") { runSelect(UVEditBpy.selectAll("DESELECT"), "Select All") }
                Button("Invert") { runSelect(UVEditBpy.selectAll("INVERT"), "Select All") }
                Divider()
                Button("More") { runSelect(UVEditBpy.more(less: false), "Select More") }
                Button("Less") { runSelect(UVEditBpy.more(less: true), "Select Less") }
                Divider()
                Button("Box Select") { tool = .selectBox }
                Button("Circle Select") { tool = .selectCircle }
                Button("Lasso Select") { tool = .selectLasso }
                Divider()
                Button("Linked") { runSelect("bpy.ops.uv.select_linked()", "Select Linked") }
                Button("Pinned") { runSelect("bpy.ops.uv.select_pinned()", "Selected Pinned") }
            }.menuStyle(BlenderMenuStyle())
            Menu("UV") {
                Menu("Transform") {
                    Button("Move") { tool = .move }
                    Button("Rotate") { tool = .rotate }
                    Button("Scale") { tool = .scale }
                }
                Menu("Mirror") {
                    Button("X Axis") { mirror(SIMD2(-1, 1)) }
                    Button("Y Axis") { mirror(SIMD2(1, -1)) }
                }
                Menu("Snap") {
                    Button("Selected to Pixels") { run(UVEditBpy.snap("pixels"), "Snap Selection") }
                    Button("Selected to Adjacent Unselected") {
                        run(UVEditBpy.snap("adjacent"), "Snap Selection")
                    }
                }
                Divider()
                Button("Pin") { run(UVEditBpy.pin(clear: false), "Pin") }
                Button("Unpin") { run(UVEditBpy.pin(clear: true), "Pin") }
                Button("Invert Pins") { run("bpy.ops.uv.pin(invert=True)", "Pin") }
                Divider()
                Button("Mark Seam") { run("bpy.ops.uv.mark_seam(clear=False)", "Mark Seam") }
                Button("Clear Seam") { run("bpy.ops.uv.mark_seam(clear=True)", "Mark Seam") }
                Divider()
                Menu("Merge") {
                    Button("At Center") { run("bpy.ops.uv.weld()", "Weld") }
                    Button("By Distance") { run("bpy.ops.uv.remove_doubles()", "Merge UVs by Distance") }
                }
                Menu("Align") {
                    let rows = [("ALIGN_S", "Straighten"), ("ALIGN_T", "Straighten X"), ("ALIGN_U", "Straighten Y"),
                                ("ALIGN_AUTO", "Align Auto"), ("ALIGN_X", "Align Vertically"),
                                ("ALIGN_Y", "Align Horizontally")]
                    ForEach(rows, id: \.0) { row in
                        Button(row.1) { run("bpy.ops.uv.align(axis='\(row.0)')", "Align") }
                    }
                    Divider()
                    Button("Align Rotation") { run("bpy.ops.uv.align_rotation()", "Align Rotation") }
                }
                Button("Minimize Stretch") { run("bpy.ops.uv.minimize_stretch()", "Minimize Stretch") }
                Divider()
                Menu("Unwrap") {
                    ForEach([UVOperator.unwrapAngleBased, .unwrapConformal, .unwrapMinimumStretch]) { op in
                        Button(op.label) { run(Bpy.uv(op), op.label) }
                    }
                    Divider()
                    ForEach([UVOperator.smartProject, .lightmapPack, .followActiveQuads]) { op in
                        Button(op.label) { run(Bpy.uv(op), op.label) }
                    }
                    Divider()
                    ForEach([UVOperator.cubeProjection, .cylinderProjection, .sphereProjection]) { op in
                        Button(op.label) { run(Bpy.uv(op), op.label) }
                    }
                }
                Divider()
                ForEach([UVOperator.packIslands, .averageIslandsScale]) { op in
                    Button(op.label) { run(Bpy.uv(op), op.label) }
                }
                Divider()
                Button(UVOperator.seamsFromIslands.label) {
                    run(Bpy.uv(.seamsFromIslands), UVOperator.seamsFromIslands.label)
                }
                Divider()
                Button("Copy UVs") { run("bpy.ops.uv.copy()", "Copy UVs") }
                Button("Paste UVs") { run("bpy.ops.uv.paste()", "Paste UVs") }
                Divider()
                Menu("Show/Hide Faces") {
                    Button("Reveal Hidden") { run("bpy.ops.uv.reveal()", "Reveal Hidden") }
                    Button("Hide Selected") { run("bpy.ops.uv.hide(unselected=False)", "Hide Selected") }
                    Button("Hide Unselected") { run("bpy.ops.uv.hide(unselected=True)", "Hide Selected") }
                }
                Divider()
                Button(UVOperator.reset.label) { run(Bpy.uv(.reset), UVOperator.reset.label) }
            }.menuStyle(BlenderMenuStyle())
            Spacer()
            if let name = state?.mapName {
                Text(verbatim: name).font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
            }
            if let close {
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(BTheme.textDim).frame(width: 32, height: 28)
                    .accessibilityLabel("Close")
            }
        }
    }

    /// Blender's UV select mode buttons — Vertex, Edge, Face, which with UV
    /// Sync Selection on are the mesh's own — and Island selection beside
    /// them (`IMAGE_HT_header`).
    private var selectModes: some View {
        HStack(spacing: 1) {
            ForEach(MeshSelectMode.allCases) { mode in
                modeButton(mode.label, icon: mode.icon, on: scene.selectMode == mode) {
                    guard mode != scene.selectMode else { return }
                    if session.usesRealBlender { bridge?.run(Bpy.setSelectMode(mode)) }
                    scene.selectMode = mode
                    read()
                }
            }
            modeButton("Island", icon: "square.on.square.dashed", on: state?.island == true) {
                let on = !(state?.island ?? false)
                bridge?.run(UVEditBpy.setIsland(on))
                state?.island = on
                read()
            }
            .padding(.leading, 4)
        }
    }

    private func modeButton(_ name: String, icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11))
                .foregroundStyle(on ? Color.white : BTheme.text)
                .frame(width: 26, height: 22)
                .background(on ? BTheme.select : Color.white.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(name)
    }

    private var toolbar: some View {
        VStack(spacing: 4) {
            ForEach(Tool.allCases) { item in
                Button { tool = item } label: {
                    Image(systemName: item.icon)
                        .font(.system(size: 15))
                        .foregroundStyle(tool == item ? Color.white : BTheme.text)
                        .frame(width: 40, height: 40)
                        .background(tool == item ? BTheme.select : Color.black.opacity(0.45),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(tool == item ? .isSelected : [])
            }
        }
    }

    // MARK: The view

    /// The 0–1 square as fitted, before zoom and pan.
    private func baseSquare(_ size: CGSize) -> CGRect {
        let side = max(min(size.width, size.height) - 32, 10)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    private func square(_ size: CGSize) -> CGRect {
        let base = baseSquare(size)
        let side = base.width * zoom
        return CGRect(x: size.width / 2 - side / 2 + pan.width, y: size.height / 2 - side / 2 + pan.height,
                      width: side, height: side)
    }

    private func point(_ uv: SIMD2<Float>, _ sq: CGRect) -> CGPoint {
        CGPoint(x: sq.minX + CGFloat(uv.x) * sq.width, y: sq.minY + CGFloat(1 - uv.y) * sq.height)
    }

    private func uv(at p: CGPoint) -> SIMD2<Float> {
        let sq = square(size)
        return SIMD2(Float((p.x - sq.minX) / sq.width), Float(1 - (p.y - sq.minY) / sq.height))
    }

    private func zoom(by factor: CGFloat, about p: CGPoint) {
        let old = zoom
        let new = min(max(old * factor, 0.1), 64)
        guard new != old else { return }
        // The UV under `p` stays under it.
        let centre = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
        let k = new / old
        pan.width += (p.x - centre.x) * (1 - k)
        pan.height += (p.y - centre.y) * (1 - k)
        zoom = new
    }

    private func frameAll() {
        guard let b = state?.bounds, size.width > 0 else { zoom = 1; pan = .zero; return }
        let lo = simd_min(b.min, SIMD2(0, 0)), hi = simd_max(b.max, SIMD2(1, 1))
        let base = baseSquare(size)
        let extent = CGFloat(max(hi.x - lo.x, hi.y - lo.y, 1e-4))
        zoom = min(max(1 / extent, 0.1), 64)
        let mid = (lo + hi) / 2
        pan = CGSize(width: -CGFloat(mid.x - 0.5) * base.width * zoom,
                     height: CGFloat(mid.y - 0.5) * base.width * zoom)
    }

    // MARK: Drawing

    /// The Select Box tool's rectangle. The mesh itself is `UVMetalView`'s.
    private func drawBox(_ context: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint) {
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        context.fill(Path(rect), with: .color(.white.opacity(0.06)))
        context.stroke(Path(rect), with: .color(.white.opacity(0.8)),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    /// Select Circle's brush where it has been, or Select Lasso's outline.
    private func drawPath(_ context: inout GraphicsContext) {
        var line = Path()
        line.addLines(path)
        if tool == .selectLasso {
            line.closeSubpath()
            context.fill(line, with: .color(.white.opacity(0.06)))
            context.stroke(line, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            return
        }
        let r = Self.circleRadius
        context.stroke(line, with: .color(.white.opacity(0.10)),
                       style: StrokeStyle(lineWidth: 2 * r, lineCap: .round, lineJoin: .round))
        if let p = path.last {
            context.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(.white.opacity(0.8)), lineWidth: 1)
        }
    }

    /// The drag's points in UV space, thinned to what the outline needs.
    private func pathUVs(limit: Int = 240) -> [SIMD2<Float>] {
        let stride = max(1, path.count / limit)
        var kept = Swift.stride(from: 0, to: path.count, by: stride).map { path[$0] }
        if let last = path.last, kept.last != last { kept.append(last) }
        return kept.map { uv(at: $0) }
    }

    private var selectsRegion: Bool { tool == .selectBox || tool == .selectCircle || tool == .selectLasso }

    // MARK: Input

    private func tap(_ p: CGPoint, _ keys: UIKeyModifierFlags) {
        guard let state, state.mapName != nil, !session.isRunning else { return }
        let sq = square(size)
        // Blender's click reaches 75 pixels for the nearest UV (`uv_mouse_select`).
        let radius = Float(75 / max(sq.width, 1))
        let keys = ScreenModifiers.shared.merged(keys)
        guard let hit = state.hit(at: uv(at: p), radius: radius) else {
            // A click on nothing deselects, as Blender's does.
            if !keys.contains(.shift) { runSelect(Bpy.deselectAll(editing: true), "Select") }
            return
        }
        if keys.contains(.control) {
            runSelect(UVEditBpy.selectLinked(face: state.faces[hit.face]), "Select Linked")
        } else {
            runSelect(UVEditBpy.pick(face: state.faces[hit.face], corner: hit.corner,
                                     toggle: keys.contains(.shift)), "Select")
        }
    }

    private func drag(_ phase: UVTouchLayer.Phase, _ p: CGPoint, _ keys: UIKeyModifierFlags) {
        guard let state, state.mapName != nil else { return }
        switch phase {
        case .began:
            guard !session.isRunning else { return }
            dragStart = p
            boxEnd = p
            path = [p]
            dragBounds = state.selectionBounds
        case .changed:
            guard let start = dragStart else { return }
            if tool == .selectBox { boxEnd = p; return }
            if selectsRegion {
                if let last = path.last, hypot(p.x - last.x, p.y - last.y) >= 2 { path.append(p) }
                return
            }
            preview = matrix(from: start, to: p, state)
        case .ended:
            guard let start = dragStart else { return }
            defer { dragStart = nil; boxEnd = nil; preview = nil; readout = nil; path = [] }
            if tool == .selectCircle || tool == .selectLasso {
                // Shift adds and Ctrl takes away, as in Blender's two tools.
                let keys = ScreenModifiers.shared.merged(keys)
                if path.last != p { path.append(p) }
                let points = pathUVs()
                if tool == .selectCircle {
                    let radius = Float(Self.circleRadius / max(square(size).width, 1))
                    runSelect(UVEditBpy.circle(points, radius: radius, extend: keys.contains(.shift),
                                               deselect: keys.contains(.control)), "Circle Select")
                } else if points.count >= 3 {
                    runSelect(UVEditBpy.lasso(points, extend: keys.contains(.shift),
                                              deselect: keys.contains(.control)), "Lasso Select")
                }
                return
            }
            if tool == .selectBox {
                let keys = ScreenModifiers.shared.merged(keys)
                runSelect(UVEditBpy.box(uv(at: start), uv(at: p), extend: keys.contains(.shift)), "Box Select")
                return
            }
            guard let m = matrix(from: start, to: p, state), !m.isIdentity else { return }
            let label = tool == .move ? UndoStep.move : tool == .rotate ? UndoStep.rotate : UndoStep.resize
            run(UVEditBpy.transform(m), label)
        case .cancelled:
            dragStart = nil; boxEnd = nil; preview = nil; readout = nil; path = []
        }
    }

    /// The matrix a drag from `start` to `p` previews with the tool in hand,
    /// about the selection's bounding box centre.
    private func matrix(from start: CGPoint, to p: CGPoint, _ state: UVEditState) -> UVTransform? {
        guard let bounds = dragBounds else {
            readout = "No UVs are selected"
            return nil
        }
        let pivot = (bounds.min + bounds.max) / 2
        let a = uv(at: start), b = uv(at: p)
        switch tool {
        case .selectBox, .selectCircle, .selectLasso:
            return nil
        case .move:
            let by = b - a
            readout = String(format: "Move  U %.4f  V %.4f", by.x, by.y)
            return .translation(by)
        case .rotate:
            let from = a - pivot, to = b - pivot
            guard simd_length(from) > 1e-6, simd_length(to) > 1e-6 else { return .identity }
            let angle = atan2(to.y, to.x) - atan2(from.y, from.x)
            readout = String(format: "Rotate  %.1f°", angle * 180 / .pi)
            return .rotation(angle, about: pivot)
        case .scale:
            let from = simd_length(a - pivot), to = simd_length(b - pivot)
            guard from > 1e-6 else { return .identity }
            let k = to / from
            readout = String(format: "Scale  %.3f", k)
            return .scale(SIMD2(k, k), about: pivot)
        }
    }

    private func mirror(_ by: SIMD2<Float>) {
        guard let bounds = state?.selectionBounds else {
            bridge?.showReport("Mirror", "No UVs are selected")
            return
        }
        run(UVEditBpy.transform(.scale(by, about: (bounds.min + bounds.max) / 2)), UndoStep.mirror)
    }

    /// Blender's own `uv.*` operators change the mesh's selection and hidden
    /// faces without the update the 3D View's mirror waits for, so a menu
    /// row (Select ▸ All, Linked, Hide Selected) changed Blender and the 3D
    /// View went on showing the old selection (a tester, 2026-12-11). The
    /// module's own functions end the same way.
    private static let told = "\nimport bpy, bmesh\n"
        + "_o = bpy.context.edit_object\n"
        + "if _o is not None and _o.type == 'MESH':\n"
        + "    bmesh.update_edit_mesh(_o.data, loop_triangles=False, destructive=False)\n"

    private func run(_ python: String, _ label: String) {
        bridge?.run(python + Self.told, undo: label)
        read()
    }

    private func runSelect(_ python: String, _ label: String) {
        bridge?.run(python + Self.told, undo: label)
        read()
    }
}

/// Touch, Pencil and pointer input for the UV Editor: a one-finger drag for
/// the tool, two fingers to move the view, a pinch to zoom, a tap to select;
/// a mouse wheel zooms and a trackpad scroll moves the view.
struct UVTouchLayer: UIViewRepresentable {
    enum Phase { case began, changed, ended, cancelled }

    var drag: (Phase, CGPoint, UIKeyModifierFlags) -> Void
    var tap: (CGPoint, UIKeyModifierFlags) -> Void
    var panned: (CGPoint) -> Void
    var zoomed: (CGFloat, CGPoint) -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.layer.backgroundColor = UIColor.clear.cgColor
        view.owner = self
        view.install()
        return view
    }

    func updateUIView(_ view: Surface, context: Context) { view.owner = self }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var owner: UVTouchLayer?
        private var lastPan = CGPoint.zero
        private var lastScale: CGFloat = 1

        func install() {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            addGestureRecognizer(tap)

            let one = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
            one.maximumNumberOfTouches = 1
            one.allowedScrollTypesMask = []
            addGestureRecognizer(one)

            let two = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
            two.minimumNumberOfTouches = 2
            two.maximumNumberOfTouches = 2
            two.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            two.delegate = self
            addGestureRecognizer(two)

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            pinch.delegate = self
            addGestureRecognizer(pinch)

            for mask in [UIScrollTypeMask.discrete, .continuous] {
                let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
                scroll.allowedScrollTypesMask = mask
                scroll.allowedTouchTypes = []
                scroll.maximumNumberOfTouches = 0
                scroll.name = mask == .discrete ? "wheel" : "trackpad"
                addGestureRecognizer(scroll)
            }
        }

        func gestureRecognizer(_ a: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            (a is UIPinchGestureRecognizer && (b as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2)
                || (b is UIPinchGestureRecognizer && (a as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2)
        }

        @objc private func tapped(_ g: UITapGestureRecognizer) {
            owner?.tap(g.location(in: self), g.modifierFlags)
        }

        @objc private func dragged(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: self)
            switch g.state {
            case .began:
                // Where the finger went down, not where the drag was recognised.
                let t = g.translation(in: self)
                owner?.drag(.began, CGPoint(x: p.x - t.x, y: p.y - t.y), g.modifierFlags)
                owner?.drag(.changed, p, g.modifierFlags)
            case .changed: owner?.drag(.changed, p, g.modifierFlags)
            case .ended: owner?.drag(.ended, p, g.modifierFlags)
            case .cancelled, .failed: owner?.drag(.cancelled, p, g.modifierFlags)
            default: break
            }
        }

        @objc private func moved(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: self)
            if g.state == .began { lastPan = .zero }
            if g.state == .began || g.state == .changed {
                owner?.panned(CGPoint(x: t.x - lastPan.x, y: t.y - lastPan.y))
                lastPan = t
            }
        }

        @objc private func pinched(_ g: UIPinchGestureRecognizer) {
            if g.state == .began { lastScale = 1 }
            if g.state == .began || g.state == .changed, g.scale > 0 {
                owner?.zoomed(g.scale / lastScale, g.location(in: self))
                lastScale = g.scale
            }
        }

        @objc private func scrolled(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: self)
            if g.state == .began { lastPan = .zero }
            guard g.state == .began || g.state == .changed else { return }
            let by = CGPoint(x: t.x - lastPan.x, y: t.y - lastPan.y)
            lastPan = t
            if g.name == "wheel" {
                owner?.zoomed(pow(1.0015, by.y), g.location(in: self))
            } else {
                owner?.panned(by)
            }
        }
    }
}
