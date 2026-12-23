"""Blender's own Sculpt Mode for hair, stroked from the app's 3D View.

A Curves object's Sculpt Mode (`SCULPT_CURVES`) combs, cuts, lengthens and
plants strands. Everything here is Blender's: `object.mode_set` into the mode,
its Essentials brushes (Comb, Add, Density and the others, from
`essentials_brushes-curve_sculpt.blend`), the five tools of its toolbar, and
each stroke its own operator, `sculpt_curves.brush_stroke`, fed the finger's
points in the borrowed 3D View aimed at the app's camera
(`_blenderkit_sculpt.aim`), as mesh sculpting is.

  * Desktop Blender's operator has no `exec`: called from Python it answers
    PASS_THROUGH and moves nothing. The app's bpy gives it one
    (blender_ios/bpy_ios_sculpt.patch), with a hidden `open` property: 1 adds
    the call's elements to a stroke that stays open, 2 ends it. A finger's
    stroke arrives in pieces, and Comb, Slide and Density keep what they found
    where it began, so the pieces must be one stroke. Without that property a
    stroke is refused in words (`_can_stroke`).

  * Every element is one dab, so what Blender does between the mouse and the
    dabs is done here (`_dabs`): Input Samples, Stabilize Stroke, the spacing
    of Add and Density, Airbrush's timer, Line and the dash. Jitter is the
    operator's own.

  * The brushes measure on the hair as Blender last evaluated it, and all the
    dabs of one call on the same. A chunk is one call and then one evaluation,
    which is what it costs: Blender making every strand again through the
    modifiers. Desktop 5.2.1, Quick Fur on a sphere: at Medium (10,009 strands,
    120,108 points) 134 to 175 ms, of which Interpolate Hair Curves and Hair
    Curves Noise are nearly all; at Low (1,006 strands) 15 to 24 ms; without
    the modifiers 0.3 ms. Handing the strands to the 3D View is 5 ms of it at
    Medium.

The stroke answers in the shape a mesh sculpt stroke does (`begin`, `chunk`,
`end`), so the 3D View's stroke input drives them all the same way.
"""

import json
import math
import time

import bpy

import _blenderkit_knife as _knife
import _blenderkit_sculpt as _sculpt
import _blenderkit_undo as _undo

MODE = 'SCULPT_CURVES'
# What Blender calls a stroke, in its history and in `sculpt_curves.brush_stroke`.
WHAT = "Stroke Curves Sculpt"
ESSENTIALS_FILE = 'essentials_brushes-curve_sculpt.blend'
ASSET_PREFIX = 'brushes/' + ESSENTIALS_FILE + '/Brush/'

# Blender's asset shelf for these brushes: its catalogs under Curve Sculpt, and
# the brushes in each.
CATALOGS = (('Deform', ('Comb', 'Grow/Shrink', 'Pinch', 'Puff', 'Pull Tips', 'Slide', 'Smooth')),
            ('Density', ('Add', 'Delete', 'Density')),
            ('General', ('Select',)))
# The tools of the mode's toolbar, by `wm.tool_set_by_id`'s names.
TOOLS = ('builtin.brush', 'builtin_brush.selection_paint', 'builtin_brush.density', 'builtin_brush.add',
         'builtin_brush.delete')

# The brushes Blender spaces dabs for (`curves_sculpt_brush_uses_spacing`); the
# others make one for every move of the pointer.
SPACED_TYPES = ('ADD', 'DENSITY')
# The brushes that go two ways, whose Direction Blender shows.
TWO_WAY_TYPES = ('GROW_SHRINK', 'SELECTION_PAINT', 'PINCH')
# The brushes whose every dab does as much again wherever the pointer is by
# then, so how often the pointer is reported is how strong they are. A mouse
# reports about 125 times a second and the Pencil up to 240.
PER_EVENT_TYPES = ('SMOOTH', 'PINCH', 'PUFF', 'SELECTION_PAINT')
EVENT_SECONDS = 1.0 / 130.0
# How many dabs ahead of the stroke the hair's growth is counted, so that most
# chunks need no count.
AHEAD = 16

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
    return bpy.context.scene.tool_settings.curves_sculpt


def _brush():
    paint = _paint()
    return paint.brush if paint is not None else None


def _owner(what):
    """Where Blender reads `what` (size, strength, input_samples): the mode's
    unified settings while their Unified switch is on, as Size's is at first,
    the brush's own otherwise."""
    paint = _paint()
    ups = getattr(paint, 'unified_paint_settings', None)
    if ups is not None and getattr(ups, 'use_unified_' + what, False):
        return ups
    return paint.brush


def _refuse_during_stroke(what):
    if _stroke is not None:
        raise Refusal(what + " waits until the stroke in progress has ended.")


def _can_stroke():
    """Whether this Blender's `sculpt_curves.brush_stroke` can be called with a
    stroke (the app's bpy: the hidden `open` property)."""
    global _strokes
    if _strokes is None:
        try:
            _strokes = 'open' in bpy.ops.sculpt_curves.brush_stroke.get_rna_type().properties
        except Exception:                           # noqa: BLE001 - no operator is the answer
            _strokes = False
    return _strokes


def _budget_module():
    import _blenderkit_budget
    return _blenderkit_budget


def _shown_modifiers(obj):
    return any(modifier.show_viewport for modifier in obj.modifiers)


def _said(error):
    """Blender's reason for refusing an operator, as a sentence, without what
    Python puts round it."""
    text = str(error).strip().split("\n")[0]
    for lead in ("Error: ", ".poll() failed, ", ".poll() "):
        text = text.split(lead, 1)[-1]
    return text[:1].upper() + text[1:].rstrip(".") + "."


# --------------------------------------------------------------------------
# The mode

def _refuse_heavy(obj):
    """Sculpt Mode's way in, refused for hair too heavy for this device: every
    chunk of a stroke has Blender make all of its strands again, the modifiers'
    too, beside the ones on screen."""
    import _blenderkit_hair
    budget = _budget_module()
    _kept, curves, _mesh = _blenderkit_hair.curves_of(obj, bpy.context.evaluated_depsgraph_get())
    points = max(len(obj.data.points), len(curves.points) if curves is not None else 0)
    counted, lighter = "", "Sculpt hair with fewer points."
    if _shown_modifiers(obj):
        counted = " once its modifiers are counted"
        lighter = "Lower what its modifiers make first, such as Interpolate Hair Curves' Viewport Amount."
    if points > budget.BUDGET:
        raise Refusal("%s has %s hair points%s, and this app sculpts up to %s so it does not run out of memory. %s"
                      % (obj.name, format(points, ','), counted, format(budget.BUDGET, ','), lighter))
    free, need = budget.available_memory(), points * budget.HAIR_PEAK_BYTES_PER_POINT
    if free is not None and need > free:
        raise Refusal("%s has %s hair points%s, and sculpting them needs about %.1f GB of memory, where %.1f GB is "
                      "free. Close other apps, or %s"
                      % (obj.name, format(points, ','), counted, need / 1e9, free / 1e9,
                         lighter[0].lower() + lighter[1:]))


