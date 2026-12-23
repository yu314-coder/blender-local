import Foundation

/// Blender's active tool, chosen in the toolbar (the T-panel).
///
/// The list and its grouping come from Blender's own tool registry — the
/// `_tools` table on the VIEW_3D `ToolSelectPanelHelper`, read out of
/// Blender 5.2.1 rather than from memory. Which tools appear depends on the
/// mode, so Sculpt shows brushes where Object shows transforms.
public enum ActiveTool: String, CaseIterable, Identifiable {
    // Generic, present in every mode.
    case select, boxSelect, circleSelect, lassoSelect
    case cursor
    case move, rotate, scale, transform
    case annotate, measure

    // Add Primitive, which Blender offers in Object, Edit and Sculpt.
    case addCube, addCone, addCylinder, addUVSphere, addIcoSphere

    // Edit Mode, on a mesh.
    case extrudeRegion, insetFaces, bevel, loopCut, knife, polyBuild, spin
    case smoothTool, randomize, edgeSlide, shrinkFatten, shear, ripRegion

    // Sculpt: the toolbar here is the brush list.
    case sculptDraw, sculptInflate, sculptSmooth, sculptFlatten, sculptGrab, sculptPinch
    case boxMask, boxHide, boxFaceSet, meshFilter, lineProject
    // The rest of Blender's Sculpt Mode gesture tools (2026-11-27).
    case lassoMask, lineMask, lassoHide, lassoFaceSet, boxTrim, lassoTrim
    case lineHide, lineFaceSet, lineTrim, polylineMask, polylineHide, polylineFaceSet, polylineTrim
    // Color Filter, Edit Face Set, Mask by Color, and the toolbar's Move,
    // Rotate and Scale as Sculpt Mode has them (the unmasked vertices about
    // the pivot): compared against desktop 5.2.1's toolbar, 2026-11-27.
    case colorFilter, faceSetEdit, maskByColor, sculptMove, sculptRotate, sculptScale
    // Cloth Filter: a drag Blender follows with its mouse only; the app's Blender
    // is built to run it (python-ios-lib's bpy_ios_sculpt.patch), 2026-11-29.
    case clothFilter
    // Sculpt Mode's Transform: the gizmo of Move with Rotate's rings round it.
    case sculptTransformTool
    // Blender's Annotate Line and Annotate Eraser, beside Annotate.
    case annotateLine, annotatePolygon, annotateEraser

    // Vertex / Weight / Texture paint.
    case paintDraw, paintBlur, paintAverage, paintSmear
    case gradient, sampleWeight, paintFill, paintClone

    // Grease Pencil Draw Mode (`PAINT_GREASE_PENCIL`'s toolbar, 5.2.1: Draw
    // and Erase, each with Blender's brushes).
    case gpDraw, gpErase
    // Draw Mode's primitives (`builtin.line`, `builtin.box`, `builtin.circle`):
    // the shape dragged out, made with the brush as a stroke is.
    case gpLine, gpBox, gpCircle
    // A Grease Pencil object's Sculpt Mode (`SCULPT_GREASE_PENCIL`): the
    // Brush tool, for whichever of Blender's sculpt brushes is active.
    case gpSculpt
    // A Curves (hair) object's Sculpt Mode (`SCULPT_CURVES`), the toolbar of
    // 5.2.1: Brush for the brushes that shape hair, and a tool each for
    // Selection Paint, Density, Add and Delete.
    case curvesBrush, curvesSelect, curvesDensity, curvesAdd, curvesDelete

    public var id: String { rawValue }

