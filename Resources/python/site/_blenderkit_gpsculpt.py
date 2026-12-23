"""Blender's own Sculpt Mode for Grease Pencil, stroked from the app's 3D View.

A Grease Pencil object's Sculpt Mode (`SCULPT_GREASE_PENCIL`) moves, smooths,
thickens and fades the points of strokes already drawn. Everything here is
Blender's: `object.mode_set` into the mode, its Essentials brushes (Smooth,
Thickness, Strength, Randomize, Grab, Pull, Twist, Pinch, Clone, from
`essentials_brushes-gp_sculpt.blend`), and each stroke its own operator,
`grease_pencil.sculpt_paint`, fed the finger's points in the borrowed 3D View
aimed at the app's camera (`_blenderkit_sculpt.aim`), as mesh sculpting and
Weight Paint are.

Measured in the app's own bpy:

  * Desktop Blender's `grease_pencil.sculpt_paint` has no `exec`: called from
    Python it answers PASS_THROUGH and moves nothing. The app's bpy gives it
    one (blender_ios/bpy_ios_sculpt.patch), with the hidden `open` property
    the paint operators have: 1 adds the call's elements to a stroke that
    stays open, 2 ends it. A finger's stroke arrives in pieces, and Grab,
    Twist and Clone keep what they found where the stroke began, so the
    pieces must be one stroke. Without that property a stroke is refused in
    words (`_can_stroke`).

  * The operator fails its poll outside the 3D View override and without a
    brush tool in the view (`WM_toolsystem_active_tool_is_brush`).

  * Every element is one dab, so the spacing is done here (`_space`), as for
    the mesh brushes: the brush's radius times its Spacing over 50.

The stroke answers in the shape a mesh sculpt stroke does (`begin`, `chunk`,
`end`), so the 3D View's stroke input drives all three kinds the same way.
"""

import json
import math
import time

import bpy

import _blenderkit_knife as _knife
import _blenderkit_sculpt as _sculpt
import _blenderkit_undo as _undo

MODE = 'SCULPT_GREASE_PENCIL'
WHAT = "Grease Pencil Sculpt"
ESSENTIALS_FILE = 'essentials_brushes-gp_sculpt.blend'
ASSET_PREFIX = 'brushes/' + ESSENTIALS_FILE + '/Brush/'
# Blender's asset shelf order for these brushes (its catalogs), not the
# alphabet: the ones that move points, then the ones that change them.
ORDER = ('Smooth', 'Thickness', 'Strength', 'Randomize', 'Grab', 'Pull', 'Twist', 'Pinch', 'Clone')

Refusal = RuntimeError

_stroke = None
_names = None
_strokes = None


def _is_real_blender():
    return hasattr(bpy.ops.mesh.primitive_cube_add, 'get_rna_type')


def _active():
    return bpy.context.view_layer.objects.active


def _paint():
    """The mode's Paint settings, fetched afresh (an undo replaces them)."""
    return bpy.context.scene.tool_settings.gpencil_sculpt_paint


def _brush():
    paint = _paint()
    return paint.brush if paint is not None else None


def _owner(what):
    """Where Blender reads `what` (size, strength): the mode's unified
    settings while their Unified switch is on, the brush's own otherwise."""
    paint = _paint()
    ups = getattr(paint, 'unified_paint_settings', None)
    if ups is not None and getattr(ups, 'use_unified_' + what, False):
        return ups
    return paint.brush


def _refuse_during_stroke(what):
    if _stroke is not None:
        raise Refusal(what + " waits until the stroke in progress has ended.")


def _can_stroke():
    """Whether this Blender's `grease_pencil.sculpt_paint` can be called with
    a stroke (the app's bpy: the hidden `open` property)."""
    global _strokes
    if _strokes is None:
        try:
            _strokes = 'open' in bpy.ops.grease_pencil.sculpt_paint.get_rna_type().properties
        except Exception:                           # noqa: BLE001 - no operator is the answer
            _strokes = False
    return _strokes


# --------------------------------------------------------------------------
# The mode

def enter():
    """Into Sculpt Mode on the active Grease Pencil object."""
    _refuse_during_stroke("Sculpt Mode")
    obj = _active()
    if obj is None or obj.type != 'GREASEPENCIL':
        raise Refusal("Sculpt Mode here is for a Grease Pencil object.")
    if not obj.visible_get():
        raise Refusal(obj.name + " is hidden. Show it to sculpt it.")
    result = bpy.ops.object.mode_set(mode=MODE)
    obj = _active()
    if 'FINISHED' not in result or obj is None or obj.mode != MODE:
        raise Refusal("Blender would not take the object into Sculpt Mode.")
    return MODE