def enter():
    """Into Sculpt Mode on the active Curves object."""
    _refuse_during_stroke("Sculpt Mode")
    if not _is_real_blender():
        raise Refusal("Sculpt Mode for hair runs in Blender, and the simulator's stand-in does not have it.")
    obj = _active()
    if obj is None:
        raise Refusal("Sculpt Mode needs an object. Select a hair object first.")
    if obj.type != 'CURVES':
        raise Refusal("Sculpt Mode here is for a hair object, and " + obj.name + " is not one.")
    if obj.library is not None or obj.data.library is not None or not obj.data.is_editable:
        # Blender's words, for the data and for the object.
        name, kind = (obj.name, "object") if obj.library is not None else (obj.data.name, "curves")
        raise Refusal("The '%s' %s data-block is linked and not editable. Use File ▸ Append instead of Link to "
                      "bring in hair that can be sculpted." % (name, kind))
    if not obj.visible_get():
        raise Refusal(obj.name + " is hidden. Show it to sculpt it.")
    _refuse_heavy(obj)
    try:
        result = bpy.ops.object.mode_set(mode=MODE)
    except RuntimeError as error:
        raise Refusal(_said(error)) from None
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


def _require_mode(what):
    if not _is_real_blender():
        raise Refusal(what + " runs in Blender, and the simulator's stand-in does not have it.")
    obj = _active()
    if obj is None or obj.type != 'CURVES' or obj.mode != MODE:
        raise Refusal(what + " works in a hair object's Sculpt Mode.")
    return obj


def _view_override():
    window, area, region = _knife.view3d(WHAT)
    return bpy.context.temp_override(window=window, area=area, region=region)


# --------------------------------------------------------------------------
# The brushes and the tools

def essentials_path():
    import os
    try:
        folder = bpy.utils.system_resource('DATAFILES', path='assets/brushes')
    except Exception:                               # noqa: BLE001 - no library is the answer
        return ''
    path = os.path.join(folder, ESSENTIALS_FILE) if folder else ''
    return path if path and os.path.isfile(path) else ''


def brushes():
    """The Essentials hair brushes in the asset shelf's order, [name, catalog]
    each; [] without the library. One Blender has added since is filed under
    General."""
    global _names
    if _names is None:
        path = essentials_path()
        if not path:
            return []
        with bpy.data.libraries.load(path, assets_only=True) as (source, _):
            found = list(source.brushes)
        known = [(name, catalog) for catalog, names in CATALOGS for name in names]
        filed = {name for name, _ in known}
        _names = [[name, catalog] for name, catalog in known if name in found]
        _names += [[name, 'General'] for name in sorted(found) if name not in filed]
    return [list(row) for row in _names]


def _give_tool(what):
    """The 3D View's tool for the mode, which `brush.asset_activate` and a
    stroke need (`_blenderkit_context.give_brush_tool`)."""
    import _blenderkit_context
    try:
        _blenderkit_context.give_brush_tool(what)
    except RuntimeError as error:
        raise Refusal(str(error)) from None


def _view_tool():
    """The tool the mode has in the 3D View's workspace, None where Blender has
    made none."""
    try:
        window, _, _ = _knife.view3d(WHAT)
        return window.workspace.tools.from_space_view3d_mode(MODE, create=False)
    except (RuntimeError, AttributeError):
        return None


def _on_main_thread(what):
    if not _knife.on_main_thread():
        raise Refusal(what + " works through Blender's 3D View, which exists on the main thread only.")


def set_tool(name):
    """One of the toolbar's five tools, with the brush Blender keeps for it."""
    _require_mode("The tool")
    if name not in TOOLS:
        raise Refusal("The tools of a hair object's Sculpt Mode are " + ", ".join(TOOLS) + ", not "
                      + repr(name) + ".")
    _refuse_during_stroke("The tool")
    _on_main_thread("The tool")
    with _view_override():
        result = bpy.ops.wm.tool_set_by_id(name=name, space_type='VIEW_3D')
    if 'FINISHED' not in result:
        raise Refusal("Blender could not take the tool " + repr(name) + ".")
    return name


def activate(name):
    """Makes an Essentials brush the mode's brush, as the asset shelf does.
    Blender puts the tool of the brush's kind in hand with it: Add, Delete,
    Density and Select have their own, the others share the Brush tool."""
    _require_mode("Picking a brush")
    if name not in [row[0] for row in brushes()]:
        if not essentials_path():
            raise Refusal("Blender's Essentials brushes for hair are not in this build, so there is no "
                          + name + " brush to pick.")
        raise Refusal("There is no Essentials hair brush called " + repr(name) + ".")
    _refuse_during_stroke("Picking a brush")
    _on_main_thread("Picking a brush")
    with _view_override():
        _give_tool("Picking a brush")
        result = bpy.ops.brush.asset_activate(asset_library_type='ESSENTIALS',
                                              relative_asset_identifier=ASSET_PREFIX + name)
    brush = _brush()
    if 'FINISHED' not in result or brush is None or brush.name != name:
        raise Refusal("Blender could not load the " + name + " brush.")
    return name


def _brush_to_set(what):
    """The brush in hand, for a setting called `what`."""
    _require_mode(what)
    _refuse_during_stroke(what)
    brush = _brush()
    if brush is None:
        raise Refusal("There is no brush to set the " + what + " of. Pick one in the Brush menu.")
    return brush


def set_size(value):
    """Blender's Size: the brush's diameter in the region's pixels."""
    _brush_to_set("Size")
    owner = _owner('size')
    owner.size = max(1, int(round(value)))
    return owner.size


def scale_size(factor):
    """[ and ]: Blender's `brush.scale_size`."""
    _brush_to_set("Size")
    with _view_override():
        bpy.ops.brush.scale_size(scalar=float(factor))
    return _owner('size').size


def set_strength(value):
    _brush_to_set("Strength")
    owner = _owner('strength')
    owner.strength = float(value)
    return owner.strength


# What the header, the popovers and the Tool tab set, by where Blender keeps it:
# on the brush, on the mode's unified settings, or on the brush's
# `curves_sculpt_settings`.
_BRUSH_OPTIONS = ('use_pressure_size', 'use_pressure_strength', 'use_frontface')
_UNIFIED_OPTIONS = ('use_unified_size', 'use_unified_strength')
_SETTINGS_OPTIONS = ('use_uniform_scale', 'use_length_interpolate', 'use_radius_interpolate',
                     'use_shape_interpolate', 'use_point_count_interpolate')
