"""What an operator of the Object and Add menus needs of the scene, checked
before Blender runs it and said in words.

Blender greys such a row out, or reports to a status bar, and a bpy module has
neither: the poll fails as "context is incorrect", and Quick Fur, Convert and
Attach answer FINISHED having changed nothing. Each check here runs in the same
evaluation as its operator, ahead of it (`LastOperator.beforehand`), and raises
one sentence that says what to do. What a check returns is said once the
operator has run (`say`). All of it was run in desktop 5.2.1
(tests/hair/blender/operators.py).
"""

import array
import os

import bpy

Refusal = RuntimeError

# Blender's Essentials files that hair is made from: Quick Fur's node groups
# (`object_quick_effects.py`), and Capture Rest Geometry and Hair Dynamics,
# which Empty Hair adds (`object_curves_empty_hair_add_exec`).
HAIR_ASSETS = ('geometry_nodes_essentials.blend', 'geometry_nodes_dynamics_assets.blend',
               'procedural_hair_node_assets.blend')

_KINDS = {
    'MESH': 'a mesh', 'CURVE': 'a curve', 'SURFACE': 'a surface', 'FONT': 'a text object',
    'META': 'a metaball', 'CURVES': 'a hair curves object', 'POINTCLOUD': 'a point cloud',
    'VOLUME': 'a volume', 'GREASEPENCIL': 'a grease pencil object', 'ARMATURE': 'an armature',
    'LATTICE': 'a lattice', 'EMPTY': 'an empty', 'LIGHT': 'a light', 'LIGHT_PROBE': 'a light probe',
    'CAMERA': 'a camera', 'SPEAKER': 'a speaker'}

# The types Shade Smooth and Shade Flat change: meshes, and the curves Blender
# keeps in `bpy.data.curves`.
SHADED = ('MESH', 'CURVE', 'SURFACE', 'FONT')


def kind(obj):
    """What `obj` is, in a sentence: "a light", "a hair curves object"."""
    return _KINDS.get(obj.type, 'a ' + obj.type.lower().replace('_', ' '))


def named(objects, most=3):
    """"Cube", "Cube and Plane", "Cube, Plane, Sphere and 2 more"."""
    names = [obj.name for obj in objects]
    if len(names) > most:
        return ', '.join(names[:most]) + ' and %d more' % (len(names) - most)
    return ' and '.join(filter(None, (', '.join(names[:-1]), names[-1]))) if names else ''


def say(words):
    """Puts `words` on the banner as Blender prints an operator's warning
    (`BpyBridge.blenderWarning`), which shows the last one printed."""
    if words:
        print('Warning: ' + words)


def _active():
    return bpy.context.view_layer.objects.active


def _in_object_mode(what, mode):
    """`mode` is the one Blender was in as the operator was asked for: the
    menus' own switch to Object Mode comes first (`LastOperator.entryPython`)
    and is undone behind a refusal."""
    if mode in (None, 'OBJECT'):
        return
    from _blenderkit_sync import _MODE_NAMES
    active = _active()
    raise Refusal("%s works in Object Mode, and %s is in %s. Go to Object Mode first."
                  % (what, active.name if active is not None else 'the scene',
                     _MODE_NAMES.get(mode, mode.replace('_', ' ').title())))


def _active_mesh(what):
    active = _active()
    if active is None:
        raise Refusal("%s grows hair on the active mesh, and no object is active. Select a mesh first." % what)
    if active.type != 'MESH':
        raise Refusal("%s grows hair on the active mesh, and %s is %s. Select the mesh it should grow on first."
                      % (what, active.name, kind(active)))
    return active


def _hair_assets(what):
    folder = os.path.join(bpy.utils.system_resource('DATAFILES'), 'assets', 'nodes')
    if not all(os.path.isfile(os.path.join(folder, name)) for name in HAIR_ASSETS):
        raise Refusal("%s adds node groups from Blender's Essentials asset library, which this build of Blender "
                      "does not include." % what)


def _selected_meshes(what, does):
    meshes = [obj for obj in bpy.context.selected_objects if obj.type == 'MESH']
    if not meshes:
        raise Refusal("%s %s the selected meshes, and none is selected. Select one first." % (what, does))
    return meshes