def leave():
    _refuse_during_stroke("Object Mode")
    obj = _active()
    if obj is not None and obj.mode == MODE:
        bpy.ops.object.mode_set(mode='OBJECT')
    return 'OBJECT'


# --------------------------------------------------------------------------
# The brushes

def essentials_path():
    import os
    try:
        folder = bpy.utils.system_resource('DATAFILES', path='assets/brushes')
    except Exception:                               # noqa: BLE001 - no library is the answer
        return ''
    path = os.path.join(folder, ESSENTIALS_FILE) if folder else ''
    return path if path and os.path.isfile(path) else ''


def brushes():
    """The Essentials Grease Pencil sculpt brushes, in the asset shelf's
    order; [] without the library."""
    global _names
    if _names is None:
        path = essentials_path()
        if not path:
            return []
        with bpy.data.libraries.load(path, assets_only=True) as (source, _):
            found = list(source.brushes)
        _names = [n for n in ORDER if n in found] + sorted(n for n in found if n not in ORDER)
    return list(_names)


def _give_tool(what):
    """The 3D View's tool for the mode, which `brush.asset_activate` and the
    stroke's poll need (`_blenderkit_context.give_brush_tool`)."""
    import _blenderkit_context
    try:
        _blenderkit_context.give_brush_tool(what)
    except RuntimeError as error:
        raise Refusal(str(error)) from None


def _view_override():
    window, area, region = _knife.view3d(WHAT)
    return bpy.context.temp_override(window=window, area=area, region=region)


def _require_mode(what):
    if not _is_real_blender():
        raise Refusal(what + " runs in Blender, and the simulator's stand-in does not have it.")
    obj = _active()
    if obj is None or obj.type != 'GREASEPENCIL' or obj.mode != MODE:
        raise Refusal(what + " works in a Grease Pencil object's Sculpt Mode.")
    return obj


def activate(name):
    """Makes an Essentials brush the mode's brush, as the asset shelf does."""
    _require_mode("Picking a brush")
    if name not in brushes():
        if not essentials_path():
            raise Refusal("Blender's Essentials brushes for Grease Pencil sculpting are not in this "
                          "build, so there is no " + name + " brush to pick.")
        raise Refusal("There is no Essentials Grease Pencil sculpt brush called " + repr(name) + ".")
    _refuse_during_stroke("Picking a brush")
    if not _knife.on_main_thread():
        raise Refusal("Picking a brush works through Blender's 3D View, which exists on the main "
                      "thread only.")
    with _view_override():
        _give_tool("Picking a brush")
        result = bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',
                                              relative_asset_identifier=ASSET_PREFIX + name)
    brush = _brush()
    if 'FINISHED' not in result or brush is None or brush.name != name:
        raise Refusal("Blender could not load the " + name + " brush.")
    return name


def set_size(value):
    """Blender's Size: the brush's diameter in the region's pixels."""
    _require_mode("Size")
    _refuse_during_stroke("Size")
    owner = _owner('size')
    if owner is None:
        raise Refusal("There is no brush to set the Size of.")
    owner.size = max(1, int(round(value)))
    return owner.size


def set_strength(value):
    _require_mode("Strength")
    _refuse_during_stroke("Strength")
    owner = _owner('strength')
    if owner is None:
        raise Refusal("There is no brush to set the Strength of.")
    owner.strength = float(value)
    return owner.strength


_OPTIONS = ('use_edit_position', 'use_edit_strength', 'use_edit_thickness', 'use_edit_uv')


def set_option(key, value):
    """One of the brush's own switches: Direction (ADD or SUBTRACT, where
    the brush has it), the pressure toggles, and Affect ▸ Position, Strength,
    Thickness and UV (`gpencil_settings.use_edit_*`)."""
    _require_mode("The brush")
    _refuse_during_stroke("The brush")
    brush = _brush()
    if brush is None:
        raise Refusal("There is no brush to set.")
    if key == 'direction':
        brush.direction = str(value)
    elif key in ('use_pressure_strength', 'use_pressure_size'):
        setattr(brush, key, bool(value))
    elif key in _OPTIONS and brush.gpencil_settings is not None:
        setattr(brush.gpencil_settings, key, bool(value))
    else:
        raise Refusal("The app does not set a brush's " + str(key) + ".")
    return True


