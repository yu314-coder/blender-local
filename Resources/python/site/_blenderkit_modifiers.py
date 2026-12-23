"""The buttons of the modifier rows round 4, group 8 added — Surface Deform's
and Mesh Deform's Bind, Data Transfer's Generate Data Layers, the Hook's and
the Skin's operators — and Add Modifier's node groups, each checked before
Blender runs it and refused in a sentence the banner shows.

Measured in desktop Blender 5.2.1 with the app's context (its undo push,
`gpu.init()`, the window and screen with no area, as the Operator Search and
the panel's buttons run), probe in round 4 group 8's notes:

  * Bind is a toggle. `surfacedeform_bind` and `meshdeform_bind` with the
    modifier's name bind an unbound modifier and unbind a bound one, and both
    answer FINISHED with nothing to bind to, leaving it unbound. Run in Edit
    Mode, Surface Deform's answered FINISHED and left a bound modifier
    unbound: Blender binds at the next evaluation, which Edit Mode does not
    run for the modifier. So both run in Object Mode, and what Blender holds
    afterwards (`is_bound`) is checked against what was asked.
  * Mesh Deform's bind is priced by its Precision: on the cube inside a 4 m
    cube cage, precision 2 to 4 bound in 0.0 to 0.03 s, 5 (Blender's default)
    in 3.2 s, and 6 had not finished after 120 s. The app runs it on the main
    thread, so 6 and above are refused.
  * Hook's Reset, Recenter, Select and Assign pass their poll only in Edit
    Mode (Blender's panel shows them only there); in Object Mode, even with
    the modifier in the context, the poll fails ("context is incorrect").
    Assign takes the selected vertices: with x > 0 selected, 4, 5, 6 and 7.
  * The Skin's Mark Root, Mark Loose, Clear Loose and Equalize Radii are Edit
    Mode operators on the selected vertices; Create Armature runs in Object
    Mode and adds an armature with an Armature modifier on the mesh.
  * Data Transfer's Generate Data Layers (`datalayout_transfer`) runs in
    Object Mode and makes the destination's layers (the source's "Top" group
    on the cube, weights 1.0 on the four top vertices after it).
"""

import bpy

# Mesh Deform's Precision above which Bind is refused (measured above).
MESH_DEFORM_MAX_PRECISION = 5

_EDIT_MODE_OPS = {
    'hook_reset': ('HOOK', 'hook_reset', 'Reset'),
    'hook_recenter': ('HOOK', 'hook_recenter', 'Recenter'),
    'hook_select': ('HOOK', 'hook_select', 'Select'),
    'hook_assign': ('HOOK', 'hook_assign', 'Assign'),
    'skin_root': ('SKIN', 'skin_root_mark', 'Mark Root'),
    'skin_loose_mark': ('SKIN', 'skin_loose_mark_clear', 'Mark Loose'),
    'skin_loose_clear': ('SKIN', 'skin_loose_mark_clear', 'Clear Loose'),
    'skin_equalize': ('SKIN', 'skin_radii_equalize', 'Equalize Radii'),
}
_OBJECT_MODE_OPS = {
    'bind_surface': ('SURFACE_DEFORM', 'surfacedeform_bind', 'Bind'),
    'bind_mesh': ('MESH_DEFORM', 'meshdeform_bind', 'Bind'),
    'generate': ('DATA_TRANSFER', 'datalayout_transfer', 'Generate Data Layers'),
    'skin_armature': ('SKIN', 'skin_armature_create', 'Create Armature'),
}
_TYPE_NAMES = {'HOOK': 'Hook', 'SKIN': 'Skin', 'SURFACE_DEFORM': 'Surface Deform',
               'MESH_DEFORM': 'Mesh Deform', 'DATA_TRANSFER': 'Data Transfer'}


def _is_real_blender():
    return hasattr(bpy.ops.object.mode_set, 'get_rna_type')