def quick_fur(mode=None):
    """Object ▸ Quick Effects ▸ Quick Fur, and Add ▸ Curve ▸ Fur, before it
    makes anything. Blender leaves a mesh with no UV map out and says "Mesh UV
    map required"; with none left it still answers FINISHED, with an unused
    material made. Returns which meshes it leaves out, for `say`."""
    what = 'Quick Fur'
    _in_object_mode(what, mode)
    _active_mesh(what)
    meshes = _selected_meshes(what, 'grows hair on')
    _hair_assets(what)
    bare = [obj for obj in meshes if not len(obj.data.uv_layers)]
    if len(bare) == len(meshes):
        raise Refusal("%s %s no UV map, which Quick Fur places the hair by. In Edit Mode, select everything "
                      "and choose UV ▸ Smart UV Project, then try again."
                      % (named(bare), 'has' if len(bare) == 1 else 'have'))
    if bare:
        return ("Quick Fur left out %s, which %s no UV map. In Edit Mode, UV ▸ Smart UV Project makes one."
                % (named(bare), 'has' if len(bare) == 1 else 'have'))
    empty = [obj for obj in meshes if not len(obj.data.polygons)]
    if empty:
        return "%s %s no faces for hair to grow on." % (named(empty), 'has' if len(empty) == 1 else 'have')
    return None


def empty_hair(mode=None, what='Empty Hair'):
    """Add ▸ Curve ▸ Empty Hair: a hair curves object on the active mesh. With
    no asset library Blender raises an error with the object half made."""
    _in_object_mode(what, mode)
    _active_mesh(what)
    _hair_assets(what)


def quick_fluid(what, mode=None):
    """Quick Smoke and Quick Liquid: each selected mesh gets a Fluid modifier.
    On one that has a Fluid modifier Blender's own code fails with a Python
    error, half of its work done (measured in 5.2.1)."""
    _in_object_mode(what, mode)
    meshes = _selected_meshes(what, 'works on')
    fluid = [obj for obj in meshes if any(m.type == 'FLUID' for m in obj.modifiers)]
    if fluid:
        raise Refusal("%s already %s a Fluid modifier, and Blender allows an object only one. Turn Fluid off in "
                      "the Physics tab first, or select another mesh."
                      % (named(fluid), 'has' if len(fluid) == 1 else 'have'))


def attach(mode=None, what='Attach Curves to Surface'):
    """Object ▸ Parent ▸ Object (Attach Curves to Surface). Blender offers it
    only with a mesh active and hair selected, and does nothing without. On a
    mesh with no UV map it finishes, and the hair then follows the object and
    not its shape: `say` tells."""
    _in_object_mode(what, mode)
    active = _active()
    if active is None or active.type != 'MESH':
        raise Refusal("%s puts the selected hair on the active mesh, and %s. Select the hair, then the mesh last."
                      % (what, 'no object is active' if active is None
                         else '%s is %s' % (active.name, kind(active))))
    if not any(obj.type == 'CURVES' for obj in bpy.context.selected_objects):
        raise Refusal("%s puts the selected hair on %s, and no hair is selected. Select the hair, then the mesh "
                      "last." % (what, active.name))
    if not len(active.data.uv_layers):
        return ("%s has no UV map, so the hair follows the object and not its shape. In Edit Mode, UV ▸ Smart UV "
                "Project makes one." % active.name)
    return None


def shade(what):
    """Shade Smooth and Shade Flat, which answer CANCELLED without a word when
    nothing selected has faces to shade."""
    chosen = list(bpy.context.selected_objects)
    if not chosen:
        raise Refusal("%s shades the selected objects, and none is selected. Select one first." % what)
    if not any(obj.type in SHADED for obj in chosen):
        raise Refusal("%s shades meshes, curves and text, and %s is %s. Select one of those first."
                      % (what, chosen[0].name, kind(chosen[0])))