    /// Tools with behaviour behind them. The rest are drawn disabled, the way
    /// Blender greys out what does not apply, rather than looking live and
    /// doing nothing when tapped.
    public var isImplemented: Bool {
        switch self {
        case .select, .move, .rotate, .scale, .transform:
            return true
        // Circle and Lasso waited on "a screen-space selection pass". Box
        // select had one for objects; `RegionSelect` is one for all three,
        // elements included, and hides what the surface hides unless X-Ray is
        // on, as Blender's selection buffer does.
        case .boxSelect, .circleSelect, .lassoSelect:
            return true
        case .addCube, .addCone, .addCylinder, .addUVSphere, .addIcoSphere:
            return true
        case .extrudeRegion, .insetFaces, .smoothTool, .randomize:
            return true
        // Bevel was greyed out with "needs a half-edge mesh structure". That
        // was true when the app had its own Swift mesh engine; Blender's own
        // BMesh has been doing the work for a while, and the Mesh menu has
        // been offering the same operator all along. Measured in Blender
        // 5.2.1 in background mode: bevel takes a cube from 8 vertices to 56.
        case .bevel:
            return true
        // Spin: measured taking a cube from 8 vertices to 56 in Blender 5.2.1
        // without a window. Its axis and centre are redo-panel fields here,
        // because Blender's own choice — the view axis — needs a view.
        case .spin:
            return true
        // Blender's Loop Cut (Ctrl+R) and Knife (K) are modal and need a
        // pointer; the app picks the edge and draws the path itself and hands
        // Blender the call the modal half makes — `loopcut_slide` with the
        // picked edge, `knife_project` along the path — under the borrowed
        // 3D View (CutTools.swift, docs/blender-local.md 2026-10-18).
        case .loopCut, .knife:
            return true
        // The Cursor and Measure were greyed for want of "a placeable 3D
        // cursor gizmo" and "a ruler gizmo": `view3d.cursor3d` answers
        // PASS_THROUGH without a window and `view3d.ruler_add` fails its poll
        // even under the borrowed 3D View (round 3's review). The Cursor is
        // Blender's click ported (`_blenderkit_cursor.place`, held to
        // Blender's own invoke in 4,146 cases) and its drag Blender's own
        // translate of the cursor; the Measure tool's rulers are the app's
        // overlay, built as Blender's gizmo behaves (CursorTool.swift,
        // Ruler.swift, docs/blender-local.md 2026-10-19).
        case .cursor, .measure, .annotate, .annotateLine, .annotatePolygon, .annotateEraser:
            return true
        case .sculptDraw, .sculptInflate, .sculptSmooth, .sculptFlatten,
             .sculptGrab, .sculptPinch:
            return true
        // These waited on "per-vertex masks and face sets", which the
        // simulator's stand-in never had. Blender has them: each is its own
        // gesture operator, executed over the region the drag covered
        // (`_blenderkit_sculpt.gesture`, measured headless in 5.2.1).
        case .boxMask, .lassoMask, .lineMask, .boxHide, .lassoHide, .boxFaceSet, .lassoFaceSet,
             .boxTrim, .lassoTrim, .lineProject, .meshFilter,
             .colorFilter, .faceSetEdit, .maskByColor, .sculptMove, .sculptRotate, .sculptScale,
             .clothFilter, .sculptTransformTool,
             .lineHide, .lineFaceSet, .lineTrim, .polylineMask, .polylineHide, .polylineFaceSet, .polylineTrim:
            return true
        // Smear waited on "stroke history to smear along". Texture Paint's
        // strokes have it: each dab knows where the last one was.
        case .paintDraw, .paintBlur, .paintAverage, .paintSmear:
            return true
        // Draw Mode's Draw and Erase: the stroke made as Blender's draw
        // operator makes it, which has no exec to call headless
        // (GreasePencilStroke.swift, `_blenderkit_gpencil`).
        case .gpDraw, .gpErase, .gpLine, .gpBox, .gpCircle, .gpSculpt:
            return true
        case .curvesBrush, .curvesSelect, .curvesDensity, .curvesAdd, .curvesDelete:
            return true
        default:
            return false
        }
    }

    /// Why a tool is unavailable, shown as its tooltip.
    public var requirement: String {
        switch self {
        // Measured, not assumed. In Blender 5.2.1 without a window:
        // `transform.shear` and `rip_move` fail their poll outright. Loop Cut
        // and the Knife were here too — `loopcut_slide` with its defaults
        // returns CANCELLED, and given an edge index with no 3D View in the
        // context it segfaults in `loopcut_init` (2026-10-02;
        // `_blenderkit_context.NEEDS_VIEW` refuses it there) — and are tools
        // now, given the edge the app picks under the borrowed 3D View.
        // Rip has no exec: which side tears away comes from the pointer
        // (round 4 group 6 measured `rip_move` FINISHED with nothing changed
        // under the borrowed 3D View). Mesh ▸ Vertex ▸ Rip Vertices and Extend
        // has one, given a ray, and the menu runs it toward the 3D cursor.
        case .ripRegion:
            return MeshMenuTools.ripRefusal
        // `edge_slide` is not one of them, as this once said. Given a value
        // it slides without a window: `edge_slide(value=0.5)` moved an
        // 11-vertex loop of a 10 × 10 grid by half its 0.2 spacing. Called
        // with no value it returns FINISHED and moves nothing (the value is 0),
        // and on a selection that is not a loop — a whole cube — CANCELLED.
        // What needs the window is the tool: a drag that picks the side and
        // the distance from where the finger goes.
        case .edgeSlide:
            return "Blender slides from a drag in a window it does not have here. "
                + "Mesh ▸ Edge ▸ Edge Slide takes the distance as a Factor instead"
        case .shear:
            return "Blender refuses this one without a viewport context"
        // "Not wired up yet — Blender can do it" was not so for Poly Build:
        // measured, every one of its operators changes nothing without a
        // pointer (MeshMenuTools.polyBuildRefusal).
        case .polyBuild:
            return MeshMenuTools.polyBuildRefusal
        case .shrinkFatten:
            return "Not wired up yet — Blender can do it"
        case .gradient:     return "Needs a gradient stroke gizmo"
        case .sampleWeight: return "Needs an eyedropper"
        case .paintFill:    return "Needs a flood fill across UV islands"
        case .paintClone:   return "Needs a clone source offset"
        default:            return ""
        }
    }