_VALUES = ('add_amount', 'points_per_curve', 'curve_length', 'curve_radius', 'minimum_length',
           'minimum_distance', 'density_add_attempts')
_BRUSH_CHOICES = ('direction', 'falloff_shape', 'stroke_method')
_SETTINGS_CHOICES = ('density_mode',)


def _place(brush, key):
    """The owner of a setting, None for one that is not the app's to set or
    that this Blender does not have."""
    if key in _BRUSH_OPTIONS or key in _BRUSH_CHOICES:
        owner = brush
    elif key in _UNIFIED_OPTIONS:
        owner = getattr(_paint(), 'unified_paint_settings', None)
    elif key in _SETTINGS_OPTIONS or key in _VALUES or key in _SETTINGS_CHOICES:
        owner = brush.curves_sculpt_settings
    else:
        return None
    return owner if owner is not None and key in owner.bl_rna.properties else None


def _label(owner, key):
    return owner.bl_rna.properties[key].name


def _setting(key):
    brush = _brush_to_set("setting")
    owner = _place(brush, key)
    if owner is None:
        raise Refusal("The app does not set a hair brush's " + str(key) + ".")
    return owner


def set_option(key, value):
    """One of the brush's switches: its pressure toggles and Front Faces Only,
    the mode's Unified switches, and what a new strand takes from its
    neighbours (`curves_sculpt_settings.use_*_interpolate`)."""
    owner = _setting(key)
    setattr(owner, key, bool(value))
    return getattr(owner, key)


def set_value(key, value):
    """One of the brush's numbers (`curves_sculpt_settings`), held to the range
    Blender gives it."""
    owner = _setting(key)
    if key not in _VALUES:
        raise Refusal(_label(owner, key) + " is not a number.")
    rna = owner.bl_rna.properties[key]
    number = min(max(float(value), rna.hard_min), rna.hard_max)
    setattr(owner, key, int(round(number)) if rna.type == 'INT' else number)
    return getattr(owner, key)


def set_choice(key, identifier):
    """Direction, Falloff Shape, Density Mode or Stroke Method, by Blender's
    identifiers."""
    owner = _setting(key)
    if key not in _BRUSH_CHOICES and key not in _SETTINGS_CHOICES:
        raise Refusal(_label(owner, key) + " is not a choice.")
    try:
        setattr(owner, key, str(identifier))
    except TypeError:
        raise Refusal(repr(identifier) + " is not one of the choices of " + _label(owner, key) + " for this "
                      "brush.") from None
    return getattr(owner, key)


# --------------------------------------------------------------------------
# What Blender keeps on the hair (`Curves`)

def set_mirror(axis, on):
    """Mirror X, Y or Z."""
    data = _require_mode("Mirror").data
    _refuse_during_stroke("Mirror")
    axis = str(axis).lower()
    if axis not in ('x', 'y', 'z'):
        raise Refusal("Mirror is X, Y or Z, not " + repr(axis) + ".")
    setattr(data, 'use_mirror_' + axis, bool(on))
    return getattr(data, 'use_mirror_' + axis)


def set_collision(on):
    """Surface Collision: strands stay out of the surface."""
    data = _require_mode("Surface Collision").data
    _refuse_during_stroke("Surface Collision")
    data.use_sculpt_collision = bool(on)
    return data.use_sculpt_collision


def set_collision_distance(value):
    data = _require_mode("Distance").data
    _refuse_during_stroke("Distance")
    data.surface_collision_distance = max(float(value), 1e-6)
    return data.surface_collision_distance


def set_domain(identifier):
    """What a selection is made of: control points (POINT) or whole curves
    (CURVE). Blender's operator carries the selection over."""
    obj = _require_mode("Select Mode")
    _refuse_during_stroke("Select Mode")
    if identifier not in ('POINT', 'CURVE'):
        raise Refusal("Select Mode is POINT or CURVE, not " + repr(identifier) + ".")
    with _view_override():
        bpy.ops.curves.set_selection_domain(domain=identifier)
    _mirror(obj)
    return obj.data.selection_domain


# --------------------------------------------------------------------------
# The Select and Curves menus

# key -> (operator, the arguments Blender's menu gives it).
MENU = {
    'ALL': ('curves.select_all', dict(action='SELECT')),
    'NONE': ('curves.select_all', dict(action='DESELECT')),
    'INVERT': ('curves.select_all', dict(action='INVERT')),
    'RANDOM': ('sculpt_curves.select_random', {}),
    'ENDS': ('curves.select_ends', {}),
    'GROW': ('sculpt_curves.select_grow', {}),
    'SNAP_DEFORM': ('curves.snap_curves_to_surface', dict(attach_mode='DEFORM')),
    'SNAP_NEAREST': ('curves.snap_curves_to_surface', dict(attach_mode='NEAREST')),
    'PARTICLES': ('curves.convert_to_particle_system', {}),
}
# The rows that work on the surface the hair grows on.
_SURFACE_ROWS = ('SNAP_DEFORM', 'SNAP_NEAREST', 'PARTICLES')


def menu(key):
    """One row of the mode's Select or Curves menu: Blender's operator with the
    arguments its menu gives it. What Blender would grey or refuse is said in
    its own words."""
    if key not in MENU:
        raise Refusal("There is no menu row " + repr(key) + ".")
    name, arguments = MENU[key]
    arguments = dict(arguments)
    module, function = name.split('.')
    operator = getattr(getattr(bpy.ops, module), function)
    if not _is_real_blender():
        raise Refusal("The menu runs in Blender, and the simulator's stand-in does not have it.")
    what = operator.get_rna_type().name
    obj = _require_mode(what)
    _refuse_during_stroke(what)
    if key in _SURFACE_ROWS and _surface(obj) is None:
        raise Refusal("Curves must have a mesh surface object set: choose one as Surface in the Data tab.")
    if key == 'ENDS' and obj.data.selection_domain != 'POINT':
        raise Refusal("Select Ends is only available in point selection mode: set Select Mode to Control Point.")
    if key not in ('ALL', 'NONE', 'INVERT') and not len(obj.data.curves):
        raise Refusal(obj.name + " has no hair yet. Plant some with the Add brush first.")
    if key == 'GROW':
        # Blender's own is a drag, whose length is how far the selection grows.
        if 'offset' not in operator.get_rna_type().properties:
            raise Refusal("This build's Blender can only grow a selection from a mouse.")
        some, every = _selected(obj.data)
        if every or not some:
            raise Refusal(("Everything is selected already" if every else "Nothing is selected to grow from")
                          + ", and Grow Selection needs some of the hair selected and some of it not.")
        arguments['distance'] = _grow_step(obj.data)
    context = dict()
    if key in _SURFACE_ROWS:
        # These work on the selected objects, among which the one sculpted need
        # not be.
        chosen = list(bpy.context.selected_objects)
        if obj not in chosen:
            context = dict(selected_objects=chosen + [obj], selected_editable_objects=chosen + [obj])
    window, area, region = _knife.view3d(what)
    try:
        with bpy.context.temp_override(window=window, area=area, region=region, **context):
            result = operator('EXEC_DEFAULT', **arguments)
    except RuntimeError as error:
        raise Refusal(_said(error)) from None
    if 'FINISHED' not in result:
        raise Refusal("Blender's " + what + " changed nothing here.")
    _mirror(obj)
    return state()