def origin(row):
    """Set Origin's `row` (`object.origin_set`'s Type). Blender leaves hair,
    point clouds and Grease Pencil as they are in the two Center of Mass rows,
    and a hair curves object with no hairs in every row, and answers
    FINISHED."""
    massed = row in ('ORIGIN_CENTER_OF_MASS', 'ORIGIN_CENTER_OF_VOLUME')
    chosen = list(bpy.context.selected_objects)
    bare = [obj for obj in chosen if obj.type == 'CURVES' and not len(obj.data.curves)]
    if not chosen or not all(obj in bare or massed and obj.type in ('CURVES', 'POINTCLOUD', 'GREASEPENCIL')
                             for obj in chosen):
        return
    if chosen[0] in bare:
        raise Refusal("Set Origin places the origin by the hairs of a hair curves object, and %s has none yet. "
                      "Move the object instead." % chosen[0].name)
    raise Refusal("Origin to Center of Mass works on objects with faces, and %s is %s. Use Origin to Geometry "
                  "instead." % (chosen[0].name, kind(chosen[0])))


# What Link/Transfer Data copies between which types (`allow_make_links_data`,
# `has_geometry_visibility`): the row's name, whether it works from one object
# to another, and where it does, in words. The other rows work between any two.
_MATERIALS = ('MESH', 'CURVE', 'SURFACE', 'FONT', 'META', 'CURVES', 'POINTCLOUD', 'VOLUME', 'GREASEPENCIL')
_LIT = ('MESH', 'CURVE', 'SURFACE', 'FONT', 'META', 'LIGHT', 'VOLUME', 'POINTCLOUD', 'CURVES')


def _is_lit(obj):
    return obj.type in _LIT or (obj.type == 'EMPTY' and obj.instance_type == 'COLLECTION'
                                and obj.instance_collection is not None)


_LINKS = {
    'OBDATA': ("Link Object Data", lambda a, b: a.type == b.type != 'EMPTY', "between objects of one type"),
    'MATERIAL': ("Link Materials", lambda a, b: a.type in _MATERIALS and b.type in _MATERIALS
                 and (a.type == 'GREASEPENCIL') == (b.type == 'GREASEPENCIL'),
                 "between objects that take the same kind of material"),
    'DUPLICOLLECTION': ("Link Instance Collection", lambda a, b: b.type == 'EMPTY', "onto empties"),
    'FONTS': ("Link Fonts to Text", lambda a, b: a.type == b.type == 'FONT', "between text objects"),
    'MODIFIERS': ("Copy Modifiers", lambda a, b: 'EMPTY' not in (a.type, b.type),
                  "between objects that take modifiers"),
    'EFFECTS': ("Copy Grease Pencil Effects", lambda a, b: a.type == b.type == 'GREASEPENCIL',
                "between grease pencil objects"),
    'LIGHT_LINKING': ("Copy Light Linking", lambda a, b: _is_lit(a) and _is_lit(b),
                      "between objects that light falls on and lights"),
    'SHADOW_LINKING': ("Copy Shadow Linking", lambda a, b: _is_lit(a) and _is_lit(b),
                       "between objects that light falls on and lights"),
}


def link_data(row):
    """Link/Transfer Data's `row` (`object.make_links_data`'s Type), which
    passes over every object it cannot copy to and answers FINISHED."""
    source = _active()
    others = [obj for obj in bpy.context.selected_editable_objects if obj != source]
    what, works, where = _LINKS.get(row, (None, None, None))
    if what is None or source is None or not others or any(works(source, obj) for obj in others):
        return
    raise Refusal("%s works %s, and %s is %s, %s %s."
                  % (what, where, source.name, kind(source), others[0].name, kind(others[0])))


# --------------------------------------------------------------------------
# Convert

def _evaluated_hair(obj):
    """(what keeps it alive, the Curves Blender evaluated for `obj`, the Mesh
    beside them)."""
    import _blenderkit_hair
    return _blenderkit_hair.curves_of(obj, bpy.context.evaluated_depsgraph_get())


def _each(curves, name, code):
    """The numbers of a per-curve attribute, empty where `curves` has none."""
    held = curves.attributes.get(name)
    if held is None or held.domain != 'CURVE':
        return ()
    values = array.array(code, bytes(len(held.data) * array.array(code).itemsize))
    held.data.foreach_get('value', values)
    return values


