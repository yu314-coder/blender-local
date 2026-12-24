"""Blender's own sculpt brushes, stroked from the app's 3D View.

A finger's stroke is streamed to `bpy.ops.sculpt.brush_stroke` in chunks while
it moves, and the sculpted object is mirrored back after every chunk, so what
the 3D View shows during a stroke is Blender's result, not an approximation
of it — and what is kept is exactly what was shown, because there is nothing
else: the last chunk's result is the stroke.

Everything below was measured in desktop Blender 5.2.1 under
`-b --factory-startup` with the app's context (an undo stack from
`ed.undo_push`, `gpu.init()`, a `temp_override` onto the startup screen's 3D
View), and held to it by scripts/run-sculpt-blender-check.sh:

  * The stroke runs in the 3D View Knife Project borrows (`_blenderkit_knife`),
    aimed at the app's camera: the view's rotation, pivot and distance, and a
    lens that makes one of the region's pixels the app's point (`aim`): a
    point ViewportCamera draws is the region pixel Blender's view draws it at
    to within 0.0001 px, in perspective and orthographic. Blender then
    raycasts each dab itself (`override_location`), as its modal stroke does.

  * Called by `EXEC_DEFAULT`, the operator does no spacing: every stroke
    element is one dab (`PaintStroke::exec`). Spacing is done here, the way
    `PaintStroke::space_stroke` does it, and the grab tools and Dots strokes
    get a dab for every point, as Blender gives them one per mouse event.

  * One stroke cut into separate strokes is not the same stroke: Draw
    raycasts the surface as it was when its stroke began, so a 21-dab stroke
    that moved vertices at most 0.225 as one moved them 0.289, 0.391 and 0.413
    sent as strokes of 8, 4 and 1 dabs. So each chunk undoes the stroke so far
    and replays it whole, which gives Blender's one stroke to the bit whatever
    the chunks. A stroke that grows past 64 dabs, or whose replay and rewind
    take over 25 ms, is kept as it is and goes on as a new stroke from there.
    On a Multires level, where a rewind rebuilds the level, the stroke is
    gathered and made once, when it ends (`begin`).

  * Grab, Thumb, Pose, Boundary and Elastic Grab move what is under the
    stroke's first dab by the mouse's whole travel from the original positions
    (`need_delta_from_anchored_origin`), so each chunk strokes just [first dab,
    current dab] again; dragged past the silhouette, Grab keeps pulling.

  * Called from Python without `undo=True`, a stroke pushes no undo step, and
    the step it began is freed by the next stroke's. With `undo=True` each
    pushes one Sculpt step. The steps a stroke leaves are counted on Blender's
    stack and handed to the history (`_blenderkit_undo.note_pushed`), so one
    Undo takes back the whole stroke.

  * The evaluated mesh the mirror reads is left stale by a stroke, by dynamic
    topology (its BMesh) and by an Undo in Sculpt Mode: it is flushed and
    tagged before it is read. A Multires level is not in it at all, and is
    read through a temporary object (`multires_display`), on a base mesh of
    up to MULTIRES_BASE_BUDGET vertices.

  * Nothing else runs while a stroke is open (`_refuse_during_stroke`,
    `_check_history`, `_blenderkit_undo.step`): each chunk rewinds the step on
    top of Blender's stack, taking it for its own.

Nothing here runs anywhere but the main thread, with the undo stack, the GPU,
the 3D View and a mesh in Sculpt Mode checked first, and refused in a sentence
when one is missing: without the undo stack a stroke segfaults
(`orig_position_data_lookup_mesh_all_verts`), and without the GPU
`RegionView3D.update()` does (`GPU_matrix_frustum_set`). The checks Blender's
own `invoke` makes and `exec` skips are made here too (`_require_brush_fits`).
"""

import math
import os
import sys
import time
import types
from array import array

import bpy
from mathutils import Matrix, Vector

import _blenderkit_knife as _knife
import _blenderkit_undo as _undo

WHAT = "Sculpting"
ESSENTIALS_FILE = 'essentials_brushes-mesh_sculpt.blend'
ASSET_PREFIX = 'brushes/' + ESSENTIALS_FILE + '/Brush/'

# How a brush has to be streamed. See the module's docstring.
ANCHORED_TYPES = {'GRAB', 'POSE', 'BOUNDARY', 'THUMB', 'ELASTIC_DEFORM'}
# Blender's grab tools (sculpt_is_grab_tool in paint_stroke.cc): no spacing,
# a dab for every mouse event, and no surface needed under a dab after the
# first (paint_brush_type_require_location).
GRAB_TOOL_TYPES = ANCHORED_TYPES | {'ROTATE', 'SNAKE_HOOK'}

# A stroke is replayed whole on every chunk while it is short enough to be:
# until it has this many dabs, or one replay takes longer than this. Then what
# it has made is kept as one of Blender's steps and the next chunk starts a
# new stroke from there. Measured on the dinosaur's body (Sphere.002, 15,872
# triangles, desktop 5.2.1): a Draw stroke of 21 dabs moved vertices at most
# 0.225 as one stroke, and 0.289, 0.391 and 0.413 sent as strokes of 8, 4 and
# 1 dabs — Draw raycasts the surface as it was when the stroke began
# (`cache->accum` is false), so a stroke cut into pieces digs deeper at every
# cut. Replayed, it is Blender's one stroke.
MAX_OPEN_DABS = 64
# Counted against the replay AND the rewind before it: on a heavy state the
# rewind is most of a chunk. Measured in desktop 5.2.1: under Dynamic Topology
# on a 99,840-triangle sphere a chunk took 80-105 ms, 45-54 of them in the
# rewind, and a budget that counted only the replay never cut it.
REPLAY_BUDGET_MS = 25.0
# A stroke that was cut is made again whole when it ends, where that is
# expected to take no longer than this (`_make_whole`): a cut stroke is not
# Blender's stroke. Measured in desktop 5.2.1 against Blender's own stroke by
# the mouse (the same 50 points on a 91 x 91 grid, farthest a vertex moved):
# Layer 0.0500 by the mouse and whole, 0.0999 cut once; Clay Thumb 0.0777 and
# 0.0526 cut twice; Stretch/Move Cloth 0.1243 and 0.0058 cut eight times (the
# cloth simulation starts again at every cut); Push Cloth 0.0302 and 0.0351.
# The budget is for a stroke that would hold the app for a long while, and
# nothing less: a stroke left in pieces is not Blender's (measured in the app
# against desktop 5.2.1's mouse, 400 moves: Bend/Twist Cloth left in 134
# pieces moved 0.27 of what Blender's stroke did, Twist Boundary Cloth 0.06).
WHOLE_BUDGET_MS = 30000.0

# Sculpting on a Multires level costs what its BASE mesh costs, not what the
# level costs: every re-evaluation of the sculpted object (after a stroke is
# flushed, after any Undo of one) rebuilds the level's subdivision from the
# base mesh. Measured in desktop 5.2.1 on UV spheres at level 1, the level read
# back (`multires_display`) and one stroke step taken back (`ed.undo`):
#   base   482 vertices:    60 ms /    31 ms
#   base 1,986:            312      /   160
#   base 4,514:          1,049      /   520
#   base 8,066:          2,576      / 1,277   (flush_edits alone: 1,248)
#   base 12,642:         5,350      / 2,680
#   base 18,242:         9,822      / 4,840
#   base 49,922 (the review's 99,840-triangle sphere): 26.8 s / 13.3 s
# and the level hardly matters: the 1,986-vertex base read back in 312, 322
# and 366 ms at levels 1, 2 and 3 (8,066 to 129,026 level vertices). The app's
# own Blender does the same work about five times slower. Measured in the app
# (Designed for iPad, on this Mac) at level 1, a Draw stroke's end, its Undo
# and its Redo, each with the level mirrored back:
#   base   482:   0.44 s, 0.71 s, 0.39 s
#   base 1,986:   1.78 s, 2.69 s, 1.73 s
#   base 4,514:   5.43 s, 8.11 s, 5.48 s
# So a Multires is sculpted here only on a base mesh of up to this many
# vertices — a 64 x 32 UV sphere's 1,986 is in, at about 2.7 s for an Undo,
# the dearest thing it does.
MULTIRES_BASE_BUDGET = 2000
# And on a level of at most this many vertices: past the base mesh, the level
# itself starts to cost. Measured in desktop 5.2.1 on a 1,986-vertex base
# (`multires_display`, a Grab's `_sculpted_tree`, an Undo with the level read
# back; peak resident memory):
#   level 3,   129,026 vertices: read 0.40 s, Grab tree 0.08 s and +91 MB,  Undo 0.84 s
#   level 4,   516,098:          read 0.55 s, Grab tree 0.32 s and +370 MB, Undo 1.11 s
#   level 5, 2,064,386:          read 1.00 s, Grab tree 1.19 s and +1.06 GB, Undo 2.10 s
# and the app does the same work about five times slower (round 3's review
# put an Undo or a lift at levels 4-5 at 8-10 s there, and a Grab's tree at
# 534 MB). Levels 4 and 5 of the largest base are refused; a 482-vertex base
# still sculpts at level 4 (126,978 vertices).
MULTIRES_LEVEL_BUDGET = 300_000

# Voxel Remesh's output, reckoned in the mesh's OWN units — the units
# `object.voxel_remesh` measures `remesh_voxel_size` in (voxel_remesh_exec,
# object_remesh.cc); the volume, the world size and the object's scale do not
# enter (an unscaled 0.1 sphere and a 1 m sphere scaled to 0.1 look alike in
# the world and remeshed at 0.02 to 536 and 47,648 vertices).
#
# The first guard counted 2.5 vertices per voxel-sized square of the mesh's
# area. That holds for ordinary closed shapes (measured 1.02 for a cube to
# 1.71) and open sheets (2.08 to 2.42), but not for thin ones: OpenVDB rebuilds
# a feature thinner than a voxel as a tube or a blob about a voxel across, so
# the output's surface is not the input's. Round 3's review measured up to 7
# times the estimate; this round, in desktop 5.2.1 over 15 shapes at voxels of
# 0.1, 0.05 and 0.02 (2 m across), up to 53 times: 200 cubes of 4 mm became
# 256 vertices where area alone said 5, 30 hairs of 4 mm radius 1,218 where it
# said 271, a 1 cm rod 88 where it said 32.
#
# So the estimate is the area of the surface OpenVDB can make, offset by
# REMESH_OFFSET voxels — Steiner's formula, A + 2·d·M + 4π·d² per piece, with
# M the mesh's total mean curvature (edge length × the angle between its two
# faces, halved; an open edge counts as a fold of 180°) — and a loose piece
# with an open edge counts its area twice, since the remesher closes an open
# sheet into one with two sides. REMESH_VERTICES_PER_AREA vertices per
# voxel-sized square of that. Fitted over 46 remeshes (the 45, and 30 rods
# 0.1 mm thick at a 1 mm voxel: 104,104 vertices where area alone said
# 89,994): every one comes in under its estimate by at least a quarter;
# ordinary shapes are overestimated 1.25 (a sphere) to 3.2 times (Suzanne,
# whose open eyes count twice), thin ones up to 3.7 (the specks), where the
# old factor gave 1.03 to 2.45 on the ordinary ones.
REMESH_VERTICES_PER_AREA = 1.87
REMESH_OFFSET = 0.42
# Peak memory per output vertex: 1,178,936 vertices took desktop Blender from
# 395 to 925 MB (450 bytes each); rounded up as the Multires budget's is, for
# the undo step and the viewport's copy (_blenderkit_multires).
REMESH_PEAK_BYTES_PER_VERTEX = 800


# A stroke or an operation that was not made, and why, in words the banner
# shows. A plain RuntimeError, so the banner reads the sentence and not the
# name of an exception class (BpyBridge.readable strips "RuntimeError: ").
Refusal = RuntimeError


def _is_real_blender():
    return hasattr(bpy.ops.mesh.primitive_cube_add, 'get_rna_type')


def _refuse_during_stroke(what):
    """Nothing but the stroke's own chunks may touch the sculpt while a stroke
    is open: each chunk rewinds the step the stroke pushed last, so a step
    pushed between chunks would be the one rewound. Measured in desktop 5.2.1
    with this module: Mask ▸ Fill between two chunks was listed in the history
    and then undone by the next chunk's rewind (masked 1,986 -> 0), and the
    first chunk, no longer the step on top, was applied twice."""
    if _stroke is not None:
        raise Refusal(what + " waits until the sculpt stroke in progress has ended.")


def _sculpt_settings():
    return bpy.context.scene.tool_settings.sculpt


def _unified():
    return _sculpt_settings().unified_paint_settings


def _brush():
    return _sculpt_settings().brush


def _is_grab_tool(brush):
    kind = brush.sculpt_brush_type
    if kind == 'CLOTH' and getattr(brush, 'cloth_deform_type', '') == 'GRAB':
        return True
    return kind in GRAB_TOOL_TYPES


def _needs_location(brush):
    """paint_brush_type_require_location: whether a dab with no surface under
    it is dropped (most brushes) or still applied (the grab tools and the
    cloth deform brushes, which carry the first dab's location)."""
    kind = brush.sculpt_brush_type
    cloth_deform = (kind == 'CLOTH' and getattr(brush, 'cloth_deform_type', '') in ('GRAB', 'SNAKE_HOOK')) \
        or (kind != 'CLOTH' and getattr(brush, 'deform_target', 'GEOMETRY') == 'CLOTH_SIM')
    return not (kind in GRAB_TOOL_TYPES or cloth_deform)


# What Shift gives a stroke (smooth_brush_toggle_on, sculpt.cc): Mask, Slide
# Relax and Draw Face Sets have a smooth mode of their own, and any other brush
# is swapped for the Essentials brush Smooth, or for Blur where it paints, at
# its own size and until the stroke ends. The numbers are the two's Spacing as
# Blender ships them: what they have until Blender has loaded them.
OWN_SMOOTH_TYPES = {'MASK', 'TOPOLOGY', 'DRAW_FACE_SETS'}
SMOOTHING_BRUSHES = {'Smooth': 5, 'Blur': 10}


def _smoothing_name(brush):
    """The brush that makes Shift's stroke in `brush`'s place, or None for one
    that smooths by itself."""
    kind = brush.sculpt_brush_type
    if kind in OWN_SMOOTH_TYPES:
        return None
    return 'Blur' if kind in PAINT_TYPES else 'Smooth'


def _stroking(stroke):
    """The brush the stroke's dabs are made with: the one in hand, or for
    Shift's stroke the one Blender takes for it (`_smoothing_name`), in hand
    only while the stroke is open."""
    brush = _brush()
    name = stroke.get('smooth_with') if stroke is not None else None
    if name is None or brush is None or brush.name == name:
        return brush
    for other in bpy.data.brushes:
        library = other.library
        if other.name == name and library is not None \
                and library.filepath.endswith('essentials_brushes-mesh_sculpt.blend'):
            return other
    return types.SimpleNamespace(name=name, sculpt_brush_type=name.upper(), stroke_method='SPACE',
                                 spacing=SMOOTHING_BRUSHES[name])


def _relaxes_face_sets(stroke, brush):
    """Shift's stroke with Draw Face Sets, which moves the vertices along the
    sets' borders and leaves the sets as they are."""
    return bool(stroke.get('smooth')) and brush.sculpt_brush_type == 'DRAW_FACE_SETS'


def strategy(brush):
    """How a stroke with `brush` is streamed, or None for one this cannot
    make (a Curve stroke, which follows a paint curve Blender edits in a modal
    tool of its own).

    'anchored': the brush moves what is under its first dab by the mouse's
    whole travel, from the original positions (need_delta_from_anchored_origin
    in sculpt.cc, and the Anchored and Drag Dot strokes), so each chunk strokes
    [first dab, current dab] again. 'line': a Line stroke, straight from the
    first point to the current one. 'replay': everything else, replayed whole
    while it fits the budget above.
    """
    kind = brush.sculpt_brush_type
    method = brush.stroke_method
    if method == 'CURVE':
        return None
    cloth_sim = kind == 'CLOTH' or getattr(brush, 'deform_target', 'GEOMETRY') == 'CLOTH_SIM'
    if (kind in ANCHORED_TYPES and not cloth_sim) or method in ('ANCHORED', 'DRAG_DOT'):
        return 'anchored'
    if method == 'LINE':
        return 'line'
    return 'replay'


# --------------------------------------------------------------------------
# The brushes

_names = None


def essentials_path():
    """Blender's Essentials sculpt brushes, or '' when this build has none."""
    try:
        folder = bpy.utils.system_resource('DATAFILES', path='assets/brushes')
    except Exception:                               # noqa: BLE001 - no library is the answer
        return ''
    path = os.path.join(folder, ESSENTIALS_FILE) if folder else ''
    return path if path and os.path.isfile(path) else ''


def brushes():
    """The names of Blender's Essentials sculpt brushes, sorted; [] without
    the library. Read from the file without loading anything into the scene."""
    global _names
    if _names is None:
        path = essentials_path()
        if not path:
            return []
        with bpy.data.libraries.load(path, assets_only=True) as (source, _):
            _names = sorted(source.brushes)
    return list(_names)


# The tool system's name for each mode a brush is picked in.
_TOOL_MODES = {'SCULPT': 'SCULPT', 'VERTEX_PAINT': 'PAINT_VERTEX', 'WEIGHT_PAINT': 'PAINT_WEIGHT',
               'TEXTURE_PAINT': 'PAINT_TEXTURE'}


def ensure_view_tool(what, mode):
    """The 3D View's tool for `mode` in Blender's workspace, which
    `brush.asset_activate` needs, made if there is none, or a Refusal.

    `asset_activate` reads the 3D View's active tool for the mode
    (`WM_toolsystem_activate_brush_and_tool`) and dereferences it without
    asking whether there is one. A file saved in a paint or sculpt mode, opened
    with `load_ui=False` as the app opens every file, keeps the startup
    workspace, which has no tool for that mode until the mode is entered: the
    app's autosave, saved in Vertex Paint, crashed the app's bpy 5.3 on the
    Brush menu's first pick (EXC_BAD_ACCESS at 0xe0 in
    WM_toolsystem_activate_brush_and_tool, 2026-10-19), and desktop 5.2.1
    crashes the same way with the app's context. One implementation,
    `_blenderkit_context.give_brush_tool`, which also guards every other
    route to the operator (a script line, the console, Run, the operator
    search: `_blenderkit_context.UNSAFE_OPERATORS`); called under the 3D View
    override the caller holds, in `mode`."""
    if _TOOL_MODES.get(mode) is None or bpy.context.workspace is None:
        raise Refusal(what + " needs Blender's workspace and a brush mode, and this context has "
                      "neither.")
    try:
        _context_module().give_brush_tool(what)
    except RuntimeError as error:
        raise Refusal(str(error)) from None


def _context_module():
    """`_blenderkit_context`, imported, or loaded from beside this module where
    the site folder is not on the path (the desktop checks)."""
    module = sys.modules.get('_blenderkit_context')
    if module is None:
        try:
            import _blenderkit_context as module
        except ImportError:
            import importlib.util
            spec = importlib.util.spec_from_file_location(
                '_blenderkit_context', os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                    '_blenderkit_context.py'))
            module = importlib.util.module_from_spec(spec)
            sys.modules['_blenderkit_context'] = module
            spec.loader.exec_module(module)
    return module


def activate(name):
    """Makes an Essentials brush the sculpt brush, as the asset shelf does."""
    if name not in brushes():
        if not essentials_path():
            raise Refusal("Blender's Essentials brushes are not in this build, so there "
                          "is no " + name + " brush to pick.")
        raise Refusal("There is no Essentials sculpt brush called " + repr(name) + ".")
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.mode != 'SCULPT':
        raise Refusal("Pick a sculpt brush in Sculpt Mode.")
    _refuse_during_stroke("Picking a brush")
    if not _knife.on_main_thread():
        raise Refusal("Picking a brush works through Blender's 3D View, which exists on the main "
                      "thread only.")
    window, area, region = _knife.view3d("Picking a brush")
    with bpy.context.temp_override(window=window, area=area, region=region):
        ensure_view_tool("Picking a brush", 'SCULPT')
    result = bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',
                                          relative_asset_identifier=ASSET_PREFIX + name)
    if 'FINISHED' not in result or _brush() is None or _brush().name != name:
        raise Refusal("Blender could not load the " + name + " brush.")
    return name


def _size_owner():
    ups = _unified()
    return ups if ups.use_unified_size else _brush()


def _strength_owner():
    ups = _unified()
    return ups if ups.use_unified_strength else _brush()


def set_size(value):
    """Blender's brush Size: the diameter in pixels of the region the stroke
    runs in. Written where Blender reads it — the scene's unified setting while
    Unified Size is on (the default), the brush's own otherwise."""
    owner = _size_owner()
    if owner is None:
        raise Refusal("There is no sculpt brush to size.")
    # Every chunk replays the whole stroke at the size it reads then.
    _refuse_during_stroke("Size")
    owner.size = int(round(value))
    return owner.size


def set_strength(value):
    owner = _strength_owner()
    if owner is None:
        raise Refusal("There is no sculpt brush to set the strength of.")
    _refuse_during_stroke("Strength")
    owner.strength = float(value)
    return owner.strength


def _attribute_values(mesh, name, domain):
    attribute = mesh.attributes.get(name)
    if attribute is None or attribute.domain != domain:
        return None
    count = len(attribute.data)
    kind = 'f' if attribute.data_type == 'FLOAT' else 'i'
    values = array(kind, [0]) * count
    attribute.data.foreach_get('value', values)
    return values


def state():
    """What the sculpt header shows, as Blender holds it."""
    real = _is_real_blender()
    obj = bpy.context.view_layer.objects.active
    brush = _brush() if real else None
    ups = _unified() if real else None
    report = dict(real=real, essentials=bool(essentials_path()) if real else False,
                  object=obj.name if obj is not None else None,
                  mode=getattr(obj, 'mode', 'OBJECT') if obj is not None else 'OBJECT',
                  brush=brush.name if brush is not None else None)
    if not real:
        return report
    try:
        _, _, region = _knife.view3d(WHAT)
        report['region'] = [region.width, region.height]
    except RuntimeError:
        report['region'] = None
    if brush is not None:
        size, strength = _size_owner(), _strength_owner()
        report.update(size=size.size, strength=round(strength.strength, 4),
                      unified_size=ups.use_unified_size, unified_strength=ups.use_unified_strength,
                      brush_type=brush.sculpt_brush_type, stroke_method=brush.stroke_method,
                      spacing=brush.spacing, direction=getattr(brush, 'direction', ''),
                      strategy=strategy(brush))
    steps = _undo.blender_steps()
    report['undo_stack'] = len(steps) if steps is not None else None
    if obj is not None and obj.mode == 'SCULPT':
        # Where the gizmo of Move, Rotate and Scale stands.
        at = pivot_now()
        report['pivot'] = [round(c, 6) for c in at] if at is not None else None
    sculpt = _sculpt_settings()
    report.update(detail_type=sculpt.detail_type_method, detail_size=round(sculpt.detail_size, 4),
                  detail_percent=round(sculpt.detail_percent, 4),
                  detail_resolution=round(sculpt.constant_detail_resolution, 4))
    if obj is not None and obj.type == 'MESH':
        mesh = obj.data
        # The voxel size is in the mesh's own units (see REMESH_OFFSET),
        # so the header says what scale stands between them and the scene's.
        scale = obj.matrix_world.to_scale()
        report.update(dyntopo=bool(obj.use_dynamic_topology_sculpting),
                      voxel_size=round(mesh.remesh_voxel_size, 6),
                      scale=[round(s, 6) for s in scale],
                      vertices=len(mesh.vertices), faces=len(mesh.polygons),
                      multires_base_budget=MULTIRES_BASE_BUDGET)
        multires = next((m for m in obj.modifiers if m.type == 'MULTIRES'), None)
        report['multires'] = (dict(name=multires.name, levels=multires.levels,
                                   sculpt_levels=multires.sculpt_levels,
                                   total_levels=multires.total_levels)
                              if multires is not None else None)
        # Under dynamic topology the mesh holds what was last flushed from the
        # BMesh; the mask and face sets are read from it all the same.
        if active_multires(obj) is not None:
            # On a Multires level the mask lives in grid layers that no Python
            # API reads: after Mask ▸ Fill on a level, the mesh's '.sculpt_mask'
            # still counted 0 (desktop 5.2.1). Unknown, not zero.
            report['masked'] = None
        else:
            mask = _attribute_values(mesh, '.sculpt_mask', 'POINT')
            report['masked'] = sum(1 for v in mask if v > 0.0) if mask is not None else 0
        sets = _attribute_values(mesh, '.sculpt_face_set', 'FACE')
        report['face_sets'] = len(set(sets)) if sets is not None else 0
    return report