def _directions(brush):
    """The Direction choices the brush takes, as Blender's header lists them."""
    try:
        return [[item.identifier, item.name] for item in brush.bl_rna.properties['direction'].enum_items]
    except (AttributeError, KeyError):
        return []


def state():
    """What the Sculpt Mode header shows, as Blender holds it (a dict)."""
    real = _is_real_blender()
    obj = _active()
    sculpting = real and obj is not None and obj.type == 'GREASEPENCIL' and obj.mode == MODE
    report = dict(real=real, sculpting=bool(sculpting), object=obj.name if obj is not None else None,
                  can_stroke=bool(real and _can_stroke()))
    if not sculpting:
        return report
    report['brushes'] = brushes()
    brush = _brush()
    report['brush'] = brush.name if brush is not None else None
    try:
        _, _, region = _knife.view3d(WHAT)
        report['region'] = [region.width, region.height]
    except RuntimeError:
        report['region'] = None
    if brush is not None:
        kind = getattr(brush, 'gpencil_sculpt_brush_type', None)
        settings = brush.gpencil_settings
        report.update(brush_type=kind, size=int(_owner('size').size),
                      strength=round(float(_owner('strength').strength), 4),
                      use_pressure_strength=bool(brush.use_pressure_strength),
                      direction=str(brush.direction),
                      # Blender shows Direction for the brushes that have two
                      # ways to go: Thickness, Strength, Pinch and Twist.
                      directions=_directions(brush) if kind in ('THICKNESS', 'STRENGTH', 'PINCH', 'TWIST') else [])
        if settings is not None and kind in ('SMOOTH', 'RANDOMIZE'):
            report['affect'] = {key: bool(getattr(settings, key, False)) for key in _OPTIONS}
    return report


# --------------------------------------------------------------------------
# A stroke

def _require(name):
    if not _is_real_blender():
        raise Refusal("Blender's Grease Pencil brushes run in Blender, and the simulator's stand-in "
                      "does not have them.")
    if not _knife.on_main_thread():
        raise Refusal(WHAT + " aims Blender's 3D View, which exists on the main thread only.")
    obj = _active()
    if obj is None:
        raise Refusal("Sculpting needs an object. Select a Grease Pencil object first.")
    if obj.name != name:
        raise Refusal("Sculpting works on the active object, and " + name + " is not it.")
    if obj.type != 'GREASEPENCIL' or obj.mode != MODE:
        raise Refusal(obj.name + " is not a Grease Pencil object in Sculpt Mode.")
    if not obj.visible_get():
        raise Refusal(obj.name + " is hidden. Show it to sculpt it.")
    import _blenderkit_gpencil
    if not any(_blenderkit_gpencil.is_editable(layer) for layer in obj.data.layers):
        raise Refusal("No editable Grease Pencil layer")
    if _brush() is None:
        raise Refusal("There is no Grease Pencil sculpt brush. Pick one in the Brush menu."
                      if essentials_path() else
                      "There is no Grease Pencil sculpt brush: Blender's Essentials brushes are not "
                      "in this build.")
    if not _can_stroke():
        raise Refusal("This build's Blender can only sculpt Grease Pencil from a mouse, so the "
                      "brush cannot run here.")
    _knife.require_gpu_context(WHAT)
    steps = _undo.blender_steps()
    if not steps and not (steps is None and bpy.ops.ed.undo.poll()):
        context = bpy.context
        if context.window is None or context.screen is None:
            raise Refusal(WHAT + " needs Blender's undo, which this thread has no window for.")
        if 'FINISHED' not in bpy.ops.ed.undo_push(message=WHAT):
            raise Refusal("Blender's undo could not be started, and a stroke needs it.")
    return obj


def _ensure_brush_tool(window, area, region):
    with bpy.context.temp_override(window=window, area=area, region=region):
        if bpy.ops.grease_pencil.sculpt_paint.poll():
            return
        _give_tool(WHAT)
        if not bpy.ops.grease_pencil.sculpt_paint.poll():
            bpy.ops.wm.tool_set_by_id(name='builtin.brush', space_type='VIEW_3D')