def wire_vertices(curves):
    """The vertices of the wire mesh Convert ▸ Mesh makes of `curves`: a
    Catmull-Rom hair of n points at resolution r gives (n - 1) × r + 1, so 133
    of a hair of 12 points (measured in 5.2.1), and a hair of straight segments
    its own points. The other curve types give no more than that."""
    count, points = len(curves.curves), len(curves.points)
    steps = max(_each(curves, 'resolution', 'i'), default=12)
    types = _each(curves, 'curve_type', 'i')
    if len(types) and min(types) == max(types) == 1:
        steps = 1
    if any(_each(curves, 'cyclic', 'b')):
        return points * max(1, steps)
    return (points - count) * max(1, steps) + count


class _Made:
    """What Convert makes of an object, for the budget's words."""
    type = 'MESH'

    def __init__(self, name):
        self.name = name


def price_convert(target='MESH', **_):
    """`bpy.ops.object.convert` against the vertex budget, before Blender makes
    anything (`_blenderkit_budget.price_operator`). A mesh of hair has eleven
    times the hair's points: Quick Fur's Medium came out 1,330,665 vertices,
    and High would be 13 million."""
    if target not in ('MESH', 'GREASEPENCIL'):
        return
    import _blenderkit_budget as budget
    label = 'Convert to ' + ('Mesh' if target == 'MESH' else 'Grease Pencil')
    for obj in bpy.context.selected_editable_objects:
        if obj.type == 'CURVES':
            keep, curves, mesh = _evaluated_hair(obj)
            if curves is None or (target == 'MESH' and mesh is not None and len(mesh.vertices)):
                continue
            count = wire_vertices(curves) if target == 'MESH' else len(curves.points)
            del keep
            instead = ("Lower the Density or the Viewport Amount of its modifiers first."
                       if any(m.type == 'NODES' for m in obj.modifiers)
                       else "Delete some of its hair in Sculpt Mode first.")
        elif target == 'GREASEPENCIL' and obj.type == 'MESH':
            mesh = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
            # A stroke of two points an edge, and one round each face.
            count = 2 * len(mesh.edges) + len(mesh.loops)
            instead = "Make it lighter first, with a Decimate modifier."
        else:
            continue
        budget.refuse_count(_Made(obj.name), count, label, instead,
                            note=' in its strokes' if target == 'GREASEPENCIL' else '')


def convert(target):
    """Object ▸ Convert ▸ `target`, before it runs. Returns, for `say`, what
    Blender does with hair other than the row says: asked for a Curve or a
    Point Cloud it applies the modifiers and keeps a hair curves object."""
    chosen = list(bpy.context.selected_editable_objects)
    if not chosen:
        raise Refusal("Convert To converts the selected objects, and none is selected. Select one first.")
    hair = [obj for obj in chosen if obj.type == 'CURVES']
    if target == 'POINTCLOUD':
        meshes = [obj for obj in chosen if obj.type == 'MESH']
        if meshes:
            raise Refusal("Convert to Point Cloud would make a point cloud of %s, which this app's 3D View does "
                          "not draw. Nothing was converted." % named(meshes))
        if not hair:
            raise Refusal("Convert to Point Cloud works on meshes and hair, and %s is %s. Blender converts "
                          "nothing here." % (chosen[0].name, kind(chosen[0])))
    if target == 'CURVES' and not any(_makes_curves(obj) for obj in chosen):
        raise Refusal("Convert to Curves makes hair curves from curves, text, grease pencil and hair, and from a "
                      "mesh whose Geometry Nodes make curves, and %s is %s. Blender converts nothing here."
                      % (chosen[0].name, kind(chosen[0])))
    if target == 'GREASEPENCIL' and not any(obj.type in ('MESH', 'CURVE', 'SURFACE', 'FONT', 'CURVES')
                                            for obj in chosen):
        raise Refusal("Convert to Grease Pencil works on meshes, curves, surfaces, text and hair, and %s is %s. "
                      "Blender converts nothing here." % (chosen[0].name, kind(chosen[0])))
    if hair and target in ('CURVE', 'POINTCLOUD'):
        return ("Blender has no conversion of hair to a %s: it applied the modifiers of %s and kept hair curves."
                % ('curve' if target == 'CURVE' else 'point cloud', named(hair)))
    return None


