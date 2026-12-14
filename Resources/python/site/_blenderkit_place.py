"""Where a script's new objects go (Scripting ▸ Options ▸ New Objects).

A script that adds a model usually adds it at the origin, on top of whatever
the scene already holds. `before` notes what is there; `after` moves what the
run added to a free place beside it, as one group, when the two overlap. A script that
begins by emptying the scene (select all, delete: most scripts written for a
new file do) would leave nothing to stand beside, so what was there is held
through the run and put back (`restore`). The
other two choices are the scene emptied first (`before('replace')`) and the
script left as written (neither call is made).
"""
import bpy
from mathutils import Vector

_SOLID = {'MESH', 'CURVE', 'SURFACE', 'META', 'FONT', 'VOLUME', 'POINTCLOUD',
          'CURVES', 'GREASEPENCIL', 'LATTICE', 'ARMATURE'}
_state = {'names': None, 'box': None, 'held': None}
_KEEP = '.blenderlocal_keep'


def _hold(scene):
    """Keeps the scene's objects alive through the run: a collection outside
    the scene uses each, so `object.delete` takes it out of the scene and no
    further. (`bpy.data.objects.remove` still removes it.)"""
    keep = bpy.data.collections.get(_KEEP) or bpy.data.collections.new(_KEEP)
    held = {}
    for obj in scene.objects:
        try:
            homes = [c.name for c in obj.users_collection if c.name != _KEEP]
            if obj.name not in keep.objects:
                keep.objects.link(obj)
            held[obj.name] = homes
        except Exception:
            pass
    _state['held'] = held


def restore():
    """Puts back what the run took out of the scene, where it was. Called
    after every run that held the scene, whether or not it failed."""
    held, _state['held'] = _state['held'], None
    keep = bpy.data.collections.get(_KEEP)
    back = 0
    if held:
        scene = bpy.context.scene
        inside = {c.name: c for c in scene.collection.children_recursive}
        for name, homes in held.items():
            obj = bpy.data.objects.get(name)
            if obj is None or obj.name in scene.objects:
                continue
            placed = False
            for home in homes:
                target = inside.get(home)
                if target is not None and obj.name not in target.objects:
                    target.objects.link(obj)
                    placed = True
            if not placed:
                scene.collection.objects.link(obj)
            back += 1
    if keep is not None:
        bpy.data.collections.remove(keep)
    if back:
        bpy.context.view_layer.update()
        print("The scene's %d object%s stayed: the script deleted %s, and New Objects is "
              "set to Add Beside the Scene (Options > New Objects)."
              % (back, "" if back == 1 else "s", "it" if back == 1 else "them"))
    return back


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
    restore()
    scene = bpy.context.scene
    if mode == 'replace':
        for obj in list(scene.objects):
            bpy.data.objects.remove(obj, do_unlink=True)
        _state['names'], _state['box'] = set(), None
        return
    bpy.context.view_layer.update()
    _state['names'] = {o.name for o in scene.objects}
    _state['box'] = _box(scene.objects)
    _hold(scene)


def after():
    restore()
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