    /// Blender's toolbar's name for the tool (5.2.1, tests/names/reference),
    /// or, for the sculpt brushes the simulator's section lists, the brush's
    /// own name in Blender's Essentials library: in 5.x a brush is an asset
    /// the toolbar's one Brush tool paints with, not a tool of its own.
    public var label: String {
        switch self {
        case .select:        return "Tweak"
        case .boxSelect:     return "Select Box"
        case .circleSelect:  return "Select Circle"
        case .lassoSelect:   return "Select Lasso"
        case .cursor:        return "Cursor"
        case .move:          return "Move"
        case .rotate:        return "Rotate"
        case .scale:         return "Scale"
        case .transform:     return "Transform"
        case .annotate:      return "Annotate"
        case .annotateLine:  return "Annotate Line"
        case .annotatePolygon: return "Annotate Polygon"
        case .annotateEraser: return "Annotate Eraser"
        case .measure:       return "Measure"
        case .addCube:       return "Add Cube"
        case .addCone:       return "Add Cone"
        case .addCylinder:   return "Add Cylinder"
        case .addUVSphere:   return "Add UV Sphere"
        case .addIcoSphere:  return "Add Ico Sphere"
        case .extrudeRegion: return "Extrude Region"
        case .insetFaces:    return "Inset Faces"
        case .bevel:         return "Bevel"
        case .loopCut:       return "Loop Cut"
        case .knife:         return "Knife"
        case .polyBuild:     return "Poly Build"
        case .spin:          return "Spin"
        case .smoothTool:    return "Smooth"
        case .randomize:     return "Randomize"
        case .edgeSlide:     return "Edge Slide"
        case .shrinkFatten:  return "Shrink/Fatten"
        case .shear:         return "Shear"
        case .ripRegion:     return "Rip Region"
        case .sculptDraw, .sculptInflate, .sculptSmooth, .sculptFlatten, .sculptGrab, .sculptPinch:
            return sculptBrush?.name ?? ""
        case .boxMask:       return "Box Mask"
        case .boxHide:       return "Box Hide"
        case .boxFaceSet:    return "Box Face Set"
        case .meshFilter:    return "Mesh Filter"
        case .colorFilter:   return "Color Filter"
        case .clothFilter:   return "Cloth Filter"
        case .faceSetEdit:   return "Edit Face Set"
        case .maskByColor:   return "Mask by Color"
        case .sculptMove:    return "Move"
        case .sculptRotate:  return "Rotate"
        case .sculptScale:   return "Scale"
        case .sculptTransformTool: return "Transform"
        case .lineProject:   return "Line Project"
        case .lassoMask:     return "Lasso Mask"
        case .lineMask:      return "Line Mask"
        case .lassoHide:     return "Lasso Hide"
        case .lassoFaceSet:  return "Lasso Face Set"
        case .boxTrim:       return "Box Trim"
        case .lassoTrim:     return "Lasso Trim"
        case .lineHide:      return "Line Hide"
        case .lineFaceSet:   return "Line Face Set"
        case .lineTrim:      return "Line Trim"
        case .polylineMask:  return "Polyline Mask"
        case .polylineHide:  return "Polyline Hide"
        case .polylineFaceSet: return "Polyline Face Set"
        case .polylineTrim:  return "Polyline Trim"
        case .gpLine:        return "Line"
        case .gpBox:         return "Box"
        case .gpCircle:      return "Circle"
        // The paint modes' toolbar draws with "Brush" (5.2.1), the tool for
        // whichever brush is active.
        case .paintDraw:     return "Brush"
        case .paintBlur:     return "Blur"
        case .paintAverage:  return "Average"
        case .paintSmear:    return "Smear"
        case .gradient:      return "Gradient"
        case .sampleWeight:  return "Sample Weight"
        case .paintFill:     return "Fill"
        case .paintClone:    return "Clone"
        case .gpDraw:        return "Brush"
        case .gpErase:       return "Erase"
        case .gpSculpt:      return "Brush"
        case .curvesBrush:   return "Brush"
        case .curvesSelect:  return "Selection Paint"
        case .curvesDensity: return "Density"
        case .curvesAdd:     return "Add"
        case .curvesDelete:  return "Delete"
        }
    }

