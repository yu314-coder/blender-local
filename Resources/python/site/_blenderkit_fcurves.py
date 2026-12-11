"""The Dope Sheet and the Graph Editor: the channels and their keys read out,
and edited by Blender's own operators.

Reading is plain data access: the channels the Timeline lists
(`_blenderkit_keys.timeline_objects`, so Only Show Selected and hidden objects
count as they do there), one row an F-Curve, each with its keys, handles and —
for the Graph Editor — the curve evaluated across the frames on screen
(`FCurve.evaluate`, so modifiers, easings and extrapolation draw as Blender
plays them).

Editing borrows the startup screen's Timeline area, as `_blenderkit_keys`
does, switched for the call to the editor asked for (`area.ui_type`:
'DOPESHEET' or 'FCURVES') and back. Measured in the app's bpy (5.3) on this
Mac, 2026-11-26: under the area as FCURVES, `graph.select_all`,
`transform.transform(mode='TRANSLATION')` and `graph.handle_type` poll True
and finish; the area's regions are made anew by the switch, so the region is
looked up after it.

What Blender does by pointer position — a click on a key or a handle, a drag —
is done here by curve and key index, with Blender's rules (graph_select.cc,
action_select.cc): a click replaces the selection, Shift toggles, a click on a
handle selects that handle alone.
"""

import colorsys
from array import array

import bpy

import _blenderkit_anim as anim
import _blenderkit_keys as keys

KINDS = ('DOPESHEET', 'FCURVES')

# The default theme's axis colours (`user_interface.axis_x/y/z`).
AXIS = ((1.0, 0.2, 0.322), (0.545, 0.863, 0.0), (0.157, 0.565, 1.0))

# How many evaluations one reading may spend on drawing curves.
SAMPLE_BUDGET = 40000

NOTHING_SELECTED = keys.NOTHING_SELECTED


# ---------------------------------------------------------------------------
# The editor to borrow
# ---------------------------------------------------------------------------

class editor_override:
    """The startup screen's Timeline as a Dope Sheet or a Graph Editor for
    one operator, then a Timeline again."""

    def __init__(self, what, kind):
        self.what = what
        self.kind = kind
        self.area = None
        self.was = None
        self._override = None

    def __enter__(self):
        if self.kind not in KINDS:
            raise RuntimeError(self.what + ': no such editor as ' + str(self.kind))
        if not keys._real():
            raise RuntimeError(self.what + " needs Blender's animation editors, which the stand-in has not")
        if not keys._is_main_thread():
            raise RuntimeError(self.what + " works through Blender's animation editors, which exist on "
                               "the main thread only")
        found = keys.temp_override_timeline.find()
        if found is None:
            raise RuntimeError(self.what + " works through Blender's Timeline, and Blender's "
                               "screen has none to borrow")
        window, area, _ = found
        self.area, self.was = area, area.ui_type
        try:
            if area.ui_type != self.kind:
                area.ui_type = self.kind
            region = next((r for r in area.regions if r.type == 'WINDOW'), None)
            if region is None:
                raise RuntimeError(self.what + ': the editor has no region to work in')
            space = area.spaces.active
            sheet = getattr(space, 'dopesheet', None)
            if sheet is not None:
                # The channels the editors here list are the Timeline's.
                sheet.show_only_selected = bpy.context.scene.show_keys_from_selected_only
                sheet.show_hidden = False
            self._override = bpy.context.temp_override(window=window, area=area, region=region)
            self._override.__enter__()
        except BaseException:
            self._restore()
            raise
        return self

    def _restore(self):
        if self.area is not None and self.was is not None and self.area.ui_type != self.was:
            try:
                self.area.ui_type = self.was
            except (TypeError, RuntimeError):
                pass

    def __exit__(self, *exc):
        try:
            if self._override is not None:
                return self._override.__exit__(*exc)
        finally:
            self._restore()
        return False


def _ops(kind):
    return bpy.ops.graph if kind == 'FCURVES' else bpy.ops.action