def _modifier(name, kind, what):
    obj = bpy.context.view_layer.objects.active
    if obj is None:
        raise RuntimeError(what + " needs an active object.")
    modifier = obj.modifiers.get(name)
    if modifier is None or modifier.type != kind:
        raise RuntimeError("%s has no %s modifier called %r." % (obj.name, _TYPE_NAMES[kind], name))
    return obj, modifier


def run(op, name):
    """One of the buttons above on the active object's modifier `name`.
    Returns a sentence saying what Blender holds afterwards."""
    if not _is_real_blender():
        raise RuntimeError("This runs in Blender, which the simulator does not have.")
    if op in _EDIT_MODE_OPS:
        return _edit_mode_op(op, name)
    if op in _OBJECT_MODE_OPS:
        return _object_mode_op(op, name)
    raise RuntimeError("No modifier button %r" % (op,))


def _edit_mode_op(op, name):
    kind, operator, label = _EDIT_MODE_OPS[op]
    what = "%s %s" % (_TYPE_NAMES[kind], label)
    obj, modifier = _modifier(name, kind, what)
    if obj.mode != 'EDIT':
        raise RuntimeError(what + " works in Edit Mode, on the selected vertices, as Blender's "
                           + _TYPE_NAMES[kind] + " panel shows it. Press Tab first.")
    function = getattr(bpy.ops.object, operator)
    arguments = {}
    if kind == 'HOOK':
        arguments['modifier'] = name
        if op in ('hook_reset', 'hook_recenter') and modifier.object is None:
            raise RuntimeError(what + " needs the Hook's Object: pick one first.")
    if op == 'skin_loose_mark':
        arguments['action'] = 'MARK'
    if op == 'skin_loose_clear':
        arguments['action'] = 'CLEAR'
    result = function(**arguments)
    if 'FINISHED' not in result:
        raise RuntimeError("Blender did not run %s (%s)." % (what, ', '.join(sorted(result))))
    if op == 'hook_assign':
        obj.update_from_editmode()
        return "%s moves %d vertices" % (name, len(modifier.vertex_indices))
    return what


def _object_mode_op(op, name):
    kind, operator, label = _OBJECT_MODE_OPS[op]
    what = "%s %s" % (_TYPE_NAMES[kind], label)
    obj, modifier = _modifier(name, kind, what)
    was_bound = getattr(modifier, 'is_bound', None)
    if kind == 'SURFACE_DEFORM' and not was_bound and modifier.target is None:
        raise RuntimeError("Surface Deform binds to its Target, and %s has none. Pick a mesh first."
                           % name)
    if kind == 'MESH_DEFORM' and not was_bound:
        if modifier.object is None:
            raise RuntimeError("Mesh Deform binds to its Object, the cage, and %s has none. "
                               "Pick a mesh first." % name)
        if modifier.precision > MESH_DEFORM_MAX_PRECISION:
            raise RuntimeError(
                "Mesh Deform's Bind at Precision %d is refused here: on a desktop Mac Blender "
                "bound a cube in a cube cage at Precision 5 in 3.2 s and had not finished at 6 "
                "after two minutes, with the app frozen meanwhile. Lower Precision to %d or less."
                % (modifier.precision, MESH_DEFORM_MAX_PRECISION))
    if kind == 'DATA_TRANSFER' and modifier.object is None:
        raise RuntimeError("Generate Data Layers copies the Source's layers, and %s has no "
                           "Source. Pick a mesh first." % name)
    if was_bound is not None and not was_bound and not modifier.show_viewport:
        # Blender binds when it next evaluates the modifier, which it does not
        # while the modifier is hidden: measured, Bind on a hidden Surface
        # Deform answered FINISHED and left it unbound.
        raise RuntimeError("%s binds when Blender evaluates it, which it does not while Show in "
                           "Viewport is off. Turn it on first." % name)
    import _blenderkit_multires
    start = _blenderkit_multires._leave_for_object_mode(obj, what)
    try:
        function = getattr(bpy.ops.object, operator)
        result = function(modifier=name)
        if 'FINISHED' not in result:
            raise RuntimeError("Blender did not run %s (%s)." % (what, ', '.join(sorted(result))))
        if was_bound is not None:
            # Blender binds at the next evaluation.
            bpy.context.view_layer.update()
            obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
            bound = modifier.is_bound
            if not was_bound and not bound:
                if kind == 'SURFACE_DEFORM':
                    raise RuntimeError(
                        "Blender did not bind %s to %s. Its Surface Deform refuses a target with "
                        "concave faces, overlapping faces or edges shared by more than two faces, "
                        "or one that does not reach the mesh." % (obj.name, modifier.target.name))
                raise RuntimeError("Blender did not bind %s to the cage %s: the cage must "
                                   "enclose the mesh and be closed." % (obj.name, modifier.object.name))
            return ("%s is bound" if bound else "%s is unbound") % name
        return what
    finally:
        if start != 'OBJECT' and bpy.context.view_layer.objects.active is not None:
            try:
                bpy.ops.object.mode_set(mode=start)
            except RuntimeError:
                pass