    public var icon: String {
        switch self {
        case .select:        return "cursorarrow"
        case .boxSelect:     return "rectangle.dashed"
        case .circleSelect:  return "circle.dashed"
        case .lassoSelect:   return "lasso"
        case .cursor:        return "scope"
        case .move:          return "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate:        return "rotate.3d"
        case .scale:         return "scale.3d"
        case .transform:     return "move.3d"
        case .annotate:      return "pencil.tip"
        case .annotateLine:  return "line.diagonal"
        case .annotatePolygon: return "point.topleft.down.to.point.bottomright.curvepath"
        case .annotateEraser: return "eraser"
        case .measure:       return "ruler"
        case .addCube:       return "cube.transparent"
        case .addCone:       return "cone"
        case .addCylinder:   return "cylinder"
        case .addUVSphere:   return "globe"
        case .addIcoSphere:  return "circle.hexagongrid"
        case .extrudeRegion: return "arrow.up.square"
        case .insetFaces:    return "square.inset.filled"
        case .bevel:         return "rectangle.roundedtop"
        case .loopCut:       return "square.split.1x2"
        case .knife:         return "scissors"
        case .polyBuild:     return "hammer"
        case .spin:          return "tornado"
        case .smoothTool:    return "drop"
        case .randomize:     return "dice"
        case .edgeSlide:     return "arrow.left.and.right"
        case .shrinkFatten:  return "arrow.up.and.down.circle"
        case .shear:         return "skew"
        case .ripRegion:     return "scissors.badge.ellipsis"
        case .sculptDraw:    return "paintbrush.pointed"
        case .sculptInflate: return "arrow.up.left.and.arrow.down.right.circle"
        case .sculptSmooth:  return "drop"
        case .sculptFlatten: return "square.bottomhalf.filled"
        case .sculptGrab:    return "hand.point.up.left"
        case .sculptPinch:   return "arrow.down.right.and.arrow.up.left"
        case .boxMask:       return "rectangle.dashed.badge.record"
        case .boxHide:       return "eye.slash"
        case .boxFaceSet:    return "square.grid.3x3"
        case .meshFilter:    return "camera.filters"
        case .colorFilter:   return "paintpalette"
        case .clothFilter:   return "wind"
        case .faceSetEdit:   return "square.grid.3x3.square"
        case .maskByColor:   return "eyedropper.halffull"
        case .sculptMove:    return "arrow.up.and.down.and.arrow.left.and.right"
        case .sculptRotate:  return "arrow.triangle.2.circlepath"
        case .sculptScale:   return "arrow.up.left.and.arrow.down.right"
        case .sculptTransformTool: return "move.3d"
        case .lineProject:   return "line.diagonal"
        case .lassoMask:     return "lasso"
        case .lineMask:      return "square.lefthalf.filled"
        case .lassoHide:     return "eye.slash.circle"
        case .lassoFaceSet:  return "circle.grid.2x2"
        case .boxTrim:       return "scissors"
        case .lassoTrim:     return "scissors.circle"
        case .lineHide:      return "eye.slash"
        case .lineFaceSet:   return "square.grid.3x3"
        case .lineTrim:      return "scissors"
        case .polylineMask:  return "pentagon.lefthalf.filled"
        case .polylineHide:  return "eye.slash"
        case .polylineFaceSet: return "square.grid.3x3"
        case .polylineTrim:  return "scissors"
        case .gpLine:        return "line.diagonal"
        case .gpBox:         return "rectangle"
        case .gpCircle:      return "circle"
        case .paintDraw:     return "paintbrush.pointed"
        case .paintBlur:     return "drop"
        case .paintAverage:  return "equal.circle"
        case .paintSmear:    return "hand.draw"
        case .gradient:      return "circle.lefthalf.filled"
        case .sampleWeight:  return "eyedropper"
        case .paintFill:     return "drop.fill"
        case .paintClone:    return "doc.on.doc"
        case .gpDraw:        return "pencil.tip"
        case .gpErase:       return "eraser"
        case .gpSculpt:      return "hand.draw"
        case .curvesBrush:   return "hand.draw"
        case .curvesSelect:  return "paintbrush.pointed"
        case .curvesDensity: return "circle.grid.3x3"
        case .curvesAdd:     return "plus"
        case .curvesDelete:  return "minus"
        }
    }

    /// Blender's own picture of the tool: the name of its toolbar icon
    /// (datafiles/icons/<name>.dat, drawn to Resources/ToolIcons by
    /// scripts/tool-icons.py), or nil where Blender has no such tool.
    public var blenderIcon: String? {
        switch self {
        case .select:        return "ops.generic.select"
        case .boxSelect:     return "ops.generic.select_box"
        case .circleSelect:  return "ops.generic.select_circle"
        case .lassoSelect:   return "ops.generic.select_lasso"
        case .cursor:        return "ops.generic.cursor"
        case .move, .sculptMove:     return "ops.transform.translate"
        case .rotate, .sculptRotate: return "ops.transform.rotate"
        case .scale, .sculptScale:   return "ops.transform.resize"
        case .sculptTransformTool:   return "ops.transform.transform"
        case .transform:     return "ops.transform.transform"
        case .annotate:      return "ops.gpencil.draw"
        case .annotateLine:  return "ops.gpencil.draw.line"
        case .annotatePolygon: return "ops.gpencil.draw.poly"
        case .annotateEraser: return "ops.gpencil.draw.eraser"
        case .measure:       return "ops.view3d.ruler"
        case .addCube:       return "ops.mesh.primitive_cube_add_gizmo"
        case .addCone:       return "ops.mesh.primitive_cone_add_gizmo"
        case .addCylinder:   return "ops.mesh.primitive_cylinder_add_gizmo"
        case .addUVSphere, .addIcoSphere: return "ops.mesh.primitive_sphere_add_gizmo"
        case .extrudeRegion: return "ops.mesh.extrude_region_move"
        case .insetFaces:    return "ops.mesh.inset"
        case .bevel:         return "ops.mesh.bevel"
        case .loopCut:       return "ops.mesh.loopcut_slide"
        case .knife:         return "ops.mesh.knife_tool"
        case .polyBuild:     return "ops.mesh.polybuild_hover"
        case .spin:          return "ops.mesh.spin"
        case .smoothTool:    return "ops.mesh.vertices_smooth"
        case .randomize:     return "ops.transform.vertex_random"
        case .edgeSlide:     return "ops.transform.edge_slide"
        case .shrinkFatten:  return "ops.transform.shrink_fatten"
        case .shear:         return "ops.transform.shear"
        case .ripRegion:     return "ops.mesh.rip"
        case .sculptDraw, .sculptInflate, .sculptSmooth, .sculptFlatten, .sculptGrab, .sculptPinch:
            return "brush.sculpt"
        case .boxMask:       return "ops.sculpt.border_mask"
        case .lassoMask:     return "ops.sculpt.lasso_mask"
        case .lineMask:      return "ops.sculpt.line_mask"
        case .polylineMask:  return "ops.sculpt.polyline_mask"
        case .boxHide:       return "ops.sculpt.border_hide"
        case .lassoHide:     return "ops.sculpt.lasso_hide"
        case .lineHide:      return "ops.sculpt.line_hide"
        case .polylineHide:  return "ops.sculpt.polyline_hide"
        case .boxFaceSet:    return "ops.sculpt.border_face_set"
        case .lassoFaceSet:  return "ops.sculpt.lasso_face_set"
        case .lineFaceSet:   return "ops.sculpt.line_face_set"
        case .polylineFaceSet: return "ops.sculpt.polyline_face_set"
        case .boxTrim:       return "ops.sculpt.box_trim"
        case .lassoTrim:     return "ops.sculpt.lasso_trim"
        case .lineTrim:      return "ops.sculpt.line_trim"
        case .polylineTrim:  return "ops.sculpt.polyline_trim"
        case .lineProject:   return "ops.sculpt.line_project"
        case .meshFilter:    return "ops.sculpt.mesh_filter"
        case .colorFilter:   return "ops.sculpt.color_filter"
        case .clothFilter:   return "ops.sculpt.cloth_filter"
        case .faceSetEdit:   return "ops.sculpt.face_set_edit"
        case .maskByColor:   return "ops.sculpt.mask_by_color"
        case .gpLine:        return "ops.gpencil.primitive_line"
        case .gpBox:         return "ops.gpencil.primitive_box"
        case .gpCircle:      return "ops.gpencil.primitive_circle"
        case .paintDraw, .gpDraw: return "brush.generic"
        case .gpSculpt, .curvesBrush: return "brush.sculpt"
        case .curvesSelect:  return "ops.generic.select_paint"
        case .curvesDensity: return "ops.curves.sculpt_density"
        case .curvesAdd:     return "ops.curves.sculpt_add"
        case .curvesDelete:  return "ops.curves.sculpt_delete"
        case .paintBlur:     return "brush.paint_vertex.blur"
        case .paintAverage:  return "brush.paint_vertex.average"
        case .paintSmear:    return "brush.paint_vertex.smear"
        case .gradient:      return "ops.paint.weight_gradient"
        case .sampleWeight:  return "ops.paint.weight_sample"
        case .paintFill:     return "brush.paint_texture.fill"
        case .paintClone:    return "brush.paint_texture.clone"
        case .gpErase:       return "brush.gpencil_draw.erase"
        }
    }

