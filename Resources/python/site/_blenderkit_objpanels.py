"""Object Properties ▸ Motion Paths, Light Linking, Shadow Linking and
Viewport Display.

The rows are Blender's own settings under Blender's own names
(`properties_animviz.py`, `properties_object.py`), and the buttons its own
operators, measured headless in desktop 5.2.1. Blender draws a motion path in
its 3D View; the app draws its own view, so `push` hands every path over, once
a pass.
"""

import json

import bpy

import _blenderkit_physics as _physics

Refusal = RuntimeError

_MOST_POINTS = 20000
# `has_geometry_visibility`, and the types Blender lists there.
_LIT = {'MESH', 'CURVE', 'SURFACE', 'META', 'FONT', 'CURVES', 'POINTCLOUD', 'VOLUME', 'LIGHT'}

SIDES = {'light': ('receiver_collection', 'Light Linking'), 'shadow': ('blocker_collection', 'Shadow Linking')}


def _named(rows, names):
    """The rows with the words Blender's panel draws instead of the
    property's own name."""
    for row in rows:
        if row['id'] in names:
            row['name'] = names[row['id']]
    return rows


def _motion_panels(obj):
    settings = obj.animation_visualization.motion_path
    path = _physics._path(obj)
    base = path + '.animation_visualization.motion_path'
    identifiers = ['type', 'range']
    if settings.type == 'CURRENT_FRAME':
        identifiers += ['frame_before', 'frame_after']
    if settings.range == 'MANUAL':
        identifiers += ['frame_start', 'frame_end']
    identifiers += ['frame_step']
    names = {'range': 'Calculation Range', 'frame_before': 'Frame Range Before', 'frame_after': 'After',
             'frame_start': 'Frame Range Start', 'frame_end': 'End', 'frame_step': 'Step',
             'show_frame_numbers': 'Frame Numbers', 'show_keyframe_highlight': 'Keyframes',
             'show_keyframe_numbers': 'Keyframe Numbers', 'line_thickness': 'Thickness', 'color': 'Before',
             'color_post': 'After'}
    made = obj.motion_path
    buttons = ([{'id': 'update', 'label': 'Update Path'}, {'id': 'clear', 'label': 'Clear Object Paths'}] if made
               else [{'id': 'calculate', 'label': 'Calculate...'}])
    buttons.append({'id': 'update_all', 'label': 'Update All Paths'})
    panels = [{'id': 'motion', 'title': 'Motion Paths', 'path': base, 'sub': False,
               'rows': _named(_physics._rows(settings, identifiers), names), 'buttons': buttons,
               'note': ("Cached Range %d to %d" % (made.frame_start, made.frame_end - 1)) if made
               else 'Nothing to show yet...'}]
    shown = ['show_frame_numbers', 'show_keyframe_highlight']
    if settings.show_keyframe_highlight:
        shown.append('show_keyframe_numbers')
    panels.append({'id': 'motion.display', 'title': 'Display', 'path': base, 'sub': True,
                   'rows': _named(_physics._rows(settings, shown), names), 'buttons': []})
    if made:
        drawn = ['lines', 'line_thickness', 'use_custom_color']
        if made.use_custom_color:
            drawn += ['color', 'color_post']
        panels.append({'id': 'motion.path', 'title': 'Path', 'path': path + '.motion_path', 'sub': True,
                       'rows': _named(_physics._rows(made, drawn), names), 'buttons': []})
    return panels


def _linking(obj, side):
    prop, title = SIDES[side]
    coll = getattr(obj.light_linking, prop)
    members = []
    if coll is not None:
        for kind, blocks, entries in (('object', coll.objects, coll.collection_objects),
                                      ('collection', coll.children, coll.collection_children)):
            for block, entry in zip(blocks, entries):
                members.append({'kind': kind, 'name': block.name,
                                'include': entry.light_linking.link_state == 'INCLUDE'})
    return {'id': side, 'title': title, 'collection': coll.name if coll is not None else None, 'members': members}


def _display(obj):
    """Viewport Display (`OBJECT_PT_display`) for hair and drawings, which the
    app's 3D View draws In Front: that row, and Color, which a Workbench render
    and the Object Info node read. The panel's other rows are drawn by nothing
    here."""
    if obj.type not in ('CURVES', 'GREASEPENCIL'):
        return None
    return {'id': 'display', 'title': 'Viewport Display', 'path': _physics._path(obj), 'sub': False,
            'rows': _physics._rows(obj, ('show_in_front', 'color')), 'buttons': []}


def state(name):
    obj = _physics._object(name)
    linked = []
    if obj.type in _LIT or (obj.instance_type == 'COLLECTION' and obj.instance_collection):
        linked = [_linking(obj, side) for side in SIDES]
    return {'panels': _motion_panels(obj), 'linking': linked, 'display': _display(obj),
            'collections': [c.name for c in bpy.data.collections if c.library is None]}


