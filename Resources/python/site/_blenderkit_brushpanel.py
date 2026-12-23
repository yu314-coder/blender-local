"""The brush's panels, as Blender draws them.

Blender's own panel code (bl_ui: VIEW3D_PT_tools_brush_settings and the
panels under it) is run against a layout that writes down what it is asked to
draw instead of drawing it. The rows the app shows for a brush are then the
rows Blender shows for that brush, in Blender's order, under Blender's labels,
greyed where Blender greys them: nothing here lists a brush's settings by hand.
It is done for mesh Sculpt Mode's brushes and for those of a hair object's.

`panels()` answers the list; `set_value()` writes one setting back, to the
same RNA property the row was drawn for.
"""

import inspect
import types

import bpy

# The panels of the Tool tab's Brush Settings in Sculpt Mode, in Blender's
# order: (key, class, title, parent key).
PANELS = (
    ('settings', 'VIEW3D_PT_tools_brush_settings', 'Brush Settings', None),
    ('advanced', 'VIEW3D_PT_tools_brush_settings_advanced', 'Advanced', 'settings'),
    ('color', 'VIEW3D_PT_tools_brush_color', 'Color Picker', 'settings'),
    ('texture', 'VIEW3D_PT_tools_brush_texture', 'Texture', 'settings'),
    ('stroke', 'VIEW3D_PT_tools_brush_stroke', 'Stroke', 'settings'),
    ('smooth_stroke', 'VIEW3D_PT_tools_brush_stroke_smooth_stroke', 'Stabilize Stroke', 'stroke'),
    ('falloff', 'VIEW3D_PT_tools_brush_falloff', 'Falloff', 'settings'),
    ('frontface', 'VIEW3D_PT_tools_brush_falloff_frontface', 'Front-Face Falloff', 'falloff'),
    ('normal', 'VIEW3D_PT_tools_brush_falloff_normal', 'Normal Falloff', 'falloff'),
)
# Those of a hair object's Sculpt Mode, and the popovers of its tool header.
CURVES_PANELS = (
    ('settings', 'VIEW3D_PT_tools_brush_settings', 'Brush Settings', None),
    ('stroke', 'VIEW3D_PT_tools_brush_stroke', 'Stroke', 'settings'),
    ('smooth_stroke', 'VIEW3D_PT_tools_brush_stroke_smooth_stroke', 'Stabilize Stroke', 'stroke'),
    ('falloff', 'VIEW3D_PT_tools_brush_falloff', 'Falloff', 'settings'),
    ('cursor', 'VIEW3D_PT_tools_brush_display', 'Cursor', 'settings'),
    ('symmetry', 'VIEW3D_PT_curves_sculpt_symmetry', 'Symmetry', None),
    ('curve_shape', 'VIEW3D_PT_curves_sculpt_add_shape', 'Curve Shape', None),
    ('curve_falloff', 'VIEW3D_PT_curves_sculpt_parameter_falloff', 'Curve Falloff', None),
    ('scaling', 'VIEW3D_PT_curves_sculpt_grow_shrink_scaling', 'Scaling', None),
)
# The popovers have no poll and a label nobody sees: the kinds of brush whose
# header has the button, whose words are the title above.
POPOVERS = {'curve_shape': ('ADD', 'DENSITY'), 'curve_falloff': ('COMB',), 'scaling': ('GROW_SHRINK',)}
# The falloff Blender draws inside its own brush cursor. The app's cursor is
# the circle alone, so what sets it is greyed.
CURSOR_OVERLAY = ('cursor_overlay_alpha', 'use_cursor_overlay', 'use_cursor_overlay_override')

# The presets under a brush's curve (`BKE_curvemap_reset`), falling from the
# brush's middle to its rim. Curves that rise have them the other way round.
CURVE_PRESETS = {
    'SMOOTH': ((0, 1), (0.12, 0.96), (0.25, 0.84), (0.42, 0.62), (0.58, 0.38), (0.75, 0.16), (0.88, 0.04), (1, 0)),
    'ROUND': ((0, 1), (0.5, 0.866), (0.6765, 0.7364), (0.8582, 0.5133), (0.967, 0.2547), (1, 0)),
    'ROOT': ((0, 1), (0.25, 0.866), (0.5, 0.707), (0.75, 0.5), (0.9375, 0.25), (1, 0)),
    'SHARP': ((0, 1), (0.25, 0.5625), (0.5, 0.25), (0.75, 0.0625), (1, 0)),
    'LINE': ((0, 1), (1, 0)),
    'MAX': ((0, 1), (1, 1)),
}
# The curves Blender draws with `use_negative_slope`: the brushes' falloff.
FALLING_CURVES = ('curve_distance_falloff',)
CURVE_SAMPLES = 48