    // MARK: what a tool does

    /// Whether a drag with this tool sweeps a selection region — Box, Circle
    /// or Lasso — rather than orbiting or transforming.
    public var isRegionSelect: Bool {
        self == .boxSelect || self == .circleSelect || self == .lassoSelect
    }

    /// The transform a drag performs, or nil if the tool is not a transform.
    /// Keeping this here means the viewport does not need a switch that has to
    /// be extended every time the toolbar grows.
    public var transformRole: TransformRole? {
        switch self {
        case .move, .transform: return .translate
        case .rotate:           return .rotate
        case .scale:            return .scale
        default:                return nil
        }
    }

    public enum TransformRole { case translate, rotate, scale }

    /// The primitive an Add tool creates.
    public var addsPrimitive: PrimitiveKind? {
        switch self {
        case .addCube:      return .cube
        case .addCone:      return .cone
        case .addCylinder:  return .cylinder
        case .addUVSphere:  return .uvSphere
        case .addIcoSphere: return .icoSphere
        default:            return nil
        }
    }

    /// The sculpt brush a sculpt-mode tool selects.
    public var sculptBrush: SculptBrush? {
        switch self {
        case .sculptDraw:    return .draw
        case .sculptInflate: return .inflate
        case .sculptSmooth:  return .smooth
        case .sculptFlatten: return .flatten
        case .sculptGrab:    return .grab
        case .sculptPinch:   return .pinch
        default:             return nil
        }
    }

    /// Whether this is one of Draw Mode's primitive tools.
    public var isGreasePencilShape: Bool { self == .gpLine || self == .gpBox || self == .gpCircle }

