import SwiftUI
import ImageIO
import Metal
import simd

/// A viewport-first workspace. Detailed tools are presented only on request.
struct LayoutWorkspace: View {
    var scene: BKScene
    var session: BpySession
    var undo: UndoStack
    var bridge: BpyBridge?
    @Binding var camera: ViewportCamera
    var timeline: Bool = false
    /// The operator search is open over the whole window. Its field is where
    /// the keyboard's letters go, so the 3D View's keys stand down.
    var searchOpen: Bool = false
    /// The Shading tab: this same view with the Shader Editor under the 3D
    /// View and Material Preview, until the tab is left.
    var shadingTab: Bool = false
    /// The Geometry Nodes tab: this same view with the Geometry Node Editor
    /// under the 3D View.
    var geometryTab: Bool = false
    /// Blender's Animation workspace: the 3D View over the Dope Sheet, whose
    /// footer carries the playback controls.
    var animationTab: Bool = false
    /// The UV Editing tab: Blender's UV Editor beside this 3D View, which is
    /// in Edit Mode, as its UV Editing workspace has them.
    var uvTab: Bool = false
    var leaveShading: () -> Void = {}
    /// The UV Editing tab asked for Edit Mode while a script ran.
    @State private var uvTabWaits = false
    /// The viewport shading the Shading tab found, put back when it is left.
    @State private var shadingBeforeTab: ViewportShading?
    /// The workspace's whole height, for the share a tab's editor takes.
    @State private var workspaceHeight: CGFloat = 0
    @State private var tool: ActiveTool = .select
    /// The member of each Sculpt Mode tool group last in hand, keyed by the
    /// group's first tool: the one its toolbar button shows.
    @State private var sculptGroupPick: [ActiveTool: ActiveTool] = [:]
    /// The object whose too-few-vertices card was closed.
    @State private var coarseDismissed: String?
    /// What a hair brush is missing (`curvesNotice`), once its card is closed.
    @State private var curvesNoticeClosed: String?
    @State private var shading: ViewportShading = .solid
    @State private var options = ViewportOptions()
    /// Circle select's radius in view points, Blender's tool setting
    /// (default 25). The drag draws with it and selects with it.
    @State private var circleRadius: CGFloat = 25
    /// What a Box, Circle or Lasso drag does without Shift or Ctrl — Blender's
    /// tool-header mode buttons, here in the Select tool menu, so a touch-only
    /// iPad can extend, subtract or intersect too.
    @State private var regionAction: SelectAction = .set
    /// What a finger's tap does while editing a mesh: one of Blender's pick
    /// selections (Loop Select, Edge Ring Select, Pick Shortest Path, Select
    /// Linked), set from the Select menu or the pick bar, or nil for an
    /// ordinary select. A pointer's Alt, Ctrl+Alt and Ctrl make them anyway.
    @State private var pick: SelectPick?
    /// Blender's Shift variant of `pick`, for a finger.
    @State private var pickShift = false
    /// Select ▸ Select Pattern…, asking for the pattern.
    @State private var askingPattern = false
    @State private var pattern = "*"
    @State private var panel: String?
    /// F12 opened the Render panel: it renders as it opens, as Blender's
    /// F12 does. Cleared when the panel closes.
    /// What opened the Render panel: Blender's Render menu rows and keys.
    @State private var renderOpening: RenderPanelAction?
    /// Blender's Sidebar (View ▸ Sidebar, N): Item, Tool and View down the
    /// right edge of the 3D View. It existed (SidebarN) and nothing showed it,
    /// so Edit Mode had nowhere to type a vertex's position (round 3's
    /// review, toolkit item 3).
    @State private var showsSidebar = false
    /// More's panel (`morePanel`) is open.
    @State private var showsMore = false
    /// The Transform panel (`transformPanel`) is open.
    @State private var showsTransform = false
    /// The Outliner and the Properties editor beside the 3D View
    /// (`editorsDock`), open as Blender opens them; kept across launches.
    @AppStorage("bl_editors_shown") private var showsEditors = UIDevice.current.userInterfaceIdiom != .phone
    /// An iPhone (or a narrow window): the editors open as a drawer over the
    /// 3D View instead of taking a column or a row of it.
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    private var compact: Bool { hSize == .compact || vSize == .compact }
    /// The header's width, its content's, and whether it is scrolled to its
    /// end (`headerRow`).
    @State private var headerWidth: CGFloat = 1_000
    @State private var headerContentWidth: CGFloat = 0
    @State private var headerScrolledToEnd = false
    /// Set by Look Through Camera: the frame the render will take, and the
    /// view it was set from. The guide is drawn while the view has not moved.
    @State private var cameraView: (aspect: CGFloat, camera: ViewportCamera, name: String)?
    /// The view the navigation buttons' camera left, to go back to.
    @State private var viewBeforeCamera: ViewportCamera?
    @State private var showOperations = false
    @State private var showQuickFavorites = false
    /// The operator a Quick Favorites row opened, in Operator Search's form.
    @State private var favoriteOperator: OperatorCatalogue.Entry?
    /// Blender's pop-up menu open at the pointer — a right-click's context
    /// menu, Shift+A's Add, M's Move to Collection (ViewportMenus.swift).
    @State private var popupMenu: PopupMenuModel?
    /// Where the 3D View sits in the workspace, which the menu is placed in.
    @State private var viewportOrigin: CGPoint = .zero
    /// F2's Rename Active Object… prompt.
    @State private var renaming = false
    @State private var renameText = ""
    /// View ▸ Toolbar, Blender's T.
    @AppStorage("bl_toolbar_shown") private var showsToolbar = true
    /// The Shader Editor, docked under the 3D View as the Timeline is.
    @State private var showsShaderEditor = ProcessInfo.processInfo.arguments.contains("-shader-editor")
    @State private var showsSequencer = ProcessInfo.processInfo.arguments.contains("-sequencer")
    /// The Dope Sheet or the Graph Editor, docked as the Shader Editor is.
    @State private var showsAnimationEditor = LayoutWorkspace.launchAnimationEditor != nil
    @State private var animationEditorKind = LayoutWorkspace.launchAnimationEditor ?? .dopeSheet
    /// The 3D View split in two, and which way (SplitViewport.swift).
    @State private var split: ViewportSplit? = LayoutWorkspace.launchSplit

    /// `-bl_debug_split vertical|horizontal|quad`: the split a DEBUG launch opens in.
    private static var launchSplit: ViewportSplit? {
        #if DEBUG
        return ViewportSplit(rawValue: UserDefaults.standard.string(forKey: "bl_debug_split") ?? "")
        #else
        return nil
        #endif
    }
    /// What Ctrl+Space's Toggle Maximize Area put away, to bring back.
    @State private var maximizedFrom: (editors: Bool, sidebar: Bool, toolbar: Bool)?
    /// The redo panel's own setting, which F9 opens.
    @AppStorage("bl_redo_expanded") private var redoExpanded = false
    /// How much of the editors' dock the Outliner takes, set by dragging the
    /// line between it and the Properties editor, as Blender resizes areas.
    @AppStorage("bl_outliner_share") private var outlinerShare = 0.4
    /// The share as the drag started.
    @State private var outlinerShareAtDrag: Double?
    @State private var catalogue = OperatorCatalogue()
    /// The failure on screen, until it times out or is tapped away.
    @State private var shownReport: BpyBridge.Report?
    /// Move or Link to New Collection's name prompt: the collection the new
    /// one goes inside, and whether the selection is linked rather than moved.
    @State private var newCollection: (parent: Int, link: Bool)?
    /// The 3D View's size, for Local View's framing, which fits the
    /// narrower side as Blender's does.
    @State private var viewportSize = CGSize(width: 4, height: 3)
    @State private var hasSmokeDomains = false
    /// What Edit Mode's overlays were last read for (`measureChanged`).
    @State private var measuredFor: MeasureKey?
    @State private var newCollectionName = ""
    /// Add ▸ Image's Reference... or Background..., asking for its picture.
    @State private var imageRequest: ReferenceImages.Kind?
    /// The text object whose Body Text Tab opened (round 4, group 8).
    @State private var bodyTextObject: BKObject?
    /// The view and the camera view Local View was entered from, put back on
    /// the way out as Blender puts back the view it kept (`localvd`).
    /// The Sidebar's Global / Local (SidebarN's `bl_sidebar_item_local`):
    /// Blender's V3D_GLOBAL_STATS, which its Edge Length, Face Area and the
    /// angles read too.
    @AppStorage("bl_sidebar_item_local") private var measureLocal = true
    @State private var beforeLocalView: (camera: ViewportCamera,
                                         cameraView: (aspect: CGFloat, camera: ViewportCamera, name: String)?)?

    /// Picks a tool, and takes the view to the mode it needs.
    ///
    /// The reader never picks a mode. A sculpt brush can only mean sculpting,
    /// so choosing one says so; and choosing Select, Box or a transform after a
    /// brush can only mean leaving it, which is Blender's Object Mode. Before
    /// that second half, Move lit up after a brush while every drag still
    /// pushed the mesh around.
    ///
    /// Texture Paint is the app's own mode, on top of Blender's Object Mode:
    /// its brush works on the viewport's images and each finished stroke is
    /// written into Blender's. Weight Paint and Vertex Paint are Blender's own
    /// with the real Blender (`enterPaintMode`, `_blenderkit_vwpaint`): they
    /// were the app's too, and their strokes never reached Blender (round 3's
    /// review).
    ///
    /// Sculpt Mode, with the real Blender, is Blender's own: its brushes,
    /// dynamic topology, masks and Multires work on the mesh in Blender's
    /// Sculpt Mode (`_blenderkit_sculpt`), so choosing a sculpt tool runs
    /// `mode_set(mode='SCULPT')` as an undo step, and leaving runs it back.
    /// The reason it used to stay out — measured in 5.2.1, in Blender's sculpt
    /// mode `object.select_all`, `object.delete`, `mesh.bevel` and
    /// `mesh.subdivide` fail their poll and `primitive_cube_add` crashes the
    /// process — is handled where those are sent: `BpyModeGuard` and
    /// `LastOperator.entryPython` run them in the mode they need and put the
    /// mode back. On the simulator's stand-in the Swift brushes still sculpt
    /// the display cache, as an approximation.
    private func choose(_ t: ActiveTool) {
        // While a sculpt stroke is down the tool and the mode wait for its
        // lift, as Blender's do under its modal brush: a mode left under the
        // finger used to leave the stroke open (BpySession.sculptStrokeOpen).
        if let held = session.gestureHold {
            bridge?.showReport(t.label, held)
            return
        }
        if chooseInSculptMode(t) { return }
        // Only the modes the app offers (`InteractionMode.isOffered`): a
        // brush needs a mode the app does not offer.
        if let needed = t.requiredMode, !needed.isOffered { return }
        if let next = t.mode(whenChosenFrom: scene.mode) {
            if next == .sculpt, session.usesRealBlender {
                bridge?.run(SculptBpy.enter, undo: SculptBpy.modeUndo)
            } else if PaintModeBpy.modes.contains(next), session.usesRealBlender {
                enterPaintMode(next)
            } else if next.isBrushMode {
                // Out of Blender's edit mode first, as its own Sculpt Mode
                // leaves it. Out of its Sculpt Mode, Weight Paint or Vertex
                // Paint too, for Texture Paint, which is the app's own.
                if editing { bridge?.run(Bpy.setMode(.object), undo: UndoStep.editMode) }
                if scene.mode == .sculpt, session.usesRealBlender {
                    bridge?.run(SculptBpy.leave, undo: SculptBpy.modeUndo)
                }
                if paintingInBlender {
                    bridge?.run(PaintModeBpy.leave, undo: PaintModeBpy.modeUndo(scene.mode))
                }
                scene.setMode(next)
            } else if scene.mode == .sculpt, session.usesRealBlender {
                bridge?.run(SculptBpy.leave, undo: SculptBpy.modeUndo)
            } else if paintingInBlender {
                bridge?.run(PaintModeBpy.leave, undo: PaintModeBpy.modeUndo(scene.mode))
            } else {
                scene.setMode(next)
                // A sculpt or paint mode Blender is really in — a script put
                // it there — has to end too, or the mirror would bring it back.
                if session.isRealRuntime { bridge?.run(Bpy.leaveBrushMode, quiet: true) }
            }
        }
        if let brush = t.sculptBrush { scene.sculpt.brush = brush }
        // A sculpt tool that could not take Blender into Sculpt Mode leaves
        // the tool where it was: the drag would otherwise orbit under a lit
        // brush button.
        if t.requiredMode == .sculpt, session.usesRealBlender, scene.mode != .sculpt { return }
        // In Blender's Weight Paint and Vertex Paint the toolbar's Brush,
        // Blur, Average and Smear are Blender's tools, each with its brush
        // (`_blenderkit_vwpaint.set_tool`).
        if let paintTool = PaintTool(t), paintingInBlender {
            bridge?.run(PaintModeBpy.setTool(paintTool))
            scene.paintBlender = bridge?.paintState()
        }
        tool = t
    }

    /// The tools of hair's Sculpt Mode, which Blender takes in hand with the
    /// brush it keeps for each; and a tool that hair's or a Grease Pencil
    /// object's Sculpt Mode has not got, refused in words. False leaves the
    /// tool to `choose`.
    private func chooseInSculptMode(_ t: ActiveTool) -> Bool {
        if let python = CurvesSculptBpy.setTool(t) {
            if scene.mode != .sculptCurves { enterCurvesSculpt() }
            guard sculptingHair, let bridge, !session.isRunning else { return true }
            bridge.run(python)
            readCurvesSculpt()
            return true
        }
        return !scene.mode.takes(t) && refusedInSculptMode(t.label)
    }

    /// Blender's Weight Paint or Vertex Paint, as its mode menu's row enters
    /// it: one undo step named as Blender names it ("Weight Paint Mode"),
    /// refused in words for what Blender would enter and not paint. The
    /// mirror then reports Blender's mode, and the tool follows Blender's
    /// brush. Strokes there are Blender's (`_blenderkit_vwpaint`); the app's
    /// own paint modes used to paint its display cache and nothing reached
    /// Blender (round 3's review).
    private func enterPaintMode(_ mode: InteractionMode) {
        guard mode.isOffered else { return }
        if let held = session.gestureHold {
            bridge?.showReport(mode.label, held)
            return
        }
        // Texture Paint is the app's own, on top of Blender's Object Mode.
        if scene.mode == .texturePaint { scene.setMode(.object) }
        bridge?.run(PaintModeBpy.enter(mode), undo: PaintModeBpy.modeUndo(mode))
        guard scene.mode == mode else { return }
        scene.paintBlender = bridge?.paintState()
        tool = scene.paintBlender?.paintTool?.tool ?? .paintDraw
    }

    /// Blender's own Weight Paint or Vertex Paint, with the real Blender.
    private var paintingInBlender: Bool {
        (scene.mode == .weightPaint || scene.mode == .vertexPaint) && session.usesRealBlender
    }

    /// Editing a mesh is the one state that changes what every tool acts on —
    /// vertices instead of objects — so it is the one state the bar spells
    /// out.
    ///
    /// It is Blender's mode, not the interface's: the mirror reports it after
    /// every command. It used to be set only by the simulator's shim, so on a
    /// device Edit Mesh put Blender into edit mode and this never noticed —
    /// no chip, no Bevel, and no Done to get back out.
    private var editing: Bool { scene.mode == .edit }

    /// Whether Edit Mesh would mean anything right now.
    ///
    /// A light or a camera has no edit mode, and pressing it with one active
    /// used to send Blender `mode_set(mode='EDIT')` and show what came back:
    /// `enum "EDIT" not found in ('OBJECT')`, which says nothing about the Sun
    /// that was selected.
    private var canEdit: Bool { scene.active?.hasEditMode == true }

    /// Whether the active object is a curve or a lattice, whose Edit Mode is
    /// its control points (ControlPoints.swift) rather than a mesh's.
    private var canEditPoints: Bool { scene.active?.editsPoints == true }

    /// Editing a curve's or a lattice's points: the mesh tools stand down and
    /// the Curve or Lattice menu takes their place.
    private var editingPoints: Bool { editing && canEditPoints }

    /// The active object is an armature; `posing` in its Pose Mode.
    private var activeIsArmature: Bool { scene.active?.isArmature == true }
    private var posing: Bool { editing && scene.posing && activeIsArmature }

    /// Pose Mode from the mode menu: Blender's switch, on an armature.
    private func enterPoseMode() {
        guard let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport("Pose Mode", held)
            return
        }
        bridge.run(Bpy.poseMode, undo: "Toggle Pose Mode")
    }

    /// The active object is a lattice, in its Edit Mode or not.
    private var activeIsLattice: Bool { scene.active?.blenderType == "LATTICE" }

    /// The active object is a Grease Pencil object, whose Edit Mode edits its
    /// strokes' points (`_blenderkit_points`) with Blender's `grease_pencil`
    /// operators.
    private var activeIsGreasePencil: Bool { scene.active?.isGreasePencil == true }
    private var sculptingGreasePencil: Bool { scene.mode == .sculptGreasePencil && session.usesRealBlender }
    /// The active object is hair (a Curves object), whose one mode besides
    /// Object Mode here is a Sculpt Mode of its own.
    private var activeIsHair: Bool { scene.active?.isHairCurves == true && session.usesRealBlender }
    private var sculptingHair: Bool { scene.mode == .sculptCurves && session.usesRealBlender }
    /// A Grease Pencil object in any of its own modes.
    private var drawing: Bool {
        activeIsGreasePencil && session.usesRealBlender
            && [.drawGreasePencil, .sculptGreasePencil, .edit].contains(scene.mode)
    }

    /// Rows of a Grease Pencil menu, submenus and all.
    private func pencilRows(_ rows: [PointsBpy.PencilRow]) -> AnyView {
        AnyView(ForEach(rows.indices, id: \.self) { i in
            switch rows[i] {
            case .row(let command): Button(command.label) { runPoints(command) }
            case .menu(let title, let inner): Menu(title) { pencilRows(inner) }
            case .separator: Divider()
            }
        })
    }

    private func readSmoke() {
        guard hasSmokeDomains else {
            if !scene.smokeVolumes.isEmpty { scene.smokeVolumes = [] }
            return
        }
        guard let bridge, !session.isRunning,
              let text = bridge.capture("import _blenderkit_smoke\nprint(_blenderkit_smoke.volumes())"),
              let line = text.split(separator: "\n").last, let data = String(line).data(using: .utf8),
              let volumes = try? JSONDecoder().decode([SmokeVolume].self, from: data) else { return }
        if volumes != scene.smokeVolumes { scene.smokeVolumes = volumes }
    }

    /// Runs a Curve or Lattice menu row, a CANCELLED said in words.
    private func runPoints(_ command: PointsBpy.Command) {
        guard let bridge, !session.isRunning else { return }
        var command = command
        if command.needsOnScreenView {
            let c = camera
            command = command.aimed(
                camera: SculptCamera(target: c.target, distance: c.distance, azimuth: c.azimuth,
                                     elevation: c.elevation, fovY: c.fovY, orthographic: c.isOrthographic,
                                     near: c.near, far: c.far, roll: c.roll),
                viewWidth: Float(viewportSize.width), viewHeight: Float(viewportSize.height))
        }
        bridge.run(command.python, undo: command.undo, executing: command.executed)
    }

    /// Select All, None or Invert, by what is being edited.
    private func selectAllCommand(_ action: String) -> String {
        if sculptingHair {
            let row: CurvesSculptBpy.Row = action == "SELECT" ? .all : action == "DESELECT" ? .none : .invert
            return row.python
        }
        if editingPoints, activeIsArmature { return PointsBpy.selectAllBones(action, posing: posing) }
        if editingPoints, activeIsGreasePencil { return PointsBpy.selectAllStrokes(action) }
        if editingPoints { return PointsBpy.selectAll(action, lattice: activeIsLattice) }
        switch action {
        case "SELECT": return Bpy.selectAll(editing: editing)
        case "DESELECT": return Bpy.deselectAll(editing: editing)
        default: return Bpy.invertSelection(editing: editing)
        }
    }

    /// The bar's Edit Mode and Object Mode: into and out of Blender's edit
    /// mode, as its mode menu's two rows do.
    private func setEditing(_ on: Bool) {
        if on, openBodyText() { return }
        bridge?.run(Bpy.setMode(on ? .edit : .object), undo: UndoStep.editMode)
    }

    /// Tab: toggles by Blender's own mode, read when the key is pressed.
    private func toggleEditing() {
        if !editing, openBodyText() { return }
        // Hair is edited in its Sculpt Mode, so Tab goes there and back.
        if activeIsHair {
            if scene.mode == .sculptCurves { leaveCurvesSculpt() } else { enterCurvesSculpt() }
            return
        }
        bridge?.run(Bpy.toggleEditMode, undo: UndoStep.editMode)
    }

    /// Edit Mode on a text object is typing its body. Blender's own Edit Mode
    /// keeps the typing in a buffer no Python can read back
    /// (_blenderkit_text.py), so Blender stays in Object Mode and the body is
    /// typed into its Body Text field, written to `data.body` when the edit
    /// ends. True when it opened.
    private func openBodyText() -> Bool {
        guard session.usesRealBlender, let active = scene.active, active.blenderType == "FONT",
              scene.mode == .object else { return false }
        bodyTextObject = active
        return true
    }

    /// Vertex, edge or face: Blender's header buttons, and 1, 2, 3.
    private func setSelectMode(_ mode: MeshSelectMode) {
        guard mode != scene.selectMode else { return }
        // Only Blender's own mesh has a select mode to set. The simulator's
        // shim reads the interface's.
        if session.usesRealBlender {
            bridge?.run(Bpy.setSelectMode(mode))
        }
        scene.selectMode = mode
    }

    /// Whether the tool in hand is a sculpt or paint brush, which the Sculpt
    /// button then shows: picking one changes what a drag does, and nothing
    /// else on screen said so.
    private var brushActive: Bool { tool.isBrush }

    /// Whether the 3D View's keys may act: nothing covers the view, and
    /// nothing is being typed into.
    private var keysLive: Bool {
        panel == nil && !showOperations && !searchOpen && !TextEntryFocus.shared.isEditing
            && popupMenu == nil && !renaming
    }

    var body: some View {
        let _ = LaunchTrace.once("layout workspace body")
        VStack(spacing: 0) {
            headerRow.typeBoundary()
            // Blender's tool settings, the row under the header: the brush,
            // Size, Strength and Direction, the Brush, Stroke and Falloff
            // panels, then Dyntopo and Remesh — or the settings of the
            // toolbar tool in hand.
            if sculptingInBlender {
                ScrollView(.horizontal, showsIndicators: false) {
                    SculptHeader(scene: scene, session: session, bridge: bridge, tool: tool)
                        .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in max(width, 760) }
                }
                .background(BTheme.header)
                .overlay(alignment: .top) { Rectangle().fill(BTheme.outline).frame(height: 1) }
            } else if sculptingHair {
                CurvesSculptHeader(scene: scene, session: session, bridge: bridge, tool: tool)
                    .background(BTheme.header)
                    .overlay(alignment: .top) { Rectangle().fill(BTheme.outline).frame(height: 1) }
            }

            // Blender's layout: the toolbar down the left edge, and the
            // Outliner over the Properties editor beside the 3D View — on the
            // right when the window is wider than tall, underneath when it is
            // taller, where a column would leave the view too narrow to model
            // in. Both stay open while the view is worked in; as sheets they
            // dimmed it and covered the object being edited. The toolbar runs
            // the full height, beside the editors too when they are
            // underneath: an upright iPad's view alone is too short for Edit
            // Mode's twelve buttons.
            HStack(spacing: 0) {
                // Blender's UV Editing workspace: the UV Editor on the left,
                // the 3D View on the right. On an iPhone it is under the view.
                if uvTab && !compact {
                    UVEditor(scene: scene, session: session, bridge: bridge, close: leaveShading,
                             enterEdit: { setEditing(true) })
                        .staysDark()
                        .frame(maxWidth: .infinity)
                    BEditorDivider(.vertical)
                }
                if showsToolbar { toolShelf.helpAnchor(.toolbar).typeBoundary() }
                GeometryReader { geo in
                    let wide = geo.size.width >= geo.size.height
                    let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                    layout {
                        // View ▸ Area ▸ Vertical Split / Horizontal Split: a
                        // second 3D View beside or under this one.
                        (split == .horizontal ? AnyLayout(VStackLayout(spacing: 0))
                                              : AnyLayout(HStackLayout(spacing: 0))) {
                        // View ▸ Area ▸ Toggle Quad View: Top over Front on
                        // the left; this view over Right on the right.
                        if split == .quad {
                            VStack(spacing: 0) {
                                splitView(.quad, along: .top)
                                BEditorDivider(.horizontal)
                                splitView(.quad, along: .front)
                            }
                            BEditorDivider(.vertical)
                        }
                        (split == .vertical ? AnyLayout(HStackLayout(spacing: 0))
                                            : AnyLayout(VStackLayout(spacing: 0))) {
                        Group {
                            MetalViewportView(scene: scene, camera: $camera, tool: tool,
                                              shading: shading, options: options,
                                              circleRadius: circleRadius,
                                              regionAction: regionAction,
                                              pick: editing && !editingPoints ? pick : nil, pickShift: pickShift,
                                              bridge: bridge,
                                              onSelectionChange: { _ in },
                                              onTransform: { session.log($0) },
                                              onCommit: { name in if !session.usesRealBlender { undo.push(name, scene) } },
                                              onPencilAction: pencilAction,
                                              onToggleEditing: keysLive ? toggleEditingFromKeyboard : nil,
                                              onStrokeEnd: keepStroke,
                                              onSecondaryClick: keysLive ? { openMenu(.context, at: $0) } : nil,
                                              viewKeys: keysLive ? viewKeyCommands : nil)
                                .helpAnchor(.viewport)
                                .background(MaterialPatternFeeder(scene: scene, session: session, bridge: bridge,
                                                                  on: shading == .material))
                                .background(GeometryReader { geo in
                                    Color.clear
                                        .onAppear {
                                            viewportSize = geo.size
                                            viewportOrigin = geo.frame(in: .named(Self.space)).origin
                                        }
                                        .onChange(of: geo.size) { _, size in viewportSize = size }
                                        .onChange(of: geo.frame(in: .named(Self.space)).origin) { _, origin in
                                            viewportOrigin = origin
                                        }
                                })
                            // Everything drawn over the view is an overlay of it, so the
                            // view keeps the space it is given: as its siblings, the
                            // navigation buttons made a short view as tall as they are,
                            // and its lower half lay under the editor below.
                            .overlay(alignment: .topTrailing) {
                            ZStack(alignment: .topTrailing) {
                            // The rectangle a box-select drag is sweeping. Screen-space
                            // and changing every frame, so it is drawn here rather than in
                            // the renderer's 3D pass.
                            if let box = scene.selectionBox, box.width > 1, box.height > 1 {
                                GeometryReader { _ in
                                    Rectangle()
                                        .fill(BTheme.select.opacity(0.14))
                                        .overlay(Rectangle().strokeBorder(BTheme.select, lineWidth: 1))
                                        .frame(width: box.width, height: box.height)
                                        .position(x: box.midX, y: box.midY)
                                }
                                .allowsHitTesting(false)
                            }
                            // A Circle select's painted stroke or a Lasso's outline, from
                            // the region the selection is then made from.
                            if let stroke = scene.selectionStroke {
                                SelectionStrokeOverlay(region: stroke)
                                    .allowsHitTesting(false)
                            }
                            // The Measure tool's rulers and Edit Mode's measurements
                            // (MeasureOverlay.swift).
                            AnnotateOverlay(scene: scene, camera: camera, erasing: tool == .annotateEraser)
                            MeasureOverlay(scene: scene, camera: camera, showsRulers: tool == .measure,
                                           overlays: options.measure, editingMesh: editingMesh,
                                           overlaysShown: options.showOverlays)
                            // Loop Cut's and the Knife's bar; with any other tool while
                            // editing a mesh, the pick bar; the Cursor's and the Measure
                            // tool's settings; then the Statistics overlay's rows.
                            VStack(alignment: .leading, spacing: 0) {
                                // Blender's view text: User Perspective, then the frame,
                                // the collection and the active object.
                                ViewportInfoText(scene: scene, camera: camera, throughCamera: inCameraView,
                                                 size: split == .quad ? nil : viewportSize,
                                                 showsGrid: options.showOverlays)
                                    .padding(.leading, 14).padding(.top, 10)
                                    .allowsHitTesting(false)
                                HStack { cutToolBar; pickBar; cursorToolBar; measureToolBar; Spacer(minLength: 0) }
                                if options.measure.statistics, editingMesh, let stats = scene.editMeasurements?.statistics {
                                    StatisticsOverlay(statistics: stats)
                                        .padding(.leading, 14).padding(.top, 6)
                                }
                                // Fewer labels than Blender would draw, said in words.
                                if options.measure.measures, editingMesh, scene.transformReadout == nil,
                                   let note = scene.editMeasurements?.thinningNote {
                                    Text(note)
                                        .font(BTheme.Font.ui(11))
                                        .foregroundStyle(BTheme.text.opacity(0.9))
                                        .shadow(color: .black.opacity(0.6), radius: 1, y: 0.5)
                                        .frame(maxWidth: 420, alignment: .leading)
                                        .padding(.leading, 14).padding(.top, 6)
                                        .allowsHitTesting(false)
                                }
                                Spacer(minLength: 0)
                            }

                            // Blender's Sidebar, over the 3D View's right edge as
                            // Blender draws it, below Frame All and above the info row.
                            if showsSidebar {
                                SidebarN(scene: scene, session: session, bridge: bridge,
                                         camera: $camera, tool: tool,
                                         onClose: { showsSidebar = false })
                                    .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                                    .padding(.top, 70)
                                    .padding(.trailing, 8)
                                    .padding(.bottom, 54)
                            }

                            // What the render will take in, while the view stands where
                            // Look Through Camera put it. A viewport is rarely the frame's
                            // shape, so without this the view shows more than the picture
                            // will.
                            if let cameraView, camera.stillAt(cameraView.camera) {
                                GeometryReader { geometry in
                                    let size = geometry.size
                                    let fitted = size.width / size.height > cameraView.aspect
                                        ? CGSize(width: size.height * cameraView.aspect * 0.94, height: size.height * 0.94)
                                        : CGSize(width: size.width * 0.94, height: size.width / cameraView.aspect * 0.94)
                                    ZStack {
                                        // Blender's passepartout: everything outside the
                                        // frame dimmed, the frame itself untouched.
                                        Rectangle().fill(Color.black.opacity(0.35))
                                            .mask {
                                                ZStack {
                                                    Rectangle()
                                                    Rectangle()
                                                        .frame(width: fitted.width, height: fitted.height)
                                                        .blendMode(.destinationOut)
                                                }
                                                .compositingGroup()
                                            }
                                        Rectangle()
                                            .strokeBorder(BTheme.active.opacity(0.9), lineWidth: 1)
                                            .frame(width: fitted.width, height: fitted.height)
                                        Text(verbatim: cameraView.name)
                                            .font(BTheme.Font.ui(10)).foregroundStyle(BTheme.active)
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(BTheme.header.opacity(0.85))
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                            .position(x: size.width / 2,
                                                      y: (size.height - fitted.height) / 2 - 10)
                                    }
                                    .frame(width: size.width, height: size.height)
                                }
                                .allowsHitTesting(false)
                            }

                            // Adjust Last Operation. It costs nothing until something has
                            // run, and without it every operator is a guess you have to
                            // undo to correct — which is most of what a modelling session
                            // is.
                            VStack {
                                Spacer()
                                HStack {
                                    AdjustLastOperation(bridge: bridge)
                                    Spacer(minLength: 0)
                                }
                            }
                            .padding(.leading, 14)
                            .padding(.bottom, 64)

                            // Blender's navigation region, top right of the 3D View:
                            // the axis gizmo — a tap on an axis is that view — and the
                            // buttons Blender stacks under it, with Frame All.
                            // Over a clear layer, so a view shorter than the buttons
                            // is not stretched by them: stretched, the row of hints
                            // along the view's bottom fell under the editor below.
                            Color.clear.overlay(alignment: .topTrailing) {
                            VStack(alignment: .trailing, spacing: 14) {
                                VStack(alignment: .trailing, spacing: 10) {
                                    NavigationGizmo(camera: camera, onPick: { camera.snap(to: $0) },
                                                    onOrbit: { dx, dy in camera.orbitDrag(dx: Float(dx) * 0.008, dy: Float(dy) * 0.008) })
                                    ViewportNavButtons(camera: $camera, inCameraView: inCameraView,
                                                       hasCamera: cameraToLookThrough != nil,
                                                       toggleCameraView: toggleCameraView,
                                                       frameAll: { camera.frameAll(scene.objects) })
                                        .padding(.trailing, 22)
                                }
                                .helpAnchor(.navigation)
                                // Blender's arrow on the view's edge for a
                                // hidden Sidebar, under the navigation.
                                if !showsSidebar {
                                    sidebarEdgeTab.padding(.trailing, -10)
                                }
                            }
                            .padding(.top, 10)
                            // Beside the Sidebar when it is open, as Blender draws it.
                            .padding(.trailing, showsSidebar ? BTheme.Metric.sidebarWidth + 18 : 10)
                            }
                            // Blender's asset shelf: Sculpt Mode's brushes along
                            // the bottom of the view, above the status row.
                            if sculptingInBlender {
                                VStack {
                                    Spacer()
                                    SculptBrushShelf(scene: scene, session: session, bridge: bridge,
                                                     picked: { if tool.isSculptTool { tool = .sculptDraw } })
                                        .padding(.bottom, 50)
                                }
                            }
                            if sculptingHair { curvesSculptOverlay }
                            if let coarse = coarseSculptMesh {
                                VStack {
                                    coarseMeshCard(name: coarse.name, vertices: coarse.vertices, reached: coarse.reached)
                                        .padding(.top, 56).padding(.leading, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Spacer()
                                }
                            }
                            ViewportInfoRow(scene: scene, tool: tool)
                            // G, R or S running: X, Y, Z, Cancel and Confirm
                            // for a finger, above the status row.
                            VStack {
                                Spacer()
                                ModalTransformBar().padding(.bottom, 52)
                            }

                            if let report = shownReport {
                                reportBanner(report)
                            }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .typeBoundary()
                            }
                        }.foregroundStyle(BTheme.text)
                        if let split {
                            BEditorDivider(split == .vertical ? .vertical : .horizontal)
                            splitView(split, along: split == .quad ? .right : nil)
                        }
                        }
                        }
                        if showsEditors && !compact {
                            editorsDock(wide: wide, height: geo.size.height)
                                .frame(width: wide ? min(360, geo.size.width * 0.36) : nil,
                                       height: wide ? nil : geo.size.height * 0.42)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if showsEditors && compact {
                            // A drawer from the right edge, over the view; the
                            // header's editors button closes it.
                            editorsDock(wide: true, height: geo.size.height)
                                .frame(width: min(340, geo.size.width * 0.86))
                                .background(BTheme.topbar)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .shadow(color: .black.opacity(0.5), radius: 14)
                                .padding(.vertical, 6).padding(.trailing, 6)
                                .transition(.move(edge: .trailing))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: showsEditors)
                }
                .typeBoundary()
            }
            // The Timeline's own menus (T, R, V, X, Shift+S, its right-click)
            // open over the workspace as the 3D View's do.
            if showsShaderEditor || shadingTab || geometryTab {
                ShaderEditorView(scene: scene, session: session, bridge: bridge,
                                 close: { showsShaderEditor = false; if shadingTab || geometryTab { leaveShading() } },
                                 openMenu: { popupMenu = $0 }, geometry: geometryTab)
                    .staysDark()
                    .onAppear { shadingTabChanged(shadingTab) }
                    .onChange(of: shadingTab) { _, on in shadingTabChanged(on) }
                    .onDisappear { shadingTabChanged(false) }
                    .frame(height: shadingTab || geometryTab ? tabEditorHeight : shaderEditorHeight)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if uvTab && compact {
                UVEditor(scene: scene, session: session, bridge: bridge, close: leaveShading,
                             enterEdit: { setEditing(true) })
                    .staysDark()
                    .frame(height: tabEditorHeight)
            }
            if showsSequencer {
                SequencerView(scene: scene, session: session, bridge: bridge, close: { showsSequencer = false })
                    .staysDark()
                    .frame(height: shaderEditorHeight)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            AnimationDock(scene: scene, session: session, bridge: bridge, openMenu: { popupMenu = $0 },
                          editor: showsAnimationEditor || animationTab ? $animationEditorKind : nil,
                          editorHeight: animationTab ? animationTabHeight : shaderEditorHeight,
                          animationTab: animationTab,
                          closeEditor: { showsAnimationEditor = false; if animationTab { leaveShading() } })
                .staysDark()
                .helpAnchor(.timeline)
        }
        // The rows end here and the modifiers begin: see typeBoundary().
        .typeBoundary()
        // The height the workspace is offered, not the height its rows came
        // to: measured on the rows, a window made shorter kept the editors
        // at the taller window's height, and they covered the 3D View.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(GeometryReader { geo in
            Color.clear.onAppear { workspaceHeight = geo.size.height }
                .onChange(of: geo.size.height) { _, h in workspaceHeight = h }
        })
        // Blender's Animation workspace opens on the Dope Sheet.
        .onChange(of: animationTab) { _, on in if on { animationEditorKind = .dopeSheet } }
        // Blender's UV Editing workspace opens in Edit Mode.
        .onChange(of: uvTab, initial: true) { _, on in if on { enterEditForUVTab() } }
        // And when the tab was opened before there was anything to edit: at
        // launch, before Blender had answered, with nothing selected, or
        // while a script that makes the object ran. The tab then stayed in
        // Object Mode, where the UV Editor is a picture (a tester's report,
        // 2026-12-11). On a child view: one more .onChange on this body and
        // the type checker gives up.
        .background(UVTabEditWatch(active: scene.activeID, real: session.usesRealBlender,
                                   running: session.isRunning, on: uvTab, waits: uvTabWaits,
                                   enter: enterEditForUVTab))
        .sheet(isPresented: Binding(get: { panel != nil }, set: { if !$0 { panel = nil } }),
               onDismiss: { renderOpening = nil }) {
            NavigationStack {
                Group {
                    switch panel {
                    case "Tool Settings":
                        TransformToolsPanel(scene: scene, bridge: bridge,
                                            increment: $options.snapIncrement)
                    case "Animation": TimelineView(scene: scene, session: session)
                    case "Render": RenderingWorkspace(scene: scene, session: session, bridge: bridge, camera: $camera,
                                                      opening: renderOpening)
                    case "Image to 3D Model" where !RegionGate.shared.hidesImageTo3D:
                        ImageToModelSheet(scene: scene, session: session, bridge: bridge) { panel = nil }
                    default: EmptyView()
                    }
                }
                .navigationTitle(panel ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } } }
            }
            // A picture wants the room: half a sheet showed a 1920 × 1080
            // render as a thumbnail. The panels that are lists still open
            // half-height, where the viewport stays in view behind them.
            .presentationDetents(panel == "Render" || panel == "Image to 3D Model"
                                 ? [.large] : [.medium, .large])
        }
        // A model made from a picture is its texture: show it in Material
        // Preview, framed, rather than as a grey lump in Solid.
        // Blender's Render menu, from the top bar and the menu bar
        // (RenderPanelAction); an open Render panel answers it itself.
        .onReceive(NotificationCenter.default.publisher(for: RenderPanelAction.notification)) { note in
            if let action = RenderPanelAction(note) { openRender(action) }
        }
        .onReceive(NotificationCenter.default.publisher(for: StarterTemplate.didLoad)) { _ in
            // After the mirror has the new scene: its camera, else everything.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                cameraView = nil
                viewBeforeCamera = nil
                lookThroughCamera()
                if !inCameraView { camera.frameAll(scene.objects) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ImageToModelImport.didCreate)) { _ in
            shading = .material
            _ = camera.frameSelected(in: scene)
        }
        // Whether Shade Auto Smooth can run here at all, asked of Blender
        // once; again after a script, if one was running when it was asked.
        .task(id: session.isRunning) { session.probeEssentialsLibrary() }
        #if DEBUG
        // `-panel <name>` opens one of the More menu's panels at launch, so a
        // panel can be photographed without tapping through a menu:
        // "Outliner", "Properties", "Tool Settings", "Render", "Image to 3D
        // Model".
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-panel"), i + 1 < args.count { show(args[i + 1]) }
        }
        // `-render-action renderAnimation` (or renderImage, viewRender,
        // viewAnimation): the top bar's Render menu row, pressed once a
        // `-eval64` script has finished (RenderingWorkspace's DEBUG lines
        // report the render; `-render-cancel-at <n>` presses Cancel at frame n).
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-render-action"), i + 1 < args.count,
                  let action = RenderPanelAction(rawValue: args[i + 1]), bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            print("[bk-render] Render menu: \(action.title)")
            fflush(stdout)
            action.post()
            // `-render-close-after <s>`: Done pressed that long after, with the
            // render under way; `-render-reopen-after <s>`: Render ▸ View
            // Render that long after that. The render goes on in between
            // (`RenderJob`), and the lines it prints say so.
            if let j = args.firstIndex(of: "-render-close-after"), j + 1 < args.count, let wait = Double(args[j + 1]) {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                print("[bk-render] Done pressed · rendering \(RenderJob.shared.rendering)")
                fflush(stdout)
                panel = nil
                if let k = args.firstIndex(of: "-render-reopen-after"), k + 1 < args.count, let back = Double(args[k + 1]) {
                    try? await Task.sleep(nanoseconds: UInt64(back * 1e9))
                    print("[bk-render] View Render · rendering \(RenderJob.shared.rendering) · sheet \(panel ?? "closed")")
                    fflush(stdout)
                    RenderPanelAction.viewRender.post()
                }
            }
        }
        // `-sculpt-enter` picks Sculpt from the Sculpt menu (`choose`) once a
        // `-eval64` script has finished: Blender's Sculpt Mode on the active
        // object, the way a tap does. `-sculpt-stroke` (MetalViewportView)
        // then strokes it.
        // Keyed on the bridge: a task keeps the view it started with, and the
        // bridge arrives after the first one.
        .task(id: bridge == nil) {
            guard ProcessInfo.processInfo.arguments.contains("-sculpt-enter"), bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            choose(.sculptDraw)
            print("[bk] sculpt-enter: Blender in \(scene.mode.bpyMode) on \(scene.active?.name ?? "nothing"); "
                  + "banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")")
            fflush(stdout)
        }
        #if DEBUG
        // `-sculpt-tool <case>`: a Sculpt Mode tool taken in hand after
        // `-sculpt-enter`, for a picture of its settings row.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-sculpt-tool"), i + 1 < args.count, bridge != nil,
                  let wanted = ActiveTool.allCases.first(where: { "\($0)" == args[i + 1] }) else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            choose(wanted)
        }
        // `-mode-walk`: the mode menu's rows one after another, from each
        // mode to the next, printing the mode Blender is then in.
        .task(id: bridge == nil) {
            guard ProcessInfo.processInfo.arguments.contains("-mode-walk"), bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            let steps: [(String, () -> Void)] = [
                ("Draw Mode", { drawMode() }), ("Edit Mode", { enterMeshMode(.edit) }),
                ("Sculpt Mode", { enterMeshMode(.sculpt) }), ("Draw Mode", { drawMode() }),
                ("Sculpt Mode", { enterMeshMode(.sculpt) }), ("Edit Mode", { enterMeshMode(.edit) }),
                ("Draw Mode", { drawMode() }), ("Object Mode", { toObjectMode() })]
            for (name, step) in steps {
                step()
                try? await Task.sleep(nanoseconds: 700_000_000)
                print("[bk-mode] \(name): Blender in \(scene.mode.bpyMode) on \(scene.active?.name ?? "nothing"); "
                      + "banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")")
                fflush(stdout)
            }
        }
        #endif
        // `-xray` turns on X-Ray, as View Style ▸ X-Ray does.
        .task { if ProcessInfo.processInfo.arguments.contains("-xray") { options.xray = true } }
        // `-shading solid|material|wireframe` picks Viewport Shading, as the
        // header's buttons do, for a picture of a material in either.
        // The smoke of gas Fluid domains, read again when the scene or the
        // frame changes; a scene without one is asked once per change only.
        .task(id: "\(session.backendRevision)|\(session.isRunning)") {
            guard let bridge, session.usesRealBlender, !session.isRunning else { return }
            let found = bridge.capture("import _blenderkit_smoke\nprint(_blenderkit_smoke.has_domains())")?
                .trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("True") ?? false
            if found != hasSmokeDomains { hasSmokeDomains = found }
            readSmoke()
        }
        .task(id: scene.frameCurrent) {
            // Blender may still be on the frame: wait for it, as the frame's own read does.
            for _ in 0..<20 where session.isRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
            if !Task.isCancelled { readSmoke() }
        }
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-shading"), i + 1 < args.count,
               let picked = ViewportShading(rawValue: args[i + 1]) {
                shading = picked
            }
            #if DEBUG
            // `-quad-view` opens View ▸ Area ▸ Toggle Quad View, for a
            // picture of four views in one shading.
            if args.contains("-quad-view") { split = .quad }
            #endif
        }
        #if DEBUG
        // `-demo-orbit <degrees a second>[,<seconds before it starts>]` turns
        // the view about the scene, for a recording of the app.
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-demo-orbit"), i + 1 < args.count else { return }
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            guard let rate = parts.first else { return }
            try? await Task.sleep(nanoseconds: UInt64((parts.count > 1 ? parts[1] : 0) * 1e9))
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                let now = Date()
                camera.azimuth += Float(rate * .pi / 180 * now.timeIntervalSince(last))
                last = now
            }
        }
        // `-demo-view <distance>,<azimuth°>,<elevation°>[,<x>,<y>,<z>[,<seconds>]]`
        // is the view, about that point, for a screenshot or a recording, set
        // that long after launch (a `-eval64` script frames the scene when it ends).
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-demo-view"), i + 1 < args.count else { return }
            let n = args[i + 1].split(separator: ",").compactMap { Float($0) }
            guard n.count >= 3 else { return }
            try? await Task.sleep(nanoseconds: UInt64((n.count >= 7 ? Double(n[6]) : 1.5) * 1e9))
            camera.distance = n[0]
            camera.azimuth = n[1] * .pi / 180
            camera.elevation = n[2] * .pi / 180
            if n.count >= 6 { camera.target = SIMD3(n[3], n[4], n[5]) }
        }
        // `-measure-overlays stats,length,eangle,area,fangle`: Viewport
        // Overlays' Statistics and Measurement switches, as the More menu
        // sets them, for `-measure-ops`.
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-measure-overlays"), i + 1 < args.count {
                let on = Set(args[i + 1].split(separator: ",").map(String.init))
                options.measure = MeasureOverlays(statistics: on.contains("stats"), edgeLength: on.contains("length"),
                                                  edgeAngle: on.contains("eangle"), faceArea: on.contains("area"),
                                                  faceAngle: on.contains("fangle"))
            }
        }
        #endif
        .typeBoundary()
        // `-region-action intersect` picks the select tools' mode, as the
        // Select tool menu's Mode rows do.
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-region-action"), i + 1 < args.count,
               let mode = SelectAction(rawValue: args[i + 1]) {
                regionAction = mode
            }
        }
        // `-select-menu a,b,…` presses Select menu rows (`SelectMenu.Command(token:)`)
        // through `select`, the call the rows make, once a `-eval64` script
        // (and any `-region-select`) has finished, and prints what Blender
        // holds after each, read back from Blender, beside what the viewport
        // shows.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-select-menu"), i + 1 < args.count, bridge != nil else { return }
            try? await Task.sleep(nanoseconds: UInt64((Double(args.firstIndex(of: "-select-menu-delay")
                .flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 3)) * 1e9))
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            for token in args[i + 1].split(separator: ",").map(String.init) {
                // `adjust:key=value` moves a field of the redo panel, through
                // `readjust`, the call the panel's own fields make.
                if token.hasPrefix("adjust:") {
                    let pair = token.dropFirst("adjust:".count).split(separator: "=").map(String.init)
                    let before = selectionSummary()
                    var result = "no adjustable operator"
                    if pair.count == 2, let v = Double(pair[1]), var op = bridge?.adjustable {
                        op[pair[0]] = v
                        result = bridge?.readjust(op).map { "re-ran \($0.python)" } ?? "REFUSED"
                    }
                    print("[bk] select-menu \(token): \(result); \(before.blender) -> \(selectionSummary().blender) "
                          + "in Blender; the viewport shows \(selectionSummary().shown)")
                    fflush(stdout)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                guard let command = SelectMenu.Command(token: token) else {
                    print("[bk] select-menu \(token): no such row"); continue
                }
                let before = selectionSummary()
                bridge?.dismissReport(bridge?.report?.id ?? -1)
                select(command)
                // The redo panel's fields as it displays them.
                let fields = bridge?.adjustable.map { op in
                    " [" + op.parameters.map { "\($0.label) \($0.display)" }.joined(separator: ", ") + "]"
                } ?? ""
                print("[bk] select-menu \(token): \(before.blender) -> \(selectionSummary().blender) in Blender; "
                      + "the viewport shows \(selectionSummary().shown); adjustable: \(bridge?.adjustable?.name ?? "no")"
                      + "\(fields); banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")")
                fflush(stdout)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            print("[bk] select-menu: done"); fflush(stdout)
        }
        // `-object-ops a,b,…` presses Object and Mesh menu rows through the
        // calls the rows make, once a `-eval64` script has finished, and
        // prints after each what Blender holds — every object's type, parent
        // and vertex count, read from Blender — beside what the app shows:
        // the mirror's objects and the Outliner's tree. Tokens: `select:A+B`
        // (the Outliner's tap, then a tap adding each further name — the last
        // is active), `edit` and `object` (Edit Mesh and Done), `all` (A),
        // `none` (Alt+A),
        // `dup` (Duplicate, Shift+D: elements in Edit Mode), `dup-linked`, `join`, `parent`, `parent-keep`, `clear`,
        // `clear-keep`, `clear-inverse`, `convert-mesh`, `convert-curve`,
        // `mesh:<LastOperator.Mesh>` (with the menu's `meshPointer`),
        // `extrude-cursor` (Mesh ▸ Vertex ▸ Extrude to Cursor or Add),
        // `separate:<SELECTED|MATERIAL|LOOSE>` (Mesh ▸ Separate's rows),
        // `cursor:x;y;z` (the 3D cursor, as the Sidebar writes it), `py:<base64>` (a script line, as the
        // console runs it), `cap:<base64>` (what a script prints), `shear`, `adjust:key=value` (the redo
        // panel), `undo`, `redo`, `field:<location|rotation|scale>:<axis>=
        // <value>` (a Transform field of the active object), and, to read what
        // the screen says: `ax` (every accessibility label in the windows),
        // `steps` (Blender's undo history by name), `panel:<name>` and
        // `close` (a More-menu sheet: Outliner, Properties, Tool Settings,
        // Render), `search` (the Operator Search), `tool:<ActiveTool>`,
        // `paintmode:<weightPaint|vertexPaint>` (the mode menu's row),
        // `aim-camera` (Cameras ▸ Align Active Camera to View),
        // `normals` (the active mesh's shading normals against Blender's
        // corner normals), `view-stats` (the 3D View's own frame, measured)
        // and `render-stats` (the viewport drawn offscreen, measured), with
        // `winding:old` / `winding:blender` (the renderer's front face for a
        // mirrored object as it was, or as Blender flips it) and
        // `culling:old` / `culling:blender` (back faces culled as they were,
        // or both sides drawn as Blender's 3D View draws them) and
        // `shading:old` / `shading:blender` (every surface by its vertex
        // normals as before, or by Blender's face and corner normals).
        .task(id: bridge == nil) { await runObjectOps() }
        // `-symmetry-ops a,b,…` drives mirror editing through the calls the
        // controls make, once a `-eval64` script has finished, and prints
        // after each what Blender holds beside what the app shows. Tokens:
        // `edit` and `object` (Edit Mesh and Done); `mode:vertexPaint|weightPaint|
        // texturePaint` (a paint mode, as `choose` enters it); `proportional:on|off
        // [:size[:falloff[:connected]]]`
        // (the Proportional menu's toggle, Size, Falloff and Connected Only); `toggle:x|y|z|topology`
        // (the header's button, `toggleSymmetry`); `drag:translate|rotate|scale
        // :0|1|2|screen:<amount>` — a gizmo drag with that handle, `amount`
        // the handle-lengths moved, the degrees turned or the scale ratio —
        // through make, beginSession, resolve, snapping, apply, then the
        // roll-back and `bridge.run` endGizmo does, printing the preview held
        // against Blender's result; `mesh:<LastOperator.Mesh>`; `undo`.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-symmetry-ops"), i + 1 < args.count, bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            func blenderSide() -> String {
                bridge?.capture("""
                    import bmesh
                    _o = bpy.context.view_layer.objects.active
                    if _o is None or _o.type != 'MESH':
                        print('no active mesh')
                    else:
                        _d = _o.data
                        _flags = ''.join(c for c, p in (('x', 'use_mirror_x'), ('y', 'use_mirror_y'),
                                         ('z', 'use_mirror_z'), ('t', 'use_mirror_topology')) if getattr(_d, p))
                        if _o.mode == 'EDIT':
                            _co = [v.co for v in bmesh.from_edit_mesh(_d).verts]
                        else:
                            _co = [v.co for v in _d.vertices]
                        print(f"{_o.name} {_o.mode} flags '{_flags}' " + ' '.join('%.6f %.6f %.6f' % tuple(c) for c in _co))
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
            }
            /// Blender's vertices, from what `blenderSide` printed.
            func blenderVertices(_ said: String) -> [SIMD3<Float>] {
                let numbers = said.split(separator: " ").dropFirst(4).compactMap { Float($0) }
                return stride(from: 0, to: numbers.count - 2, by: 3).map {
                    SIMD3(numbers[$0], numbers[$0 + 1], numbers[$0 + 2])
                }
            }
            for token in args[i + 1].split(separator: ",").map(String.init) {
                bridge?.dismissReport(bridge?.report?.id ?? -1)
                let parts = token.split(separator: ":").map(String.init)
                var said = ""
                switch parts[0] {
                case "edit":   setEditing(true)
                case "object": setEditing(false)
                case "undo":   session.performUndo()
                case "mode":
                    // A paint mode, entered as `choose` enters one: out of
                    // Blender's edit mode, then the interface's mode, with
                    // Blender left in object mode underneath.
                    guard parts.count == 2, let next = InteractionMode(rawValue: parts[1]), next.isBrushMode,
                          next != .sculpt else { said = "mode:vertexPaint|weightPaint|texturePaint"; break }
                    if editing { bridge?.run(Bpy.setMode(.object), undo: UndoStep.editMode) }
                    // Weight Paint and Vertex Paint are Blender's own here, as
                    // the mode menu enters them; Texture Paint the app's.
                    if PaintModeBpy.modes.contains(next), session.usesRealBlender {
                        enterPaintMode(next)
                    } else {
                        scene.setMode(next)
                    }
                case "proportional":
                    // The Proportional menu's toggle and its Size items.
                    bridge?.run(ToolsBpy.proportional(parts.count > 1 && parts[1] == "on", editing: editing))
                    if parts.count > 2, let v = Float(parts[2]) { bridge?.run(ToolsBpy.size(v)) }
                    // `proportional:on:<size>:<falloff>:connected` — the Falloff
                    // menu and Connected Only too.
                    if parts.count > 3, let f = MeshEditor.ProportionalFalloff(rawValue: parts[3]) {
                        bridge?.run(ToolsBpy.falloff(f))
                    }
                    if parts.count > 2 { bridge?.run(ToolsBpy.connected(parts.count > 4 && parts[4] == "connected")) }
                    said = "proportional \(scene.tools.isProportional(editing: editing)) size \(scene.tools.size) "
                        + "falloff \(scene.tools.falloff.rawValue) connected \(scene.tools.connected)"
                case "toggle":
                    guard parts.count == 2, let flag = SymmetryBpy.Flag.allCases
                        .first(where: { $0.property == "use_mirror_" + parts[1] }) else { said = "no such flag"; break }
                    toggleSymmetry(flag)
                case "mesh":
                    guard parts.count == 2, let op = LastOperator.Mesh(rawValue: parts[1]) else { said = "no such row"; break }
                    let before = scene.active?.mesh.vertices.map(\.position) ?? []
                    let made = LastOperator.mesh(op, spinningAround: scene.active?.location,
                                                 symmetry: scene.active?.symmetry)
                    bridge?.perform(made)
                    let after = scene.active?.mesh.vertices.map(\.position) ?? []
                    let moved = zip(before, after).filter { simd_distance($0, $1) > 1e-5 }
                    said = "sent \(made.python); \(moved.count) vertices moved, "
                        + "\(zip(before, after).filter { $0.x < -1e-4 && simd_distance($0, $1) > 1e-5 }.count) on -X"
                case "drag":
                    guard parts.count == 4, let amount = Double(parts[3]) else { said = "drag:mode:handle:amount"; break }
                    let mode: TransformGizmo.Mode = parts[1] == "rotate" ? .rotate : parts[1] == "scale" ? .scale : .translate
                    let handle: TransformGizmo.Handle = Int(parts[2]).map { .axis($0) } ?? .screen
                    let size = CGSize(width: 1000, height: 800)
                    guard let obj = scene.active,
                          let g = TransformGizmo.make(mode: mode, scene: scene, options: options,
                                                      camera: camera, size: size) else { said = "no gizmo"; break }
                    let p = TransformGizmo.Projection(camera: camera, size: size)
                    guard let c = p.project(g.origin) else { said = "gizmo off screen"; break }
                    var a = CGPoint(x: c.x + 60, y: c.y - 40), b = a
                    switch (mode, handle) {
                    case (.rotate, _):
                        let r: CGFloat = 110, t = CGFloat(amount) * .pi / 180
                        a = CGPoint(x: c.x + r, y: c.y)
                        b = CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t))
                    case (_, .axis(let k)):
                        guard let tip = p.project(g.origin + g.axes[k] * g.radius) else { break }
                        a = tip
                        b = CGPoint(x: tip.x + (tip.x - c.x) * CGFloat(amount), y: tip.y + (tip.y - c.y) * CGFloat(amount))
                    default:
                        b = CGPoint(x: a.x + 60 * CGFloat(amount), y: a.y - 40 * CGFloat(amount))
                    }
                    let start = obj.mesh.vertices.map(\.position)
                    let session = TransformGizmo.beginSession(handle: handle, at: a, gizmo: g, scene: scene,
                                                              camera: camera, size: size, options: options)
                    guard let raw = TransformGizmo.resolve(session, at: b) else { said = "no result"; break }
                    let result = TransformGizmo.snapping(raw, session: session, at: b).result
                    TransformGizmo.apply(result, session: session)
                    let preview = obj.mesh.vertices.map(\.position)
                    let python = TransformGizmo.python(result, session: session)
                    // As endGizmo does, through the same call: rolled back,
                    // then performed — or nothing sent when the mirror leaves
                    // Blender nothing to transform.
                    TransformGizmo.rollBack(session)
                    let blenderBefore = blenderVertices(blenderSide())
                    if let bridge { TransformGizmo.commit(result, session: session, bridge: bridge) }
                    let shown = obj.mesh.vertices.map(\.position)
                    let blender = blenderVertices(blenderSide())
                    func gap(_ x: [SIMD3<Float>], _ y: [SIMD3<Float>]) -> String {
                        x.count == y.count ? String(format: "%.1e", zip(x, y).map { simd_distance($0, $1) }.max() ?? 0)
                                           : "counts \(x.count) vs \(y.count)"
                    }
                    // Which vertices moved: the preview's among the drawn
                    // positions, Blender's among its own coordinates — under
                    // a modifier shown in edit mode the two differ, and only
                    // the second is what the mirror pairs on.
                    let previewMoved = start.indices.filter { simd_distance(start[$0], preview[$0]) > 1e-4 }
                    let blenderMoved = blender.count == blenderBefore.count
                        ? blender.indices.filter { simd_distance(blenderBefore[$0], blender[$0]) > 1e-4 } : []
                    let deformed = obj.editTopology?.blenderPositions.isEmpty == false
                    said = "sent \(TransformGizmo.nothingToCommit(session) == nil ? python : "nothing"); "
                        + "followers \(session.edit?.symmetry?.followers.count ?? 0)"
                        + (deformed ? " (paired on Blender's coordinates, a modifier moves what is drawn)" : "") + "; "
                        + "preview moved \(previewMoved.count) \(previewMoved), Blender moved \(blenderMoved.count) \(blenderMoved); "
                        + (deformed ? "" : "preview vs Blender \(gap(preview, blender)), ")
                        + "preview vs the mirror after \(gap(preview, shown))"
                default:
                    said = "no such token"
                }
                let symmetry = scene.active?.symmetry ?? MeshSymmetry()
                let blender = blenderSide()
                print("[bk] symmetry-ops \(token): \(said)")
                print("[bk]   \(scene.mode.bpyMode) mode; the header shows \(symmetry.label.isEmpty ? "none" : symmetry.label)"
                      + (symmetry.topology ? " + Topology" : "") + "; Blender: "
                      + blender.split(separator: " ").prefix(4).joined(separator: " ")
                      + "; banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")")
                fflush(stdout)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            print("[bk] symmetry-ops: done"); fflush(stdout)
        }
        // `-points-ops a,b,…` drives Edit Mode on curves and lattices through
        // the calls the controls make, once a `-eval64` script has finished,
        // and prints after each what Blender holds — the edited object's
        // selected points and their positions, read from Blender — beside
        // what the app shows. Tokens: `select:Name` (the Outliner's tap),
        // `edit`, `object` (Edit Curve / Edit Lattice and Done),
        // `tap:i[:extend]` (a tap 3 points right of and 2 above point i, through
        // `pointTap`), `box:x0:y0:x1:y1` (view fractions, through
        // `pointRegion`), `drag:translate|rotate|scale:0|1|2:amount:frames` (a
        // gizmo drag through make, beginSession, beginPointDrag, a preview per
        // frame and the commit, as the viewport's coordinator runs them; a
        // sixth part `what@k` does `what` after frame k, mid-gesture: `undo`,
        // `redo`, `tab`, `done` or `tap` the way the top bar, the keyboard and
        // the viewport send them, which the drag's hold refuses, or
        // `bypass-mode` / `bypass-points`, a mode change or a point moved
        // straight into Blender past the hold, which the next frame refuses),
        // `curve:<row>` and `lattice:<row>` (the menus' rows), `all`, `none`,
        // `delete`, `stale-mesh-tap` (marks a mesh selection pending, as a tap
        // on an emptied curve once did), `data:property=value` (a Data tab
        // field), `add-lattice`
        // (Add ▸ Lattice), `lattice-mod:Mesh:Lattice` (Add Modifier ▸ Lattice
        // on Mesh and its Object field), `cube-top:Name`, `undo`, `redo`.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-points-ops"), i + 1 < args.count, let bridge else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            let size = CGSize(width: 1000, height: 800)
            func blenderPoints() -> String {
                bridge.capture("""
                    import _blenderkit_points as _bk_pts
                    _o = bpy.context.view_layer.objects.active
                    if _o is None or not _bk_pts.edits_points(_o) or not _bk_pts._editing(_o):
                        print(f"{_o.name if _o else '-'} {_o.mode if _o else '-'}")
                    else:
                        _p, _f, _l = _bk_pts.cage(_o)
                        _sel = [i for i, f in enumerate(_f) if f & 1]
                        _cyc = [s.use_cyclic_u for s in _o.data.splines] if _o.type == 'CURVE' else []
                        print(f"{_o.name} {_o.mode} {len(_f)} points, cyclic {_cyc}, selected {_sel}; "
                              + ' '.join('%d:(%.4f %.4f %.4f)' % (i, _p[3*i], _p[3*i+1], _p[3*i+2]) for i in _sel[:9]))
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
            }
            for token in args[i + 1].split(separator: ",").map(String.init) {
                bridge.dismissReport(bridge.report?.id ?? -1)
                let parts = token.split(separator: ":").map(String.init)
                let started = Date()
                var said = ""
                switch parts[0] {
                case "select":
                    guard parts.count == 2 else { said = "select:Name"; break }
                    bridge.select(Bpy.select(parts[1]))
                case "edit":   setEditing(true)
                case "object": setEditing(false)
                case "undo":   session.performUndo()
                case "redo":   session.performRedo()
                case "all":    bridge.run(selectAllCommand("SELECT"), undo: SelectMenu.selectAllUndo)
                case "none":   bridge.run(selectAllCommand("DESELECT"), undo: SelectMenu.selectAllUndo)
                case "delete": deleteSelected()
                case "stale-mesh-tap":
                    scene.editSelection.vertices = [0]
                    scene.editSelectionPending = true
                case "add-lattice":
                    bridge.add(.lattice, at: scene.cursor, view: camera)
                case "tap":
                    guard parts.count >= 2, let k = Int(parts[1]), let (object, cage) = scene.editedPoints, k < cage.count,
                          let p = cage.screenPoints(model: object.modelMatrix,
                                                    viewProjection: camera.viewProjection(aspect: 1.25), size: size)[k]
                    else { said = "no such point on screen"; break }
                    let action: SelectAction = parts.count > 2 && parts[2] == "extend" ? .extend : .set
                    if let (target, next) = MetalViewportView.pointTap(at: CGPoint(x: p.x + 3, y: p.y - 2), scene: scene,
                                                                       camera: camera, size: size, action: action) {
                        bridge.select(PointsBpy.select(next, object: target.name))
                        said = "picked \(next.sorted())"
                    } else {
                        said = "the tap changed nothing"
                    }
                case "wpaint": enterPaintMode(.weightPaint)
                case "paintbone":
                    // Weight Paint's Ctrl+tap midway between two points of the
                    // armature's wire.
                    guard parts.count >= 4, let i = Int(parts[2]), let j = Int(parts[3]),
                          let armature = scene.objects.first(where: { $0.name == parts[1] }),
                          i < armature.mesh.vertices.count, j < armature.mesh.vertices.count else { said = "paintbone:Armature:i:j"; break }
                    let vp = camera.viewProjection(aspect: Float(size.width / size.height))
                    func at(_ k: Int) -> CGPoint? {
                        BoxSelect.project((armature.modelMatrix * SIMD4(armature.mesh.vertices[k].position, 1)).xyz,
                                          viewProjection: vp, size: size)
                    }
                    guard let p = at(i), let q = at(j) else { said = "off screen"; break }
                    if let (name, vertex) = MetalViewportView.paintBone(at: CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2),
                                                                        scene: scene, camera: camera, size: size),
                       let mesh = scene.active {
                        let outcome = bridge.run("import _blenderkit_bones\n_blenderkit_bones.paint_bone("
                                                 + "\(Bpy.quote(mesh.name)), \(Bpy.quote(name)), \(vertex))", undo: "Select Bone")
                        said = "bone point \(vertex) of \(name), mode \(scene.mode): \(outcome)"
                    } else {
                        said = "no bone under the tap (mode \(scene.mode), active \(scene.active?.name ?? "-"), \(armature.mesh.vertices.count) wire points)"
                    }
                case "tapbone":
                    // A tap on the middle of bone k's body.
                    guard parts.count >= 2, let k = Int(parts[1]), let (object, cage) = scene.editedPoints,
                          2 * k + 1 < cage.count else { said = "no such bone"; break }
                    let screen = cage.screenPoints(model: object.modelMatrix,
                                                   viewProjection: camera.viewProjection(aspect: Float(size.width / size.height)),
                                                   size: size)
                    guard let p = screen[2 * k], let q = screen[2 * k + 1] else { said = "bone off screen"; break }
                    let action: SelectAction = parts.count > 2 && parts[2] == "extend" ? .extend : .set
                    if let (target, next) = MetalViewportView.pointTap(at: CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2),
                                                                       scene: scene, camera: camera, size: size, action: action) {
                        bridge.select(PointsBpy.select(next, object: target.name))
                        said = "picked \(next.sorted())"
                    } else {
                        said = "the tap changed nothing"
                    }
                case "box":
                    let f = parts.dropFirst().compactMap(Double.init).map { CGFloat($0) }
                    guard f.count == 4 else { said = "box:x0:y0:x1:y1"; break }
                    let region = SelectionRegion.box(CGRect(x: f[0] * size.width, y: f[1] * size.height,
                                                            width: (f[2] - f[0]) * size.width,
                                                            height: (f[3] - f[1]) * size.height))
                    if let (target, next) = MetalViewportView.pointRegion(region, scene: scene, camera: camera,
                                                                          size: size, action: .set) {
                        bridge.run(PointsBpy.select(next, object: target.name), undo: region.undoName, quiet: true)
                        said = "boxed \(next.sorted())"
                    } else {
                        said = "the box changed nothing"
                    }
                case "drag":
                    guard parts.count == 5 || parts.count == 6, let amount = Double(parts[3]),
                          let frames = Int(parts[4]), frames > 0 else {
                        said = "drag:mode:handle:amount:frames[:what@k]"; break
                    }
                    let interruption = parts.count == 6 ? parts[5].split(separator: "@").map(String.init) : []
                    let interruptAt = interruption.count == 2 ? Int(interruption[1]) ?? 0 : 0
                    let mode: TransformGizmo.Mode = parts[1] == "rotate" ? .rotate : parts[1] == "scale" ? .scale : .translate
                    let handle: TransformGizmo.Handle = Int(parts[2]).map { .axis($0) } ?? .screen
                    guard let g = TransformGizmo.make(mode: mode, scene: scene, options: options,
                                                      camera: camera, size: size) else { said = "no gizmo"; break }
                    let p = TransformGizmo.Projection(camera: camera, size: size)
                    guard let c = p.project(g.origin) else { said = "gizmo off screen"; break }
                    var a = CGPoint(x: c.x + 60, y: c.y - 40)
                    var path: (CGFloat) -> CGPoint = { t in CGPoint(x: a.x + 60 * CGFloat(amount) * t, y: a.y - 40 * CGFloat(amount) * t) }
                    switch (mode, handle) {
                    case (.rotate, _):
                        let r: CGFloat = 110
                        let turn: CGFloat = CGFloat(amount) * .pi / 180
                        a = CGPoint(x: c.x + r, y: c.y)
                        path = { t in CGPoint(x: c.x + r * cos(turn * t), y: c.y + r * sin(turn * t)) }
                    case (_, .axis(let k)):
                        guard let tip = p.project(g.origin + g.axes[k] * g.radius) else { break }
                        a = tip
                        path = { t in CGPoint(x: tip.x + (tip.x - c.x) * CGFloat(amount) * t,
                                              y: tip.y + (tip.y - c.y) * CGFloat(amount) * t) }
                    default:
                        break
                    }
                    let session = TransformGizmo.beginSession(handle: handle, at: a, gizmo: g, scene: scene,
                                                              camera: camera, size: size, options: options)
                    guard let points = session.points else { said = "not a points drag"; break }
                    guard bridge.beginPointDrag(object: points.object.name, followers: points.followers,
                                                undo: session.gizmo.mode.undoName) else { said = "Blender refused the drag"; break }
                    var last: TransformGizmo.Result?
                    var costs: [Double] = []
                    var refused = false
                    let placeQuery = "_o = bpy.data.objects[\(Bpy.quote(points.object.name))]\n"
                        + "print('%.4f %.4f %.4f %s' % (*_o.matrix_world.translation, _o.mode))"
                    let placeBefore = bridge.capture(placeQuery) ?? "?"
                    for k in 1...frames {
                        guard let raw = TransformGizmo.resolve(session, at: path(CGFloat(k) / CGFloat(frames))) else { continue }
                        let result = TransformGizmo.snapping(raw, session: session, at: path(CGFloat(k) / CGFloat(frames))).result
                        guard result != last else { continue }
                        let t0 = Date()
                        if !bridge.previewPointDrag(TransformGizmo.python(result, session: session),
                                                    undo: session.gizmo.mode.undoName) {
                            said += "frame \(k) refused: \(bridge.report?.message ?? "?"); "
                            bridge.cancelPointDrag()
                            refused = true
                            break
                        }
                        costs.append(Date().timeIntervalSince(t0) * 1000)
                        last = result
                        guard k == interruptAt else { continue }
                        // Mid-gesture, through the same calls the controls make.
                        let stepsBefore = self.session.backendRevision
                        bridge.dismissReport(bridge.report?.id ?? -1)
                        switch interruption[0] {
                        case "undo": self.session.performUndo()
                        case "redo": self.session.performRedo()
                        case "tab": toggleEditing()
                        case "done": setEditing(false)
                        case "tap": bridge.select(PointsBpy.select([0], object: points.object.name))
                        case "bypass-mode": _ = bridge.capture("bpy.ops.object.mode_set(mode='OBJECT')")
                        case "bypass-points":
                            _ = bridge.capture("""
                                _s = bpy.data.objects[\(Bpy.quote(points.object.name))].data.splines[0]
                                _p = _s.bezier_points[0] if _s.type == 'BEZIER' else _s.points[0]
                                _p.co.x += 0.5
                                """)
                        default: said += "no such interruption; "
                        }
                        said += "\(interruption[0]) after frame \(k): hold \(bridge.pointDragOpen ? "on" : "off"), "
                            + "history revision \(stepsBefore) -> \(self.session.backendRevision), "
                            + "banner \(bridge.report.map { $0.message } ?? "none"), "
                            + "console \(self.session.console.last?.text ?? ""), Blender \(blenderPoints()); "
                    }
                    said += "object before \(placeBefore), after \(bridge.capture(placeQuery) ?? "?"); "
                    guard !refused else { said += "the drag was cancelled"; break }
                    let previewCage = points.object.controlCage
                    let previewMesh = points.object.mesh.vertices.map(\.position)
                    let followerMeshes = points.followers.compactMap { name in scene.objects.first { $0.name == name } }
                        .map { ($0.name, $0.mesh.vertices.map(\.position)) }
                    // Where the viewport drew each follower on the last frame.
                    let followerPlaces = points.followers.compactMap { name in scene.objects.first { $0.name == name } }
                        .map { ($0.name, $0.modelMatrix.columns.3) }
                    if let last {
                        let python = TransformGizmo.python(last, session: session)
                        let committed = bridge.commitPointDrag(python, undo: session.gizmo.mode.undoName)
                        said += "sent \(python)\(committed.succeeded ? "" : " — refused: \(committed.error ?? "?")"); "
                    } else {
                        bridge.cancelPointDrag()
                        said += "nothing moved; "
                    }
                    func gap(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> String {
                        a.count == b.count ? String(format: "%.1e", zip(a, b).map { simd_distance($0, $1) }.max() ?? 0)
                                           : "counts \(a.count) vs \(b.count)"
                    }
                    let after = points.object.controlCage
                    said += "\(costs.count) frames, each \(String(format: "%.1f", costs.min() ?? 0))–"
                        + "\(String(format: "%.1f", costs.max() ?? 0)) ms (median "
                        + "\(String(format: "%.1f", costs.sorted().dropFirst(costs.count / 2).first ?? 0))); "
                        + "the last frame's points vs the commit's \(gap(previewCage?.positions ?? [], after?.positions ?? [])), "
                        + "its wire vs the commit's \(gap(previewMesh, points.object.mesh.vertices.map(\.position)))"
                    for (name, mesh) in followerMeshes {
                        let now = scene.objects.first { $0.name == name }?.mesh.vertices.map(\.position) ?? []
                        said += "; follower \(name) frame vs commit \(gap(mesh, now))"
                    }
                    for (name, place) in followerPlaces {
                        let now = scene.objects.first { $0.name == name }?.modelMatrix.columns.3 ?? .zero
                        let blender = bridge.capture("print('%.4f %.4f %.4f' % tuple(bpy.data.objects["
                                                     + "\(Bpy.quote(name))].matrix_world.translation))") ?? "?"
                        said += String(format: "; follower %@ drawn on the last frame at (%.4f %.4f %.4f), after the "
                                       + "commit at (%.4f %.4f %.4f), Blender (%@)", name, place.x, place.y, place.z,
                                       now.x, now.y, now.z, blender)
                    }
                case "curve", "lattice":
                    guard parts.count >= 2 else { said = "curve:<row>"; break }
                    let command: PointsBpy.Command?
                    switch parts[1] {
                    case "subdivide": command = PointsBpy.subdivide(cuts: parts.count > 2 ? Int(parts[2]) ?? 1 : 1)
                    case "extrude":   command = PointsBpy.extrude
                    case "delete":    command = PointsBpy.delete(segments: false)
                    case "segments":  command = PointsBpy.delete(segments: true)
                    case "handle":    command = parts.count > 2 ? PointsBpy.handleType(parts[2]) : nil
                    case "cyclic":    command = PointsBpy.toggleCyclic
                    case "switch":    command = PointsBpy.switchDirection
                    case "tilt", "radius":
                        let v = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
                        let outcome = bridge.perform(parts[1] == "tilt" ? .curveTilt(angle: v) : .curveRadius(factor: v))
                        let held = bridge.capture("""
                            _o = bpy.context.view_layer.objects.active
                            _o.update_from_editmode()
                            _p = [p for s in _o.data.splines for p in (s.bezier_points if s.type == 'BEZIER' else s.points)]
                            print(_o.mode, 'tilt', [round(p.tilt, 3) for p in _p], 'radius', [round(p.radius, 3) for p in _p])
                            """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                        said = (outcome.succeeded ? "ok" : (outcome.error ?? "failed")) + "; " + held
                        command = nil
                    case "split":     command = PointsBpy.curveSplit
                    case "separate":  command = PointsBpy.curveSeparate
                    case "dissolve":  command = PointsBpy.curveDissolve
                    case "decimate":  command = PointsBpy.decimate(ratio: parts.count > 2 ? Double(parts[2]) ?? 0.5 : 0.5)
                    case "spline":    command = PointsBpy.splineType(parts.count > 2 ? parts[2] : "POLY", "")
                    case "points":
                        command = PointsBpy.curveControlPointRows.compactMap { $0 }
                            .first { $0.python.contains("curve." + (parts.count > 2 ? parts[2] : "") + "(") }
                    case "select":
                        let all = PointsBpy.curveSelectRows.compactMap { $0 } + PointsBpy.curveSelectSimilar
                            + PointsBpy.curveSelectEnds
                        if let row = all.first(where: { $0.python.contains((parts.count > 2 ? parts[2] : "?") + "(")
                            && (parts.count < 4 || $0.python.contains(parts[3])) }) {
                            let outcome = bridge.run(row.python, undo: row.undo)
                            said = "select \(row.python): \(outcome.succeeded ? "ok" : outcome.error ?? "failed")"
                        } else { said = "no such select row" }
                        command = nil
                    case "regular":   command = PointsBpy.makeRegular
                    case "flip":      command = PointsBpy.flip(parts.count > 2 ? parts[2] : "U")
                    default:          command = nil
                    }
                    guard let command else { if said.isEmpty { said = "no such row" }; break }
                    runPoints(command)
                    said = "sent \(command.python)"
                case "stroke":
                    // A Grease Pencil object's Stroke, Point and Grease Pencil rows.
                    guard parts.count >= 2 else { said = "stroke:<row>"; break }
                    let rows: [String: PointsBpy.Command] = [
                        "subdivide": PointsBpy.strokeSubdivide(cuts: parts.count > 2 ? Int(parts[2]) ?? 1 : 1),
                        "simplify": PointsBpy.strokeSimplify, "smooth": PointsBpy.strokeSmooth,
                        "extrude": PointsBpy.strokeExtrude, "duplicate": PointsBpy.strokeDuplicate,
                        "close": PointsBpy.strokeClose, "cyclic": PointsBpy.strokeToggleCyclic,
                        "switch": PointsBpy.strokeSwitchDirection, "join": PointsBpy.strokeJoin,
                        "delete": PointsBpy.strokeDelete, "dissolve": PointsBpy.strokeDissolve]
                    // `stroke:op:<text>`: the first new menu row whose call holds the text.
                    let extra = parts[1] == "op" && parts.count > 2
                        ? (PointsBpy.pencilMenuRows + PointsBpy.pencilStrokeRows + PointsBpy.pencilPointRows)
                            .flatMap(\.commands).first { $0.python.contains(parts[2...].joined(separator: ":")) }
                        : nil
                    guard let command = extra ?? rows[parts[1]] else { said = "no such row"; break }
                    runPoints(command)
                    let held = bridge.capture("""
                        _d = bpy.context.view_layer.objects.active.data.layers.active.current_frame().drawing
                        _p = [p.position for s in _d.strokes for p in s.points]
                        print(len(_d.strokes), 'strokes', len(_p), 'points, y', round(min(v.y for v in _p), 3), 'to', round(max(v.y for v in _p), 3), 'x', round(min(v.x for v in _p), 3), 'to', round(max(v.x for v in _p), 3), 'r', round(min(v.length for v in _p), 3), 'to', round(max(v.length for v in _p), 3))
                        """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                    said = "sent \(command.python); \(held)"
                case "bone":
                    guard parts.count >= 2 else { said = "bone:<row>"; break }
                    let command: PointsBpy.Command?
                    switch parts[1] {
                    case "extrude":    command = PointsBpy.extrudeBone
                    case "add":        command = PointsBpy.addBone
                    case "duplicate":  command = PointsBpy.duplicateBones
                    case "subdivide":  command = PointsBpy.subdivideBones(cuts: parts.count > 2 ? Int(parts[2]) ?? 1 : 1)
                    case "delete":     command = PointsBpy.deleteBones
                    case "dissolve":   command = PointsBpy.dissolveBones
                    case "switch":     command = PointsBpy.switchBoneDirection
                    case "symmetrize": command = PointsBpy.symmetrizeBones
                    case "parent":     command = PointsBpy.boneParent(connected: parts.count > 2 && parts[2] == "connected")
                    case "clear":      command = PointsBpy.boneParentClear(disconnect: parts.count > 2 && parts[2] == "disconnect")
                    default:           command = nil
                    }
                    guard let command else { said = "no such row"; break }
                    runPoints(command)
                    said = "sent \(command.python)"
                case "pose":
                    guard parts.count >= 2 else { said = "pose:<row>"; break }
                    if parts[1] == "mode" { enterPoseMode() }
                    else if parts[1] == "key", parts.count > 2 {
                        let outcome = bridge.run(PointsBpy.poseInsertKeyframe(parts[2]), undo: "Insert Keyframe")
                        said = outcome.succeeded ? "keyed" : "FAILED \(outcome.error ?? "")"
                    } else if parts[1] == "slide", parts.count > 2, let slide = LastOperator.PoseSlide(rawValue: parts[2]) {
                        let outcome = bridge.perform(.poseSlide(slide))
                        said = outcome.succeeded ? "slid" : "FAILED \(outcome.error ?? "")"
                    } else if parts[1] == "apply" {
                        let outcome = bridge.run(PointsBpy.applyPose, undo: "Apply Pose as Rest Pose")
                        said = outcome.succeeded ? "applied" : "FAILED \(outcome.error ?? "")"
                    } else if let row = PointsBpy.poseClears.first(where: { $0.label.lowercased() == parts[1] }) {
                        let outcome = bridge.run(row.python, undo: row.undo)
                        said = outcome.succeeded ? "cleared" : "FAILED \(outcome.error ?? "")"
                    } else { said = "no such row" }
                case "hide":   showHide(.hideSelected)
                case "reveal": showHide(.reveal)
                case "bonecon":
                    // bonecon:add:TYPE | set:Constraint:prop:literal |
                    // target:Constraint:Object[:prop] | remove:Constraint | show
                    guard let armature = scene.active, let bone = armature.constrainedBone else {
                        said = "no active pose bone"; break
                    }
                    var command: BlenderCommand?
                    if parts.count >= 3, parts[1] == "add" { command = ConstraintsBpy.add(parts[2], to: armature.name) }
                    if parts.count >= 5, parts[1] == "set" {
                        command = ConstraintsBpy.set(parts[3], of: parts[2], on: armature.name, to: parts[4], undo: parts[3])
                    }
                    if parts.count >= 4, parts[1] == "target" {
                        command = ConstraintsBpy.setTarget(parts[3], of: parts[2], on: armature.name,
                                                           property: parts.count > 4 ? parts[4] : "target")
                    }
                    if parts.count >= 3, parts[1] == "remove" { command = ConstraintsBpy.remove(parts[2], of: armature.name) }
                    if let command {
                        let outcome = bridge.run(ConstraintsBpy.onBone(bone, of: armature.name, command))
                        said = outcome.succeeded ? "ok" : "FAILED \(outcome.error ?? "")"
                    } else {
                        said = "\(bone): " + armature.boneConstraints.map {
                            "\($0.name)[\($0.kind) valid \($0.valid) target \($0.target ?? "-") "
                            + $0.fields.filter { !$0.key.hasPrefix("options.") }.sorted { $0.key < $1.key }
                                .map { "\($0.key)=\($0.value)" }.joined(separator: " ") + "]"
                        }.joined(separator: "; ")
                    }
                case "add-armature":
                    bridge.add(.armature, at: scene.cursor, view: camera)
                case "parent-arm":
                    guard parts.count == 2, let type = LastOperator.ArmatureParent(rawValue: parts[1]) else {
                        said = "parent-arm:TYPE"; break
                    }
                    let outcome = bridge.perform(.parentArmature(type))
                    said = outcome.succeeded ? "parented" : "FAILED \(outcome.error ?? "")"
                case "run64", "cap64":
                    guard parts.count == 2, let data = Data(base64Encoded: parts[1]),
                          let python = String(data: data, encoding: .utf8) else { said = "run64:<base64>"; break }
                    if parts[0] == "cap64" {
                        said = bridge.capture(python)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nothing"
                    } else {
                        let outcome = bridge.run(python, undo: "Test")
                        said = outcome.succeeded ? "ran" : "FAILED \(outcome.error ?? "")"
                    }
                case "data":
                    let pair = token.dropFirst("data:".count).split(separator: "=", maxSplits: 1).map(String.init)
                    guard pair.count == 2, let object = scene.active else { said = "data:property=value"; break }
                    let outcome = bridge.run(PointsBpy.set(pair[0], to: pair[1], object: object.name), undo: pair[0])
                    said = (outcome.succeeded ? "" : "FAILED \(outcome.error ?? ""); ")
                        + "settings now \(String(describing: object.dataSettings)); \(BudgetProbe.report(bridge))"
                case "lattice-mod":
                    // The Modifiers panel: Add Modifier ▸ Lattice, then its
                    // Object field, through the same two calls it makes.
                    guard parts.count == 3, let mesh = scene.objects.first(where: { $0.name == parts[1] }) else {
                        said = "lattice-mod:Mesh:Lattice"; break
                    }
                    bridge.select(Bpy.select(mesh.name))
                    bridge.run(Bpy.addModifier(.lattice, on: mesh.mesh), undo: UndoStep.addModifier)
                    guard let modifier = mesh.modifiers.last(where: { $0.kind == .lattice }) else {
                        said = "no Lattice row came back"; break
                    }
                    var changed = modifier
                    changed.targetName = parts[2]
                    bridge.run(Bpy.modifierEdit(from: modifier, to: changed), undo: "Edit Modifier")
                    said = "the row reads object \(mesh.modifiers.last(where: { $0.kind == .lattice })?.targetName ?? "?")"
                case "cube-top":
                    let name = parts.count > 1 ? parts[1] : "Cube"
                    let shown = scene.objects.first { $0.name == name }.map { o in
                        o.mesh.vertices.map { (o.modelMatrix * SIMD4($0.position, 1)).z }.max() ?? .nan
                    } ?? .nan
                    let blender = bridge.capture("""
                        _o = bpy.data.objects[\(Bpy.quote(name))]
                        _dg = bpy.context.evaluated_depsgraph_get()
                        _m = _o.evaluated_get(_dg).to_mesh()
                        print('%.4f' % max((_o.matrix_world @ v.co).z for v in _m.vertices))
                        _o.evaluated_get(_dg).to_mesh_clear()
                        """) ?? "?"
                    said = "\(name)'s top: Blender \(blender), the viewport \(String(format: "%.4f", shown))"
                default:
                    said = "no such token"
                }
                let took = Date().timeIntervalSince(started) * 1000
                let shown = scene.editedPoints.map { "the viewport shows \($0.cage.count) points, selected \($0.cage.selected.sorted())" }
                    ?? "no points on screen"
                print("[bk] points-ops \(token) (\(Int(took)) ms): \(said)")
                if parts[0] == "curve" {
                    // What Blender holds of each spline after the row, and what the banner said.
                    let held = bridge.capture("""
                        _o = bpy.context.view_layer.objects.active
                        _o.update_from_editmode()
                        print(len(bpy.data.objects), ' | '.join('%s n%d sel%s tilt%.2f rad%.2f y%.3f' % (
                            s.type, len(s.bezier_points) or len(s.points),
                            [i for i, p in enumerate(s.bezier_points) if p.select_control_point] if s.type == 'BEZIER'
                            else [i for i, p in enumerate(s.points) if p.select],
                            sum(p.tilt for p in (s.bezier_points if s.type == 'BEZIER' else s.points)),
                            sum(p.radius for p in (s.bezier_points if s.type == 'BEZIER' else s.points)),
                            sum(abs(p.co[1]) for p in (s.bezier_points if s.type == 'BEZIER' else s.points)))
                            for s in _o.data.splines))
                        """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                    print("[bk]   objects \(held); banner \(bridge.report.map { $0.message } ?? "none")")
                }
                print("[bk]   \(scene.mode.bpyMode) mode; Blender: \(blenderPoints()); \(shown); "
                      + "banner: \(bridge.report.map { "\($0.operation): \($0.message)" } ?? "none")")
                fflush(stdout)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            print("[bk] points-ops: done"); fflush(stdout)
        }
        // `-groups-ops a,b,…` drives the Data tab's Vertex Groups and Shape
        // Keys panels and the modifiers' Vertex Group field through the
        // commands their controls send (`GroupsBpy`, `Bpy.modifierEdit`), once
        // a `-eval64` script has finished, and prints after each what Blender
        // holds beside what the panels show. See `runGroupsOps`.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-groups-ops"), i + 1 < args.count, bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            await runGroupsOps(args[i + 1].split(separator: ",").map(String.init))
        }
        #endif
        #if DEBUG
        // `-menu-ops a;b;…` drives Blender's menus and keys as the pointer
        // and the keyboard reach them (ViewportMenus.swift, ViewportKeymap.swift),
        // once the bridge is up and no script is running: `menu:<name>[@x,y]`
        // opens one at a point in the 3D View, `key:<chord>` presses a key as
        // the 3D View's own key command or a menu bar row would, `row:<a>/<b>`
        // runs the open menu's row (through its submenus), `close`, `wait:<s>`,
        // `py:<expression>` prints what Blender holds. Each step prints the
        // menu it left open.
        .task(id: bridge == nil) {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-menu-ops"), i + 1 < args.count, bridge != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            for token in args[i + 1].split(separator: ";").map(String.init) {
                await runMenuOp(token)
            }
            print("[bk] menu-ops: done"); fflush(stdout)
        }
        #endif
        .typeBoundary()
        .overlay {
            if let popupMenu {
                if popupMenu.pie {
                    PieMenuOverlay(model: popupMenu) { self.popupMenu = nil }
                        .id(popupMenu.id)
                } else {
                    PopupMenuOverlay(model: popupMenu) { self.popupMenu = nil }
                }
            }
        }
        .coordinateSpace(name: Self.space)
        .sheet(isPresented: $showOperations) {
            OperatorSearch(catalogue: catalogue, bridge: bridge, isPresented: $showOperations)
        }
        .sheet(isPresented: $showQuickFavorites) {
            QuickFavoritesPanel(commands: favoriteCommands, catalogue: catalogue, bridge: bridge,
                                meaning: { ViewportKey.entry($0, viewportKeys)?.title },
                                run: { runFavorite($0) })
        }
        .sheet(item: $favoriteOperator) { entry in
            BlenderOperatorForm(entry: entry, bridge: bridge)
        }
        // F2, and the context menu's Rename Active Object…: Blender's name
        // panel (TOPBAR_PT_name), one field.
        .alert("Rename Active Object", isPresented: $renaming) {
            TextField("Name", text: $renameText)
                .autocorrectionDisabled()
            Button("Rename") {
                if let name = scene.active?.name, !renameText.isEmpty, renameText != name {
                    bridge?.run(Bpy.rename(name, to: renameText), undo: "Rename")
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        // Select ▸ Select Pattern…: Blender's `*` and `?` wildcards, added to
        // the selection, not case sensitive — its defaults.
        .alert("Select Pattern", isPresented: $askingPattern) {
            TextField("Pattern", text: $pattern)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Select") { select(.pattern(pattern)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Objects whose names match, such as Wheel* or Cube.00?") }
        // Blender's invoke for Move / Link to New Collection: a Name field
        // holding the name Blender would give it, and Create.
        .alert(newCollection?.link == true ? "Link to New Collection" : "Move to New Collection",
               isPresented: Binding(get: { newCollection != nil }, set: { if !$0 { newCollection = nil } })) {
            TextField("Name", text: $newCollectionName)
                .autocorrectionDisabled()
            Button("Create") {
                if let pending = newCollection {
                    bridge?.run(CollectionsBpy.move(to: pending.parent, link: pending.link,
                                                    newCollection: newCollectionName))
                }
                newCollection = nil
            }
            Button("Cancel", role: .cancel) { newCollection = nil }
        }
        .onChange(of: scene.localView) { before, after in localViewChanged(from: before, to: after) }
        .modifier(ReferenceImagePicker(request: $imageRequest) { kind, data, name in
            bridge?.addReferenceImage(kind, data: data, name: name, at: scene.cursor, view: camera)
        } failed: { kind, why in
            bridge?.showReport(kind.undo, why)
        })
        .sheet(item: $bodyTextObject) { text in
            BodyTextSheet(scene: scene, bridge: bridge, object: text) { bodyTextObject = nil }
                .presentationDetents([.medium])
        }
        .focusedSceneValue(\.objectAddActions, keysLive ? ObjectAddActions(add: { addAtCursor($0) },
                                                                          addImage: session.usesRealBlender ? { askImage($0) } : nil,
                                                                          growsHair: objectRelations.canGrowHair) : nil)
        // The keyboard. Withdrawn while a sheet covers the view, while the
        // operator search is open, and while a text field has the keyboard —
        // so a letter typed into the Outliner or the search is a letter.
        .focusedSceneValue(\.viewportKeys, keysLive ? viewportKeys : nil)
        .typeBoundary()
        .background { keyAliases }
        .onChange(of: bridge?.report?.id) { _, _ in showReport() }
        // Blender's mode moved out from under a brush — Tab, Edit Mesh, a
        // script — and a brush in hand would now mean nothing.
        .onChange(of: scene.mode) { was, mode in
            if !mode.isBrushMode, tool.isBrush { tool = .select }
            // Draw Mode's toolbar is Cursor, Draw and Erase: an Undo back
            // into it, or a script's mode_set, lands on Draw.
            if mode == .drawGreasePencil, tool != .cursor, tool.requiredMode != .drawGreasePencil {
                tool = .gpDraw
                scene.greasePencilDraw = bridge?.greasePencilState()
            }
            if mode != .drawGreasePencil, tool.requiredMode == .drawGreasePencil { tool = .select }
            // A Grease Pencil object's Sculpt Mode: Cursor and the Brush.
            if mode == .sculptGreasePencil, tool != .cursor, tool != .gpSculpt {
                tool = .gpSculpt
                scene.greasePencilSculpt = bridge?.greasePencilSculptState()
            }
            if mode != .sculptGreasePencil, tool == .gpSculpt { tool = .select }
            followHairMode(from: was, to: mode)
            leaveHiddenMode()
        }
        // Picking a brush can change Blender's tool: the lit one is Blender's.
        .onChange(of: scene.curvesSculpt?.tool) { _, _ in
            if sculptingHair, tool.curvesTool != nil, let held = scene.curvesSculpt?.activeTool { tool = held }
        }
        // A script that left Blender in a mode the app does not offer, once
        // it has finished.
        .onChange(of: session.isRunning) { _, running in if !running { leaveHiddenMode() } }
        // Loop Cut's ring and the Knife's path belong to the tool, the mode
        // and the object they were made with.
        .onChange(of: tool) { _, next in toolChanged(next) }
        .task(id: measureKey) { await measureChanged() }
        .onChange(of: scene.mode) { _, _ in CutToolActions.keep(for: tool, scene: scene) }
        .onChange(of: scene.activeID) { _, _ in CutToolActions.keep(for: tool, scene: scene) }
        .onChange(of: scene.mode) { _, mode in if mode == .texturePaint, let obj = scene.active { TexturePaintSetup.prepare(obj, scene: scene, bridge: bridge) } }
        // Entered from a script, it waited for the script to end.
        .onChange(of: session.isRunning) { _, running in
            if !running, scene.mode == .texturePaint, let obj = scene.active {
                TexturePaintSetup.prepare(obj, scene: scene, bridge: bridge)
            }
        }
        // Blender's orientation and its matrix, read back whenever what they
        // depend on may have moved: any command or undo (the revision), the
        // object selection a tap changes without one, the mode — and, for
        // Normal in Edit Mode, the viewport's edit selection, which the
        // bridge hands Blender first (`captureWithSelection`).
        // Keyed in a view of its own, so the frame in the key redraws that
        // view and not this screen at every frame of playback (KeyedRefresh).
        .background(KeyedRefresh(key: { orientationKey }, refresh: { refreshOrientation() }))
        // Test All Features' way to this view's own functions (`featureTestDoor`).
        .task(id: bridge == nil) { await FeatureTestDoor.hold(featureTestDoor) }
        #if DEBUG
        .task(id: bridge == nil) { await runTransformOps() }
        .task(id: bridge == nil) { await runRelationsOps() }
        #if DEBUG
        .task(id: bridge == nil) { await runTextImageOps() }
        #endif
        #endif
    }

    /// What Blender's orientation matrix may change with. The frame too: a
    /// frame change is a `capture` (TimelineDriver.setFrame), which moves no
    /// revision, and an animated rotation — the object's or its parent's —
    /// turns Local, Gimbal, Parent and Normal. Without it the gizmo kept the
    /// last frame's axes and committed them as `orient_matrix`, axes Blender
    /// no longer held (round 4's review of group 5).
    private struct OrientationKey: Equatable {
        var revision: Int
        var running: Bool
        var mode: InteractionMode
        var active: UUID?
        var selection: Set<UUID>
        var edit: [Set<Int>]
        var history: [EditElement]
        var activeFace: Int?
        var frame: Int
        var subframe: Float
    }

    private var orientationKey: OrientationKey {
        // Only Normal follows the edit selection; anything else would read
        // Blender again for every tap.
        let followsSelection = scene.orientation.type == .normal && scene.mode == .edit
        let followsFrame = scene.orientation.type?.followsObject ?? true
        let edit = scene.editSelection
        return OrientationKey(revision: session.backendRevision, running: session.isRunning,
                              mode: scene.mode, active: scene.activeID, selection: scene.selection,
                              edit: followsSelection ? [edit.vertices, edit.edges, edit.faces] : [],
                              history: followsSelection ? edit.history : [],
                              activeFace: followsSelection ? edit.activeFace : nil,
                              // Global, View and Cursor are the same at every
                              // frame: playing in them asks Blender nothing.
                              frame: followsFrame ? scene.frameCurrent : 0,
                              subframe: followsFrame ? scene.animation.subframe : 0)
    }

    private func refreshOrientation() {
        guard let bridge, session.usesRealBlender, !session.isRunning,
              let state = bridge.orientationState() else { return }
        if scene.orientation != state { scene.orientation = state }
    }

    /// The header's Orientation menu: Blender's slot, written through the
    /// bridge — a setting, so no undo step, as the pivot's and the snap's —
    /// and shown as Blender then holds it.
    private func setOrientation(_ value: TransformOrientation) {
        guard let bridge else { return }
        bridge.run(OrientationBpy.set(value))
        refreshOrientation()
    }

    // MARK: selecting

    /// A Select menu row: Blender's operator through the bridge, as one undo
    /// step — with its redo panel, for the edit-mode rows Blender gives one.
    /// What is selected afterwards is what the mirror reads back.
    private func select(_ command: SelectMenu.Command) {
        guard let bridge, !session.isRunning else { return }
        // In Local View every row takes only what Local View holds, as
        // Blender's do under its view: the bridge runs them there
        // (`LocalViewBpy.scoped`).
        // Where the 3D View looks, for Side of Active's View axis.
        let view = SelectMenu.ViewDirection(forward: simd_normalize(camera.target - camera.eye), up: camera.trueUp)
        // Blender's select mode, as the mirror read it back: Select Linked ▸
        // Linked (and Ctrl+L) start their Delimit from it, as Blender's do.
        switch command.action(editing: editing, view: view, selectMode: scene.selectMode) {
        case .run(let python, let undo): bridge.run(python, undo: undo)
        case .perform(let op):          bridge.perform(op)
        }
    }

    /// Blender's pick selections for a finger, over the view's top left
    /// while a mesh is being edited with anything but Loop Cut or the Knife:
    /// Select (an ordinary tap), then Loop Select, Edge Ring Select, Pick
    /// Shortest Path and Select Linked, each named as Blender names the
    /// operator, and the toggle for what Shift adds in Blender's keymap —
    /// to an ordinary click its Toggle Selection. The Select menu has the
    /// same rows.
    @ViewBuilder private var pickBar: some View {
        if editing, !editingPoints, tool != .loopCut, tool != .knife {
            HStack(spacing: 2) {
                pickSegment(nil, label: "Select", icon: "cursorarrow.click")
                ForEach(SelectPick.allCases, id: \.self) { item in
                    pickSegment(item, label: item.operatorName, icon: item.icon)
                }
                shiftToggle(pick?.shiftLabel ?? SelectPick.toggleLabel)
            }
            .padding(2)
            .background(BTheme.header.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BTheme.outline, lineWidth: BTheme.Metric.hairline))
            .padding(10)
        }
    }

    /// What Shift adds, for a finger: Blender's name for it.
    private func shiftToggle(_ label: String) -> some View {
        Button { pickShift.toggle() } label: {
            Text(label).font(BTheme.Font.ui(11))
                .foregroundStyle(pickShift ? Color.white : BTheme.text)
                .padding(.horizontal, 8).frame(height: 28)
                .background(pickShift ? BTheme.select : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(pickShift ? "On" : "Off")
    }

    private func pickSegment(_ item: SelectPick?, label: String, icon: String) -> some View {
        Button {
            // What Shift adds differs from pick to pick; a new pick starts
            // without it.
            if pick != item { pickShift = false }
            pick = item
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pick == item ? Color.white : BTheme.text)
                .frame(width: 32, height: 28)
                .background(pick == item ? BTheme.select : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(pick == item ? "On" : "Off")
    }

    #if DEBUG
    /// `-object-ops`: the rows above, run one by one.
    private func runObjectOps() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-object-ops"), i + 1 < args.count, bridge != nil else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        for token in args[i + 1].split(separator: ",").map(String.init) {
            bridge?.dismissReport(bridge?.report?.id ?? -1)
            let started = Date()
            var said = ""
            switch token {
            case _ where token.hasPrefix("select:"):
                let names = token.dropFirst("select:".count).split(separator: "+").map(String.init)
                for (k, name) in names.enumerated() { bridge?.select(Bpy.select(name, only: k == 0)) }
            case "edit":   setEditing(true)
            case "object": setEditing(false)
            case "all":    bridge?.run(Bpy.selectAll(editing: editing), undo: SelectMenu.selectAllUndo)
            case "none":   bridge?.run(Bpy.deselectAll(editing: editing), undo: SelectMenu.selectAllUndo)
            case "dup":           duplicateSelected()
            case "dup-linked":    performObjectRow(.duplicateLinked())
            case "join":          performObjectRow(.join())
            case "parent":        performObjectRow(.parent(keepTransform: false))
            case "parent-keep":   performObjectRow(.parent(keepTransform: true))
            case "clear":         performObjectRow(.clearParent(.clear))
            case "clear-keep":    performObjectRow(.clearParent(.keepTransform))
            case "clear-inverse": performObjectRow(.clearParent(.inverse))
            case "convert-mesh":  performObjectRow(.convert(to: .mesh))
            case "convert-curve": performObjectRow(.convert(to: .curve))
            case "shear":         bridge?.perform(editing ? LastOperator.shear() : LastOperator.shearObjects())
            // `relparent:Camera`, `relparent:` for None: Relations ▸ Parent.
            case _ where token.hasPrefix("relparent:"):
                let parent = String(token.dropFirst(10))
                if let name = scene.active?.name {
                    bridge?.run(Bpy.setParent(name, parent.isEmpty ? nil : parent), undo: "Parent")
                }
            case _ where token.hasPrefix("field:"):
                // `field:<location|rotation|scale>:<axis>=<value>`: one
                // Transform field of the active object, through the type
                // the fields themselves run (`TransformFieldDrag`: its
                // `change`, with Blender's preview of a field a constraint
                // decides, then its `commit`), the preview printed beside
                // where Blender then put the object and its children.
                let spec = token.dropFirst("field:".count).split(separator: "=").map(String.init)
                let path = spec.first?.split(separator: ":").map(String.init) ?? []
                guard spec.count == 2, path.count == 2, let value = Float(spec[1]), let axis = Int(path[1]),
                      let group = TransformChannels.Group.allCases.first(where: { $0.title.lowercased() == path[0] }),
                      let obj = scene.active, let start = obj.shownChannels else {
                    said = "no field edit: no active object, no channels for it, or a malformed token"
                    break
                }
                let shown = start.values(group).map { String(format: "%.4f", $0) }.joined(separator: ", ")
                let drag = TransformFieldDrag()
                drag.change(group, axis: axis, to: value, of: obj, in: scene, bridge: bridge)
                let constrained = drag.constrainedPreview
                let sent = drag.edit?.python
                let moving = [obj] + scene.carried(by: [obj.id]).map(\.object)
                    + scene.objects.filter { !$0.constraints.isEmpty && $0.id != obj.id }
                let previewed = moving.map { ($0, $0.modelMatrix.columns.3) }
                // Mid-edit, as the bar's Undo would be: refused while
                // Blender previews it (BpySession.constrainedDragOpen).
                let hold = session.gestureHold ?? "no hold"
                let outcome = drag.commit(group, bridge: bridge)
                let worst = previewed.map { simd_distance($0.0.modelMatrix.columns.3, $0.1) }.max() ?? 0
                let after = obj.shownChannels?.values(group).map { String(format: "%.4f", $0) }
                    .joined(separator: ", ") ?? "unknown"
                let held = bridge?.capture("""
                    _o = bpy.data.objects[\(Bpy.quote(obj.name))]
                    print(tuple(round(c, 4) for c in _o.location), tuple(round(c, 4) for c in _o.matrix_world.translation))
                    """) ?? "?"
                said = "\(group.title) showed (\(shown)); sent \(sent ?? "nothing"); "
                    + "\(outcome.map { $0.succeeded ? "succeeded" : "FAILED: \($0.error ?? "")" } ?? "not run"); "
                    + "now shows (\(after)); Blender location, world: \(held); "
                    + "preview vs Blender, worst of \(previewed.count) object(s): \(String(format: "%.6f", worst)) m"
                    + (constrained ? " (Blender previewed it: constrained; mid-edit hold: \(hold))" : "")
                    + "; hold after: \(session.gestureHold ?? "none")"
            case "undo":          session.performUndo()
            case "redo":          session.performRedo()
            // What the screen says: every accessibility label in the
            // windows, the bar's, the redo panel's and an open sheet's.
            case "ax":            AccessibilityDump.print("object-ops")
            // Blender's own undo history, by the names it shows.
            case "steps":
                said = "Blender's undo steps: " + (bridge?.capture("""
                    import _blenderkit_undo as _bk_u
                    print([_r[2] + ('*' if _r[3] else '') for _r in (_bk_u.blender_steps() or [])][-14:])
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            // A More-menu sheet, as its row opens it, or none.
            case _ where token.hasPrefix("panel:"):
                panel = String(token.dropFirst("panel:".count))
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            case "close":         panel = nil; showOperations = false; showQuickFavorites = false
            // The Operator Search sheet, as More ▸ Operator Search opens it.
            case "search":        showOperations = true
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            // Blender's Weight Paint or Vertex Paint, as the mode menu's
            // row enters it (`enterPaintMode`).
            case _ where token.hasPrefix("paintmode:"):
                guard let mode = InteractionMode(rawValue: String(token.dropFirst("paintmode:".count))),
                      PaintModeBpy.modes.contains(mode) else { said = "paintmode:weightPaint|vertexPaint"; break }
                enterPaintMode(mode)
                said = "Blender: \(bridge?.paintState().map { "\($0.mode ?? "OBJECT") \($0.brush ?? "no brush") tool \($0.tool ?? "?") size \($0.size ?? -1)" } ?? "?")"
            // Cameras ▸ Align Active Camera to View, as its row runs it,
            // then where the camera ended up in the world beside the view.
            case "aim-camera":
                aimCameraAtView()
                let view = camera.renderCamera
                said = "the view: location \(view.location), rotation \(view.rotation); Blender: " + (bridge?.capture("""
                    _bk_c = bpy.context.scene.camera
                    if _bk_c is None:
                        print('no scene camera')
                    else:
                        bpy.context.view_layer.update()
                        _bk_m = _bk_c.matrix_world
                        print(_bk_c.name, _bk_c.rotation_mode, 'parent', _bk_c.parent.name if _bk_c.parent else '-',
                              'world', tuple(round(v, 4) for v in _bk_m.translation),
                              tuple(round(v, 4) for v in _bk_m.to_euler('XYZ')))
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            // The viewport's own drawing of the scene, offscreen at 400 x
            // 300 (the renderer's culling with each object's winding):
            // how much of the frame the scene covers and how bright, by a
            // 4 x 3 grid of cells, to compare two states by.
            // `view-stats`: the same for the 3D View's own frame (its
            // Solid pass, `captureFrame`), the overlays off so only the
            // surfaces count.
            case "render-stats", "view-stats":
                let w = 400, h = 300
                var frame: [UInt8]?
                if token == "view-stats" {
                    if let device = MTLCreateSystemDefaultDevice(),
                       let renderer = ViewportRenderer(device: device, scene: scene, camera: camera) {
                        renderer.shading = shading
                        renderer.options.showOverlays = false
                        frame = renderer.captureFrame(points: CGSize(width: w, height: h), scale: 1,
                                                      clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1))?.rgba
                    }
                } else {
                    frame = OfflineRenderer.render(scene: scene, camera: camera, width: w, height: h)
                }
                if let bytes = frame {
                    var covered = 0
                    var cells = [Double](repeating: 0, count: 12), counts = [Int](repeating: 0, count: 12)
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = (y * w + x) * 4
                            let lum = (Double(bytes[i]) + Double(bytes[i + 1]) + Double(bytes[i + 2])) / 3
                            guard lum > 20 else { continue }
                            covered += 1
                            let c = (y * 3 / h) * 4 + x * 4 / w
                            cells[c] += lum
                            counts[c] += 1
                        }
                    }
                    said = "covered \(covered) px; mean brightness by cell: " + (0..<12).map {
                        counts[$0] == 0 ? "-" : String(format: "%.1f", cells[$0] / Double(counts[$0]))
                    }.joined(separator: " ")
                    // Pixel by pixel against the last frame of this kind:
                    // a cell's mean hides a flat face drawn smooth.
                    said += Self.statsAgainstLast(String(token), bytes)
                } else {
                    said = "no render"
                }
            // `winding:old` / `winding:blender`: the renderer's front face
            // for a mirrored object as it was (anticlockwise always), or
            // flipped as Blender flips it — the in-app negative control
            // for `render-stats` (`ViewportRenderer.frontFacing`).
            // Read by `BpyBridge.beginConstrainedDrag`: the path the
            // fields and the gizmo run.
            case "constrained-preview:off": BpyBridge.debugSkipConstrainedPreview = true
            case "constrained-preview:on":  BpyBridge.debugSkipConstrainedPreview = false
            case "winding:old":     ViewportRenderer.debugOldWinding = true
            case "winding:blender": ViewportRenderer.debugOldWinding = false
            // `culling:old` / `culling:blender`: the surface passes culling
            // back faces as they did, or drawing both sides as Blender's
            // 3D View does (`ViewportRenderer.surfaceCull`).
            // `shading:old` / `shading:blender`: every surface drawn by
            // its vertex normals, as before, or by Blender's face and
            // corner normals (`ViewportRenderer.drawSurface`).
            case "shading:old":     ViewportRenderer.debugVertexNormalsOnly = true
            case "shading:blender": ViewportRenderer.debugVertexNormalsOnly = false
            case "culling:old":     ViewportRenderer.debugCullBackFaces = true
            case "culling:blender": ViewportRenderer.debugCullBackFaces = false
            // A tool, as its button or menu row picks it (`choose`).
            case _ where token.hasPrefix("tool:"):
                guard let t = ActiveTool(rawValue: String(token.dropFirst("tool:".count))) else {
                    said = "no such tool"; break
                }
                choose(t)
            case _ where token.hasPrefix("mesh:"):
                guard let op = LastOperator.Mesh(rawValue: String(token.dropFirst("mesh:".count))) else {
                    print("[bk] object-ops \(token): no such Mesh row"); continue
                }
                bridge?.perform(LastOperator.mesh(op, spinningAround: scene.active?.location,
                                                  symmetry: scene.active?.symmetry, pointer: meshPointer))
            // Mesh ▸ Vertex ▸ Extrude to Cursor or Add, as its row runs it.
            case "extrude-cursor": extrudeToCursor()
            // E, Extrude Edges, Extrude Vertices: `extrude-move:context|edges|vertices`.
            case _ where token.hasPrefix("extrude-move:"):
                guard let kind = MeshMenuTools.ExtrudeMove(rawValue: String(token.dropFirst("extrude-move:".count))) else {
                    said = "extrude-move:context|edges|vertices"; break
                }
                extrudeMove(kind)
            // Mesh ▸ Separate ▸ <SELECTED|MATERIAL|LOOSE>, as its row runs it.
            case _ where token.hasPrefix("separate:"):
                guard let type = Bpy.SeparateType(rawValue: String(token.dropFirst("separate:".count))) else {
                    said = "separate:SELECTED|MATERIAL|LOOSE"; break
                }
                separate(type)
            // `py:<base64>`: a script line between rows (a selection to
            // set up, a file to save), as the console runs one, with an
            // undo step of its own so an Undo after the next row stops
            // there.
            case _ where token.hasPrefix("py:"):
                guard let data = Data(base64Encoded: String(token.dropFirst("py:".count))),
                      let script = String(data: data, encoding: .utf8) else { said = "py:<base64>"; break }
                let outcome = bridge?.run(script, undo: "Run Script")
                said = outcome.map { $0.succeeded ? "ran" : "FAILED: \($0.error ?? "")" } ?? "no bridge"
            // `cap:<base64>`: what a script prints, read without a step —
            // Blender's own numbers to hold the app's against.
            case _ where token.hasPrefix("cap:"):
                guard let data = Data(base64Encoded: String(token.dropFirst("cap:".count))),
                      let script = String(data: data, encoding: .utf8) else { said = "cap:<base64>"; break }
                said = bridge?.capture(script)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
            // `normals`: the normals the 3D View shades the active mesh
            // with (`MeshData.shadingNormal`), corner by corner, against
            // the corner normals Blender's Solid view draws, read from
            // Blender's evaluated mesh; and, as the control, the vertex
            // normals the 3D View drew before against the same.
            case "normals":
                guard let obj = scene.active, let bridge else { said = "no active object"; break }
                said = obj.shadingReport(bridge)
            // The 3D cursor, as the Sidebar's View tab writes it.
            case _ where token.hasPrefix("cursor:"):
                let c = token.dropFirst("cursor:".count).split(separator: ";").compactMap { Float($0) }
                guard c.count == 3 else { said = "cursor:x;y;z"; break }
                bridge?.run(ToolsBpy.setCursor(SIMD3(c[0], c[1], c[2])))
                said = "the cursor shows \(scene.cursor); the pointer: \(meshPointer.pythonArguments())"
            case _ where token.hasPrefix("adjust:"):
                let pair = token.dropFirst("adjust:".count).split(separator: "=").map(String.init)
                said = "no adjustable operator"
                if pair.count == 2, let v = Double(pair[1]), var op = bridge?.adjustable {
                    op[pair[0]] = v
                    said = bridge?.readjust(op).map { "re-ran \($0.python)" } ?? "REFUSED"
                }
            default:
                print("[bk] object-ops \(token): no such row"); continue
            }
            let took = Date().timeIntervalSince(started) * 1000
            let blender = bridge?.capture("""
                import bmesh
                _dg = bpy.context.evaluated_depsgraph_get()
                def _bk_count(o):
                    if o.type != 'MESH':
                        return '-'
                    if o.mode == 'EDIT':
                        _bm = bmesh.from_edit_mesh(o.data)
                        return f"{len(_bm.verts)}v/{len(_bm.faces)}f sel {sum(v.select for v in _bm.verts)}"
                    _m = o.evaluated_get(_dg).data
                    return f"{len(_m.vertices)}v/{len(_m.polygons)}f"
                print(' '.join(f"{o.name}:{o.type}:{o.parent.name if o.parent else '-'}:{_bk_count(o)}"
                               + ('*' if o.select_get() else '')
                               for o in bpy.context.view_layer.objects))
                """) ?? "?"
            let shown = scene.objects.map {
                "\($0.name):\($0.blenderType):\($0.parentName ?? "-"):\($0.mesh.vertices.count)v"
                    + (scene.selection.contains($0.id) ? "*" : "")
            }.joined(separator: " ")
            let tree = scene.outlinerRows().map { String(repeating: ">", count: $0.depth) + $0.object.name }
                .joined(separator: " ")
            print("[bk] object-ops \(token) (\(Int(took)) ms)\(said.isEmpty ? "" : ": " + said); "
                  + "\(scene.mode.bpyMode) mode; active \(scene.active?.name ?? "none")")
            print("[bk]   Blender: \(blender)")
            print("[bk]   app:     \(shown)")
            print("[bk]   outliner: \(tree)")
            print("[bk]   redo panel: \(bridge?.adjustable.map { $0.name + " — " + $0.python.replacingOccurrences(of: "\n", with: " ⏎ ") } ?? "none"); "
                  + "banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")")
            fflush(stdout)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        print("[bk] object-ops: done"); fflush(stdout)
    }

    /// The `-groups-ops` hook. Tokens: `select:Name` (the Outliner's tap),
    /// `edit` and `object` (Edit Mesh and Done); `pick:x<0` (the vertices with
    /// x below 0 selected in Blender, everything else deselected first, as
    /// `Bpy.pushEditSelection` does for a tap); `group:add`,
    /// `group:remove`, `group:remove-all`, `group:rename:New`,
    /// `group:active:Name`, `group:lock:Name`, `group:assign`,
    /// `group:remove-from`, `group:select`, `group:deselect` (each on the
    /// active group, as the panel's buttons are), `weight:<w>` (the Weight
    /// field); `key:add`, `key:mix`, `key:remove`, `key:delete-all`,
    /// `key:apply-all`, `key:active:Name`, `key:value:Name:<v>` (the row's
    /// field, clamped as it clamps), `key:set:Name:<setting>:<python>`,
    /// `switch:relative|showonly|editmode:on|off`; `+kind` (Add Modifier),
    /// `mod:Name:group:Group` and `mod:Name:invert` (the row's Vertex Group
    /// field and its Invert); `drag:z:<handle lengths>` (a gizmo Move along Z
    /// through make, beginSession, resolve, apply, roll-back and `bridge.run`,
    /// as `endGizmo` does); `undo`, `redo`. Each sends exactly what the
    /// control sends; nothing here builds Python of its own but `pick`.
    private func runGroupsOps(_ tokens: [String]) async {
        guard let bridge else { return }
        func send(_ command: GroupsBpy.Command) {
            bridge.run(command.call, undo: command.undo, executing: command.executed)
        }
        func blenderSide() -> String {
            bridge.capture("""
                _o = bpy.context.view_layer.objects.active
                if _o is None or _o.type != 'MESH':
                    print('no active mesh')
                else:
                    if _o.mode == 'EDIT':
                        _o.update_from_editmode()
                    _n = [sum(1 for v in _o.data.vertices for g in v.groups if g.group == vg.index) for vg in _o.vertex_groups]
                    _sk = _o.data.shape_keys
                    _keys = [] if _sk is None else [f"{k.name}={k.value:.3f}" + ('/m' if k.mute else '') + (f"/rel:{k.relative_key.name}" if k.relative_key != _sk.reference_key else '') + (f"/vg:{k.vertex_group}" if k.vertex_group else '') for k in _sk.key_blocks]
                    _eval = _o.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh()
                    _top = max(v.co.z for v in _eval.vertices)
                    _o.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh_clear()
                    print(f"{_o.name} {_o.mode} groups {[g.name + ('*' if g.lock_weight else '') for g in _o.vertex_groups]} counts {_n} "
                          f"active {_o.vertex_groups.active_index} weight {bpy.context.scene.tool_settings.vertex_group_weight:.3f} "
                          f"keys {_keys} active key {_o.active_shape_key_index} sel {_o.data.total_vert_sel} "
                          f"top {_top:.3f} mods {[(m.name, m.vertex_group, m.invert_vertex_group) for m in _o.modifiers if hasattr(m, 'vertex_group')]}")
                """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        }
        func shown() -> String {
            guard let obj = scene.active else { return "no active object" }
            guard let g = obj.meshGroups else { return "\(obj.name): no groups record" }
            let groups = g.groups.map { $0.name + ($0.locked ? "*" : "") + ($0.count.map { ":\($0)" } ?? "") }
            let keys = g.keys.map { String(format: "%@=%.3f", $0.name, $0.value) + ($0.mute ? "/m" : "") }
            let mods = obj.modifiers.filter(\.kind.takesVertexGroup).map { "\($0.name):\($0.vertexGroup)\($0.invertVertexGroup ? "/inv" : "")" }
            return "groups \(groups) active \(g.activeGroupName ?? "-") weight \(String(format: "%.3f", g.weight)) "
                + "keys \(keys) active key \(g.activeKeyBlock?.name ?? "-") relative \(g.useRelative) "
                + "lock \(g.showOnlyShapeKey) editmode \(g.shapeKeyEditMode) mods \(mods) "
                + "top \(String(format: "%.3f", obj.mesh.vertices.map(\.position.z).max() ?? 0)) verts \(obj.mesh.vertices.count)"
        }
        for token in tokens {
            bridge.dismissReport(bridge.report?.id ?? -1)
            let parts = token.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let obj = scene.active
            let name = obj?.name ?? ""
            let groups = obj?.meshGroups
            let active = groups?.activeGroupName ?? ""
            var said = ""
            switch parts[0] {
            case "select" where parts.count == 2: bridge.select(Bpy.select(parts[1], only: true))
            case "edit":   setEditing(true)
            case "object": setEditing(false)
            case "undo":   session.performUndo()
            case "redo":   session.performRedo()
            case "pick":
                bridge.run("""
                    import bmesh
                    _bm = bmesh.from_edit_mesh(bpy.context.object.data)
                    for _seq in (_bm.faces, _bm.edges, _bm.verts):
                        for _e in _seq:
                            _e.select = False
                    for _v in _bm.verts:
                        _v.select = _v.co.x < -1e-4
                    _bm.select_flush_mode()
                    bmesh.update_edit_mesh(bpy.context.object.data)
                    """, undo: "Select")
            case "weight" where parts.count == 2:
                bridge.run(GroupsBpy.setWeight(Float(parts[1]) ?? 1))
            case "group" where parts.count >= 2:
                switch parts[1] {
                case "add":         send(GroupsBpy.addGroup(object: name))
                case "remove":      send(GroupsBpy.removeGroup(active, object: name))
                case "remove-all":  send(GroupsBpy.removeAllGroups(object: name))
                case "rename" where parts.count == 3: send(GroupsBpy.renameGroup(active, to: parts[2], object: name))
                case "active" where parts.count == 3: send(GroupsBpy.setActiveGroup(parts[2], object: name))
                case "lock" where parts.count == 3:
                    let locked = groups?.groups.first { $0.name == parts[2] }?.locked ?? false
                    send(GroupsBpy.lockGroup(parts[2], !locked, object: name))
                case "assign":      send(GroupsBpy.assign(active, weight: groups?.weight ?? 1, object: name))
                case "remove-from": send(GroupsBpy.removeFromGroup(active, object: name))
                case "select":      send(GroupsBpy.selectGroup(active, select: true, object: name))
                case "deselect":    send(GroupsBpy.selectGroup(active, select: false, object: name))
                default:            said = "no such group token"
                }
            case "key" where parts.count >= 2:
                let editingHere = editing
                switch parts[1] {
                case "add":        send(GroupsBpy.addKey(fromMix: false, object: name))
                case "mix":        send(GroupsBpy.addKey(fromMix: true, object: name))
                case "remove":     send(GroupsBpy.removeKey(groups?.activeKeyBlock?.name ?? "", object: name))
                case "delete-all": send(GroupsBpy.removeAllKeys(apply: false, object: name))
                case "apply-all":  send(GroupsBpy.removeAllKeys(apply: true, object: name))
                case "active" where parts.count == 3: send(GroupsBpy.setActiveKey(parts[2], object: name))
                case "value" where parts.count == 4:
                    guard let key = groups?.keys.first(where: { $0.name == parts[2] }), let v = Float(parts[3]) else {
                        said = "no such key"; break
                    }
                    let sent = key.clamped(v)
                    said = "the field sends \(sent)"
                    send(GroupsBpy.setKeyValue(key.name, sent, editing: editingHere, object: name))
                case "set" where parts.count == 5:
                    guard let setting = GroupsBpy.KeySetting(rawValue: parts[3]) else { said = "no such setting"; break }
                    send(GroupsBpy.setKey(parts[2], setting, parts[4], editing: editingHere, object: name))
                default: said = "no such key token"
                }
            case "switch" where parts.count == 3:
                let toggle: GroupsBpy.Switch? = ["relative": .useRelative, "showonly": .showOnly,
                                                 "editmode": .editMode][parts[1]]
                if let toggle { send(GroupsBpy.set(toggle, parts[2] == "on", editing: editing, object: name)) }
                else { said = "no such switch" }
            case _ where token.hasPrefix("+"):
                guard let obj, let kind = ModifierKind(rawValue: String(token.dropFirst())) else { said = "no such kind"; break }
                bridge.run(Bpy.addModifier(kind, on: obj.mesh), undo: UndoStep.addModifier)
            case "mod" where parts.count >= 3:
                guard let modifier = obj?.modifiers.first(where: { $0.name == parts[1] }), let obj else {
                    said = "no such modifier"; break
                }
                var changed = modifier
                if parts[2] == "group", parts.count == 4 { changed.vertexGroup = parts[3] }
                else if parts[2] == "invert" { changed.invertVertexGroup.toggle() }
                let lines = Bpy.modifierEdit(from: modifier, to: changed)
                said = "sent " + lines.joined(separator: " / ")
                if !lines.isEmpty { bridge.run(lines, undo: "Edit Modifier") }
                _ = obj
            case "drag" where parts.count == 3:
                let size = CGSize(width: 1000, height: 800)
                guard let amount = Double(parts[2]),
                      let g = TransformGizmo.make(mode: .translate, scene: scene, options: options,
                                                  camera: camera, size: size) else { said = "no gizmo"; break }
                let p = TransformGizmo.Projection(camera: camera, size: size)
                guard let c = p.project(g.origin), let tip = p.project(g.origin + g.axes[2] * g.radius) else {
                    said = "gizmo off screen"; break
                }
                let b = CGPoint(x: tip.x + (tip.x - c.x) * CGFloat(amount), y: tip.y + (tip.y - c.y) * CGFloat(amount))
                let drag = TransformGizmo.beginSession(handle: .axis(2), at: tip, gizmo: g, scene: scene,
                                                       camera: camera, size: size, options: options)
                guard let raw = TransformGizmo.resolve(drag, at: b) else { said = "no result"; break }
                let result = TransformGizmo.snapping(raw, session: drag, at: b).result
                TransformGizmo.apply(result, session: drag)
                let preview = scene.active?.mesh.vertices.map(\.position) ?? []
                let python = TransformGizmo.python(result, session: drag)
                TransformGizmo.rollBack(drag)
                bridge.run(python, undo: drag.gizmo.mode.undoName)
                let after = scene.active?.mesh.vertices.map(\.position) ?? []
                let gap = preview.count == after.count
                    ? zip(preview, after).map { simd_distance($0, $1) }.max() ?? 0 : -1
                said = "sent \(python); preview vs the mirror after: \(String(format: "%.1e", gap))"
            default:
                said = "no such token"
            }
            print("[bk] groups-ops \(token): \(said)")
            print("[bk]   \(scene.mode.bpyMode) mode; Blender: \(blenderSide())")
            print("[bk]   panels: \(shown()); banner: \(bridge.report.map { "\($0.operation): \($0.message)" } ?? "none")")
            fflush(stdout)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        print("[bk] groups-ops: done"); fflush(stdout)
    }

    /// What Blender holds selected and what the viewport shows, for the
    /// `-select-menu` hook's print.
    private func selectionSummary() -> (blender: String, shown: String) {
        if editing {
            let blender = bridge?.capture("""
                import bmesh
                _bm = bmesh.from_edit_mesh(bpy.context.object.data)
                print(f"{sum(v.select for v in _bm.verts)}v/{sum(e.select for e in _bm.edges)}e/{sum(f.select for f in _bm.faces)}f")
                """) ?? "?"
            let s = scene.editSelection
            let faces = Set(s.faces.map { scene.active?.editTopology?.trianglePolygons.indices.contains($0) == true
                ? Int(scene.active!.editTopology!.trianglePolygons[$0]) : $0 }).count
            return (blender, "\(s.vertices.count)v/\(s.edges.count)e/\(faces)f")
        }
        let blender = bridge?.capture(
            "print(','.join(sorted(o.name for o in bpy.context.view_layer.objects if o.select_get())))") ?? "?"
        return ("[\(blender)]", "[" + scene.objects.filter { scene.selection.contains($0.id) }
            .map(\.name).sorted().joined(separator: ",") + "]")
    }
    #endif

    /// Blender's Select menu, in the header where Blender has it: after the
    /// tool buttons, before Add and Object — or Mesh, while editing.
    private var selectMenu: some View {
        Menu {
            SelectMenuItems(editing: editing, selectMode: scene.selectMode, tool: tool,
                            hasActive: scene.active != nil,
                            vertexGroups: scene.active?.meshGroups?.groups.count,
                            choose: { choose($0) }, send: select,
                            askPattern: { askingPattern = true },
                            pick: pick, pickShift: pickShift,
                            setPick: { if pick != $0 { pickShift = false }; pick = $0 },
                            setPickShift: { pickShift = $0 },
                            // As the 3D View is handed `pick` (`body`).
                            picks: editing && !editingPoints)
        } label: { menuLabel("Select", icon: "selection.pin.in.out") }
        .disabled(scene.objects.isEmpty)
    }

    // MARK: failures

    /// A failure, shown where the reader is looking — Blender's status-bar
    /// report. The traceback is still in the console; this is the one line
    /// that says what happened. It goes by itself after a few seconds.
    private func reportBanner(_ report: BpyBridge.Report) -> some View {
        Button {
            withAnimation(.easeIn(duration: 0.15)) { shownReport = nil }
            bridge?.dismissReport(report.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(BTheme.error)
                Text(report.operation)
                    .fontWeight(.semibold)
                Text(report.message)
                    .foregroundStyle(BTheme.text.opacity(0.85))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: 560, alignment: .leading)
            .background(BTheme.menuBack.opacity(0.95))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(BTheme.error.opacity(0.6), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(report.operation) failed: \(report.message)")
        .padding(.top, 14)
        // Clear of the Frame All button in the corner.
        .padding(.horizontal, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(.opacity)
    }

    private func showReport() {
        guard let report = bridge?.report else { return }
        withAnimation(.easeOut(duration: 0.15)) { shownReport = report }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard shownReport?.id == report.id else { return }
            withAnimation(.easeIn(duration: 0.25)) { shownReport = nil }
        }
    }

    // MARK: sculpting

    /// A finished sculpt stroke goes into Blender's mesh, as one undo step.
    ///
    /// The brush paints the display cache, and the next mirroring pass puts
    /// Blender's mesh back over it — so until this, every stroke vanished at
    /// the next tap. On the simulator's shim the display cache *is* the scene,
    /// and only the undo step is needed.
    ///
    /// With the real Blender the stroke is Blender's own and is recorded by
    /// `BpyBridge.sculptEnd` as it ends, so this is the simulator's alone.
    private func keepStroke(_ object: BKObject) {
        guard !session.usesRealBlender else { return }
        undo.push(scene.sculpt.brush.label + " Brush", scene)
        session.autosave?.schedule(scene)
    }

    /// Blender is in its own Sculpt Mode, with its brushes on the mesh.
    private func toolChanged(_ next: ActiveTool) {
        CutToolActions.keep(for: next, scene: scene)
        if let group = ActiveTool.sculptGestureGroups.first(where: { $0.contains(next) }) {
            sculptGroupPick[group[0]] = next
        }
        if next.annotateMode != nil { sculptGroupPick[.annotate] = next }
    }

    /// Blender's mode as hair's Sculpt Mode needs it. An Undo back into it, a
    /// script's `mode_set` or a file saved in it lands on the tool Blender has
    /// in hand; left in whatever way — its object deleted, another made active
    /// — its tools are put away.
    private func followHairMode(from was: InteractionMode, to mode: InteractionMode) {
        if mode == .sculptCurves {
            if tool.curvesTool == nil { readCurvesSculpt() }
        } else if was == .sculptCurves {
            scene.curvesSculpt = nil
            if tool.curvesTool != nil || tool.annotateMode != nil { tool = .select }
        }
    }

    /// Blender's settings for sculpting hair, and the tool it has in hand.
    /// What is shown stays while Blender is busy.
    private func readCurvesSculpt() {
        if let state = bridge?.curvesSculptState() { scene.curvesSculpt = state }
        tool = scene.curvesSculpt?.activeTool ?? .curvesBrush
    }

    /// Blender's Sculpt Curves keymap, while hair is in its Sculpt Mode.
    private var hairKeys: HairSculptKeys? {
        guard sculptingHair else { return nil }
        return HairSculptKeys(
            row: { CurvesSculptMenus.run($0, scene: scene, session: session, bridge: bridge) },
            setDomain: { CurvesSculptMenus.setDomain($0, scene: scene, session: session, bridge: bridge) },
            scaleBrush: { up in
                guard let bridge, !session.isRunning, session.gestureHold == nil else { return }
                bridge.run(CurvesSculptBpy.scaleSize(up: up))
                if let state = bridge.curvesSculptState() { scene.curvesSculpt = state }
            })
    }

    /// Over the 3D View in hair's Sculpt Mode: what the brush in hand is
    /// missing, and Blender's asset shelf along the bottom.
    private var curvesSculptOverlay: some View {
        VStack(spacing: 0) {
            if let notice = curvesNotice, notice != curvesNoticeClosed {
                CurvesSculptNotice(text: notice) { curvesNoticeClosed = notice }
                    .padding(.top, 56).padding(.leading, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            CurvesSculptBrushShelf(scene: scene, session: session, bridge: bridge, picked: { tool = $0 })
                .padding(.bottom, 50)
        }
    }

    private var curvesNotice: String? {
        guard tool.curvesTool != nil, let hair = scene.active, let state = scene.curvesSculpt else { return nil }
        return CurvesSculptTools.missing(state, on: hair.name, strands: hair.hairInfo?.strands)
    }

    private var sculptingInBlender: Bool { scene.mode == .sculpt && session.usesRealBlender }

    /// Draw Mode and Grease Pencil Sculpt Mode work on strokes: Delete and
    /// Duplicate would take the object, which Blender's keys there never do.
    private func refusedWhileDrawing(_ what: String) -> Bool {
        guard scene.mode == .drawGreasePencil || scene.mode == .sculptGreasePencil else { return false }
        bridge?.showReport(what, "Blender's \(scene.mode.label) has no \(what). Switch to Object Mode first.")
        return true
    }

    /// The object and mesh operations, refused in Blender's Sculpt Mode with
    /// a sentence on the banner: Blender offers none of them there (its sculpt
    /// header has Sculpt, Mask and Face Sets menus, no Object or Add menu),
    /// and some that the app sends would run in Sculpt Mode rather than in the
    /// mode they need — `primitive_cube_add` there crashes Blender (measured in
    /// 5.2.1). Returns whether it refused.
    private func refusedInSculptMode(_ what: String) -> Bool {
        if scene.mode.isSculptMode, session.usesRealBlender {
            bridge?.showReport(what, "Blender's Sculpt Mode has no \(what). Switch to Object Mode first.")
            return true
        }
        // Blender's Weight Paint and Vertex Paint headers have View and
        // Weights / Paint menus, and none of the object and mesh operations.
        if paintingInBlender {
            bridge?.showReport(what, "Blender's \(scene.mode.label) has no \(what). Switch to Object Mode first.")
            return true
        }
        return false
    }

    /// A row of the Add menu, at the 3D cursor.
    private func addAtCursor(_ addition: ObjectAddition) {
        guard !refusedInSculptMode("Add") else { return }
        bridge?.add(addition, at: scene.cursor, view: camera)
    }

    /// Add ▸ Image: the picture is asked for first.
    private func askImage(_ kind: ReferenceImages.Kind) {
        guard !refusedInSculptMode("Add") else { return }
        imageRequest = kind
    }

    /// Shift+Numpad 1, 3 and 7: Align View to Active. Blender's matrix where
    /// it runs (`_blenderkit_orient.active_axes`: the active element's normal
    /// in Edit Mode, after the taps since are handed over), the active
    /// object's axes on the simulator's stand-in.
    private func alignView(_ viewpoint: ViewportCamera.Viewpoint) {
        var axes: simd_float3x3?
        if session.usesRealBlender {
            axes = bridge?.captureWithSelection(OrientationBpy.activeAxes).flatMap(OrientationBpy.parseAxes)
        } else if let obj = scene.active {
            axes = OrientationBpy.localAxes(obj.modelMatrix)
        }
        guard let axes else { return }
        camera.align(viewpoint, to: axes)
    }

    /// A mesh operator from a key or a menu row, with `settings` (a
    /// parameter's key to its value) where the key starts it elsewhere than
    /// the row does: Shift+Ctrl+T's Triangulate Faces at Fixed and Clip.
    private func runMesh(_ op: LastOperator.Mesh, _ settings: [String: Double]) {
        if editingPoints {
            // Bevel, Inset and the rest are the mesh's; the Curve or
            // Lattice menu has what a curve or a lattice has.
            bridge?.showReport(op.displayName, "\(op.displayName) works on meshes. The "
                               + (activeIsArmature ? (posing ? "Pose" : "Armature") : activeIsLattice ? "Lattice"
                                  : activeIsGreasePencil ? "Stroke" : "Curve")
                               + " menu has the "
                               + (activeIsArmature ? "armature's" : activeIsLattice ? "lattice's"
                                  : activeIsGreasePencil ? "Grease Pencil object's" : "curve's") + " tools.")
            return
        }
        guard !refusedInSculptMode(op.displayName) else { return }
        var made = LastOperator.mesh(op, spinningAround: scene.active?.location,
                                     symmetry: scene.active?.symmetry, pointer: meshPointer)
        for (key, value) in settings { made[key] = value }
        bridge?.perform(made)
    }

    // MARK: keyboard

    /// Everything the 3D View's keys can do, published while it is on screen.
    /// The keys themselves are in KeyboardCommands.swift.
    private var viewportKeys: ViewportKeyActions {
        ViewportKeyActions(
            isRunning: session.isRunning,
            hasActiveObject: scene.active != nil,
            hasSelectedObjects: !scene.selection.isEmpty,
            editing: editing,
            editingMesh: editing && !editingPoints,
            selectMode: scene.selectMode,
            // Held while a sculpt stroke is down, or points are being
            // dragged (BpySession.gestureHold).
            canUndo: session.gestureHold == nil
                && (session.usesRealBlender ? session.backendCanUndo : undo.canUndo),
            canRedo: session.gestureHold == nil
                && (session.usesRealBlender ? session.backendCanRedo : undo.canRedo),
            setTool: { choose($0) },
            knifeConfirm: tool == .knife && editing && scene.knifePath != nil
                ? { CutToolActions.knifeDone(scene: scene, camera: camera, bridge: bridge) } : nil,
            knifeCancel: tool == .knife && editing && scene.knifePath != nil
                ? { CutToolActions.knifeCancel(scene) } : nil,
            rulerRemove: tool == .measure && scene.activeRuler != nil ? { MeasureActions.remove(scene) } : nil,
            deleteSelected: deleteSelected,
            duplicate: { duplicateSelected() },
            selectAll: {
                bridge?.run(selectAllCommand("SELECT"), undo: SelectMenu.selectAllUndo)
            },
            deselectAll: {
                bridge?.run(selectAllCommand("DESELECT"), undo: SelectMenu.selectAllUndo)
            },
            invertSelection: {
                bridge?.run(selectAllCommand("INVERT"), undo: SelectMenu.selectAllUndo)
            },
            // Blender's L and Shift+L, under the pointer: the 3D View that
            // has the pointer answers (SelectPickInput.swift).
            selectLinkedPick: editing && !editingPoints ? { deselect in
                NotificationCenter.default.post(name: SelectPickKeys.linked, object: nil,
                                                userInfo: ["deselect": deselect])
            } : nil,
            selectRow: { select($0) },
            toggleEditing: toggleEditing,
            setSelectMode: setSelectMode,
            mesh: { runMesh($0, [:]) },
            meshWith: { runMesh($0, $1) },
            // Blender adds at the 3D cursor and leaves the view where it is.
            // This used to re-frame the whole scene after every add.
            // While a mesh is edited (Shift+A there), into the mesh.
            add: { kind in
                if !refusedInSculptMode("Add") {
                    bridge?.perform(LastOperator.add(kind, at: scene.cursor, editing: editing && !editingPoints))
                }
            },
            objectTransform: objectTransform,
            setOrigin: setOrigin,
            applyTransform: applyTransform,
            objectRelations: objectRelations,
            showHide: showHide,
            separate: separate,
            shade: { setShading(smooth: $0) },
            perform: { op in if !refusedInSculptMode(op.name) { bridge?.perform(op) } },
            activeIsMesh: canEdit,
            essentialsLibrary: session.essentialsLibrary,
            frameAll: { camera.frameAll(scene.objects) },
            frameSelected: { camera.frameSelected(in: scene) },
            centerViewToCursor: { camera.target = scene.cursor },
            view: { camera.snap(to: $0) },
            lookThroughCamera: cameraToLookThrough == nil ? nil : { lookThroughCamera() },
            aimCameraAtView: cameraToAlign == nil ? nil : { aimCameraAtView() },
            togglePerspective: { camera.isOrthographic.toggle() },
            toggleWireframe: { shading = shading == .wireframe ? .solid : .wireframe },
            toggleXRay: { options.xray.toggle() },
            zoom: { camera.dolly(factor: $0) },
            undo: { session.performUndo() },
            redo: { session.performRedo() },
            showOutliner: { show("Outliner") },
            showProperties: { show("Properties") },
            sidebarShown: showsSidebar,
            toggleSidebar: { showsSidebar.toggle() },
            collections: scene.collections,
            run: { bridge?.run($0) },
            askNewCollection: askNewCollection,
            inLocalView: scene.localView != nil,
            canToggleLocalView: session.usesRealBlender && !session.isRunning
                && (scene.localView != nil || !scene.selection.isEmpty || editing),
            openMenu: { openMenu($0) },
            addObject: { addAtCursor($0) },
            addImage: session.usesRealBlender ? { askImage($0) } : nil,
            mode: scene.mode,
            editingCurve: editingPoints && !activeIsLattice && !activeIsArmature && !activeIsGreasePencil,
            editingLattice: editingPoints && activeIsLattice,
            selectedCount: scene.selection.count,
            activeType: scene.active?.blenderType,
            activeName: scene.active?.name,
            selectedElements: {
                guard let stats = scene.editMeasurements?.statistics else { return nil }
                return (vertices: stats.verticesSelected, edges: stats.edgesSelected, faces: stats.facesSelected)
            },
            shading: shading,
            setShading: { shading = $0 },
            orientation: { scene.orientation.type },
            setOrientation: { setOrientation($0) },
            modes: availableModes,
            enterMode: { enterMode($0) },
            extrudeToCursor: extrudeToCursor,
            extrudeMove: { extrudeMove($0) },
            shear: {
                guard session.usesRealBlender else { return }
                bridge?.perform(editing ? LastOperator.shear() : LastOperator.shearObjects())
            },
            snap: { bridge?.run($0.command) },
            setActiveCamera: scene.active?.blenderType == "CAMERA" && session.usesRealBlender
                ? { bridge?.run(ActiveCameraBpy.set) } : nil,
            copyObjects: { bridge?.run(ObjectBufferBpy.copy) },
            pasteObjects: { bridge?.run(ObjectBufferBpy.paste) },
            rename: scene.active == nil ? nil : {
                renameText = scene.active?.name ?? ""
                renaming = true
            },
            insertKeyframe: { keyframe(insert: true) },
            deleteKeyframes: { keyframe(insert: false) },
            drawing: drawing,
            drawingRow: { runPoints($0) },
            orbit: { azimuth, elevation in camera.orbit(dx: azimuth, dy: elevation) },
            pan: { dx, dy in camera.pan(dx: dx, dy: dy) },
            toggleSnap: { bridge?.run(ToolsBpy.useSnap(!scene.tools.useSnap)) },
            toggleProportional: {
                bridge?.run(ToolsBpy.proportional(!scene.tools.isProportional(editing: editing), editing: editing))
            },
            toggleToolbar: { showsToolbar.toggle() },
            maximize: toggleMaximize,
            adjustLastOperation: { redoExpanded = true },
            canRepeatLast: { bridge?.repeatable != nil },
            repeatLast: { if let op = bridge?.repeatable { bridge?.perform(op) } },
            searchOperators: { showOperations = true },
            quickFavorites: { showQuickFavorites = true },
            toggleQuadView: { split = split == .quad ? nil : .quad },
            renderAction: { openRender($0) },
            brushPanel: session.usesRealBlender && [.sculpt, .vertexPaint, .weightPaint].contains(scene.mode)
                ? { AnyView(BrushContextPanel(scene: scene, session: session, bridge: bridge)) } : nil,
            pivot: { scene.tools.pivot },
            setPivot: { bridge?.run(ToolsBpy.pivot($0)) },
            falloff: { scene.tools.falloff },
            setFalloff: { bridge?.run(ToolsBpy.falloff($0)) },
            toggleConnected: { bridge?.run(ToolsBpy.connected(!scene.tools.connected)) },
            toggleTransformOrigins: { bridge?.run(ToolsBpy.affectOnlyOrigins(!scene.tools.affectOnlyOrigins)) },
            toggleOverlays: { options.showOverlays.toggle() },
            // Blender's takes any object; the app looks through cameras only.
            objectAsCamera: scene.active?.blenderType == "CAMERA" && session.usesRealBlender ? {
                let active = scene.active
                bridge?.run(ActiveCameraBpy.set)
                lookThroughCamera(active)
            } : nil,
            tool: tool,
            uv: { op in bridge?.run(Bpy.uv(op), undo: op.label) },
            vertexGroups: {
                guard let obj = scene.active, let groups = obj.meshGroups else { return nil }
                return (obj.name, groups)
            },
            sendGroups: { command in _ = bridge?.run(command.call, undo: command.undo, executing: command.executed) },
            keyingSets: session.usesRealBlender ? {
                BpyAnimation.parseKeyingSetRows(bridge?.capture(BpyAnimation.keyingSetRows) ?? "")
            } : nil,
            insertKeyingSet: { identifier in _ = bridge?.run(BpyAnimation.insertKeyingSet(identifier)) },
            zoomRegion: { MetalViewportView.Coordinator.forTransform?.beginZoomRegion() },
            rollView: { angle in camera.roll(by: angle) },
            alignView: { viewpoint in alignView(viewpoint) },
            hair: hairKeys)
    }

    #if DEBUG
    /// One step of `-menu-ops`.
    func runMenuOp(_ token: String) async {
        let (verb, rest) = token.firstIndex(of: ":").map { (String(token[..<$0]), String(token[token.index(after: $0)...])) }
            ?? (token, "")
        var said = ""
        switch verb {
        case "menu":
            let parts = rest.split(separator: "@")
            guard let menu = ViewportMenu(rawValue: String(parts[0])) else { said = "no such menu"; break }
            var point: CGPoint?
            if parts.count > 1 {
                let xy = parts[1].split(separator: ",").compactMap { Double($0) }
                if xy.count == 2 { point = CGPoint(x: xy[0], y: xy[1]) }
            }
            openMenu(menu, at: point)
            said = popupMenu == nil ? "nothing opened" : "opened"
        case "brushorbit":
            let xy = rest.split(separator: ",").compactMap { Double($0) }
            said = xy.count == 2 ? MetalViewportView.Coordinator.debugBrushOrbit(xy[0], xy[1]) : "x,y"
        case "nodeptr":
            // The pointer put over the Shader Editor's nodes, at x,y in them.
            let xy = rest.split(separator: ",").compactMap { Double($0) }
            ShaderEditorPointer.inside = rest != "off"
            ShaderEditorPointer.location = xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
            said = ShaderEditorPointer.inside ? "over the nodes" : "left"
        // Quick Favorites: a command added with a key ("favorite:Toolbar=shift+ctrl+k"),
        // a key pressed as the 3D View's key commands take it, the sheet,
        // and the rows cleared.
        case "favorite":
            let pair = rest.split(separator: "=", maxSplits: 1).map(String.init)
            let item = QuickFavorite(kind: .command, title: pair.first ?? "")
            QuickFavorites.shared.add(item)
            if pair.count > 1 { QuickFavorites.shared.assign(pair[1], to: item) }
            said = QuickFavorites.shared.items.map { $0.title + ($0.shortcut.map { " [" + $0 + "]" } ?? "") }.joined(separator: ", ")
        // An operator as a row, then run: "favorite-op:mesh.subdivide".
        case "favorite-op":
            let item = QuickFavorite(kind: .operation, title: rest, path: rest)
            QuickFavorites.shared.add(item)
            let ran = runFavorite(item)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            said = ran ? "form for " + (favoriteOperator?.path ?? "nothing") : "not run"
        case "favkey":
            let keys = viewKeyCommands
            let registered = keys.chords.contains(rest)
            if registered, keys.canPress(rest) { keys.press(rest); said = "pressed" }
            else { said = registered ? "means nothing here" : "not a key of the 3D View" }
        case "favorites":
            showQuickFavorites = rest != "close"
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            said = showQuickFavorites ? "open" : "closed"
        case "favorites-clear":
            QuickFavorites.shared.items.forEach(QuickFavorites.shared.remove)
            said = "\(QuickFavorites.shared.items.count) rows"
        case "key":
            let known = ViewportKey.canPressViewKey(rest, viewportKeys) || ViewportKey.entry(rest, viewportKeys) != nil
            let pressed = known && ViewportKey.pressViewKey(rest, viewportKeys)
            said = pressed ? "pressed" : "means nothing here"
        case "row":
            guard let model = popupMenu else { said = "no menu open"; break }
            var items = model.items
            var found: PopupItem?
            for (n, name) in rest.split(separator: "/").map(String.init).enumerated() {
                func flat(_ rows: [PopupItem]) -> [PopupItem] {
                    rows.flatMap { item -> [PopupItem] in
                        if case .columns(let columns) = item.kind { return columns.flatMap(flat) }
                        return [item]
                    }
                }
                guard let item = flat(items).first(where: { $0.title == name }) else { found = nil; break }
                found = item
                if case .submenu(let build) = item.kind, n < rest.split(separator: "/").count - 1 { items = build() }
            }
            guard let item = found, case .action(let run) = item.kind else { said = "no such row"; break }
            guard item.enabled else { said = "row is greyed out"; break }
            popupMenu = nil
            run()
            said = "ran \(item.title)"
        case "close":
            popupMenu = nil
        case "pie-point":
            // The pointer over an open pie, `dx,dy` from where it was opened.
            let xy = rest.split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2, let pie = popupMenu, pie.pie else { said = "no pie open"; break }
            NotificationCenter.default.post(name: PieKeys.testPointer, object: nil, userInfo: [
                "point": CGPoint(x: pie.anchor.x + xy[0], y: pie.anchor.y + xy[1])])
            said = "pointed"
        case "pie-release":
            // The key that opened the pie, let go.
            guard let key = popupMenu?.openedByKey, let usage = PieKeys.usage(ofChordKey: key) else {
                said = "no pie opened by a key"; break
            }
            PieKeys.post(usage)
            said = "released \(key)"
        case "do":
            // The setup a test needs that is not a Blender key here: A, and
            // the select mode.
            switch rest {
            case "all": viewportKeys.selectAll()
            case "vertex": setSelectMode(.vertex)
            case "edge": setSelectMode(.edge)
            case "face": setSelectMode(.face)
            case "sidebar": showsSidebar.toggle()
            case "more": showsMore = true
            case "edit": toggleEditing()
            // The mode menu's Draw Mode, as a tap on it runs it (`drawMode`).
            case "draw": enterMode(.drawGreasePencil)
            case "sculpt": enterMeshMode(.sculpt)
            case "editmode": enterMeshMode(.edit)
            case "object": toObjectMode()
            default: said = "no such action"
            }
        case "gpstroke":
            // `x0,y0,x1,y1[,n]` in the 3D View's points: one drag of the
            // brush in a Grease Pencil object's or hair's Sculpt Mode, as a
            // finger's.
            let n = rest.split(separator: ",").compactMap { Double($0) }
            guard n.count >= 4, let c = MetalViewportView.Coordinator.forTransform, let view = c.view else {
                said = "no stroke"; break
            }
            let steps = n.count > 4 ? max(2, Int(n[4])) : 30
            let owner = ObjectIdentifier(c)
            let a = CGPoint(x: n[0], y: n[1]), b = CGPoint(x: n[2], y: n[3])
            _ = c.sculptDrag(.began(touchedDown: a), at: a, pressure: 1, owner: owner, in: view)
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                _ = c.sculptDrag(.changed, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t),
                                 pressure: 1, owner: owner, in: view)
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            _ = c.sculptDrag(.ended, at: b, pressure: 1, owner: owner, in: view)
            said = "stroked \((sculptingHair ? scene.curvesSculpt?.brush : scene.greasePencilSculpt?.brush) ?? "no brush")"
        case "hairbrush":
            bridge?.run(CurvesSculptBpy.activate(rest))
            readCurvesSculpt()
            said = "brush \(scene.curvesSculpt?.brush ?? "none"), tool \(tool.label)"
        case "gpbrush":
            bridge?.run(GreasePencilSculptBpy.activate(rest))
            scene.greasePencilSculpt = bridge?.greasePencilSculptState()
            said = "brush \(scene.greasePencilSculpt?.brush ?? "none")"
        case "objop":
            // A row of the Object or Add menu that no key opens, as a tap runs
            // it: `quick-fur`, `quick-smoke`, `quick-liquid`, `empty-hair`,
            // `attach`, or `convert=<MESH|CURVE|CURVES|POINTCLOUD|GREASEPENCIL>`.
            let effects = Dictionary(uniqueKeysWithValues: QuickEffect.allCases.map { ("quick-" + $0.rawValue, $0) })
            if let effect = effects[rest] {
                performObjectRow(.quickEffect(effect))
            } else if rest == "empty-hair" {
                bridge?.add(.curve(.emptyHair), at: scene.cursor, view: camera)
            } else if rest == "attach" {
                performObjectRow(.attachCurvesToSurface())
            } else if let target = LastOperator.ConvertTarget(rawValue: String(rest.dropFirst("convert=".count))) {
                performObjectRow(.convert(to: target))
            } else {
                said = "no such row"; break
            }
            said = "panel \(bridge?.adjustable?.name ?? "closed")"
        case "redo":
            // `<parameter>=<value>` in Adjust Last Operation, let go.
            let pair = rest.split(separator: "=").map(String.init)
            guard pair.count == 2, let value = Double(pair[1]), var op = bridge?.adjustable,
                  op.parameters.contains(where: { $0.key == pair[0] }) else { said = "no such field"; break }
            op[pair[0]] = value
            said = bridge?.readjust(op).map { "re-ran \($0.python)" } ?? "refused"
        case "zoombox":
            // Shift+B's box, `x,y,w,h` in the 3D View's points, let go.
            let n = rest.split(separator: ",").compactMap { Double($0) }
            guard n.count == 4, let c = MetalViewportView.Coordinator.forTransform else { said = "no box"; break }
            c.endZoomRegion(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
            said = "zoomed"
        case "wait":
            try? await Task.sleep(nanoseconds: UInt64((Double(rest) ?? 1) * 1_000_000_000))
        case "py":
            said = bridge?.capture("print(" + rest + ")")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        default:
            said = "no such step"
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        print("[bk] menu-ops \(token): \(said); \(scene.mode.label), \(scene.objects.count) objects, "
              + "active \(scene.active?.name ?? "none"), selected \(scene.selection.count), "
              + "cursor \(scene.cursor), banner \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")"
              + "; shading \(shading.label), pivot \(scene.tools.pivot.label), falloff \(scene.tools.falloff.label), "
              + "connected \(scene.tools.connected), origins \(scene.tools.affectOnlyOrigins), tool \(tool.label), "
              + "overlays \(options.showOverlays), select mode \(scene.selectMode), "
              + String(format: "view az %.1f el %.1f roll %.1f dist %.3f target (%.3f, %.3f, %.3f)%@",
                       camera.azimuth * 180 / .pi, camera.elevation * 180 / .pi, camera.roll * 180 / .pi,
                       camera.distance, camera.target.x, camera.target.y, camera.target.z,
                       camera.isOrthographic ? " ortho" : ""))
        if let popupMenu, popupMenu.pie {
            print("[bk] pie anchor \(popupMenu.anchor.x - viewportOrigin.x),\(popupMenu.anchor.y - viewportOrigin.y) "
                  + "key \(popupMenu.openedByKey ?? "none")")
        }
        if let popupMenu {
            print("[bk] menu " + popupMenu.dump().replacingOccurrences(of: "\n", with: "\n[bk] menu "))
        }
        fflush(stdout)
    }
    #endif

    // MARK: Blender's menus at the pointer, and its other keys

    /// The workspace's coordinate space, which the pop-up menu is drawn in.
    static let space = "bk-layout"

    /// Opens one of Blender's menus where the pointer is over the 3D View —
    /// where a right-click was, or for a key, where the mouse or trackpad
    /// last hovered — or in the middle of the view without a pointer.
    private func openMenu(_ menu: ViewportMenu, at point: CGPoint? = nil) {
        // Shift+A with the pointer over the Shader Editor, or a finger last
        // down in it, is that editor's Add menu, as Blender gives a key to
        // the editor under the mouse.
        if menu == .add, point == nil, ShaderEditorPointer.inside, let open = ShaderEditorPointer.openAdd, open() {
            return
        }
        let local = point ?? ViewportPointer.location
            ?? CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let anchor = CGPoint(x: viewportOrigin.x + local.x, y: viewportOrigin.y + local.y)
        guard var model = ViewportMenu.model(menu, viewportKeys, at: anchor) else { return }
        // A pie opened by a key waits to see it let go (PieKeys), and a menu's
        // accelerators wait for it before taking its letter.
        model.openedByKey = PieKeys.pressing
        popupMenu = model
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-menu-dump") {
            print("[bk] menu " + model.dump().replacingOccurrences(of: "\n", with: "\n[bk] menu "))
            fflush(stdout)
        }
        #endif
    }

    /// X, Delete and the forward-delete key delete, at once: in Object Mode
    /// the selected objects, in a mesh's Edit Mode what the select mode
    /// selects — vertices, edges or faces — and with the Measure tool its
    /// ruler (`deleteSelected`). Blender asks first: X a confirmation in
    /// Object Mode, and in Edit Mode both its Delete menu. On an iPad that
    /// was a menu to answer for every delete (the user, November 4: "the del
    /// button should be just del"); Blender's choices — Dissolve, Only Faces,
    /// Edge Loops — are on the right-click menu and in Mesh ▸ Delete.
    private func deleteKey() {
        deleteSelected()
    }

    static var launchAnimationEditor: AnimationEditorKind? {
        #if DEBUG
        return AnimationEditorsDebug.launchKind
        #else
        return nil
        #endif
    }

    /// One dock for both key editors: a switch shows its editor, and turning
    /// the other on changes the dock to that one.
    private func animationEditorShown(_ kind: AnimationEditorKind) -> Binding<Bool> {
        Binding(get: { showsAnimationEditor && animationEditorKind == kind },
                set: { on in
                    if on { animationEditorKind = kind }
                    showsAnimationEditor = on
                })
    }

    /// Half the window at most, and room for a Principled BSDF's first rows.
    private var shaderEditorHeight: CGFloat {
        fitted(UIDevice.current.userInterfaceIdiom == .phone ? 260 : 320)
    }

    /// An editor under the 3D View never takes more than 45% of the
    /// workspace: on a short screen (an iPhone on its side) a fixed height
    /// covered the whole view, and nothing in it could be tapped.
    private func fitted(_ height: CGFloat) -> CGFloat {
        workspaceHeight > 0 ? min(height, (workspaceHeight * 0.45).rounded()) : height
    }

    /// The editor of a tab that is a workspace of Blender's — Shading's node
    /// editor, Animation's Dope Sheet — takes the share Blender gives it:
    /// close to half the window.
    private var tabEditorHeight: CGFloat {
        fitted(max(shaderEditorHeight, (workspaceHeight * 0.44).rounded()))
    }

    private var animationTabHeight: CGFloat {
        // Blender's Dope Sheet has four tenths of its Animation workspace.
        fitted(max(shaderEditorHeight - 40, (workspaceHeight * 0.38).rounded()))
    }

    /// The modes the mode menu offers the active object, in its order.
    private var availableModes: [InteractionMode] {
        var modes: [InteractionMode] = [.object]
        if canEdit || canEditPoints { modes.append(.edit) }
        // Draw Mode (`PAINT_GREASE_PENCIL`), always: on anything but a
        // Grease Pencil object it adds one first (`drawMode`).
        if session.usesRealBlender { modes.append(.drawGreasePencil) }
        if activeIsGreasePencil, session.usesRealBlender { modes.append(.sculptGreasePencil) }
        if activeIsHair { modes.append(.sculptCurves) }
        if canEdit {
            modes.append(.sculpt)
            if session.usesRealBlender { modes += PaintModeBpy.modes }
            modes.append(.texturePaint)
        }
        return modes.filter(\.isOffered)
    }

    /// Ctrl+Tab's Mode menu: each mode entered as the mode menu enters it.
    private func enterMode(_ mode: InteractionMode) {
        guard mode != scene.mode else { return }
        switch mode {
        case .object:       toObjectMode()
        case .edit:         setEditing(true)
        case .sculpt:       choose(.sculptDraw)
        case .texturePaint: choose(.paintDraw)
        case .vertexPaint, .weightPaint: enterPaintMode(mode)
        case .drawGreasePencil: drawMode()
        case .sculptGreasePencil: enterGreasePencilSculpt()
        case .sculptCurves: enterCurvesSculpt()
        }
    }

    /// I and Alt+I from the context menu, as the timeline's keys run them
    /// (`TimelineDriver.insertKeyframe`).
    private func keyframe(insert: Bool) {
        guard !session.isRunning else { return }
        if session.usesRealBlender {
            bridge?.run(insert ? BpyAnimation.insertKeyframe : BpyAnimation.deleteKeyframe,
                        undo: insert ? BpyAnimation.insertUndoName : BpyAnimation.deleteUndoName)
        } else if insert ? scene.insertKeyframe() > 0 : scene.deleteKeyframe() > 0 {
            session.log(insert ? "bpy.ops.anim.keyframe_insert()" : "bpy.ops.anim.keyframe_delete_v3d()")
        }
    }

    /// Ctrl+Space, Blender's Toggle Maximize Area: the 3D View alone — the
    /// toolbar, the editors and the Sidebar put away — and back as it was.
    private func toggleMaximize() {
        if let was = maximizedFrom {
            showsEditors = was.editors
            showsSidebar = was.sidebar
            showsToolbar = was.toolbar
            maximizedFrom = nil
        } else {
            maximizedFrom = (showsEditors, showsSidebar, showsToolbar)
            showsEditors = false
            showsSidebar = false
            showsToolbar = false
        }
    }

    /// The keys the 3D View carries itself (ViewportKeymap.swift): Blender's
    /// ⌘ twins and the F keys.
    private var viewKeyCommands: ViewKeyCommands {
        // A key given to a Quick Favorites row comes before the keymap's own.
        let favorites = QuickFavorites.shared
        return ViewKeyCommands(chords: favorites.chords + ViewportKey.viewKeys.filter { !favorites.chords.contains($0) },
                        canPress: { favorites.item(for: $0) != nil || ViewportKey.canPressViewKey($0, viewportKeys) },
                        press: {
                            if let item = favorites.item(for: $0) { runFavorite(item) }
                            else { _ = ViewportKey.pressViewKey($0, viewportKeys) }
                        })
    }

    /// The 3D View's commands that mean something now, for Quick Favorites'
    /// list: each title with Blender's key for it.
    private var favoriteCommands: [(title: String, chord: String)] {
        let keys = viewportKeys
        return ViewportKey.all.filter { $0.title != "Quick Favorites" && $0.when(keys) }
            .map { ($0.title, $0.chord) }
    }

    /// A second 3D View of the split, or one of a Quad View's axis views.
    private func splitView(_ split: ViewportSplit, along viewpoint: ViewportCamera.Viewpoint?) -> some View {
        SplitViewport(scene: scene, session: session, bridge: bridge, tool: tool,
                      options: options, circleRadius: circleRadius,
                      regionAction: regionAction,
                      pick: editing && !editingPoints ? pick : nil, pickShift: pickShift,
                      camera: viewpoint.map { SplitViewport.camera(camera, along: $0) } ?? camera, shading: shading,
                      onCommit: { name in if !session.usesRealBlender { undo.push(name, scene) } },
                      onStrokeEnd: keepStroke,
                      close: { self.split = nil },
                      locked: viewpoint)
            .id(split.rawValue + (viewpoint?.rawValue ?? ""))
    }

    /// Runs a Quick Favorites row: a command as its key would, an operator
    /// through Operator Search's form. A command that means nothing in this
    /// mode says so.
    @discardableResult
    private func runFavorite(_ item: QuickFavorite) -> Bool {
        switch item.kind {
        case .command:
            let keys = viewportKeys
            guard let entry = ViewportKey.all.first(where: { $0.title == item.title && $0.when(keys) }) else {
                session.note("\(item.title): not available in this mode")
                return false
            }
            entry.runPressed(keys)
            return true
        case .operation:
            guard let path = item.path else { return false }
            if let bridge { catalogue.load(using: bridge) }
            guard let entry = catalogue.entries.first(where: { $0.path == path }) else {
                session.note("\(item.title): operator not found")
                return false
            }
            favoriteOperator = entry
            return true
        }
    }

    /// Delete, Backspace or X — and More ▸ Delete Selected. Objects in object
    /// mode; while editing, the selected elements of the select mode in use.
    /// Whatever was tapped since Blender last reported its selection reaches
    /// Blender first, in the same evaluation.
    private func deleteSelected() {
        // With the Measure tool, Blender's Delete (and X) removes the active
        // ruler (`view3d.ruler_remove` in its tool keymap).
        if tool == .measure, scene.activeRuler != nil {
            MeasureActions.remove(scene)
            return
        }
        guard !refusedInSculptMode("Delete"), !refusedWhileDrawing("Delete") else { return }
        guard let bridge else { return }
        // Blender's `object.delete` needs a selection, not an active object:
        // after a delete nothing is active, and Select All or a box select
        // leaves it so. Delete then did nothing at all.
        guard scene.active != nil else {
            if !scene.selection.isEmpty { bridge.run(Bpy.deleteSelected, undo: UndoStep.delete) }
            return
        }
        if editingPoints, activeIsArmature {
            guard !posing else {
                bridge.showReport("Delete", "Bones are deleted in the armature's Edit Mode.")
                return
            }
            runPoints(PointsBpy.deleteBones)
            return
        }
        if editingPoints, activeIsGreasePencil {
            runPoints(PointsBpy.strokeDelete)
            return
        }
        if editingPoints {
            // Blender's lattice has no Delete: its points are its grid, and
            // the grid is its resolution.
            guard !activeIsLattice else {
                bridge.showReport("Delete", "A lattice's points cannot be deleted. Its resolution, "
                                  + "in the Data tab, sets how many there are.")
                return
            }
            runPoints(PointsBpy.delete(segments: false))
            return
        }
        bridge.run(Bpy.deleteSelection(editing: editing, mode: scene.selectMode), undo: UndoStep.delete)
    }

    /// Object ▸ Show/Hide, or Mesh ▸ Show/Hide while editing: H, Shift+H and
    /// Alt+H. What is hidden comes back through the mirror — hidden objects
    /// stay in the Outliner with their eye closed, hidden faces leave the
    /// viewport — and Show Hidden is where they return from.
    private func showHide(_ what: Bpy.ShowHide) {
        // A Grease Pencil object's own modes hide its layers (`drawing`).
        guard drawing || !refusedInSculptMode("Show/Hide") else { return }
        guard let bridge, !session.isRunning else { return }
        if editingPoints, activeIsArmature {
            bridge.run(PointsBpy.showHideBones(what, posing: posing), undo: what.undoName(editing: true))
            return
        }
        if drawing {
            // Blender hides a Grease Pencil object's layers, not its points.
            runPoints(PointsBpy.showHideLayers(what))
            return
        }
        if editingPoints {
            guard !activeIsLattice else {
                bridge.showReport(what.label(editing: true), "A lattice's points cannot be hidden.")
                return
            }
            bridge.run(PointsBpy.showHide(what), undo: what.undoName(editing: true))
            return
        }
        bridge.run(Bpy.showHide(what, editing: editing), undo: what.undoName(editing: editing))
    }

    /// Mesh ▸ Separate. The new objects reach the Outliner and the viewport
    /// through the mirroring pass the command ends with, selected, as
    /// Blender leaves them.
    private func separate(_ type: Bpy.SeparateType) {
        guard let bridge, editing, !session.isRunning else { return }
        guard !editingPoints else {
            bridge.showReport("Separate", "Separate works on meshes here.")
            return
        }
        bridge.run(Bpy.separate(type), undo: UndoStep.separate)
    }

    /// Shade Smooth / Shade Flat, from the Object menu.
    private func setShading(smooth: Bool) {
        guard !refusedInSculptMode(smooth ? "Shade Smooth" : "Shade Flat") else { return }
        guard let bridge, scene.active != nil, !session.isRunning else { return }
        bridge.run(smooth ? Bpy.shadeSmooth : Bpy.shadeFlat,
                   undo: smooth ? UndoStep.shadeSmooth : UndoStep.shadeFlat,
                   setup: Bpy.shadeGuard(smooth: smooth))
    }

    /// What Set Origin and Apply may do, and what they would do to.
    private var objectTransform: ObjectTransformState {
        ObjectTransformState(scene: scene, editing: editing, isRunning: session.isRunning)
    }

    /// What Duplicate Linked, Join, Parent and Convert may do. Sculpt Mode
    /// is left to `refusedInSculptMode`, which says why in words.
    private var objectRelations: ObjectRelationState {
        ObjectRelationState(scene: scene, editing: editing, isRunning: session.isRunning)
    }

    /// Opens Move / Link to New Collection's prompt with the name Blender's
    /// invoke proposes (`BKE_collection_new_name_get`).
    private func askNewCollection(_ parent: Int, _ link: Bool) {
        newCollectionName = scene.collections?.newName(inside: parent) ?? "Collection"
        newCollection = (parent, link)
    }

    /// Local View came or went in Blender — the toggle, Remove from Local
    /// View emptying it, an Undo past the step that entered it. Entering
    /// frames what it holds as Blender's Frame Selected does
    /// (`LocalViewFraming`), from the view as it is, leaving camera view as
    /// Blender does; leaving puts back the view it was entered from.
    private func localViewChanged(from before: LocalViewState?, to after: LocalViewState?) {
        if before == nil, let after {
            beforeLocalView = (camera, cameraView)
            cameraView = nil
            // Each object's box as Blender's `BKE_object_minmax` makes it: an
            // empty, a light or a camera is its location ± its scale.
            let held = scene.objects.filter { after.objects.contains($0.name) }
            let aspect = Float(viewportSize.width / max(viewportSize.height, 1))
            if let box = LocalViewFraming.box(of: held),
               let framed = LocalViewFraming.frame(lo: box.lo, hi: box.hi, fovY: camera.fovY,
                                                   aspect: aspect > 0 ? aspect : 1, clipStart: ViewportCamera.nearestFramed / 1.5) {
                camera.target = framed.centre
                camera.distance = framed.distance
            }
        } else if before != nil, after == nil, let kept = beforeLocalView {
            camera = kept.camera
            cameraView = kept.cameraView
            beforeLocalView = nil
        }
    }

    /// An Object menu row that runs an adjustable operator: Blender's own,
    /// through `perform`, refused in words in Sculpt Mode.
    private func performObjectRow(_ op: LastOperator) {
        guard !refusedInSculptMode(op.name) else { return }
        bridge?.perform(op)
    }

    /// Object ▸ Set Origin, through `BpyBridge.setOrigin` — the call the 3D
    /// View's Blender check makes, so what it runs is what this sends.
    private func setOrigin(_ choice: Bpy.OriginChoice) {
        guard !refusedInSculptMode("Set Origin") else { return }
        guard let bridge, !scene.selection.isEmpty, !session.isRunning else { return }
        bridge.setOrigin(choice)
    }

    /// Object ▸ Apply. Blender's Ctrl+A menu, which is where the fix for a
    /// modifier that came out lopsided lives.
    private func applyTransform(_ what: Bpy.AppliedTransform) {
        guard !refusedInSculptMode("Apply") else { return }
        guard let bridge, !scene.selection.isEmpty, !session.isRunning else { return }
        bridge.applyTransform(what)
    }

    /// Duplicate, which Blender has on Shift+D and this had nowhere at all.
    ///
    /// Modelling anything from parts means making the same part repeatedly —
    /// four wheels, two mirrors, a row of spikes. Without this each copy was a
    /// fresh primitive and nine numbers typed again, which is most of what
    /// building a car by hand cost. `duplicate_move` leaves the copy exactly
    /// on top of the original and selects it, so the next thing typed into
    /// Object Details moves the copy, not the original.
    ///
    /// In Edit Mode it is Blender's Edit Mode Shift+D: the selected elements,
    /// not the object. Elsewhere in Edit Mode (a curve's or a lattice's
    /// points) it is refused in words rather than copying the whole object.
    private func duplicateSelected() {
        guard !refusedInSculptMode("Duplicate Objects"), !refusedWhileDrawing("Duplicate Objects") else { return }
        guard let bridge, !session.isRunning else { return }
        // As Delete: Blender duplicates the selection, active object or not.
        guard let active = scene.active else {
            if !scene.selection.isEmpty { bridge.run(Bpy.duplicate, undo: UndoStep.duplicateObjects) }
            return
        }
        if editing {
            guard active.hasEditMode else {
                bridge.showReport("Duplicate", "Duplicate in Edit Mode copies mesh elements here, and "
                                  + "\(active.name) is not a mesh. Leave Edit Mode to duplicate the object.")
                return
            }
            // Mesh ▸ Duplicate is `mesh.duplicate_move`, whose step Blender's
            // undo history names after it (measured in 5.2.1).
            bridge.run(Bpy.duplicateElements, undo: UndoStep.duplicateElements)
            return
        }
        bridge.run(Bpy.duplicate, undo: UndoStep.duplicateObjects)
    }

    /// The Apple Pencil's double tap or squeeze (`PencilAction`, set in
    /// Preferences), at the point its tip hovers over.
    private func pencilAction(_ action: PencilAction, at point: CGPoint?) {
        guard keysLive else { return }
        switch action {
        // In Sculpt Mode the tools are brushes, and going round the
        // transform tools would leave the brush: the double tap flips the
        // brush's Direction instead, Add to Subtract, as the header's + and
        // − do (Blender's Ctrl) and as a Pencil's eraser switch would. For
        // hair and a Grease Pencil object it is the toolbar's Ctrl.
        case .nextTool:
            if scene.mode == .sculpt { scene.sculpt.invert.toggle() }
            else if scene.mode.isSculptMode { ScreenModifiers.shared.control.toggle() }
            else { choose(tool.next) }
        case .contextMenu:    openMenu(.context, at: point)
        case .undo:           if !session.isRunning { session.performUndo() }
        case .redo:           if !session.isRunning { session.performRedo() }
        case .toggleEditMode: toggleEditingFromKeyboard()
        case .nothing:        break
        }
    }

    /// Tab, from the viewport's own key command (see ViewportMTKView).
    private func toggleEditingFromKeyboard() {
        guard scene.active != nil, !session.isRunning else { return }
        toggleEditing()
    }

    /// Second names for Delete, as in Blender: X, and the forward-delete key.
    /// A menu item carries one shortcut, so these live here, invisible, and
    /// only while the keys are live.
    @ViewBuilder private var keyAliases: some View {
        if keysLive {
            ZStack {
                // X and forward-delete delete at once (`deleteKey`).
                Button("Delete") { deleteKey() }
                    .keyboardShortcut("x", modifiers: [])
                Button("Delete") { deleteKey() }
                    .keyboardShortcut(.deleteForward, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .disabled(session.isRunning || scene.active == nil)
        }
    }

    /// The Properties editor for the active object, in the editors' dock
    /// (`editorsDock`): a camera's or a light's own settings, else the tabs
    /// of `PropertiesView`, with the Data API one tap below either.
    @ViewBuilder private var propertiesEditor: some View {
        // A camera or a light has no mesh to show, and until now had no
        // settings either: the sheet went straight to the RNA browser, where
        // `energy` is a row of JSON.
        if let object = scene.active, object.overlayDisplay != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    CameraLightPanel(scene: scene, session: session, bridge: bridge,
                                     object: object, camera: $camera,
                                     lookThrough: { lookThroughCamera(object) })
                    if session.usesRealBlender {
                        BEditorDivider(.horizontal)
                        dataAPILink
                    }
                }
            }
        } else {
            // A mesh got the RNA browser and nothing else, on exactly the
            // backend where it matters: no Transform fields, no modifier
            // stack, no material — so a part could not be placed at a number,
            // only dragged. The Properties editor is what Blender shows here,
            // and the browser stays one tap away, the way the camera and light
            // panel already does. With nothing selected Blender still shows
            // the Properties editor (its Scene tab), not the raw RNA tree.
            VStack(spacing: 0) {
                PropertiesView(scene: scene, session: session, bridge: bridge)
                if session.usesRealBlender {
                    BEditorDivider(.horizontal)
                    dataAPILink
                }
            }
        }
    }

    /// The way into the Data API browser (Blender's Outliner shows the RNA
    /// tree as its Data API display mode): on the active object, or on the
    /// scene when nothing is active.
    private var dataAPILink: some View {
        let onObject = scene.active != nil
        return NavigationLink {
            BlenderDataBrowser(bridge: bridge,
                               startPath: onObject ? "bpy.context.object" : "bpy.context.scene",
                               revision: session.backendRevision)
                .toolbar(.visible, for: .navigationBar)
        } label: {
            // One line in the panel's own colours: with its caption it was
            // a tall, darker block under every tab (mail, 2026-12-02).
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.indent").font(.system(size: 12))
                Text("Data API").font(BTheme.Font.ui(12))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(BTheme.textDim)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(BTheme.header)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Translation.iface(onObject ? "Every setting of this object, under Blender's names"
                                                      : "Every setting of the scene, under Blender's names"))
        .accessibilityIdentifier("properties.dataAPI")
    }

    // MARK: the header, the toolbar and the editors' dock

    /// Blender's 3D View header: the mode menu, then the menus for what is
    /// being worked on, then — at the far end — the transform settings, the
    /// editors' dock and More.
    ///
    /// The tools moved out of it to the toolbar (`toolShelf`), where Blender
    /// keeps them. With them in it the row was 1,774 points wide in Object
    /// Mode and 2,507 in Edit Mode: on an iPad Air 11-inch held upright (820
    /// points) Select, Add, Mesh, the mode menu, the Outliner, Edit Mode and
    /// More lay past the screen's edge with nothing to say they were there,
    /// and Edit Mode and More did on every iPad, in either orientation
    /// (measured with `-ui-audit`, November 1). The transform settings are
    /// icons, as Blender's header draws them, and on a narrow window the
    /// menus' titles lose their icons and the mirror row folds into one menu.
    /// The mode menu, the editors' button and More are pinned at the two
    /// ends; between them, a mode whose header still does not fit (Blender's
    /// Sculpt Mode header, 1,300 points with its brush settings) scrolls, and
    /// a fade and a chevron at the edge say so. In the sculpt and paint modes
    /// the transform settings go, as they go from Blender's header there.
    private var headerRow: some View {
        HStack(spacing: 4) {
            modeMenu.helpAnchor(.modeMenu)
            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        if editing, !editingPoints { selectModeControl }
                        if editingPoints {
                            pointsMenus
                        } else if editing {
                            selectMenu
                            meshMenu
                            // Blender's Edit Mode header ends with UV
                            // (`VIEW3D_MT_uv_map`). It stood in the branch
                            // below, which Edit Mode never reaches, so only
                            // the U key opened it.
                            if editingMesh { uvMenu }
                        } else if sculptingInBlender {
                            // Blender's sculpt header: the brush and its
                            // settings, then Dyntopo, Remesh, Multires, Mask
                            // and Face Sets. No Add or Mesh menu: Blender's
                            // Sculpt Mode has neither.
                            SculptMenus(scene: scene, session: session, bridge: bridge, compact: compactHeader,
                                        choose: { choose($0) })
                        } else if sculptingGreasePencil {
                            GreasePencilSculptHeader(scene: scene, session: session, bridge: bridge)
                        } else if sculptingHair {
                            // Blender's header there: Control Point and Curve,
                            // Select and Curves. The brush and its settings
                            // are the row below.
                            CurvesSculptMenus(scene: scene, session: session, bridge: bridge, compact: compactHeader)
                        } else if scene.mode == .drawGreasePencil {
                            // Blender's Draw Mode tool header: the brush, its
                            // colour (the material), Size and Strength; the
                            // eraser's Mode for Erase. Its Draw menu first.
                            drawMenu
                            GreasePencilHeader(scene: scene, session: session, bridge: bridge, tool: tool)
                        } else if paintingInBlender {
                            // Blender's Weight Paint and Vertex Paint headers:
                            // the brush and its settings. No Add or Mesh menu:
                            // neither mode has them.
                            // The second mode menu, for a build with the
                            // other paint modes; the mode menu has them all.
                            if InteractionMode.vertexPaint.isOffered { sculptMenu }
                            PaintModeHeader(scene: scene, session: session, bridge: bridge)
                        } else {
                            if scene.mode == .object { selectMenu }
                            addMenu
                            // Blender's Object Mode header: View, Select,
                            // Add, Object. The Mesh menu after it is the
                            // app's: its rows run without entering Edit Mode.
                            if scene.mode == .object { objectMenu }
                            meshMenu
                            // The brushes, in the modes that have them.
                            if scene.mode != .object { sculptMenu }
                            if scene.mode == .texturePaint { TexturePaintHeader(scene: scene, tool: tool) }
                        }
                        Spacer(minLength: 4)
                        // Blender's header order at its right end: the
                        // orientation, the pivot point, the magnet,
                        // proportional editing — in Object and Edit Mode —
                        // then the mirror row in the modes that draw it.
                        if scene.mode == .object || editing {
                            transformButton.helpAnchor(.transform)
                        }
                        if showsSymmetry { symmetryControl }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerContentWidth = $0 }
                }
                .modifier(ScrolledToEnd(atEnd: $headerScrolledToEnd))
                .helpAnchor(.headerMenus)
                .overlay(alignment: .trailing) {
                    if headerContentWidth > geo.size.width + 1, !headerScrolledToEnd {
                        ZStack(alignment: .trailing) {
                            LinearGradient(colors: [BTheme.header.opacity(0), BTheme.header],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: 44)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BTheme.textDim)
                                .padding(.trailing, 4)
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
            Rectangle().fill(BTheme.outline).frame(width: 1, height: 24).padding(.horizontal, 2)
            editorsToggle.helpAnchor(.editorsToggle)
            moreMenu.helpAnchor(.more)
        }
        .padding(.horizontal, compactHeader ? 4 : 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
        .frame(height: 52)
        .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
        .foregroundStyle(BTheme.text).background(BTheme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(BTheme.editorOutline).frame(height: BTheme.Metric.hairline)
        }
        .disabled(session.isRunning)
    }

    /// A narrow window: an upright iPad (820 points for an 11-inch, 1032 for
    /// a 13-inch, 744 for the mini) or a window beside another app. Edit
    /// Mode's full header needs about 1,050 points.
    private var compactHeader: Bool { headerWidth < 1_100 }

    /// Blender's mode menu, the header's first control: the mode the active
    /// object is in, and every mode it can go to. Edit Mode was a button at
    /// the row's far end, Sculpt Mode, Vertex Paint and Weight Paint were rows
    /// of a menu titled Sculpt, and leaving Edit Mode was a button inside a
    /// chip; Blender has one menu for all of them, and so does this.
    private var modeMenu: some View {
        let current: InteractionMode = scene.mode
        return Menu {
            Button { toObjectMode() } label: {
                Label(InteractionMode.object.label,
                      systemImage: current == .object ? "checkmark" : InteractionMode.object.icon)
            }
            // Always, as Draw Mode is: from a Grease Pencil object (Draw
            // Mode) or an empty selection it goes to a mesh (`enterMeshMode`).
            // It was offered for a mesh only, so from Draw Mode there was no
            // way to Edit Mode (the user, November 27).
            if canEdit || canEditPoints || session.usesRealBlender {
                Button { if posing { setEditing(true) } else { enterMeshMode(.edit) } } label: {
                    Label(InteractionMode.edit.label,
                          systemImage: current == .edit && !posing ? "checkmark" : InteractionMode.edit.icon)
                }
            }
            // Pose Mode, Blender's row for an armature.
            if activeIsArmature, session.usesRealBlender {
                Button { if !posing { enterPoseMode() } } label: {
                    Label("Pose Mode", systemImage: posing ? "checkmark" : "figure.walk")
                }
            }
            // Draw Mode, always (`drawMode`): Blender lists it only for a
            // Grease Pencil object; here it makes one when needed.
            if session.usesRealBlender {
                Button { if current != .drawGreasePencil { drawMode() } } label: {
                    Label(InteractionMode.drawGreasePencil.label,
                          systemImage: current == .drawGreasePencil ? "checkmark" : InteractionMode.drawGreasePencil.icon)
                }
            }
            // Sculpt Mode is offered; the paint modes are not (`InteractionMode.isOffered`).
            if canEdit || session.usesRealBlender, InteractionMode.sculpt.isOffered {
                Button { enterMeshMode(.sculpt) } label: {
                    Label(InteractionMode.sculpt.label,
                          systemImage: current.isSculptMode ? "checkmark" : InteractionMode.sculpt.icon)
                }
            }
            if canEdit {
                // Blender's own Vertex Paint and Weight Paint, with its module.
                if session.usesRealBlender {
                    ForEach(PaintModeBpy.modes.filter(\.isOffered), id: \.self) { mode in
                        Button { if current != mode { enterPaintMode(mode) } } label: {
                            Label(mode.label, systemImage: current == mode ? "checkmark" : mode.icon)
                        }
                    }
                }
                // Texture Paint is the app's own: its brushes paint the image
                // in Swift and keep the stroke in Blender.
                if InteractionMode.texturePaint.isOffered {
                    Button { if current != .texturePaint { choose(.paintDraw) } } label: {
                        Label(InteractionMode.texturePaint.label,
                              systemImage: current == .texturePaint ? "checkmark" : InteractionMode.texturePaint.icon)
                    }
                }
            }
        } label: {
            menuLabel(posing ? "Pose Mode" : current.label, icon: posing ? "figure.walk" : current.icon,
                      active: current != .object)
        }
        // Never greyed out: with nothing active it was disabled whole, so
        // after a tap on empty space no mode could be picked (build 59).
    }

    /// The mode menu's Object Mode: out of Edit Mode as its Tab does, out of
    /// a sculpt or paint mode as picking a tool that needs none does
    /// (`ActiveTool.mode(whenChosenFrom:)`).
    private func toObjectMode() {
        if editing { setEditing(false) }
        else if scene.mode == .drawGreasePencil { leaveDrawMode() }
        else if scene.mode == .sculptGreasePencil { leaveGreasePencilSculpt() }
        else if scene.mode == .sculptCurves { leaveCurvesSculpt() }
        else if scene.mode != .object { choose(.select) }
    }

    /// The mode menu's and Ctrl+Tab's Draw Mode. Blender lists Draw Mode
    /// only while a Grease Pencil object is active, and this menu was disabled
    /// with nothing active: on the iPad the mode was nowhere to pick (the user,
    /// November 9, on build 59: "the mode is not avaliable to select"). So it
    /// is always offered, and with anything else active — or nothing — a
    /// Blank Grease Pencil is added at the 3D cursor first (Add ▸ Grease
    /// Pencil ▸ Blank, its own undo step) and Draw Mode entered on it, as
    /// Blender's 2D Animation file starts in Draw Mode on a blank object.
    /// Strokes land on the View drawing plane (5.x's default), so the new
    /// object can be drawn on from wherever the view is.
    private func drawMode() {
        guard let bridge, session.usesRealBlender, scene.mode != .drawGreasePencil else { return }
        if scene.active?.isGreasePencil != true {
            if editing { setEditing(false) } else if scene.mode != .object { toObjectMode() }
            guard scene.mode == .object else { return }
            // Back to the Grease Pencil object the scene already has — the
            // selected one, or the first — before another is added: coming
            // back from Edit Mode or Sculpt Mode added one each time.
            let pencils = scene.objects.filter { $0.isGreasePencil && $0.visible }
            if let pencil = pencils.first(where: { scene.selection.contains($0.id) }) ?? pencils.first {
                bridge.run(Bpy.select(pencil.name), undo: "Select")
                guard scene.active?.name == pencil.name else { return }
            } else {
                let added = bridge.add(.greasePencil(.blank), at: scene.cursor, view: camera)
                guard added.succeeded, scene.active?.isGreasePencil == true else { return }
            }
        }
        enterDrawMode()
    }

    /// Blender's Draw Mode for the active Grease Pencil object, as its mode
    /// menu enters it: one step, "Strokes Paint Mode Toggle". The mirror then
    /// reports the mode, and the toolbar is Draw Mode's (Draw, Erase).
    private func enterDrawMode() {
        guard scene.active?.isGreasePencil == true, let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.drawGreasePencil.label, held)
            return
        }
        bridge.run(GreasePencilBpy.enter, undo: GreasePencilBpy.modeUndo)
        guard scene.mode == .drawGreasePencil else { return }
        scene.greasePencilDraw = bridge.greasePencilState()
        tool = .gpDraw
    }

    /// The toolbar's Mask and Draw Face Sets: Blender's brush of that name,
    /// with the Brush tool in hand.
    private func sculptBrush(_ name: String) {
        guard let bridge, !session.isRunning, session.gestureHold == nil else { return }
        bridge.run(SculptBpy.activate(name))
        scene.sculptBlender = bridge.sculptState()
        tool = .sculptDraw
    }

    /// The mode menu's Edit Mode and Sculpt Mode from anywhere. With a mesh
    /// active it is Blender's switch. With anything else active — in Draw
    /// Mode it is the Grease Pencil object — the mode in hand is left first
    /// and a mesh made active: the selected one, or the first there is, as
    /// Draw Mode adds an object to draw on when there is none.
    private func enterMeshMode(_ mode: InteractionMode) {
        guard let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport(mode.label, held)
            return
        }
        // A Grease Pencil object has a Sculpt Mode of its own, as Blender's
        // mode menu lists for it; its Edit Mode is its strokes' points.
        if mode == .sculpt, activeIsGreasePencil, session.usesRealBlender {
            enterGreasePencilSculpt()
            return
        }
        // So has hair, which has no Edit Mode here: Blender's switch says so
        // (`Bpy.needsEditable`), and no mesh is looked for in its place.
        if activeIsHair {
            if mode == .sculpt { enterCurvesSculpt() } else { setEditing(true) }
            return
        }
        if scene.mode == .sculptGreasePencil {
            leaveGreasePencilSculpt()
            guard scene.mode != .sculptGreasePencil else { return }
        }
        if scene.active?.hasEditMode != true, !(mode == .edit && canEditPoints) {
            toObjectMode()
            guard scene.mode == .object else { return }
            let meshes = scene.objects.filter { $0.hasEditMode && $0.visible }
            guard let mesh = meshes.first(where: { scene.selection.contains($0.id) }) ?? meshes.first else {
                bridge.showReport(mode.label, "\(mode.label) works on a mesh, and the scene has none to switch to.")
                return
            }
            bridge.run(Bpy.select(mesh.name), undo: "Select")
            guard scene.active?.name == mesh.name else { return }
        }
        if mode == .edit {
            if scene.mode == .drawGreasePencil { leaveDrawMode() }
            if !editing { setEditing(true) }
        } else if scene.mode != .sculpt {
            if scene.mode == .drawGreasePencil { leaveDrawMode() }
            choose(.sculptDraw)
        }
    }

    /// Sculpt Mode on the active Grease Pencil object (`SCULPT_GREASE_PENCIL`):
    /// Blender's switch, one undo step, then its Brush tool in hand.
    private func enterGreasePencilSculpt() {
        guard let bridge, session.usesRealBlender, scene.mode != .sculptGreasePencil else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.sculptGreasePencil.label, held)
            return
        }
        bridge.run(GreasePencilSculptBpy.enter, undo: GreasePencilSculptBpy.modeUndo)
        guard scene.mode == .sculptGreasePencil else { return }
        scene.greasePencilSculpt = bridge.greasePencilSculptState()
        // A file's first visit to the mode has no brush yet: Blender's
        // default for it is Smooth, the first of the Essentials.
        if scene.greasePencilSculpt?.brush == nil, let first = scene.greasePencilSculpt?.brushes?.first {
            bridge.run(GreasePencilSculptBpy.activate(first))
            scene.greasePencilSculpt = bridge.greasePencilSculptState()
        }
        tool = .gpSculpt
    }

    private func leaveGreasePencilSculpt() {
        guard let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.object.label, held)
            return
        }
        bridge.run(GreasePencilSculptBpy.leave, undo: GreasePencilSculptBpy.modeUndo)
        if scene.mode != .sculptGreasePencil { tool = .select }
    }

    /// Sculpt Mode on the active hair (`SCULPT_CURVES`): Blender's switch, one
    /// undo step, then the tool Blender has in hand for it.
    private func enterCurvesSculpt() {
        guard let bridge, session.usesRealBlender, scene.mode != .sculptCurves else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.sculptCurves.label, held)
            return
        }
        bridge.run(CurvesSculptBpy.enter, undo: CurvesSculptBpy.modeUndo)
        guard scene.mode == .sculptCurves else { return }
        readCurvesSculpt()
    }

    private func leaveCurvesSculpt() {
        guard let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.object.label, held)
            return
        }
        bridge.run(CurvesSculptBpy.leave, undo: CurvesSculptBpy.modeUndo)
        if scene.mode != .sculptCurves { tool = .select }
    }

    private func leaveDrawMode() {
        guard let bridge else { return }
        if let held = session.gestureHold {
            bridge.showReport(InteractionMode.object.label, held)
            return
        }
        bridge.run(GreasePencilBpy.leave, undo: GreasePencilBpy.modeUndo)
        if scene.mode != .drawGreasePencil { tool = .select }
    }

    /// A scene saved in a mode the app does not offer (`InteractionMode.isOffered`)
    /// — a file left in Sculpt Mode — or a script that went into one: back
    /// to Object Mode, as the mode menu's Object Mode does, once nothing is
    /// running and no stroke is down.
    private func leaveHiddenMode() {
        guard !scene.mode.isOffered, !session.isRunning, session.gestureHold == nil,
              scene.active != nil else { return }
        toObjectMode()
    }

    /// Blender's toolbar, down the 3D View's left edge: the select tools,
    /// Cursor, Move, Rotate, Scale and Measure, and in a mesh's Edit Mode the
    /// tools and actions a mesh edit is mostly made of — Extrude, Inset,
    /// Bevel, Subdivide, Loop Cut and Knife (the rest are in the Mesh menu).
    /// Each is an icon with its name under it, 56 points square: a finger's
    /// size, where the header's buttons were 36 points tall. It scrolls when a
    /// short window cannot fit it.
    private var toolShelf: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                if scene.mode == .drawGreasePencil {
                    // Blender's Draw Mode toolbar: Cursor, then Draw and Erase.
                    ForEach([ActiveTool.cursor, .gpDraw, .gpErase, .gpLine, .gpBox, .gpCircle], id: \.self) { item in
                        Button { choose(item) } label: {
                            shelfItem(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item)
                        }
                        .accessibilityLabel(item.label)
                    }
                } else if scene.mode == .sculptGreasePencil {
                    // Blender's toolbar there: Cursor and the Brush tool,
                    // whose brushes are in the header's menu.
                    ForEach([ActiveTool.cursor, .gpSculpt], id: \.self) { item in
                        Button { tool = item } label: {
                            shelfItem(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item)
                        }
                        .accessibilityLabel(item.label)
                    }
                } else if sculptingHair {
                    curvesSculptToolbar
                } else if sculptingInBlender {
                    // Blender's Sculpt Mode toolbar: the Brush tool (its
                    // brushes are in the shelf along the bottom of the view),
                    // Mask and Draw Face Sets, then the Box, Lasso and Line
                    // tools, Line Project and Mesh Filter.
                    sculptToolbar
                } else {
                selectToolMenu
                // Blender's toolbar order: the select tools, Cursor, the
                // transforms, then Measure (after Annotate, which is not built).
                ForEach([ActiveTool.cursor, .move, .rotate, .scale, .measure], id: \.self) { item in
                    Button { choose(item) } label: {
                        shelfItem(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item)
                    }
                    .accessibilityLabel(item.label)
                }
                }
                // Image to 3D Model, the app's own, where it can be seen
                // without opening a menu.
                if scene.mode == .object, !RegionGate.shared.hidesImageTo3D {
                    Rectangle().fill(BTheme.outline).frame(width: 36, height: 1).padding(.vertical, 4)
                    Button { panel = "Image to 3D Model" } label: {
                        shelfItem("Image to 3D", icon: "photo.artframe", active: panel == "Image to 3D Model")
                    }
                    .accessibilityLabel("Image to 3D Model")
                }
                if editing, !editingPoints {
                    Rectangle().fill(BTheme.outline).frame(width: 36, height: 1).padding(.vertical, 4)
                    ForEach([LastOperator.Mesh.extrude, .inset, .bevel, .subdivide], id: \.self) { op in
                        Button {
                            bridge?.perform(LastOperator.mesh(op, spinningAround: scene.active?.location,
                                                              symmetry: scene.active?.symmetry))
                        } label: {
                            shelfItem(op.toolLabel, icon: shelfIcon(op), blender: shelfBlenderIcon(op), active: false)
                        }
                        .accessibilityLabel(op.toolLabel)
                    }
                    // Tools, not actions: with one in hand a tap shows the
                    // ring a loop cut will cross, or adds a point to the
                    // knife's path (CutToolInput.swift).
                    ForEach([ActiveTool.loopCut, .knife], id: \.self) { item in
                        Button { choose(item) } label: {
                            shelfItem(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item)
                        }
                        .accessibilityLabel(item.label)
                    }
                }
                // Shift, Ctrl and Alt for a finger (ScreenModifiers), under
                // the tools, as Blender's iPad design keeps them in reach.
                // With a brush Ctrl turns it round and Shift smooths.
                let brushes = scene.mode.isSculptMode || paintingInBlender
                if scene.mode == .object || editing || brushes {
                    Rectangle().fill(BTheme.outline).frame(width: 36, height: 1).padding(.vertical, 4)
                    ScreenModifierKeys(strokes: brushes).helpAnchor(.modifierKeys)
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
        .frame(width: sculptingInBlender && scene.mode != .drawGreasePencil ? 98 : 64)
        .buttonStyle(.plain)
        .foregroundStyle(BTheme.text)
        .background(BTheme.header)
        .overlay(alignment: .trailing) {
            Rectangle().fill(BTheme.editorOutline).frame(width: BTheme.Metric.hairline)
        }
        .disabled(session.isRunning)
    }

    /// The toolbar's icons for the Edit Mode actions: the tools' own where
    /// Blender's toolbar has the tool.
    private func shelfIcon(_ op: LastOperator.Mesh) -> String {
        switch op {
        case .extrude: return ActiveTool.extrudeRegion.icon
        case .inset:   return ActiveTool.insetFaces.icon
        case .bevel:   return ActiveTool.bevel.icon
        default:       return "square.grid.2x2"
        }
    }

    /// The mesh in Sculpt Mode when it has too few vertices for a brush to
    /// shape: a new Plane has 4 and a Cube 8, and a brush moves the vertices
    /// a mesh has, so a stroke over one changes nothing — in Blender too,
    /// which says nothing either. Under Dynamic Topology too, until strokes
    /// have added enough: Grab and its kind add none there. Nil once the card
    /// has been closed for it.
    private var coarseSculptMesh: (name: String, vertices: Int, reached: Int?)? {
        guard sculptingInBlender, let state = scene.sculptBlender,
              let object = scene.active, coarseDismissed != object.name else { return nil }
        let drawn = object.mesh.vertices.count
        let count = state.multires == nil ? (state.vertices ?? drawn) : drawn
        if count < 500 { return (object.name, count, nil) }
        // Enough vertices to sculpt, but the last stroke's brush lay over a
        // handful: pulled far they are spikes, in Blender too.
        if let reach = scene.sculptReach, reach.object == object.name, state.dyntopo != true,
           state.multires == nil {
            return (object.name, count, reach.vertices)
        }
        return nil
    }

    /// What to do about it, one tap each: Dyntopo, or a Multires Subdivide
    /// (again and again, until there is enough to sculpt).
    private func coarseMeshCard(name: String, vertices: Int, reached: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(reached.map {
                    String(format: Translation.iface("The brush reached only %d vertices of %@. Remesh for a finer mesh, or use a larger brush."),
                           $0, name)
                } ?? String(format: Translation.iface("%@ has %d vertices. A brush moves the vertices a mesh has, so add detail before sculpting."),
                            name, vertices))
                    .font(BTheme.Font.ui(12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { coarseDismissed = name; scene.sculptReach = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .accessibilityLabel(Translation.iface("Close"))
            }
            HStack(spacing: 8) {
                // First, and the one that leaves a mesh every brush shapes
                // smoothly: Grab and its kind add no vertices under Dyntopo.
                coarseAction("Remesh", icon: "circle.grid.3x3.fill") {
                    bridge?.run(SculptBpy.remeshForSculpting, undo: SculptBpy.voxelRemeshUndo)
                }
                if scene.sculptBlender?.dyntopo != true, reached == nil {
                    coarseAction("Dyntopo", icon: "triangle.inset.filled") {
                        bridge?.run(SculptBpy.dyntopo(true), undo: SculptBpy.dyntopoUndo)
                    }
                    coarseAction("Subdivide", icon: "square.grid.3x3") {
                        bridge?.run(SculptBpy.multiresSubdivide, undo: SculptBpy.multiresSubdivideUndo)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 440)
        .background(BTheme.header.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(BTheme.outline, lineWidth: 1))
        .buttonStyle(.plain)
        .disabled(session.isRunning || session.gestureHold != nil)
    }

    private func coarseAction(_ title: String, icon: String, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            scene.sculptReach = nil
            scene.sculptBlender = bridge?.sculptState()
        } label: {
            Label(Translation.iface(title), systemImage: icon)
                .font(BTheme.Font.ui(12, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 36)
                .background(BTheme.select).foregroundStyle(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    /// Blender's Sculpt Mode toolbar, tool for tool and in its order
    /// (space_toolsystem_toolbar.py, 5.2.1): Brush, Paint, Mask, Draw Face
    /// Sets (holding the Multires Displacement brushes); the Box, Lasso, Line
    /// and Polyline tools and Line Project; Mesh Filter and Color Filter;
    /// Edit Face Set and Mask by Color; Move, Rotate and Scale. Two columns of
    /// pictures, as Blender's toolbar is once widened, so the whole of it is
    /// in view without scrolling.
    @ViewBuilder private var sculptToolbar: some View {
        let brush = scene.sculptBlender?.brush
        let brushing = !tool.isSculptTool
        let special = ["Mask", "Face Set Paint", "Erase Multires Displacement", "Smear Multires Displacement"]
        let painting = brushing && (brush.map { BrushPreviews.catalog($0) == "Paint" } ?? false)
        let faceSets = ["Face Set Paint", "Erase Multires Displacement", "Smear Multires Displacement"]
        let faceSetShown = brushing ? (faceSets.first { $0 == brush } ?? "Face Set Paint") : "Face Set Paint"
        let columns = [GridItem(.fixed(44), spacing: 2), GridItem(.fixed(44), spacing: 2)]
        VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 2) {
                Button { choose(.sculptDraw); if painting || special.contains(brush ?? "") { sculptBrush("Draw") } } label: {
                    toolCell("Brush", icon: "paintbrush.pointed", blender: "brush.sculpt",
                             active: brushing && !painting && !special.contains(brush ?? ""))
                }
                Button { sculptBrush("Paint Hard") } label: {
                    toolCell("Paint", icon: "paintbrush", blender: "brush.sculpt.paint", active: painting)
                }
                Button { sculptBrush("Mask") } label: {
                    toolCell("Mask", icon: "circle.lefthalf.filled", blender: "brush.sculpt.mask", active: brushing && brush == "Mask")
                }
                Menu {
                    Button { sculptBrush("Face Set Paint") } label: { ToolMenuLabel(title: Translation.iface("Draw Face Sets"), blender: "brush.sculpt.draw_face_sets", symbol: "square.grid.2x2") }
                    Button { sculptBrush("Erase Multires Displacement") } label: { ToolMenuLabel(title: Translation.iface("Multires Displacement Eraser"), blender: "brush.sculpt.displacement_eraser", symbol: "eraser") }
                    Button { sculptBrush("Smear Multires Displacement") } label: { ToolMenuLabel(title: Translation.iface("Multires Displacement Smear"), blender: "brush.sculpt.displacement_smear", symbol: "hand.draw") }
                } label: {
                    toolCell(faceSetShown == "Face Set Paint" ? "Draw Face Sets"
                                 : faceSetShown == "Erase Multires Displacement" ? "Multires Displacement Eraser"
                                 : "Multires Displacement Smear",
                             icon: faceSetShown == "Face Set Paint" ? "square.grid.2x2"
                                 : faceSetShown == "Erase Multires Displacement" ? "eraser" : "hand.draw",
                             blender: faceSetShown == "Face Set Paint" ? "brush.sculpt.draw_face_sets"
                                 : faceSetShown == "Erase Multires Displacement" ? "brush.sculpt.displacement_eraser"
                                 : "brush.sculpt.displacement_smear",
                             active: brushing && faceSets.contains(brush ?? ""), more: true)
                } primaryAction: {
                    sculptBrush(faceSetShown)
                }
            }
            toolbarRule
            LazyVGrid(columns: columns, spacing: 2) {
                // Blender's tool groups: a button is the member last used,
                // and holding it lists the Box, Lasso, Line and Polyline of
                // its kind, as holding Blender's does.
                ForEach(ActiveTool.sculptGestureGroups, id: \.first) { group in
                    let shown = group.first { $0 == tool } ?? sculptGroupPick[group[0]] ?? group[0]
                    Menu {
                        ForEach(group, id: \.self) { item in
                            Button { choose(item) } label: {
                                ToolMenuLabel(title: Translation.iface(item.label), blender: item.blenderIcon, symbol: item.icon)
                            }
                        }
                    } label: {
                        toolCell(shown.label, icon: shown.icon, blender: shown.blenderIcon, active: tool == shown, more: true)
                    } primaryAction: {
                        choose(shown)
                    }
                }
                toolButton(.lineProject)
            }
            toolbarRule
            LazyVGrid(columns: columns, spacing: 2) {
                toolButton(.meshFilter)
                toolButton(.clothFilter)
                toolButton(.colorFilter)
            }
            toolbarRule
            LazyVGrid(columns: columns, spacing: 2) {
                toolButton(.faceSetEdit)
                toolButton(.maskByColor)
            }
            toolbarRule
            LazyVGrid(columns: columns, spacing: 2) {
                toolButton(.sculptMove)
                toolButton(.sculptRotate)
                toolButton(.sculptScale)
                toolButton(.sculptTransformTool)
            }
            toolbarRule
            LazyVGrid(columns: columns, spacing: 2) {
                toolButton(.annotate)
                toolButton(.annotateLine)
                toolButton(.annotatePolygon)
                toolButton(.annotateEraser)
            }
        }
    }

    /// Blender's toolbar in hair's Sculpt Mode: Brush, Selection Paint,
    /// Density, Add and Delete, then Annotate, one button for its four tools
    /// that shows the one last used and lists them all when held.
    @ViewBuilder private var curvesSculptToolbar: some View {
        let groups = ActiveTool.groups(for: .sculptCurves)
        ForEach(groups[0], id: \.self) { item in
            Button { choose(item) } label: {
                shelfItem(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item)
            }
            .accessibilityLabel(Translation.iface(item.label))
            .accessibilityAddTraits(tool == item ? .isSelected : [])
        }
        Rectangle().fill(BTheme.outline).frame(width: 36, height: 1).padding(.vertical, 4)
        let shown = groups[1].first { $0 == tool } ?? sculptGroupPick[.annotate] ?? .annotate
        Menu {
            ForEach(groups[1], id: \.self) { item in
                Button { choose(item) } label: {
                    ToolMenuLabel(title: Translation.iface(item.label), blender: item.blenderIcon, symbol: item.icon)
                }
            }
        } label: {
            shelfItem(shown.label, icon: shown.icon, blender: shown.blenderIcon, active: tool == shown)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 5)).rotationEffect(.degrees(-45))
                        .foregroundStyle(tool == shown ? Color.white : BTheme.textDim).padding(4)
                }
        } primaryAction: {
            choose(shown)
        }
        .accessibilityLabel(Translation.iface(shown.label))
    }

    private var toolbarRule: some View {
        Rectangle().fill(BTheme.outline).frame(width: 72, height: 1).padding(.vertical, 5)
    }

    private func toolButton(_ item: ActiveTool) -> some View {
        Button { choose(item) } label: { toolCell(item.label, icon: item.icon, blender: item.blenderIcon, active: tool == item) }
    }

    /// One tool of the two-column toolbar: its picture, 44 points square, with
    /// Blender's corner mark when holding it lists more tools. Its name is in
    /// the tool settings row once it is in hand, and under a pointer.
    private func toolCell(_ title: String, icon: String, blender: String? = nil,
                          active: Bool, more: Bool = false) -> some View {
        ToolIcon(blender: blender, symbol: icon, side: 34, tint: active ? Color.white : BTheme.text)
            .frame(width: 44, height: 44)
            .background(active ? BTheme.select : BTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) {
                if more {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 5)).rotationEffect(.degrees(-45))
                        .foregroundStyle(active ? Color.white : BTheme.textDim).padding(4)
                }
            }
            .contentShape(Rectangle())
            .accessibilityLabel(Translation.iface(title))
            .help(Translation.iface(title))
    }

    /// Blender's picture for a mesh action of the toolbar, where it has one.
    private func shelfBlenderIcon(_ op: LastOperator.Mesh) -> String? {
        switch op {
        case .extrude: return ActiveTool.extrudeRegion.blenderIcon
        case .inset:   return ActiveTool.insetFaces.blenderIcon
        case .bevel:   return ActiveTool.bevel.blenderIcon
        default:       return nil
        }
    }

    private func shelfItem(_ title: String, icon: String, blender: String? = nil, active: Bool) -> some View {
        VStack(spacing: 1) {
            ToolIcon(blender: blender, symbol: icon, side: 28, tint: active ? Color.white : BTheme.text)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2).multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(active ? Color.white : BTheme.text)
        .frame(width: 56, height: 56)
        .background(active ? BTheme.select : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    /// The Outliner over the Properties editor, as Blender's default layout
    /// has them beside the 3D View; side by side under it when the window is
    /// taller than wide. The header's button (`editorsToggle`) shows and hides
    /// them, and More ▸ Properties shows them.
    private func editorsDock(wide: Bool, height: CGFloat) -> some View {
        let layout = wide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            NavigationStack {
                OutlinerView(scene: scene, session: session, bridge: bridge)
                    .toolbar(.hidden, for: .navigationBar)
            }
            .helpAnchor(.outliner)
            // The Outliner's share of the column, which the line under it
            // drags (`outlinerShare`); beside the Properties editor when the
            // dock is under the view, 320 points wide.
            .frame(width: wide ? nil : 320,
                   height: wide ? min(max(height * outlinerShare, 120), max(height - 220, 120)) : nil)
            BEditorDivider(wide ? .horizontal : .vertical)
                .overlay {
                    // A finger's strip on the hairline, wider than it looks.
                    if wide {
                        Color.clear
                            .frame(height: 24)
                            .contentShape(Rectangle())
                            // In the window's coordinates: the strip moves
                            // with the line it drags, and in its own the
                            // translation was measured from a moving origin,
                            // so the line shook and fell behind the finger.
                            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                                .onChanged { drag in
                                    // From the height it is drawn at, which
                                    // the limits may hold away from the share.
                                    let drawn = min(max(height * outlinerShare, 120), max(height - 220, 120))
                                    let start = outlinerShareAtDrag ?? drawn / max(height, 1)
                                    if outlinerShareAtDrag == nil { outlinerShareAtDrag = start }
                                    outlinerShare = min(max(start + drag.translation.height / max(height, 1), 0.15), 0.8)
                                }
                                .onEnded { _ in outlinerShareAtDrag = nil })
                            .hoverEffect(.highlight)
                            .accessibilityLabel("Resize the Outliner")
                    }
                }
            NavigationStack {
                propertiesEditor
                    .toolbar(.hidden, for: .navigationBar)
            }
            .helpAnchor(.properties)
        }
        .background(BTheme.properties)
        .overlay(alignment: wide ? .leading : .top) {
            BEditorDivider(wide ? .vertical : .horizontal)
        }
    }

    /// Blender's region arrow: the small tab on the 3D View's right edge that
    /// a hidden Sidebar leaves, which opens it. The Sidebar was only in More
    /// and behind N, a key an iPad without a keyboard does not have.
    private var sidebarEdgeTab: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10, style: .continuous)
        return Button { showsSidebar = true } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(BTheme.text)
                .frame(width: 24, height: 60)
                .background(BTheme.header.opacity(0.92), in: shape)
                .overlay(shape.strokeBorder(BTheme.outline, lineWidth: 1))
                // A finger's width, though the tab is drawn narrow.
                .frame(width: 44, height: 60, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Sidebar")
        .help("Sidebar (N)")
        .helpAnchor(.sidebarTab)
    }

    /// Shows or hides the Outliner and the Properties editor.
    private var editorsToggle: some View {
        Button { showsEditors.toggle() } label: {
            settingLabel(icon: "sidebar.right", active: showsEditors, chevron: false)
        }
        .accessibilityLabel("Outliner and Properties")
        .accessibilityValue(showsEditors ? "Shown" : "Hidden")
    }

    /// Shows `name`'s panel: the Outliner and Properties in the dock, any
    /// other (Render, Tool Settings, …) as a sheet.
    private func show(_ name: String) {
        if name == "Outliner" || name == "Properties" { showsEditors = true } else { panel = name }
    }

    /// The Render panel, opened for one of Blender's Render menu rows (F12,
    /// Ctrl+F12, F11, Ctrl+F11). An open panel answers the row itself.
    private func openRender(_ action: RenderPanelAction) {
        guard panel != "Render" else { return }
        renderOpening = action
        show("Render")
    }

    /// A header setting drawn as Blender draws it, an icon: 44 points.
    private func settingLabel(icon: String, active: Bool = false, chevron: Bool = true) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .opacity(0.55)
            }
        }
        .foregroundStyle(active ? Color.white : BTheme.text)
        .frame(minWidth: 44, minHeight: 44)
        .background(active ? BTheme.select : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    /// Edit Mode on a curve or a lattice: Blender's Select rows for its
    /// points, then its Curve menu (`VIEW3D_MT_edit_curve`, with the control
    /// point and segment rows) or its Lattice menu (`VIEW3D_MT_edit_lattice`).
    /// Each row is Blender's operator through the bridge, and a CANCELLED is
    /// said in words rather than read as done.
    /// One Pose menu row: Blender's operator, its failure said in a report.
    private func poseButton(_ row: PointsBpy.PoseRow) -> some View {
        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
    }

    /// The active armature's settings as Blender holds them.
    private var activeArmature: ArmatureSettings? {
        if case .armature(let settings)? = scene.active?.dataSettings { return settings }
        return nil
    }

    /// One of Blender's armature options, ticked when on (`use_mirror_x`,
    /// `pose.use_mirror_x`, `pose.use_auto_ik`).
    @ViewBuilder private func armatureOption(_ label: String, _ property: String) -> some View {
        if let name = scene.active?.name, let on = activeArmature?.options[property] {
            Button {
                bridge?.run(PointsBpy.setArmatureOption(property, to: !on, object: name), undo: label)
            } label: {
                if on { Label(label, systemImage: "checkmark") } else { Text(label) }
            }
        }
    }

    private func poseRows(_ rows: [PointsBpy.PoseRow]) -> some View {
        ForEach(rows, id: \.label) { poseButton($0) }
    }

    @ViewBuilder private var pointsMenus: some View {
        Menu {
            Button("All") { bridge?.run(selectAllCommand("SELECT"), undo: SelectMenu.selectAllUndo) }
            Button("None") { bridge?.run(selectAllCommand("DESELECT"), undo: SelectMenu.selectAllUndo) }
            Button("Invert") { bridge?.run(selectAllCommand("INVERT"), undo: SelectMenu.selectAllUndo) }
            if activeIsArmature {
                ForEach(Array(PointsBpy.boneSelectRows(posing: posing).enumerated()), id: \.offset) { _, group in
                    Divider()
                    ForEach(group, id: \.label) { row in
                        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                    }
                }
                Divider()
                Menu(posing ? "Grouped" : "Similar") {
                    ForEach(PointsBpy.boneSelectSimilar(posing: posing), id: \.label) { row in
                        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                    }
                }
            }
            if activeIsGreasePencil {
                Divider()
                ForEach(PointsBpy.strokeSelectRows, id: \.label) { row in
                    Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                }
            }
            if !activeIsArmature, !activeIsGreasePencil, !activeIsLattice {
                // Blender's curve Select menu (`VIEW3D_MT_select_edit_curve`).
                Divider()
                let rows = PointsBpy.curveSelectRows
                ForEach(rows.indices, id: \.self) { i in
                    if let row = rows[i] {
                        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                    } else {
                        Divider()
                    }
                }
                Menu("Select Similar") {
                    ForEach(PointsBpy.curveSelectSimilar, id: \.label) { row in
                        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                    }
                }
                Divider()
                ForEach(PointsBpy.curveSelectEnds, id: \.label) { row in
                    Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                }
            }
            Divider()
            Text(activeIsArmature ? "Tap a bone, or one of its ends. Shift adds."
                 : activeIsGreasePencil ? "Tap a point of a stroke. Shift adds."
                 : "Tap a point; a knot takes its handles. Shift adds.")
        } label: { menuLabel("Select", icon: "selection.pin.in.out") }
        if activeIsArmature, posing {
            Menu {
                Menu("Clear Transform") {
                    ForEach(PointsBpy.poseClears, id: \.label) { row in
                        Button(row.label) { bridge?.run(row.python, undo: row.undo) }
                    }
                    Divider()
                    poseButton(PointsBpy.poseResetUnkeyed)
                }
                Menu("Apply") { poseRows(PointsBpy.poseApply) }
                Divider()
                Menu("Insert Keyframe") {
                    ForEach(PointsBpy.poseKeyKinds, id: \.self) { kind in
                        Button(kind == "LocRotScale" ? "Location, Rotation & Scale" : kind) {
                            bridge?.run(PointsBpy.poseInsertKeyframe(kind), undo: "Insert Keyframe")
                        }
                    }
                }
                Menu("In-Betweens") {
                    ForEach(LastOperator.PoseSlide.allCases, id: \.self) { slide in
                        Button(slide.label) { bridge?.perform(.poseSlide(slide)) }
                    }
                }
                Menu("Propagate") { poseRows(PointsBpy.posePropagate) }
                Divider()
                poseRows(PointsBpy.poseCopyPaste)
                Divider()
                Menu("Inverse Kinematics") { poseRows(PointsBpy.poseIK) }
                Menu("Constraints") { poseRows(PointsBpy.poseConstraints) }
                Divider()
                Menu("Names") { poseRows(PointsBpy.poseNames) }
                poseButton(PointsBpy.poseFlipQuats)
                Divider()
                ForEach(Bpy.ShowHide.allCases, id: \.self) { what in
                    Button(what.label(editing: true)) { showHide(what) }
                }
                // Blender's Pose Options, in the header's right corner there.
                Divider()
                armatureOption("Auto IK", "pose.use_auto_ik")
                armatureOption("X-Axis Mirror", "pose.use_mirror_x")
            } label: { menuLabel("Pose", icon: "figure.walk") }
        } else if activeIsArmature {
            Menu {
                Menu("Bone Roll") {
                    Menu("Recalculate Roll") {
                        ForEach(Array(PointsBpy.boneRollTypes.enumerated()), id: \.offset) { index, group in
                            if index > 0 { Divider() }
                            ForEach(group, id: \.identifier) { type in
                                Button(type.label) { runPoints(PointsBpy.recalculateRoll(type.identifier, label: type.label)) }
                            }
                        }
                    }
                    Button(PointsBpy.clearRoll.label) { runPoints(PointsBpy.clearRoll) }
                }
                Divider()
                Button(PointsBpy.extrudeBone.label) { runPoints(PointsBpy.extrudeBone) }
                Button(PointsBpy.duplicateBones.label) { runPoints(PointsBpy.duplicateBones) }
                Button(PointsBpy.fillBones.label) { runPoints(PointsBpy.fillBones) }
                Divider()
                Button(PointsBpy.splitBones.label) { runPoints(PointsBpy.splitBones) }
                Button(PointsBpy.separateBones.label) { runPoints(PointsBpy.separateBones) }
                Divider()
                Menu("Subdivide") {
                    ForEach(1...4, id: \.self) { cuts in
                        Button(PointsBpy.subdivideBones(cuts: cuts).label) {
                            runPoints(PointsBpy.subdivideBones(cuts: cuts))
                        }
                    }
                }
                Button(PointsBpy.switchBoneDirection.label) { runPoints(PointsBpy.switchBoneDirection) }
                Button(PointsBpy.symmetrizeBones.label) { runPoints(PointsBpy.symmetrizeBones) }
                Menu("Names") {
                    ForEach(PointsBpy.autoNameAxes, id: \.identifier) { axis in
                        Button(axis.label) { runPoints(PointsBpy.autoName(axis.identifier, label: axis.label)) }
                    }
                    Button(PointsBpy.flipBoneNames.label) { runPoints(PointsBpy.flipBoneNames) }
                }
                Divider()
                Menu("Parent") {
                    Menu("Make") {
                        Button(PointsBpy.boneParent(connected: true).label) {
                            runPoints(PointsBpy.boneParent(connected: true))
                        }
                        Button(PointsBpy.boneParent(connected: false).label) {
                            runPoints(PointsBpy.boneParent(connected: false))
                        }
                    }
                    Menu("Clear") {
                        Button(PointsBpy.boneParentClear(disconnect: false).label) {
                            runPoints(PointsBpy.boneParentClear(disconnect: false))
                        }
                        Button(PointsBpy.boneParentClear(disconnect: true).label) {
                            runPoints(PointsBpy.boneParentClear(disconnect: true))
                        }
                    }
                }
                Divider()
                Menu("Delete") {
                    Button(PointsBpy.deleteBones.label) { runPoints(PointsBpy.deleteBones) }
                    Button(PointsBpy.dissolveBones.label) { runPoints(PointsBpy.dissolveBones) }
                }
                Divider()
                ForEach(Bpy.ShowHide.allCases, id: \.self) { what in
                    Button(what.label(editing: true)) { showHide(what) }
                }
                // Blender's Armature Options, in the header's right corner there.
                Divider()
                armatureOption("X-Axis Mirror", "use_mirror_x")
            } label: { menuLabel("Armature", icon: ObjectAddition.armature.icon) }
            Menu {
                Button(PointsBpy.addBone.label) { runPoints(PointsBpy.addBone) }
            } label: { menuLabel("Add", icon: "plus") }
        } else if activeIsGreasePencil {
            // Blender's Stroke and Point menus (`VIEW3D_MT_edit_greasepencil_stroke`,
            // `VIEW3D_MT_edit_greasepencil_point`), the rows that need no pointer.
            Menu {
                Menu("Subdivide") {
                    ForEach(1...4, id: \.self) { cuts in
                        Button(PointsBpy.strokeSubdivide(cuts: cuts).label) {
                            runPoints(PointsBpy.strokeSubdivide(cuts: cuts))
                        }
                    }
                }
                Button(PointsBpy.strokeSimplify.label) { runPoints(PointsBpy.strokeSimplify) }
                Divider()
                Button(PointsBpy.strokeJoin.label) { runPoints(PointsBpy.strokeJoin) }
                Divider()
                Button(PointsBpy.strokeClose.label) { runPoints(PointsBpy.strokeClose) }
                Button(PointsBpy.strokeToggleCyclic.label) { runPoints(PointsBpy.strokeToggleCyclic) }
                Button(PointsBpy.strokeSwitchDirection.label) { runPoints(PointsBpy.strokeSwitchDirection) }
                Divider()
                pencilRows(PointsBpy.pencilStrokeRows)
            } label: { menuLabel("Stroke", icon: "scribble") }
            Menu {
                // Extrude in place, as E does before the mouse moves: the
                // new points are selected and the Move tool takes them.
                Button(PointsBpy.strokeExtrude.label) { runPoints(PointsBpy.strokeExtrude) }
                Divider()
                Button(PointsBpy.strokeSmooth.label) { runPoints(PointsBpy.strokeSmooth) }
                Divider()
                pencilRows(PointsBpy.pencilPointRows)
            } label: { menuLabel("Point", icon: "smallcircle.filled.circle") }
            Menu {
                pencilRows(Array(PointsBpy.pencilMenuRows.prefix(2)))
                Button(PointsBpy.strokeDuplicate.label) { runPoints(PointsBpy.strokeDuplicate) }
                Divider()
                pencilRows(Array(PointsBpy.pencilMenuRows.dropFirst(2)))
                Divider()
                Button(PointsBpy.strokeDelete.label) { runPoints(PointsBpy.strokeDelete) }
                Button(PointsBpy.strokeDissolve.label) { runPoints(PointsBpy.strokeDissolve) }
            } label: { menuLabel("Grease Pencil", icon: InteractionMode.drawGreasePencil.icon) }
        } else if activeIsLattice {
            Menu {
                Button(PointsBpy.makeRegular.label) { runPoints(PointsBpy.makeRegular) }
                Menu("Flip (Distortion Free)") {
                    ForEach(["U", "V", "W"], id: \.self) { axis in
                        Button(PointsBpy.flip(axis).label) { runPoints(PointsBpy.flip(axis)) }
                    }
                }
                Divider()
                Text("Resolution U, V and W are in the Data tab")
            } label: { menuLabel("Lattice", icon: "grid") }
        } else {
            Menu {
                Button(PointsBpy.extrude.label) { runPoints(PointsBpy.extrude) }
                Menu("Subdivide") {
                    ForEach(1...4, id: \.self) { cuts in
                        Button(PointsBpy.subdivide(cuts: cuts).label) { runPoints(PointsBpy.subdivide(cuts: cuts)) }
                    }
                }
                Menu("Delete") {
                    Button(PointsBpy.delete(segments: false).label) { runPoints(PointsBpy.delete(segments: false)) }
                    Button(PointsBpy.delete(segments: true).label) { runPoints(PointsBpy.delete(segments: true)) }
                    Divider()
                    Button(PointsBpy.curveDissolve.label) { runPoints(PointsBpy.curveDissolve) }
                }
                Button(PointsBpy.curveSplit.label) { runPoints(PointsBpy.curveSplit) }
                Button(PointsBpy.curveSeparate.label) { runPoints(PointsBpy.curveSeparate) }
                Menu("Clean Up") {
                    Menu("Decimate Curve") {
                        ForEach([0.75, 0.5, 0.25], id: \.self) { ratio in
                            Button(PointsBpy.decimate(ratio: ratio).label) { runPoints(PointsBpy.decimate(ratio: ratio)) }
                        }
                    }
                }
                Divider()
                Menu("Transform") {
                    Button("Radius") { bridge?.perform(.curveRadius()) }
                }
                Menu("Control Points") {
                    Button("Tilt") { bridge?.perform(.curveTilt()) }
                    let rows = PointsBpy.curveControlPointRows
                    ForEach(rows.indices, id: \.self) { i in
                        if let row = rows[i] {
                            Button(row.label) { runPoints(row) }
                        } else {
                            Divider()
                        }
                    }
                }
                Menu("Set Spline Type") {
                    ForEach(PointsBpy.splineTypes, id: \.identifier) { type in
                        Button(type.label) { runPoints(PointsBpy.splineType(type.identifier, type.label)) }
                    }
                }
                Menu("Set Handle Type") {
                    ForEach(PointsBpy.handleTypes, id: \.identifier) { type in
                        Button(type.label) { runPoints(PointsBpy.handleType(type.identifier)) }
                    }
                }
                Button(PointsBpy.toggleCyclic.label) { runPoints(PointsBpy.toggleCyclic) }
                Button(PointsBpy.switchDirection.label) { runPoints(PointsBpy.switchDirection) }
                Divider()
                ForEach(Bpy.ShowHide.allCases, id: \.self) { what in
                    Button(what.label(editing: true)) { showHide(what) }
                }
            } label: { menuLabel("Curve", icon: ObjectAddition.CurveKind.bezier.icon) }
        }
    }

    /// Vertex, edge or face — Blender's three header buttons in edit mode, and
    /// its 1, 2 and 3. A tap picks whichever of the three this says.
    private var selectModeControl: some View {
        HStack(spacing: 2) {
            ForEach(MeshSelectMode.allCases) { mode in
                Button { setSelectMode(mode) } label: {
                    Image(systemName: mode.icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(scene.selectMode == mode ? Color.white : BTheme.text)
                        .frame(width: 44, height: 40)
                        .background(scene.selectMode == mode ? BTheme.select : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                // Blender's Mesh Select Mode rows.
                .accessibilityLabel(mode.label)
            }
        }
        .padding(2)
        .background(BTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// The toolbar's first button: Blender's four select tools under one,
    /// as its toolbar keeps them under one button — a tap, and the three
    /// drags that select more than one thing at a time (a box, a painted
    /// circle, a lasso). All, None and Invert are in the Select menu, where
    /// Blender has them.
    private var selectToolMenu: some View {
        Menu {
            // Blender's toolbar names: Tweak, Select Box, Select Circle,
            // Select Lasso (5.2.1, tests/names/reference).
            ForEach([ActiveTool.select, .boxSelect, .circleSelect, .lassoSelect], id: \.self) { t in
                Button { choose(t) } label: {
                    Label(t.label, systemImage: tool == t ? "checkmark" : t.icon)
                }
            }
            // The tool's mode, Blender's header buttons: Circle has three.
            if tool.isRegionSelect {
                let circle = tool == .circleSelect
                let current = regionAction.forRegion(circle: circle)
                Menu("Mode: \(current.label)") {
                    ForEach(SelectAction.regionModes(circle: circle)) { mode in
                        Button { regionAction = mode } label: {
                            Label(mode.label, systemImage: current == mode ? "checkmark" : mode.icon)
                        }
                    }
                }
            }
            // Blender's tool setting for Select Circle, shown with it.
            if tool == .circleSelect {
                Menu("Radius: \(Int(circleRadius)) pt") {
                    ForEach([10, 25, 50, 100] as [CGFloat], id: \.self) { r in
                        Button { circleRadius = r } label: {
                            Label("\(Int(r)) pt", systemImage: circleRadius == r ? "checkmark" : "")
                        }
                    }
                }
            }
            Divider()
            Text("Shift adds, Ctrl or ⌘ takes away, both intersect (Box and Lasso). "
                 + "X-Ray (Viewport Shading) selects what the surface hides.")
        } label: {
            shelfItem(tool.isRegionSelect ? tool.label : ActiveTool.select.label,
                      icon: tool.isRegionSelect ? tool.icon : ActiveTool.select.icon,
                      blender: tool.isRegionSelect ? tool.blenderIcon : ActiveTool.select.blenderIcon,
                      active: tool == .select || tool.isRegionSelect)
        }
    }

    /// Blender's UV Editing workspace is an Edit Mode workspace.
    private func enterEditForUVTab() {
        guard scene.mode == .object, scene.active?.hasEditMode == true, session.usesRealBlender else {
            uvTabWaits = false
            return
        }
        // Asked for during a run: done when the run is over, and only then,
        // so Object Mode chosen on the tab is not undone by the next run.
        uvTabWaits = session.isRunning
        if !session.isRunning { setEditing(true) }
    }

    /// Blender's toolbar's Loop Cut and Knife: tools, not actions — with one
    /// in hand a tap (or a pointer over an edge) shows the ring a loop cut
    /// will cross, or adds a point to the knife's path (CutToolInput.swift).
    /// Whether a mesh is in Blender's Edit Mode, which Edit Mode's overlays
    /// measure.
    private var editingMesh: Bool {
        editing && !editingPoints && session.usesRealBlender && scene.active?.hasEditMode == true
    }

    /// The Cursor tool's settings, as Blender's tool header draws them
    /// (`_defs_view3d_generic.cursor`: Surface Project, Orientation), each
    /// written where Blender's toolbar keeps it and shown as Blender holds it
    /// (`scene.cursorState`, read back every pass).
    @ViewBuilder private var cursorToolBar: some View {
        if tool == .cursor, scene.mode == .object || scene.mode == .edit {
            let state = scene.cursorState
            HStack(spacing: 10) {
                Label(ActiveTool.cursor.label, systemImage: ActiveTool.cursor.icon)
                    .font(BTheme.Font.ui(12)).foregroundStyle(BTheme.active)
                Toggle(CursorTool.surfaceProjectLabel, isOn: Binding(
                    get: { scene.cursorState.surfaceProject },
                    set: { bridge?.run(CursorTool.settingsPython(surfaceProject: $0)) }))
                    .toggleStyle(.button).font(BTheme.Font.ui(11))
                Menu {
                    ForEach(CursorTool.Orientation.allCases) { o in
                        Button { bridge?.run(CursorTool.settingsPython(orientation: o)) } label: {
                            Label(o.label, systemImage: state.orientation == o ? "checkmark" : "")
                        }
                    }
                } label: {
                    Text("\(CursorTool.orientationLabel): \(state.orientation.label)").font(BTheme.Font.ui(11))
                }
                Text("Tap to place the 3D cursor; drag from it to move it.")
                    .font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(BTheme.header.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(10)
            .disabled(session.isRunning || !session.usesRealBlender)
        }
    }

    /// The Measure tool's bar: what it does, and Ruler Remove (Blender's X and
    /// Delete with the tool, `view3d.ruler_remove`).
    @ViewBuilder private var measureToolBar: some View {
        if tool == .measure {
            HStack(spacing: 10) {
                Label(RulerTool.label, systemImage: ActiveTool.measure.icon)
                    .font(BTheme.Font.ui(12)).foregroundStyle(BTheme.active)
                Text(measureHint).font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
                Button(RulerTool.removeLabel) { MeasureActions.remove(scene) }
                    .font(BTheme.Font.ui(11))
                    .disabled(scene.activeRuler == nil)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(BTheme.header.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(10)
        }
    }

    /// The Measure tool's hint: Blender's tooltip's, for a finger and a
    /// keyboard, and why the object being edited is not snapped to.
    private var measureHint: String {
        var text = "Drag for a ruler; drag a ruler's line for an angle. "
            + (scene.tools.useSnap ? "Snap is on: the ends snap (Ctrl turns it off)."
                                   : "Snap (the header's magnet) or Ctrl snaps the ends.")
        if editing, let why = RulerTool.excluded(scene.objects, edited: scene.active).refusal {
            text += " " + why
        }
        return text
    }

    /// What Edit Mode's overlays are worked out from: any command or undo,
    /// the mode, the object, the viewport's selection, the switches, and
    /// Global or Local (the Sidebar's, the same 3D View flag in Blender) —
    /// and the view, which matters only once a read was culled to it.
    private struct MeasureKey: Equatable {
        var revision: Int
        var running: Bool
        var editing: Bool
        var active: UUID?
        var edit: [Set<Int>]
        var overlays: MeasureOverlays
        var global: Bool
        var view: [Float]

        /// The same read but for the view.
        func sameRead(as other: MeasureKey) -> Bool {
            var a = self, b = other
            a.view = []; b.view = []
            return a == b
        }
    }

    private func refreshAnnotations() {
        guard !session.isRunning, let shown = bridge?.annotations(), shown != scene.annotations else { return }
        scene.annotations = shown
    }

    private var measureKey: MeasureKey {
        let edit = scene.editSelection
        return MeasureKey(revision: session.backendRevision, running: session.isRunning, editing: editingMesh,
                          active: scene.activeID, edit: [edit.vertices, edit.edges, edit.faces],
                          overlays: options.measure, global: !measureLocal,
                          view: [camera.target.x, camera.target.y, camera.target.z, camera.distance,
                                 camera.azimuth, camera.elevation, camera.roll, camera.fovY, camera.isOrthographic ? 1 : 0,
                                 Float(viewportSize.width), Float(viewportSize.height)])
    }

    /// The view the overlays are drawn in, as the read culls to it: the
    /// Canvas's own (`MeasureOverlay`, `snapView`).
    private var measureView: simd_float4x4 { camera.snapView(viewportSize).viewProjection }

    /// Runs on every change of `measureKey`. A change of the view alone
    /// reads again only when the last read was culled to its view, and only
    /// once the view has rested for a quarter of a second: an orbit is a new
    /// view every frame, and each read of a mesh of 490,000 faces costs about
    /// half a second (measured in desktop 5.2.1, `_blenderkit_measure`).
    /// Entering the Shading tab shows Material Preview, as Blender's Shading
    /// workspace does; leaving it puts back what the 3D View showed.
    private func shadingTabChanged(_ on: Bool) {
        if on {
            guard shadingBeforeTab == nil else { return }
            shadingBeforeTab = shading
            if shading == .solid || shading == .wireframe { shading = .material }
        } else if let before = shadingBeforeTab {
            if shading == .material { shading = before }
            shadingBeforeTab = nil
        }
    }

    private func measureChanged() async {
        // Blender's annotations too, read again whenever its history moves
        // (the key holds the revision).
        refreshAnnotations()
        let key = measureKey
        if let last = measuredFor, last.sameRead(as: key) {
            guard last.view != key.view, scene.editMeasurements?.thinning?.culled == true else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
        }
        refreshMeasurements()
        measuredFor = key
    }

    /// Reads Edit Mode's statistics and measurements from Blender, after
    /// handing it the viewport's selection (`captureWithSelection`).
    private func refreshMeasurements() {
        guard editingMesh, options.measure.any, let bridge, !session.isRunning else {
            if scene.editMeasurements != nil { scene.editMeasurements = nil }
            return
        }
        #if DEBUG
        let started = Date()
        #endif
        let text = bridge.captureWithSelection(options.measure.python(global: !measureLocal, view: measureView))
        let read = text.flatMap(EditMeasurements.init(json:))
        #if DEBUG
        // `-measure-ops` times the read on the main thread, as the app makes it.
        if ProcessInfo.processInfo.arguments.contains("-measure-ops") {
            print(String(format: "[bk] measure read: %.1f ms, %d bytes, %d labels%@", Date().timeIntervalSince(started) * 1000,
                         text?.utf8.count ?? 0, read?.count ?? 0,
                         read?.thinning.map { " (\($0.inView) in view, every \($0.every), culled \($0.culled))" } ?? ""))
            fflush(stdout)
        }
        #endif
        if scene.editMeasurements != read { scene.editMeasurements = read }
    }

    /// What the cutting tool in hand says and offers, over the view's top
    /// left: Blender's status bar for it. The Knife's Cut Through, Undo,
    /// Cancel and Confirm are its modal keys' names in Blender
    /// (`knifetool_modal_keymap`, editmesh_knife.cc).
    @ViewBuilder private var cutToolBar: some View {
        if editing, !editingPoints, tool == .loopCut || tool == .knife {
            HStack(spacing: 10) {
                Label(tool.label, systemImage: tool.icon).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.active)
                if tool == .loopCut {
                    Text(session.usesRealBlender
                         ? "Point at an edge to see the loop it cuts, then tap or click that edge to cut. "
                           + "Number of Cuts, Smoothness and the slide are in the panel after."
                         : "Loop Cut needs Blender: the simulator's stand-in has no 3D View.")
                        .font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
                } else {
                    let count = scene.knifePath?.points.count ?? 0
                    Text(count == 0 ? "Tap points on the mesh." : (count == 1 ? "1 point" : "\(count) points"))
                        .font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
                    Toggle("Cut Through", isOn: Binding(get: { scene.knifeCutThrough },
                                                        set: { scene.knifeCutThrough = $0 }))
                        .toggleStyle(.button).font(BTheme.Font.ui(11))
                    Button("Undo") { CutToolActions.knifeUndoPoint(scene) }
                    .disabled(count == 0)
                    Button("Cancel") { CutToolActions.knifeCancel(scene) }
                        .disabled(count == 0)
                    Button("Confirm") { CutToolActions.knifeDone(scene: scene, camera: camera, bridge: bridge) }
                        .disabled(count < 2 || session.isRunning)
                }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(BTheme.header.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(10)
        }
    }

    /// A header menu's title. On a narrow window (`compactHeader`) the icon
    /// goes, as Blender's header shows its menus: the words.
    /// Draw Mode's Draw menu (`VIEW3D_MT_paint_grease_pencil`).
    private var drawMenu: some View {
        Menu {
            if let object = scene.active, let info = object.greasePencilInfo {
                // GREASE_PENCIL_MT_layer_active, the top layer first.
                Menu("Active Layer") {
                    Button("New Layer") { bridge?.run(GreasePencilBpy.layerAdd, undo: GreasePencilBpy.layerAddUndo) }
                    Divider()
                    ForEach(Array(info.layers.enumerated().reversed()), id: \.offset) { index, layer in
                        Button {
                            // The ticked one again would be an empty undo step.
                            if index != info.activeLayer {
                                bridge?.run(GreasePencilBpy.layerActive(object.name, layer: layer.name),
                                            undo: GreasePencilBpy.layerActiveUndo)
                            }
                        } label: {
                            if index == info.activeLayer { Label(layer.name, systemImage: "checkmark") }
                            else { Text(verbatim: layer.name) }
                        }
                    }
                }
            }
            Divider()
            pencilRows(PointsBpy.pencilDrawRows)
        } label: { menuLabel("Draw", icon: "scribble.variable") }
        .disabled(session.isRunning)
    }

    private func menuLabel(_ title: String, icon: String, active: Bool = false) -> some View {
        HStack(spacing: 6) {
            if !compactHeader { Image(systemName: icon) }
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .opacity(0.55)
        }
        .foregroundStyle(active ? Color.white : BTheme.text)
        .padding(.horizontal, compactHeader ? 8 : 10)
        .frame(minHeight: 44)
        .background(active ? BTheme.select : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    /// Adds at the 3D cursor, and leaves the view alone, as Blender does.
    private var addMenu: some View {
        Menu {
            // First, where it is seen: at the bottom, under every primitive,
            // curve, light and camera, nobody found it (the user, November 4).
            if !RegionGate.shared.hidesImageTo3D {
                Button("Image to 3D Model…", systemImage: "photo.artframe") { panel = "Image to 3D Model" }
                Divider()
            }
            // Blender's Add menu opens on Mesh, with the primitives under it
            // (VIEW3D_MT_add); flat, a tester looked for "Mesh" and found
            // none (2026-12-11).
            Menu {
                ForEach(PrimitiveKind.allCases) { kind in
                    Button(kind.displayName, systemImage: kind.icon) {
                        bridge?.perform(LastOperator.add(kind, at: scene.cursor))
                    }
                }
            } label: { Label("Mesh", systemImage: "cube") }
            ObjectAddItems(add: { bridge?.add($0, at: scene.cursor, view: camera) },
                           addImage: session.usesRealBlender ? { imageRequest = $0 } : nil,
                           growsHair: objectRelations.canGrowHair)
        } label: { menuLabel("Add", icon: "plus") }
    }

    /// Blender's Object menu (VIEW3D_MT_object, 5.2.1), in its order: the
    /// transforms, Set Origin, Mirror, Clear, Apply and Snap; Duplicate
    /// Objects, Duplicate Linked and Join; Copy and Paste Objects; Collection;
    /// Relations, Parent, Modifiers, Constraints and Link/Transfer Data; the
    /// shading rows; Quick Effects; Convert; Show/Hide; then Delete and Delete
    /// Global, where Blender keeps them. These rows were in More, mixed with
    /// the view's, and Delete was its last row (the user, November 3: "hard to
    /// del things"). Each row is one the app already ran from More, the Mac
    /// menu bar or a key; a row Blender has and the app cannot run (Bend) is
    /// left out, as the key menus leave theirs.
    private var objectMenu: some View {
        Menu {
            Menu("Transform") {
                // Blender's rows are its G, R and S: the transform follows
                // a drag anywhere in the view, a tap confirms, and the bar
                // over the view has X, Y, Z, Cancel and Confirm.
                modalTransformRows
                if session.usesRealBlender {
                    Divider()
                    Button("Shear") { performObjectRow(LastOperator.shearObjects()) }
                        .disabled(!objectRelations.canDuplicate)
                }
                Divider()
                RandomizeAlignItems(state: objectRelations, perform: performObjectRow)
            }
            SetOriginMenu(state: objectTransform, setOrigin: setOrigin)
            ObjectMirrorMenu(state: objectRelations, perform: performObjectRow)
            Menu("Clear") {
                ForEach(ClearTransform.allCases, id: \.self) { what in
                    Button(what.label) { performObjectRow(LastOperator.clear(what)) }
                }
                Divider()
                Button("Origin") { performObjectRow(LastOperator.clearOrigin()) }
            }
            .disabled(scene.selection.isEmpty || session.isRunning)
            ApplyTransformMenu(state: objectTransform, apply: applyTransform, perform: performObjectRow)
            snapActionsMenu
            Divider()
            Button("Duplicate Objects", systemImage: "plus.square.on.square") { duplicateSelected() }
                .disabled(scene.active == nil || session.isRunning)
            DuplicateLinkedJoinItems(state: objectRelations, perform: performObjectRow)
            Divider()
            Button("Copy Objects", systemImage: "doc.on.doc") { bridge?.run(ObjectBufferBpy.copy) }
                .disabled(scene.selection.isEmpty || session.isRunning)
            Button("Paste Objects", systemImage: "doc.on.clipboard") { bridge?.run(ObjectBufferBpy.paste) }
                .disabled(session.isRunning)
            Divider()
            ObjectCollectionMenu(state: objectRelations, collections: scene.collections,
                                 run: { bridge?.run($0) }, askNewCollection: askNewCollection)
            Divider()
            ObjectRelationsMenu(state: objectRelations, perform: performObjectRow)
            ObjectParentMenu(state: objectRelations, perform: performObjectRow)
            ObjectModifiersMenu(state: objectRelations, perform: performObjectRow)
            ObjectConstraintsMenu(state: objectRelations, perform: performObjectRow)
            ObjectTrackMenu(state: objectRelations, perform: performObjectRow)
            LinkTransferDataMenu(state: objectRelations, perform: performObjectRow)
            Divider()
            ShadingItems(meshInObjectMode: canEdit && !session.isRunning,
                         hasObject: objectRelations.canShade && !session.isRunning,
                         essentialsLibrary: session.essentialsLibrary,
                         shade: { setShading(smooth: $0) },
                         perform: { op in if !refusedInSculptMode(op.name) { bridge?.perform(op) } })
            Divider()
            ObjectQuickEffectsMenu(state: objectRelations, perform: performObjectRow)
            Divider()
            ObjectConvertMenu(state: objectRelations, perform: performObjectRow)
            Divider()
            ShowHideMenu(editing: false, run: showHide)
                .disabled(scene.objects.isEmpty || session.isRunning)
            Divider()
            // Objects, always: the Delete key and More's row remove the active
            // ruler instead while the Measure tool has one, as Blender's X does.
            Button("Delete", systemImage: "trash", role: .destructive) {
                bridge?.run(Bpy.deleteSelected, undo: UndoStep.delete)
            }
            .disabled(scene.selection.isEmpty || session.isRunning)
            Button("Delete Global", role: .destructive) {
                bridge?.run(Bpy.deleteSelectedGlobally, undo: UndoStep.delete)
            }
            .disabled(scene.selection.isEmpty || session.isRunning)
        } label: { menuLabel("Object", icon: "cube.fill") }
        .accessibilityIdentifier("header.object")
    }

    /// Every mesh operator Blender can perform here, in one menu. They are
    /// actions rather than modes — you press Bevel, it bevels, and the panel
    /// that appears is where the width gets chosen. Nothing to switch into
    /// first.
    ///
    /// Made of Blender's own menus (`LastOperator.Mesh.Group`): Select ▸
    /// Select Loops, its Mesh menu's submenus and rows in that menu's order,
    /// then the Vertex, Edge and Face menus its header has beside Mesh.
    private var meshMenu: some View {
        Menu {
            // Normals ▸ Average is drawn inside Normals (`Group.parent`).
            ForEach(LastOperator.Mesh.Group.allCases.filter { $0.parent == nil }, id: \.self) { group in
                if group.isInline {
                    // Separate (while editing), Bisect, Knife Project and
                    // Symmetrize: rows of Blender's Mesh menu itself, in its
                    // order after Split.
                    if editing { SeparateMenu(run: separate) }
                    meshRows(group)
                } else {
                    if group == .vertex { Divider() }
                    Menu(group.rawValue) { meshRows(group) }
                }
                // Blender's Mesh menu: Transform, Mirror and Snap, then
                // Duplicate before Extrude. Both were in More only, and More
                // kept a second copy of the Object menu for them.
                if group == .transform, editing {
                    snapActionsMenu
                    Divider()
                    Button("Duplicate", systemImage: "plus.square.on.square") { duplicateSelected() }
                        .disabled(session.isRunning)
                }
                if group == .shading, editing { ShowHideMenu(editing: true, run: showHide) }
            }
        } label: { menuLabel("Mesh", icon: "cube.transparent") }
        // Every one of these needs edit mode, which a light does not have.
        .disabled(!canEdit)
    }

    /// Blender's UV menu in the 3D View's Edit Mode header
    /// (`VIEW3D_MT_uv_map`), the rows the U key's menu has, in its order.
    /// Project from View needs the 3D View's own region and is left out.
    private var uvMenu: some View {
        Menu {
            let rows: [[UVOperator]] = [[.unwrapAngleBased, .unwrapConformal, .unwrapMinimumStretch],
                                        [.smartProject, .lightmapPack, .followActiveQuads],
                                        [.cubeProjection, .cylinderProjection, .sphereProjection]]
            ForEach(rows, id: \.self) { group in
                ForEach(group) { op in
                    Button(op.label) { bridge?.run(Bpy.uv(op), undo: op.label) }
                }
                Divider()
            }
            ForEach([LastOperator.Mesh.markSeam, .clearSeam], id: \.self) { op in
                Button(op.menuLabel) {
                    bridge?.perform(LastOperator.mesh(op, spinningAround: scene.active?.location,
                                                      symmetry: scene.active?.symmetry, pointer: meshPointer))
                }
            }
            Divider()
            Button(UVOperator.reset.label) { bridge?.run(Bpy.uv(.reset), undo: UVOperator.reset.label) }
        } label: { menuLabel("UV", icon: "square.grid.3x3") }
        .disabled(session.isRunning)
    }

    /// Move, Rotate and Scale as Blender's Transform menus have them: G, R
    /// and S (ModalTransform.swift).
    @ViewBuilder private var modalTransformRows: some View {
        Button("Move", systemImage: ActiveTool.move.icon) {
            ModalTransformState.begin(.translate)
        }
        Button("Rotate", systemImage: ActiveTool.rotate.icon) {
            ModalTransformState.begin(.rotate)
        }
        Button("Scale", systemImage: ActiveTool.scale.icon) {
            ModalTransformState.begin(.scale)
        }
    }

    /// One of the Mesh menu's groups, its rows in Blender's order.
    @ViewBuilder private func meshRows(_ group: LastOperator.Mesh.Group) -> AnyView {
        // Type-erased: Normals draws Average inside it, a recursion an opaque
        // `some View` cannot name.
        AnyView(ForEach(group.rows, id: \.self) { op in
            // Blender's Mesh ▸ Transform starts with Move, Rotate and Scale.
            if group == .transform, op == group.rows.first, editing {
                modalTransformRows
                Divider()
            }
            // Blender's Vertex menu: Extrude to Cursor or Add before Bevel
            // Vertices, and Rip Vertices, Rip Vertices and Fill before Rip
            // Vertices and Extend (MeshMenuTools).
            if op == .bevelVertices { extrudeToCursorRow }
            if group == .extrude, op == .spin { extrudeMoveRows }
            if op == .ripVerticesExtend {
                ForEach(MeshMenuTools.ripRows, id: \.self) { row in
                    Button {} label: {
                        Text(row)
                        Text(MeshMenuTools.ripRefusal)
                    }
                    .disabled(true)
                }
            }
            Button(op.menuLabel) {
                bridge?.perform(LastOperator.mesh(op, spinningAround: scene.active?.location,
                                                  symmetry: scene.active?.symmetry, pointer: meshPointer))
            }
            // A selection or an edge flag is all these change,
            // and only Edit Mode shows either (`editModeOnly`).
            .disabled(op.editModeOnly && !editing)
            if let nested = LastOperator.Mesh.Group.allCases.first(where: { $0.parent == group && $0.after == op }) {
                Menu(nested.rawValue) { meshRows(nested) }
            }
            // Blender's order: Knife Project and the Knife Topology Tool after
            // Bisect, Shear after To Sphere, Loop Cut and Slide after Edge
            // Slide. The two tool rows pick the toolbar's Knife and Loop Cut,
            // as Blender's rows start the same modal tools.
            if op == .bisect {
                knifeProjectMenu
                Button(CutTool.knife.menuRow.label) { choose(.knife) }.disabled(!editing)
            }
            if op == .toSphere { shearRow }
            if op == .edgeSlide {
                Button(CutTool.loopCut.menuRow.label) { choose(.loopCut) }.disabled(!editing)
            }
        })
    }

    /// The pointer for the rows Blender runs at the mouse: over the 3D
    /// cursor, as this 3D View looks at it (`MeshPointer`).
    private var meshPointer: MeshPointer {
        MeshPointer(eye: camera.eye, forward: simd_normalize(camera.target - camera.eye), up: camera.trueUp,
                    orthographic: camera.isOrthographic, cursor: scene.cursor)
    }

    /// Mesh ▸ Vertex ▸ Extrude to Cursor or Add: Blender's Ctrl+right click
    /// with the pointer over the 3D cursor. Blender has no redo panel for it
    /// (no exec), so it runs once, as `bridge.run` with its own undo step.
    private var extrudeToCursorRow: some View {
        Button(MeshMenuTools.extrudeToCursor) { extrudeToCursor() }
            .disabled(!editing)
    }

    private func extrudeToCursor() {
        guard let bridge, editing else { return }
        bridge.run(MeshMenuTools.extrudeToCursorPython(meshPointer), undo: MeshMenuTools.extrudeToCursor)
    }

    /// E, Extrude ▸ Extrude Edges and Extrude ▸ Extrude Vertices: Blender's
    /// extrude, then the app's Move on what it made (`MeshMenuTools.ExtrudeMove`).
    private func extrudeMove(_ kind: MeshMenuTools.ExtrudeMove) {
        guard let bridge, editing, !session.isRunning else { return }
        let outcome = bridge.run(kind.python, undo: kind.label)
        guard outcome.succeeded else { return }
        ModalTransformState.begin(.translate)
    }

    /// Blender's Extrude menu has Extrude Edges and Extrude Vertices after
    /// its face rows, before Spin.
    @ViewBuilder private var extrudeMoveRows: some View {
        ForEach([MeshMenuTools.ExtrudeMove.edges, .vertices], id: \.self) { kind in
            Button(kind.label) { extrudeMove(kind) }
                .disabled(!editing || session.isRunning)
        }
    }

    /// Blender's Mesh ▸ Transform ▸ Shear, through the startup screen's 3D
    /// View its poll wants (`LastOperator.shear`), and in Object Mode its
    /// Object ▸ Transform ▸ Shear, which moves the selected objects
    /// (`LastOperator.shearObjects`; measured in 5.2.1, cubes at y = ±2 went
    /// ∓0.728 in x at 20°). It was greyed out in Object Mode on a check that
    /// could not move anything. The simulator's stand-in has no 3D View to
    /// borrow.
    @ViewBuilder private var shearRow: some View {
        if session.usesRealBlender {
            Button("Shear") { bridge?.perform(editing ? LastOperator.shear() : LastOperator.shearObjects()) }
        } else {
            Button("Shear") {}.disabled(true)
            Text("Shear needs Blender: the simulator's stand-in has no 3D View")
        }
    }

    /// Knife Project cuts with another object's outline, so it is a list of
    /// the objects it could cut with, picked by name as a Boolean's target
    /// is. Curves and text cut as well as meshes do (measured in 5.2.1: a
    /// Bezier circle and the default text both cut a plane); the cut goes
    /// along the one picked's normal, toward the mesh being edited.
    ///
    /// The list is the mirror's, which now carries objects with no faces: the
    /// default Add ▸ Circle is a wire of 32 edges, and until the mirror sent
    /// edges it never reached this list at all — the most common cutter there
    /// is. In the simulator the stand-in for Blender has no 3D View to cut
    /// through, so the menu says that rather than list cutters that all fail.
    private var knifeProjectMenu: some View {
        let cutters = scene.knifeProjectCutters
        return Menu("Knife Project") {
            if !session.usesRealBlender {
                Text("Needs Blender: the simulator's stand-in cannot cut")
            } else {
                if cutters.isEmpty {
                    // What the Add menu can make that has an outline.
                    Text("Add a curve, a circle, a plane or text to cut with")
                }
                ForEach(cutters, id: \.id) { cutter in
                    Button(cutter.name) {
                        bridge?.perform(LastOperator.knifeProject(cutter: cutter.name))
                    }
                }
            }
        }
    }

    /// Sculpting and painting need their own mode, so picking a brush puts
    /// the app there. That is the whole of the mode system as far as the
    /// reader is concerned — and the brush in hand shows on this button.
    ///
    /// With the real Blender, Sculpt Mode is one entry: Blender's own mode,
    /// whose brushes are Blender's Essentials, picked in the header it brings
    /// up. The six Swift brushes are the simulator's alone, and say they are
    /// an approximation there.
    private var sculptMenu: some View {
        Menu {
            if session.usesRealBlender {
                Section("Mode") {
                    // Blender's mode menu rows, in and out: Sculpt Mode,
                    // Vertex Paint and Weight Paint are Blender's own here.
                    if scene.mode == .sculpt || paintingInBlender {
                        Button(InteractionMode.object.label, systemImage: InteractionMode.object.icon) { choose(.select) }
                    }
                    if scene.mode != .sculpt {
                        Button(InteractionMode.sculpt.label, systemImage: InteractionMode.sculpt.icon) { choose(.sculptDraw) }
                    }
                    ForEach(PaintModeBpy.modes, id: \.self) { mode in
                        if scene.mode != mode {
                            Button(mode.label, systemImage: mode.icon) { enterPaintMode(mode) }
                        }
                    }
                }
            }
            ForEach(ActiveTool.combined, id: \.title) { section in
                if (section.title == "Sculpt" && !session.usesRealBlender) || section.title == "Paint" {
                    Section(section.title == "Sculpt" ? "Sculpt — an approximation of Blender's brushes" : section.title) {
                        ForEach(section.tools.filter(\.isImplemented), id: \.self) { t in
                            Button(t.label, systemImage: t.icon) { choose(t) }
                        }
                    }
                }
            }
        } label: {
            menuLabel(sculptingInBlender ? (scene.sculptBlender?.brush ?? "Sculpt")
                      : paintingInBlender ? scene.mode.label
                      : brushActive ? tool.label : "Sculpt",
                      icon: sculptingInBlender ? InteractionMode.sculpt.icon
                      : paintingInBlender ? scene.mode.icon
                      : brushActive ? tool.icon : "paintbrush.pointed",
                      active: brushActive || sculptingInBlender || paintingInBlender)
        }
        // Sculpting and painting are mesh modes too.
        .disabled(!canEdit)
    }

    /// The camera Active Camera looks through: the selected one when the
    /// active object is a camera, else the scene's, else the first there is.
    private var cameraToLookThrough: BKObject? {
        if let active = scene.active, case .camera = active.overlayDisplay { return active }
        return scene.sceneCamera ?? scene.cameras.first
    }

    /// The camera Align Active Camera to View aims: the scene's, as Blender's
    /// `view3d.camera_to_view` aims `scene.camera` (its poll fails without
    /// one). It aimed the selected camera ahead of it (round 4's review).
    private var cameraToAlign: BKObject? { scene.sceneCamera }

    /// The view is the camera's, as Active Camera left it and nothing has
    /// moved it since.
    private var inCameraView: Bool {
        guard let cameraView else { return false }
        return camera.stillAt(cameraView.camera)
    }

    /// The navigation buttons' camera, Blender's View Camera (Numpad 0): into
    /// the scene's camera, and from it back to the view it was entered from.
    private func toggleCameraView() {
        if inCameraView {
            cameraView = nil
            if let back = viewBeforeCamera { camera = back }
            viewBeforeCamera = nil
        } else {
            let before = camera
            lookThroughCamera()
            if inCameraView { viewBeforeCamera = before }
        }
    }

    private func lookThroughCamera(_ chosen: BKObject? = nil) {
        guard let object = chosen ?? cameraToLookThrough,
              case .camera(let display)? = object.overlayDisplay else { return }
        guard camera.look(through: object) else { return }
        let aspect = CGFloat(max(display.aspectX, 1) / max(display.aspectY, 1))
        cameraView = (aspect, camera, "\(object.name) · \(Int(display.aspectX)) × \(Int(display.aspectY))")
        session.note("Looking through \(object.name). Move the view to leave it.")
    }

    private func aimCameraAtView() {
        guard let object = cameraToAlign, let bridge else { return }
        _ = bridge.run(Bpy.alignCameraToView(object.name, camera.renderCamera),
                       undo: "Align Camera to View")
    }

    // MARK: snapping, the pivot point and proportional editing
    //
    // In the Transform panel (`transformPanel`). All three are Blender's
    // `scene.tool_settings`, mirrored onto `scene.tools` after every command
    // (TransformTools.swift). Every choice there is one `bridge.run` and reads
    // its state back from the scene, so the panel shows what Blender holds —
    // including after a script changed it.
    // None carries an undo label: Blender pushes no undo step for a setting
    // either.

    // MARK: mesh symmetry
    //
    // The mesh's own `use_mirror_x/y/z` and `use_mirror_topology`, which
    // Blender's edit, sculpt and paint headers all write. Each button is one
    // `bridge.run` of `SymmetryBpy` and is lit from `scene.active.symmetry`,
    // which only the mirror writes — so it shows what Blender holds, after a
    // script or a file load too. What the flags do here: an edit-mode drag
    // mirrors its preview and sends `mirror=True` (SymmetricEdit,
    // TransformGizmo.python), the Mesh menu's transforms send it too
    // (`LastOperator.Mesh.honoursMeshSymmetry`), Blender's own sculpt brushes
    // and Smooth Vertices read the flags themselves, and the texture and
    // vertex paint strokes repeat across them.

    private var showsSymmetry: Bool {
        scene.mode != .object && scene.active?.blenderType == "MESH"
    }

    /// Flips one of the mesh's flags on the object the control shows, with an
    /// undo step where Blender's undo would restore it (`SymmetryBpy.undoLabel`).
    private func toggleSymmetry(_ flag: SymmetryBpy.Flag) {
        guard let obj = scene.active else { return }
        bridge?.run(SymmetryBpy.set(flag, !flag.isOn(in: obj.symmetry), objectNamed: obj.name),
                    undo: SymmetryBpy.undoLabel(flag, mode: scene.mode))
    }

    /// The mirror row; on a narrow window, one menu holding it, so the header
    /// still fits an upright iPad in Edit Mode.
    @ViewBuilder private var symmetryControl: some View {
        if compactHeader {
            let symmetry = scene.active?.symmetry ?? MeshSymmetry()
            Menu {
                Section("Mirror") {
                    ForEach([SymmetryBpy.Flag.x, .y, .z]) { flag in
                        Button { toggleSymmetry(flag) } label: {
                            Label(flag.label, systemImage: flag.isOn(in: symmetry) ? "checkmark" : "")
                        }
                    }
                }
                if SymmetryBpy.offersTopology(in: scene.mode) {
                    Button { toggleSymmetry(.topology) } label: {
                        Label(SymmetryBpy.Flag.topology.label, systemImage: symmetry.topology ? "checkmark" : "")
                    }
                }
            } label: {
                settingLabel(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                             active: symmetry.isOn)
            }
            .accessibilityLabel("Mirror")
        } else {
            symmetryRow
        }
    }

    private var symmetryRow: some View {
        let symmetry = scene.active?.symmetry ?? MeshSymmetry()
        return HStack(spacing: 2) {
            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                .font(.system(size: 12))
                .foregroundStyle(symmetry.isOn ? BTheme.active : BTheme.textDim)
                .padding(.horizontal, 6)
                .accessibilityHidden(true)
            ForEach([SymmetryBpy.Flag.x, .y, .z]) { flag in
                let on = flag.isOn(in: symmetry)
                Button { toggleSymmetry(flag) } label: {
                    Text(flag.label)
                        .foregroundStyle(on ? Color.white : BTheme.text)
                        .frame(width: 32, height: 36)
                        .background(on ? BTheme.select : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Mirror \(flag.label)")
                .accessibilityValue(on ? "On" : "Off")
            }
            if SymmetryBpy.offersTopology(in: scene.mode) {
                Menu {
                    Toggle(SymmetryBpy.Flag.topology.label,
                           isOn: Binding(get: { symmetry.topology }, set: { _ in toggleSymmetry(.topology) }))
                    Text("Pairs vertices by the mesh's edges rather than their places, "
                         + "for two halves with the same topology and no longer the same shape.")
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(symmetry.topology ? BTheme.active : BTheme.text)
                        .frame(width: 22, height: 36)
                        .contentShape(Rectangle())
                }
                // Where Blender keeps Topology Mirror: Edit Mode's Options
                // popover, Weight Paint's Symmetry.
                .accessibilityLabel(scene.mode == .edit ? "Options" : "Symmetry")
            }
        }
        .padding(2)
        .frame(height: 40)
        .background(BTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(BTheme.outline, lineWidth: BTheme.Metric.hairline)
        }
    }

    /// The sizes Blender's own slider lands on most often. The field in
    /// Transform Tools takes anything in `TransformToolSettings.sizeRange`.
    private static let proportionalSizes: [Float] = [0.25, 0.5, 1, 2, 5, 10]

    /// Blender's Shift+S menu (VIEW3D_MT_snap), in 5.2.1's order — the four
    /// Selection actions, a separator, the four Cursor ones (SnapAction).
    /// These do move things, so each is an undo step.
    private var snapActionsMenu: some View {
        Menu("Snap") {
            ForEach(SnapAction.allCases) { action in
                if action == SnapAction.allCases.first(where: \.movesCursor) { Divider() }
                Button(action.title) {
                    bridge?.run(ToolsBpy.snap(action, increment: options.snapIncrement),
                                undo: action.undoName)
                }
                .disabled(!action.isOffered(in: scene))
            }
        }
    }

    /// What is left once the tools, Undo and Edit Mode have their own places.
    /// "More" is the app's own: Blender has no such menu, and every row in it
    /// is named as Blender names it.
    private var moreMenu: some View {
        Button { showsMore = true } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(BTheme.text)
        .accessibilityLabel("More")
        .popover(isPresented: $showsMore, arrowEdge: .top) {
            morePanel
                .presentationDetents([.medium, .large])
        }
    }

    /// More, as a panel rather than a menu: it was a list of rows and
    /// submenus — Cameras, Viewport Shading, Viewport Overlays — with the
    /// toggles hidden two levels down and most rows without an icon (the
    /// user, November 4: "the three dots one open is bad and hard to use").
    /// The view's actions are tiles a finger can hit, the four shadings sit
    /// side by side with the current one lit, and every setting that is on
    /// or off is a switch that shows which. Every row is named as Blender
    /// names it.
    private var morePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                moreSection("View") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        moreTile("Frame All", icon: "arrow.up.left.and.down.right.magnifyingglass") {
                            camera.frameAll(scene.objects)
                        }
                        moreTile("Frame Selected", icon: "dot.viewfinder",
                                 enabled: !scene.selection.isEmpty || editing) {
                            camera.frameSelected(in: scene)
                        }
                        // View ▸ Area: the 3D View in two, and back to one.
                        moreTile("Vertical Split", icon: "rectangle.split.2x1", active: split == .vertical) {
                            split = split == .vertical ? nil : .vertical
                        }
                        moreTile("Horizontal Split", icon: "rectangle.split.1x2", active: split == .horizontal) {
                            split = split == .horizontal ? nil : .horizontal
                        }
                        moreTile("Toggle Quad View", icon: "rectangle.split.2x2", active: split == .quad) {
                            split = split == .quad ? nil : .quad
                        }
                        if split != nil {
                            moreTile("Close Area", icon: "xmark.rectangle") { split = nil }
                        }
                        // View ▸ Local View: the selection by itself, through
                        // the borrowed 3D View's own (`_blenderkit_localview`).
                        moreTile("Toggle Local View", icon: "circle.dashed.inset.filled",
                                 active: scene.localView != nil,
                                 enabled: session.usesRealBlender && !session.isRunning
                                     && (scene.localView != nil || !scene.selection.isEmpty || editing)) {
                            bridge?.run(LocalViewBpy.toggle)
                        }
                        // View ▸ Cameras ▸ Active Camera (numpad 0) and View ▸
                        // Align View ▸ Align Active Camera to View.
                        moreTile("Active Camera", icon: "video", enabled: cameraToLookThrough != nil) {
                            lookThroughCamera()
                        }
                        moreTile("Align Active Camera to View", icon: "camera.viewfinder",
                                 enabled: cameraToAlign != nil) {
                            aimCameraAtView()
                        }
                        // View ▸ Align View ▸ Center View to Cursor.
                        moreTile("Center View to Cursor", icon: "scope") {
                            camera.target = scene.cursor
                        }
                        moreTile("Remove from Local View", icon: "minus.circle",
                                 enabled: scene.localView != nil && !session.isRunning) {
                            bridge?.run(LocalViewBpy.removeFrom)
                        }
                    }
                }
                // Blender's header popover of the same name: its four types,
                // then X-Ray.
                moreSection("Viewport Shading") {
                    HStack(spacing: 8) {
                        ForEach(ViewportShading.allCases) { value in
                            moreTile(value.label, icon: value.icon, active: shading == value,
                                     enabled: value.isImplemented, closes: false) { shading = value }
                        }
                    }
                    moreSwitch("X-Ray", icon: "circle.lefthalf.striped.horizontal", isOn: $options.xray)
                }
                // Blender's Viewport Overlays popover's Statistics, and in a
                // mesh's Edit Mode its Measurement (VIEW3D_PT_overlay,
                // VIEW3D_PT_overlay_edit_mesh_measurement), each read from
                // Blender (EditMeasure.swift).
                moreSection("Viewport Overlays") {
                    // Guides ▸ Scale (VIEW3D_PT_overlay_guides).
                    if session.usesRealBlender {
                        VStack(alignment: .leading, spacing: 4) {
                            GridScaleField(value: scene.units.grid) { bridge?.run(GridSteps.scalePython($0)) }
                                .disabled(session.isRunning)
                            Text("How far apart the grid's lines are. Front, Top and the other straight views show finer lines as you zoom in. Any other view stops at 1 m, or 1 ft in Imperial, so set 0.1 for 10 cm.")
                                .font(BTheme.Font.ui(11))
                                .foregroundStyle(BTheme.textDim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    moreSwitch(MeasureOverlays.statisticsLabel, icon: "chart.bar.xaxis",
                               isOn: $options.measure.statistics,
                               note: !session.usesRealBlender
                                   ? "Statistics reads Blender's edit mesh, which the simulator's stand-in does not have."
                                   : (!editingMesh ? "Statistics is drawn for a mesh in Edit Mode." : nil))
                    // Viewport Overlays ▸ Grease Pencil ▸ Onion Skins
                    // (`use_gpencil_onion_skin`), with a Grease Pencil
                    // object in the scene.
                    if scene.objects.contains(where: \.isGreasePencil) {
                        moreSwitch("Onion Skins", icon: "circle.dotted", isOn: $options.showOnionSkins)
                    }
                    if editingMesh {
                        moreSwitch(MeasureOverlays.edgeLengthLabel, icon: "arrow.left.and.right",
                                   isOn: $options.measure.edgeLength)
                        moreSwitch(MeasureOverlays.edgeAngleLabel, icon: "angle",
                                   isOn: $options.measure.edgeAngle)
                        moreSwitch(MeasureOverlays.faceAreaLabel, icon: "square.dashed",
                                   isOn: $options.measure.faceArea)
                        moreSwitch(MeasureOverlays.faceAngleLabel, icon: "triangle",
                                   isOn: $options.measure.faceAngle)
                    }
                }
                // The editors Blender has for these, by their names: the
                // Properties editor, View ▸ Sidebar (N), the Timeline, the
                // Render menu's window, the Tool Settings bar's settings, and
                // Edit ▸ Operator Search.
                moreSection("Editors") {
                    // A switch, as the editors under it are: the row only
                    // ever showed the dock, so with the dock already shown a
                    // tap closed this menu and changed nothing (a GitHub
                    // report, December 9, "Properties not working").
                    moreSwitch("Properties", icon: "slider.horizontal.3", isOn: $showsEditors)
                    moreSwitch("Sidebar", icon: "sidebar.right", isOn: $showsSidebar)
                    moreSwitch("Timeline", icon: "timeline.selection",
                               isOn: Bindable(scene).animation.showsTimeline)
                    moreSwitch("Shader Editor", icon: "point.3.connected.trianglepath.dotted",
                               isOn: $showsShaderEditor)
                    moreSwitch("Dope Sheet", icon: "square.grid.3x3.topleft.filled",
                               isOn: animationEditorShown(.dopeSheet))
                    moreSwitch("Graph Editor", icon: "point.topleft.down.to.point.bottomright.curvepath",
                               isOn: animationEditorShown(.graph))
                    moreSwitch("Video Sequencer", icon: "film", isOn: $showsSequencer)
                    moreRow("Render", icon: "camera.aperture") { panel = "Render" }
                    moreRow("Tool Settings", icon: "wrench.and.screwdriver") { panel = "Tool Settings" }
                    moreRow("Operator Search", icon: "magnifyingglass") { showOperations = true }
                    moreRow("Quick Favorites", icon: "star") { showQuickFavorites = true }
                }
                // Blender keeps it under Object Data ▸ Remesh.
                moreSection("Remesh") {
                    moreRow("QuadriFlow Remesh", icon: "square.grid.3x3.topleft.filled",
                            enabled: canEdit && !editing && !session.isRunning) {
                        bridge?.perform(LastOperator.quadriflowRemesh())
                    }
                }
                // A curve's or a lattice's points have no Object or Mesh menu
                // here, so their rows stay in More.
                if editingPoints {
                    moreSection("Object") {
                        Menu { moreObjectRows } label: {
                            moreRowLabel("Snap, Shading, Set Origin, Delete…", icon: "ellipsis.circle", chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .frame(minWidth: 340, idealWidth: 360)
        .background(BTheme.menuBack)
        .themedScheme()
    }

    /// Blender's header settings at its right end — Transform Orientations,
    /// Pivot Point, Snapping, Proportional Editing — as one button that opens
    /// them in a panel (`transformPanel`). They were four buttons of their
    /// own, each a menu of small rows (the user, November 4: too many
    /// buttons). It shows the orientation by name, as Blender's does, and
    /// beside it the pivot, the magnet and proportional editing when they are
    /// not at their defaults, lit.
    private var transformButton: some View {
        let state = scene.orientation
        let snapping = scene.tools.snapsDrag
        let proportional = scene.tools.isProportional(editing: editing)
        let pivoted = scene.tools.pivot != .medianPoint
        return Button { showsTransform = true } label: {
            HStack(spacing: 6) {
                Image(systemName: (state.type ?? .global).icon)
                if !compactHeader { Text(state.label) }
                if pivoted { Image(systemName: scene.tools.pivot.icon).foregroundStyle(BTheme.active) }
                if snapping { Image(systemName: "dot.squareshape.split.2x2").foregroundStyle(BTheme.active) }
                if proportional { Image(systemName: "smallcircle.filled.circle").foregroundStyle(BTheme.active) }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.55)
            }
            .foregroundStyle(BTheme.text)
            .padding(.horizontal, compactHeader ? 8 : 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Transform Orientations, Pivot Point, Snapping, Proportional Editing")
        .accessibilityValue(state.label)
        .popover(isPresented: $showsTransform, arrowEdge: .top) {
            transformPanel
                .presentationDetents([.medium, .large])
        }
    }

    /// The four settings Blender's header holds at its right end, each as
    /// Blender's popover has it, in the More panel's tiles and switches: a
    /// choice is a tile lit when it is the current one, and the panel stays
    /// open, since what changes is in the view behind it.
    private var transformPanel: some View {
        let state = scene.orientation
        let tools = scene.tools
        let real = session.usesRealBlender
        let threeColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                moreSection("Transform Orientations") {
                    LazyVGrid(columns: threeColumns, spacing: 8) {
                        ForEach(TransformOrientation.allCases) { value in
                            moreTile(value.label, icon: value.icon, active: state.type == value,
                                     enabled: real, closes: false) { setOrientation(value) }
                        }
                    }
                    if state.type == nil, let name = state.customName {
                        transformNote("Now: \(name)")
                    }
                    if let why = state.unavailable { transformNote(why) }
                }
                moreSection("Pivot Point") {
                    LazyVGrid(columns: threeColumns, spacing: 8) {
                        ForEach(TransformPivot.allCases) { value in
                            moreTile(value.label, icon: value.icon, active: tools.pivot == value,
                                     closes: false) { bridge?.run(ToolsBpy.pivot(value)) }
                        }
                    }
                }
                moreSection("Snapping") {
                    moreSwitch("Snap", icon: "dot.squareshape.split.2x2",
                               isOn: Binding(get: { scene.tools.useSnap },
                                             set: { bridge?.run(ToolsBpy.useSnap($0)) }))
                    transformNote("Snap Target")
                    LazyVGrid(columns: threeColumns, spacing: 8) {
                        ForEach(SnapElement.allCases) { element in
                            let on = tools.elements.contains(element)
                            moreChip(element.label, active: on, enabled: !(on && tools.elements.count == 1)) {
                                var next = scene.tools.elements
                                if next.contains(element) { next.remove(element) } else { next.insert(element) }
                                bridge?.run(ToolsBpy.elements(next))
                            }
                        }
                    }
                    transformNote("Snap Target for Individual Elements")
                    HStack(spacing: 8) {
                        ForEach(SnapElementIndividual.allCases) { element in
                            moreChip(element.label, active: tools.individual.contains(element)) {
                                var next = scene.tools.individual
                                if next.contains(element) { next.remove(element) } else { next.insert(element) }
                                bridge?.run(ToolsBpy.individual(next))
                            }
                        }
                    }
                    transformNote("Snap Base")
                    HStack(spacing: 8) {
                        ForEach(SnapTarget.allCases) { value in
                            moreChip(value.label, active: tools.target == value) {
                                bridge?.run(ToolsBpy.target(value))
                            }
                        }
                    }
                }
                moreSection("Proportional Editing") {
                    moreSwitch(editing ? "Proportional Editing" : "Proportional Editing Objects",
                               icon: "smallcircle.filled.circle",
                               isOn: Binding(get: { scene.tools.isProportional(editing: editing) },
                                             set: { bridge?.run(ToolsBpy.proportional($0, editing: editing)) }))
                    transformNote("Proportional Editing Falloff")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(MeshEditor.ProportionalFalloff.allCases) { value in
                            moreChip(value.label, active: tools.falloff == value) {
                                bridge?.run(ToolsBpy.falloff(value))
                            }
                        }
                    }
                    transformNote("Proportional Size")
                    LazyVGrid(columns: threeColumns, spacing: 8) {
                        ForEach(Self.proportionalSizes, id: \.self) { value in
                            moreChip(String(format: "%g m", value), active: abs(tools.size - value) < 1e-4) {
                                bridge?.run(ToolsBpy.size(value))
                            }
                        }
                    }
                    moreSwitch("Connected Only", icon: "point.3.connected.trianglepath.dotted",
                               isOn: Binding(get: { scene.tools.connected },
                                             set: { bridge?.run(ToolsBpy.connected($0)) }))
                }
            }
            .padding(16)
        }
        .frame(minWidth: 340, idealWidth: 380)
        .background(BTheme.menuBack)
        .themedScheme()
    }

    private func transformNote(_ text: String) -> some View {
        Text(text)
            .font(BTheme.Font.ui(12))
            .foregroundStyle(BTheme.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A choice without an icon, a finger's height: one of several the
    /// Transform panel lists, lit when it is chosen.
    private func moreChip(_ title: String, active: Bool, enabled: Bool = true,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(BTheme.Font.ui(13))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(active ? Color.white : BTheme.text)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(active ? BTheme.select : BTheme.widget.opacity(0.35),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    /// One of More's sections: a dim heading over its rows.
    private func moreSection<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(BTheme.textDim)
            content()
        }
    }

    /// A tile: an action with its icon over its name, lit while it is on.
    /// Most close More, since what they do is in the view behind it.
    private func moreTile(_ title: String, icon: String, active: Bool = false, enabled: Bool = true,
                          closes: Bool = true, action: @escaping () -> Void) -> some View {
        Button {
            action()
            if closes { showsMore = false }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .frame(height: 24)
                Text(title)
                    .font(BTheme.Font.ui(12))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? Color.white : BTheme.text)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(active ? BTheme.select : BTheme.widget.opacity(0.35),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
    }

    /// A row that opens an editor or runs an operator, and closes More.
    private func moreRow(_ title: String, icon: String, enabled: Bool = true,
                         action: @escaping () -> Void) -> some View {
        Button {
            showsMore = false
            action()
        } label: {
            moreRowLabel(title, icon: icon, chevron: true)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func moreRowLabel(_ title: String, icon: String, chevron: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24)
            Text(title).font(BTheme.Font.ui(14))
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BTheme.textDim)
            }
        }
        .foregroundStyle(BTheme.text)
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
        .background(BTheme.widget.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// A setting that is on or off, as a switch that shows which. More stays
    /// open: the change shows in the view behind it.
    private func moreSwitch(_ title: String, icon: String, isOn: Binding<Bool>, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: isOn) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 24)
                    Text(title).font(BTheme.Font.ui(14))
                }
                .foregroundStyle(BTheme.text)
            }
            .tint(BTheme.select)
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background(BTheme.widget.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let note {
                Text(note)
                    .font(BTheme.Font.ui(11))
                    .foregroundStyle(BTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
    }

    /// More's object rows, while there is no Object menu in the header.
    @ViewBuilder private var moreObjectRows: some View {
        Divider()
        // Blender has these on the Object menu and on the right-click
        // menu. They were reachable only from a script, and they are the
        // difference between a subdivided surface that reads as a shape
        // and one that reads as facets — which is most of what makes a
        // model built from primitives look unfinished.
        snapActionsMenu
        ShadingItems(meshInObjectMode: canEdit && !editing && !session.isRunning,
                     hasObject: objectRelations.canShade && !session.isRunning,
                     essentialsLibrary: session.essentialsLibrary,
                     shade: { setShading(smooth: $0) },
                     perform: { op in if !refusedInSculptMode(op.name) { bridge?.perform(op) } })
        // The other two object-level operations Blender keeps on this
        // menu, above the destructive ones.
        ObjectTransformItems(state: objectTransform,
                             setOrigin: setOrigin, apply: applyTransform, perform: performObjectRow)
        Divider()
        // Blender's Object menu order: Duplicate Objects, Duplicate
        // Linked and Join, then Parent and Convert further down.
        // Blender's Object ▸ Duplicate Objects, or its Mesh ▸ Duplicate
        // while editing.
        Button(editing ? "Duplicate" : "Duplicate Objects", systemImage: "plus.square.on.square") {
            duplicateSelected()
        }
            .keyboardShortcut("d", modifiers: .shift)   // Blender's Shift+D
            .disabled(scene.active == nil || session.isRunning)
        ObjectRelationItems(state: objectRelations, perform: performObjectRow)
        ObjectMenuMoreItems(state: objectRelations, collections: scene.collections,
                            perform: performObjectRow, run: { bridge?.run($0) },
                            askNewCollection: askNewCollection)
        Divider()
        // Blender's Object ▸ Show/Hide, or the Mesh menu's while editing.
        ShowHideMenu(editing: editing, drawing: drawing, run: showHide)
            .disabled(scene.objects.isEmpty || session.isRunning)
        Button("Delete", role: .destructive) {
            deleteSelected()
        }.disabled(scene.active == nil && scene.selection.isEmpty)
    }
}

enum BottomPanel: String, CaseIterable, Identifiable {
    case timeline, shading, render
    var id: String { rawValue }
    var title: String {
        switch self {
        case .timeline: return "Timeline"
        case .shading:  return "Shading"
        case .render:   return "Render"
        }
    }
    var icon: String {
        switch self {
        case .timeline: return "timeline.selection"
        case .shading:  return "circle.righthalf.filled"
        case .render:   return "photo"
        }
    }
}

#if DEBUG
// MARK: - `-transform-ops`

extension LayoutWorkspace {
    /// `-transform-ops a,b,…`: the Orientation menu, gizmo drags and their redo
    /// panel, and the Sidebar's Item tab, through the calls the controls make,
    /// once a `-eval64` script has finished. Tokens:
    /// `orient:<GLOBAL|LOCAL|NORMAL|GIMBAL|VIEW|CURSOR|PARENT>` (the menu's
    /// `setOrientation`), `select:A+B`, `edit`, `object`, `view:<persp:d|top>`,
    /// `gizmo:<translate|rotate|scale>:<0|1|2|p0|p1|p2|s>:<amount>` (a drag
    /// through `beginSession`, `resolve`, `snapping`, `apply` and `commit`, as
    /// the viewport's own; a move's amount in the orientation's units, a
    /// turn's in degrees, a scale's a factor), `adjust:<key>=<value>` (a redo
    /// panel row, through `readjust`), `redo-panel` (its title and rows as it
    /// shows them), `sidebar:on|off`, `local` / `global` (the Item tab's
    /// pair), `item:<0|1|2>=<v>` (a Median field, `ItemActions.median`),
    /// `data:<bevel_weight_vert|crease_vert|bevel_weight_edge|crease_edge>=<v>`,
    /// `dims:<0|1|2>=<v>` (a Dimensions field), `item-state` (what the Item
    /// tab and the Data tab read), `undo`, `redo`, `ax`, `steps`. After each it
    /// prints what Blender holds beside what the app shows.
    func runTransformOps() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-transform-ops"), i + 1 < args.count, let bridge else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        var itemIsGlobal = true
        for token in args[i + 1].split(separator: ",").map(String.init) {
            bridge.dismissReport(bridge.report?.id ?? -1)
            refreshOrientation()
            let parts = token.split(separator: ":", maxSplits: 3).map(String.init)
            var said = ""
            switch parts[0] {
            case "orient":
                guard parts.count == 2, let o = TransformOrientation(identifier: parts[1]) else {
                    said = "orient:<TYPE>"; break
                }
                setOrientation(o)
                said = "Blender's slot " + (bridge.capture("print(bpy.context.scene.transform_orientation_slots[0].type)")?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
                    + "; the app holds \(scene.orientation.label) axes \(Self.axesText(scene.orientation.axes))"
                    + (scene.orientation.unavailable.map { " unavailable: \($0)" } ?? "")
            case "select":
                let names = token.dropFirst("select:".count).split(separator: "+").map(String.init)
                for (k, name) in names.enumerated() { bridge.select(Bpy.select(name, only: k == 0)) }
            case "edit":   setEditing(true)
            case "object": setEditing(false)
            case "view":
                if parts.count >= 2, let v = ViewportCamera.Viewpoint(rawValue: parts[1]) { camera.snap(to: v) }
                if parts.count >= 3, parts[1] == "persp", let d = Float(parts[2]) {
                    camera.isOrthographic = false; camera.distance = d
                }
                said = "eye \(camera.eye)"
            case "gizmo":
                said = gizmoToken(parts, bridge: bridge)
            case "adjust":
                let pair = token.dropFirst("adjust:".count).split(separator: "=").map(String.init)
                let before = Self.blenderPlaces(bridge, scene: scene)
                said = "no adjustable operator"
                if pair.count == 2, let v = Double(pair[1]), var op = bridge.adjustable {
                    op[pair[0]] = v
                    said = bridge.readjust(op).map { "re-ran \($0.python)" } ?? "REFUSED"
                }
                said += "; Blender \(before) -> \(Self.blenderPlaces(bridge, scene: scene))"
            case "redo-panel":
                if let op = bridge.adjustable {
                    said = "\(op.name): " + op.parameters.filter { op.isShown($0) }
                        .map { "\($0.label) \($0.display)" }.joined(separator: ", ")
                } else {
                    said = "no redo panel"
                }
            case "sidebar":
                showsSidebar = parts.count < 2 || parts[1] != "off"
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                said = "sidebar \(showsSidebar ? "out" : "in")"
            case "local":  itemIsGlobal = false
            case "global": itemIsGlobal = true
            case "item", "data", "dims":
                let pair = token.dropFirst(parts[0].count + 1).split(separator: "=").map(String.init)
                guard pair.count == 2, let v = Float(pair[1]) else { said = "\(parts[0]):<what>=<value>"; break }
                let outcome: BpyBridge.Outcome?
                switch parts[0] {
                case "item":
                    outcome = Int(pair[0]).map { ItemActions.median(bridge, axis: $0, to: v, global: itemIsGlobal) }
                case "data":
                    let row = ItemDataRow(rawValue: pair[0])
                    let label = ItemActions.state(bridge, global: itemIsGlobal)?.dataRows
                        .first { $0.row == row }?.label ?? pair[0]
                    outcome = row.map { ItemActions.data(bridge, $0, label: label, to: v) }
                default:
                    outcome = (scene.active?.name).flatMap { name in
                        Int(pair[0]).map { ItemActions.dimension(bridge, of: name, axis: $0, to: v) }
                    }
                }
                said = outcome.map { $0.succeeded ? "sent \($0.python)" : "FAILED \($0.error ?? "")" } ?? "nothing sent"
                said += "; " + itemState(bridge, global: itemIsGlobal)
            case "item-state":
                said = itemState(bridge, global: itemIsGlobal)
            case "tap":
                // What a tap on one vertex leaves in Vertex select mode (the
                // viewport's `editTapSelection` with Set): the viewport's
                // selection changed and pending, the redo panel closed —
                // then time for the views' reads (Normal's refresh, the
                // Sidebar's), which hand it to Blender early.
                guard parts.count == 2, let k = Int(parts[1]), scene.mode == .edit else {
                    said = "tap:<vertex>, in Edit Mode"; break
                }
                var selection = EditSelection()
                selection.vertices = [k]
                selection.history = [.vertex(k)]
                scene.editSelection = selection
                scene.editSelectionPending = true
                bridge.noteSelectionChanged()
                try? await Task.sleep(nanoseconds: 800_000_000)
                said = "the viewport holds vertex \(k) (pending: \(scene.editSelectionPending)); Blender's selection "
                    + (bridge.capture("""
                        import bmesh
                        _o = bpy.context.view_layer.objects.active
                        print([v.index for v in bmesh.from_edit_mesh(_o.data).verts if v.select])
                        """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            case "frame":
                // The timeline's own frame change (`TimelineDriver.setFrame`,
                // a capture that moves no revision), then nothing but time:
                // what the gizmo's axes are once the views' keys have had
                // their turn, beside Blender's own for the new frame. Not
                // followed by this loop's refresh, which would hide a key
                // that missed the frame.
                guard parts.count == 2, let frame = Int(parts[1]) else { said = "frame:<n>"; break }
                let driver = TimelineDriver()
                driver.bind(scene: scene, session: session, bridge: bridge)
                let before = Self.axesText(scene.orientation.axes)
                let moved = driver.setFrame(frame)
                try? await Task.sleep(nanoseconds: 800_000_000)
                let blender = bridge.capture(OrientationBpy.report)?.split(separator: "\n").last
                    .flatMap { OrientationState.parse(String($0)) }
                print("[bk] transform-ops \(token): frame set \(moved ? "" : "REFUSED ")to \(scene.frameCurrent); "
                      + "the app's \(scene.orientation.label) axes \(before) -> \(Self.axesText(scene.orientation.axes)); "
                      + "Blender's \(Self.axesText(blender?.axes))")
                fflush(stdout)
                continue
            case "undo": session.performUndo()
            case "redo": session.performRedo()
            case "ax":   AccessibilityDump.print("transform-ops")
            case "steps":
                said = "Blender's undo steps: " + (bridge.capture("""
                    import _blenderkit_undo as _bk_u
                    print([_r[2] + ('*' if _r[3] else '') for _r in (_bk_u.blender_steps() or [])][-10:])
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            default:
                said = "no such token"
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            refreshOrientation()
            print("[bk] transform-ops \(token): \(said); redo panel: \(bridge.adjustable?.name ?? "none"); "
                  + "banner: \(bridge.report.map { "\($0.operation): \($0.message)" } ?? "none")")
            fflush(stdout)
        }
        print("[bk] transform-ops: done"); fflush(stdout)
    }

    /// One gizmo drag through the 3D View's own gesture code
    /// (`MetalViewportView.Coordinator.debugDrag`: `beginGizmo`, `updateGizmo`,
    /// `endGizmo`, in the view on screen), then what Blender holds beside what
    /// the preview showed.
    private func gizmoToken(_ parts: [String], bridge: BpyBridge) -> String {
        guard parts.count == 4, let amount = Float(parts[3]) else { return "gizmo:mode:handle:amount" }
        let mode: TransformGizmo.Mode = parts[1] == "rotate" ? .rotate : parts[1] == "scale" ? .scale : .translate
        let handle: TransformGizmo.Handle
        if let k = Int(parts[2]) { handle = .axis(k) }
        else if parts[2].hasPrefix("p"), let k = Int(parts[2].dropFirst()) { handle = .plane(k) }
        else { handle = .screen }
        var preview: [Float] = [], followers: [Float] = []
        var readout = "", axes = "none", constrained = false, points = false, held = ""
        var moved: [String] = []
        // The commit is a `perform`, which makes a new adjustable operator.
        let generation = bridge.adjustableGeneration
        let began = MetalViewportView.Coordinator.debugDrag(mode: mode, handle: handle, amount: amount) { session, result, blender in
            preview = Self.shownPlaces(scene, session: session)
            followers = Self.watchedPlaces(scene)
            readout = TransformGizmo.readout(result, session: session)
            axes = Self.axesText(simd_float3x3(session.gizmo.axes[0], session.gizmo.axes[1], session.gizmo.axes[2]))
            constrained = blender
            // `-gizmo-mid-shot <file>`: the frame the 3D View draws while
            // the drag is held, into Documents, and the pictures it holds.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-gizmo-mid-shot"), i + 1 < args.count {
                held += MetalViewportView.Coordinator.debugMidDragShot(args[i + 1]) + "; "
            }
            points = session.points != nil
            // An object drag's objects; an edit drag reads the edit mesh.
            moved = session.edit == nil ? session.snapshot.map(\.object.name) : []
            // Mid-drag, the bar's Undo as it presses it: refused while Blender
            // previews the drag (BpySession.constrainedDragOpen), so Blender's
            // active step stays where it was.
            if session.edit == nil && blender {
                let step = { bridge.capture("import _blenderkit_undo as _bk_u\nprint([_r[2] for _r in (_bk_u.blender_steps() or []) if _r[3]][-1:])") ?? "?" }
                let before = step()
                self.session.performUndo()
                held = "\(self.session.gestureHold ?? "no hold"); Undo pressed: step \(before) -> \(step())"
            }
        }
        guard began.hasPrefix("began") else { return began }
        let outcome = bridge.adjustableGeneration == generation ? nil : bridge.lastOutcome
        let followersAfter = Self.watchedPlaces(scene)
        // Blender's places for the objects the drag moved, in the session's
        // order: in Local View Blender's `selected_objects` read here, with no
        // view, also lists selected objects the 3D View does not draw.
        let blender = moved.isEmpty ? Self.blenderPlaces(bridge, scene: scene) : (bridge.capture("""
            _out = []
            for _n in [\(moved.map { Bpy.quote($0) }.joined(separator: ", "))]:
                _m = bpy.data.objects[_n].matrix_world
                _out.append('%.5f %.5f %.5f' % tuple(_m.translation))
                _out.append('%.5f %.5f %.5f %.5f %.5f %.5f' % (*_m.col[0].xyz, *_m.col[1].xyz))
            print(' '.join(_out))
            """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
        let gap = points ? "(points: -points-ops measures them)" : Self.gap(preview, Self.numbers(blender))
        return "\(began); axes \(axes); readout \(readout); "
            + "sent \(outcome.map { $0.succeeded ? $0.python : "FAILED \($0.python): \($0.error ?? "")" } ?? "nothing"); "
            + "preview vs Blender, worst: \(gap)"
            + (constrained ? "; Blender previewed it (constrained), mid-drag hold: \(held); every drawn object's place, "
                + "preview vs after: " + Self.gap(followers, followersAfter) : "")
    }

    private func itemState(_ bridge: BpyBridge, global: Bool) -> String {
        var out = ""
        if scene.mode == .edit, let state = ItemActions.state(bridge, global: global) {
            out += "\(state.medianTitle) \(state.median.map { String(format: "(%.4f, %.4f, %.4f)", $0.x, $0.y, $0.z) } ?? "-") "
                + (global ? "Global" : "Local") + "; "
                + state.dataRows.map { "\($0.label) \(String(format: "%.3f", $0.value))" }.joined(separator: ", ")
        }
        if let obj = scene.active, let d = ItemActions.dimensions(bridge, of: obj.name) {
            out += String(format: " Dimensions (%.4f, %.4f, %.4f)", d.x, d.y, d.z)
                + String(format: " scale (%.4f, %.4f, %.4f)", obj.scale.x, obj.scale.y, obj.scale.z)
        }
        return out
    }

    private static func axesText(_ m: simd_float3x3?) -> String {
        guard let m else { return "none" }
        func v(_ c: SIMD3<Float>) -> String { String(format: "(%.4f, %.4f, %.4f)", c.x, c.y, c.z) }
        return "X \(v(m.columns.0)) Y \(v(m.columns.1)) Z \(v(m.columns.2))"
    }

    /// What the preview showed: the edited mesh's vertices in the world, or
    /// the moving objects' origins, as one list of numbers.
    private static func shownPlaces(_ scene: BKScene, session: TransformGizmo.Session) -> [Float] {
        if let edit = session.edit {
            let m = edit.object.modelMatrix
            return edit.object.mesh.vertices.flatMap { v -> [Float] in
                let w = (m * SIMD4(v.position, 1)).xyz
                return [w.x, w.y, w.z]
            }
        }
        return session.snapshot.flatMap { entry -> [Float] in
            let m = entry.object.modelMatrix
            return [m.columns.3.x, m.columns.3.y, m.columns.3.z,
                    m.columns.0.x, m.columns.0.y, m.columns.0.z, m.columns.1.x, m.columns.1.y, m.columns.1.z]
        }
    }

    /// The same list from Blender: the edit mesh in the world, or the selected
    /// objects' world origins and X and Y axes.
    private static func blenderPlaces(_ bridge: BpyBridge, scene: BKScene) -> String {
        bridge.capture("""
            import bmesh
            _o = bpy.context.view_layer.objects.active
            if _o is not None and _o.mode == 'EDIT' and _o.type == 'MESH':
                _m = _o.matrix_world
                _bm = bmesh.from_edit_mesh(_o.data)
                print(' '.join('%.5f %.5f %.5f' % tuple(_m @ v.co) for v in _bm.verts))
            else:
                _out = []
                for _s in bpy.context.selected_objects:
                    _m = _s.matrix_world
                    _out.append('%.5f %.5f %.5f' % tuple(_m.translation))
                    _out.append('%.5f %.5f %.5f %.5f %.5f %.5f' % (*_m.col[0].xyz, *_m.col[1].xyz))
                print(' '.join(_out))
            """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
    }

    /// `-object-ops view-stats` / `render-stats`: the last frame each took,
    /// to tell the next one pixel by pixel what changed.
    nonisolated(unsafe) static var lastStatsFrame: [String: [UInt8]] = [:]

    /// How a stats frame differs from the last of its kind, which it replaces.
    static func statsAgainstLast(_ key: String, _ bytes: [UInt8]) -> String {
        defer { lastStatsFrame[key] = bytes }
        guard let last = lastStatsFrame[key], last.count == bytes.count else { return "" }
        var differ = 0
        var most = 0
        for k in stride(from: 0, to: bytes.count, by: 4) {
            let dr: Int = abs(Int(bytes[k]) - Int(last[k]))
            let dg: Int = abs(Int(bytes[k + 1]) - Int(last[k + 1]))
            let db: Int = abs(Int(bytes[k + 2]) - Int(last[k + 2]))
            let d: Int = max(dr, dg, db)
            if d > 8 { differ += 1 }
            most = max(most, d)
        }
        let text: String = "; against the last " + key + ": " + String(differ)
        return text + " px differ by more than 8 of 255, at most " + String(most)
    }

    /// Every object's drawn world place, in the scene's order.
    private static func watchedPlaces(_ scene: BKScene) -> [Float] {
        scene.objects.flatMap { o -> [Float] in
            let t = o.modelMatrix.columns.3
            return [t.x, t.y, t.z]
        }
    }

    private static func numbers(_ text: String) -> [Float] {
        text.split(separator: " ").compactMap { Float($0) }
    }

    private static func gap(_ a: [Float], _ b: [Float]) -> String {
        guard a.count == b.count, !a.isEmpty else { return "counts \(a.count) vs \(b.count)" }
        return String(format: "%.2e", zip(a, b).map { abs($0 - $1) }.max() ?? 0)
    }
}
#endif

#if DEBUG
// MARK: - `-relations-ops`

extension LayoutWorkspace {
    /// `-relations-ops a,b,…`: the Outliner's collections, Object ▸
    /// Collection, the Object Constraints tab, the Object menu's Mirror,
    /// Link/Transfer Data, Make Single User, Copy Modifiers, Randomize and
    /// Align rows, and Local View — through the commands their controls send
    /// (`CollectionsBpy`, `ConstraintsBpy`, the `LastOperator` rows,
    /// `LocalViewBpy`, `select(_:)`), once a `-eval64` script has finished.
    /// Collections are named, and looked up in the tree the mirror read, as a
    /// tap finds the row. Tokens:
    /// `select:A+B` (B active), `new:<parent>`, `rename:<name>=<new>`,
    /// `delete:<name>`, `delete-h:<name>`, `toggle:<name>:<exclude|hide|selectable|render>`,
    /// `active:<name>`, `move:<name>`, `link:<name>`, `move-new:<parent>=<name>`,
    /// `link-new:<parent>=<name>`, `con-add:<TYPE>`, `con-del:<name>`, `con-up:<name>`,
    /// `con-down:<name>`, `con-first:<name>`, `con-last:<name>`, `con-set:<name>:<prop>=<python>`,
    /// `con-target:<name>=<object>`, `con-op:<name>:<apply|copy|copy_to_selected|childof_set_inverse|childof_clear_inverse|followpath_path_animate>`,
    /// `mirror:<0|1|2>:<g|l>`, `links:<TYPE>`, `uvs`, `single:<row>`, `modcopy`,
    /// `apply:<all|location|rotation|scale>` (Object ▸ Apply's rows), `randomize`,
    /// `align`, `con-targets:<TYPE>`, `con-copy`, `con-clear`, `adjust:<key>=<value>`,
    /// `redo-panel`, `add:<primitive>`, `local`, `local-remove`, `all`, `invert`, `sel:<Select menu row>`,
    /// `delete-selected` (X), `search:<path>[:<key>=<string>]` (the Operator Search's Run), `frame`, `outliner`,
    /// `gizmo:<mode>:<handle>:<amount>` (as `-transform-ops` has it), `panel:<sheet>`,
    /// `undo`, `redo`, `steps`, `ax`.
    /// After each it prints what Blender holds beside what the app shows.
    func runRelationsOps() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-relations-ops"), i + 1 < args.count, let bridge else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        // A name, or `B/C`: the instance of C under B, for a collection
        // linked into two parents.
        func entry(_ name: String) -> CollectionTree.Entry? {
            guard let tree = scene.collections else { return nil }
            let chain = name.split(separator: "/").map(String.init)
            guard chain.count > 1 else { return tree.entries.first { $0.name == name } }
            return tree.entries.first { e in e.path.map { tree.entry($0)?.name ?? "" } == chain }
        }
        for token in args[i + 1].split(separator: ",").map(String.init) {
            bridge.dismissReport(bridge.report?.id ?? -1)
            let parts = token.split(separator: ":", maxSplits: 2).map(String.init)
            let rest = parts.count > 1 ? String(token.dropFirst(parts[0].count + 1)) : ""
            var said = ""
            var outcome: BpyBridge.Outcome?
            switch parts[0] {
            case "select":
                let names = rest.split(separator: "+").map(String.init)
                outcome = bridge.run(Bpy.objectSelection(names, active: names.last), undo: nil)
            case "new":
                if let e = entry(rest) { outcome = bridge.run(CollectionsBpy.new(inside: e.uid)) } else { said = "no collection \(rest)" }
            case "rename":
                let pair = rest.split(separator: "=").map(String.init)
                if pair.count == 2, let e = entry(pair[0]) { outcome = bridge.run(CollectionsBpy.rename(e.uid, from: e.name, to: pair[1])) }
                else { said = "rename:<name>=<new>" }
            case "delete", "delete-h":
                if let e = entry(rest) { outcome = bridge.run(CollectionsBpy.delete(e.uid, hierarchy: parts[0] == "delete-h")) }
                else { said = "no collection \(rest)" }
            case "toggle":
                let bits = rest.split(separator: ":").map(String.init)
                if bits.count == 2, let e = entry(bits[0]), let tree = scene.collections,
                   let toggle = CollectionsBpy.Toggle(rawValue: bits[1]) {
                    // What the row's button sends: the state it draws, flipped.
                    let drawnOn: Bool
                    switch toggle {
                    case .exclude: drawnOn = !e.excluded
                    case .hide: drawnOn = !e.hidden
                    case .selectable: drawnOn = e.selectable
                    case .render: drawnOn = e.renders
                    }
                    outcome = bridge.run(CollectionsBpy.set(toggle, of: e, in: tree, on: !drawnOn))
                } else { said = "toggle:<name>:<exclude|hide|selectable|render>" }
            case "active":
                if let e = entry(rest), let tree = scene.collections { outcome = bridge.run(CollectionsBpy.setActive(e, in: tree)) }
                else { said = "no collection \(rest)" }
            case "move", "link":
                if let e = entry(rest) { outcome = bridge.run(CollectionsBpy.move(to: e.uid, link: parts[0] == "link")) }
                else { said = "no collection \(rest)" }
            case "move-new", "link-new":
                let pair = rest.split(separator: "=").map(String.init)
                if pair.count == 2, let e = entry(pair[0]) {
                    // The prompt's own path: the name it proposes, then Create.
                    askNewCollection(e.uid, parts[0] == "link-new")
                    said = "prompt proposed \(newCollectionName)"
                    newCollectionName = pair[1]
                    outcome = bridge.run(CollectionsBpy.move(to: e.uid, link: parts[0] == "link-new",
                                                             newCollection: newCollectionName))
                    newCollection = nil
                } else { said = "move-new:<parent>=<name>" }
            case "con-add":
                if let obj = scene.active { outcome = bridge.run(ConstraintsBpy.add(rest, to: obj.name)) }
            case "con-del", "con-up", "con-down", "con-first", "con-last":
                guard let obj = scene.active else { said = "no active object"; break }
                let count = obj.constraints.count
                switch parts[0] {
                case "con-del": outcome = bridge.run(ConstraintsBpy.remove(rest, of: obj.name))
                case "con-up": outcome = bridge.run(ConstraintsBpy.move(rest, of: obj.name, by: -1))
                case "con-down": outcome = bridge.run(ConstraintsBpy.move(rest, of: obj.name, by: 1))
                case "con-first": outcome = bridge.run(ConstraintsBpy.move(rest, of: obj.name, to: 0))
                default: outcome = bridge.run(ConstraintsBpy.move(rest, of: obj.name, to: count - 1))
                }
            case "con-set":
                let bits = rest.split(separator: ":", maxSplits: 1).map(String.init)
                let pair = bits.count == 2 ? bits[1].split(separator: "=", maxSplits: 1).map(String.init) : []
                if let obj = scene.active, pair.count == 2 {
                    outcome = bridge.run(ConstraintsBpy.set(pair[0], of: bits[0], on: obj.name, to: pair[1], undo: pair[0]))
                } else { said = "con-set:<name>:<prop>=<python>" }
            case "con-target":
                let pair = rest.split(separator: "=").map(String.init)
                if let obj = scene.active, !pair.isEmpty {
                    outcome = bridge.run(ConstraintsBpy.setTarget(pair.count > 1 ? pair[1] : nil, of: pair[0], on: obj.name))
                }
            case "con-op":
                let bits = rest.split(separator: ":").map(String.init)
                if let obj = scene.active, bits.count == 2, let op = ConstraintsBpy.Operation(rawValue: bits[1]) {
                    outcome = bridge.run(ConstraintsBpy.operate(op, on: bits[0], of: obj.name))
                } else { said = "con-op:<name>:<operation>" }
            case "mirror":
                let bits = rest.split(separator: ":").map(String.init)
                performObjectRow(.mirror(axis: Int(bits.first ?? "0") ?? 0, local: bits.count > 1 && bits[1] == "l"))
            case "links": performObjectRow(.makeLinksData(rest))
            case "uvs": performObjectRow(.copyUVMaps())
            case "single":
                if let row = LastOperator.SingleUser(rawValue: rest) { performObjectRow(.makeSingleUser(row)) }
                else { said = "single:<object|objectData|objectDataMaterials|materials|objectAnimation|objectDataAnimation>" }
            case "modcopy": performObjectRow(.copyModifiersToSelected())
            // Object ▸ Apply ▸ <all|location|rotation|scale>, as its row runs it.
            case "apply":
                if let what = Bpy.AppliedTransform(rawValue: rest) { applyTransform(what) }
                else { said = "apply:<all|location|rotation|scale>" }
            case "randomize": performObjectRow(.randomizeTransform())
            case "align": performObjectRow(.alignObjects())
            case "con-targets": performObjectRow(.addConstraintWithTargets(rest))
            case "con-copy": performObjectRow(.copyConstraintsToSelected())
            case "con-clear": performObjectRow(.clearObjectConstraints())
            case "adjust":
                let pair = rest.split(separator: "=").map(String.init)
                said = "no adjustable operator"
                if pair.count == 2, let v = Double(pair[1]), var op = bridge.adjustable {
                    op[pair[0]] = v
                    said = bridge.readjust(op).map { "re-ran \($0.python)" } ?? "REFUSED"
                }
            case "redo-panel":
                if let op = bridge.adjustable {
                    said = "\(op.name): " + op.parameters.filter { op.isShown($0) }
                        .map { "\($0.label) \($0.display)" }.joined(separator: ", ")
                } else { said = "no redo panel" }
            case "add":
                // Add ▸ Mesh's row: `perform(LastOperator.add(kind, at: cursor))`.
                if let kind = PrimitiveKind(rawValue: rest) {
                    outcome = bridge.perform(LastOperator.add(kind, at: scene.cursor))
                } else { said = "add:<\(PrimitiveKind.allCases.map(\.rawValue).joined(separator: "|"))>" }
            case "local": outcome = bridge.run(LocalViewBpy.toggle)
            case "local-remove": outcome = bridge.run(LocalViewBpy.removeFrom)
            case "all": select(.all)
            case "invert": select(.invert)
            // Any Select menu row (`SelectMenu.Command(token:)`), through the
            // menu's own `select`, and Delete as X sends it.
            case "sel":
                if let command = SelectMenu.Command(token: rest) { select(command) } else { said = "no such row" }
            case "delete-selected": deleteSelected()
            // More ▸ Operator Search's Run, as its form sends it
            // (`OperatorCatalogue.runCommand` through `bridge.run`):
            // `search:<path>` or `search:<path>:<key>=<string>`.
            case "search":
                let bits = rest.split(separator: ":", maxSplits: 1).map(String.init)
                var arguments: [String: String] = [:]
                if bits.count == 2, let eq = bits[1].firstIndex(of: "=") {
                    arguments[String(bits[1][..<eq])] = String(bits[1][bits[1].index(after: eq)...])
                }
                let json = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                outcome = bridge.run(OperatorCatalogue.runCommand(path: bits.first ?? "", json: json),
                                     undo: bits.first ?? "")
            case "frame":
                said = String(format: "camera target (%.4f, %.4f, %.4f) distance %.4f, viewport %.0f x %.0f",
                              camera.target.x, camera.target.y, camera.target.z, camera.distance,
                              viewportSize.width, viewportSize.height)
            case "outliner":
                said = scene.outlinerTree().map { row -> String in
                    let pad = String(repeating: ".", count: row.depth)
                    switch row.item {
                    case .collection(let e):
                        return pad + "[\(e.name)\(e.active ? "*" : "")\(e.excluded ? " excl" : "")\(e.hidden ? " hid" : "")\(e.selectable ? "" : " unsel")\(e.renders ? "" : " norender")]"
                    case .object(let o):
                        return pad + o.name + (row.excluded ? "(x)" : "") + (o.visible ? "" : "(not drawn)")
                    }
                }.joined(separator: " ")
            case "gizmo":
                // A gizmo drag, as `-transform-ops gizmo:` makes one: through
                // the viewport's own session, preview and commit — with
                // Blender previewing a drag a constraint decides.
                said = gizmoToken(token.split(separator: ":", maxSplits: 3).map(String.init), bridge: bridge)
            case "constrained-preview":
                // The negative control, read by `BpyBridge.beginConstrainedDrag`
                // itself, so it switches the gizmo's and the fields' path.
                BpyBridge.debugSkipConstrainedPreview = rest == "off"
                said = "Blender previews constrained drags: \(!BpyBridge.debugSkipConstrainedPreview)"
            case "panel":
                panel = rest.isEmpty ? nil : rest
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                said = "panel \(panel ?? "none")"
            case "undo": session.performUndo()
            case "redo": session.performRedo()
            case "ax": AccessibilityDump.print("relations-ops")
            case "steps":
                said = "Blender's undo steps: " + (bridge.capture("""
                    import _blenderkit_undo as _bk_u
                    print([_r[2] + ('*' if _r[3] else '') for _r in (_bk_u.blender_steps() or [])][-12:])
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            default:
                said = "no such token"
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let outcome, !outcome.succeeded { said += " FAILED: \(outcome.error ?? "?")" }
            if let report = bridge.report { said += " banner: \(report.operation): \(report.message)" }
            print("[bk] relations-ops \(token): \(said); app \(Self.relationsShown(scene)); Blender \(Self.relationsHeld(bridge))")
            fflush(stdout)
        }
        print("[bk] relations-ops: done"); fflush(stdout)
    }

    /// What the app shows: selection, active, Local View, every object's
    /// drawn state, collections and constraints, the active collection.
    static func relationsShown(_ scene: BKScene) -> String {
        let tree = scene.collections
        let objects = scene.objects.map { o -> String in
            let colls = tree?.collections(holding: o.name).map(\.name).joined(separator: "+") ?? "-"
            let cons = o.constraints.map { "\($0.name)\($0.enabled ? "" : "(off)")@\(LastOperator.number(Double($0.influence)))" }
                .joined(separator: "+")
            let m = o.modelMatrix.columns.3
            let sx = simd_length(SIMD3(o.modelMatrix.columns.0.x, o.modelMatrix.columns.0.y, o.modelMatrix.columns.0.z))
            let det = simd_determinant(o.modelMatrix)
            return "\(o.name){\(scene.selection.contains(o.id) ? "sel," : "")\(o.visible ? "drawn" : "hidden")\(o.outsideLocalView ? ",notlocal" : "")"
                + String(format: ",at %.3f %.3f %.3f,sx %.3f,det %.2f", m.x, m.y, m.z, sx, det)
                + ",in \(colls)" + (cons.isEmpty ? "" : ",cons \(cons)") + "}"
        }.joined(separator: " ")
        let local = scene.localView.map { "local[\($0.objects.sorted().joined(separator: "+"))]" } ?? "no local view"
        return "active \(scene.active?.name ?? "none"); \(local); active collection \(tree?.active?.name ?? "?"); \(objects)"
    }

    /// The same, from Blender.
    static func relationsHeld(_ bridge: BpyBridge) -> String {
        bridge.capture("""
            import _blenderkit_localview as _bk_lv
            _vl = bpy.context.view_layer
            _m = _bk_lv.members()
            _out = ['active ' + (_vl.objects.active.name if _vl.objects.active else 'none'),
                    ('local[' + '+'.join(sorted(_m)) + ']') if _m is not None else 'no local view',
                    'active collection ' + _vl.active_layer_collection.name]
            for _o in bpy.context.scene.objects:
                _t = _o.matrix_world.translation
                _c = '+'.join(c.name for c in _o.users_collection)
                _k = '+'.join(c.name + ('' if c.enabled else '(off)') + '@%g' % round(c.influence, 4) for c in _o.constraints)
                _out.append('%s{%s%s,at %.3f %.3f %.3f,sx %.3f,det %.2f,in %s%s}' % (_o.name, 'sel,' if _o.select_get() else '',
                    'visible' if _o.visible_get() else 'hidden', _t.x, _t.y, _t.z, _o.matrix_world.col[0].xyz.length,
                    _o.matrix_world.determinant(), _c, (',cons ' + _k) if _k else ''))
            _cl = []
            def _walk(_l, _d):
                _c = _l.collection
                _cl.append('.' * _d + '[' + _l.name + (' excl' if _l.exclude else '') + (' hid' if _l.hide_viewport else '')
                           + (' unsel' if _c.hide_select else '') + (' norender' if _c.hide_render else '') + ']'
                           + ','.join(o.name for o in _c.objects))
                for _ch in _l.children:
                    _walk(_ch, _d + 1)
            _walk(_vl.layer_collection, 0)
            print('; '.join(_out) + '; tree ' + ' '.join(_cl))
            """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
    }
}
#endif

// MARK: - `-textimage-ops`

#if DEBUG
extension LayoutWorkspace {
    /// `-textimage-ops a,b,…` (round 4, group 8): a text object's Body Text
    /// and Data tab rows, Tab on a text, Add ▸ Image ▸ Reference... and
    /// Background..., the Empty panel's image rows, and what the 3D View
    /// draws for the pictures — through the calls the controls make, once a
    /// `-eval64` script has finished. Tokens:
    /// `select:<name>`, `add-text`, `body:<text>` (`\n` for a new line; the
    /// field's own end-of-edit: `NameDraft` then `TextBpy.setBody`),
    /// `text:<key>=<number or ID>` (a Data tab row), `tab` (whether Tab opened
    /// the Body Text sheet, then closes it), `image-ref:<file>`,
    /// `image-bg:<file>`, `image-plane:<file>` (`BpyBridge.addReferenceImage`,
    /// the pickers' call, which converts the file as it converts theirs),
    /// `empty:<key>=<python>` (an Empty panel row on the active object),
    /// `view:<top|front|back|right|left|persp|ortho>`, `orbit:<azimuth°>:<elevation°>`,
    /// `images` (what `ImageEmptyDraw` draws for this view), `capture:<file.png>`
    /// (the 3D View's frame, read back, `ViewportRenderer.captureFrame`, with
    /// how many pixels differ from the background), `culling:old|blender`
    /// (`ViewportRenderer.surfaceCull`'s negative control),
    /// `undo`, `redo`, `steps`. After each it prints what the app shows beside
    /// what Blender holds for the active object.
    func runTextImageOps() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-textimage-ops"), i + 1 < args.count, let bridge else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        for token in args[i + 1].split(separator: ",").map(String.init) {
            bridge.dismissReport(bridge.report?.id ?? -1)
            let head = token.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = head.count > 1 ? head[1] : ""
            var said = ""
            var outcome: BpyBridge.Outcome?
            switch head[0] {
            case "select":
                outcome = bridge.run(Bpy.objectSelection([rest], active: rest), undo: nil)
            case "add-text":
                outcome = bridge.add(.text, at: scene.cursor, view: camera)
            case "body":
                guard let obj = scene.active, case .text(let settings)? = obj.dataSettings else {
                    said = "the active object shows no text"
                    break
                }
                let typed = rest.replacingOccurrences(of: "\\n", with: "\n")
                if let text = NameDraft(text: typed).ending(over: settings.body) {
                    outcome = bridge.run(TextBpy.setBody(text, object: obj.name), undo: TextBpy.bodyUndo)
                } else {
                    said = "unchanged, nothing sent"
                }
            case "text":
                let pair = rest.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, let obj = scene.active,
                      let label = TextSettings.rows.first(where: { $0.key == pair[0] })?.label else {
                    said = "text:<key>=<value> on a text object"
                    break
                }
                let python = Float(pair[1]).map { TextBpy.python(pair[0], $0) } ?? "'\(pair[1])'"
                outcome = bridge.run(TextBpy.set(pair[0], to: python, object: obj.name), undo: label)
            case "tab":
                toggleEditing()
                try? await Task.sleep(nanoseconds: 800_000_000)
                said = "Body Text sheet " + (bodyTextObject.map { "opened on \($0.name)" } ?? "not opened")
                    + "; mode \(scene.mode.bpyMode)"
                bodyTextObject = nil
            case "image-ref", "image-bg", "image-plane":
                let url = URL(fileURLWithPath: rest)
                guard let data = try? Data(contentsOf: url) else { said = "cannot read \(rest)"; break }
                let kind: ReferenceImages.Kind = head[0] == "image-ref" ? .reference
                    : head[0] == "image-bg" ? .background : .plane
                outcome = bridge.addReferenceImage(kind, data: data, name: url.lastPathComponent,
                                                   at: scene.cursor, view: camera)
            case "empty":
                let pair = rest.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, let obj = scene.active else { said = "empty:<key>=<python>"; break }
                outcome = bridge.run(ReferenceImages.set(pair[0], to: pair[1], object: obj.name), undo: pair[0])
            case "view":
                if let viewpoint = ViewportCamera.Viewpoint(rawValue: rest) {
                    camera.snap(to: viewpoint)
                } else {
                    camera.isOrthographic = rest == "ortho"
                }
                said = "camera \(camera.isOrthographic ? "orthographic" : "perspective") eye \(camera.eye)"
            case "orbit":
                let degrees = rest.split(separator: ":").compactMap { Float($0) }
                if degrees.count == 2 {
                    camera.azimuth = degrees[0] * .pi / 180
                    camera.elevation = degrees[1] * .pi / 180
                }
                said = "camera eye \(camera.eye)"
            case "images":
                let view = OverlayView(camera: camera, size: CGSize(width: 800, height: 600))
                let quads = ImageEmptyDraw.quads(in: scene, view: view)
                said = "\(quads.count) pictures drawn: " + quads.map {
                    "\($0.object) pass \($0.pass) blend \($0.alphaBlend) tint \($0.tint) file \(($0.file as NSString).lastPathComponent)"
                }.joined(separator: " | ")
                for obj in scene.objects {
                    guard case .empty(let e)? = obj.overlayDisplay, e.kind == .image else { continue }
                    said += "; \(obj.name): frame \(e.frameVisible(perspective: view.isPerspective)) "
                        + "picture \(e.pictureVisible(world: obj.modelMatrix, view: view)) depth \(e.depth.rawValue) "
                        + "side \(e.side.rawValue) alpha \(e.useAlpha) \(e.color.w) data \(e.imageHasData)"
                }
            case "capture":
                guard let device = MTLCreateSystemDefaultDevice(),
                      let renderer = ViewportRenderer(device: device, scene: scene, camera: camera),
                      let frame = renderer.captureFrame(points: CGSize(width: 800, height: 600), scale: 1,
                                                        clear: MTLClearColor(red: 0.188, green: 0.188,
                                                                             blue: 0.188, alpha: 1))
                else { said = "capture failed"; break }
                said = Self.writePNG(frame, to: rest)
                // How much of the frame is not the background (0.188 grey,
                // 48 in a byte): what the surfaces and overlays cover.
                var covered = 0, left = 0
                for k in stride(from: 0, to: frame.rgba.count, by: 4)
                where abs(Int(frame.rgba[k]) - 48) + abs(Int(frame.rgba[k + 1]) - 48) + abs(Int(frame.rgba[k + 2]) - 48) > 6 {
                    covered += 1
                    if (k / 4) % frame.width < frame.width / 2 { left += 1 }
                }
                said += "; \(covered) of \(frame.width * frame.height) px differ from the background "
                    + "(left half \(left), right half \(covered - left))"
                let view = OverlayView(camera: camera, size: CGSize(width: 800, height: 600))
                // The centres of the picture's four quarters, bottom left,
                // bottom right, top left, top right (uv from the frame's
                // bottom-left corner), where the view shows them: a picture
                // with four colours tells a turn or a flip from the right way
                // up, which one with two halves could not (round 4's review).
                for quad in ImageEmptyDraw.quads(in: scene, view: view) {
                    for (u, v) in [(Float(0.25), Float(0.25)), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                        let c = quad.corners
                        let bottom = c[0] + (c[1] - c[0]) * u, top = c[3] + (c[2] - c[3]) * u
                        guard let p = view.project(bottom + (top - bottom) * v) else { continue }
                        let x = min(max(Int(p.x), 0), frame.width - 1), y = min(max(Int(p.y), 0), frame.height - 1)
                        let k = (y * frame.width + x) * 4
                        said += "; \(quad.object) uv (\(u), \(v)) at (\(x), \(y)) is RGB \(frame.rgba[k]) \(frame.rgba[k + 1]) \(frame.rgba[k + 2])"
                    }
                }
                // Control: the same pixel with the overlays off (no pictures).
                if let first = ImageEmptyDraw.quads(in: scene, view: view).first,
                   let p = view.project(first.corners[0] + (first.corners[1] - first.corners[0]) * 0.25
                                        + (first.corners[3] - first.corners[0]) * 0.5) {
                    var off = ViewportOptions()
                    off.showOverlays = false
                    if let device = MTLCreateSystemDefaultDevice(),
                       let bare = ViewportRenderer(device: device, scene: scene, camera: camera) {
                        bare.options = off
                        if let plain = bare.captureFrame(points: CGSize(width: 800, height: 600), scale: 1,
                                                         clear: MTLClearColor(red: 0.188, green: 0.188, blue: 0.188, alpha: 1)) {
                            let x = min(max(Int(p.x), 0), plain.width - 1), y = min(max(Int(p.y), 0), plain.height - 1)
                            let k = (y * plain.width + x) * 4
                            said += "; control, overlays off: (\(x), \(y)) is RGB \(plain.rgba[k]) \(plain.rgba[k + 1]) \(plain.rgba[k + 2])"
                        }
                    }
                }
            // `culling:old` / `culling:blender`, as `-object-ops` has them,
            // so a capture before and after is one run.
            case "culling":
                ViewportRenderer.debugCullBackFaces = rest == "old"
                said = "surface passes cull \(ViewportRenderer.surfaceCull == .back ? "back faces" : "nothing")"
            case "undo": session.performUndo()
            case "redo": session.performRedo()
            case "steps":
                said = "Blender's undo steps: " + (bridge.capture("""
                    import _blenderkit_undo as _bk_u
                    print([_r[2] + ('*' if _r[3] else '') for _r in (_bk_u.blender_steps() or [])][-10:])
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?")
            default:
                said = "no such token"
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let outcome, !outcome.succeeded { said += " FAILED: \(outcome.error ?? "?")" }
            if let report = bridge.report { said += " banner: \(report.operation): \(report.message)" }
            if head[0] == "text" || head[0] == "body" { said += "; " + BudgetProbe.report(bridge) }
            print("[bk] textimage-ops \(token): \(said); app \(Self.textImageShown(scene)); Blender \(Self.textImageHeld(bridge))")
            fflush(stdout)
        }
        print("[bk] textimage-ops: done"); fflush(stdout)
    }

    /// The active object as the app shows it: a text's body and settings, an
    /// image empty's picture settings, the drawn vertex count.
    static func textImageShown(_ scene: BKScene) -> String {
        guard let obj = scene.active else { return "no active object" }
        var out = "\(obj.name) \(obj.blenderType) \(obj.mesh.vertices.count) verts"
        if case .text(let t)? = obj.dataSettings {
            out += " body=\(t.body.debugDescription) " + TextSettings.rows.map { "\($0.key)=\(t.values[$0.key] ?? "-")" }
                .joined(separator: " ")
        }
        if case .empty(let e)? = obj.overlayDisplay {
            out += " \(e.kind.rawValue) image=\(e.imageName) data=\(e.imageHasData) depth=\(e.depth.rawValue) "
                + "side=\(e.side.rawValue) ortho=\(e.showOrthographic) persp=\(e.showPerspective) "
                + "axis=\(e.onlyAxisAligned) alpha=\(e.useAlpha) opacity=\(e.color.w) size=\(e.size) "
                + "offset=\(e.imageOffset) file=\((e.imageFile as NSString).lastPathComponent)"
        }
        return out
    }

    /// The same, read from Blender.
    static func textImageHeld(_ bridge: BpyBridge) -> String {
        bridge.capture("""
            import bpy
            _o = bpy.context.view_layer.objects.active
            if _o is None:
                print('no active object')
            elif _o.type == 'FONT':
                _d = _o.data
                _e = _o.evaluated_get(bpy.context.evaluated_depsgraph_get())
                _m = _e.to_mesh()
                print(_o.name, _o.mode, len(_m.vertices), 'verts body=%r' % _d.body, ' '.join('%s=%s' % (_k, getattr(_d, _k)) for _k in ('resolution_u', 'fill_mode', 'offset', 'extrude', 'bevel_depth', 'bevel_resolution', 'size', 'shear', 'align_x', 'align_y', 'space_character', 'space_word', 'space_line', 'offset_x', 'offset_y')))
                _e.to_mesh_clear()
            elif _o.type == 'EMPTY':
                _i = _o.data
                print(_o.name, _o.empty_display_type, 'image=%s' % (_i.name if _i else None), 'packed=%s' % (bool(_i.packed_file) if _i else None), 'size=%s' % ((tuple(_i.size) if _i else None),), 'depth=%s side=%s ortho=%s persp=%s axis=%s alpha=%s opacity=%.3f dsize=%.3f offset=%s rot=%s' % (_o.empty_image_depth, _o.empty_image_side, _o.show_empty_image_orthographic, _o.show_empty_image_perspective, _o.show_empty_image_only_axis_aligned, _o.use_empty_image_alpha, _o.color[3], _o.empty_display_size, tuple(round(_c, 3) for _c in _o.empty_image_offset), tuple(round(_c, 3) for _c in _o.rotation_euler)))
            else:
                print(_o.name, _o.type)
            """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
    }

    static func writePNG(_ frame: (width: Int, height: Int, rgba: [UInt8]), to path: String) -> String {
        var pixels = frame.rgba
        let written: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: frame.width, height: frame.height,
                                          bitsPerComponent: 8, bytesPerRow: frame.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                    "public.png" as CFString, 1, nil)
            else { return false }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination)
        }
        return written ? "captured \(frame.width) x \(frame.height) to \(path)" : "could not write \(path)"
    }
}
#endif

#if DEBUG
extension BKObject {
    /// DEBUG launch hooks (`-object-ops normals`, `-sculpt-stroke`): the
    /// normals the 3D View shades this mesh with (`MeshData.shadingNormal`),
    /// corner by corner, against the corner normals Blender's Solid view
    /// draws, read from Blender's evaluated mesh; and, as the control, the
    /// vertex normals the 3D View drew before against the same. Only for the
    /// active object, which is the one the capture reads.
    func shadingReport(_ bridge: BpyBridge) -> String {
        // The comparison builds a Python float per corner coordinate, and
        // Python keeps it: 219 MB for a 378,008-vertex mesh, which then read
        // as the app's own memory in every dense measurement.
        guard mesh.indices.count <= 300_000 else { return "not compared, \(mesh.indices.count) corners" }
        let held = bridge.capture("""
            import json
            _o = bpy.context.view_layer.objects.active
            if _o.mode == 'EDIT':
                _o.update_from_editmode()
            _e = _o.evaluated_get(bpy.context.evaluated_depsgraph_get())
            _m = _e.to_mesh()
            _m.calc_loop_triangles()
            _hidden = _o.mode in ('EDIT', 'SCULPT')
            _n = [round(_c, 6) for _t in _m.loop_triangles
                  if not (_hidden and _m.polygons[_t.polygon_index].hide)
                  for _l in _t.loops for _c in _m.corner_normals[_l].vector]
            print(json.dumps({'domain': _m.normals_domain, 'n': _n}))
            _e.to_mesh_clear()
            """) ?? ""
        guard let data = held.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let domain = json["domain"] as? String,
              let flat = (json["n"] as? [NSNumber])?.map(\.floatValue) else {
            return "Blender's corner normals unread: \(held)"
        }
        guard flat.count == 3 * mesh.indices.count else {
            return "Blender has \(flat.count / 3) triangle corners, the app \(mesh.indices.count)"
        }
        // atan2 in doubles: acos of a Float dot cannot tell 0° from 0.028°.
        func degrees(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
            let x = SIMD3<Double>(a), y = SIMD3<Double>(b)
            return Float(atan2(simd_length(simd_cross(x, y)), simd_dot(x, y)) * 180 / .pi)
        }
        var shaded: Float = 0, byVertex: Float = 0
        for c in mesh.indices.indices {
            let blender = SIMD3(flat[3 * c], flat[3 * c + 1], flat[3 * c + 2])
            shaded = max(shaded, degrees(mesh.shadingNormal(corner: c), blender))
            byVertex = max(byVertex, degrees(mesh.vertices[Int(mesh.indices[c])].normal, blender))
        }
        return "Blender's \(domain) normals; the 3D View shades \(name) by its "
            + "\(mesh.shadingFits ? "\(mesh.shadingDomain)" : "vertex") normals, \(mesh.indices.count) corners, "
            + "worst \(String(format: "%.4f", shaded))° from Blender's; "
            + "control, the vertex normals: worst \(String(format: "%.4f", byVertex))°"
    }
}
#endif

/// Whether a horizontal scroll view shows its content's end, for the fade
/// that says a header runs on past the screen (`LayoutWorkspace.headerRow`).
/// iOS 17 cannot tell, and keeps the fade while the content is wider than the
/// view.
struct ScrolledToEnd: ViewModifier {
    @Binding var atEnd: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.x + g.containerSize.width >= g.contentSize.width - 2
            } action: { _, end in atEnd = end }
        } else {
            content
        }
    }
}

// MARK: - Test All Features

extension LayoutWorkspace {
    /// The functions of this view Test All Features calls as its controls
    /// do, which live in its private state: the toolbar's tool (`choose`),
    /// the mode menu's Weight Paint and Vertex Paint (`enterPaintMode`), and
    /// Viewport Shading and X-Ray, set as their menu rows set them, and the
    /// view's camera, which its gestures move. Thin wrappers, nothing more
    /// (`FeatureTestRunner`).
    var featureTestDoor: FeatureTestLayoutDoor {
        FeatureTestLayoutDoor(camera: { camera },
                              setCamera: { camera = $0 },
                              choose: { choose($0) },
                              enterPaintMode: { enterPaintMode($0) },
                              setShading: { shading = $0 },
                              shading: { shading },
                              setXRay: { options.xray = $0 },
                              tool: { tool },
                              pressKey: { ViewportKey.pressViewKey($0, viewportKeys) },
                              openMenu: { popupMenu },
                              closeMenu: { popupMenu = nil })
    }
}

/// The 3D View's bottom row: the active object's name, and what the drag under
/// way is doing ("Orbit  40°, 25°"). A view of its own so that a drag, which
/// changes the readout every step, redraws this row and not the whole 3D View
/// (`MetalViewportView.Coordinator.moveCamera`).
/// The 3D View's status row: what a finger does here with the tool in hand,
/// as Blender's status bar says what each mouse button does — a tap, a drag,
/// two fingers, a pinch — in Blender's words, and while a drag runs, its
/// readout. On a touchscreen the gestures are what nothing on the screen
/// shows (Blender's iPad design adds "a helper overlay with curated
/// shortcuts" for the same reason). The active object's name it showed is in
/// the view's own text now (`ViewportInfoText`).
struct ViewportInfoRow: View {
    var scene: BKScene
    var tool: ActiveTool
    var keys = ScreenModifiers.shared
    var modal = ModalTransformState.shared
    /// Window ▸ Show Status Bar, in the app's Preferences. Off, the row is
    /// drawn only while it has something running to say: G, R or S, or a
    /// drag's readout.
    @AppStorage(ViewportInfoRow.shownKey) private var shown = true
    static let shownKey = "bl_show_status_bar"

    var body: some View {
        if shown || modal.shown != nil || scene.dragReadout != nil { row }
    }

    private var row: some View {
        VStack {
            Spacer()
            HStack(spacing: 18) {
                if let shown = modal.shown {
                    // G, R or S: its header, then its keys, as Blender's
                    // status bar lists the modal map's.
                    if let readout = scene.dragReadout {
                        Text(readout).font(.system(size: 13, design: .monospaced)).lineLimit(1).fixedSize()
                    }
                    let all = modalHints(shown)
                    ViewThatFits(in: .horizontal) {
                        ForEach((0...all.count).reversed(), id: \.self) { count in
                            hintRow(Array(all.prefix(count)))
                        }
                    }
                } else if let readout = scene.dragReadout {
                    Text(readout).font(.system(size: 13, design: .monospaced))
                } else {
                    // As many as fit, the most useful first: a narrow view
                    // (an iPad held upright, the editors open) drops the last.
                    let all = hints
                    ViewThatFits(in: .horizontal) {
                        ForEach((1...all.count).reversed(), id: \.self) { count in
                            hintRow(Array(all.prefix(count)))
                        }
                    }
                }
                Spacer(minLength: 0)
                HairShownLabel(scene: scene)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(BTheme.header.opacity(0.9))
            .helpAnchor(.statusRow)
        }
        .allowsHitTesting(false)
    }

    struct Hint { var gesture: String; var action: String }

    private func hintRow(_ hints: [Hint]) -> some View {
        HStack(spacing: 18) {
            ForEach(hints, id: \.gesture) { hint in
                HStack(spacing: 6) {
                    Text(hint.gesture)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BTheme.textDim)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(BTheme.textDim.opacity(0.6), lineWidth: 1))
                    Text(hint.action).font(.system(size: 12))
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
    }

    /// While G, R or S runs: Blender's modal map, a finger's gestures first.
    func modalHints(_ shown: ModalTransformState.Shown) -> [Hint] {
        // Ctrl+M: nothing follows the pointer and nothing is typed
        // (`applyMirror`'s "Select a mirror axis").
        if shown.mode == .mirror {
            return [Hint(gesture: "X Y Z", action: "Axis"), Hint(gesture: "Shift X Y Z", action: "Plane"),
                    Hint(gesture: "Tap", action: "Confirm"), Hint(gesture: "Esc", action: "Cancel")]
        }
        var hints = [Hint(gesture: "Drag", action: shown.mode.label),
                     Hint(gesture: "Tap", action: "Confirm"),
                     Hint(gesture: "Esc", action: "Cancel")]
        if shown.mode.takesConstraint {
            hints += [Hint(gesture: "X Y Z", action: "Axis"), Hint(gesture: "Shift X Y Z", action: "Plane")]
        }
        // Blender's modal map: R again for Trackball and back, G again in
        // Edit Mode for Edge Slide and back.
        switch shown.mode {
        case .rotate:    hints.append(Hint(gesture: "R", action: "Trackball"))
        case .trackball: hints.append(Hint(gesture: "R", action: "Rotate"))
        case .translate where shown.canSlide: hints.append(Hint(gesture: "G", action: "Edge Slide"))
        case .edgeSlide, .vertexSlide:
            // Blender's slide status (`edge_slide_status`): Clamp, Even, Flipped.
            hints += [Hint(gesture: "G", action: "Move"), Hint(gesture: "C", action: "Clamp"),
                      Hint(gesture: "E", action: "Even"), Hint(gesture: "F", action: "Flipped")]
        default: break
        }
        hints += [Hint(gesture: "0–9", action: "Value"), Hint(gesture: "Shift", action: "Precision")]
        // PROPORTIONAL_SIZE_UP and _DOWN, with proportional editing on.
        if shown.proportional { hints.append(Hint(gesture: "Page Up/Down", action: "Proportional Size")) }
        if shown.mode.takesConstraint || shown.mode == .trackball {
            hints.append(Hint(gesture: "Ctrl", action: "Snap Invert"))
        }
        return hints
    }

    /// The gestures and what they do, by the tool (MetalViewportView's
    /// `handleTap`, `handleOrbit`, `handlePan`, `handlePinch`).
    var hints: [Hint] {
        let select = keys.shift ? "Toggle Selection" : "Select"
        var hints: [Hint]
        switch tool {
        case .boxSelect:    hints = [Hint(gesture: "Tap", action: select), Hint(gesture: "Drag", action: "Box Select")]
        case .circleSelect: hints = [Hint(gesture: "Tap", action: select), Hint(gesture: "Drag", action: "Circle Select")]
        case .lassoSelect:  hints = [Hint(gesture: "Tap", action: select), Hint(gesture: "Drag", action: "Lasso Select")]
        case .move, .rotate, .scale, .transform:
            hints = [Hint(gesture: "Tap", action: select),
                     Hint(gesture: "Drag the selection", action: tool.label),
                     Hint(gesture: "Drag elsewhere", action: "Rotate View")]
        case .cursor:  hints = [Hint(gesture: "Tap", action: "Set 3D Cursor"), Hint(gesture: "Drag", action: "Rotate View")]
        case .measure: hints = [Hint(gesture: "Drag", action: "Measure")]
        // Draw Mode: Blender's Brush Stroke keymap — the stroke, and Ctrl's
        // `brush_toggle='ERASE'`.
        case .gpDraw:  hints = [Hint(gesture: "Drag", action: "Draw"), Hint(gesture: "Ctrl Drag", action: "Erase")]
        case .gpErase: hints = [Hint(gesture: "Drag", action: "Erase")]
        case .gpLine, .gpBox, .gpCircle: hints = [Hint(gesture: "Drag", action: tool.label)]
        // A Grease Pencil object's Sculpt Mode: Blender's keymap there — the
        // stroke, Ctrl's `mode='INVERT'` and Shift's `mode='SMOOTH'`.
        case .gpSculpt: hints = [Hint(gesture: "Drag", action: "Sculpt"), Hint(gesture: "Ctrl Drag", action: "Invert"),
                                 Hint(gesture: "Shift Drag", action: "Smooth")]
        // Sculpt Mode: a drag is the brush's stroke, or the tool's gesture.
        // Blender's filters: the drag's distance to the right is the strength.
        case .meshFilter: hints = [Hint(gesture: "Drag left or right", action: tool.label)]
        case .colorFilter, .clothFilter: hints = [Hint(gesture: "Drag left or right", action: tool.label)]
        case .faceSetEdit, .maskByColor: hints = [Hint(gesture: "Tap", action: tool.label)]
        case .sculptMove, .sculptRotate, .sculptScale, .sculptTransformTool: hints = [Hint(gesture: "Drag", action: tool.label)]
        // Hair's Sculpt Mode, by the brush in hand.
        case _ where scene.mode == .sculptCurves:
            hints = CurvesSculptTools.hints(tool, scene.curvesSculpt).map { Hint(gesture: $0.gesture, action: $0.action) }
        case _ where scene.mode == .sculpt && tool.sculptGesture != nil:
            hints = [Hint(gesture: "Drag", action: tool.label)]
        case _ where scene.mode == .sculpt:
            // A finger's drag that starts off the mesh turns the view
            // (`brushOrbit`); nothing said so (GitHub issue 12).
            hints = [Hint(gesture: "Drag", action: "Sculpt"), Hint(gesture: "Drag elsewhere", action: "Rotate View"),
                     Hint(gesture: "Ctrl Drag", action: "Invert"), Hint(gesture: "Shift Drag", action: "Smooth")]
        default:       hints = [Hint(gesture: "Tap", action: select), Hint(gesture: "Drag", action: "Rotate View")]
        }
        return hints + [Hint(gesture: "Two fingers", action: "Move View"), Hint(gesture: "Pinch", action: "Zoom")]
    }
}


/// Calls `enter` when what the UV Editing tab waits on changes: the active
/// object, Blender's backend coming up, a script's run ending.
private struct UVTabEditWatch: View {
    let active: UUID?
    let real: Bool
    let running: Bool
    let on: Bool
    let waits: Bool
    let enter: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: active) { _, _ in if on { enter() } }
            .onChange(of: real) { _, now in if on, now { enter() } }
            .onChange(of: running) { _, now in if on, !now, waits { enter() } }
    }
}