def _arrays(data):
    """(where each curve begins in the points and where the last one ends, the
    points' places) of hair with strands."""
    import numpy as np
    offsets = np.empty(len(data.curves) + 1, np.int32)
    data.curve_offset_data.foreach_get('value', offsets)
    places = np.empty(len(data.points) * 3, np.float32)
    data.position_data.foreach_get('vector', places)
    return offsets, places.reshape(-1, 3)


def _grow_step(data):
    """How far one Grow Selection reaches, in the hair's space: to the next
    control point along a strand, or for whole curves to the strands beside the
    selected ones."""
    import numpy as np
    offsets, places = _arrays(data)
    steps = np.linalg.norm(np.diff(places, axis=0), axis=1)
    inside = np.ones(len(steps), np.bool_)
    inside[offsets[1:-1] - 1] = False               # from one strand's tip to the next one's root
    along = float(np.median(steps[inside])) if inside.any() else 0.0
    if data.selection_domain != 'CURVE' or len(offsets) < 3:
        return along * 1.2
    roots = places[offsets[:-1]]
    some = np.linspace(0, len(roots) - 1, min(len(roots), 128)).astype(np.int64)
    beside = [np.partition(np.linalg.norm(roots - roots[i], axis=1), 1)[1] for i in some]
    return max(along * 1.2, float(np.mean(beside)) * 1.5)


def _selected(data):
    """(whether any of the hair is selected, whether all of it is). Without the
    attribute everything is, as Blender reads it."""
    layer = data.attributes.get('.selection')
    if layer is None or layer.data_type not in ('FLOAT', 'BOOLEAN'):
        return True, True
    import numpy as np
    picked = np.empty(len(layer.data), np.float32 if layer.data_type == 'FLOAT' else np.bool_)
    layer.data.foreach_get('value', picked)
    if not len(picked):
        return True, True
    return bool((picked > 0).any()), bool((picked > 0).all())


# --------------------------------------------------------------------------
# What the interface shows

def _surface(obj):
    """The mesh object the hair grows on, or None."""
    surface = obj.data.surface
    return surface if surface is not None and surface.type == 'MESH' else None


def _uv_map(mesh, name):
    """The UV map called `name` on a mesh, as Blender's brushes look it up (an
    attribute of two numbers a face corner), or None."""
    layer = mesh.attributes.get(name) if name else None
    if layer is None or layer.domain != 'CORNER' or layer.data_type != 'FLOAT2' or not len(layer.data):
        return None
    return layer


def _directions(brush):
    """[identifier, name] for each Direction of a brush that goes two ways."""
    if brush.curves_sculpt_brush_type not in TWO_WAY_TYPES:
        return []
    return [[key, bpy.types.UILayout.enum_item_name(brush, 'direction', key)] for key in ('ADD', 'SUBTRACT')]


def _finite(value):
    value = float(value)
    return round(value, 6) if math.isfinite(value) else 0.0


def state():
    """What the mode's header and toolbar show, as Blender holds it (a dict)."""
    real = _is_real_blender()
    obj = _active()
    sculpting = bool(real and obj is not None and obj.type == 'CURVES' and obj.mode == MODE)
    report = dict(real=real, sculpting=sculpting, object=obj.name if obj is not None else None,
                  can_stroke=bool(real and _can_stroke()))
    if not sculpting:
        return report
    data, surface = obj.data, _surface(obj)
    tool = _view_tool()
    report.update(brushes=brushes(), brush=None, brush_type=None,
                  tool=tool.idname if tool is not None else None,
                  mirror=[bool(data.use_mirror_x), bool(data.use_mirror_y), bool(data.use_mirror_z)],
                  collision=bool(data.use_sculpt_collision),
                  collision_distance=_finite(data.surface_collision_distance),
                  domain=data.selection_domain, surface=surface.name if surface is not None else '',
                  attached=surface is not None and _uv_map(surface.data, data.surface_uv_map) is not None)
    try:
        _, _, region = _knife.view3d(WHAT)
        report['region'] = [region.width, region.height]
    except RuntimeError:
        report['region'] = None
    brush = _brush()
    if brush is None:
        return report

    def held(keys, read):
        found = {}
        for key in keys:
            owner = _place(brush, key)
            if owner is not None:
                found[key] = read(getattr(owner, key))
        return found

    report.update(brush=brush.name, brush_type=brush.curves_sculpt_brush_type,
                  size=int(_owner('size').size), strength=round(float(_owner('strength').strength), 4),
                  options=held(_BRUSH_OPTIONS + _UNIFIED_OPTIONS + _SETTINGS_OPTIONS, bool),
                  values=held(_VALUES, _finite), choices=held(_BRUSH_CHOICES + _SETTINGS_CHOICES, str),
                  directions=_directions(brush))
    return report


def state_json():
    return json.dumps(state())


# --------------------------------------------------------------------------
# What a brush needs before its stroke

def _operation(brush, stroke_mode):
    """The kind of brush the stroke is made with: Shift smooths with any brush
    but Selection Paint, which it has add to what is selected."""
    kind = brush.curves_sculpt_brush_type
    return 'SMOOTH' if stroke_mode == 'SMOOTH' and kind != 'SELECTION_PAINT' else kind


def _planted(brush, kind, stroke_mode):
    """How many strands one dab may plant on one side of the mirror, 0 for a
    stroke that plants none. Density's Auto decides at the stroke's first dab
    whether it adds or removes, so it counts as adding."""
    settings = brush.curves_sculpt_settings
    if kind == 'ADD':
        return max(0, settings.add_amount)
    if kind == 'DENSITY':
        adds = {'AUTO': True, 'ADD': stroke_mode != 'INVERT', 'REMOVE': stroke_mode == 'INVERT'}
        return max(0, settings.density_add_attempts) if adds.get(settings.density_mode, True) else 0
    return 0