    /// The points of the shape dragged from `a` to `b`, a few points apart,
    /// as the brush would have drawn it: Line straight, Box the rectangle
    /// between the corners, Circle the ellipse inside it (Blender's).
    public func greasePencilShape(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        func line(_ p: CGPoint, _ q: CGPoint) -> [CGPoint] {
            let n = max(2, Int(hypot(q.x - p.x, q.y - p.y) / 4))
            return (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n)
                return CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
            }
        }
        switch self {
        case .gpBox:
            let c = [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y), a]
            return (0..<4).flatMap { i in Array(line(c[i], c[i + 1]).dropLast(i == 3 ? 0 : 1)) }
        case .gpCircle:
            let centre = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
            let n = max(24, Int((rx + ry) * 3.2 / 4))
            return (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n) * 2 * .pi
                return CGPoint(x: centre.x + rx * cos(t), y: centre.y + ry * sin(t))
            }
        default:
            return line(a, b)
        }
    }

    /// Blender's gesture a Sculpt Mode tool runs over the region its drag
    /// covers: the tool (`_blenderkit_sculpt.GESTURES`) and the shape drawn.
    public var sculptGesture: (tool: String, shape: String)? {
        switch self {
        case .boxMask:      return ("MASK", "BOX")
        case .lassoMask:    return ("MASK", "LASSO")
        case .lineMask:     return ("MASK", "LINE")
        case .boxHide:      return ("HIDE", "BOX")
        case .lassoHide:    return ("HIDE", "LASSO")
        case .boxFaceSet:   return ("FACE_SET", "BOX")
        case .lassoFaceSet: return ("FACE_SET", "LASSO")
        case .boxTrim:      return ("TRIM", "BOX")
        case .lassoTrim:    return ("TRIM", "LASSO")
        case .lineProject:  return ("PROJECT", "LINE")
        case .lineHide:     return ("HIDE", "LINE")
        case .lineFaceSet:  return ("FACE_SET", "LINE")
        case .lineTrim:     return ("TRIM", "LINE")
        case .polylineMask: return ("MASK", "POLYLINE")
        case .polylineHide: return ("HIDE", "POLYLINE")
        case .polylineFaceSet: return ("FACE_SET", "POLYLINE")
        case .polylineTrim: return ("TRIM", "POLYLINE")
        default:            return nil
        }
    }

    /// A Sculpt Mode tool that is not the brush: its drags and taps are the
    /// tool's own, and never a stroke.
    public var isSculptTool: Bool {
        switch self {
        case .meshFilter, .clothFilter, .colorFilter, .faceSetEdit, .maskByColor, .sculptMove, .sculptRotate, .sculptScale,
             .sculptTransformTool:
            return true
        default:
            return sculptGesture != nil
        }
    }

    /// Move, Rotate or Scale in Sculpt Mode, as `_blenderkit_sculpt.transform` names it.
    public var sculptTransform: String? {
        switch self {
        case .sculptMove:   return "MOVE"
        case .sculptRotate: return "ROTATE"
        case .sculptScale:  return "SCALE"
        // A drag that is on no ring moves, as the gizmo's middle does.
        case .sculptTransformTool: return "MOVE"
        default:            return nil
        }
    }

    /// Blender's sculpt toolbar groups, in its order: a button shows one
    /// member and holds the rest (space_toolsystem_toolbar.py, 5.2.1).
    public static let sculptGestureGroups: [[ActiveTool]] = [
        [.boxMask, .lassoMask, .lineMask, .polylineMask],
        [.boxHide, .lassoHide, .lineHide, .polylineHide],
        [.boxFaceSet, .lassoFaceSet, .lineFaceSet, .polylineFaceSet],
        [.boxTrim, .lassoTrim, .lineTrim, .polylineTrim]]

    /// The undo step Blender names the gesture's operator.
    public var sculptGestureUndo: String {
        switch self {
        case .boxMask:      return "Mask Box Gesture"
        case .lassoMask:    return "Mask Lasso Gesture"
        case .lineMask:     return "Mask Line Gesture"
        case .boxHide:      return "Hide/Show"
        case .lassoHide:    return "Hide/Show Lasso"
        case .boxFaceSet:   return "Face Set Box Gesture"
        case .lassoFaceSet: return "Face Set Lasso Gesture"
        case .boxTrim:      return "Trim Box Gesture"
        case .lassoTrim:    return "Trim Lasso Gesture"
        case .lineProject:  return "Project Line Gesture"
        case .lineHide:     return "Hide/Show Line"
        case .lineFaceSet:  return "Face Set Line Gesture"
        case .lineTrim:     return "Trim Line Gesture"
        case .polylineMask: return "Mask Polyline Gesture"
        case .polylineHide: return "Hide/Show Polyline"
        case .polylineFaceSet: return "Face Set Lasso Gesture"
        case .polylineTrim: return "Trim Polyline Gesture"
        default:            return label
        }
    }

    /// The next tool in the bar, for the Apple Pencil barrel double-tap.
    /// Cycles only the transform tools, which is what a double-tap is useful
    /// for mid-edit.
    public var next: ActiveTool {
        switch self {
        case .select: return .move
        case .move:   return .rotate
        case .rotate: return .scale
        case .scale:  return .select
        // In Draw Mode the barrel's double-tap goes between Brush and Erase,
        // the system's "Switch between current tool and eraser".
        case .gpDraw: return .gpErase
        case .gpErase: return .gpDraw
        default:      return .select
        }
    }

    // MARK: per-mode layout

    /// The toolbar for a mode, grouped as Blender groups it. Separators in
    /// Blender's table become the gaps between these arrays.
    /// The mode this tool needs Blender to be in, or nil when it works in
    /// whichever one you are already in.
    ///
    /// This is what lets the interface stop asking. Blender makes the mode the
    /// user's problem — you pick Sculpt Mode, then a brush — because its modes
    /// change what the whole application is. Here there is one viewport and one
    /// object at a time, and picking a sculpt brush can only mean one thing.
    /// So the tool says what it needs and the mode follows it.
    ///
    /// Select, transform, add and annotate return nil deliberately: Blender's
    /// Move works on objects in object mode and on vertices in edit mode, and
    /// forcing either would take away the one the user wanted.
    public var requiredMode: InteractionMode? {
        switch self {
        case .sculptDraw, .sculptInflate, .sculptSmooth, .sculptFlatten,
             .sculptGrab, .sculptPinch, .boxMask, .boxHide, .boxFaceSet,
             .meshFilter, .lineProject, .lassoMask, .lineMask, .lassoHide, .lassoFaceSet,
             .boxTrim, .lassoTrim, .colorFilter, .clothFilter, .faceSetEdit, .maskByColor, .sculptMove, .sculptRotate, .sculptScale,
             .sculptTransformTool,
             .lineHide, .lineFaceSet, .lineTrim, .polylineMask, .polylineHide, .polylineFaceSet, .polylineTrim:
            return .sculpt
        case .paintDraw, .paintBlur, .paintSmear, .paintClone, .paintFill:
            return .texturePaint
        // Average is a vertex- and weight-paint brush. Blender's Texture Paint
        // has none — `image_brush_type` has no AVERAGE — so it is not one here.
        case .paintAverage:
            return .vertexPaint
        case .gradient, .sampleWeight:
            return .weightPaint
        case .gpDraw, .gpErase, .gpLine, .gpBox, .gpCircle:
            return .drawGreasePencil
        case .gpSculpt:
            return .sculptGreasePencil
        case .curvesBrush, .curvesSelect, .curvesDensity, .curvesAdd, .curvesDelete:
            return .sculptCurves
        case .extrudeRegion, .insetFaces, .bevel, .loopCut, .knife, .polyBuild,
             .spin, .smoothTool, .randomize, .edgeSlide, .shrinkFatten,
             .shear, .ripRegion:
            return .edit
        default:
            return nil
        }
    }

    /// Every tool, in one list, grouped by what it does rather than by which
    /// mode Blender keeps it in.
    ///
    /// Blender has six toolbars and makes you choose between them first. That
    /// is a reasonable answer for an application whose modes each own a
    /// different editor; it is a poor one for a tablet, where the toolbar is
    /// already the width of a thumb and the first thing between you and a
    /// brush should not be a menu. One list, and the mode follows what you
    /// pick.
    public static var combined: [(title: String, tools: [ActiveTool])] {
        [("Select",    [.select, .boxSelect, .circleSelect, .lassoSelect]),
         ("Transform", [.move, .rotate, .scale, .transform, .cursor]),
         ("Add",       [.addCube, .addCone, .addCylinder, .addUVSphere, .addIcoSphere]),
         ("Mesh",      [.extrudeRegion, .insetFaces, .bevel, .spin,
                        .smoothTool, .randomize, .loopCut, .knife,
                        .polyBuild, .edgeSlide, .shrinkFatten, .shear, .ripRegion]),
         ("Sculpt",    [.sculptDraw, .sculptInflate, .sculptSmooth,
                        .sculptFlatten, .sculptGrab, .sculptPinch,
                        .boxMask, .boxHide, .boxFaceSet, .meshFilter, .lineProject]),
         ("Paint",     [.paintDraw, .paintBlur, .paintAverage, .paintSmear,
                        .paintClone, .paintFill, .gradient, .sampleWeight]),
         ("Measure",   [.annotate, .annotateLine, .annotatePolygon, .annotateEraser, .measure]),
         ("Grease Pencil", [.gpDraw, .gpErase, .gpLine, .gpBox, .gpCircle, .gpSculpt]),
         ("Hair", [.curvesBrush, .curvesSelect, .curvesDensity, .curvesAdd, .curvesDelete])]
    }

    public static func groups(for mode: InteractionMode) -> [[ActiveTool]] {
        let selection: [ActiveTool] = [.select, .boxSelect, .circleSelect, .lassoSelect]
        let transforms: [ActiveTool] = [.move, .rotate, .scale, .transform]
        let annotate: [ActiveTool] = [.annotate, .annotateLine, .annotatePolygon, .annotateEraser, .measure]
        let primitives: [ActiveTool] = [.addCube, .addCone, .addCylinder,
                                        .addUVSphere, .addIcoSphere]

        switch mode {
        case .object:
            return [selection, [.cursor], transforms, annotate, primitives]

        case .edit:
            return [selection, [.cursor], transforms, annotate, primitives,
                    [.extrudeRegion, .insetFaces, .bevel],
                    [.loopCut, .knife, .polyBuild, .spin],
                    [.smoothTool, .randomize],
                    [.edgeSlide, .shrinkFatten, .shear, .ripRegion]]

        case .sculpt:
            // Blender's sculpt toolbar is the brush list first, then the
            // mask/hide gestures, then the transforms.
            return [[.sculptDraw, .sculptInflate, .sculptSmooth,
                     .sculptFlatten, .sculptGrab, .sculptPinch],
                    [.boxMask, .lassoMask, .lineMask, .polylineMask, .boxHide, .lassoHide, .lineHide,
                     .polylineHide, .boxFaceSet, .lassoFaceSet, .lineFaceSet, .polylineFaceSet,
                     .boxTrim, .lassoTrim, .lineTrim, .polylineTrim, .lineProject],
                    [.meshFilter, .clothFilter, .colorFilter],
                    [.faceSetEdit, .maskByColor],
                    [.sculptMove, .sculptRotate, .sculptScale, .sculptTransformTool],
                    primitives,
                    annotate]

        case .vertexPaint:
            return [[.paintDraw, .paintBlur, .paintAverage, .paintSmear],
                    selection, annotate]

        case .weightPaint:
            return [[.paintDraw, .paintBlur, .paintAverage, .paintSmear],
                    [.gradient, .sampleWeight],
                    selection, annotate]

        case .texturePaint:
            return [[.paintDraw, .paintBlur, .paintSmear, .paintClone, .paintFill],
                    selection, annotate]

        case .drawGreasePencil:
            // Blender's Draw Mode toolbar starts Cursor, then Draw and Erase.
            return [[.cursor], [.gpDraw, .gpErase], [.gpLine, .gpBox, .gpCircle]]

        case .sculptGreasePencil:
            return [[.cursor], [.gpSculpt]]

        case .sculptCurves:
            // As Blender's: no Cursor and no transforms.
            return [[.curvesBrush, .curvesSelect, .curvesDensity, .curvesAdd, .curvesDelete],
                    [.annotate, .annotateLine, .annotatePolygon, .annotateEraser]]
        }
    }

    /// The tool a mode lands on when it is entered, matching what Blender
    /// restores: the brush in a paint mode, Tweak everywhere else.
    public static func defaultTool(for mode: InteractionMode) -> ActiveTool {
        switch mode {
        case .sculpt:                              return .sculptDraw
        case .vertexPaint, .weightPaint, .texturePaint: return .paintDraw
        case .object, .edit:                       return .select
        case .drawGreasePencil:                    return .gpDraw
        case .sculptGreasePencil:                  return .gpSculpt
        case .sculptCurves:                        return .curvesBrush
        }
    }
}