def _op(what, kind, name, refusal=None, **arguments):
    with editor_override(what, kind):
        try:
            result = getattr(_ops(kind), name)(**arguments)
        except RuntimeError as error:
            raise RuntimeError(keys._words(error)) from None
    if 'CANCELLED' in result and refusal:
        raise RuntimeError(refusal)
    return result


# ---------------------------------------------------------------------------
# Reading
# ---------------------------------------------------------------------------

_XYZ = {'TRANSLATION', 'DIRECTION', 'VELOCITY', 'ACCELERATION', 'XYZ', 'XYZ_LENGTH', 'EULER', 'COORDINATES'}
_COLOUR = {'COLOR', 'COLOR_GAMMA'}
_QUAT = {'QUATERNION', 'AXISANGLE'}


def _owner_and_property(idblock, fcurve):
    path = fcurve.data_path
    if path.endswith(']'):
        return None, None
    head, _, tail = path.rpartition('.')
    try:
        owner = idblock.path_resolve(head) if head else idblock
        return owner, owner.bl_rna.properties.get(tail)
    except (ValueError, AttributeError, TypeError):
        return None, None


def describe(idblock, fcurve):
    """A channel's name in the parts Blender makes it of
    (`getname_anim_fcurve`): the array item's letter, the property's name,
    and the struct's name when the property is not the data-block's own.
    A path that resolves to nothing is shown as it is written."""
    owner, prop = _owner_and_property(idblock, fcurve)
    if prop is None:
        return {'label': '%s[%d]' % (fcurve.data_path, fcurve.array_index), 'axis': '', 'struct': '',
                'valid': fcurve.data_path.endswith(']'), 'subtype': ''}
    axis = ''
    label = prop.name or prop.identifier
    subtype = getattr(prop, 'subtype', '')
    length = getattr(prop, 'array_length', 0)
    index = fcurve.array_index
    if length:
        letters = 'XYZW' if subtype in _XYZ else 'RGBA' if subtype in _COLOUR else 'WXYZ' if subtype in _QUAT else ''
        if index < len(letters) and index < length:
            axis = letters[index]
        else:
            label = '%s[%d]' % (label, index)
    struct = ''
    if owner != idblock:
        struct = getattr(owner, 'name', '') or owner.bl_rna.name
    return {'label': label, 'axis': axis, 'struct': struct, 'valid': True, 'subtype': subtype,
            'unit': getattr(prop, 'unit', 'NONE')}


DEGREES = 57.29577951308232


def unit_scale(parts, scene=None):
    """What the Graph Editor multiplies a curve's values by to show them
    (`ANIM_unit_mapping_get_factor`): a rotation is drawn in degrees while
    the scene counts in degrees, and its operators take view values."""
    scene = scene or bpy.context.scene
    if parts.get('unit') == 'ROTATION' and scene.unit_settings.system_rotation == 'DEGREES':
        return DEGREES
    return 1.0


def rainbow(current, total):
    """`getcolor_fcurve_rainbow` (anim_ipo_utils.cc)."""
    total = max(total, 1)
    grouping = 4 - (total % 2)
    hue = 0.3 * float(current % grouping) + (float(current) / float(total)) * 0.7
    if hue > 1.0:
        hue = hue % 1.0
    return colorsys.hsv_to_rgb(hue, 1.0, 1.0)


def colour(fcurve, subtype, current, total):
    """A curve's colour as the Graph Editor gives it
    (`graph_refresh_fcurve_colors`, space_graph.cc): a headless Blender never
    runs that, so `FCurve.color` stays black until it is worked out here."""
    mode = fcurve.color_mode
    index = fcurve.array_index
    if mode == 'CUSTOM':
        return tuple(fcurve.color)
    if mode == 'AUTO_RGB' and index < 3:
        return AXIS[index]
    if mode == 'AUTO_YRGB' and index < 4:
        if index == 0:
            x, y = AXIS[0], AXIS[1]
            return tuple(x[i] + (y[i] - x[i]) * 0.4 for i in range(3))
        return AXIS[index - 1]
    return rainbow(current, total)


def _ints(points, name, count):
    values = array('i', [0]) * count
    points.foreach_get(name, values)
    return values