def begin(name, camera, view, mode='NORMAL'):
    """Starts a stroke on `name` with the app's camera and 3D View size, as
    `_blenderkit_sculpt.begin` takes them. `mode`: NORMAL, INVERT (Blender's
    Ctrl) or SMOOTH (its Shift)."""
    global _stroke
    if mode not in ('NORMAL', 'INVERT', 'SMOOTH'):
        raise Refusal("A stroke is NORMAL, INVERT or SMOOTH, not " + repr(mode) + ".")
    orphan = _stroke['mark'] if _stroke is not None else None
    if _stroke is not None:
        _close(_stroke)
    _stroke = None
    obj = _require(name)
    brush = _brush()
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    _ensure_brush_tool(window, area, region)
    with bpy.context.temp_override(window=window, area=area, region=region):
        mapped = _sculpt.aim(space, space.region_3d, region, camera, view)
        if not bpy.ops.grease_pencil.sculpt_paint.poll():
            raise Refusal("Blender's Grease Pencil brush cannot run on " + obj.name + " here.")
    _stroke = dict(object=obj.name, stroke_mode=mode, camera=dict(camera), view=tuple(view),
                   brush=brush.name, held=brush.name, mapped=mapped,
                   started=False, last=None, loads=getattr(_undo, '_loads', 0),
                   mark=orphan if orphan is not None else _undo.mark(), pushed=0, chunks=0, total=0,
                   timings=[])
    return dict(strategy='open', brush=brush.name, scale=mapped[0], region=[mapped[1], mapped[2]])


def _keys(stroke_mode):
    """The operator's two properties for a stroke's mode: Ctrl is its `mode`,
    Shift its `brush_toggle` — as `mode`, SMOOTH is no value of the enum, and
    Blender refused the stroke with a TypeError (desktop 5.2.1)."""
    return dict(mode='INVERT' if stroke_mode == 'INVERT' else 'NORMAL',
                brush_toggle='SMOOTH' if stroke_mode == 'SMOOTH' else 'None')


def _elements(dabs, start):
    known = {p.identifier for p in bpy.types.OperatorStrokeElement.bl_rna.properties}
    size = float(_owner('size').size)
    elements = []
    for i, (x, y, pressure, when) in enumerate(dabs):
        element = dict(name='', location=(0.0, 0.0, 0.0), mouse=(x, y), mouse_event=(x, y),
                       pressure=pressure, size=size, time=when, is_start=start and i == 0,
                       x_tilt=0.0, y_tilt=0.0)
        elements.append({k: v for k, v in element.items() if k in known})
    return elements


def _space(stroke, points):
    """The dabs Blender's modal stroke would add for `points`, continuing the
    stroke so far (`paint_space_stroke`): the brush's radius times its Spacing
    over 50 apart for a Space stroke, one per point otherwise. The brush is
    the one in hand, as Blender's modal stroke reads it at every event: the
    Smooth brush once Shift's stroke has begun."""
    dabs = []
    brush = _brush()
    spaced = brush.stroke_method in ('SPACE', 'LINE')
    radius = max(1.0, _owner('size').size / 2.0)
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
        placed = False
        while True:
            step = max(1.0, radius * brush.spacing / 50.0)
            if remaining < step:
                break
            x, y = x + ux * step, y + uy * step
            t = 1.0 - (remaining - step) / length
            pressure = last[2] + (point[2] - last[2]) * t
            when = last[3] + (point[3] - last[3]) * t
            dabs.append((x, y, pressure, when))
            remaining -= step
            placed = True
        if placed:
            stroke['last'] = (x, y, pressure, when)
    return dabs


def _check_between_chunks(stroke):
    if not _knife.on_main_thread():
        raise Refusal("Sculpting aims Blender's 3D View, which exists on the main thread only.")
    obj = _active()
    if obj is None or obj.name != stroke['object'] or obj.mode != MODE:
        raise Refusal("The stroke's object left Sculpt Mode part way through.")
    # Shift's stroke has Blender's Smooth brush in hand until it ends.
    brush = _brush()
    if brush is None or brush.name != stroke['held']:
        raise Refusal("The brush changed part way through the stroke.")
    if getattr(_undo, '_loads', 0) != stroke['loads']:
        raise Refusal("A file was loaded part way through the stroke.")
    return obj