public extension InteractionMode {
    /// Sculpt and the paint modes: the modes a brush puts the view in.
    ///
    /// Texture Paint here is the interface's own, drawn onto the viewport's
    /// images while Blender stays in object mode underneath, which is why the
    /// mirror of Blender's mode leaves it alone. Sculpt Mode, Weight Paint and
    /// Vertex Paint are Blender's own with the real Blender
    /// (`_blenderkit_sculpt`, `_blenderkit_vwpaint`); only the simulator's
    /// stand-in sculpts and paints the display cache.
    var isBrushMode: Bool {
        switch self {
        case .sculpt, .texturePaint, .vertexPaint, .weightPaint: return true
        // Draw Mode is Blender's own, entered and left by its mode menu; its
        // tools do not take the view into it or out of it.
        case .object, .edit, .drawGreasePencil, .sculptGreasePencil, .sculptCurves: return false
        }
    }
}

public extension ActiveTool {
    /// `wm.tool_set_by_id`'s name for a tool of a hair object's Sculpt Mode;
    /// nil for every other.
    var curvesTool: String? {
        switch self {
        case .curvesBrush:   return "builtin.brush"
        case .curvesSelect:  return "builtin_brush.selection_paint"
        case .curvesDensity: return "builtin_brush.density"
        case .curvesAdd:     return "builtin_brush.add"
        case .curvesDelete:  return "builtin_brush.delete"
        default:             return nil
        }
    }