def _floats(points, name, count):
    values = array('f', [0.0]) * (2 * count)
    points.foreach_get(name, values)
    return values


def _bools(points, name, count):
    values = array('b', [0]) * count
    points.foreach_get(name, values)
    return values


def key_rows(fcurve):
    """Each key as [frame, value, left x, left y, right x, right y,
    interpolation, left handle type, right handle type, selection bits
    (key 1, left 2, right 4), key type]."""
    points = fcurve.keyframe_points
    count = len(points)
    if count == 0:
        return []
    co = _floats(points, 'co', count)
    left = _floats(points, 'handle_left', count)
    right = _floats(points, 'handle_right', count)
    interpolation = _ints(points, 'interpolation', count)
    left_type = _ints(points, 'handle_left_type', count)
    right_type = _ints(points, 'handle_right_type', count)
    kind = _ints(points, 'type', count)
    sel = _bools(points, 'select_control_point', count)
    sel_left = _bools(points, 'select_left_handle', count)
    sel_right = _bools(points, 'select_right_handle', count)
    rows = []
    for i in range(count):
        bits = (1 if sel[i] else 0) | (2 if sel_left[i] else 0) | (4 if sel_right[i] else 0)
        rows.append([round(co[2 * i], 4), round(co[2 * i + 1], 5),
                     round(left[2 * i], 4), round(left[2 * i + 1], 5),
                     round(right[2 * i], 4), round(right[2 * i + 1], 5),
                     interpolation[i], left_type[i], right_type[i], bits, kind[i]])
    return rows


def listed(scene=None):
    """(data-block, F-Curve) for every row the editors list, in order, each
    curve once."""
    scene = scene or bpy.context.scene
    ids, known = [], set()

    def add(idblock):
        pointer = idblock.as_pointer()
        if pointer not in known:
            known.add(pointer)
            ids.append(idblock)

    for idblock in anim.scene_ids(scene):
        add(idblock)
    for obj in keys.timeline_objects(scene):
        for idblock in anim.animated_ids(obj):
            add(idblock)
    seen = set()
    for idblock in ids:
        bag = anim.channelbag(getattr(idblock, 'animation_data', None))
        if bag is None:
            continue
        for fcurve in bag.fcurves:
            pointer = fcurve.as_pointer()
            if pointer in seen:
                continue
            seen.add(pointer)
            yield idblock, fcurve


def _id_kind(idblock):
    return getattr(idblock, 'id_type', '') or idblock.bl_rna.identifier.upper()


def _block(idblock):
    """A data-block's row and what hangs under it: its action's row, then
    the action's groups in their order (`ActionGroup.show_expanded` and, for
    the Graph Editor, `show_expanded_graph` are Blender's own fold flags)."""
    animdata = getattr(idblock, 'animation_data', None)
    action = getattr(animdata, 'action', None)
    bag = anim.channelbag(animdata)
    groups = []
    for group in (bag.groups if bag is not None else ()):
        groups.append({'name': group.name, 'expanded': bool(group.show_expanded),
                       'expanded_graph': bool(group.show_expanded_graph), 'select': bool(group.select)})
    block = {'name': idblock.name, 'kind': _id_kind(idblock), 'curves': [],
             'type': getattr(idblock, 'type', '') if _id_kind(idblock) == 'OBJECT' else '',
             'action': action.name if action is not None else '',
             'groups': groups, 'select': False, 'active': False}
    if _id_kind(idblock) == 'OBJECT':
        try:
            block['select'] = bool(idblock.select_get())
            block['active'] = bpy.context.view_layer.objects.active == idblock
        except (RuntimeError, AttributeError):
            pass
    return block