# --------------------------------------------------------------------------
# Add Modifier's node groups
#
# Blender's own modifiers made of nodes: the rows its Add Modifier menus end
# with (their asset catalogs) and the three Generate draws by name
# (`operator_modifier_add_asset`). Each is a node group in one of three files
# of Blender's Essentials library, which the app ships. Blender's operator for
# them, `object.modifier_add_node_group`, looks the group up in an asset list
# that loads in the background: in desktop 5.2.1 its first call of a session
# answered "Asset loading is unfinished" and added nothing. So a group is read
# from its file, linked and packed, as `object.quick_fur` reads the ones it
# uses, and the modifier is given what the operator gives it.
GROUP_FILES = {
    'geometry_nodes_essentials.blend': (
        'Array', 'Capture Rest Geometry', 'Curve to Tube', 'Geometry Input', 'Instance on Elements',
        'Randomize Transforms', 'Scatter on Surface', 'Smooth by Angle'),
    'procedural_hair_node_assets.blend': (
        'Attach Hair Curves to Surface', 'Blend Hair Curves', 'Braid Hair Curves', 'Clump Hair Curves',
        'Create Guide Index Map', 'Curl Hair Curves', 'Displace Hair Curves', 'Duplicate Hair Curves',
        'Frizz Hair Curves', 'Generate Hair Curves', 'Hair Curves Noise', 'Interpolate Hair Curves',
        'Redistribute Curve Points', 'Restore Curve Segment Length', 'Roll Hair Curves', 'Rotate Hair Curves',
        'Set Hair Curve Profile', 'Shrinkwrap Hair Curves', 'Smooth Hair Curves', 'Straighten Hair Curves',
        'Trim Hair Curves'),
    'geometry_nodes_dynamics_assets.blend': (
        'Cloth Dynamics (Experimental)', 'Collider', 'Hair Dynamics'),
}
GROUPS = {name: file for file, names in GROUP_FILES.items() for name in names}

# The groups the vertex budget cannot count yet, each with what does the same
# meanwhile. The menu greys the same ones out (`ModifierCatalog.uncounted`).
UNCOUNTED = {
    'Array': "On a mesh or a curve, Array (Legacy) does the same.",
    'Curve to Tube': "On a curve, a Depth in its Bevel panel does the same.",
    'Scatter on Surface': "A Geometry Nodes group with Distribute Points on Faces and Instance on Points does the same.",
    'Geometry Input': "A Geometry Nodes group with an Object Info node does the same.",
    'Instance on Elements': "A Geometry Nodes group with an Instance on Points node does the same.",
    'Cloth Dynamics (Experimental)': "On a mesh, Cloth under Physics does the same.",
}
# Object types whose node groups the budget does not count at all.
_NOT_COUNTED_ON = {'EMPTY': "an empty", 'POINTCLOUD': "a point cloud"}