DEBUG = False


class _Dummy:
    """What `layout.operator()` and the like hand back: takes any setting."""

    def __setattr__(self, name, value):
        pass

    def __getattr__(self, name):
        return _Dummy()

    def __call__(self, *args, **kwargs):
        return _Dummy()


class _Layout:
    """A UILayout that records. `rows` is shared by a whole panel."""

    _OWN = ('rows', 'parent', 'active', 'enabled', 'heading')

    def __init__(self, rows, parent=None, heading=''):
        object.__setattr__(self, 'rows', rows)
        object.__setattr__(self, 'parent', parent)
        object.__setattr__(self, 'active', True)
        object.__setattr__(self, 'enabled', True)
        object.__setattr__(self, 'heading', heading)

    def __setattr__(self, name, value):
        if name in self._OWN:
            object.__setattr__(self, name, value)

    def __getattr__(self, name):
        if name.startswith('__'):
            raise AttributeError(name)
        if name.startswith('template_'):
            return lambda *a, **k: self._template(name, a, k)
        if name in ('use_property_split', 'use_property_decorate'):
            return False
        return _Dummy()

    # ---- containers

    def _child(self, heading=''):
        return _Layout(self.rows, self, heading or '')

    def row(self, *a, heading='', **k):
        return self._child(heading)

    def column(self, *a, heading='', **k):
        return self._child(heading)

    def box(self, *a, **k):
        return self._child()

    def split(self, *a, **k):
        return self._child()

    def column_flow(self, *a, **k):
        return self._child()

    def grid_flow(self, *a, **k):
        return self._child()

    def panel(self, *a, **k):
        return self._child(), self._child()

    def panel_prop(self, *a, **k):
        return self._child(), self._child()

    # ---- what is drawn

    def _live(self):
        node = self
        while node is not None:
            if not (node.active and node.enabled):
                return False
            node = node.parent
        return True

    def _heading(self):
        node = self
        while node is not None:
            if node.heading:
                return node.heading
            node = node.parent
        return ''

    def label(self, *a, text='', **k):
        if a and not text:
            text = a[0]
        if text:
            self.rows.append(dict(kind='label', label=str(text)))

    def separator(self, *a, **k):
        pass

    def _template(self, name, a, k):
        if name == 'template_curve_mapping' and len(a) > 1 and a[0] is not None:
            data, prop = a[:2]
            rna, mapping = data.bl_rna.properties.get(prop), getattr(data, prop, None)
            if rna is not None and mapping is not None and len(mapping.curves):
                owner = _owner_key(data)
                self.rows.append(dict(kind='curve', owner=owner, name=prop, label=rna.name,
                                      enabled=bool(self._live() and owner is not None), heading='',
                                      curves=_curve(mapping)))
        return _Dummy()

    def prop(self, data, name, *a, text=None, icon='NONE', expand=False, slider=False, **k):
        if data is None:
            return
        try:
            rna = data.bl_rna.properties[name]
        except (KeyError, AttributeError):
            return
        owner = _owner_key(data)
        value = getattr(data, name)
        label = rna.name if text is None else str(text)
        row = dict(kind=rna.type.lower(), owner=owner, name=name, label=label,
                   enabled=bool(self._live() and owner is not None and not rna.is_readonly),
                   heading=self._heading())
        if not label:
            # A button with a picture and no words (pressure, unified): it
            # sits on the row before it, under the property's own name.
            if name.startswith('show_') and name.endswith('_curve'):
                return
            row['label'] = rna.name
            row['inline'] = True
        kind = rna.type
        if kind == 'BOOLEAN' and getattr(rna, 'array_length', 0) == 0:
            row['value'] = bool(value)
        elif kind in ('FLOAT', 'INT') and getattr(rna, 'array_length', 0) == 0:
            row['value'] = float(value)
            row['min'], row['max'] = float(rna.soft_min), float(rna.soft_max)
            row['subtype'] = rna.subtype
            row['whole'] = kind == 'INT'
        elif kind == 'FLOAT' and rna.subtype in ('COLOR', 'COLOR_GAMMA'):
            # As Blender's colour picker shows it: sRGB.
            row['kind'] = 'color'
            rgb = [float(c) for c in value][:3]
            if rna.subtype == 'COLOR':
                from mathutils import Color
                rgb = list(Color(rgb).from_scene_linear_to_srgb())
            row['value'] = rgb
        elif kind == 'ENUM' and not rna.is_enum_flag:
            row['value'] = value
            row['items'] = _items(data, name, rna)
            row['expand'] = bool(expand)
        elif kind == 'POINTER':
            row['kind'] = 'label'
            row['label'] = (label + ': ' if label else '') + (getattr(value, 'name', None) or 'None')
        else:
            return
        for drawn in self.rows:
            if drawn.get('owner') == owner and drawn.get('name') == name and owner is not None:
                return
        self.rows.append(row)

    def prop_enum(self, data, name, value, *a, text=None, **k):
        # One button of an enum drawn piece by piece: the whole enum, once.
        for row in self.rows:
            if row.get('name') == name and row.get('owner') == _owner_key(data):
                return
        self.prop(data, name, expand=True)

    def prop_menu_enum(self, data, name, *a, **k):
        self.prop(data, name, **{key: k[key] for key in ('text',) if key in k})

    def props_enum(self, data, name):
        self.prop(data, name, expand=True)

    def prop_search(self, data, name, *a, **k):
        self.prop(data, name, **{key: k[key] for key in ('text',) if key in k})

    def prop_tabs_enum(self, data, name, *a, **k):
        self.prop(data, name, expand=True)

    def prop_with_popover(self, data, name, *a, text=None, **k):
        self.prop(data, name, text=text)

    def prop_decorator(self, *a, **k):
        pass