# --------------------------------------------------------------------------
# Preconditions

def _require(name):
    """The object a stroke on `name` would sculpt, with everything a stroke
    needs checked, or a Refusal that says what is missing."""
    if not _is_real_blender():
        raise Refusal("Blender's sculpt brushes run in Blender, and the simulator's "
                      "stand-in for Blender does not have them.")
    if not _knife.on_main_thread():
        raise Refusal("Sculpting aims Blender's 3D View, which exists on the main thread only.")
    obj = bpy.context.view_layer.objects.active
    if obj is None:
        raise Refusal("Sculpting needs an object. Select a mesh first.")
    if obj.name != name:
        raise Refusal("Sculpting works on the active object, and " + name + " is not it.")
    if obj.type != 'MESH':
        raise Refusal("Sculpting works on meshes, and " + obj.name + " is not one.")
    if obj.mode != 'SCULPT':
        raise Refusal(obj.name + " is not in Sculpt Mode.")
    if not obj.visible_get():
        raise Refusal(obj.name + " is hidden. Show it to sculpt it.")
    if not obj.data.polygons:
        raise Refusal(obj.name + " has no faces to sculpt.")
    brush = _brush()
    if brush is None:
        raise Refusal("There is no sculpt brush: Blender's Essentials brushes are not in "
                      "this build." if not essentials_path() else
                      "There is no sculpt brush. Pick one in the Brush menu.")
    if strategy(brush) is None:
        raise Refusal("The " + brush.name + " brush draws along a paint curve, which Blender "
                      "edits in a modal tool this app cannot run. Pick a Space or Dots stroke.")
    _require_brush_fits(obj, brush)
    _require_multires_fits(obj)
    _knife.require_gpu_context(WHAT)
    _require_undo_stack()
    return obj


def multires_base_refusal(obj, what=None, level=None):
    """Why `obj`'s Multires level is too heavy to sculpt here, or None: a base
    mesh past MULTIRES_BASE_BUDGET, or a level past MULTIRES_LEVEL_BUDGET.
    `level` is the sculpt level asked about (the one sculpted now when None);
    `what` names an operation that would make it."""
    count = len(obj.data.vertices)
    lead = (what + ": " if what else "")
    if count > MULTIRES_BASE_BUDGET:
        return (lead + "%s's base mesh has %s vertices. On a Multires level Blender rebuilds the "
                "level from the base mesh after every stroke and every Undo (measured in this app: "
                "8 s for an Undo on a 4,514-vertex base, 2.7 s on 1,986), so it sculpts Multires "
                "on base meshes of up to %s vertices. Dynamic Topology or Voxel Remesh add "
                "detail without it." % (obj.name, format(count, ','), format(MULTIRES_BASE_BUDGET, ',')))
    if level is None:
        modifier = active_multires(obj)
        level = modifier.sculpt_levels if modifier is not None else 0
    if level <= 0:
        return None
    import _blenderkit_multires
    shown = _blenderkit_multires.level_vertices(obj.data, level)
    if shown <= MULTIRES_LEVEL_BUDGET:
        return None
    highest = max((n for n in range(1, level) if _blenderkit_multires.level_vertices(obj.data, n)
                   <= MULTIRES_LEVEL_BUDGET), default=0)
    return (lead + "%s's Multires level %d has %s vertices. Blender reads a level back after every "
            "stroke and every Undo, and a Grab builds a search tree over all of it (measured in "
            "desktop 5.2.1 on a 1,986-vertex base at level 5, 2,064,386 vertices: 2.1 s an Undo and "
            "1.06 GB more memory for a Grab; the app is about five times slower), so it sculpts "
            "levels of up to %s vertices. Sculpt at level %d or lower."
            % (obj.name, level, format(shown, ','), format(MULTIRES_LEVEL_BUDGET, ','), highest))


def _require_multires_fits(obj):
    if active_multires(obj) is None:
        return
    said = multires_base_refusal(obj)
    if said is not None:
        raise Refusal(said + " To sculpt " + obj.name + "'s base mesh instead, set the "
                      "Multires's Sculpt level to 0.")


def refuse_heavy_multires():
    """Sculpt Mode's way in: refused, before Blender enters it, for an object
    whose Multires level is too heavy to sculpt here (MULTIRES_BASE_BUDGET):
    entering would read the level back, 26.8 s on the review's 49,922-vertex
    base, and every stroke after it would cost as much again. Nothing on the
    simulator's stand-in, which has no Multires."""
    if not _is_real_blender():
        return
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.type != 'MESH' or active_multires(obj) is None:
        return
    said = multires_base_refusal(obj)
    if said is not None:
        raise Refusal(said + " Set the Multires's Sculpt level to 0 in the Modifiers panel "
                      "to sculpt " + obj.name + "'s base mesh.")


def refuse_heavy_level(obj, level, what):
    """Refuses, in words, a Multires change that would leave `obj` sculpted
    on a level of a base mesh past MULTIRES_BASE_BUDGET while it is in Sculpt
    Mode: `level` is the sculpt level it would leave. Sculpt Mode's own way in
    asks this (`refuse_heavy_multires`); round 3's review found three ways
    round it from inside Sculpt Mode — the Modifiers panel's Subdivide, the
    operator search's `object.multires_subdivide` and the panel's Sculpt
    level stepper — each of which left Blender evaluating the level on every
    stroke and Undo (8 s an Undo on a 4,514-vertex base, measured in the
    app). Nothing for a level of 0, which sculpts the base mesh, under
    Dynamic Topology, or outside Sculpt Mode."""
    if not _is_real_blender() or obj is None or obj.type != 'MESH' or obj.mode != 'SCULPT':
        return
    if level <= 0 or obj.use_dynamic_topology_sculpting:
        return
    said = multires_base_refusal(obj, what, level)
    if said is not None:
        raise Refusal(said + " To sculpt " + obj.name + "'s base mesh, keep the Multires's "
                      "Sculpt level at 0.")


# The brushes that paint colour, blur it or smear it (brush_type_is_paint).
PAINT_TYPES = {'PAINT', 'SMEAR', 'BLUR'}
# Multires's own brushes, which work on its grids.
MULTIRES_TYPES = {'DISPLACEMENT_ERASER', 'DISPLACEMENT_SMEAR'}
# The brushes that change only an attribute, not the shape.
ATTRIBUTE_TYPES = PAINT_TYPES | {'MASK', 'DRAW_FACE_SETS'}


def active_multires(obj):
    """The Multires modifier Blender sculpts on, or None: enabled in the
    viewport, sculpting at a level above 0 and not on its base mesh, and not
    under dynamic topology (BKE_sculpt_multires_active)."""
    if obj.use_dynamic_topology_sculpting:
        return None
    for modifier in obj.modifiers:
        if modifier.type == 'MULTIRES' and modifier.show_viewport:
            if modifier.sculpt_levels > 0 and modifier.total_levels > 0 \
                    and not getattr(modifier, 'use_sculpt_base_mesh', False):
                return modifier
    return None


def _require_brush_fits(obj, brush):
    """What `sculpt_brush_stroke_invoke` refuses before a stroke starts, and
    `brush_stroke` called by EXEC_DEFAULT, as here, does not: without these
    checks the exec path takes Blender down. Measured in desktop 5.2.1 with the
    app's context: Erase Multires Displacement on a mesh with no Multires
    segfaults in do_brush_action; Paint Hard under dynamic topology aborts
    (std::bad_variant_access), and on a Multires level aborts too
    ("unreachable" in fill_node_data_grids). Blender's invoke says the same
    three things in its own words, which are used here."""
    kind = brush.sculpt_brush_type
    if kind in PAINT_TYPES:
        if obj.use_dynamic_topology_sculpting:
            raise Refusal("The " + brush.name + " brush is not supported in dynamic topology "
                          "mode. Turn Dynamic Topology off to paint.")
        if active_multires(obj) is not None:
            raise Refusal("The " + brush.name + " brush is not supported in multiresolution "
                          "mode.")
    if kind in MULTIRES_TYPES and active_multires(obj) is None:
        raise Refusal("The " + brush.name + " brush is only supported in multiresolution "
                      "mode: " + obj.name + " has no Multires level to sculpt. Add one first: "
                      "Remesh ▸ Add Multires and Subdivide, in the header.")
    # On a plain mesh the bundled bpy lets a Boundary brush work with no open
    # edge near it (sculpt_boundary.cc, `ios_virtual`: the vertex under the
    # brush stands in for the edge). Multires and Dynamic Topology still need
    # a real one, as in Blender.
    if kind == 'BOUNDARY' and active_multires(obj) is not None and not _has_open_edge(obj):
        # Blender's stroke does nothing here and says nothing (measured in
        # the app, 2026-12-09: a cube and a 40,962-vertex sphere, no vertex
        # moved, 28 ms a dab on the sphere all the same). The sentence is the
        # app's own, so the brush does not look broken.
        # A Plane after the header's Remesh is one of these (the user's
        # screenshot, 2026-12-09): voxel remeshing wraps an open surface in a
        # closed skin, here and on desktop.
        raise Refusal("The " + brush.name + " brush works on an open edge of the mesh, and "
                      + obj.name + " has none: it is closed all round, as every mesh is after "
                      "the Remesh button (voxel remeshing closes an open surface). To add "
                      "detail and keep the edges, undo the Remesh and use Remesh ▸ Add Multires "
                      "and Subdivide. On a closed mesh, hide some faces to make an edge.")
    if kind not in ATTRIBUTE_TYPES:
        key = obj.active_shape_key
        if key is not None and getattr(key, 'lock_shape', False):
            raise Refusal("The active shape key of " + obj.name + " is locked.")
        if key is not None and key.mute:
            raise Refusal("The active shape key of " + obj.name + " is muted.")


def _has_open_edge(obj):
    """Whether the mesh has an edge the Boundary brushes can take: one used
    by a single face, which is what hidden faces leave too
    (`boundary::is_vert_in_editable_boundary`). True whenever it cannot be
    told cheaply (dynamic topology, hidden faces), so nothing is refused that
    Blender would sculpt."""
    mesh = obj.data
    try:
        if obj.use_dynamic_topology_sculpting or mesh.attributes.get('.hide_poly') is not None:
            return True
        import numpy as np
        edges = np.empty(len(mesh.loops), dtype=np.int32)
        mesh.loops.foreach_get('edge_index', edges)
        uses = np.bincount(edges, minlength=len(mesh.edges))
        return bool((uses == 1).any())
    except Exception:
        return True


def _ensure_mask_layer(obj, smooth=False):
    """The mask the Mask brush writes. On a Multires level it lives in a grid
    layer that only the brush's invoke and the mask operators create, and a
    Mask stroke by EXEC_DEFAULT on a Multires object without it crashed desktop
    5.2.1. A box mask gesture outside the view creates the layer and masks
    nothing (measured: FINISHED, and the Mask stroke after it ran). Its undo
    step is one of the stroke's, counted with the rest. Without Multires the
    brush makes `.sculpt_mask` itself (measured), and nothing is needed, but
    for Shift's stroke, which smooths the mask there is: on a mesh with none
    it took the app's Blender down (2026-12-23)."""
    if active_multires(obj) is None and not (smooth and '.sculpt_mask' not in obj.data.attributes):
        return
    window, area, region = _knife.view3d(WHAT)
    with bpy.context.temp_override(window=window, area=area, region=region):
        result = bpy.ops.paint.mask_box_gesture(xmin=-20, xmax=-10, ymin=-20, ymax=-10, value=1.0)
    if 'FINISHED' not in result:
        raise Refusal("Blender could not make the mask layer the Mask brush writes.")


def _require_undo_stack():
    """Blender's undo stack, which a stroke writes its original positions to:
    without it `brush_stroke` segfaults. Created if Blender has none, in the
    one way it can be (`ed.undo_push`, which needs the main thread's window).
    Returns the number of steps created for it (0 or 1)."""
    steps = _undo.blender_steps()
    if steps:
        return 0
    context = bpy.context
    if context.window is None or context.screen is None:
        raise Refusal("Sculpting needs Blender's undo, which this thread has no window for.")
    if steps is None and bpy.ops.ed.undo.poll():
        # Unreadable, but an undo is possible: the stack is there.
        return 0
    result = bpy.ops.ed.undo_push(message=WHAT)
    if 'FINISHED' not in result:
        raise Refusal("Blender's undo could not be started, and a stroke needs it.")
    return 1


# --------------------------------------------------------------------------
# The view

def _camera_rotation(camera):
    """The app camera's axes in world space: right, up and back (toward the eye).

    `ViewportCamera` builds them from its angles: the eye is at
    target + (cos e sin a, -cos e cos a, sin e) × distance, right is
    (cos a, sin a, 0) and up is (-sin e sin a, sin e cos a, cos e).
    """
    a, e = camera['azimuth'], camera['elevation']
    right = Vector((math.cos(a), math.sin(a), 0.0))
    up = Vector((-math.sin(e) * math.sin(a), math.sin(e) * math.cos(a), math.cos(e)))
    back = Vector((math.cos(e) * math.sin(a), -math.cos(e) * math.cos(a), math.sin(e)))
    # Its roll (Shift+Numpad 4 and 6): right and up turned about `back`.
    r = camera.get('roll', 0.0)
    if r:
        right, up = right * math.cos(r) + up * math.sin(r), up * math.cos(r) - right * math.sin(r)
    return Matrix((right, up, back)).transposed()


def mapping(region_size, view):
    """(scale, W, H, w, h): region pixels per app point, and the two sizes.

    One region pixel per point when the app's view fits in Blender's region,
    so Blender's brush Size in pixels is the circle drawn in points; scaled
    down to fit otherwise. The two views share their centre."""
    W, H = region_size
    w, h = view
    scale = min(1.0, W / w, H / h)
    return scale, W, H, w, h


def to_region(point, mapped):
    scale, W, H, w, h = mapped
    x, y = point[0], point[1]
    return (W / 2.0 + (x - w / 2.0) * scale, H / 2.0 + (h / 2.0 - y) * scale)


def aim(space, rv3d, region, camera, view):
    """Points Blender's 3D View where the app's camera looks, with a lens that
    gives it the app's projection under `mapping`.

    Blender's perspective focal length is lens × max(W, H) / 72 pixels
    (measured: 1093.06 px for a 50 mm lens in a 1574 px region, 655.83 for
    30 mm), and orthographic one world unit is lens × max(W, H) / (72 ×
    view_distance) pixels (109.31 at 10 m and 50 mm). The app's is
    (h / 2) / tan(fovY / 2) points in both, orthographic at its pivot distance
    (`ViewportCamera.projectionMatrix`). So one lens serves both."""
    # `update()` below segfaults without a GPU context (GPU_matrix_frustum_set,
    # from view3d_winmatrix_set): measured when this check's own call to aim()
    # came before any stroke had started the GPU module. So aim() asks for it
    # itself, whoever calls it; it costs nothing once the GPU is up.
    _knife.require_gpu_context(WHAT)
    mapped = mapping((region.width, region.height), view)
    scale, W, H, w, h = mapped
    focal = (h / 2.0) / math.tan(camera['fov_y'] / 2.0)
    lens = 72.0 * scale * focal / max(W, H)
    if not 1.0 <= lens <= 250.0:
        raise Refusal("The view is too wide or too narrow for Blender's 3D View to match "
                      "(it would need a %.1f mm lens)." % lens)
    space.lens = lens
    if not camera.get('ortho'):
        space.clip_start = max(camera.get('near', 0.05), 1e-4)
    space.clip_end = max(camera.get('far', 1000.0), space.clip_start * 2)
    rv3d.view_rotation = _camera_rotation(camera).to_quaternion()
    rv3d.view_location = Vector(camera['target'])
    rv3d.view_distance = camera['distance']
    rv3d.view_perspective = 'ORTHO' if camera.get('ortho') else 'PERSP'
    rv3d.update()
    return mapped


# --------------------------------------------------------------------------
# Adjust Strength for Spacing

def _falloff_strength(brush, distance):
    """BKE_brush_curve_strength(brush, distance, 1): the brush's falloff at a
    distance from its centre, in radii."""
    if distance >= 1.0:
        return 0.0
    p = 1.0 - distance
    preset = getattr(brush, 'curve_distance_falloff_preset', None) or getattr(brush, 'curve_preset', 'SMOOTH')
    if preset == 'CUSTOM':
        curve = getattr(brush, 'curve_distance_falloff', None) or getattr(brush, 'curve', None)
        if curve is None:
            return p
        curve.initialize()
        return curve.evaluate(curve.curves[0], distance)
    if preset == 'SHARP':
        return p * p
    if preset == 'SMOOTH':
        return 3.0 * p * p - 2.0 * p * p * p
    if preset == 'SMOOTHER':
        return p ** 3 * (p * (p * 6.0 - 15.0) + 10.0)
    if preset == 'ROOT':
        return math.sqrt(p)
    if preset == 'LIN':
        return p
    if preset == 'CONSTANT':
        return 1.0
    if preset == 'SPHERE':
        return math.sqrt(2.0 * p - p * p)
    if preset == 'POW4':
        return p ** 4
    if preset == 'INVSQUARE':
        return p * (2.0 - p)
    return p


_PATCHED = None


def patched():
    """Whether this Blender carries the app's three changes to Sculpt Mode
    (blender_ios/bpy_ios_sculpt.patch in python-ios-lib): a stroke run by
    `brush_stroke`'s exec is given the spacing factor and the cursor location
    a stroke drawn with the mouse has, a filter's drag is replayed with no
    window, and Cloth Filter can be executed. The Cloth Filter operator says
    so by a property the patch adds."""
    global _PATCHED
    if _PATCHED is None:
        try:
            _PATCHED = 'replay' in bpy.ops.sculpt.cloth_filter.get_rna_type().properties
        except Exception:
            _PATCHED = False
    return _PATCHED


def overlap_factor(brush):
    """paint_stroke_integrate_overlap(brush, 1): what Blender's stroke
    multiplies a dab's strength by when the brush has Adjust Strength for
    Spacing on, so that dabs laid closer together are each weaker."""
    spacing = float(brush.spacing)
    if not (getattr(brush, 'use_space_attenuation', False) and spacing < 100):
        return 1.0
    spacing = max(spacing, 0.1)
    count = int(100 / spacing)
    step = spacing / 50.0
    most = 0.0
    for i in range(10):
        start = i * 0.1 - 1.0
        total = sum(_falloff_strength(brush, abs(start + k * step)) for k in range(count))
        most = max(most, abs(total))
    return 1.0 / most if most else 1.0


# How each kind of brush takes the factor (brush_strength, sculpt.cc): 'full'
# multiplies the squared strength by it, 'half' by (1 + factor) / 2, and the
# rest leave it out.
_OVERLAP_FULL = {'DRAW', 'DRAW_SHARP', 'LAYER', 'DISPLACEMENT_ERASER', 'DRAW_FACE_SETS', 'TOPOLOGY',
                 'SMEAR', 'BLUR', 'DISPLACEMENT_SMEAR', 'CLAY_STRIPS', 'CLAY_THUMB',
                 'INFLATE', 'PINCH', 'SCENE_PROJECT'}
_OVERLAP_HALF = {'CLAY', 'MULTIPLANE_SCRAPE', 'NUDGE'}


def _spacing_attenuation(brush, mode):
    """(strength scale, pressure scale) that give a stroke made by
    `brush_stroke`'s exec the strength Blender's own stroke has.

    Blender sets the factor above on every dab of a stroke it spaces itself
    (PaintStroke::space_stroke, and its first dab), and a stroke run by
    EXEC_DEFAULT is left at 1 (PaintStroke's start). Measured in desktop
    5.2.1 with the same 50 points on a 91 x 91 grid: Draw moved vertices at
    most 0.0212 stroked by the mouse and 0.0775 by exec. The factor cannot be
    handed to the operator, so the brush's Strength is scaled for the length
    of the call to what gives the same product: the strength enters squared,
    so by the factor's root."""
    if patched():
        # Blender sets the factor itself there, dab by dab.
        return 1.0, 1.0
    if brush.stroke_method not in ('SPACE', 'LINE') or _is_grab_tool(brush):
        return 1.0, 1.0
    factor = overlap_factor(brush)
    if factor == 1.0:
        return 1.0, 1.0
    kind = brush.sculpt_brush_type
    half = (1.0 + factor) / 2.0
    if kind in ('CREASE', 'BLOB'):
        # These divide their pinch by the Strength squared, to take it out
        # (do_crease_brush), so a scaled Strength pinches harder: measured,
        # Crease Polish moved 4.29 times what the mouse's stroke did. Their
        # strength follows the pressure in a straight line, which carries the
        # factor instead where the brush has Strength Pressure on.
        if getattr(brush, 'use_pressure_strength', False):
            return 1.0, factor
        return math.sqrt(factor), 1.0
    if kind in _OVERLAP_FULL:
        return math.sqrt(factor), 1.0
    if kind in _OVERLAP_HALF:
        return math.sqrt(half), 1.0
    if kind == 'MASK':
        return (math.sqrt(half) if brush.mask_tool == 'DRAW' else 1.0), 1.0
    if kind == 'PLANE':
        items = [item.identifier for item in brush.bl_rna.properties['direction'].enum_items]
        inward = bool(items) and brush.direction != items[0]
        flipped = inward != (mode == 'INVERT')
        swap = getattr(brush, 'plane_inversion_mode', '') == 'SWAP_DEPTH_AND_HEIGHT'
        return math.sqrt(factor if flipped and not swap else half), 1.0
    if kind == 'CLOTH':
        # Snake Hook takes the strength as it is, the others squared.
        return (factor if brush.cloth_deform_type == 'SNAKE_HOOK' else math.sqrt(factor)), 1.0
    if kind == 'PAINT':
        # The Paint brush's strength is its pressure squared times the factor,
        # and its Strength is the colour's opacity: the factor goes into the
        # pressure where the brush's strength follows it.
        if getattr(brush, 'use_pressure_strength', False):
            return 1.0, math.sqrt(factor)
        return 1.0, 1.0
    return 1.0, 1.0


# --------------------------------------------------------------------------
# The stroke

_stroke = None


_OPEN = None
# Off, every stroke is made the way it was before Blender could keep one
# open: for comparing the two.
OPEN_STROKES = True


def keeps_strokes_open():
    """Whether this Blender's `brush_stroke` can leave its stroke open for the
    next call to go on with (its `open` property, bpy_ios_sculpt.patch): the
    finger's stroke is then Blender's one stroke, given its dabs as they come
    as the mouse gives them to the modal operator, where otherwise every chunk
    takes the stroke back and makes it again with the dabs that came since
    (`chunk`). Measured in the app before it (2026-12-09), Drag Cloth on a
    40,962-vertex sphere: the stroke cut into 27 strokes, each its own
    simulation, and 715 ms at the lift to make it again whole."""
    global _OPEN
    if _OPEN is None:
        try:
            _OPEN = 'open' in bpy.ops.sculpt.brush_stroke.get_rna_type().properties
        except Exception:
            _OPEN = False
    return _OPEN and OPEN_STROKES


def _stroke_elements(dabs, location=None, start=True):
    names = ('name', 'location', 'mouse', 'mouse_event', 'pressure', 'size', 'time',
             'is_start', 'x_tilt', 'y_tilt', 'pen_flip')
    known = {p.identifier for p in bpy.types.OperatorStrokeElement.bl_rna.properties}
    elements = []
    for i, dab in enumerate(dabs):
        x, y, pressure, when = dab
        element = dict(name='', location=tuple(location) if location is not None else (0.0, 0.0, 0.0),
                       mouse=(x, y), mouse_event=(x, y), pressure=pressure,
                       size=float(_size_owner().size), time=when, is_start=start and i == 0,
                       x_tilt=0.0, y_tilt=0.0, pen_flip=False)
        elements.append({k: v for k, v in element.items() if k in names and k in known})
    return elements


def _size_factor(brush, pressure):
    """The brush's Size pressure curve at `pressure` (`curve_size`)."""
    curve = getattr(brush, 'curve_size', None)
    if curve is None:
        return pressure
    try:
        return curve.evaluate(curve.curves[0], pressure)
    except Exception:
        curve.initialize()
        return curve.evaluate(curve.curves[0], pressure)