def add_asset(name):
    """Add Modifier ▸ one of Blender's node groups, on the active object. It
    is priced before it is added, and a group refused is taken out of the file
    again. Returns the modifier's name."""
    if name not in GROUPS:
        raise RuntimeError("Add Modifier has no %r row" % (name,))
    if not _is_real_blender():
        raise RuntimeError("This runs in Blender, which the simulator does not have.")
    if name in UNCOUNTED:
        raise RuntimeError("%s cannot be added yet: the app counts what a modifier makes before Blender "
                           "builds it, and cannot count this one. %s" % (name, UNCOUNTED[name]))
    obj = _takes_groups(name)
    before = _held()
    try:
        return _add_group(obj, _load_group(name), pinned=name == 'Hair Dynamics')
    except Exception:
        bpy.data.batch_remove([block for block in _blocks() if block.session_uid not in before])
        raise


def add_group(name):
    """Add Modifier ▸ Unassigned ▸ one of the file's own node groups."""
    group = next((g for g in _own_groups() if g.name == name), None)
    if group is None:
        raise RuntimeError("The file has no modifier node group called %r." % (name,))
    return _add_group(_takes_groups(name), group)


def own_groups():
    """The names Add Modifier ▸ Unassigned lists."""
    return [group.name for group in _own_groups()]


def _own_groups():
    """The file's modifier node groups that are nobody's asset
    (`unassigned_local_poll` in add_modifier_assets.cc)."""
    return [g for g in bpy.data.node_groups if g.bl_idname == 'GeometryNodeTree' and g.is_modifier
            and g.asset_data is None and g.library_weak_reference is None]


def _takes_groups(name):
    obj = bpy.context.view_layer.objects.active
    if obj is None:
        raise RuntimeError("Add Modifier needs an active object.")
    if obj.library is not None:
        raise RuntimeError(obj.name + " is linked from a library and cannot be edited here.")
    if obj.type in _NOT_COUNTED_ON:
        raise RuntimeError("%s cannot be added to %s yet: the app counts what a modifier makes before Blender "
                           "builds it, and cannot count that on %s. Add it to a mesh or a curve instead."
                           % (name, obj.name, _NOT_COUNTED_ON[obj.type]))
    return obj


def _load_group(name):
    import os
    path = os.path.join(bpy.utils.system_resource('DATAFILES'), 'assets', 'nodes', GROUPS[name])
    if not os.path.isfile(path):
        raise RuntimeError("%s is in Blender's %s, which this copy of the app is missing. Install the app "
                           "again." % (name, GROUPS[name]))
    # The group the file already has comes back where it has it.
    with bpy.data.libraries.load(path, link=True, pack=True, set_fake=False) as (source, wanted):
        if name not in source.node_groups:
            raise RuntimeError("Blender's %s has no %s." % (GROUPS[name], name))
        wanted.node_groups = [name]
    return wanted.node_groups[0]


def _add_group(obj, group, pinned=False):
    """What `modifier_add_asset_exec` makes: a modifier named after its group,
    without the Node Group row, and with the Manage panel where the group asks
    for it. Hair Dynamics is `pinned` to last, as Quick Fur and Empty Hair pin
    it: a modifier added later goes above it."""
    import _blenderkit_budget as budget
    prices = budget.Prices()
    try:
        prices.added[budget._pointer(obj)] = [
            ('new', budget.Virtual('NODES', name=group.name, settings={'node_group': group}))]
        budget._judge([obj] + [o for o in budget.affected([obj], prices) if o != obj], prices,
                      "Add Modifier ▸ " + group.name,
                      "Add it to a lighter mesh, or lower what the modifiers above it make.")
    finally:
        prices.close()
    modifier = obj.modifiers.new(group.name, 'NODES')
    if modifier is None:
        raise RuntimeError("Blender adds no Geometry Nodes modifier to %s." % obj.name)
    modifier.node_group = group
    modifier.show_group_selector = False
    modifier.show_manage_panel = group.show_modifier_manage_panel
    if pinned:
        modifier.use_pin_to_last = True
    obj.modifiers.active = modifier
    return modifier.name


def _blocks():
    """What loading a node group can bring in: groups, and their libraries."""
    return list(bpy.data.node_groups) + list(bpy.data.libraries)


def _held():
    return {block.session_uid for block in _blocks()}