def _refuse_brush(obj, brush, kind, plants):
    """What Blender's brush would only warn about, or pass over in silence,
    said before the stroke in Blender's words with what to do. The evaluated
    surface is asked for its faces for every brush that reads it: Blender's
    Add, Density and Puff read a mesh that is not there without asking."""
    data = obj.data
    if kind == 'DENSITY' or kind in ('ADD', 'SLIDE', 'PUFF'):
        surface = _surface(obj)
        if surface is None:
            raise Refusal("Missing surface mesh: choose the mesh this hair grows on as Surface in the Data tab.")
        name = surface.name
        if not len(surface.data.polygons):
            raise Refusal("Original surface mesh is empty: %s has no faces, so give it some or choose another "
                          "Surface in the Data tab." % name)
        evaluated = surface.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
        if evaluated is None or not len(evaluated.polygons):
            raise Refusal("Evaluated surface mesh is empty: the modifiers of %s leave it no faces, so change them or "
                          "choose another Surface in the Data tab." % name)
        if plants or kind == 'SLIDE':
            uv_map = data.surface_uv_map
            if _uv_map(surface.data, uv_map) is None:
                raise Refusal("Missing UV map for attaching curves on original surface: give %s a UV map, then "
                              "choose it as UV Map in the Data tab." % name)
            if _uv_map(evaluated, uv_map) is None:
                raise Refusal("Missing UV map for attaching curves on evaluated surface: the modifiers of %s take "
                              "its UV map %s away, so change them or choose another UV Map in the Data tab."
                              % (name, uv_map))
    if plants or kind == 'ADD':
        return                                      # onto a bare surface as well as among other strands
    if not len(data.curves):
        raise Refusal(obj.name + " has no hair to sculpt yet. Plant some with the Add brush first.")
    if kind == 'SLIDE' and data.attributes.get('surface_uv_coordinate') is None:
        raise Refusal("Curves do not have surface attachment information: use Curves ▸ Snap to Nearest Surface "
                      "first.")
    if kind != 'SELECTION_PAINT' and not _selected(data)[0]:
        raise Refusal("Nothing is selected, and the %s brush works on the selected hair. Use Select ▸ All first."
                      % brush.name)


# --------------------------------------------------------------------------
# Growth

def _new_points(brush, data):
    """The points a strand planted now gets: the brush's own number, or with
    Point Count interpolated what the strands around it have."""
    settings = brush.curves_sculpt_settings
    points = max(2, settings.points_per_curve)
    if settings.use_point_count_interpolate:
        points = max(points, _longest(data))
    return points


def _longest(data):
    import _blenderkit_haircount
    return _blenderkit_haircount.longest_curve(data)


def _points_with(obj, strands, each):
    """The points Blender would evaluate `obj` to with `strands` more of `each`
    points, through the modifiers shown."""
    budget = _budget_module()
    now = len(obj.data.points) + strands * each
    if now > budget.BUDGET or not _shown_modifiers(obj):
        return now
    if each <= _longest(obj.data):
        return max(now, budget.stack_vertices(obj, base=(now, now, 0, 0), sculpt=False))
    # Interpolate Hair Curves gives a hair as many points as the strands around
    # it, and is counted by the longest there is, read off the data: so it is
    # counted on a copy that has the new ones.
    copy = obj.data.copy()
    try:
        copy.add_curves([each] * strands)
        return max(now, budget.counted(obj, 'data', copy).get(obj.name, now))
    finally:
        bpy.data.hair_curves.remove(copy)


def _fits(points):
    budget = _budget_module()
    free = budget.available_memory()
    return points <= budget.BUDGET and (free is None or points * budget.HAIR_PEAK_BYTES_PER_POINT <= free)


def _refuse_growth(stroke, obj, dabs):
    """Refuses, in words, a chunk of Add or Density that could take the hair
    past the point budget or the memory there is: Density with Distance Min at
    0 plants up to Count Max strands with every dab, without end. Counted as
    far as `AHEAD` dabs on when that fits, so that the next chunks need no
    count, and half as far each time it does not."""
    if not stroke['plants']:
        return
    if dabs <= stroke['room']:
        stroke['room'] -= dabs
        return
    budget, brush = _budget_module(), _brush()
    each = _new_points(brush, obj.data)
    long = each > _longest(obj.data)                # a copy is counted: no farther than it must be
    ahead = 0 if long else stroke['ahead']
    while True:
        count = int(_points_with(obj, stroke['plants'] * (dabs + ahead), each))
        if _fits(count):
            stroke['room'] = stroke['ahead'] = ahead
            return
        if not ahead:
            break
        ahead //= 2
    shown = _shown_modifiers(obj)
    instead = ("Raise its Distance Min, or lower its Count Max" if stroke['kind'] == 'DENSITY' else "Lower its Count")
    instead += " or Points in Curve Shape" + (", or what the modifiers make." if shown else ".")
    budget.refuse_count(obj, count, "The " + brush.name + " brush", instead,
                        " once its modifiers are counted" if shown else "")


# --------------------------------------------------------------------------
# From the finger's points to Blender's dabs

def _averaged(stroke, sample):
    """Blender's Input Samples: the stroke goes through the mean of the last so
    many places the pointer was at, pressure too."""
    count = stroke['input_samples']
    if count <= 1:
        return sample
    ring = stroke['samples']
    if len(ring) < count:
        ring.append(sample[:3])
    else:
        ring[stroke['sample_at']] = sample[:3]
    stroke['sample_at'] = (stroke['sample_at'] + 1) % count
    return tuple(sum(values) / len(ring) for values in zip(*ring)) + (sample[3],)


def _ticks(stroke, brush, points):
    """The samples of an Airbrush stroke: one where it is pressed, then one each
    tick of Blender's timer, every `rate` seconds, where the pointer is by
    then. Moving the pointer makes none, and holding it still goes on making
    them."""
    rate = max(float(brush.rate), 0.0001)
    found = []
    for point in points:
        at = stroke['air_at']
        if at is None:
            stroke['air_next'] = point[3] + rate
            found.append(_averaged(stroke, point))
        else:
            while stroke['air_next'] <= point[3]:
                found.append(_averaged(stroke, at[:3] + (stroke['air_next'],)))
                stroke['air_next'] += rate
            if point[:2] != at[:2]:
                _averaged(stroke, point)
        stroke['air_at'] = point
    return found


def _events(stroke, points):
    """The points a mouse would have reported, for the brushes whose strength is
    how often it does (`PER_EVENT_TYPES`)."""
    found = []
    for point in points:
        last = stroke['event_at']
        if last is None or point[3] - last >= EVENT_SECONDS:
            stroke['event_at'] = point[3]
            found.append(point)
    return found