def button(name, identifier):
    obj = _physics._object(name)
    settings = obj.animation_visualization.motion_path
    view = bpy.context.view_layer
    if identifier == 'update_all':
        if not any(o.motion_path for o in bpy.data.objects):
            raise Refusal("No object has a motion path to update.")
        bpy.ops.object.paths_update_visible()
        return
    if obj.name not in view.objects:
        raise Refusal(obj.name + " is not in the view layer.")
    if identifier == 'calculate' and settings.range == 'MANUAL' and settings.frame_end <= settings.frame_start:
        raise Refusal("The frame range ends before it starts.")
    with _physics._override(obj):
        if identifier == 'calculate':
            bpy.ops.object.paths_calculate(display_type=settings.type, range=settings.range)
        elif identifier == 'update':
            bpy.ops.object.paths_update()
        elif identifier == 'clear':
            bpy.ops.object.paths_clear(only_selected=True)
    if identifier == 'calculate' and obj.motion_path is None:
        raise Refusal("Blender made no path: the frame range is empty.")


# ---------------------------------------------------------------------------
# Light and shadow linking

def link_new(name, side):
    """The New button: "Light Linking for Light", as Blender names it."""
    obj = _physics._object(name)
    view = bpy.context.view_layer
    if view.objects.active is not obj:
        view.objects.active = obj
    with _physics._override(obj):
        if side == 'light':
            bpy.ops.object.light_linking_receiver_collection_new()
        else:
            bpy.ops.object.light_linking_blocker_collection_new()


def link_collection(name, side, collection):
    obj = _physics._object(name)
    setattr(obj.light_linking, SIDES[side][0], bpy.data.collections[collection] if collection else None)


def _coll(obj, side):
    coll = getattr(obj.light_linking, SIDES[side][0])
    if coll is None:
        raise Refusal(obj.name + " has no " + SIDES[side][1].lower() + " collection yet.")
    return coll


def link_add(name, side, names):
    """Objects into the linking collection, included: what Blender's + does
    with the selected ones."""
    obj = _physics._object(name)
    if getattr(obj.light_linking, SIDES[side][0]) is None:
        link_new(name, side)
    coll = _coll(obj, side)
    for other in names:
        found = _physics._object(other)
        if found not in coll.objects[:]:
            coll.objects.link(found)


def link_remove(name, side, kind, member):
    coll = _coll(_physics._object(name), side)
    if kind == 'object':
        coll.objects.unlink(_physics._object(member))
    else:
        coll.children.unlink(bpy.data.collections[member])


def link_state(name, side, kind, member, include):
    coll = _coll(_physics._object(name), side)
    blocks, entries = ((coll.objects, coll.collection_objects) if kind == 'object'
                       else (coll.children, coll.collection_children))
    for block, entry in zip(blocks, entries):
        if block.name == member:
            entry.light_linking.link_state = 'INCLUDE' if include else 'EXCLUDE'
            return
    raise Refusal(member + " is not in the collection.")


# ---------------------------------------------------------------------------
# What the 3D View draws

def _keys(obj, start, end):
    import _blenderkit_anim
    bag = _blenderkit_anim.channelbag(getattr(obj, 'animation_data', None))
    if bag is None:
        return []
    return sorted({round(k.co.x) for curve in bag.fcurves for k in curve.keyframe_points if start <= k.co.x < end})


def record():
    """Every visible object's path, in world space, as JSON."""
    paths = []
    scene = bpy.context.scene
    for obj in bpy.context.view_layer.objects:
        path = obj.motion_path
        if path is None or path.length == 0 or path.length > _MOST_POINTS or not obj.visible_get():
            continue
        points = [0.0] * (path.length * 3)
        path.points.foreach_get('co', points)
        settings = obj.animation_visualization.motion_path
        if path.use_bake_camera if hasattr(path, 'use_bake_camera') else settings.use_camera_space_bake:
            if scene.camera is None:
                continue
            from mathutils import Vector
            matrix = scene.camera.matrix_world
            points = [c for i in range(0, len(points), 3) for c in matrix @ Vector(points[i:i + 3])]
        paths.append({'name': obj.name, 'start': path.frame_start, 'around': settings.type == 'CURRENT_FRAME',
                      'before': settings.frame_before, 'after': settings.frame_after, 'step': settings.frame_step,
                      'numbers': settings.show_frame_numbers, 'highlight': settings.show_keyframe_highlight,
                      'keyNumbers': settings.show_keyframe_highlight and settings.show_keyframe_numbers,
                      'lines': path.lines, 'thickness': path.line_thickness,
                      'colors': [list(path.color), list(path.color_post)] if path.use_custom_color else [],
                      'keys': _keys(obj, path.frame_start, path.frame_end),
                      'points': [round(c, 5) for c in points]})
    return json.dumps(paths) if paths else ''


_sent = None


def push():
    """Once a pass; only when a path changed."""
    global _sent
    import _blenderkit
    now = record()
    if now != _sent:
        _blenderkit.sync_record('motionpaths', '', now)
        _sent = now