def _spacing(stroke, pressure, delta=0.0, length=0.0):
    """PaintStroke::space_stroke's step, in region pixels: the brush radius
    (at least a pixel) times its spacing percentage over 50, with the
    spacing-pressure term Blender applies for a Space stroke.

    A brush whose Size follows the pressure is spaced by the size it has
    (`paint_space_stroke_spacing_variable`): the mean of the step at the last
    dab's size and at the size the next one will have, `delta` being the
    pressure still to come over the `length` still to go. Measured against
    desktop 5.2.1 with a pen pressing from 0.25 to 1: Clay Thumb was 24% off
    while this spaced it by the full size."""
    brush = _stroking(stroke)
    spacing = brush.spacing
    if brush.stroke_method in ('SPACE', 'LINE') and getattr(brush, 'use_pressure_spacing', False):
        spacing = spacing * (1.5 - pressure)
    full = _size_owner().size / 2.0

    def step(size_factor):
        return max(1.0, max(1.0, full * size_factor) * spacing / 50.0)

    if not getattr(brush, 'use_pressure_size', False) or length <= 0.0:
        return step(1.0)
    q = step(_size_factor(brush, 1.0)) * delta / (2.0 * length)
    if q >= 1.0:
        return step(1.0)
    grown = pressure * (1.0 + q) / (1.0 - q)
    return 0.5 * (step(_size_factor(brush, pressure)) + step(_size_factor(brush, grown)))


def _is_spaced(brush):
    return brush.stroke_method == 'LINE' or (
        brush.stroke_method == 'SPACE' and (brush.sculpt_brush_type == 'CLOTH' or not _is_grab_tool(brush)))


# A brush that is not spaced makes a dab for every pointer event, and a slow
# one cannot keep up with a finger's: the events wait, each chunk brings more
# of them than the last, and the stroke falls seconds behind the finger.
# Measured in the app on a 40,962-vertex sphere (2026-12-09), Grab Cloth at
# about 33 ms a dab: chunks of 2, 5, 10, 19 and 24 dabs, the last 760 ms.
# Desktop Blender never sees those events: while it is busy the system folds
# the mouse's moves into the latest one. So a chunk that arrives while the
# stroke is slower than this is taken as its newest point alone.
COALESCE_OVER_MS = 12.0


def _space(stroke, points):
    """The dabs Blender's modal stroke would add for `points`, continuing the
    stroke so far. Points are (x, y, pressure, time) in region pixels."""
    dabs = []
    brush = _stroking(stroke)
    # paint_space_stroke_enabled: a Space stroke, and not a grab tool (the
    # cloth brush is spaced whatever it deforms). A Line is spaced too, at
    # its end (`paint_stroke_line_end` calls `paint_space_stroke` without
    # asking): it used to send the line's two ends alone (round 4's review).
    spaced = _is_spaced(brush)
    if stroke.get('air'):
        # Already the timer's dabs (`_airbrush`), some where the last one was.
        if points:
            stroke['last'] = points[-1]
        return list(points)
    for point in points:
        last = stroke['last']
        if last is None:
            dabs.append(point)
            stroke['last'] = point
            continue
        if not spaced:
            if (point[0], point[1]) != (last[0], last[1]):
                dabs.append(point)
                stroke['last'] = point
            continue
        dx, dy = point[0] - last[0], point[1] - last[1]
        length = math.hypot(dx, dy)
        if length <= 0.0:
            continue
        ux, uy = dx / length, dy / length
        x, y, pressure, when = last
        remaining = length
        while True:
            step = _spacing(stroke, pressure, point[2] - pressure, remaining)
            if remaining < step:
                break
            x, y = x + ux * step, y + uy * step
            t = 1.0 - (remaining - step) / length
            pressure = last[2] + (point[2] - last[2]) * t
            when = last[3] + (point[3] - last[3]) * t
            dabs.append((x, y, pressure, when))
            remaining -= step
        stroke['last'] = (x, y, pressure, when) if dabs else last
    return dabs


def _surface_location(obj, region, rv3d, point):
    """Where the view's ray under `point` meets the surface Blender sculpts,
    in the object's own space, or None: the location Blender's stroke starts a
    Grab at (`stroke_get_location_bvh` raycasts the sculpt session's PBVH).

    That surface is not always the evaluated mesh. On a Multires level it is
    the level, and the evaluated mesh in Sculpt Mode is the base: measured in
    desktop 5.2.1 on a 2-level Multires cube, the base was hit 0.272 from where
    the level is, and a Grab anchored there moved 0 of the level's 98 vertices
    while pushing two undo steps. With a generative modifier (Subdivision,
    Mirror) it is the base mesh with only the deforming modifiers, where the
    evaluated mesh is the subdivided one (0.003 to 0.011 off on the dinosaur's
    body). Without modifiers the evaluated mesh is the sculpted one."""
    from bpy_extras import view3d_utils
    _tag_moved()
    origin = view3d_utils.region_2d_to_origin_3d(region, rv3d, point[:2])
    direction = view3d_utils.region_2d_to_vector_3d(region, rv3d, point[:2])
    inverse = obj.matrix_world.inverted()
    local_origin = inverse @ origin
    local_direction = (inverse.to_3x3() @ direction).normalized()
    tree = _sculpted_tree(obj)
    if tree is not None:
        location, _, _, _ = tree.ray_cast(local_origin, local_direction)
        return Vector(location) if location is not None else None
    own = _own_surface_hit(obj, local_origin, local_direction)
    if own is not NotImplemented:
        return own
    depsgraph = bpy.context.evaluated_depsgraph_get()
    hit, location, _, _ = obj.evaluated_get(depsgraph).ray_cast(local_origin, local_direction)
    return Vector(location) if hit else None


# From this many vertices, `_surface_location` finds the surface of a mesh
# sculpted in place with `_ray_hit` and not with Blender's ray cast.
RAY_HIT_FROM = 20000


def _ray_hit(mesh, origin, direction):
    """Where the ray from `origin` along `direction` first meets one of the
    mesh's triangles, as three floats in the mesh's space, or None.

    What `Object.ray_cast` answers, without the tree it builds first.
    Blender builds a BVH of every triangle for one ray and builds it again
    after every stroke, since every stroke moves the mesh: measured in the
    app on a 378,008-vertex mesh (2026-12-04), 392 to 402 ms for the first
    ray after a change, on top of 47 to 66 ms evaluating the mesh, so every
    Grab began with the app standing still for nearly half a second.

    Here every vertex is put in a frame around the ray (two axes across it,
    one along it), a triangle is a candidate when its corners are on both
    sides of the ray on both axes across, and only the candidates — a few
    hundred of 756,012 — are tested exactly, by the edge functions of the ray's
    point in the triangle seen along the ray."""
    import numpy as np

    count = len(mesh.vertices)
    layer = mesh.attributes.get('position')
    corner = mesh.attributes.get('.corner_vert')
    if layer is None or corner is None or len(layer.data) != count:
        raise ValueError("the mesh's arrays cannot be read whole")
    mesh.calc_loop_triangles()
    triangles = len(mesh.loop_triangles)
    if count == 0 or triangles == 0:
        return None
    co = np.empty(count * 3, dtype=np.float32)
    layer.data.foreach_get('vector', co)
    co = co.reshape(count, 3)
    along = np.array(direction, dtype=np.float64)
    along /= np.linalg.norm(along)
    start = np.array(origin, dtype=np.float64)
    helper = np.array((1.0, 0.0, 0.0) if abs(along[0]) < 0.9 else (0.0, 1.0, 0.0))
    across = np.cross(along, helper)
    across /= np.linalg.norm(across)
    other = np.cross(along, across)
    u = co @ across - start @ across
    v = co @ other - start @ other
    loops = np.empty(3 * triangles, dtype=np.uint32)
    mesh.loop_triangles.foreach_get('loops', loops)
    of_corner = np.empty(len(mesh.loops), dtype=np.int32)
    corner.data.foreach_get('value', of_corner)
    corners = of_corner[loops].reshape(triangles, 3)
    right = (u > 0)[corners]
    above = (v > 0)[corners]
    candidates = corners[(right.any(axis=1) & ~right.all(axis=1)) & (above.any(axis=1) & ~above.all(axis=1))]
    if len(candidates) == 0:
        return None
    cu, cv = u[candidates], v[candidates]
    e0 = cu[:, 1] * cv[:, 2] - cu[:, 2] * cv[:, 1]
    e1 = cu[:, 2] * cv[:, 0] - cu[:, 0] * cv[:, 2]
    e2 = cu[:, 0] * cv[:, 1] - cu[:, 1] * cv[:, 0]
    total = e0 + e1 + e2
    inside = (total != 0) & (((e0 >= 0) & (e1 >= 0) & (e2 >= 0)) | ((e0 <= 0) & (e1 <= 0) & (e2 <= 0)))
    if not inside.any():
        return None
    weights = np.stack((e0, e1, e2), axis=1)[inside] / total[inside][:, None]
    depth = co[candidates[inside]].astype(np.float64) @ along - start @ along
    distance = (weights * depth).sum(axis=1)
    distance = distance[distance >= 0]
    if len(distance) == 0:
        return None
    return tuple(start + along * distance.min())


def _own_surface_hit(obj, origin, direction):
    """`_surface_location`'s answer from the mesh itself, for a mesh Blender
    sculpts in place (no modifier, shape key or Dynamic Topology: its own
    positions are the surface, the evaluated mesh's to the bit) and big
    enough for Blender's tree to be felt; NotImplemented for any other."""
    mesh = obj.data
    if (len(mesh.vertices) < RAY_HIT_FROM or obj.use_dynamic_topology_sculpting
            or len(obj.modifiers) or mesh.shape_keys is not None):
        return NotImplemented
    try:
        location = _ray_hit(mesh, origin, direction)
    except (ImportError, AttributeError, RuntimeError, TypeError, ValueError, KeyError):
        return NotImplemented
    return Vector(location) if location is not None else None


# The BVH of the surface a Grab starts on, when it is not the evaluated
# mesh: (key, tree), by object. See _sculpted_tree.
_tree_cache = {}


def _sculpted_tree(obj):
    """A BVH of the surface Blender sculpts, for `_surface_location`, or None
    when the evaluated mesh is that surface (no modifier in the viewport)."""
    from mathutils.bvhtree import BVHTree
    if active_multires(obj) is not None:
        display = multires_display(obj)
        if display is None:
            return None
        key = ('level', _display_cache[obj.name][0])
        cached = _tree_cache.get(obj.name)
        if cached is not None and cached[0] == key:
            return cached[1]
        co, _, tris, _ = display
        vertices = list(zip(co[0::3], co[1::3], co[2::3]))
        triangles = list(zip(tris[0::3], tris[1::3], tris[2::3]))
        tree = BVHTree.FromPolygons(vertices, triangles, all_triangles=True)
        _tree_cache.clear()
        _tree_cache[obj.name] = (key, tree)
        return tree
    if not any(m.show_viewport for m in obj.modifiers):
        return None
    # Read fresh each time: it is asked once per Grab, at the stroke's start.
    depsgraph = bpy.context.evaluated_depsgraph_get()
    return BVHTree.FromObject(obj, depsgraph, deform=True, cage=True)


# The mark of a stroke whose end never came, for the next stroke to count its
# steps from (see begin).
_orphan_mark = None


def _ensure_brush_tool(window, area, region):
    """The 3D View's brush tool, which `brush_stroke` polls for.

    A file saved in Sculpt Mode — the app's own autosave, written while
    sculpting — opens with `load_ui=False` in Sculpt Mode but with no tool
    running in the 3D View's area, and `brush_stroke.poll()` is False there:
    measured in desktop 5.2.1 on files saved plain, under Dynamic Topology and
    on a Multires level, every stroke was refused until the mode was left and
    entered again. `wm.tool_set_by_id('builtin.brush')` starts the tool: the
    poll passes, the brush is the one it was, Blender's undo stack gains no
    step, and a stroke then sculpts (57 vertices moved on the plain file)."""
    with bpy.context.temp_override(window=window, area=area, region=region):
        if bpy.ops.sculpt.brush_stroke.poll():
            return
        bpy.ops.wm.tool_set_by_id(name='builtin.brush', space_type='VIEW_3D')


def begin(name, camera, view, mode='NORMAL'):
    """Starts a stroke on `name`, with the app's camera and 3D View size.

    `camera`: target, distance, azimuth, elevation, fov_y, ortho, near, far,
    as `ViewportCamera` holds them. `view`: the 3D View's width and height in
    points. `mode`: NORMAL, INVERT (Blender's Ctrl) or SMOOTH (its Shift)."""
    global _stroke, _orphan_mark
    if _stroke is not None:
        # A stroke whose end never came: its steps are on Blender's stack and
        # not in the history. This stroke counts from its mark, so the history
        # step it makes holds both, and one Undo takes both back, rather than
        # leaving them under it where the next Undo would stop short.
        if _orphan_mark is None:
            _orphan_mark = _stroke['mark']
        try:
            _close_open(_stroke)
        except RuntimeError:
            pass
        _stroke = None
    if mode not in ('NORMAL', 'INVERT', 'SMOOTH'):
        raise Refusal("A stroke is NORMAL, INVERT or SMOOTH, not " + repr(mode) + ".")
    # Shift is the operator's `brush_toggle` and Ctrl its `mode`, which has no
    # SMOOTH.
    smooth = mode == 'SMOOTH'
    if smooth:
        mode = 'NORMAL'
    # _require makes Blender's undo stack if there is none, before the mark:
    # the step that starts it is the one the stroke is undone back to.
    steps = _undo.blender_steps()
    fresh = steps is not None and not steps
    obj = _require(name)
    brush = _brush()
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    _ensure_brush_tool(window, area, region)
    with bpy.context.temp_override(window=window, area=area, region=region):
        mapped = aim(space, space.region_3d, region, camera, view)
        if not bpy.ops.sculpt.brush_stroke.poll():
            raise Refusal("Blender's sculpt brush cannot run on " + obj.name + " here.")
    mark = _orphan_mark if _orphan_mark is not None else _undo.mark()
    if brush.sculpt_brush_type == 'MASK':
        _ensure_mask_layer(obj, smooth)
    _orphan_mark = None
    # On a Multires level nothing a chunk makes can be shown until the stroke
    # ends (`_mirror`), and taking a chunk back to replay it costs a rebuild
    # of the level (MULTIRES_BASE_BUDGET): 31 ms a chunk on a 482-vertex base,
    # 13.3 s on the review's 49,922. So the stroke is gathered, and made as
    # Blender's one stroke when the finger lifts — what it shows then is
    # exactly what Blender made, and nothing is shown before.
    deferred = active_multires(obj) is not None
    smooth_with = _smoothing_name(brush) if smooth else None
    # Smooth and Blur are spaced brushes that move nothing by the mouse's
    # travel, whatever the brush they stand in for does.
    streamed = 'replay' if smooth_with is not None else strategy(brush)
    _stroke = dict(object=obj.name, camera=dict(camera), view=tuple(view), mode=mode,
                   smooth=smooth, smooth_with=smooth_with, held=brush.name,
                   brush=brush.name, strategy=streamed, deferred=deferred, mapped=mapped,
                   last=None, dabs=[], open=[], first=None, current=None, location=None,
                   rewindable=False, loads=getattr(_undo, '_loads', 0), segments=0, total=0,
                   anchor=None, mark=mark, top=_undo.mark(), moved=False, rewind_ms=0.0,
                   chunks=0, pushed=0, timings=[], fresh=fresh,
                   all=[], location0=None, has_location0=False, steps=0, cut_ms=0.0, last_ms=0.0,
                   samples=[], sample_at=0,
                   input_samples=_input_samples(_stroking(dict(smooth_with=smooth_with))),
                   continuing=(not deferred and keeps_strokes_open()
                               and streamed in ('replay', 'anchored')),
                   is_open=False)
    return dict(strategy='deferred' if deferred else _stroke['strategy'], brush=brush.name,
                scale=mapped[0], region=[mapped[1], mapped[2]])


def _input_samples(brush):
    """BKE_brush_input_samples_get: the brush's Input Samples, or the scene's
    where they are unified."""
    unified = _unified()
    if getattr(unified, 'use_unified_input_samples', False):
        count = unified.input_samples
    else:
        count = getattr(brush, 'input_samples', 1)
    return min(max(int(count), 1), 64)


def _average_samples(stroke, converted):
    """Blender's Input Samples (PaintStroke::add_sample and
    calc_average_sample): the stroke goes through the mean of the last so
    many places the pointer was reported at, pressure too, so it trails the
    pointer and is smoother. Clay Strips ships with 6. Measured in desktop
    5.2.1 with the mouse moved in 2 steps of 400 px: Clay Strips reached half
    of the way, and all of it once this was done here."""
    count = stroke['input_samples']
    if count <= 1:
        return converted
    ring = stroke['samples']
    averaged = []
    for x, y, pressure, when in converted:
        if len(ring) < count:
            ring.append((x, y, pressure))
        else:
            ring[stroke['sample_at']] = (x, y, pressure)
        stroke['sample_at'] = (stroke['sample_at'] + 1) % count
        n = float(len(ring))
        averaged.append((sum(sample[0] for sample in ring) / n, sum(sample[1] for sample in ring) / n,
                         sum(sample[2] for sample in ring) / n, when))
    return averaged


def _close_open(stroke):
    """Ends the stroke Blender was keeping open for `stroke`, which is when
    it pushes its undo step. Returns whether it pushed one."""
    if not stroke.get('is_open'):
        return False
    stroke['is_open'] = False
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    with bpy.context.temp_override(window=window, area=area, region=region):
        aim(space, space.region_3d, region, stroke['camera'], stroke['view'])
        pushed = _run(stroke, [], stroke['location'] is None, opening=2)
    if pushed:
        stroke['pushed'] += 1
        stroke['steps'] += 1
    return pushed


def _run(stroke, elements, override_location, opening=0, anchor=False):
    """One `brush_stroke`, and whether it pushed an undo step. `anchor`: the
    dab at zero strength under a stroke (`_anchor`), which stays with the brush
    in hand: that strength is not the smoothing brush's.

    Whether it did is read from Blender's stack, not from what the operator
    returns: called by EXEC_DEFAULT it answers FINISHED whether or not its
    stroke started (sculpt_brush_stroke_exec returns FINISHED unconditionally),
    and a stroke whose every dab missed the surface starts nothing and pushes
    nothing. Taken for a step, the next chunk's Undo would have taken back the
    step before the stroke. Where the stack cannot be read, FINISHED it is."""
    # Room on Blender's stack for this stroke's steps: it drops its oldest
    # past `undo_steps` when one is pushed, which could be the history's.
    _undo.reserve(stroke['pushed'] + 2)
    before = _undo.mark()
    brush = _brush() if anchor else _stroking(stroke)
    strength_scale, pressure_scale = _spacing_attenuation(brush, stroke['mode'])
    if pressure_scale != 1.0:
        elements = [dict(element, pressure=element['pressure'] * pressure_scale) for element in elements]
    owner = _strength_owner()
    kept = owner.strength
    # A cloth brush with a Local simulation area simulates around the place
    # Blender's own brush cursor was last drawn (`ss.cursor_location`, set by
    # paint_cursor.cc and by nothing a script can call), which here is the
    # object's origin (no operator sets it either: each reaches
    # `cursor_geometry_info_update` without the sampled normal, which returns
    # before the cursor's location is written; Sample Detail Size was tried
    # for it and left Grab Cloth moving nothing): measured in desktop 5.2.1 under -b, Grab Cloth moved
    # nothing at all away from the origin, where the mouse's stroke moved
    # vertices 0.2522. A Dynamic area is taken from the dab's own location,
    # which for Grab Cloth is where the stroke began: the same area.
    # (A patched Blender keeps the cursor's location itself: see `patched`.)
    local_area = (not patched()
                  and (brush.sculpt_brush_type == 'CLOTH'
                       or getattr(brush, 'deform_target', 'GEOMETRY') == 'CLOTH_SIM')
                  and getattr(brush, 'cloth_simulation_area_type', '') == 'LOCAL')
    try:
        if local_area:
            brush.cloth_simulation_area_type = 'DYNAMIC'
        if strength_scale != 1.0:
            owner.strength = kept * strength_scale
        # `opening`: 1 leaves the stroke open after these elements, 2 ends
        # the open one (`keeps_strokes_open`).
        more = dict(open=opening) if opening else {}
        if stroke.get('smooth') and not (anchor and stroke['smooth_with'] is not None):
            more['brush_toggle'] = 'SMOOTH'
        result = bpy.ops.sculpt.brush_stroke('EXEC_DEFAULT', True, stroke=elements,
                                             mode=stroke['mode'],
                                             override_location=override_location, **more)
    finally:
        if strength_scale != 1.0:
            _strength_owner().strength = kept
        if local_area:
            _brush().cloth_simulation_area_type = 'LOCAL'
    stroke['held'] = getattr(_brush(), 'name', None)
    if 'FINISHED' not in result:
        return False
    if opening == 1:
        # Open, the stroke has pushed nothing yet: FINISHED says it started.
        return True
    if before is None:
        return True
    return _undo.mark() != before


def _undo_last():
    """Takes back the step this stroke pushed last, so the next chunk can
    replace it (the anchored and replayed brushes)."""
    _undo.settle()
    result = bpy.ops.ed.undo()
    if 'FINISHED' not in result:
        raise Refusal("Blender's undo could not take the stroke back to replace it.")


def _redo_last():
    """Puts back the step `_undo_last` took back (see `chunk`)."""
    _undo.settle()
    result = bpy.ops.ed.redo()
    if 'FINISHED' not in result:
        raise Refusal("Blender's undo could not put the stroke's last step back.")


def _check_between_chunks(stroke):
    """What `_require` checked at the start and a chunk cannot assume: the
    object is still active and sculpted with the same brush, and no file load
    has freed the undo stack a stroke writes to (a load would, and the stroke
    would then segfault). Cheap, so it runs before every chunk."""
    if not _knife.on_main_thread():
        raise Refusal("Sculpting aims Blender's 3D View, which exists on the main thread only.")
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.name != stroke['object'] or obj.mode != 'SCULPT':
        raise Refusal("The stroke's object left Sculpt Mode part way through.")
    brush = _brush()
    if brush is None or brush.name != stroke['held']:
        raise Refusal("The brush changed part way through the stroke.")
    if getattr(_undo, '_loads', 0) != stroke['loads']:
        raise Refusal("A file was loaded part way through the stroke.")
    return obj


def _check_history(stroke):
    """Blender's undo stack is where the stroke left it.

    Each chunk rewinds the step on top, taking it for the stroke's own. When
    anything else moved the stack between chunks, that step is not: measured
    in desktop 5.2.1 with this module, an Undo between two chunks put the
    history at the step before, and the next chunk's rewind then undid one
    more (a Mask Clear made before the stroke came undone, and the stroke
    moved nothing). The interface does not let anything run during a stroke
    (BpySession.sculptStrokeOpen); this holds the stroke to it even so."""
    top = stroke.get('top')
    if top is None:
        return
    now = _undo.mark()
    if now is not None and now != top:
        stroke['moved'] = True
        stroke['rewindable'] = False
        raise Refusal("Blender's undo history moved part way through the stroke, so the stroke "
                      "ends here rather than take back a step that is not its own.")


def _start_location(stroke, obj, region, rv3d, dabs):
    """The location a stroke of a brush that needs no surface under its dabs
    starts from: where the view's ray under its first dab over the surface
    meets it. Dabs before that one are dropped, as Blender drops the events
    before its stroke can start (PaintStroke::test_start)."""
    if active_multires(obj) is None:
        # The evaluated mesh (or the deformed one) is raycast: made current.
        # Not on a Multires level, which is raycast in the level read back
        # (`_sculpted_tree`); tagged, the stroke re-evaluated the level first,
        # 2.7 of a Grab's 8.2 s on a 4,514-vertex base in the app.
        obj.data.update_tag()
    while dabs:
        hit = _surface_location(obj, region, rv3d, dabs[0])
        if hit is not None:
            return hit
        dabs.pop(0)
    return None


REACH_MESH_LIMIT = 15000


def _under_brush(obj, region, rv3d, dab):
    """How many of the mesh's vertices lie inside the brush where the stroke
    starts, or None where that is not worth asking (a mesh already dense, a
    Multires level, Dynamic Topology, a dab off the surface). A 110 px Grab on
    a cube remeshed at Blender's default 0.1 voxel, seen close, reaches six:
    pulled far they come out as spikes, in desktop Blender too (measured,
    2026-12-03), and the app says so once the stroke is in."""
    try:
        import numpy as np
        from bpy_extras import view3d_utils
        mesh = obj.data
        count = len(mesh.vertices)
        if (count >= REACH_MESH_LIMIT or obj.use_dynamic_topology_sculpting
                or active_multires(obj) is not None):
            return None
        hit = _surface_location(obj, region, rv3d, dab)
        if hit is None:
            return None
        world = obj.matrix_world @ hit
        centre = view3d_utils.location_3d_to_region_2d(region, rv3d, world)
        if centre is None:
            return None
        rim = view3d_utils.region_2d_to_location_3d(
            region, rv3d, (centre.x + _size_owner().size / 2.0, centre.y), world)
        radius = (obj.matrix_world.inverted() @ rim - hit).length
        co = np.empty(count * 3, dtype=np.float32)
        mesh.vertices.foreach_get('co', co)
        offset = co.reshape(-1, 3) - np.array(hit, dtype=np.float32)
        return int(((offset * offset).sum(axis=1) < radius * radius).sum())
    except Exception:
        return None