    /// The hair tool `wm.tool_set_by_id` calls `name`.
    init?(curvesTool name: String) {
        guard let tool = Self.allCases.first(where: { $0.curvesTool == name }) else { return nil }
        self = tool
    }

    /// The brush modes this tool is a brush in.
    ///
    /// Blender's paint modes share their first brushes: Draw, Blur and Smear
    /// are in Texture, Vertex and Weight Paint, and Average in Vertex and
    /// Weight Paint. Picking one keeps whichever of those the view is in, and
    /// goes to `requiredMode` only from anywhere else. Before, Draw picked in
    /// Weight Paint went to Texture Paint.
    var brushModes: Set<InteractionMode> {
        switch self {
        case .paintDraw, .paintBlur, .paintSmear: return [.texturePaint, .vertexPaint, .weightPaint]
        case .paintAverage:                       return [.vertexPaint, .weightPaint]
        default:
            guard let needed = requiredMode, needed.isBrushMode else { return [] }
            return [needed]
        }
    }

    /// Whether this is a sculpt or paint brush.
    var isBrush: Bool { requiredMode?.isBrushMode == true }

    /// The mode choosing this tool takes the view to from `current`, or nil to
    /// stay where it is.
    ///
    /// A brush takes the view into its mode. Anything that is not a brush —
    /// select, box, the transforms, an add — takes it back out of a brush mode,
    /// as choosing Object Mode does in Blender. Before this, picking Move after
    /// a brush left the view sculpting: the Move button lit up and every drag
    /// still pushed the mesh around, with no way out short of changing tab.
    ///
    /// The edit-mode tools answer nil. Editing is entered with Edit Mode or
    /// Tab, which Blender itself decides.
    func mode(whenChosenFrom current: InteractionMode) -> InteractionMode? {
        if let needed = requiredMode, needed.isBrushMode {
            return brushModes.contains(current) ? nil : needed
        }
        if requiredMode == nil, current.isBrushMode { return .object }
        return nil
    }
}

public extension MeshSelectMode {
    /// What `bpy.ops.mesh.select_mode(type=…)` and `mesh.delete(type=…)` call it.
    var bpyType: String {
        switch self {
        case .vertex: return "VERT"
        case .edge:   return "EDGE"
        case .face:   return "FACE"
        }
    }

    /// `tool_settings.mesh_select_mode`, as the tuple Blender stores.
    var blenderFlags: String {
        switch self {
        case .vertex: return "(True, False, False)"
        case .edge:   return "(False, True, False)"
        case .face:   return "(False, False, True)"
        }
    }

    /// From the bits the mirror reports: 1 vertex, 2 edge, 4 face. Blender
    /// allows several at once; the interface has one, and the finest wins.
    init?(blenderBits bits: Int32) {
        if bits & 1 != 0 { self = .vertex }
        else if bits & 2 != 0 { self = .edge }
        else if bits & 4 != 0 { self = .face }
        else { return nil }
    }
}