def _step(brush, pressure, delta, length):
    """The distance to the next dab of a spaced stroke, in the region's pixels
    (`paint_space_stroke_spacing_variable`): the brush's radius times its
    Spacing over 50. With Size following the pressure it is the mean of the step
    at the last dab's size and at the next one's, `delta` being the pressure
    still to come over the `length` still to go."""
    spacing = brush.spacing
    if brush.stroke_method in ('SPACE', 'LINE') and brush.use_pressure_spacing:
        spacing = spacing * (1.5 - pressure)
    full = _owner('size').size / 2.0

    def at(size_factor):
        return max(1.0, max(1.0, full * size_factor) * spacing / 50.0)

    if not brush.use_pressure_size or length <= 0.0:
        return at(1.0)
    q = at(_sculpt._size_factor(brush, 1.0)) * delta / (2.0 * length)
    if q >= 1.0:
        return at(1.0)
    grown = pressure * (1.0 + q) / (1.0 - q)
    return 0.5 * (at(_sculpt._size_factor(brush, pressure)) + at(_sculpt._size_factor(brush, grown)))


def _to(stroke, brush, point):
    """The dabs of a spaced stroke from its last one towards `point`
    (`PaintStroke::space_stroke`)."""
    dabs = []
    while True:
        x, y, pressure, when = stroke['last']
        length = math.hypot(point[0] - x, point[1] - y)
        if length <= 0.0:
            return dabs
        delta = point[2] - pressure
        step = _step(brush, pressure, delta, length)
        if length < step:
            return dabs
        part = step / length
        stroke['last'] = (x + (point[0] - x) * part, y + (point[1] - y) * part, pressure + delta * part,
                          when + (point[3] - when) * part)
        dabs.append(stroke['last'])


def _dabs(stroke, points):
    """The dabs Blender's modal stroke would make for the pointer going through
    `points`, continuing the stroke so far (`PaintStroke::modal`). None for a
    Line, which is made when it ends (`_line`)."""
    brush = _brush()
    method = brush.stroke_method
    if method == 'LINE':
        for x, y, _pressure, when in points:
            if stroke['line'] is None:
                stroke['line'] = [(x, y, 1.0, when)] * 2
            stroke['line'][1] = (x, y, 1.0, when)
        return []
    spaced = method == 'SPACE' and brush.curves_sculpt_brush_type in SPACED_TYPES
    if method == 'AIRBRUSH':
        samples = _ticks(stroke, brush, points)
    else:
        if not spaced and stroke['kind'] in PER_EVENT_TYPES:
            points = _events(stroke, points)
        samples = [_averaged(stroke, point) for point in points]
    # Stabilize Stroke: the dabs trail the pointer, and there is none until it
    # is a radius away.
    smooth = brush.use_smooth_stroke
    radius, follow = brush.smooth_stroke_radius, brush.smooth_stroke_factor
    dabs = []
    for sample in samples:
        last = stroke['last']
        if last is None:
            stroke['last'] = sample
            if not smooth:
                dabs.append(sample)
            continue
        if smooth:
            if math.hypot(sample[0] - last[0], sample[1] - last[1]) < radius:
                continue
            sample = tuple(a + (b - a) * follow for a, b in zip(sample[:3], last[:3])) + (sample[3],)
        if spaced:
            dabs.extend(_to(stroke, brush, sample))
        elif method == 'AIRBRUSH' or sample[:2] != last[:2]:
            dabs.append(sample)
            stroke['last'] = sample
    return _fewer(stroke, brush, _dashed(stroke, brush, dabs))


def _dashed(stroke, brush, dabs):
    """Without the dabs Dash Ratio leaves out: of every Dash Length dabs, those
    past the ratio."""
    if brush.stroke_method not in ('SPACE', 'LINE') or brush.dash_ratio >= 1.0:
        return dabs
    kept = []
    for dab in dabs:
        if (stroke['counted'] % brush.dash_samples) / float(brush.dash_samples) <= brush.dash_ratio:
            kept.append(dab)
        stroke['counted'] += 1
    return kept


def _fewer(stroke, brush, dabs):
    """The dabs of a chunk one call should have. They are measured on the hair
    as it was before the call, so where a brush carries strands along, dabs
    close together leave them behind. Comb over a plane of points, its radius
    50 and a chunk 64 long: 32 dabs in a chunk came out 54 off what a dab a
    chunk each gives, 1 dab 39, 2 dabs 27. Pull Tips with chunks of 32: 30 off
    with all of them, 5 with 1. Slide moves strands from where they were when
    it began, so only the newest counts."""
    kind, before = stroke['kind'], stroke['sent']
    if kind not in ('SLIDE', 'COMB', 'SNAKE_HOOK') or not dabs:
        return dabs
    if before is None:
        # The dab where the stroke begins, which these three measure from.
        stroke['sent'] = dabs[0]
        return dabs[:1] + _fewer(stroke, brush, dabs[1:])
    if kind == 'SLIDE' or len(dabs) == 1:
        return dabs[-1:]
    along = []
    for dab in dabs:
        along.append((along[-1] if along else 0.0) + math.hypot(dab[0] - before[0], dab[1] - before[1]))
        before = dab
    radii = along[-1] / max(1.0, _owner('size').size / 2.0)
    count = (3 if radii <= 1.0 else 2) if kind == 'COMB' else max(1, math.ceil(radii / 2.0))
    if count >= len(dabs):
        return dabs
    kept, at = [], 0
    for n in range(1, count + 1):
        while at < len(dabs) - 1 and along[at] < along[-1] * n / count:
            at += 1
        if at not in kept:
            kept.append(at)
    return [dabs[at] for at in kept]


# --------------------------------------------------------------------------
# A stroke