def _mirror(obj):
    import _blenderkit_gpencil
    _blenderkit_gpencil.push(obj)


def chunk(points):
    """Streams the stroke's next points to Blender and mirrors what it made.
    `points`: (x, y) or (x, y, pressure, seconds) in the app's 3D View points."""
    stroke = _stroke
    if stroke is None:
        raise Refusal("There is no stroke to continue.")
    started = time.perf_counter()
    obj = _check_between_chunks(stroke)
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    converted = []
    for point in points:
        x, y = _sculpt.to_region(point, stroke['mapped'])
        pressure = float(point[2]) if len(point) > 2 else 1.0
        when = float(point[3]) if len(point) > 3 else time.perf_counter()
        converted.append((x, y, pressure, when))
    result = dict(dabs=0, applied=False, strategy='open')
    dabs = _space(stroke, converted)
    if dabs:
        with bpy.context.temp_override(window=window, area=area, region=region):
            _sculpt.aim(space, space.region_3d, region, stroke['camera'], stroke['view'])
            ran = time.perf_counter()
            answer = bpy.ops.grease_pencil.sculpt_paint(
                'EXEC_DEFAULT', False, stroke=_elements(dabs, not stroke['started']),
                open=1, **_keys(stroke['stroke_mode']))
            result['run_ms'] = round((time.perf_counter() - ran) * 1000, 2)
        result['dabs'] = len(dabs)
        stroke['total'] += len(dabs)
        if 'FINISHED' in answer:
            stroke['started'] = True
            stroke['held'] = getattr(_brush(), 'name', None)
            result['applied'] = True
    stroked = time.perf_counter()
    if result['applied']:
        stroke['chunks'] += 1
        _mirror(bpy.data.objects[stroke['object']])
    finished = time.perf_counter()
    result['stroke_ms'] = round((stroked - started) * 1000, 2)
    result['mirror_ms'] = round((finished - stroked) * 1000, 2)
    stroke['timings'].append((result['dabs'], result['stroke_ms'], result['mirror_ms']))
    return result


def _close(stroke):
    """Ends the stroke Blender kept open, and pushes its one undo step.

    The operator is REGISTER and UNDO, not BLOCKING as the mesh strokes are:
    called with its undo on under the borrowed 3D View, Blender would open its
    redo panel there when it finishes, which has no interface to open in
    (`_blenderkit_context`'s guard refuses the call for that). So it is ended
    without its undo and the step pushed here, the memfile step Blender's own
    push for this operator is, under its name."""
    if not stroke['started']:
        return
    stroke['started'] = False
    _undo.reserve(stroke['pushed'] + 2)
    try:
        window, area, region = _knife.view3d(WHAT)
        with bpy.context.temp_override(window=window, area=area, region=region):
            bpy.ops.grease_pencil.sculpt_paint('EXEC_DEFAULT', False, stroke=[], open=2,
                                               **_keys(stroke['stroke_mode']))
            bpy.ops.ed.undo_push(message=WHAT)
    except Exception as error:                      # noqa: BLE001 - the stroke's end must not raise
        import os
        os.write(2, ("[bk-gpsculpt] the open stroke's end: %r\n" % (error,)).encode())
        return
    stroke['pushed'] += 1


def end():
    """Ends the stroke: the history records it as the step Blender pushed."""
    global _stroke
    if _stroke is not None:
        _close(_stroke)
    stroke, _stroke = _stroke, None
    if stroke is None:
        return dict(pushed=0, counted=False, chunks=0, cuts=0, strategy='', dabs=0,
                    stroke_ms=[], mirror_ms=[])
    if stroke['mark'] is None:
        counted, pushed = False, stroke['pushed']
    else:
        counted = True
        pushed = _undo.pushed_since(stroke['mark'])
        if pushed is None:
            pushed, counted = stroke['pushed'], False
    _undo.note_pushed(pushed)
    obj = bpy.data.objects.get(stroke['object'])
    if obj is not None and stroke['chunks']:
        _mirror(obj)
    timings = stroke['timings']
    report = dict(pushed=pushed, counted=counted, chunks=stroke['chunks'], cuts=0, strategy='open',
                  dabs=stroke['total'], stroke_ms=[t[1] for t in timings],
                  mirror_ms=[t[2] for t in timings])
    if pushed:
        report['step'] = WHAT
    return report


def cancel():
    return end()


def state_json():
    return json.dumps(state())