def _carried_location(stroke, obj, region, rv3d):
    """Where a Snake Hook's location has got to when its stroke is cut: moved
    with the mouse at its own depth, as brush_delta_update moves it
    (`cache->location += grab_delta`, the delta taken at the grab's depth)."""
    from bpy_extras import view3d_utils
    last = stroke['open'][-1]
    world = obj.matrix_world @ stroke['location']
    moved = view3d_utils.region_2d_to_location_3d(region, rv3d, last[:2], world)
    return obj.matrix_world.inverted() @ moved


def _below_is_sculpt_step():
    rows = _undo.blender_steps()
    if not rows:
        return None
    active = next((row for row in rows if row[3]), None)
    # Without case: desktop 5.2.1 prints a sculpt step's type "Sculpt" and the
    # app's bundled build "SCULPT" (measured in the real app, 2026-10-02), so
    # compared exactly the device never saw a Sculpt step under a stroke and
    # anchored every stroke (`stroke_step` reads it the same way).
    return active is not None and active[1].lower() == 'sculpt'


def _anchor(stroke, dab):
    """A step for the stroke to rewind onto that is cheap to rewind onto.

    Each chunk takes the stroke's last step back before replaying it. When the
    step under the stroke is a memfile step — the stroke is the first after
    entering Sculpt Mode, or after any other change — that Undo reads the
    scene back from memory: 5 to 6 ms a chunk on the dinosaur file where a
    Sculpt step took 0.3 to 3 (measured in desktop 5.2.1), and the Python
    objects from before it are gone. So the stroke's first dab is first made
    at zero strength, which pushes a Sculpt step, and the stroke rewinds onto
    that.

    Zero strength is not enough by itself: Blender's auto-smooth runs at the
    brush's own Auto-Smooth factor whatever the strength. Measured in desktop
    5.2.1 over every Essentials brush on a sphere: with only the strength at
    zero, the Density brush (Auto-Smooth 0.1) moved 10 vertices by up to 0.003;
    with Auto-Smooth at zero too, no brush moved a vertex or changed a mask,
    face set or colour value. (The Mask, Face Set and paint brushes make their
    layer on the first dab, at its default, as their first real dab would.)

    Under dynamic topology the anchor is not a dab but Blender's Dynamic
    Topology Toggle, off and on (`_anchor_dyntopo`). Not for the cloth
    brushes otherwise, whose simulation moves at any strength.

    Where the anchor's steps go (`_place_anchor`): into the history step under
    the stroke, so the stroke's own Undo stops on them. Returns whether the
    stroke has its anchor (False: it goes on without; None: the dab missed the
    surface, and the next chunk's dab tries again).
    """
    brush = _brush()
    obj = bpy.data.objects[stroke['object']]
    if _below_is_sculpt_step() is not False:
        return False
    if obj.use_dynamic_topology_sculpting:
        return _anchor_dyntopo(stroke)
    if (brush.sculpt_brush_type == 'CLOTH'
            or getattr(brush, 'deform_target', 'GEOMETRY') == 'CLOTH_SIM'):
        return False
    owner = _strength_owner()
    saved, smooth = owner.strength, brush.auto_smooth_factor
    owner.strength = 0.0
    brush.auto_smooth_factor = 0.0
    try:
        pushed = _run(stroke, _stroke_elements([dab], stroke['location']), stroke['location'] is None,
                      anchor=True)
    finally:
        owner.strength = saved
        brush.auto_smooth_factor = smooth
    if not pushed:
        # The dab missed the surface: tried again with the next chunk's.
        return None
    _place_anchor(stroke, 1)
    return True


def _anchor_dyntopo(stroke):
    """The anchor under dynamic topology: Blender's Dynamic Topology Toggle
    run off and on again, two Sculpt steps, the second of which (a
    "DyntopoBegin" step) holds the whole mesh as it is.

    A memfile step comes back without the dynamic topology mesh. Over a
    labelled change made in Sculpt Mode — or any other memfile step — a
    rewind onto it turned Dynamic Topology off in the middle of the stroke,
    the stroke's Undo did, and a Redo then had no mesh to replay the stroke
    onto (round 3's review; desktop 5.2.1: 5,325 vertices and Dynamic Topology
    off after the Undo and again after the Redo, where the stroke made 5,352).
    A zero-strength dab under Manual detail kept the stroke's own Undo and
    Redo (counted into the step below), but an Undo past the labelled change
    and a Redo back crossed its memfile step and lost the stroke again: the
    stroke's steps are Blender's BMesh log, and nothing rebuilt the BMesh
    they replay onto. A Redo of a DyntopoBegin step does
    (`bmesh_handle_dyntopo_begin` in sculpt_undo.cc rebuilds it from the
    mesh the step logged), so with the toggle pair under it the stroke is
    redone onto the mesh it was made on. The toggle changes nothing it does
    not put back: off copies the BMesh to the mesh, on builds it again."""
    obj = bpy.data.objects[stroke['object']]
    before = _undo.pushed_since(stroke['mark']) if stroke['mark'] is not None else None
    for _ in range(2):
        _undo.reserve(stroke['pushed'] + 3)
        result = bpy.ops.sculpt.dynamic_topology_toggle()
        if 'FINISHED' not in result:
            raise Refusal("Blender could not set up Dynamic Topology's undo for the stroke.")
        obj = bpy.data.objects[stroke['object']]
    if not obj.use_dynamic_topology_sculpting:
        raise Refusal("Dynamic Topology did not come back on under the stroke, so the stroke "
                      "stops here rather than sculpt without it.")
    pushed = (_undo.pushed_since(stroke['mark']) - (before or 0)) \
        if stroke['mark'] is not None and before is not None else 2
    _place_anchor(stroke, pushed or 0)
    return True


def _place_anchor(stroke, count):
    """The anchor's `count` steps join the history step the stroke began on,
    when they are the first steps after it (`_blenderkit_undo.join_current`):
    the stroke's Undo then stops on them rather than going down onto the
    memfile step under them, which comes back without the dynamic topology
    mesh, and the step below's own Undo takes them back with it, so no Undo
    stops short. After a relaunch the stroke started Blender's stack and no
    history step is live: they join its base instead (the mark moves past
    them). Otherwise they are the stroke's own."""
    if count <= 0:
        return
    if stroke['mark'] is not None and _undo.pushed_since(stroke['mark']) == count \
            and _undo.join_current(count):
        stroke['mark'] = _undo.mark()
    elif stroke['fresh'] and stroke['mark'] is not None:
        # Counted into the stroke, the stroke's Undo went down to the memfile
        # step and Dynamic Topology was lost (5,352 vertices and dynamic
        # topology off after the Undo, and again after the Redo, measured in
        # 5.2.1). No history step lies under the base for the steps to throw
        # off.
        stroke['mark'] = _undo.mark()
    else:
        stroke['pushed'] += count


def _airbrush(stroke, converted):
    """An Airbrush stroke's dabs. Blender's modal stroke makes one at the
    press and then one on each tick of a timer that fires every `rate`
    seconds, where the pointer is by then; moving the pointer makes none
    (PaintStroke::modal). The ticks are counted from the points' own times,
    so the same points make the same stroke; a point where the pointer
    already is only says how long it has been held there. Each tick is an
    Input Samples sample, as each move is."""
    rate = max(float(_brush().rate), 0.0001)
    dabs = []
    for point in converted:
        at = stroke.get('air_at')
        if at is None:
            stroke['air_at'] = point
            stroke['air_next'] = point[3] + rate
            dabs.extend(_average_samples(stroke, [point]))
            continue
        while stroke['air_next'] <= point[3]:
            tick = (at[0], at[1], at[2], stroke['air_next'])
            dabs.extend(_average_samples(stroke, [tick]))
            stroke['air_next'] += rate
        if (point[0], point[1]) != (at[0], at[1]):
            _average_samples(stroke, [point])
        stroke['air_at'] = point
    return dabs


def _gather(stroke, converted):
    """A deferred stroke's points, spaced as they come (see `begin`)."""
    if stroke['strategy'] == 'line':
        if converted:
            if stroke['first'] is None:
                stroke['first'] = converted[0]
            stroke['current'] = converted[-1]
        return
    new = _space(stroke, converted)
    stroke['dabs'].extend(new)
    stroke['total'] += len(new)


def _make_deferred(stroke):
    """A deferred stroke, made as one of Blender's strokes, as its streamed
    form would have ended up: the whole stroke, [first, last] for the anchored
    brushes, first to last for a Line."""
    obj = _check_between_chunks(stroke)
    _check_history(stroke)
    brush = _stroking(stroke)
    kind = stroke['strategy']
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    rv3d = space.region_3d
    with bpy.context.temp_override(window=window, area=area, region=region):
        aim(space, rv3d, region, stroke['camera'], stroke['view'])
        if kind == 'line':
            if stroke['first'] is None:
                return
            stroke['last'] = None
            dabs = _space(stroke, [stroke['first'], stroke['current']])
            stroke['total'] = len(dabs)
        else:
            dabs = list(stroke['dabs'])
        location = None
        if dabs and not _needs_location(brush):
            location = _start_location(stroke, obj, region, rv3d, dabs)
            if location is None:
                return
        if kind == 'anchored' and dabs:
            dabs = [dabs[0], dabs[-1]] if dabs[0] != dabs[-1] else dabs[:1]
        if not dabs:
            return
        ran = time.perf_counter()
        pushed = _run(stroke, _stroke_elements(dabs, location), location is None)
        stroke['timings'].append((len(dabs), round((time.perf_counter() - ran) * 1000, 2), 0.0))
    if pushed:
        stroke['pushed'] += 1
        stroke['chunks'] += 1
        _changes[0] += 1


def _make_whole(stroke):
    """A stroke that was cut, made again as Blender's one stroke.

    While the finger moves, a long stroke is kept in pieces so that each
    chunk stays quick (`chunk`), and the pieces are not what Blender's one
    stroke makes: a Layer stroke starts its height again at a cut, Clay Thumb
    its pressure, a cloth brush its simulation. So when the stroke ends its
    pieces are taken back and all its dabs are stroked once. Not under
    Dynamic Topology, where a rewind rebuilds the mesh, and not where it would
    take longer than WHOLE_BUDGET_MS, reckoned from what the pieces took.
    Returns whether it was made."""
    if stroke['strategy'] != 'replay' or stroke['deferred'] or not stroke['segments']:
        return False
    dabs = stroke['all']
    if stroke['steps'] < 1 or not dabs:
        return False
    if stroke['cut_ms'] + stroke['last_ms'] > WHOLE_BUDGET_MS:
        return False
    obj = _check_between_chunks(stroke)
    _check_history(stroke)
    if obj.use_dynamic_topology_sculpting or active_multires(obj) is not None:
        return False
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    steps = stroke['steps']
    with bpy.context.temp_override(window=window, area=area, region=region):
        aim(space, space.region_3d, region, stroke['camera'], stroke['view'])
        for _ in range(steps):
            _undo_last()
        location = stroke['location0'] if stroke['has_location0'] else None
        ran = time.perf_counter()
        pushed = _run(stroke, _stroke_elements(dabs, location), location is None)
        ran = round((time.perf_counter() - ran) * 1000, 2)
        if not pushed:
            # Nothing was made of the whole: the pieces are put back.
            for _ in range(steps):
                _redo_last()
            return False
    stroke['pushed'] -= steps - 1
    stroke['steps'] = 1
    stroke['timings'].append((len(dabs), ran, 0.0))
    stroke['whole_ms'] = ran
    obj = bpy.data.objects[stroke['object']]
    _changes[0] += 1
    # As a chunk is mirrored: only what moved, where that is all the stroke
    # can have changed. Mirrored whole, this was most of the 136 to 162 ms a
    # cut stroke's lift took on a 655,362-vertex mesh (2026-12-09).
    _mirror(obj, final=False, stroke=stroke)
    _tag_moved()
    return True


def chunk(points):
    """Streams the stroke's next points to Blender and mirrors what it made.

    `points`: (x, y) or (x, y, pressure, seconds) in the app's 3D View
    points. Returns what happened, with the milliseconds it took."""
    stroke = _stroke
    if stroke is None:
        raise Refusal("There is no stroke to continue.")
    started = time.perf_counter()
    obj = _check_between_chunks(stroke)
    _check_history(stroke)
    brush = _stroking(stroke)
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    rv3d = space.region_3d
    mapped = stroke['mapped']
    converted = []
    for point in points:
        x, y = to_region(point, mapped)
        pressure = float(point[2]) if len(point) > 2 else 1.0
        when = float(point[3]) if len(point) > 3 else time.perf_counter()
        converted.append((x, y, pressure, when))
    kind = stroke['strategy']
    stroke['air'] = kind != 'line' and brush.stroke_method == 'AIRBRUSH'
    if stroke['air']:
        converted = _airbrush(stroke, converted)
    elif kind != 'line':
        # A Line stroke runs from the press to the pointer itself.
        converted = _average_samples(stroke, converted)
    if (len(converted) > 1 and stroke['continuing'] and stroke['is_open'] and not stroke['air']
            and stroke['last_ms'] > COALESCE_OVER_MS and not _is_spaced(brush)):
        stroke['folded'] = stroke.get('folded', 0) + len(converted) - 1
        converted = converted[-1:]
    if stroke['deferred']:
        _gather(stroke, converted)
        result = dict(dabs=0, applied=False, strategy='deferred', replayed=0,
                      stroke_ms=round((time.perf_counter() - started) * 1000, 2), mirror_ms=0.0)
        stroke['timings'].append((0, result['stroke_ms'], 0.0))
        return result
    result = dict(dabs=0, applied=False, strategy=kind, replayed=0)
    with bpy.context.temp_override(window=window, area=area, region=region):
        aim(space, rv3d, region, stroke['camera'], stroke['view'])
        dabs = []
        if kind == 'line':
            if converted:
                if stroke['first'] is None:
                    stroke['first'] = converted[0]
                stroke['current'] = converted[-1]
                stroke['last'] = None
                dabs = _space(stroke, [stroke['first'], stroke['current']])
                stroke['total'] = len(dabs)
        else:
            new = _space(stroke, converted)
            if new and 'under' not in stroke:
                stroke['under'] = _under_brush(obj, region, rv3d, new[0])
            stroke['total'] += len(new)
            growing = stroke['dabs'] if kind == 'anchored' else stroke['open']
            growing.extend(new)
            if kind == 'replay':
                stroke['all'].extend(new)
            if new and stroke['location'] is None and not _needs_location(brush):
                stroke['location'] = _start_location(stroke, obj, region, rv3d, growing)
                if not stroke['has_location0'] and stroke['location'] is not None:
                    stroke['location0'] = stroke['location'].copy()
                    stroke['has_location0'] = True
                    # The dabs dropped before the stroke could start are not
                    # the whole stroke's either.
                    stroke['all'] = list(growing)
            if new and growing:
                dabs = growing if kind == 'replay' else [growing[0], growing[-1]]
                if len(dabs) == 2 and dabs[0] == dabs[1]:
                    dabs = dabs[:1]
        if dabs and obj.use_dynamic_topology_sculpting:
            _refuse_dyntopo_growth(stroke, obj, brush, len(dabs))
        if dabs and stroke['anchor'] is None:
            # The chunk's last dab: the likeliest to be over the surface (a
            # stroke begun off the mesh has come onto it by now), and where a
            # zero-strength dab lands changes nothing.
            stroke['anchor'] = _anchor(stroke, dabs[-1])
        if dabs and stroke['continuing']:
            # Blender keeps the stroke: it is given only what came since.
            if stroke['is_open']:
                send = new if kind == 'replay' else growing[-1:]
            else:
                send = dabs
            location = stroke['location']
            ran = time.perf_counter()
            started_now = _run(stroke, _stroke_elements(send, location, start=not stroke['is_open']),
                               location is None, opening=1)
            ran = (time.perf_counter() - ran) * 1000
            result['run_ms'] = round(ran, 2)
            result['dabs'] = len(send)
            stroke['last_ms'] = ran
            # A stroke that has not come onto the mesh is not kept open, and
            # one that was open stays so whatever its last dabs met.
            if started_now or stroke['is_open']:
                stroke['is_open'] = True
                result['applied'] = True
        elif dabs:
            rewound = False
            if stroke['rewindable']:
                undone = time.perf_counter()
                _undo_last()
                rewound = True
                stroke['rewind_ms'] = (time.perf_counter() - undone) * 1000
                result['undo_ms'] = round(stroke['rewind_ms'], 2)
                stroke['pushed'] -= 1
                stroke['steps'] -= 1
                stroke['rewindable'] = False
                # An Undo onto a memfile step reads the scene back, and the
                # Python objects from before it are gone.
                obj = bpy.data.objects[stroke['object']]
            location = stroke['location']
            ran = time.perf_counter()
            pushed = _run(stroke, _stroke_elements(dabs, location), location is None)
            ran = (time.perf_counter() - ran) * 1000
            result['run_ms'] = round(ran, 2)
            result['dabs'] = len(dabs)
            stroke['last_ms'] = ran
            if pushed:
                stroke['pushed'] += 1
                stroke['steps'] += 1
                stroke['rewindable'] = True
                result['applied'] = True
            elif rewound:
                # The replay made nothing, and the rewind had taken back what
                # the 3D View shows. Measured in desktop 5.2.1: a Grab begun
                # at the silhouette of a sphere under Subdivision pushed
                # nothing once dragged past about 270 px, so the next chunk's
                # rewind left the mesh as it was before the stroke while the
                # viewport still showed the last chunk — and the stroke, when
                # it ended, had moved nothing. The step taken back is put
                # back, and the stroke stays what was last shown.
                _redo_last()
                obj = bpy.data.objects[stroke['object']]
                stroke['pushed'] += 1
                stroke['steps'] += 1
                stroke['rewindable'] = True
                result['kept'] = True
            # The next chunk would pay a rewind as dear as the last one and a
            # replay at least this long: over the budget, the stroke is kept as
            # it is and goes on as a new one from here.
            if kind == 'replay' and (len(dabs) >= MAX_OPEN_DABS
                                     or ran + stroke['rewind_ms'] > REPLAY_BUDGET_MS):
                if stroke['location'] is not None and brush.sculpt_brush_type == 'SNAKE_HOOK':
                    stroke['location'] = _carried_location(stroke, obj, region, rv3d)
                elif brush.sculpt_brush_type != 'ROTATE':
                    stroke['location'] = None if _needs_location(brush) else stroke['location']
                stroke['open'] = []
                stroke['rewindable'] = False
                stroke['segments'] += 1
                stroke['cut_ms'] += ran
                stroke['last_ms'] = 0.0
                result['cut'] = True
    stroked = time.perf_counter()
    if result['applied']:
        stroke['chunks'] += 1
        _changes[0] += 1
        _mirror(obj, final=False, stroke=stroke)
    stroke['top'] = _undo.mark()
    finished = time.perf_counter()
    result['stroke_ms'] = round((stroked - started) * 1000, 2)
    result['mirror_ms'] = round((finished - stroked) * 1000, 2)
    stroke['timings'].append((result['dabs'], result['stroke_ms'], result['mirror_ms']))
    return result


def _dyntopo_dab_vertices(stroke, obj, brush):
    """At most how many vertices one Dynamic Topology dab can add: its
    circle cut into triangles whose edges are the detail size, four times
    what that area holds (a generous upper bound), for each mirror image the
    symmetry axes make. The detail is the header's: Relative in pixels, as the
    brush's Size is; Brush a percentage of the brush; Constant and Manual a
    resolution in the object's units."""
    settings = _sculpt_settings()
    owner = _size_owner()
    radius_px = max(1.0, float(getattr(owner, 'size', 50)))
    method = settings.detail_type_method
    if method == 'RELATIVE':
        ratio = radius_px / max(1e-6, float(settings.detail_size))
    elif method == 'BRUSH':
        ratio = 100.0 / max(1e-6, float(settings.detail_percent))
    else:
        camera, view, mapped = stroke['camera'], stroke['view'], stroke['mapped']
        world_per_point = 2.0 * float(camera['distance']) * math.tan(float(camera['fov_y']) / 2.0) / max(1.0, view[1])
        radius_world = radius_px / max(1e-6, mapped[0]) * world_per_point
        if getattr(owner, 'use_locked_size', 'VIEW') == 'SCENE':
            radius_world = float(getattr(owner, 'unprojected_size', None)
                                 or getattr(owner, 'unprojected_radius', None) or radius_world)
        scale = max(abs(c) for c in obj.matrix_world.to_scale()) or 1.0
        edge = scale / max(1e-6, float(settings.constant_detail_resolution))
        ratio = radius_world / edge
    copies = 2 ** sum(1 for axis in ('use_symmetry_x', 'use_symmetry_y', 'use_symmetry_z')
                      if getattr(obj, axis, False))
    return 4.0 * math.pi * ratio * ratio * copies


def _refuse_dyntopo_growth(stroke, obj, brush, dabs):
    """Refuses, in words, a chunk of a Dynamic Topology stroke that could
    take the mesh past the vertex budget: what the mesh has (flushed by the
    chunk before, `_mirror`) and what its dabs can add at the detail size
    (`_dyntopo_dab_vertices`). Round 4's fix-round review read it, not run: a
    stroke never looked at the count, and the Detail Size and Resolution take
    any value (Constant up to 10,000 per unit: a dab of half a metre at it is
    millions of triangles), so repeated strokes at a fine detail could grow
    the mesh without end."""
    budget = _budget_module()
    now = len(obj.data.vertices)
    add = int(_dyntopo_dab_vertices(stroke, obj, brush) * dabs)
    # Through the stack as Object Mode evaluates it: Blender skips a
    # Subdivision Surface while Dynamic Topology is on ("Not supported in
    # dyntopo"; an icosphere at level 5 under Subdivision 2 evaluated at 2,562
    # in Sculpt Mode and 61,442 in Object Mode) and builds it again on leaving
    # Sculpt Mode or turning Dynamic Topology off (round 4's second fix-round
    # review, read: strokes could grow the base to the budget and the stack
    # then multiply it). A dab's new vertices bring at most three edges, two
    # triangles and six corners each.
    mesh = obj.data
    base = (now + add, len(mesh.edges) + 3 * add, len(mesh.polygons) + 2 * add, len(mesh.loops) + 6 * add)
    count = budget.stack_vertices(obj, base=base, sculpt=False) if obj.modifiers else now + add
    if count <= budget.BUDGET:
        return
    raise Refusal("Dynamic Topology at this detail could give %s %s vertices%s (it has %s, and %d dabs can "
                  "add up to %s), and this app stops at %s so it does not run out of memory. Use a larger "
                  "Detail Size or a lower Resolution, or a smaller brush%s."
                  % (obj.name, format(int(count), ','), " once its modifiers are counted" if obj.modifiers else "",
                     format(now, ','), dabs, format(int(add), ','), format(budget.BUDGET, ','),
                     ", or lower what the modifiers make" if obj.modifiers else ""))


def refresh_evaluated(obj):
    """Makes the evaluated mesh of an object in Sculpt Mode Blender's mesh
    again. Blender draws Sculpt Mode from its own structure and leaves the
    depsgraph's mesh stale: in the app a Redo of a stroke left the mirror
    showing the mesh from before it (0 of 1,986 vertices moved, where the
    stroke had moved 388). Flushed and tagged, the next evaluation is the
    mesh as it is. The mirroring pass calls this before it reads the scene."""
    if obj is None or getattr(obj, 'mode', '') != 'SCULPT' or obj.type != 'MESH':
        return
    if active_multires(obj) is not None:
        # Not a Multires level: re-evaluating it rebuilds the grids from the
        # displacement the mesh holds, which a stroke or a Redo has not been
        # flushed into yet. `multires_display` flushes first, and is what the
        # mirror reads for it.
        return
    if obj.use_dynamic_topology_sculpting:
        bpy.ops.ed.flush_edits()
    obj.data.update_tag()


def _flush(obj):
    """What the 3D View draws is the evaluated mesh, and a stroke leaves it
    stale: dynamic topology keeps its geometry in a BMesh until it is flushed
    to the mesh (`ed.flush_edits`, ED_editors_flush_edits_for_object). Then
    the mesh is tagged for the depsgraph to evaluate it again."""
    if obj.use_dynamic_topology_sculpting:
        bpy.ops.ed.flush_edits()
    obj.data.update_tag()