def _require(name):
    if not _is_real_blender():
        raise Refusal("Blender's hair brushes run in Blender, and the simulator's stand-in does not have them.")
    if not _knife.on_main_thread():
        raise Refusal("Sculpting aims Blender's 3D View, which exists on the main thread only.")
    obj = _active()
    if obj is None:
        raise Refusal("Sculpting needs an object. Select a hair object first.")
    if obj.name != name:
        raise Refusal("Sculpting works on the active object, and " + name + " is not it.")
    if obj.type != 'CURVES' or obj.mode != MODE:
        raise Refusal(obj.name + " is not a hair object in Sculpt Mode.")
    if not obj.visible_get():
        raise Refusal(obj.name + " is hidden. Show it to sculpt it.")
    brush = _brush()
    if brush is None:
        raise Refusal("There is no hair brush. Pick one in the Brush menu." if essentials_path() else
                      "There is no hair brush: Blender's Essentials brushes are not in this build.")
    if not _can_stroke():
        raise Refusal("This build's Blender can only sculpt hair from a mouse, so the brush cannot run here.")
    if brush.stroke_method == 'CURVE':
        raise Refusal("The " + brush.name + " brush draws along a paint curve, which Blender edits "
                      "in a modal tool this app cannot run. Pick a Space or Dots stroke.")
    _knife.require_gpu_context("Sculpting")
    steps = _undo.blender_steps()
    if not steps and not (steps is None and bpy.ops.ed.undo.poll()):
        context = bpy.context
        if context.window is None or context.screen is None:
            raise Refusal("Sculpting needs Blender's undo, which this thread has no window for.")
        if 'FINISHED' not in bpy.ops.ed.undo_push(message=WHAT):
            raise Refusal("Blender's undo could not be started, and a stroke needs it.")
    return obj, brush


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
    obj, brush = _require(name)
    kind = _operation(brush, mode)
    plants = _planted(brush, kind, mode)
    _refuse_brush(obj, brush, kind, plants)
    data = obj.data
    sides = 2 ** sum((data.use_mirror_x, data.use_mirror_y, data.use_mirror_z))
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    with bpy.context.temp_override(window=window, area=area, region=region):
        if getattr(_view_tool(), 'use_brushes', False) is not True:
            _give_tool("Sculpting")
        mapped = _sculpt.aim(space, space.region_3d, region, camera, view)
    samples = getattr(_owner('input_samples'), 'input_samples', 1)
    stroke = dict(object=obj.name, stroke_mode=mode, kind=kind, plants=plants * sides, room=0, ahead=AHEAD,
                  camera=dict(camera), view=tuple(view), brush=brush.name, held=brush.name, mapped=mapped,
                  started=False, last=None, sent=None, line=None, event_at=None, air_at=None, air_next=0.0,
                  samples=[], sample_at=0, input_samples=min(max(int(samples), 1), 64), counted=0,
                  clock=0.0, loads=getattr(_undo, '_loads', 0),
                  mark=orphan if orphan is not None else _undo.mark(), pushed=0, chunks=0, total=0,
                  timings=[], strands=len(data.curves), mapped_well=False, barren=False, meshed=False)
    _refuse_growth(stroke, obj, 1)
    stroke['room'] += 1                             # the dab just counted is still to come
    _stroke = stroke
    return dict(strategy='open', brush=brush.name, scale=mapped[0], region=[mapped[1], mapped[2]])


def _keys(stroke_mode):
    """The operator's two properties for a stroke's mode: Ctrl is its `mode`,
    Shift its `brush_toggle`."""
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


def _check_between_chunks(stroke):
    if not _knife.on_main_thread():
        raise Refusal("Sculpting aims Blender's 3D View, which exists on the main thread only.")
    obj = _active()
    if obj is None or obj.name != stroke['object'] or obj.mode != MODE:
        raise Refusal("The stroke's object left Sculpt Mode part way through.")
    brush = _brush()
    if brush is None or brush.name != stroke['held']:
        raise Refusal("The brush changed part way through the stroke.")
    if getattr(_undo, '_loads', 0) != stroke['loads']:
        raise Refusal("A file was loaded part way through the stroke.")
    return obj


def _mirror(obj, stroke=None):
    """The object's strands to the 3D View, and the mesh its Geometry Nodes
    make of them (Curve to Mesh, Curve to Tube) where they make one: this is
    what has Blender evaluate the hair."""
    import _blenderkit_hair
    depsgraph = bpy.context.evaluated_depsgraph_get()
    try:
        import _blenderkit
        surface = _blenderkit_hair.mesh_of(obj, depsgraph)
        if surface is not None:
            _blenderkit.anim_mesh(obj.name, *surface)
        elif stroke is not None and stroke['meshed']:
            # The last of the strands it was made of is gone.
            from array import array
            _blenderkit.anim_mesh(obj.name, array('f', [0, 0, 0]).tobytes(), array('f', [0, 0, 1]).tobytes(), b'')
        if stroke is not None:
            stroke['meshed'] = surface is not None
    except (ImportError, ValueError):
        pass                                        # no 3D View, or the object is not on it yet
    _blenderkit_hair.push(obj, depsgraph)


def _run(stroke, dabs):
    """One call of Blender's stroke with `dabs`, which stays open. Its time in
    milliseconds."""
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    with bpy.context.temp_override(window=window, area=area, region=region):
        _sculpt.aim(space, space.region_3d, region, stroke['camera'], stroke['view'])
        started = time.perf_counter()
        answer = bpy.ops.sculpt_curves.brush_stroke(
            'EXEC_DEFAULT', False, stroke=_elements(dabs, not stroke['started']), open=1,
            **_keys(stroke['stroke_mode']))
        spent = (time.perf_counter() - started) * 1000
    if 'FINISHED' not in answer:
        raise Refusal("Blender's " + stroke['brush'] + " brush cannot run on " + stroke['object'] + " here.")
    stroke['started'] = True
    stroke['sent'] = dabs[-1]
    stroke['total'] += len(dabs)
    stroke['held'] = getattr(_brush(), 'name', None)
    return spent


def chunk(points):
    """Streams the stroke's next points to Blender and mirrors what it made.
    `points`: (x, y) or (x, y, pressure, seconds) in the app's 3D View points."""
    stroke = _stroke
    if stroke is None:
        raise Refusal("There is no stroke to continue.")
    started = time.perf_counter()
    obj = _check_between_chunks(stroke)
    converted = []
    for point in points:
        x, y = _sculpt.to_region(point, stroke['mapped'])
        pressure = float(point[2]) if len(point) > 2 else 1.0
        # Without a time, a mouse's next move.
        stroke['clock'] = float(point[3]) if len(point) > 3 else stroke['clock'] + EVENT_SECONDS
        converted.append((x, y, pressure, stroke['clock']))
    return _made(stroke, obj, _dabs(stroke, converted), started)


def _made(stroke, obj, dabs, started):
    """Has Blender make `dabs`, shows them, and says what that cost."""
    result = dict(dabs=0, applied=False, strategy='open')
    if dabs:
        _refuse_growth(stroke, obj, len(dabs))
        result.update(run_ms=round(_run(stroke, dabs), 2), dabs=len(dabs), applied=True)
    stroked = time.perf_counter()
    if dabs:
        stroke['chunks'] += 1
        _mirror(obj, stroke)
        _refuse_overlap(stroke, obj, dabs[-1])
    finished = time.perf_counter()
    result['stroke_ms'] = round((stroked - started) * 1000, 2)
    result['mirror_ms'] = round((finished - stroked) * 1000, 2)
    stroke['timings'].append((result['dabs'], result['stroke_ms'], result['mirror_ms']))
    return result


