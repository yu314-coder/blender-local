"""Where a script's new objects go (Scripting ▸ Options ▸ New Objects).

A script that adds a model usually adds it at the origin, on top of whatever
the scene already holds. `before` notes what is there; `after` moves what the
run added to a free place beside it, as one group, when the two overlap. The
other two choices are the scene emptied first (`before('replace')`) and the
script left as written (neither call is made).
"""
import bpy
from mathutils import Vector

_SOLID = {'MESH', 'CURVE', 'SURFACE', 'META', 'FONT', 'VOLUME', 'POINTCLOUD',
          'CURVES', 'GREASEPENCIL', 'LATTICE', 'ARMATURE'}
_state = {'names': None, 'box': None}


def _box(objects):
    lo, hi = None, None
    for obj in objects:
        if obj.type not in _SOLID:
            continue
        try:
            corners = [obj.matrix_world @ Vector(c) for c in obj.bound_box]
        except Exception:
            continue
        for c in corners:
            lo = c.copy() if lo is None else Vector(map(min, lo, c))
            hi = c.copy() if hi is None else Vector(map(max, hi, c))
    return None if lo is None else (lo, hi)


def before(mode='add'):
    scene = bpy.context.scene
    if mode == 'replace':
        for obj in list(scene.objects):
            bpy.data.objects.remove(obj, do_unlink=True)
        _state['names'], _state['box'] = set(), None
        return
    bpy.context.view_layer.update()
    _state['names'] = {o.name for o in scene.objects}
    _state['box'] = _box(scene.objects)


def after():
    names, old = _state['names'], _state['box']
    _state['names'] = None
    if names is None or old is None:
        return
    scene = bpy.context.scene
    bpy.context.view_layer.update()
    fresh = [o for o in scene.objects if o.name not in names]
    if not fresh or len(fresh) == len(scene.objects):
        return
    new = _box(fresh)
    if new is None:
        return
    apart = any(new[0][i] > old[1][i] or new[1][i] < old[0][i] for i in range(3))
    if apart:
        return
    gap = max(0.5, 0.25 * (new[1].x - new[0].x))
    shift = old[1].x + gap - new[0].x
    inside = set(fresh)
    roots = [o for o in fresh if o.parent not in inside]
    for obj in roots:
        if obj.parent is None:
            obj.location.x += shift
        else:
            world = obj.matrix_world.copy()
            world.translation.x += shift
            obj.matrix_world = world
    bpy.context.view_layer.update()
    print("New objects were placed %.2f m along X, beside what the scene held "
          "(Options > New Objects)." % shift)