def _hair():
    """The active object while it is hair in Sculpt Mode, whose panels are then
    the ones asked for; None in mesh Sculpt Mode."""
    obj = bpy.context.view_layer.objects.active
    return obj if obj is not None and obj.type == 'CURVES' and obj.mode == 'SCULPT_CURVES' else None


def _brush():
    settings = bpy.context.scene.tool_settings
    paint = settings.sculpt if _hair() is None else settings.curves_sculpt
    return paint.brush if paint is not None else None


def _items(data, name, rna):
    """[identifier, name] for each choice of an enum. RNA lists every Stroke
    Method and Direction there is; what Blender's own menu has for hair's
    brushes is what it has a name for in this mode."""
    items = [[item.identifier, item.name] for item in rna.enum_items]
    if _hair() is None:
        return items
    named = [[key, bpy.types.UILayout.enum_item_name(data, name, key)] for key, _ in items]
    return [item for item in named if item[1]] or items


def _curve(mapping):
    """A brush's curve in the shape the node editor's curves have
    (`_blenderkit_nodes._curves`): its points, and the curve itself across its
    range as Blender evaluates it."""
    mapping.initialize()
    curve, low, high = mapping.curves[0], mapping.clip_min_x, mapping.clip_max_x
    return dict(labels=[''], clip=[low, mapping.clip_min_y, high, mapping.clip_max_y],
                curves=[dict(points=[[round(p.location[0], 5), round(p.location[1], 5), p.handle_type]
                                     for p in curve.points],
                             samples=[round(mapping.evaluate(curve, low + (high - low) * i / (CURVE_SAMPLES - 1)), 5)
                                      for i in range(CURVE_SAMPLES)])])


def _write_curve(mapping, name, value):
    """A curve's new points, (x, y, handle type) each, or the name of one of
    Blender's presets."""
    if isinstance(value, str):
        if value not in CURVE_PRESETS:
            raise ValueError(repr(value) + " is not one of Blender's curve presets")
        points = [(x, y, 'AUTO') for x, y in CURVE_PRESETS[value]]
        if name not in FALLING_CURVES:
            points = [(1 - x, y, handle) for x, y, handle in reversed(points)]
        mapping.extend = 'HORIZONTAL'
    else:
        points = sorted((float(x), float(y), str(handle)) for x, y, handle in value)
    if len(points) < 2:
        raise ValueError("A curve keeps two of its points")
    curve = mapping.curves[0]
    while len(curve.points) > len(points):
        curve.points.remove(curve.points[-1])
    while len(curve.points) < len(points):
        curve.points.new(0.5, 0.5)
    for point, (x, y, handle) in zip(curve.points, points):
        point.location = (x, y)
        point.handle_type = handle
    mapping.update()


def _owner_key(data):
    """Where a row's data lives, as a path `_resolve` can follow back:
    'brush', 'brush.texture_slot', 'scene.tool_settings.sculpt', 'data' (the
    hair's own settings)..."""
    try:
        owner = data.id_data
        path = data.path_from_id() if data != owner else ''
    except Exception:                               # noqa: BLE001 - not reachable: drawn, not editable
        return None
    brush, hair = _brush(), _hair()
    if brush is not None and owner == brush:
        root = 'brush'
    elif owner == bpy.context.scene:
        root = 'scene'
    elif hair is not None and owner == hair.data:
        root = 'data'
    else:
        return None
    return root + ('.' + path if path else '')