def _makes_curves(obj):
    if obj.type in ('CURVE', 'FONT', 'CURVES', 'GREASEPENCIL'):
        return True
    if obj.type != 'MESH' or not any(m.type == 'NODES' for m in obj.modifiers):
        return False
    curves = _evaluated_hair(obj)[1]
    return curves is not None and len(curves.curves) > 0


# --------------------------------------------------------------------------
# The operator search

# Of hair's own operators, the ones that work on points only
# (`editable_curves_point_domain_poll`), and the ones that need the mesh the
# hair grows on (`editable_curves_with_surface_poll`).
_ON_POINTS = ('curves.select_ends', 'curves.select_less', 'curves.select_linked', 'curves.select_more')
_ON_SURFACE = ('curves.convert_to_particle_system', 'curves.snap_curves_to_surface')
_FROM_PARTICLES = 'curves.convert_from_particle_system'
# It measures through a 3D View (`_blenderkit_sync._interface_context`).
GROW = 'sculpt_curves.select_grow'


def before(path, values, mode=None):
    """What the operator search asks before it runs `path`
    (`_blenderkit_sync.run_operator`): the menus' own checks, and for hair's
    operators why Blender's poll would refuse them, which it does not say.
    `mode` is the one Blender is in. Returns what to `say` once it has run."""
    if path == 'object.quick_fur':
        return quick_fur(mode)
    if path in ('object.quick_smoke', 'object.quick_liquid'):
        return quick_fluid(_name(path), mode)
    if path == 'object.curves_empty_hair_add':
        return empty_hair(mode, _name(path))
    if path == 'curves.surface_set':
        return attach(mode, _name(path))
    if path == 'object.convert':
        return convert(values.get('target', 'MESH'))
    if path in ('object.shade_smooth', 'object.shade_flat'):
        return shade(_name(path))
    if path == 'object.origin_set':
        return origin(values.get('type', 'GEOMETRY_ORIGIN'))
    if path == 'object.make_links_data':
        return link_data(values.get('type', 'OBDATA'))
    if path == _FROM_PARTICLES:
        return _hair_particles(path)
    if path.startswith(('curves.', 'sculpt_curves.')):
        return _hair_operator(path)
    return None


def _name(path):
    module, name = path.split('.', 1)
    return getattr(getattr(bpy.ops, module), name).get_rna_type().name


def _hair_particles(path):
    """This one makes hair of the active object's particles: with none it
    answers CANCELLED, and of particles that are not hair it makes an object
    with no hairs."""
    what, active = _name(path), _active()
    held = getattr(active, 'particle_systems', None)
    system = held.active if held else None
    if system is None or system.settings.type != 'HAIR':
        raise Refusal("%s makes hair curves of the active object's hair particle system, and %s. Select the "
                      "object that has one first."
                      % (what, 'no object is active' if active is None else active.name + ' has none'))


def _hair_operator(path):
    what, active = _name(path), _active()
    if active is None or active.type != 'CURVES':
        raise Refusal("%s works on hair, and %s. Select a hair curves object first."
                      % (what, 'no object is active' if active is None else '%s is %s' % (active.name, kind(active))))
    if path in _ON_POINTS and active.data.selection_domain != 'POINT':
        raise Refusal("%s works on points, and %s selects whole curves. In its Sculpt Mode, set the selection to "
                      "Control Point first." % (what, active.name))
    if path in _ON_SURFACE and (active.data.surface is None or active.data.surface.type != 'MESH'):
        raise Refusal("%s needs the mesh the hair grows on, and %s has none. Select %s, then the mesh last, and "
                      "choose Object ▸ Parent ▸ Object (Attach Curves to Surface)."
                      % (what, active.name, active.name))
    if path == 'curves.convert_to_particle_system':
        return "%s has a particle system with the hair, which this app's 3D View does not draw." \
            % active.data.surface.name
    if path == GROW:
        if 'offset' not in bpy.ops.sculpt_curves.select_grow.get_rna_type().properties:
            raise Refusal("%s follows a mouse in this build of Blender. Use Select More in its place." % what)
        import _blenderkit_curvesculpt
        some, every = _blenderkit_curvesculpt._selected(active.data)
        if every or not some:
            raise Refusal("%s spreads the selection to the hair beside it, and %s of %s is selected. Select some "
                          "of it first." % (what, 'all' if every else 'none', active.name))
    return None