def state(first=None, last=None, samples=0, scene=None):
    """What both editors draw. With `samples`, every shown curve evaluated at
    that many frames from `first` to `last` (fewer when the budget is spent
    on many curves — `sampled` says how many each got)."""
    scene = scene or bpy.context.scene
    pairs = list(listed(scene))
    total = len(pairs)
    shown = sum(1 for _, fcurve in pairs if not fcurve.hide)
    count = 0
    if samples and first is not None and last is not None and last > first and shown:
        count = int(max(2, min(int(samples), SAMPLE_BUDGET // shown)))
    step = (float(last) - float(first)) / (count - 1) if count else 0.0
    blocks, order = {}, []
    for index, (idblock, fcurve) in enumerate(pairs):
        pointer = idblock.as_pointer()
        block = blocks.get(pointer)
        if block is None:
            block = _block(idblock)
            blocks[pointer] = block
            order.append(block)
        parts = describe(idblock, fcurve)
        row = {
            'key': str(fcurve.as_pointer()),
            'label': parts['label'], 'axis': parts['axis'], 'struct': parts['struct'], 'valid': parts['valid'],
            'group': fcurve.group.name if fcurve.group is not None else '',
            'colour': [round(c, 4) for c in colour(fcurve, parts['subtype'], index, total)],
            'select': bool(fcurve.select), 'hide': bool(fcurve.hide), 'mute': bool(fcurve.mute),
            'lock': bool(fcurve.lock),
            'extrapolation': fcurve.extrapolation,
            'modifiers': len(fcurve.modifiers),
            'keys': key_rows(fcurve),
            'scale': unit_scale(parts, scene),
        }
        if count and not fcurve.hide:
            evaluate = fcurve.evaluate
            start = float(first)
            row['samples'] = [round(evaluate(start + step * i), 5) for i in range(count)]
        block['curves'].append(row)
    return {
        'real': True,
        'blocks': order,
        'first': float(first) if count else None,
        'last': float(last) if count else None,
        'sampled': count,
        'only_selected': bool(scene.show_keys_from_selected_only),
        'frame': scene.frame_current,
        'start': scene.frame_start, 'end': scene.frame_end,
    }


def _enum(operator, name):
    try:
        prop = operator.get_rna_type().properties[name]
    except (AttributeError, KeyError):
        return []
    return [[item.identifier, item.name] for item in prop.enum_items]


def menus():
    """The choices of the Key menus' operators, by Blender's own names, and
    the key properties' codes in the order `foreach_get` numbers them."""
    graph, action = bpy.ops.graph, bpy.ops.action
    key = bpy.types.Keyframe.bl_rna.properties
    return {
        'interpolation': _enum(graph.interpolation_type, 'type'),
        'easing': _enum(graph.easing_type, 'type'),
        'handle': _enum(graph.handle_type, 'type'),
        'extrapolation': _enum(graph.extrapolation_type, 'type'),
        'snap_graph': _enum(graph.snap, 'type'),
        'snap_action': _enum(action.snap, 'type'),
        'mirror_graph': _enum(graph.mirror, 'type'),
        'mirror_action': _enum(action.mirror, 'type'),
        'key_type': _enum(action.keyframe_type, 'type'),
        'insert_graph': _enum(graph.keyframe_insert, 'type'),
        'insert_action': _enum(action.keyframe_insert, 'type'),
        'codes': {
            'interpolation': {item.identifier: item.value for item in key['interpolation'].enum_items},
            'handle': {item.identifier: item.value for item in key['handle_left_type'].enum_items},
            'key_type': {item.identifier: item.value for item in key['type'].enum_items},
        },
    }


# ---------------------------------------------------------------------------
# Selecting
# ---------------------------------------------------------------------------

def _find(key, scene=None):
    for idblock, fcurve in listed(scene):
        if str(fcurve.as_pointer()) == str(key):
            return idblock, fcurve
    raise RuntimeError('That channel is no longer in the editor')


def _deselect_keys(scene=None):
    for _, fcurve in listed(scene):
        points = fcurve.keyframe_points
        count = len(points)
        if count == 0:
            continue
        off = array('b', [0]) * count
        for flag in ('select_control_point', 'select_left_handle', 'select_right_handle'):
            points.foreach_set(flag, off)


def _set_part(point, part, on):
    if part == 1:
        point.select_left_handle = on
    elif part == 2:
        point.select_right_handle = on
    else:
        point.select_control_point = on
        point.select_left_handle = on
        point.select_right_handle = on


def _part_selected(point, part):
    if part == 1:
        return point.select_left_handle
    if part == 2:
        return point.select_right_handle
    return point.select_control_point


def click_key(key, index, part=0, extend=False):
    """A click on a key (part 0) or one of its handles (1 left, 2 right):
    that alone selected, or toggled with Shift, and its curve the selected
    channel (`graphkeys_mselect_exec`, `actkeys_mselect_exec`)."""
    _, fcurve = _find(key)
    points = fcurve.keyframe_points
    index = int(index)
    if not 0 <= index < len(points):
        raise RuntimeError('That key is no longer on its curve')
    point = points[index]
    if extend:
        _set_part(point, part, not _part_selected(point, part))
    else:
        _deselect_keys()
        for _, other in listed():
            other.select = False
        _set_part(point, part, True)
    fcurve.select = True


def click_column(frame, extend=False):
    """A click on the summary row: every key on that frame."""
    keys.click_select(frame, extend=extend)


def click_nothing():
    """A click on empty space deselects (the keymap's `deselect_all`)."""
    _deselect_keys()


def click_channel(key, extend=False):
    """`anim.channels_click` on an F-Curve's row."""
    _, fcurve = _find(key)
    if extend:
        fcurve.select = not fcurve.select
        return
    # Every channel is deselected first, groups with the curves
    # (`ANIM_anim_channels_select_set`, ACHANNEL_SETFLAG_CLEAR).
    for _, other in listed():
        other.select = False
        if other.group is not None:
            other.group.select = False
    fcurve.select = True


def click_block(name, extend=False):
    """`anim.channels_click` on an object's row: the object selected and
    made active, alone or added with Shift (`click_select_channel_object`)."""
    obj = bpy.data.objects.get(name)
    layer = bpy.context.view_layer
    if obj is None or layer.objects.get(name) is None:
        raise RuntimeError('That object is no longer in the scene')
    if extend:
        obj.select_set(not obj.select_get())
    else:
        for other in layer.objects:
            if other.select_get():
                other.select_set(False)
        obj.select_set(True)
    if obj.select_get():
        layer.objects.active = obj


def click_group(key, extend=False):
    """`anim.channels_click` on a group's row: the group and its F-Curves
    selected (`click_select_channel_group`). `key` is any of its curves."""
    _, fcurve = _find(key)
    group = fcurve.group
    if group is None:
        raise RuntimeError('That channel is in no group')
    on = not group.select if extend else True
    if not extend:
        for idblock, other in listed():
            other.select = False
            if other.group is not None:
                other.group.select = False
    group.select = on
    for channel in group.channels:
        channel.select = on


def set_group_expanded(key, on, kind='DOPESHEET'):
    """A group's fold arrow: `ActionGroup.show_expanded`, or
    `show_expanded_graph` in the Graph Editor. `key` is any of its curves."""
    _, fcurve = _find(key)
    group = fcurve.group
    if group is None:
        raise RuntimeError('That channel is in no group')
    if kind == 'FCURVES':
        group.show_expanded_graph = bool(on)
    else:
        group.show_expanded = bool(on)


def set_channel(key, name, on):
    """A row's toggles: 'hide' (the Graph Editor's eye), 'mute', 'lock'."""
    if name not in ('hide', 'mute', 'lock'):
        raise RuntimeError('No such channel setting: ' + str(name))
    _, fcurve = _find(key)
    setattr(fcurve, name, bool(on))


def select_all(kind, action):
    _op('Select All', kind, 'select_all', action=action)


# ---------------------------------------------------------------------------
# Editing
# ---------------------------------------------------------------------------

def move(kind, frames, value=0.0, snap=None):
    """G and a drag of what is selected. The Dope Sheet moves in time
    (TIME_TRANSLATE); the Graph Editor moves keys and handles in time and
    value (TRANSLATION), Blender putting the other handles right."""
    if kind == 'FCURVES':
        with keys._snap_anim(snap):
            with editor_override('Move', kind):
                try:
                    result = bpy.ops.transform.transform(mode='TRANSLATION',
                                                         value=(float(frames), float(value), 0.0, 0.0))
                except RuntimeError as error:
                    raise RuntimeError(keys._words(error)) from None
            if 'CANCELLED' in result:
                raise RuntimeError(NOTHING_SELECTED)
    else:
        with keys._snap_anim(snap):
            with editor_override('Move', kind):
                try:
                    result = bpy.ops.transform.transform(mode='TIME_TRANSLATE',
                                                         value=(float(frames), 0.0, 0.0, 0.0))
                except RuntimeError as error:
                    raise RuntimeError(keys._words(error)) from None
            if 'CANCELLED' in result:
                raise RuntimeError(NOTHING_SELECTED)


def drag(kind, key, index, part, frames, value=0.0, snap=None):
    """A drag that starts on a key or handle not yet selected: Blender's
    click-and-drag selects it first, then moves."""
    _, fcurve = _find(key)
    points = fcurve.keyframe_points
    index = int(index)
    if not 0 <= index < len(points):
        raise RuntimeError('That key is no longer on its curve')
    point, part = points[index], int(part)
    # A handle of a selected key is taken alone, as a click on it takes it.
    alone = part != 0 and point.select_control_point
    if alone or not _part_selected(point, part):
        click_key(key, index, part)
    move(kind, frames, value, snap)


def duplicate_move(kind, frames, value=0.0, snap=None):
    """Shift+D: the copies made and selected, then moved."""
    with keys._snap_anim(snap):
        if kind == 'FCURVES':
            _op('Duplicate', kind, 'duplicate_move', refusal=NOTHING_SELECTED,
                TRANSFORM_OT_translate={'value': (float(frames), float(value), 0.0)})
        else:
            _op('Duplicate', kind, 'duplicate_move', refusal=NOTHING_SELECTED,
                TRANSFORM_OT_transform={'mode': 'TIME_TRANSLATE', 'value': (float(frames), 0.0, 0.0, 0.0),
                                        'use_duplicated_keyframes': True, 'use_proportional_edit': False})


def delete(kind):
    _op('Delete Keyframes', kind, 'delete', refusal=NOTHING_SELECTED, confirm=False)


def delete_channels():
    """`anim.channels_delete`: the selected F-Curves removed, and those of a
    selected group with it."""
    doomed = [(idblock, fcurve) for idblock, fcurve in listed()
              if fcurve.select or (fcurve.group is not None and fcurve.group.select)]
    if not doomed:
        raise RuntimeError('No channel is selected')
    for idblock, fcurve in doomed:
        bag = anim.channelbag(idblock.animation_data)
        group = fcurve.group
        bag.fcurves.remove(fcurve)
        if group is not None and group.select and len(group.channels) == 0:
            bag.groups.remove(group)


def delete_channel(key, group=False):
    """Delete Channels from one row's own menu: that F-Curve alone, or its
    group with every curve in it, whatever else is selected."""
    if group:
        click_group(key)
    else:
        click_channel(key)
    delete_channels()


def interpolation(kind, value):
    _op('Set Keyframe Interpolation', kind, 'interpolation_type', type=value)


def easing(kind, value):
    _op('Set Keyframe Easing Type', kind, 'easing_type', type=value)


def handle_type(kind, value):
    _op('Set Keyframe Handle Type', kind, 'handle_type', type=value)


def extrapolation(kind, value):
    _op('Set F-Curve Extrapolation', kind, 'extrapolation_type', type=value)


def keyframe_type(kind, value):
    # The Graph Editor has no such operator; the Dope Sheet's works on the
    # same selection.
    _op('Set Keyframe Type', 'DOPESHEET', 'keyframe_type', type=value)


def snap(kind, value):
    _op('Snap Keys', kind, 'snap', type=value)


def mirror(kind, value):
    _op('Mirror Keys', kind, 'mirror', type=value)


def clean(kind, channels=False):
    _op('Clean Keyframes', kind, 'clean', channels=bool(channels))


def insert(kind, value):
    _op('Insert Keyframes', kind, 'keyframe_insert', type=value)


def set_only_selected(on):
    bpy.context.scene.show_keys_from_selected_only = bool(on)