def multires_display(obj):
    """The mesh Blender's Sculpt Mode draws for an object sculpted on a
    Multires level, as (vertex positions, normals, triangles, edges) arrays,
    or None for an object that is not.

    In Sculpt Mode Blender evaluates Multires into grids it draws itself, and
    the evaluated mesh a script can read is the base mesh: 1,106 vertices for
    a sphere whose level 1 has 4,514, and a stroke moved none of them
    (measured in desktop 5.2.1). So the level is flushed to the mesh
    (`ed.flush_edits`), and a Multires modifier at the sculpt level is
    evaluated on a copy of the mesh in a temporary object, in Object Mode,
    which gives the level as Blender draws it: the stroke's 157 vertices moved
    by up to 0.159, Undo back to within 1.3e-6, Redo exact. Copying the object
    instead crashed Blender: a copy keeps the Sculpt Mode flag and has no
    sculpt session. It costs about 150 ms on that level (75 to flush, 75 to
    evaluate), so a stroke on Multires is mirrored when it ends, not per chunk.
    """
    modifier = active_multires(obj)
    if modifier is None:
        return None
    if multires_base_refusal(obj) is not None:
        # Over MULTIRES_BASE_BUDGET the read costs seconds to tens of seconds
        # (26.8 s on a 49,922-vertex base), and the mirror asks for it after
        # every command. The app does not take such an object into Sculpt
        # Mode (`refuse_heavy_multires`) or sculpt it; one opened in Sculpt
        # Mode from a file shows its base mesh, and every sculpt action on it
        # says why in words.
        return None
    # Read again only when something could have changed it: nothing that
    # changes a sculpt goes without an undo step, so the step Blender's stack
    # is at, with the level and the mesh's size, says whether the arrays from
    # last time are still the level. A brush setting written in the header
    # runs a mirroring pass and pushes nothing: it reads the cache, where the
    # level cost 1.5 s to read (7,832 base vertices at level 1, desktop 5.2.1).
    # With the history's position and a count of this module's own changes:
    # a freed step's address can be handed to the next step pushed.
    key = _display_key(obj, modifier)
    active = key[1]
    cached = _display_cache.get(obj.name)
    if active is not None and cached is not None and cached[0] == key:
        return cached[1]
    bpy.ops.ed.flush_edits()
    mesh = obj.data.copy()
    temp = bpy.data.objects.new("_bk_multires_display", mesh)
    try:
        level = temp.modifiers.new("Multires", 'MULTIRES')
        level.levels = modifier.sculpt_levels
        bpy.context.scene.collection.objects.link(temp)
        depsgraph = bpy.context.evaluated_depsgraph_get()
        evaluated = temp.evaluated_get(depsgraph)
        drawn = evaluated.to_mesh()
        try:
            drawn.calc_loop_triangles()
            count = len(drawn.vertices)
            co = array('f', [0.0]) * (3 * count)
            drawn.vertices.foreach_get('co', co)
            normals = array('f', [0.0]) * (3 * count)
            drawn.vertices.foreach_get('normal', normals)
            tris = array('I', [0]) * (3 * len(drawn.loop_triangles))
            drawn.loop_triangles.foreach_get('vertices', tris)
            edges = array('I', [0]) * (2 * len(drawn.edges))
            drawn.edges.foreach_get('vertices', edges)
        finally:
            evaluated.to_mesh_clear()
    finally:
        bpy.data.objects.remove(temp)
        bpy.data.meshes.remove(mesh)
    _display_cache.clear()
    _display_cache[obj.name] = (key, (co, normals, tris, edges))
    return co, normals, tris, edges


def _display_key(obj, modifier):
    """What the cached level is keyed on (see multires_display)."""
    rows = _undo.blender_steps()
    active = next((row[0] for row in rows if row[3]), None) if rows else None
    return (obj.name, active, len(rows or ()), _undo._index, len(_undo._steps), _changes[0],
            modifier.sculpt_levels, len(obj.data.vertices), len(obj.data.polygons))


def history_recorded_only():
    """The history recorded the steps an action had already pushed, and
    pushed none on Blender's stack (`_blenderkit_undo.push` with
    `note_pushed`): nothing Blender holds changed, and the level read before
    is still the level. Its key moves with the history's position all the
    same, and the next read — a Grab's start on the level, the next mirroring
    pass — would read it again for nothing: measured in the app on a
    4,514-vertex base, the Grab after a stroke spent 2.7 s re-reading it."""
    for name, (key, arrays) in list(_display_cache.items()):
        obj = bpy.data.objects.get(name)
        modifier = active_multires(obj) if obj is not None else None
        if modifier is None:
            continue
        now = _display_key(obj, modifier)
        # Everything Blender holds the same; only the history's position moved.
        if now[:3] == key[:3] and now[5:] == key[5:]:
            _display_cache[name] = (now, arrays)
            tree = _tree_cache.get(name)
            if tree is not None and tree[0] == ('level', key):
                _tree_cache[name] = (('level', now), tree[1])


# The last Multires level read, by object: (key, arrays). See multires_display.
_display_cache = {}
# Strokes and operations made here, counted: part of the cache's key.
_changes = [0]


# Brushes that change what `push_mask` sends — the mask, the face sets, the
# colour attribute — and so are mirrored whole after every chunk.
_PAINTING_BRUSHES = ATTRIBUTE_TYPES

# Set False to mirror every chunk whole, as before `_mirror_moved`.
MOVED_ONLY = True


def _mirror_moved(obj, stroke):
    """A chunk's mirror when the stroke can only have moved vertices: their
    positions and normals, read from the mesh being sculpted itself, and
    nothing else. True when the viewport took them.

    A chunk mirrored whole cost 44 to 57 ms on a 378,008-vertex mesh, measured
    in the app (2026-12-04): 11 re-evaluating the mesh, 15 reading every
    face's `hide` to find none hidden, 8 for the viewport to check and copy
    756,012 triangles that had not changed, and the brush itself 7 to 14.

    Blender sculpts a mesh without modifiers or shape keys in place: its own
    `position` attribute and `vertex_normals` are the sculpted ones after
    every stroke the operator makes (the same values as the evaluated mesh's;
    `tests/sculpt` holds them against each other). Dynamic Topology and a
    Multires level change other things than positions, the brushes of
    `_PAINTING_BRUSHES` change what `push_mask` sends, and a mesh under
    modifiers is drawn from the evaluated one: all those go whole."""
    if not MOVED_ONLY or stroke is None:
        return False
    try:
        import numpy
        import _blenderkit
        import _blenderkit_sync
    except ImportError:
        return False
    move = getattr(_blenderkit, 'anim_move_mesh', None)
    mesh = obj.data
    if (move is None or obj.use_dynamic_topology_sculpting or len(obj.modifiers)
            or mesh.shape_keys is not None or active_multires(obj) is not None):
        return False
    brush = _stroking(stroke)
    if brush is None or (brush.sculpt_brush_type in _PAINTING_BRUSHES
                         and not _relaxes_face_sets(stroke, brush)):
        return False
    try:
        count = len(mesh.vertices)
        layer = mesh.attributes.get('position')
        if layer is None or len(layer.data) != count or len(mesh.vertex_normals) != count:
            return False
        # The two arrays are the stroke's, read into again each chunk: made
        # new each time, every page of them was faulted in first.
        held = stroke.get('moved_arrays')
        if held is None or len(held[0]) != count * 3:
            held = (numpy.empty(count * 3, dtype=numpy.float32),
                    numpy.empty(count * 3, dtype=numpy.float32))
            stroke['moved_arrays'] = held
        co, normals = held
        layer.data.foreach_get('vector', co)
        mesh.vertex_normals.foreach_get('vector', normals)
        # A flat mesh of triangles and quads: the GPU works its face
        # normals out from the positions (`_flat_faces`), and a chunk sends
        # none. Read, repeated to every loop, gathered and uploaded each
        # chunk, they were 67 of a chunk's 86 ms on a flat 655,362-vertex
        # mesh (2026-12-09).
        faces = stroke.get('flat_faces')
        if faces is None:
            # The faces a stroke before this one gave the viewport are still
            # its mesh's unless a mirroring pass has replaced them since (a
            # remesh, Shade Smooth, a face hidden): asked for with no table,
            # which the viewport refuses when it holds none. Building the
            # table took 113 ms on that mesh, at every stroke's first chunk.
            faces = False
            keep = getattr(_blenderkit, 'sync_shading', None)
            if keep is not None:
                try:
                    keep(obj.name, 3, b'', b'')
                    faces = True
                    stroke['shading_domain'] = 3
                except ValueError:
                    faces = _flat_faces(mesh, numpy, _blenderkit_sync)
            stroke['flat_faces'] = faces
        if faces is not False:
            domain, sculpted = 3, None
        else:
            domain, sculpted = _blenderkit_sync._sculpt_shading(mesh)
        loops = None
        if domain and domain != 3:
            # Which loop is behind each triangle corner drawn: the stroke
            # cannot change it, so it is worked out once a stroke.
            loops = stroke.get('shading_loops')
            if loops is None:
                mesh.calc_loop_triangles()
                _blenderkit_sync._corners.clear()
                try:
                    loops = _blenderkit_sync._unhidden_triangles(
                        mesh, _blenderkit_sync._triangle_loops(mesh))
                finally:
                    _blenderkit_sync._corners.clear()
                stroke['shading_loops'] = loops
    except (AttributeError, RuntimeError, TypeError, ValueError, KeyError):
        return False
    if move(obj.name, co, normals) != 1:
        return False
    push = getattr(_blenderkit, 'sync_shading', None)
    if domain == 3:
        if push is None:
            return False
        if stroke.get('shading_domain') != 3:
            try:
                push(obj.name, 3, faces, b'')
            except ValueError as error:
                print(f"[Blender Local] {obj.name}: flat faces not mirrored: {error}")
                stroke['flat_faces'] = False
    elif push is not None and (domain or stroke.get('shading_domain', 1)):
        try:
            if domain:
                push(obj.name, domain, loops, sculpted)
            else:
                push(obj.name, 0, b'', b'')
        except ValueError as error:
            print(f"[Blender Local] {obj.name}: shading normals not mirrored: {error}")
    stroke['shading_domain'] = domain
    # The evaluated mesh is stale now. It is tagged when something is about
    # to read it (`_tag_moved`) and not here: tagged after every chunk, the
    # next chunk's operator evaluated it (11 ms of 378,008 vertices, measured
    # in the app), and a replayed stroke went over `REPLAY_BUDGET_MS` and was
    # cut at 11 of its 12 chunks where it had been cut at 2.
    _moved[0] = obj.name
    return True


def _flat_faces(mesh, np, sync):
    """Four vertices per drawn triangle, the corners of its face in the face's
    order with a triangle's third given twice, as bytes of uint32: what the
    viewport's shader makes each flat face's normal from, as Blender makes it
    (`normal_tri_v3`, `normal_quad_v3`). False unless every face is sharp
    (Shade Flat) and has three or four corners."""
    count = len(mesh.polygons)
    sharp = mesh.attributes.get('sharp_face')
    if not count or sharp is None or sharp.domain != 'FACE':
        return False
    flags = np.zeros(count, dtype=bool)
    sharp.data.foreach_get('value', flags)
    if not flags.all():
        return False
    totals = np.empty(count, dtype=np.int32)
    mesh.polygons.foreach_get('loop_total', totals)
    if totals.min() < 3 or totals.max() > 4:
        return False
    starts = np.empty(count, dtype=np.int32)
    mesh.polygons.foreach_get('loop_start', starts)
    corners = np.empty(len(mesh.loops), dtype=np.int32)
    mesh.attributes['.corner_vert'].data.foreach_get('value', corners)
    mesh.calc_loop_triangles()
    sync._corners.clear()
    try:
        loops = sync._unhidden_triangles(mesh, sync._triangle_loops(mesh))
    finally:
        sync._corners.clear()
    first = np.frombuffer(loops, dtype=np.uint32)[0::3]
    of_loop = np.repeat(np.arange(count, dtype=np.int32), totals)
    face = of_loop[first]
    start = starts[face]
    last = start + totals[face] - 1
    table = np.empty((len(face), 4), dtype=np.uint32)
    table[:, 0] = corners[start]
    table[:, 1] = corners[start + 1]
    table[:, 2] = corners[start + 2]
    table[:, 3] = corners[last]
    return table.tobytes()


# The object whose evaluated mesh a chunk left stale (`_mirror_moved`).
_moved = [None]


def _tag_moved():
    """Tags the mesh `_mirror_moved` left untagged, before anything reads its
    evaluated copy: a ray cast for where a stroke goes on, and the stroke's
    end, after which the mirroring pass and everything else read it."""
    name, _moved[0] = _moved[0], None
    obj = bpy.data.objects.get(name) if name else None
    if obj is not None and obj.type == 'MESH':
        obj.data.update_tag()


def _mirror(obj, final=True, stroke=None):
    """The sculpted object, and only it, back to the viewport: the same
    extraction as the mirroring pass, through the one-mesh entry point a frame
    change uses. The mask travels with it (`push_mask`). A Multires object is
    mirrored only when `final` (see `multires_display`). With `stroke`, a
    chunk of it: only what it moved when that is all it can have changed
    (`_mirror_moved`)."""
    if not final and (_mirror_moved(obj, stroke) or _mirror_painted(obj, stroke)):
        return
    try:
        import _blenderkit
        import _blenderkit_anim
    except ImportError:
        # Outside the app (the Blender check) there is no viewport to push to.
        _flush(obj)
        return
    display = multires_display(obj) if final else None
    if display is not None:
        _blenderkit.anim_mesh(obj.name, *(values.tobytes() for values in display))
        push_mask(obj)
        return
    if active_multires(obj) is not None:
        return
    _flush(obj)
    depsgraph = bpy.context.evaluated_depsgraph_get()
    _blenderkit_anim.push_mesh(obj, depsgraph)
    push_mask(obj, depsgraph)


def push_mask(obj, depsgraph=None):
    """Blender's sculpt mask for the viewport to darken, per evaluated vertex,
    when the viewport can take one (`_blenderkit.sync_mask`)."""
    try:
        import _blenderkit
    except ImportError:
        return
    send = getattr(_blenderkit, 'sync_mask', None)
    if send is None:
        return
    if active_multires(obj) is not None:
        # On a Multires level the mask is in grid layers no script reads
        # (`state`), and the evaluated mesh here is the base: reading it only
        # re-evaluated the level, the dearest part of a stroke's mirror
        # (measured in the app on a 4,514-vertex base: 2.7 of its 5.4 s).
        send(obj.name, b'')
        return
    depsgraph = depsgraph or bpy.context.evaluated_depsgraph_get()
    _push_colour(obj, depsgraph, _blenderkit)
    evaluated = obj.evaluated_get(depsgraph)
    mesh = evaluated.to_mesh()
    try:
        _send_mask(send, obj.name, mesh)
    finally:
        evaluated.to_mesh_clear()


def _send_mask(send, name, mesh, tints=NotImplemented):
    """`mesh`'s mask and face set colours to the viewport: the mask per
    vertex, then, when the mesh has more than one face set, a colour per
    triangle drawn (`tints`, worked out here unless given)."""
    values = _attribute_values(mesh, '.sculpt_mask', 'POINT') if mesh is not None else None
    if tints is NotImplemented:
        tints = _triangle_tints(mesh) if mesh is not None else None
    if tints is not None:
        import numpy
        count = len(mesh.vertices)
        mask = numpy.zeros(count, dtype=numpy.float32)
        if values is not None and len(values) == count:
            mask = numpy.clip(numpy.frombuffer(values.tobytes(), dtype=numpy.float32), 0.0, 1.0)
        send(name, mask.tobytes() + tints.astype(numpy.float32).tobytes())
    elif values is None or not any(values):
        send(name, b'')
    else:
        send(name, values.tobytes())


def _to_srgb(np, linear):
    """Blender's `linearrgb_to_srgb` on an array of colour channels."""
    linear = linear.astype(np.float32, copy=False)
    with np.errstate(invalid='ignore'):
        curve = 1.055 * np.power(np.maximum(linear, 0.0), np.float32(1.0 / 2.4)) - 0.055
    return np.where(linear < 0.0031308, np.maximum(linear, 0.0) * 12.92, curve).astype(np.float32)


def _painted_colours(np, mesh, layer, stroke):
    """A float colour attribute per vertex in sRGB, as `_blenderkit_vwpaint.
    values` sends it, for a chunk: only the colours the chunk changed are
    converted. None for any other layer, which goes the usual way.

    Reading `color_srgb` has Blender convert every element one at a time:
    30.4 ms for 378,008 vertices, measured in the app (2026-12-05), which was
    most of a Paint chunk's mirror. `color` is the stored linear floats
    themselves, read whole, and a dab changes a small part of them."""
    count = len(mesh.vertices)
    if layer.domain != 'POINT' or layer.data_type != 'FLOAT_COLOR' or len(layer.data) != count:
        return None
    linear = np.empty(4 * count, dtype=np.float32)
    layer.data.foreach_get('color', linear)
    linear = linear.reshape(count, 4)
    kept = stroke.get('colours')
    if kept is not None and kept[0] == layer.name and kept[1].shape == linear.shape:
        _, before, shown = kept
        changed = np.flatnonzero((linear != before).any(axis=1))
        if len(changed):
            shown[changed, :3] = _to_srgb(np, linear[changed, :3])
            shown[changed, 3] = linear[changed, 3]
    else:
        shown = np.empty_like(linear)
        shown[:, :3] = _to_srgb(np, linear[:, :3])
        shown[:, 3] = linear[:, 3]
    stroke['colours'] = (layer.name, linear, shown)
    return shown.tobytes()


# Whether a chunk of a painting brush mirrors only what it painted
# (`_mirror_painted`); off, it mirrors the mesh whole, for comparing the two.
PAINTED_ONLY = True


def _mirror_painted(obj, stroke):
    """A chunk's mirror for a brush that paints and moves nothing: the mask
    for Mask, the face sets' colours for Face Set Paint, the colour attribute
    for the Paint brushes, read from the mesh being sculpted itself. True
    when the viewport took it.

    Mirrored whole, each chunk re-evaluated the mesh, sent every vertex and
    triangle again, and read the mask, the face sets and the colours from the
    evaluated copy: measured in the app on a 378,008-vertex mesh (2026-12-05),
    44 ms a chunk for Face Set Paint and 77 for Paint Hard, of which the brush
    itself took 14 and 9. The same meshes as `_mirror_moved`: one Blender
    sculpts in place, whose own attributes are what the stroke paints."""
    if not PAINTED_ONLY or stroke is None:
        return False
    try:
        import _blenderkit
    except ImportError:
        return False
    mesh = obj.data
    if (obj.use_dynamic_topology_sculpting or len(obj.modifiers)
            or mesh.shape_keys is not None or active_multires(obj) is not None):
        return False
    brush = _stroking(stroke)
    kind = brush.sculpt_brush_type if brush is not None else None
    if kind is not None and _relaxes_face_sets(stroke, brush):
        return False
    try:
        if kind in PAINT_TYPES:
            send = getattr(_blenderkit, 'sync_paint', None)
            layer = mesh.color_attributes.active_color
            if send is None or layer is None or layer.domain not in ('POINT', 'CORNER'):
                return False
            import _blenderkit_vwpaint
            np = _blenderkit_vwpaint._numpy()
            if np is None:
                return False
            data = _painted_colours(np, mesh, layer, stroke)
            if data is None:
                data = _blenderkit_vwpaint._colours_numpy(np, mesh, layer, len(mesh.vertices))
            send(obj.name, 'COLOR', data)
        elif kind in ('MASK', 'DRAW_FACE_SETS'):
            send = getattr(_blenderkit, 'sync_mask', None)
            if send is None:
                return False
            if kind == 'MASK':
                # The face sets' colours are not the Mask brush's to change.
                if 'tints' not in stroke:
                    stroke['tints'] = _triangle_tints(mesh)
                _send_mask(send, obj.name, mesh, stroke['tints'])
            else:
                _send_mask(send, obj.name, mesh)
        else:
            return False
    except (ImportError, AttributeError, RuntimeError, TypeError, ValueError, KeyError):
        return False
    _moved[0] = obj.name
    return True


def _push_colour(obj, depsgraph, bridge):
    """The active colour attribute, which the Paint brushes paint, for Sculpt
    Mode's viewport to draw on the surface (`_blenderkit.sync_paint`, the
    values Vertex Paint sends); nothing for a mesh with no colour attribute."""
    send = getattr(bridge, 'sync_paint', None)
    if send is None:
        return
    data = b''
    if len(obj.data.color_attributes):
        import _blenderkit_vwpaint
        data = _blenderkit_vwpaint.values(obj, 'VERTEX_PAINT', depsgraph) or b''
    send(obj.name, 'COLOR', data)


def _hash_01(value):
    """BLI_hash_int_01: Blender's integer hash, as a number from 0 to 1."""
    full = 0xFFFFFFFF

    def rot(x, k):
        return ((x << k) | (x >> (32 - k))) & full

    a = b = c = (0xdeadbeef + (2 << 2) + 13) & full
    a = (a + (value & full)) & full
    c ^= b; c = (c - rot(b, 14)) & full
    a ^= c; a = (a - rot(c, 11)) & full
    b ^= a; b = (b - rot(a, 25)) & full
    c ^= b; c = (c - rot(b, 16)) & full
    a ^= c; a = (a - rot(c, 4)) & full
    b ^= a; b = (b - rot(a, 14)) & full
    c ^= b; c = (c - rot(b, 24)) & full
    return c / float(full)


def face_set_colour(face_set, seed=0):
    """BKE_paint_face_set_overlay_color_get: the colour Blender's Face Sets
    overlay multiplies a face set's faces by. The seed is the mesh's
    `face_sets_color_seed`, which Python cannot read and Blender starts at
    random (two runs of desktop 5.2.1 coloured face set 2 two different
    greens), so the hue is not desktop's; the saturation and value are of the
    same family."""
    import colorsys
    hue = (0.618033988749895 * (face_set + (seed % 10))) % 1.0
    return colorsys.hsv_to_rgb(hue, 0.6 + _hash_01(face_set + seed + 1) * 0.25,
                               1.0 - _hash_01(face_set + seed + 2) * 0.35)


def _triangle_tints(mesh, hiding=True):
    """A colour for each triangle the viewport draws, three floats each, as
    Blender's Face Sets overlay tints the surface: every face of a face set
    its colour, the default set (1) none. None when the mesh has one face set
    or none. Blender colours whole faces; a colour per vertex, which this
    replaces, blurred every border across the faces along it."""
    attribute = mesh.attributes.get('.sculpt_face_set')
    if attribute is None or attribute.domain != 'FACE' or len(mesh.polygons) == 0:
        return None
    import numpy
    faces = numpy.empty(len(mesh.polygons), dtype=numpy.int32)
    attribute.data.foreach_get('value', faces)
    if faces.min() == faces.max():
        return None
    low = int(faces.min())
    if int(faces.max()) - low < (1 << 20):
        # The sets present and each face's place among them, by counting:
        # `numpy.unique` sorts every face (most of 10.9 ms on 378,006 faces,
        # measured in the app; a Face Set Paint chunk pays it every time).
        shifted = faces - low
        present = numpy.flatnonzero(numpy.bincount(shifted))
        place = numpy.zeros(int(present[-1]) + 1, dtype=numpy.intp)
        place[present] = numpy.arange(len(present))
        ids, inverse = present + low, place[shifted]
    else:
        ids, inverse = numpy.unique(faces, return_inverse=True)
    palette = numpy.array([(1.0, 1.0, 1.0) if int(i) == 1 else face_set_colour(abs(int(i))) for i in ids],
                          dtype=numpy.float32)
    mesh.calc_loop_triangles()
    of_triangle = numpy.empty(len(mesh.loop_triangles), dtype=numpy.int32)
    mesh.loop_triangle_polygons.foreach_get('value', of_triangle)
    if hiding:
        hide = mesh.attributes.get('.hide_poly')
        if hide is not None and hide.domain == 'FACE':
            hidden = numpy.zeros(len(mesh.polygons), dtype=bool)
            hide.data.foreach_get('value', hidden)
            of_triangle = of_triangle[~hidden[of_triangle]]
    return palette[inverse[of_triangle]]


def _vertex_face_sets(mesh):
    """Each vertex's face set, as a small number (1…), for the viewport to
    colour as Blender's Face Sets overlay does — or None when the mesh has
    one face set or none, which Blender draws uncoloured."""
    attribute = mesh.attributes.get('.sculpt_face_set')
    if attribute is None or attribute.domain != 'FACE' or len(mesh.polygons) == 0:
        return None
    import numpy
    faces = numpy.empty(len(mesh.polygons), dtype=numpy.int32)
    attribute.data.foreach_get('value', faces)
    if faces.min() == faces.max():
        return None
    corners = numpy.empty(len(mesh.loops), dtype=numpy.int32)
    mesh.loops.foreach_get('vertex_index', corners)
    totals = numpy.empty(len(mesh.polygons), dtype=numpy.int32)
    mesh.polygons.foreach_get('loop_total', totals)
    per_corner = numpy.repeat(faces, totals)
    sets = numpy.zeros(len(mesh.vertices), dtype=numpy.float32)
    # 1…1023, kept apart from 0 (no colour); the first face set stays white.
    sets[corners] = ((numpy.abs(per_corner) - 1) % 1023 + 1).astype(numpy.float32)
    return sets