def _refuse_overlap(stroke, obj, dab):
    """Said where a stroke that plants has planted nothing though its dab is on
    the surface: a strand's place is its place on the UV map, and Blender leaves
    out one that is in several faces of the map ("Invalid UV map", a warning
    nobody sees from an operator called with its elements). A mesh's new UV map
    has every face on top of the others."""
    if not stroke['plants'] or stroke['mapped_well']:
        return
    if len(obj.data.curves) != stroke['strands']:
        stroke['mapped_well'] = True
        return
    surface, name = _surface(obj), obj.data.surface_uv_map
    overlaps = _overlaps(stroke, surface, name, dab) if surface is not None else None
    if overlaps is None:
        return                                      # beside the surface: asked again further on
    stroke['mapped_well'] = True                    # once is enough
    if overlaps:
        stroke['barren'] = True
        raise Refusal("Invalid UV map: UV islands must not overlap. Unwrap %s so that each face has a place of its "
                      "own on %s, as UV ▸ Smart UV Project in Edit Mode does." % (surface.name, name))


def _overlaps(stroke, surface, name, dab):
    """Whether the UV map gives the place on the surface under `dab` to another
    face too; None where the surface is not under it."""
    from bpy_extras import view3d_utils
    from mathutils.geometry import barycentric_transform
    import numpy as np
    window, area, region = _knife.view3d(WHAT)
    space = area.spaces.active
    with bpy.context.temp_override(window=window, area=area, region=region):
        _sculpt.aim(space, space.region_3d, region, stroke['camera'], stroke['view'])
        origin = view3d_utils.region_2d_to_origin_3d(region, space.region_3d, dab[:2])
        along = view3d_utils.region_2d_to_vector_3d(region, space.region_3d, dab[:2])
    evaluated = surface.evaluated_get(bpy.context.evaluated_depsgraph_get())
    into = evaluated.matrix_world.inverted_safe()
    hit, place, _normal, face = evaluated.ray_cast(into @ origin, (into.to_3x3() @ along).normalized())
    mesh = evaluated.data
    layer = _uv_map(mesh, name)
    if not hit or face < 0 or layer is None:
        return None
    mesh.calc_loop_triangles()
    count = len(mesh.loop_triangles)
    loops, faces = np.empty(count * 3, np.int32), np.empty(count, np.int32)
    mesh.loop_triangles.foreach_get('loops', loops)
    mesh.loop_triangles.foreach_get('polygon_index', faces)
    loops = loops.reshape(-1, 3)
    uvs = np.empty(len(layer.data) * 2, np.float32)
    layer.data.foreach_get('vector', uvs)
    corners = uvs.reshape(-1, 2)[loops].astype(np.float64)
    # Where the dab is on the map: in the triangle of the face it hit whose
    # plane place is inside it.
    at = None
    for index in np.nonzero(faces == face)[0]:
        ends = [mesh.vertices[mesh.loops[int(loop)].vertex_index].co for loop in loops[index]]
        flat = barycentric_transform(place, *ends, (0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0))
        if min(flat[0], flat[1], 1.0 - flat[0] - flat[1]) >= -1e-4:
            a, b, c = corners[index]
            at = a + (b - a) * flat[0] + (c - a) * flat[1]
            break
    if at is None:
        return None
    a, b, c = corners[:, 0], corners[:, 1], corners[:, 2]

    def side(p, q):
        return (q[:, 0] - p[:, 0]) * (at[1] - p[:, 1]) - (q[:, 1] - p[:, 1]) * (at[0] - p[:, 0])

    one, two, three = side(a, b), side(b, c), side(c, a)
    # Well inside, so that the faces sharing an edge with this one do not count.
    room = 1e-4 * np.abs((b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0]))
    inside = (((one > room) & (two > room) & (three > room))
              | ((one < -room) & (two < -room) & (three < -room))) & (room > 0)
    return len(np.unique(faces[inside])) > 1


def _line(stroke):
    """A Line stroke, made when it ends: a dab where it was pressed and spaced
    ones to where it was let go, whatever the brush."""
    first, last = stroke['line']
    stroke['line'] = None
    started = time.perf_counter()
    obj = _check_between_chunks(stroke)
    brush = _brush()
    stroke['last'] = first
    _made(stroke, obj, _dashed(stroke, brush, [first] + _to(stroke, brush, last)), started)


def _close(stroke):
    """Ends the stroke Blender kept open, and pushes its one undo step.

    The operator is REGISTER and UNDO: called with its undo on under the
    borrowed 3D View, Blender would open its redo panel there when it finishes,
    which has no interface to open in (`_blenderkit_context`'s guard refuses the
    call for that). So it is ended without its undo and the step pushed here,
    the memfile step Blender's own push for this operator is, under its name.
    A stroke refused with nothing made has nothing to undo."""
    if not stroke['started']:
        return
    stroke['started'] = False
    _undo.reserve(stroke['pushed'] + 2)
    try:
        window, area, region = _knife.view3d(WHAT)
        with bpy.context.temp_override(window=window, area=area, region=region):
            bpy.ops.sculpt_curves.brush_stroke('EXEC_DEFAULT', False, stroke=[], open=2,
                                               **_keys(stroke['stroke_mode']))
            if stroke['barren']:
                return
            bpy.ops.ed.undo_push(message=WHAT)
    except Exception as error:                      # noqa: BLE001 - the stroke's end must not raise
        import os
        os.write(2, ("[bk-curvesculpt] the open stroke's end: %r\n" % (error,)).encode())
        return
    stroke['pushed'] += 1


def _sharing(obj):
    """The other objects on screen that show the same hair (Alt D's copies)."""
    if obj.data.users < 2:
        return []
    return [other for other in bpy.context.view_layer.objects
            if other != obj and other.type == 'CURVES' and other.data == obj.data and other.visible_get()]


def end():
    """Ends the stroke: the history records it as the step Blender pushed."""
    global _stroke
    stroke, refused = _stroke, None
    if stroke is not None:
        if stroke['line'] is not None:
            try:
                _line(stroke)
            except RuntimeError as error:
                refused = str(error)
        _close(stroke)
    _stroke = None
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
        _mirror(obj, stroke)
        for other in _sharing(obj):
            _mirror(other)
    timings = stroke['timings']
    report = dict(pushed=pushed, counted=counted, chunks=stroke['chunks'], cuts=0, strategy='open',
                  dabs=stroke['total'], stroke_ms=[t[1] for t in timings],
                  mirror_ms=[t[2] for t in timings])
    if pushed:
        report['step'] = WHAT
    if refused is not None:
        report['refused'] = refused
    return report


def cancel():
    """A chunk was refused: what the stroke has made so far is kept."""
    if _stroke is not None:
        _stroke['line'] = None
    return end()