def _resolve(key):
    root, _, path = key.partition('.')
    if root == 'brush':
        owner = _brush()
    elif root == 'scene':
        owner = bpy.context.scene
    elif root == 'data' and _hair() is not None:
        owner = _hair().data
    else:
        owner = None
    if owner is None:
        raise ValueError('no ' + repr(key))
    return owner.path_resolve(path) if path else owner


class _Self:
    """Stands where a Panel instance stands: the class's own attributes and
    methods, and the recording layout."""

    def __init__(self, cls, layout):
        object.__setattr__(self, '_cls', cls)
        object.__setattr__(self, 'layout', layout)
        object.__setattr__(self, 'is_popover', False)

    def __getattr__(self, name):
        cls = object.__getattribute__(self, '_cls')
        value = getattr(cls, name)
        if isinstance(value, types.FunctionType) and not isinstance(
                inspect.getattr_static(cls, name), staticmethod):
            return types.MethodType(value, self)
        return value


def _draw(cls, method):
    rows = []
    function = getattr(cls, method, None)
    if function is None:
        return rows
    try:
        function(_Self(cls, _Layout(rows)), bpy.context)
    except Exception as error:                      # noqa: BLE001 - a panel that cannot be read is left short
        rows.append(dict(kind='label', label='(' + type(error).__name__ + ': ' + str(error) + ')'))
    return rows


def _view_override():
    """The 3D View the panels are drawn in: they ask for its active tool."""
    import _blenderkit_sculpt
    return _blenderkit_sculpt._view_override()


def panels():
    """The brush's panels: [{key, title, parent, header, rows}], the ones
    Blender would draw for the active brush (each panel's own `poll`)."""
    with _view_override():
        return _panels()


def _panels():
    answer = []
    shown = set()
    brush = _brush()
    kind = brush.curves_sculpt_brush_type if brush is not None else None
    for key, name, title, parent in PANELS if _hair() is None else CURVES_PANELS:
        cls = getattr(bpy.types, name, None)
        if cls is None or (parent is not None and parent not in shown) or kind not in POPOVERS.get(key, (kind,)):
            continue
        try:
            if hasattr(cls, 'poll') and not cls.poll(bpy.context):
                continue
        except Exception:                           # noqa: BLE001
            continue
        shown.add(key)
        header = [row for row in _draw(cls, 'draw_header') if row['kind'] == 'boolean']
        rows = _draw(cls, 'draw')
        for row in rows if key == 'cursor' else ():
            row['enabled'] = row.get('enabled') and row.get('name') not in CURSOR_OVERLAY
        answer.append(dict(key=key, title=title if key in POPOVERS else getattr(cls, 'bl_label', '') or title,
                           parent=parent, header=header[0] if header else None, rows=rows))
    return dict(brush=brush.name if brush is not None else None, panels=answer)


def set_value(owner, name, value):
    """Write one row back. Returns the panels, as they are drawn afterwards."""
    if _hair() is not None:
        import _blenderkit_curvesculpt
        _blenderkit_curvesculpt._refuse_during_stroke("The brush")
    data = _resolve(owner)
    rna = data.bl_rna.properties[name]
    if isinstance(getattr(data, name), bpy.types.CurveMapping):
        _write_curve(getattr(data, name), name, value)
        return panels()
    if rna.is_readonly:
        raise ValueError(name + ' cannot be changed')
    if rna.type == 'BOOLEAN':
        value = bool(value)
    elif rna.type == 'INT':
        value = int(round(float(value)))
        value = max(int(rna.hard_min), min(int(rna.hard_max), value))
    elif rna.type == 'FLOAT' and getattr(rna, 'array_length', 0) == 0:
        value = max(float(rna.hard_min), min(float(rna.hard_max), float(value)))
    elif rna.type == 'FLOAT':
        value = [min(max(float(c), 0.0), 1.0) for c in value][:3]
        if rna.subtype == 'COLOR':
            from mathutils import Color
            value = list(Color(value).from_srgb_to_scene_linear())
        value = value + [1.0] * (rna.array_length - len(value))
    elif rna.type == 'ENUM':
        if value not in [identifier for identifier, _ in _items(data, name, rna)]:
            raise ValueError(repr(value) + ' is not one of the choices of ' + name)
    setattr(data, name, value)
    return panels()