def end():
    """Ends the stroke: the history records it as the steps it pushed.

    A deferred stroke (on a Multires level, see `begin`) is made here. When it
    cannot be — the object left Sculpt Mode, the history moved — nothing is
    made, and `refused` says why for the banner."""
    global _stroke
    stroke, _stroke = _stroke, None
    closing = None
    if stroke is not None:
        try:
            _close_open(stroke)
        except RuntimeError as error:
            closing = str(error)
    _tag_moved()
    if stroke is None:
        return dict(pushed=0, counted=False, chunks=0, cuts=0, strategy='', dabs=0,
                    stroke_ms=[], mirror_ms=[])
    refused = closing
    if stroke['deferred']:
        try:
            _make_deferred(stroke)
        except RuntimeError as error:
            refused = str(error)
    whole = False
    if not stroke['deferred']:
        try:
            whole = _make_whole(stroke)
        except RuntimeError as error:
            refused = str(error)
    obj = bpy.data.objects.get(stroke['object'])
    if obj is not None and stroke['chunks'] and obj.mode == 'SCULPT' \
            and active_multires(obj) is not None:
        mirrored = time.perf_counter()
        _mirror(obj)
        if stroke['deferred'] and stroke['timings']:
            dabs, ran, _ = stroke['timings'][-1]
            stroke['timings'][-1] = (dabs, ran, round((time.perf_counter() - mirrored) * 1000, 2))
    if stroke['mark'] is None:
        # Blender's stack cannot be read here: the steps as they were made.
        counted, pushed = False, stroke['pushed']
    else:
        counted = True
        pushed = _undo.pushed_since(stroke['mark'])
        if pushed is None:
            # The stack is no longer above the mark: something took the
            # history back under the stroke (`_check_history`), and there is
            # nothing of it left to record. Otherwise the mark was dropped off
            # the bottom of the stack, and the steps are counted as made.
            pushed = 0 if stroke['moved'] else stroke['pushed']
            counted = False
    _undo.note_pushed(pushed)
    timings = stroke['timings']
    report = dict(pushed=pushed, counted=counted, chunks=stroke['chunks'],
                  cuts=stroke['segments'],
                  strategy='deferred' if stroke['deferred'] else stroke['strategy'],
                  dabs=stroke['total'],
                  stroke_ms=[t[1] for t in timings], mirror_ms=[t[2] for t in timings])
    if stroke.get('under') is not None:
        report['under'] = stroke['under']
    if stroke.get('folded'):
        report['folded'] = stroke['folded']
    if whole:
        report['whole_ms'] = stroke.get('whole_ms', 0.0)
    if refused is not None:
        report['refused'] = refused
    if pushed:
        # The step Blender's own undo history shows for the stroke, which is
        # its brush's ("Draw Brush", "Grab Brush", "Inflate Brush" — measured
        # in desktop 5.2.1 with print_undo_steps): the history records the
        # stroke under the same name (BpyBridge.sculptEnd). The step's type
        # is printed "Sculpt" by desktop 5.2.1 and "SCULPT" by the app's
        # bundled build (measured in the real app, 2026-10-02), so it is
        # compared without case.
        step = stroke_step(_undo.blender_steps())
        if step:
            report['step'] = step
    return report


def stroke_step(rows):
    """The name of Blender's active undo step when it is a sculpt step —
    what its undo history calls the stroke just made — from
    `_blenderkit_undo.blender_steps()`'s rows; None otherwise."""
    active = next((row for row in rows or [] if row[3]), None)
    if active is not None and active[1].lower() == 'sculpt' and active[2]:
        return active[2]
    return None


def cancel():
    """Forgets a stroke that failed part way, keeping what it did as a step."""
    return end()


# --------------------------------------------------------------------------
# One-shot operations, counted onto the history

class counted:
    """Counts the undo steps an operation pushes itself, for the history.

    `final=True`: the steps are the operation (a sculpt operator that pushes
    its own step when it is done), and the history pushes none of its own.
    `final=False`: the operation pushed something part way (a mode switch)
    and changed more after, so the history pushes its own step on top, and
    one Undo takes back both.
    """

    def __init__(self, final=True):
        self.final = final
        self.mark = None

    def __enter__(self):
        self.mark = _undo.mark()
        return self

    def __exit__(self, kind, error, traceback):
        _changes[0] += 1
        if kind is not None:
            return False
        pushed = _undo.pushed_since(self.mark) if self.mark is not None else None
        if pushed:
            if self.final:
                _undo.note_pushed(pushed)
            else:
                _undo.note_pushed(pushed, own=True)
        elif self.final and hasattr(_undo, 'note_pending_alone'):
            # Run without its undo argument, a sculpt operator leaves its step
            # pending (Mask Fill, Face Sets: nothing on the stack until the
            # next push), and this operation is that operator alone: the
            # history's push finishes it as the step, without a memfile step
            # of the whole mesh after it (`_blenderkit_undo._push_own`).
            _undo.note_pending_alone()
        return False


def _view_override():
    window, area, region = _knife.view3d(WHAT)
    return bpy.context.temp_override(window=window, area=area, region=region)


def _require_sculpt_mode(what):
    if not _is_real_blender():
        raise Refusal(what + " runs in Blender, and the simulator's stand-in does not have it.")
    if not _knife.on_main_thread():
        raise Refusal(what + " works through Blender's 3D View, which exists on the main thread only.")
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.type != 'MESH':
        raise Refusal(what + " works on a mesh. Select one first.")
    if obj.mode != 'SCULPT':
        raise Refusal(what + " works in Sculpt Mode.")
    if not obj.data.polygons:
        raise Refusal(what + ": " + obj.name + " has no faces.")
    _refuse_during_stroke(what)
    _require_multires_fits(obj)
    _knife.require_gpu_context(what)
    _require_undo_stack()
    return obj


def dyntopo(on):
    """Dynamic topology on or off (`sculpt.dynamic_topology_toggle`)."""
    obj = _require_sculpt_mode("Dynamic Topology")
    if bool(obj.use_dynamic_topology_sculpting) == bool(on):
        return bool(on)
    if on and any(m.type == 'MULTIRES' for m in obj.modifiers):
        raise Refusal("Dynamic Topology cannot run with a Multiresolution modifier. "
                      "Apply or remove it first.")
    if not on and obj.modifiers:
        # Turning it off builds the stack Blender skipped on what the strokes
        # made (see `_refuse_dyntopo_growth`): priced first, as Object Mode
        # evaluates it.
        budget = _budget_module()
        bpy.ops.ed.flush_edits()
        mesh = obj.data
        count = budget.stack_vertices(obj, base=(len(mesh.vertices), len(mesh.edges), len(mesh.polygons),
                                                 len(mesh.loops)), sculpt=False)
        if count > budget.BUDGET:
            raise Refusal("Turning Dynamic Topology off would build %s's modifiers on its %s vertices, %s in all, "
                          "and this app stops at %s so it does not run out of memory. Lower what the modifiers "
                          "make first." % (obj.name, format(len(mesh.vertices), ','), format(int(count), ','),
                                           format(budget.BUDGET, ',')))
    with counted(), _view_override():
        result = bpy.ops.sculpt.dynamic_topology_toggle()
    if 'FINISHED' not in result:
        raise Refusal("Blender could not turn Dynamic Topology " + ("on." if on else "off."))
    _mirror(obj)
    return bool(obj.use_dynamic_topology_sculpting)


DETAIL_TYPES = ('RELATIVE', 'CONSTANT', 'BRUSH', 'MANUAL')


def set_detail(value):
    """The detail size of the Detailing method in use, as Blender's header
    shows it: pixels for Relative, a resolution for Constant and Manual, a
    percentage of the brush for Brush."""
    _refuse_during_stroke("Detail Size")
    sculpt = _sculpt_settings()
    method = sculpt.detail_type_method
    if method == 'RELATIVE':
        sculpt.detail_size = float(value)
        return sculpt.detail_size
    if method == 'BRUSH':
        sculpt.detail_percent = float(value)
        return sculpt.detail_percent
    sculpt.constant_detail_resolution = float(value)
    return sculpt.constant_detail_resolution


def set_voxel_size(value):
    obj = _require_sculpt_mode("Voxel Remesh")
    obj.data.remesh_voxel_size = float(value)
    return obj.data.remesh_voxel_size


def remesh_measures(mesh):
    """(area, mean curvature, pieces) of `mesh` as the Voxel Remesh estimate
    reads them (see REMESH_OFFSET), in the mesh's own units: the area with a
    loose piece that has an open edge counted twice, the total mean curvature
    with an open or non-manifold edge counted as a fold of 180°, and the
    loose pieces that have faces. One implementation, the vertex budget's
    (`_blenderkit_budget.Measures`, numpy), shared with the Remesh modifier's
    count: it takes each face's area from its triangles, which is what
    OpenVDB is given — a twisted quad's own `area` is far less (round 4's fix
    round: 260 against 17,732 m² on a twisted Bézier ribbon)."""
    return _budget_module().Measures(mesh).remesh()


def _budget_module():
    """The vertex budget (_blenderkit_budget.py), imported or — where the site
    folder is not on the path, as in the desktop checks — loaded from its file."""
    import sys
    budget = sys.modules.get('_blenderkit_budget')
    if budget is None:
        try:
            import _blenderkit_budget as budget
        except ImportError:
            import importlib.util
            import os
            spec = importlib.util.spec_from_file_location(
                '_blenderkit_budget', os.path.join(os.path.dirname(__file__), '_blenderkit_budget.py'))
            budget = importlib.util.module_from_spec(spec)
            sys.modules['_blenderkit_budget'] = budget
            try:
                spec.loader.exec_module(budget)
            except BaseException:
                sys.modules.pop('_blenderkit_budget', None)
                raise
    return budget


def _remesh_count(measures, size):
    area, curvature, pieces = measures
    offset = REMESH_OFFSET * size
    surface = area + 2.0 * offset * curvature + 4.0 * math.pi * offset * offset * pieces
    return REMESH_VERTICES_PER_AREA * surface / (size * size)


def remesh_estimate(mesh, size, budget=None):
    """(vertices Voxel Remesh would make at voxel `size`, the area it is
    reckoned from), in the mesh's own units: an upper bound, see
    REMESH_OFFSET. With `budget`, a mesh whose plain area already passes it
    is answered from the area alone, before the walk over its edges."""
    measures = remesh_measures(mesh)
    return _remesh_count(measures, size), measures[0]


def remesh_smallest(mesh, budget):
    """The smallest voxel size whose estimate stays within `budget`."""
    area, curvature, pieces = remesh_measures(mesh)
    k, c = REMESH_VERTICES_PER_AREA, REMESH_OFFSET
    # k·(A·x² + 2c·M·x + 4π·c²·P) = budget, with x = 1 / size.
    qa, qb, qc = k * area, 2.0 * k * c * curvature, 4.0 * math.pi * k * c * c * pieces - budget
    if qc >= 0:
        return float('inf')
    if qa <= 0:
        return qb / -qc if qb > 0 else 0.0
    x = (-qb + math.sqrt(qb * qb - 4.0 * qa * qc)) / (2.0 * qa)
    return 1.0 / x if x > 0 else 0.0


def voxel_remesh():
    """`object.voxel_remesh` at the mesh's voxel size, from Sculpt Mode.

    Refused before anything runs when its output would pass the vertex budget
    Multires keeps (`_blenderkit_multires.BUDGET`), or need more memory than
    this process has left: OpenVDB is asked for the whole surface at once, and
    a remesh too fine for the device ends the app. The estimate is the mesh's
    own surface area over the voxel size squared, both in the mesh's own
    units (see REMESH_VERTICES_PER_AREA): the guard this replaces counted
    world-space bounding-box cells and let through a model imported at scale
    0.01 at Blender's default 0.1 voxel (about 12.6 million vertices), and a
    2 m plane down to a 0.0001 voxel (about 800 million)."""
    obj = _require_sculpt_mode("Voxel Remesh")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Voxel Remesh cannot run with Dynamic Topology on. Turn it off first.")
    if any(m.type == 'MULTIRES' for m in obj.modifiers):
        raise Refusal("Voxel Remesh cannot run with a Multiresolution modifier. "
                      "Apply or remove it first.")
    refuse_voxel_remesh(obj)
    with counted(), _view_override():
        result = bpy.ops.object.voxel_remesh()
    if 'FINISHED' not in result:
        raise Refusal("Blender could not remesh " + obj.name + ".")
    # Shaded smooth, which is not Blender's doing (its remesh keeps a flat
    # mesh flat): the user sculpts cubes, and every face of a flat remesh
    # shows as a square under each stroke ("the real one won't", 2026-12-03).
    # Shade Flat, in the same popover, puts the squares back.
    obj = bpy.data.objects[obj.name]
    obj.data.shade_smooth()
    _mirror(obj)
    return len(obj.data.vertices)


def shade(smooth):
    """Shade Smooth or Shade Flat on the mesh being sculpted, from Sculpt
    Mode (Blender has them in Object Mode's Object menu)."""
    obj = _require_sculpt_mode("Shade Smooth" if smooth else "Shade Flat")
    _refuse_during_stroke("Shade Smooth" if smooth else "Shade Flat")
    if smooth:
        obj.data.shade_smooth()
    else:
        obj.data.shade_flat()
    obj.data.update()
    _mirror(obj)
    return bool(smooth)


SCULPT_READY_VERTICES = 60000


def remesh_for_sculpting():
    """The too-few-vertices card's Remesh: Blender's Voxel Remesh at the voxel
    size that gives the mesh enough vertices for a brush to shape it smoothly
    (an estimate of SCULPT_READY_VERTICES, which makes about half that: a 2 m
    cube gets a voxel of about 2.5 cm), then Shade Smooth. A cube under
    Dynamic Topology and the Grab brush, which adds no vertices in Blender
    either, came out as a few huge triangles pulled into spikes (the user's
    pictures, 2026-11-30). Dynamic Topology is turned off first, as Voxel
    Remesh needs."""
    obj = _require_sculpt_mode("Voxel Remesh")
    if obj.use_dynamic_topology_sculpting:
        dyntopo(False)
        obj = _require_sculpt_mode("Voxel Remesh")
    size = remesh_smallest(obj.data, SCULPT_READY_VERTICES)
    if not (0.0 < size < float('inf')):
        raise Refusal(obj.name + " has no surface to remesh.")
    obj.data.remesh_voxel_size = size
    count = voxel_remesh()
    obj = bpy.data.objects[obj.name]
    obj.data.shade_smooth()
    _mirror(obj)
    return count


# The user asked for no limit on Voxel Remesh (2026-12-03: "no remesh limit,
# if it crash then crash"): the vertex budget and the memory check below are
# off unless this is set, which the checks that measure them do.
VOXEL_REMESH_LIMIT = False


def refuse_voxel_remesh(obj, limit=None):
    """Raises, in words, when Voxel Remesh at `obj`'s voxel size would pass
    the vertex budget or the memory left (see `voxel_remesh`). Shared by the
    Sculpt header's Remesh and the operator search's `object.voxel_remesh`,
    which ran with no check at all (round 3's review). The count it gives
    is an upper bound (REMESH_OFFSET), so the sentence says "as many as":
    a 2 m cube at a 0.0048 voxel is estimated at 1,954,089 and made 1,043,336
    (round 3's measurement), and passes."""
    if obj is None or obj.type != 'MESH':
        return
    size = obj.data.remesh_voxel_size
    if size <= 0:
        raise Refusal("Voxel Remesh needs a voxel size above zero.")
    # The operator search's run goes through the scene's budget afterwards,
    # which cannot take a remesh back and would take the object out of the
    # scene: there the size is still checked first (`limit=True`).
    if not (VOXEL_REMESH_LIMIT if limit is None else limit):
        return
    import _blenderkit_multires
    budget = _blenderkit_multires.BUDGET
    count, area = remesh_estimate(obj.data, size, budget)
    units = _units_note(obj)
    if count > budget:
        # The smallest voxel size the budget allows, in the same units.
        smallest = remesh_smallest(obj.data, budget)
        raise Refusal("A voxel size of %g could remesh %s into as many as %s vertices, and this app "
                      "stops at %s so it does not run out of memory. Use %.4g or larger%s."
                      % (size, obj.name, format(int(count), ','), format(budget, ','),
                         smallest, units))
    free = _blenderkit_multires.available_memory()
    need = count * REMESH_PEAK_BYTES_PER_VERTEX
    if free is not None and need > free:
        raise Refusal("A voxel size of %g could remesh %s into as many as %s vertices, which needs "
                      "about %.1f GB of memory, and %.1f GB is free. Use a larger size%s."
                      % (size, obj.name, format(int(count), ','), need / 1e9, free / 1e9, units))
    # And through the modifiers above the new mesh: a Subdivision Surface on
    # top multiplies what the Remesh makes (round 4's fix-round review: a cube
    # under Subdivision 3 at 0.02, 386 → 3,917,186, with the base priced alone).
    if obj.modifiers:
        _budget_module().price_voxel_remesh(obj, count)


def _units_note(obj):
    """', in X's own units, ...' when the object's scale makes them differ
    from the scene's; '' otherwise."""
    scale = obj.matrix_world.to_scale()
    if all(abs(abs(s) - 1.0) < 1e-4 for s in scale):
        return ""
    return (" (in %s's own units, which its scale of %s makes differ from the scene's)"
            % (obj.name, ", ".join("%.4g" % s for s in scale)))


def multires_subdivide():
    """One more Multiresolution level, the modifier added first if there is
    none, as the Multires panel's Subdivide does. Run in Object Mode, where
    Blender's Multires operators are safe (see `Bpy.multires`), and back."""
    obj = _require_sculpt_mode("Multires Subdivide")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Multiresolution cannot be added with Dynamic Topology on. "
                      "Turn it off first.")
    # What a Multires costs here is its base mesh (MULTIRES_BASE_BUDGET):
    # measured on the review's 99,840-triangle sphere, Subdivide to level 1
    # took 26.9 s and level 2 76 s, and every stroke after it 13 s a chunk.
    existing = next((m for m in obj.modifiers if m.type == 'MULTIRES'), None)
    said = multires_base_refusal(obj, "Multires Subdivide",
                                 (existing.total_levels if existing is not None else 0) + 1)
    if said is not None:
        raise Refusal(said)
    # The Modifiers panel's budget: each press multiplies the mesh by four,
    # and a cube's tenth level is 6,291,458 vertices (_blenderkit_multires has
    # the measurements). Sculpt Mode without Dynamic Topology edits the mesh
    # in place, so its counts are the base mesh's here.
    import _blenderkit_multires
    existing = next((m for m in obj.modifiers if m.type == 'MULTIRES'), None)
    _blenderkit_multires.refuse_over_budget(
        obj, existing.total_levels if existing is not None else 0, "Multires Subdivide")
    # Through the Modifiers panel's own Subdivide (`_blenderkit_multires.run`),
    # which does from Sculpt Mode what Blender's operator does there: the new
    # level is the sculpt level, and the viewport level stays where it was.
    # This used to run the operator in Object Mode and leave it there, which
    # raises the viewport level too: four presses left the levels at 4/4/4
    # (viewport, sculpt, total) where Blender and the panel leave 0/4/4
    # (round 3's review; measured again in desktop 5.2.1).
    with counted(final=False):
        modifier = existing
        if modifier is None:
            modifier = obj.modifiers.new("Multires", 'MULTIRES')
        _blenderkit_multires.run('subdivide', modifier.name)
    obj = bpy.data.objects[obj.name]
    _mirror(obj)
    return obj.modifiers[modifier.name].total_levels


MASK_ACTIONS = ('CLEAR', 'INVERT', 'FILL')


def mask(action):
    """Mask ▸ Clear, Invert or Fill (`paint.mask_flood_fill`)."""
    obj = _require_sculpt_mode("Mask")
    if action not in MASK_ACTIONS:
        raise Refusal("Mask is CLEAR, INVERT or FILL, not " + repr(action) + ".")
    arguments = dict(mode='INVERT') if action == 'INVERT' else \
        dict(mode='VALUE', value=1.0 if action == 'FILL' else 0.0)
    with counted(), _view_override():
        result = bpy.ops.paint.mask_flood_fill(**arguments)
    if 'FINISHED' not in result:
        raise Refusal("Blender could not change the mask.")
    _mirror(obj)
    return state()['masked']


FACE_SET_INIT = ('LOOSE_PARTS', 'MATERIALS', 'NORMALS', 'UV_SEAMS', 'CREASES',
                 'SHARP_EDGES', 'FACE_SET_BOUNDARIES')


def face_sets_init(mode):
    """Face Sets ▸ Initialize (`sculpt.face_sets_init`)."""
    obj = _require_sculpt_mode("Face Sets")
    _require_face_sets(obj)
    if mode not in FACE_SET_INIT:
        raise Refusal("Face Sets are initialised by one of " + ", ".join(FACE_SET_INIT) + ".")
    with counted(), _view_override():
        result = bpy.ops.sculpt.face_sets_init(mode=mode)
    if 'FINISHED' not in result:
        raise Refusal("Blender could not make face sets.")
    _mirror(obj)
    return state()['face_sets']


def _require_face_sets(obj):
    """Blender's face set operators return CANCELLED under dynamic topology
    without a word (sculpt_face_set.cc: "Dyntopo not supported"): measured in
    desktop 5.2.1 with every vertex masked, Face Set from Masked and
    Initialize by Loose Parts both made nothing. Said here, in words, instead
    of a reason that is not the reason."""
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Blender's Face Sets do not work under Dynamic Topology. "
                      "Turn Dynamic Topology off first.")


def face_set_from_mask():
    """Face Sets ▸ Face Set from Masked (`sculpt.face_sets_create`)."""
    obj = _require_sculpt_mode("Face Sets")
    _require_face_sets(obj)
    with counted(), _view_override():
        result = bpy.ops.sculpt.face_sets_create(mode='MASKED')
    if 'FINISHED' not in result:
        raise Refusal("Blender made no face set: nothing is masked.")
    _mirror(obj)
    return state()['face_sets']


# --------------------------------------------------------------------------
# The toolbar's gesture tools, Visibility, Mesh Filter, Symmetry and the
# brush's settings (2026-11-27: the user, "it lacks lots of tools")

# tool -> (label, {shape: (operator, fixed arguments)}). The operators are the
# ones Blender's toolbar tools run (space_toolsystem_toolbar.py, 5.2.1).
GESTURES = {
    'MASK': ("Mask", {'BOX': ('paint.mask_box_gesture', dict(mode='VALUE')),
                      'LASSO': ('paint.mask_lasso_gesture', dict(mode='VALUE')),
                      'LINE': ('paint.mask_line_gesture', dict(mode='VALUE')),
                      'POLYLINE': ('paint.mask_polyline_gesture', dict(mode='VALUE'))}),
    'HIDE': ("Hide", {'BOX': ('paint.hide_show', dict(action='HIDE')),
                      'LASSO': ('paint.hide_show_lasso_gesture', dict(action='HIDE')),
                      'LINE': ('paint.hide_show_line_gesture', dict(action='HIDE')),
                      'POLYLINE': ('paint.hide_show_polyline_gesture', dict(action='HIDE'))}),
    'FACE_SET': ("Face Set", {'BOX': ('sculpt.face_set_box_gesture', {}),
                              'LASSO': ('sculpt.face_set_lasso_gesture', {}),
                              'LINE': ('sculpt.face_set_line_gesture', {}),
                              'POLYLINE': ('sculpt.face_set_polyline_gesture', {})}),
    'TRIM': ("Trim", {'BOX': ('sculpt.trim_box_gesture', {}),
                      'LASSO': ('sculpt.trim_lasso_gesture', {}),
                      'LINE': ('sculpt.trim_line_gesture', {}),
                      'POLYLINE': ('sculpt.trim_polyline_gesture', {})}),
    'PROJECT': ("Line Project", {'LINE': ('sculpt.project_line_gesture', {})}),
}

TRIM_MODES = ('DIFFERENCE', 'UNION', 'JOIN')


def gesture(tool, shape, points, camera, view, invert=False, trim_mode='DIFFERENCE'):
    """One of the toolbar's Box, Lasso and Line tools, over `points` (the 3D
    View's points, as a stroke's): Blender's own gesture operator, run with
    the region the gesture covered rather than the pointer that drew it.

    `invert`: Blender's Ctrl — Mask clears, Hide shows."""
    if tool not in GESTURES or shape not in GESTURES[tool][1]:
        raise Refusal("There is no %s %s tool." % (shape.title(), tool.title()))
    label, shapes = GESTURES[tool]
    what = shape.title() + " " + label if tool != 'PROJECT' else label
    obj = _require_sculpt_mode(what)
    if tool in ('FACE_SET', 'TRIM'):
        _require_face_sets(obj) if tool == 'FACE_SET' else None
        if obj.use_dynamic_topology_sculpting:
            raise Refusal(what + " does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    if tool == 'TRIM' and active_multires(obj) is not None:
        raise Refusal(what + " does not work on a Multires level.")
    name, fixed = shapes[shape]
    arguments = dict(fixed)
    if tool == 'MASK':
        arguments['value'] = 0.0 if invert else 1.0
        _ensure_mask_layer(obj)
    elif tool == 'HIDE':
        arguments['action'] = 'SHOW' if invert else 'HIDE'
    elif tool == 'TRIM':
        if trim_mode not in TRIM_MODES:
            raise Refusal("Trim is DIFFERENCE, UNION or JOIN, not " + repr(trim_mode) + ".")
        arguments['trim_mode'] = trim_mode
    window, area, region = _knife.view3d(what)
    space = area.spaces.active
    operator = getattr(getattr(bpy.ops, name.split('.')[0]), name.split('.')[1])
    with counted(), bpy.context.temp_override(window=window, area=area, region=region):
        mapped = aim(space, space.region_3d, region, camera, view)
        placed = [to_region(p, mapped) for p in points]
        if shape == 'BOX':
            if len(placed) < 2:
                raise Refusal(what + " needs a box.")
            xs, ys = [p[0] for p in placed], [p[1] for p in placed]
            arguments.update(xmin=int(round(min(xs))), xmax=int(round(max(xs))),
                             ymin=int(round(min(ys))), ymax=int(round(max(ys))), wait_for_input=False)
            if arguments['xmax'] - arguments['xmin'] < 1 or arguments['ymax'] - arguments['ymin'] < 1:
                raise Refusal(what + " needs a box, and this one is empty.")
        elif shape in ('LASSO', 'POLYLINE'):
            if len(placed) < 3:
                raise Refusal(what + " needs an outline of three points or more.")
            if shape == 'LASSO' and len(placed) > 3:
                # Blender's lasso starts where the drag begins, not at the
                # press, and its points are the mouse's whole pixels. Measured
                # in desktop 5.2.1 against the mouse: Lasso Trim made 1200
                # vertices from all 16 points and Blender's 1196 from these.
                placed = placed[1:]
            arguments['path'] = [dict(name='', loc=(float(round(p[0])), float(round(p[1]))), time=0.0) for p in placed]
        else:
            if len(placed) < 2:
                raise Refusal(what + " needs a line.")
            a, b = placed[0], placed[-1]
            arguments.update(xstart=int(round(a[0])), ystart=int(round(a[1])),
                             xend=int(round(b[0])), yend=int(round(b[1])))
        # Where the gesture began, which Blender's own invoke writes: a Trim
        # takes its place in depth and its orientation from the surface there.
        arguments['location'] = (int(round(placed[0][0])), int(round(placed[0][1])))
        known = {p.identifier for p in operator.get_rna_type().properties}
        result = operator('EXEC_DEFAULT', **{k: v for k, v in arguments.items() if k in known})
    if 'FINISHED' not in result:
        raise Refusal("Blender's " + what + " changed nothing here.")
    _mirror(obj)
    return state()


# The rows of Blender's Sculpt, Mask and Face Sets menus that are one operator
# with fixed arguments (space_view3d.py, 5.2.1: VIEW3D_MT_sculpt, VIEW3D_MT_mask,
# VIEW3D_MT_face_sets and their submenus): key -> (operator, arguments).
MENU = {
    # Sculpt
    'fs_toggle_visibility': ('sculpt.face_set_change_visibility', dict(mode='TOGGLE')),
    'fs_hide_active': ('sculpt.face_set_change_visibility', dict(mode='HIDE_ACTIVE')),
    'show_all': ('paint.hide_show_all', dict(action='SHOW')),
    'invert_visible': ('paint.visibility_invert', {}),
    'hide_masked': ('paint.hide_show_masked', dict(action='HIDE')),
    'grow_visibility': ('paint.visibility_filter', dict(action='GROW')),
    'shrink_visibility': ('paint.visibility_filter', dict(action='SHRINK')),
    'fair_positions': ('sculpt.face_set_edit', dict(mode='FAIR_POSITIONS')),
    'fair_tangency': ('sculpt.face_set_edit', dict(mode='FAIR_TANGENCY')),
    'to_sphere': ('sculpt.mesh_filter', dict(type='SPHERE', strength=1.0)),
    'filter_SMOOTH': ('sculpt.mesh_filter', dict(type='SMOOTH', strength=1.0)),
    'filter_SURFACE_SMOOTH': ('sculpt.mesh_filter', dict(type='SURFACE_SMOOTH', strength=1.0)),
    'filter_INFLATE': ('sculpt.mesh_filter', dict(type='INFLATE', strength=1.0)),
    'filter_RELAX': ('sculpt.mesh_filter', dict(type='RELAX', strength=1.0)),
    'filter_RELAX_FACE_SETS': ('sculpt.mesh_filter', dict(type='RELAX_FACE_SETS', strength=1.0)),
    'filter_SHARPEN': ('sculpt.mesh_filter', dict(type='SHARPEN', strength=1.0)),
    'filter_ENHANCE_DETAILS': ('sculpt.mesh_filter', dict(type='ENHANCE_DETAILS', strength=1.0)),
    'filter_ERASE_DISPLACEMENT': ('sculpt.mesh_filter', dict(type='ERASE_DISPLACEMENT', strength=1.0)),
    'filter_RANDOM': ('sculpt.mesh_filter', dict(type='RANDOM', strength=1.0)),
    'pivot_ORIGIN': ('sculpt.set_pivot_position', dict(mode='ORIGIN')),
    'pivot_UNMASKED': ('sculpt.set_pivot_position', dict(mode='UNMASKED')),
    'pivot_BORDER': ('sculpt.set_pivot_position', dict(mode='BORDER')),
    'optimize': ('sculpt.optimize', {}),
    # Mask
    'mask_fill': ('paint.mask_flood_fill', dict(mode='VALUE', value=1.0)),
    'mask_clear': ('paint.mask_flood_fill', dict(mode='VALUE', value=0.0)),
    'mask_invert': ('paint.mask_flood_fill', dict(mode='INVERT')),
    'mask_smooth': ('sculpt.mask_filter', dict(filter_type='SMOOTH')),
    'mask_sharpen': ('sculpt.mask_filter', dict(filter_type='SHARPEN')),
    'mask_grow': ('sculpt.mask_filter', dict(filter_type='GROW')),
    'mask_shrink': ('sculpt.mask_filter', dict(filter_type='SHRINK')),
    'mask_contrast_increase': ('sculpt.mask_filter', dict(filter_type='CONTRAST_INCREASE', auto_iteration_count=False)),
    'mask_contrast_decrease': ('sculpt.mask_filter', dict(filter_type='CONTRAST_DECREASE', auto_iteration_count=False)),
    'mask_slice': ('sculpt.paint_mask_slice', dict(fill_holes=False, new_object=False)),
    'mask_slice_fill': ('sculpt.paint_mask_slice', dict(fill_holes=True, new_object=False)),
    'mask_from_cavity': ('sculpt.mask_from_cavity', dict(settings_source='OPERATOR')),
    'mask_from_boundary': ('sculpt.mask_from_boundary', dict(settings_source='OPERATOR', boundary_mode='MESH')),
    'mask_from_face_sets': ('sculpt.mask_from_boundary', dict(settings_source='OPERATOR', boundary_mode='FACE_SETS')),
    'mask_random_vertex': ('sculpt.mask_init', dict(mode='RANDOM_PER_VERTEX')),
    'mask_random_face_set': ('sculpt.mask_init', dict(mode='RANDOM_PER_FACE_SET')),
    'mask_random_loose': ('sculpt.mask_init', dict(mode='RANDOM_PER_LOOSE_PART')),
    # Face Sets
    'fs_from_masked': ('sculpt.face_sets_create', dict(mode='MASKED')),
    'fs_from_visible': ('sculpt.face_sets_create', dict(mode='VISIBLE')),
    'fs_from_selection': ('sculpt.face_sets_create', dict(mode='SELECTION')),
    'fs_init_LOOSE_PARTS': ('sculpt.face_sets_init', dict(mode='LOOSE_PARTS')),
    'fs_init_FACE_SET_BOUNDARIES': ('sculpt.face_sets_init', dict(mode='FACE_SET_BOUNDARIES')),
    'fs_init_MATERIALS': ('sculpt.face_sets_init', dict(mode='MATERIALS')),
    'fs_init_NORMALS': ('sculpt.face_sets_init', dict(mode='NORMALS')),
    'fs_init_UV_SEAMS': ('sculpt.face_sets_init', dict(mode='UV_SEAMS')),
    'fs_init_CREASES': ('sculpt.face_sets_init', dict(mode='CREASES')),
    'fs_init_BEVEL_WEIGHT': ('sculpt.face_sets_init', dict(mode='BEVEL_WEIGHT')),
    'fs_init_SHARP_EDGES': ('sculpt.face_sets_init', dict(mode='SHARP_EDGES')),
    'fs_grow': ('sculpt.face_set_edit', dict(mode='GROW')),
    'fs_shrink': ('sculpt.face_set_edit', dict(mode='SHRINK')),
    'fs_randomize_colors': ('sculpt.face_sets_randomize_colors', {}),
}

# Rows that work on the active face set: Blender takes it from under the
# pointer; here it is the one the last face set tool or brush left active.
_ACTIVE_FACE_SET = ('fs_toggle_visibility', 'fs_hide_active', 'fair_positions', 'fair_tangency',
                    'fs_grow', 'fs_shrink')


def menu(key):
    """One row of the Sculpt, Mask or Face Sets menu: Blender's operator with
    the arguments its menu gives it."""
    if key not in MENU:
        raise Refusal("There is no menu row " + repr(key) + ".")
    name, arguments = MENU[key]
    arguments = dict(arguments)
    module, function = name.split('.')
    operator = getattr(getattr(bpy.ops, module), function)
    what = operator.get_rna_type().name
    obj = _require_sculpt_mode(what)
    if obj.use_dynamic_topology_sculpting and (key.startswith('fs_') or key.startswith('filter_')
                                               or key in ('to_sphere', 'fair_positions', 'fair_tangency')):
        raise Refusal(what + " does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    if key.startswith('mask_'):
        _ensure_mask_layer(obj)
    if key in _ACTIVE_FACE_SET:
        sets = obj.data.attributes.get('.sculpt_face_set')
        if sets is None:
            raise Refusal(what + " needs face sets. Use Face Sets ▸ Initialize Face Sets first.")
        # The newest face set: the one a face set tool has just made.
        arguments['active_face_set'] = max(d.value for d in sets.data)
    known = {p.identifier for p in operator.get_rna_type().properties}
    with counted(), _view_override():
        result = operator('EXEC_DEFAULT', **{k: v for k, v in arguments.items() if k in known})
    if 'FINISHED' not in result:
        raise Refusal("Blender's " + what + " changed nothing here.")
    _mirror(bpy.context.active_object or obj)
    return state()


def menu_labels():
    """key -> the name Blender gives the row's operator, which is its undo step."""
    out = {}
    for key, (name, _) in MENU.items():
        module, function = name.split('.')
        out[key] = getattr(getattr(bpy.ops, module), function).get_rna_type().name
    return out


VISIBILITY = ('SHOW_ALL', 'INVERT', 'HIDE_MASKED')


def visibility(action):
    """Sculpt ▸ Show All, Invert Visible and Hide Masked."""
    obj = _require_sculpt_mode("Visibility")
    if action not in VISIBILITY:
        raise Refusal("Visibility is one of " + ", ".join(VISIBILITY) + ".")
    with counted(), _view_override():
        if action == 'SHOW_ALL':
            result = bpy.ops.paint.hide_show_all(action='SHOW')
        elif action == 'INVERT':
            result = bpy.ops.paint.visibility_invert()
        else:
            result = bpy.ops.paint.hide_show_masked(action='HIDE')
    if 'FINISHED' not in result:
        raise Refusal("Blender changed nothing: there was nothing to show or hide.")
    _mirror(obj)
    return state()


def mesh_filters():
    """Mesh Filter's types, as [identifier, name] in Blender's order."""
    prop = bpy.ops.sculpt.mesh_filter.get_rna_type().properties['type']
    return [[item.identifier, item.name] for item in prop.enum_items]


# Blender's filters whose every mouse move filters the mesh again, on top of
# the last (`sculpt_mesh_filter_is_continuous`); the others start over from
# the mesh as it was.
CONTINUOUS_FILTERS = ('SHARPEN', 'SMOOTH', 'RELAX', 'RELAX_FACE_SETS')
# A drag's strength: the tool's, by a thousandth for each point to the right
# (`sculpt_mesh_update_strength`, at Blender's interface scale of 1).
FILTER_DRAG = 0.001


def _mesh_filter_check(kind):
    obj = _require_sculpt_mode("Mesh Filter")
    if kind not in [k for k, _ in mesh_filters()]:
        raise Refusal("Mesh Filter has no type " + repr(kind) + ".")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Mesh Filter does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    return obj


def mesh_filter(kind, strength):
    """Mesh Filter at a Strength given outright (`sculpt.mesh_filter`, which
    takes one when it is executed)."""
    obj = _mesh_filter_check(kind)
    with _view_override():
        _preview_drop()
    with counted(), _view_override():
        obj = bpy.context.view_layer.objects.active
        result = bpy.ops.sculpt.mesh_filter('EXEC_DEFAULT', type=kind, strength=float(strength))
    if 'FINISHED' not in result:
        raise Refusal("Blender's Mesh Filter changed nothing here.")
    _mirror(obj)
    return state()


# A continuous filter's passes are made in at most this many of Blender's
# steps, each a run of the drag's moves at their mean strength: one step for
# each pass would hold the mesh once for every move of the pointer.
FILTER_GROUPS = 12


def _mesh_filter_drag(kind, strength, xs, keep=None, groups=FILTER_GROUPS, whole=True):
    """`whole`: `xs` is the whole drag from its press (a preview hands on the
    moves it has not shown yet, after the press).

    Blender's Mesh Filter for a drag through `xs` (the 3D View's points,
    left to right): the filter at the strength the drag has reached, or for a
    continuous filter one pass for each move of the pointer after `xs[0]`, as
    its modal makes them. Blender's own replay of those (`event_history`)
    multiplies by its interface scale, which is 0 with no window drawn, so
    the passes are made here: runs of moves, each one call that repeats.
    `keep` is called after each call of a continuous filter, to push it."""
    def clamped(value):
        return min(max(value, -10.0), 10.0)
    if kind not in CONTINUOUS_FILTERS:
        reached = float(strength) * (xs[-1] - xs[0]) * FILTER_DRAG
        return bpy.ops.sculpt.mesh_filter('EXEC_DEFAULT', type=kind, strength=clamped(reached))
    # The move that begins the drag starts Blender's tool and filters
    # nothing: its passes are the moves after it. Measured in desktop 5.2.1
    # against the mouse, 15 moves of 20 px: Smooth was 0.65% short of this
    # with a pass for every move, and the same to the last digit without the
    # first.
    if whole:
        xs = [xs[0]] + list(xs[2:])
    if len(xs) < 2:
        return {'CANCELLED'}
    scale = bpy.context.preferences.system.ui_scale
    if scale <= 1e-6 and patched():
        scale = 1.0    # the patched replay takes a scale of 0 as 1
    if groups != 1 and scale > 1e-6:
        # With a window drawn Blender's own replay is whole: one call, every
        # pass at its own strength, from one start (Sharpen keeps what it
        # measured as the drag began).
        history = _stroke_elements([(float(x) / scale, 0.0, 1.0, 0.0) for x in xs])
        return bpy.ops.sculpt.mesh_filter('EXEC_DEFAULT', type=kind, strength=float(strength),
                                          event_history=history)
    moves = xs[1:]
    size = max(1, -(-len(moves) // max(1, groups)))
    result = {'CANCELLED'}
    for i in range(0, len(moves), size):
        run = moves[i:i + size]
        reached = float(strength) * (sum(run) / len(run) - xs[0]) * FILTER_DRAG
        result = bpy.ops.sculpt.mesh_filter('EXEC_DEFAULT', type=kind, strength=clamped(reached),
                                            iteration_count=len(run))
        if 'FINISHED' in result and keep is not None:
            keep()
    return result


def mesh_filter_preview(kind, strength, xs):
    """Mesh Filter shown while its drag is down. `xs`: every x the pointer
    has been at, from the start. A continuous filter is shown by the passes
    the new moves add; the others by the filter made again from the start."""
    obj = _mesh_filter_check(kind)
    xs = [float(x) for x in xs]
    if len(xs) < 2:
        raise Refusal("Drag left or right.")
    with _view_override():
        preview = _preview_for(obj, ('mesh_filter', kind, float(strength)))
        began = time.perf_counter()
        if kind in CONTINUOUS_FILTERS:
            # From the second move: the first begins the drag (`_mesh_filter_drag`).
            done = preview.get('done', 2)
            if len(xs) > done:
                _mesh_filter_drag(kind, strength, [xs[0]] + xs[done:], groups=1, whole=False,
                                  keep=lambda: _preview_keep(preview, "Mesh Filter"))
                preview['done'] = len(xs)
        else:
            if preview['steps']:
                obj = _preview_back(preview)
            result = _mesh_filter_drag(kind, strength, xs)
            if 'FINISHED' in result:
                _preview_keep(preview, "Mesh Filter")
        _mirror(obj, final=False)
        preview['ms'] = round((time.perf_counter() - began) * 1000, 2)
    return dict(ms=preview['ms'], pushed=bool(preview['steps']), pivot=None)


def mesh_filter_drag(kind, strength, xs):
    """The Mesh Filter tool: Blender's filter for a drag left or right."""
    obj = _mesh_filter_check(kind)
    xs = [float(x) for x in xs]
    if len(xs) < 2:
        raise Refusal("Drag left or right.")
    with _view_override():
        _preview_drop()
    with counted(), _view_override():
        obj = bpy.context.view_layer.objects.active
        result = _mesh_filter_drag(kind, strength, xs,
                                   keep=lambda: _undo._operator('undo_push', message="Mesh Filter"))
    if 'FINISHED' not in result:
        raise Refusal("Blender's Mesh Filter changed nothing here.")
    _mirror(obj)
    return state()


def cloth_filters():
    """Cloth Filter's types, Force Axis and Orientation, each as
    [identifier, name] in Blender's order."""
    props = bpy.ops.sculpt.cloth_filter.get_rna_type().properties
    return {name: [[item.identifier, item.name] for item in props[name].enum_items]
            for name in ('type', 'force_axis', 'orientation')}


def _cloth_filter_check(kind):
    obj = _require_sculpt_mode("Cloth Filter")
    if not patched():
        raise Refusal("Cloth Filter is a drag Blender only follows with a mouse, "
                      "and this Blender has no way to run it from the app.")
    if kind not in [k for k, _ in cloth_filters()['type']]:
        raise Refusal("Cloth Filter has no type " + repr(kind) + ".")
    return obj


def _cloth_filter_run(kind, strength, placed, xs, axes='XYZ', orientation='LOCAL', mass=1.0,
                      damping=0.0, face_sets=False, collisions=False):
    """Blender's Cloth Filter for a drag that began at `placed` (the region's
    pixels) and went through `xs`: one step of the simulation for each move
    after the first, at the strength the drag had reached by it, as the
    filter's modal makes them."""
    # As Mesh Filter's: the move that begins the drag makes no step.
    xs = [xs[0]] + list(xs[2:])
    history = _stroke_elements([(float(x), float(placed[1]), 1.0, 0.0) for x in xs])
    history[0]['mouse'] = (float(placed[0]), float(placed[1]))
    return bpy.ops.sculpt.cloth_filter(
        'EXEC_DEFAULT', type=kind, strength=min(max(float(strength), -10.0), 10.0),
        force_axis={axis for axis in 'XYZ' if axis in axes}, orientation=orientation,
        cloth_mass=float(mass), cloth_damping=float(damping),
        use_face_sets=bool(face_sets), use_collisions=bool(collisions), event_history=history)


def cloth_filter_preview(kind, strength, start, xs, camera, view, **options):
    """Cloth Filter shown while its drag is down: the simulation run again
    from the start through every x the pointer has been at (it cannot be
    picked up where a call left it), in place of the one shown before."""
    obj = _cloth_filter_check(kind)
    xs = [float(x) for x in xs]
    if len(xs) < 2:
        raise Refusal("Drag left or right.")
    override, space, region = _aimed("Cloth Filter", start, camera, view)
    with override:
        placed = to_region(start, aim(space, space.region_3d, region, camera, view))
        preview = _preview_for(obj, ('cloth_filter', kind, float(strength), repr(sorted(options.items()))))
        began = time.perf_counter()
        if preview['steps']:
            obj = _preview_back(preview)
        result = _cloth_filter_run(kind, strength, placed, xs, **options)
        if 'FINISHED' in result:
            _preview_keep(preview, "Cloth Filter")
        _mirror(obj, final=False)
        preview['ms'] = round((time.perf_counter() - began) * 1000, 2)
    return dict(ms=preview['ms'], pushed=bool(preview['steps']), pivot=None)


def cloth_filter_drag(kind, strength, start, xs, camera, view, **options):
    """The Cloth Filter tool: Blender's filter for a drag left or right that
    began at `start` (the 3D View's point)."""
    obj = _cloth_filter_check(kind)
    xs = [float(x) for x in xs]
    if len(xs) < 2:
        raise Refusal("Drag left or right.")
    with _view_override():
        _preview_drop()
    override, space, region = _aimed("Cloth Filter", start, camera, view)
    with counted(), override:
        obj = bpy.context.view_layer.objects.active
        placed = to_region(start, aim(space, space.region_3d, region, camera, view))
        result = _cloth_filter_run(kind, strength, placed, xs, **options)
    if 'FINISHED' not in result:
        raise Refusal("Blender's Cloth Filter changed nothing here.")
    _mirror(obj)
    return state()


def color_filters():
    """Color Filter's types, as [identifier, name] in Blender's order."""
    prop = bpy.ops.sculpt.color_filter.get_rna_type().properties['type']
    return [[item.identifier, item.name] for item in prop.enum_items]


def _color_filter_check(kind):
    obj = _require_sculpt_mode("Color Filter")
    if kind not in [k for k, _ in color_filters()]:
        raise Refusal("Color Filter has no type " + repr(kind) + ".")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Color Filter does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    if active_multires(obj) is not None:
        raise Refusal("Color Filter does not work on a Multires level.")
    return obj


def _color_filter_run(obj, kind, strength, fill):
    from mathutils import Color
    linear = list(Color([min(max(float(c), 0.0), 1.0) for c in fill][:3]).from_srgb_to_scene_linear())
    if not obj.data.color_attributes:
        # As a first Paint stroke does: Blender's own colour attribute.
        obj.data.color_attributes.new('Color', 'FLOAT_COLOR', 'POINT')
    return bpy.ops.sculpt.color_filter('EXEC_DEFAULT', type=kind,
                                       strength=min(max(float(strength), -10.0), 10.0), fill_color=linear)


def color_filter(kind, strength, fill=(1.0, 1.0, 1.0), drag=None):
    """The Color Filter tool (`sculpt.color_filter`). `drag`: how far right
    the drag went, in the 3D View's points — the strength is the tool's by a
    thousandth of each, as Blender's drag makes it; without it the Strength
    outright, as Blender's click with Fill. `fill`: Fill's colour, as a
    picker shows it."""
    obj = _color_filter_check(kind)
    if drag is not None:
        strength = float(strength) * float(drag) * FILTER_DRAG
    with _view_override():
        _preview_drop()
    with counted(), _view_override():
        obj = bpy.context.view_layer.objects.active
        result = _color_filter_run(obj, kind, strength, fill)
    if 'FINISHED' not in result:
        raise Refusal("Blender's Color Filter changed nothing here.")
    _mirror(obj)
    return state()


def color_filter_preview(kind, strength, fill, drag):
    """Color Filter shown while its drag is down: the filter at the strength
    the drag has reached, in place of the one shown before."""
    obj = _color_filter_check(kind)
    with _view_override():
        preview = _preview_for(obj, ('color_filter', kind, float(strength)))
        began = time.perf_counter()
        if preview['steps']:
            obj = _preview_back(preview)
        result = _color_filter_run(obj, kind, float(strength) * float(drag) * FILTER_DRAG, fill)
        if 'FINISHED' in result:
            _preview_keep(preview, "Color Filter")
        _mirror(obj, final=False)
        preview['ms'] = round((time.perf_counter() - began) * 1000, 2)
    return dict(ms=preview['ms'], pushed=bool(preview['steps']), pivot=None)


def _aimed(what, point, camera, view):
    """The 3D View aimed as the app's, and `point` in its region."""
    window, area, region = _knife.view3d(what)
    space = area.spaces.active
    override = bpy.context.temp_override(window=window, area=area, region=region)
    return override, space, region


class aimed_view:
    """`with aimed_view(what, camera, view):` — Blender's 3D View aimed as the
    one on screen, and the context inside it: for the operators that work
    along the view (Grease Pencil's Reproject Strokes ▸ View, Outline ▸ View)."""

    def __init__(self, what, camera, view):
        self.what, self.camera, self.view = what, camera, view

    def __enter__(self):
        window, area, region = _knife.view3d(self.what)
        space = area.spaces.active
        aim(space, space.region_3d, region, self.camera, self.view)
        self.override = bpy.context.temp_override(window=window, area=area, region=region)
        return self.override.__enter__()

    def __exit__(self, *exc):
        return self.override.__exit__(*exc)


FACE_SET_EDIT_MODES = ('GROW', 'SHRINK', 'DELETE_GEOMETRY', 'FAIR_POSITIONS', 'FAIR_TANGENCY')


def face_set_edit(point, camera, view, mode='GROW', strength=1.0, modify_hidden=False):
    """The Edit Face Set tool: Blender's `sculpt.face_set_edit` on the face
    set under `point` (the 3D View's point, as a stroke's)."""
    obj = _require_sculpt_mode("Edit Face Set")
    if mode not in FACE_SET_EDIT_MODES:
        raise Refusal("Edit Face Set has no mode " + repr(mode) + ".")
    _require_face_sets(obj)
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Edit Face Set does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    if active_multires(obj) is not None and mode != 'GROW' and mode != 'SHRINK':
        raise Refusal("This Edit Face Set mode does not work on a Multires level.")
    mesh = obj.data
    attribute = mesh.attributes.get('.sculpt_face_set')
    if attribute is None:
        raise Refusal("This mesh has no face sets yet. Make some first: Face Sets \u25b8 Initialize Face Sets.")
    override, space, region = _aimed("Edit Face Set", point, camera, view)
    with counted(), override:
        mapped = aim(space, space.region_3d, region, camera, view)
        placed = to_region(point, mapped)
        location = _surface_location(obj, region, space.region_3d, placed)
        if location is None:
            raise Refusal("Tap a face set on the mesh.")
        from mathutils.bvhtree import BVHTree
        tree = BVHTree.FromPolygons([v.co for v in mesh.vertices], [p.vertices[:] for p in mesh.polygons])
        _, _, index, _ = tree.find_nearest(location)
        if index is None:
            raise Refusal("Tap a face set on the mesh.")
        face_set = attribute.data[index].value
        result = bpy.ops.sculpt.face_set_edit('EXEC_DEFAULT', active_face_set=face_set, mode=mode,
                                              strength=float(strength), modify_hidden=bool(modify_hidden))
    if 'FINISHED' not in result:
        raise Refusal("Blender's Edit Face Set changed nothing here.")
    _mirror(obj)
    return state()


def mask_by_color(point, camera, view, threshold=0.35, contiguous=False, invert=False, preserve=False):
    """The Mask by Color tool: Blender's `sculpt.mask_by_color` at `point`."""
    obj = _require_sculpt_mode("Mask by Color")
    if not obj.data.color_attributes:
        raise Refusal("Mask by Color reads the mesh's colors, and this mesh has none. Paint some first.")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal("Mask by Color does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    override, space, region = _aimed("Mask by Color", point, camera, view)
    with counted(), override:
        mapped = aim(space, space.region_3d, region, camera, view)
        placed = to_region(point, mapped)
        if _surface_location(obj, region, space.region_3d, placed) is None:
            raise Refusal("Tap a color on the mesh.")
        _ensure_mask_layer(obj)
        result = bpy.ops.sculpt.mask_by_color(
            'EXEC_DEFAULT', location=(int(round(placed[0])), int(round(placed[1]))),
            threshold=float(threshold), contiguous=bool(contiguous), invert=bool(invert),
            preserve_previous_mask=bool(preserve))
    if 'FINISHED' not in result:
        raise Refusal("Blender's Mask by Color changed nothing here.")
    _mirror(obj)
    return state()


TRANSFORMS = ('MOVE', 'ROTATE', 'SCALE')
PIVOTS = ('ORIGIN', 'UNMASKED', 'BORDER')


def _pivot_world(obj, pivot):
    """Where `sculpt.set_pivot_position` puts the pivot: the object's origin,
    or the middle of the unmasked vertices or of the mask's border."""
    import numpy
    mesh = obj.data
    if pivot == 'ORIGIN':
        return obj.matrix_world.translation.copy()
    count = len(mesh.vertices)
    co = numpy.empty(count * 3, dtype=numpy.float32)
    mesh.vertices.foreach_get('co', co)
    co = co.reshape(count, 3)
    mask = mesh.attributes.get('.sculpt_mask')
    if mask is not None and len(mask.data) == count:
        values = numpy.empty(count, dtype=numpy.float32)
        mask.data.foreach_get('value', values)
        keep = (values < 0.5) if pivot == 'UNMASKED' else (numpy.abs(values - 0.5) < 0.3)
        if keep.any():
            co = co[keep]
    centre = co.mean(axis=0) if len(co) else (0.0, 0.0, 0.0)
    return obj.matrix_world @ Vector([float(c) for c in centre])


def _transform_check(kind, pivot):
    what = kind.title()
    obj = _require_sculpt_mode(what)
    if kind not in TRANSFORMS:
        raise Refusal("There is no " + what + " tool.")
    if pivot is not None and pivot not in PIVOTS:
        raise Refusal("The pivot is ORIGIN, UNMASKED or BORDER, not " + repr(pivot) + ".")
    if obj.use_dynamic_topology_sculpting:
        raise Refusal(what + " does not work under Dynamic Topology. Turn Dynamic Topology off first.")
    if active_multires(obj) is not None:
        raise Refusal(what + " does not work on a Multires level.")
    return what, obj


def _anchor_step(what):
    """A Sculpt step under a drag, for its undos to land on.

    A drag is shown by making it, taking it back and making it again, and the
    pivot is found the same way (`_blender_pivot`). An Undo that lands on a
    step that is not a Sculpt step reads the scene back from memory, and
    Blender builds the sculpt session again: measured in desktop 5.2.1, the
    pivot Set Pivot had put at (2, 0, 0) was back at the origin after one
    such undo, and a Move whose step the history had not yet finished was
    gone with it. So when the step below is not a Sculpt step, a Move by
    nothing is pushed first — a Sculpt step that changes nothing — and
    joined to the history's step below, as a stroke's anchor dab is
    (`_anchor`, `_place_anchor`)."""
    if _below_is_sculpt_step() is not False:
        return False
    mark = _undo.mark()
    result = bpy.ops.transform.translate('EXEC_DEFAULT', value=(0.0, 0.0, 0.0), orient_type='GLOBAL')
    if 'FINISHED' not in result:
        return False
    _undo._operator('undo_push', message=what)
    if mark is not None and _undo.pushed_since(mark) == 1:
        _undo.join_current(1)
    return True


def pivot_now():
    """Blender's sculpt pivot in world space, read from it, or None where it
    cannot be: the app's Blender has an operator that puts the 3D cursor on
    the pivot (`sculpt.pivot_to_cursor`, bpy_ios_sculpt.patch), and the cursor
    is put back."""
    try:
        bpy.ops.sculpt.pivot_to_cursor.get_rna_type()
    except Exception:
        return None
    cursor = bpy.context.scene.cursor
    kept = cursor.location.copy()
    try:
        if 'FINISHED' not in bpy.ops.sculpt.pivot_to_cursor():
            return None
        return cursor.location.copy()
    except RuntimeError:
        return None
    finally:
        cursor.location = kept


def _blender_pivot(obj, what):
    """Blender's own sculpt pivot, in world space. It starts at the object's
    origin, goes where Move takes it and where Sculpt ▸ Set Pivot puts it,
    and comes back with an undo (`SculptSession::pivot_pos`) — and Python is
    not shown it. So it is found: the mesh is scaled by two about it, a
    vertex seen before and after says where it is, and the scale is taken
    back."""
    import numpy
    _require_undo_stack()
    _anchor_step(what)
    read = pivot_now()
    if read is not None:
        return read
    mesh = bpy.context.view_layer.objects.active.data
    count = len(mesh.vertices)
    if not count:
        raise Refusal(what + " has no vertices to move.")
    values = numpy.zeros(count, dtype=numpy.float32)
    layer = mesh.attributes.get('.sculpt_mask')
    if layer is not None and len(layer.data) == count:
        layer.data.foreach_get('value', values)
    masked = float(values.min())
    if masked > 0.999:
        raise Refusal(what + " moves what is not masked, and everything is.")
    mirrored = [axis for axis, on in enumerate((mesh.use_mirror_x, mesh.use_mirror_y,
                                                mesh.use_mirror_z)) if on]
    least = numpy.flatnonzero(values <= masked + 1e-6)
    index = int(least[0])
    if mirrored:
        # Not a vertex on a mirror plane: Blender holds those to the plane.
        mesh.update()
        co = numpy.empty(count * 3, dtype=numpy.float32)
        mesh.vertices.foreach_get('co', co)
        off = numpy.abs(co.reshape(count, 3)[least][:, mirrored]).min(axis=1)
        index = int(least[int(off.argmax())])
    def seen(run):
        """Where the vertex is before and after `run`, which is taken back."""
        target = bpy.context.view_layer.objects.active
        target.data.update()
        before = target.data.vertices[index].co.copy()
        mark = _undo.mark()
        if 'FINISHED' not in run():
            raise Refusal("Blender's " + what + " changed nothing here.")
        target = bpy.context.view_layer.objects.active
        target.data.update()
        after = target.data.vertices[index].co.copy()
        _undo._operator('undo_push', message=what)
        if _undo.pushed_since(mark) != 1:
            raise Refusal("Blender's undo could not take the pivot's measure back.")
        _undo_last()
        return before, after

    before, after = seen(lambda: bpy.ops.transform.resize('EXEC_DEFAULT', value=(2.0, 2.0, 2.0),
                                                          orient_type='GLOBAL'))
    local = before - (after - before) / (1.0 - masked)
    obj = bpy.context.view_layer.objects.active
    if mirrored:
        # Under Symmetry Blender transforms each side about the pivot
        # mirrored onto it, so the scale found the copy on the vertex's side.
        # A move tells the sides apart: the pivot's own side goes the way
        # asked, the others its mirror image.
        nudge = obj.matrix_world.to_3x3() @ Vector((0.01, 0.01, 0.01))
        before, after = seen(lambda: bpy.ops.transform.translate('EXEC_DEFAULT', value=tuple(nudge),
                                                                 orient_type='GLOBAL'))
        obj = bpy.context.view_layer.objects.active
        for axis in mirrored:
            if (after - before)[axis] < 0.0:
                local[axis] = -local[axis]
    return obj.matrix_world @ local


def _transform_apply(kind, what, region, rv3d, a, b, centre, pivot, value=None):
    """Blender's transform for a drag from `a` to `b` (the region's pixels)
    about `centre`. Move follows the drag in the view's plane at the pivot's
    depth; Rotate turns about the view's axis by the angle the drag sweeps
    around the pivot; Scale by how far it moves from the pivot."""
    from bpy_extras import view3d_utils
    if pivot is not None:
        bpy.ops.sculpt.set_pivot_position('EXEC_DEFAULT', mode=pivot)
    if value is not None:
        # A handle of the gizmo: the move, the turn or the factors it worked
        # out, in world space. `axes`: the gizmo's own, a row each.
        if kind == 'MOVE':
            return bpy.ops.transform.translate('EXEC_DEFAULT', value=tuple(value['vector']), orient_type='GLOBAL')
        if kind == 'ROTATE':
            matrix = Vector(value['axis']).normalized().to_track_quat('Z', 'Y').to_matrix()
            return bpy.ops.transform.rotate('EXEC_DEFAULT', value=-float(value['angle']), orient_axis='Z',
                                            orient_type='GLOBAL', orient_matrix=matrix,
                                            orient_matrix_type='GLOBAL', center_override=tuple(centre))
        from mathutils import Matrix
        return bpy.ops.transform.resize('EXEC_DEFAULT', value=tuple(value['factors']), orient_type='GLOBAL',
                                        orient_matrix=Matrix(value['axes']).transposed(),
                                        orient_matrix_type='GLOBAL', center_override=tuple(centre))
    if kind == 'MOVE':
        delta = (view3d_utils.region_2d_to_location_3d(region, rv3d, b, centre)
                 - view3d_utils.region_2d_to_location_3d(region, rv3d, a, centre))
        if delta.length < 1e-7:
            raise Refusal("Drag to move.")
        return bpy.ops.transform.translate('EXEC_DEFAULT', value=tuple(delta), orient_type='GLOBAL')
    on_screen = view3d_utils.location_3d_to_region_2d(region, rv3d, centre)
    if on_screen is None:
        raise Refusal(what + " needs its pivot in view.")
    ra, rb = a - on_screen, b - on_screen
    if ra.length < 4.0 or rb.length < 1.0:
        raise Refusal("Start the drag away from the pivot.")
    if kind == 'ROTATE':
        angle = math.atan2(rb.y, rb.x) - math.atan2(ra.y, ra.x)
        angle = (angle + math.pi) % (2 * math.pi) - math.pi
        axis = rv3d.view_rotation @ Vector((0.0, 0.0, 1.0))
        matrix = axis.to_track_quat('Z', 'Y').to_matrix()
        return bpy.ops.transform.rotate('EXEC_DEFAULT', value=-angle, orient_axis='Z',
                                        orient_type='GLOBAL', orient_matrix=matrix,
                                        orient_matrix_type='GLOBAL', center_override=tuple(centre))
    factor = max(rb.length / ra.length, 1e-3)
    return bpy.ops.transform.resize('EXEC_DEFAULT', value=(factor, factor, factor),
                                    orient_type='GLOBAL', center_override=tuple(centre))


# The drag being shown as it is made (`transform_preview`, `filter_preview`):
# the object, what is dragged, and how many of Blender's steps stand on the
# stack for what is shown.
_preview = None


def _preview_valid(preview):
    return not preview['steps'] or _undo.pushed_since(preview['mark']) == preview['steps']


def _preview_back(preview):
    """Takes back what the preview shows; the object, as the undo left it."""
    while preview['steps']:
        _undo_last()
        preview['steps'] -= 1
    return bpy.data.objects.get(preview['object'])


def _preview_drop():
    """Takes the shown drag back: the mesh as it was before it."""
    global _preview
    preview, _preview = _preview, None
    if preview is None or not preview['steps']:
        return None
    obj = bpy.data.objects.get(preview['object'])
    if obj is None or obj.mode != 'SCULPT' or not _preview_valid(preview):
        return None
    return _preview_back(preview)


def _preview_for(obj, key):
    """This drag's preview, started if it is another's or the history moved
    under it (then there is nothing of it to take back)."""
    global _preview
    preview = _preview
    if preview is not None and (preview['object'] != obj.name or preview['key'] != key
                                or not _preview_valid(preview)):
        preview = _preview = None
    if preview is None:
        _require_undo_stack()
        _anchor_step(key[0].replace('_', ' ').title())
        preview = _preview = dict(object=obj.name, key=key, steps=0, mark=_undo.mark(), ms=0.0)
    return preview


def _preview_keep(preview, what):
    """What an operator just made, as a step the next preview or the drag's
    end takes back. Run from here, a sculpt operator leaves its step
    unfinished (`_blenderkit_undo._push_own`), and this push finishes it."""
    _undo._operator('undo_push', message=what)
    preview['steps'] += 1
    if not _preview_valid(preview):
        preview['steps'] -= 1


def transform_preview(kind, start, end, camera, view, pivot=None, value=None):
    """Move, Rotate or Scale shown while the drag is still down, as Blender
    shows its own: the transform so far, made in place of the one shown
    before it. `preview_end` takes it back, and `transform` makes the one
    that stays. Returns where the pivot is in the 3D View's points."""
    what, obj = _transform_check(kind, pivot)
    from bpy_extras import view3d_utils
    override, space, region = _aimed(what, start, camera, view)
    with override:
        mapped = aim(space, space.region_3d, region, camera, view)
        rv3d = space.region_3d
        a, b = Vector(to_region(start, mapped)), Vector(to_region(end, mapped))
        preview = _preview_for(obj, ('transform', kind, pivot))
        began = time.perf_counter()
        if preview['steps']:
            obj = _preview_back(preview)
        if 'centre' not in preview:
            preview['centre'] = _pivot_world(obj, pivot) if pivot is not None else _blender_pivot(obj, what)
            obj = bpy.context.view_layer.objects.active
        centre = preview['centre']
        try:
            result = _transform_apply(kind, what, region, rv3d, a, b, centre, pivot, value)
        except Refusal:
            # Back over the start: the mesh as it was, shown.
            _mirror(obj, final=False)
            raise
        if 'FINISHED' in result:
            _preview_keep(preview, what)
        _mirror(obj, final=False)
        preview['ms'] = round((time.perf_counter() - began) * 1000, 2)
        on_screen = view3d_utils.location_3d_to_region_2d(region, rv3d, centre)
        scale, W, H, w, h = mapped
        point = None
        if on_screen is not None:
            point = [w / 2.0 + (on_screen.x - W / 2.0) / scale, h / 2.0 - (on_screen.y - H / 2.0) / scale]
    return dict(pivot=point, ms=preview['ms'], pushed=bool(preview['steps']))


def preview_end(show=False):
    """Ends the shown drag, the mesh back as it was before it. `show`: the
    viewport gets the mesh back too (a drag given up, with nothing made to
    follow)."""
    with _view_override():
        obj = _preview_drop()
        if show and obj is not None:
            _mirror(obj)
    return dict(dropped=obj is not None)


transform_preview_end = preview_end


def transform(kind, start, end, camera, view, pivot=None, value=None):
    """The toolbar's Move, Rotate and Scale in Sculpt Mode, by a drag from
    `start` to `end` (the 3D View's points): Blender's transform of the
    unmasked vertices about the sculpt pivot. Move follows the drag in the
    view's plane; Rotate turns about the view's axis by the angle the drag
    sweeps around the pivot; Scale by how far it moves from the pivot.
    `pivot`: None for Blender's pivot where it stands, as Blender's tools
    use it; or ORIGIN, UNMASKED or BORDER to set it there first."""
    what, obj = _transform_check(kind, pivot)
    override, space, region = _aimed(what, start, camera, view)
    with override:
        # Before the step is counted: taking the shown drag back and finding
        # the pivot push steps of their own and take them back.
        shown = _preview
        _preview_drop()
        obj = bpy.context.view_layer.objects.active
        if pivot is not None:
            centre = _pivot_world(obj, pivot)
        elif shown is not None and shown['object'] == obj.name and 'centre' in shown \
                and shown['key'] == ('transform', kind, pivot):
            # The pivot the drag was shown about, measured as it began.
            centre = shown['centre']
        else:
            centre = _blender_pivot(obj, what)
    with counted(), override:
        obj = bpy.context.view_layer.objects.active
        mapped = aim(space, space.region_3d, region, camera, view)
        rv3d = space.region_3d
        a, b = Vector(to_region(start, mapped)), Vector(to_region(end, mapped))
        result = _transform_apply(kind, what, region, rv3d, a, b, centre, pivot, value)
    if 'FINISHED' not in result:
        raise Refusal("Blender's " + what + " changed nothing here.")
    _mirror(obj)
    return state()


def set_symmetry(axis, on):
    """Symmetry ▸ Mirror X, Y or Z: the mesh's own, as Blender's header
    buttons write it."""
    obj = _require_sculpt_mode("Symmetry")
    if axis not in ('x', 'y', 'z'):
        raise Refusal("Symmetry is on X, Y or Z.")
    setattr(obj.data, 'use_mirror_' + axis, bool(on))
    return settings()


# The brush's settings the Brush panel writes: name -> (owner, kind).
BRUSH_SETTINGS = {
    'direction': 'enum', 'auto_smooth_factor': 'float', 'hardness': 'float',
    'normal_radius_factor': 'float', 'use_frontface': 'bool', 'use_accumulate': 'bool',
    'spacing': 'int', 'stroke_method': 'enum', 'curve_distance_falloff_preset': 'enum',
    'use_automasking_topology': 'bool', 'use_automasking_face_sets': 'bool',
    'use_automasking_boundary_edges': 'bool', 'plane_offset': 'float', 'normal_weight': 'float',
}


def _enum_items(owner, name):
    prop = owner.bl_rna.properties[name]
    return [[item.identifier, item.name] for item in prop.enum_items]


def settings():
    """What the Brush and Symmetry panels show, as Blender holds it. A setting
    the brush does not use is left out, by whether Blender would draw it."""
    obj = bpy.context.view_layer.objects.active
    brush = _brush()
    report = dict(brush=brush.name if brush is not None else None, values={}, choices={})
    if obj is not None and obj.type == 'MESH':
        report['symmetry'] = [bool(obj.data.use_mirror_x), bool(obj.data.use_mirror_y),
                              bool(obj.data.use_mirror_z)]
    if brush is None:
        return report
    capabilities = getattr(brush, 'sculpt_brush_capabilities', None)
    hidden = set()
    if capabilities is not None:
        if not getattr(capabilities, 'has_auto_smooth', True):
            hidden.add('auto_smooth_factor')
        if not getattr(capabilities, 'has_direction', True):
            hidden.add('direction')
        if not getattr(capabilities, 'has_accumulate', True):
            hidden.add('use_accumulate')
        if not getattr(capabilities, 'has_normal_weight', True):
            hidden.add('normal_weight')
        if not getattr(capabilities, 'has_plane_offset', True):
            hidden.add('plane_offset')
    for name, kind in BRUSH_SETTINGS.items():
        if name in hidden or not hasattr(brush, name):
            continue
        value = getattr(brush, name)
        if kind == 'float':
            prop = brush.bl_rna.properties[name]
            report['values'][name] = [round(float(value), 4), float(prop.soft_min), float(prop.soft_max)]
        elif kind == 'int':
            prop = brush.bl_rna.properties[name]
            report['values'][name] = [int(value), float(prop.soft_min), float(prop.soft_max)]
        elif kind == 'bool':
            report['values'][name] = bool(value)
        else:
            items = _settable_items(brush, name, _enum_items(brush, name))
            if len(items) < 2:
                # Nothing to choose: Grab's Direction is DEFAULT and nothing
                # else, and Blender draws no + and - for it. The header drew
                # them from the property's whole list, and - answered
                # "enum SUBTRACT not found in ('DEFAULT')" (the user's
                # picture, 2026-12-03).
                continue
            report['values'][name] = value
            report['choices'][name] = items
    report['filters'] = mesh_filters()
    report['colorFilters'] = color_filters()
    report['clothFilters'] = cloth_filters()
    report['patched'] = patched()
    return report


def _settable_items(brush, name, items):
    """The items of an enum setting this brush takes. The property lists
    every item any brush has; which of them one brush takes is decided as it
    is set (Direction's items depend on the brush's type), so each is tried
    and the value put back."""
    key = (getattr(brush, 'sculpt_brush_type', ''), name, len(items))
    if key in _SETTABLE:
        return [item for item in items if (item[0] if isinstance(item, (list, tuple)) else item) in _SETTABLE[key]]
    kept = getattr(brush, name)
    valid = []
    for item in items:
        identifier = item[0] if isinstance(item, (list, tuple)) else item
        try:
            setattr(brush, name, identifier)
            valid.append(item)
        except (TypeError, ValueError, AttributeError):
            pass
    try:
        setattr(brush, name, kept)
    except (TypeError, ValueError, AttributeError):
        pass
    _SETTABLE[key] = {item[0] if isinstance(item, (list, tuple)) else item for item in valid}
    return valid


# What `_settable_items` found, by brush type and setting: asked once.
_SETTABLE = {}


def set_brush(name, value):
    """One of the brush's settings, written as the Brush panel writes it."""
    _require_sculpt_mode("Brush")
    brush = _brush()
    if brush is None:
        raise Refusal("There is no brush to set.")
    if name not in BRUSH_SETTINGS or not hasattr(brush, name):
        raise Refusal("The brush has no setting " + repr(name) + ".")
    kind = BRUSH_SETTINGS[name]
    if kind == 'float':
        value = float(value)
    elif kind == 'int':
        value = int(round(float(value)))
    elif kind == 'bool':
        value = bool(value)
    elif value not in [k for k, _ in _enum_items(brush, name)]:
        raise Refusal(repr(value) + " is not one of this setting's choices.")
    try:
        setattr(brush, name, value)
    except TypeError:
        raise Refusal(brush.name + " does not take " + repr(value) + " for this setting.") from None
    return settings()
