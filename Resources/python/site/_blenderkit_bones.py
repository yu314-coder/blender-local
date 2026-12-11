"""An armature: what the 3D View draws for it, and its bones as the points
Edit Mode and Pose Mode select and move (`_blenderkit_points` asks here).

Measured in desktop 5.2.1 under `-b --factory-startup`:

  * `object.armature_add` makes one bone "Bone", head (0, 0, 0), tail
    (0, 0, 1), and the armature's Display As is Octahedral.

  * In Edit Mode a bone is `EditBone`: `head`, `tail`, `roll`, `select`,
    `select_head`, `select_tail`, `hide`, `parent`, `use_connect`.
    `armature.extrude_move` makes a connected child with only its tail
    selected, and `transform.translate` then moves that tail.

  * In Pose Mode selection is the pose bone's (`PoseBone.select`; `Bone` has
    no `select` in 5.x), and `transform.rotate` turns the selected bones:
    their `rotation_quaternion` changes, the rest pose does not.

`to_mesh()` refuses an armature, so the pass sends its bones as an edge
mesh, the way a lattice goes: each bone Blender's octahedron, its ring a
tenth of the way along and a tenth of the length wide.
"""

from array import array

import bpy

SELECTED = 1
HIDDEN = 2
# Bit 7: a bone's end, so a tap on the line between two picks the bone.
BONE = 128

# Head, the ring's four corners, tail.
_OCTAHEDRON = (0, 1, 0, 2, 0, 3, 0, 4, 1, 2, 2, 3, 3, 4, 4, 1, 1, 5, 2, 5, 3, 5, 4, 5)


def posing(obj):
    return obj is not None and obj.type == 'ARMATURE' and obj.mode == 'POSE'


def editing(obj):
    """Whether the armature's bones are what is being selected and moved."""
    return obj is not None and obj.type == 'ARMATURE' and obj.mode in ('EDIT', 'POSE')


def _hidden(pose_bone):
    return bool(getattr(pose_bone, 'hide', False)) or bool(getattr(pose_bone.bone, 'hide', False))


def _shown(obj, depsgraph=None):
    """(name, matrix, length, bone) of every bone drawn, in the armature's own
    space: the edit bones while editing, the rest pose under Rest Position,
    otherwise the pose as Blender evaluated it (an action or a constraint
    included). `bone` carries the display sizes (`bbone_x`, `head_radius`)."""
    armature = obj.data
    if obj.mode == 'EDIT':
        return [(b.name, b.matrix, b.length, b) for b in armature.edit_bones if not b.hide]
    if armature.pose_position == 'REST' or obj.pose is None:
        return [(b.name, b.matrix_local, b.length, b) for b in armature.bones
                if not getattr(b, 'hide', False)]
    depsgraph = depsgraph or bpy.context.evaluated_depsgraph_get()
    pose = obj.evaluated_get(depsgraph).pose or obj.pose
    return [(p.name, p.matrix, p.bone.length, p.bone) for p in pose.bones if not _hidden(p)]


# A box's corners go round the head, then round the tail.
_BOX = (0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7)
_RING = 8

# Points sent for one bone, by Display As (`paint_bone` counts with it).
_POINTS = {'OCTAHEDRAL': 6, 'STICK': 2, 'WIRE': 2, 'BBONE': 8, 'ENVELOPE': 4 * _RING}


def _points(obj):
    """Points `wire` sends for each bone: its shape's, and four for its axes."""
    return _POINTS.get(obj.data.display_type, 6) + (4 if obj.data.show_axes else 0)


def _shown_names(obj):
    """The bones `wire` draws, in its order."""
    if obj.mode == 'EDIT':
        return [b.name for b in obj.data.edit_bones if not b.hide]
    if obj.data.pose_position == 'REST' or obj.pose is None:
        return [b.name for b in obj.data.bones if not getattr(b, 'hide', False)]
    return [p.name for p in obj.pose.bones if not _hidden(p)]


def wire(obj, depsgraph=None):
    """(positions, lines) the armature is drawn with, or None for no bone.

    By Display As: Octahedral is Blender's octahedron; Stick and Wire a line
    from head to tail; B-Bone a box `bbone_x` by `bbone_z` either side;
    Envelope a ring pair of `head_radius` and of `tail_radius`, joined."""
    from math import cos, sin, pi
    kind = obj.data.display_type
    axes = obj.data.show_axes
    positions, lines = array('f'), array('I')
    for _, matrix, length, bone in _shown(obj, depsgraph):
        k = len(positions) // 3
        x, y, z, origin = (matrix.col[i].xyz for i in range(4))
        tip = origin + y * length
        if kind in ('STICK', 'WIRE'):
            points = (origin, tip)
            edges = (0, 1)
        elif kind == 'BBONE':
            a, b = x * bone.bbone_x, z * bone.bbone_z
            points = tuple(end + u + v for end in (origin, tip)
                           for u, v in ((a, b), (-a, b), (-a, -b), (a, -b)))
            edges = _BOX
        elif kind == 'ENVELOPE':
            points, edges = [], []
            for end, radius in ((origin, bone.head_radius), (tip, bone.tail_radius)):
                for side in (x, z):
                    first = len(points)
                    for step in range(_RING):
                        angle = 2 * pi * step / _RING
                        points.append(end + (side * cos(angle) + y * sin(angle)) * radius)
                        edges += (first + step, first + (step + 1) % _RING)
            # Each ring's two points off the axis, head to tail.
            for ring in (0, _RING):
                for step in (0, _RING // 2):
                    edges += (ring + step, 2 * _RING + ring + step)
        else:
            r = 0.1 * length
            base = origin + y * r
            points = (origin, base + x * r, base + z * r, base - x * r, base - z * r, tip)
            edges = _OCTAHEDRON
        for point in points:
            positions.extend(point)
        lines.extend(k + i for i in edges)
        if axes:
            # Axes: the bone's own X, Y and Z from its tail.
            n = len(points)
            size = 0.25 * length
            for point in (tip, tip + x * size, tip + y * size, tip + z * size):
                positions.extend(point)
            lines.extend(k + n + i for i in (0, 1, 0, 2, 0, 3))
    if not len(positions):
        return None
    return positions, lines


def paint_bone(mesh_name, armature_name, vertex):
    """Weight Paint's Ctrl+click on a bone: the bone drawn with point `vertex`
    of the armature's wire becomes the armature's active and only selected
    bone, and its vertex group the mesh's active one — made if the mesh has
    none by that name, as Blender's first stroke with the bone makes it."""
    mesh = bpy.data.objects[mesh_name]
    armature = bpy.data.objects[armature_name]
    shown = _shown(armature)
    at = int(vertex) // _points(armature)
    if not 0 <= at < len(shown):
        raise RuntimeError("That bone is no longer drawn")
    name = shown[at][0]
    armature.data.bones.active = armature.data.bones[name]
    if armature.pose is not None:
        for pose_bone in armature.pose.bones:
            pose_bone.select = pose_bone.name == name
    group = mesh.vertex_groups.get(name)
    if group is None:
        group = mesh.vertex_groups.new(name=name)
    mesh.vertex_groups.active_index = group.index
    armature.data.update_tag()
    mesh.data.update_tag()
    return name


# ---------------------------------------------------------------------------
# The points

def cage(obj):
    """(positions, flags, lines) for `_blenderkit_points.cage`: two points a
    bone, its head and its tail, joined by a line. In Pose Mode a bone is
    selected whole, and its head carries the selection."""
    positions, flags, lines = array('f'), array('B'), array('I')
    if obj.mode == 'EDIT':
        for i, bone in enumerate(obj.data.edit_bones):
            hidden = (HIDDEN if bone.hide else 0) | BONE
            positions.extend(bone.head)
            positions.extend(bone.tail)
            flags.append((SELECTED if bone.select_head else 0) | hidden)
            flags.append((SELECTED if bone.select_tail else 0) | hidden)
            if not bone.hide:
                lines.extend((2 * i, 2 * i + 1))
    elif obj.mode == 'POSE' and obj.pose is not None:
        # The head is the point: Blender's transform turns a pose bone about
        # its head. The tail is there for the line and is never picked.
        for i, bone in enumerate(obj.pose.bones):
            hidden = _hidden(bone)
            chosen = SELECTED if bone.select else 0
            positions.extend(bone.head)
            positions.extend(bone.tail)
            flags.append(chosen | (HIDDEN if hidden else 0) | BONE)
            flags.append(chosen | HIDDEN | BONE)
            if not hidden:
                lines.extend((2 * i, 2 * i + 1))
    return positions, flags, lines


def select(obj, chosen):
    """Selects exactly the points numbered `chosen`, by `cage`'s numbering.

    Edit Mode: a bone is selected when both its ends are, and a connected
    child's head is its parent's tail — Blender selects the two together."""
    if obj.mode == 'EDIT':
        bones = list(obj.data.edit_bones)
        index = {bone.name: i for i, bone in enumerate(bones)}
        chosen = set(chosen)
        for i, bone in enumerate(bones):
            if bone.use_connect and bone.parent is not None:
                p = index[bone.parent.name]
                if 2 * i in chosen or 2 * p + 1 in chosen:
                    chosen.update((2 * i, 2 * p + 1))
        # The active bone is the one a tap just added, as Blender's click
        # makes the clicked bone active: Make Parent parents to it.
        before = {bone.name for bone in bones if bone.select}
        whole, added = [], []
        for i, bone in enumerate(bones):
            head, tail = 2 * i in chosen, 2 * i + 1 in chosen
            bone.select_head = head
            bone.select_tail = tail
            bone.select = head and tail
            if head and tail:
                whole.append(bone)
                if bone.name not in before:
                    added.append(bone)
        active = obj.data.edit_bones.active
        if added:
            obj.data.edit_bones.active = added[-1]
        elif whole and (active is None or active not in whole):
            obj.data.edit_bones.active = whole[-1]
    else:
        before = {bone.name for bone in obj.pose.bones if bone.select}
        whole, added = [], []
        for i, bone in enumerate(obj.pose.bones):
            bone.select = 2 * i in chosen
            if 2 * i in chosen:
                whole.append(bone.bone)
                if bone.name not in before:
                    added.append(bone.bone)
        active = obj.data.bones.active
        if added:
            obj.data.bones.active = added[-1]
        elif whole and (active is None or active not in whole):
            obj.data.bones.active = whole[-1]
    obj.data.update_tag()


def snapshot(obj):
    if obj.mode == 'EDIT':
        return ('EDIT', [(b.name, tuple(b.head), tuple(b.tail), b.roll) for b in obj.data.edit_bones])
    return ('POSE', [(p.name, tuple(p.location), tuple(p.rotation_quaternion), tuple(p.rotation_euler),
                      tuple(p.rotation_axis_angle), tuple(p.scale)) for p in obj.pose.bones])


def put_back(obj, state):
    mode, saved = state
    if mode == 'EDIT':
        bones = obj.data.edit_bones
        if obj.mode != 'EDIT' or [b.name for b in bones] != [s[0] for s in saved]:
            raise RuntimeError("the armature changed during the drag")
        for bone, (_, head, tail, roll) in zip(bones, saved):
            bone.head, bone.tail, bone.roll = head, tail, roll
    else:
        bones = obj.pose.bones
        if obj.mode != 'POSE' or [p.name for p in bones] != [s[0] for s in saved]:
            raise RuntimeError("the armature changed during the drag")
        for bone, (_, location, quaternion, euler, axis_angle, scale) in zip(bones, saved):
            bone.location = location
            bone.rotation_quaternion = quaternion
            bone.rotation_euler = euler
            bone.rotation_axis_angle = axis_angle
            bone.scale = scale
    obj.data.update_tag()


def shape(obj):
    """What a menu row can change besides the points: the bones and their
    parents, for `_blenderkit_points.fingerprint`."""
    if obj.mode == 'EDIT':
        return tuple((b.name, b.parent.name if b.parent else '', b.use_connect, b.hide,
                      b.select_head, b.select_tail) for b in obj.data.edit_bones)
    return tuple((p.name, p.select) for p in obj.pose.bones)


def _numbers(values):
    return ','.join('%.6g' % v for v in values)


def record(obj):
    """The armature's settings for the Data tab and its active bone's for the
    Bone tab, by Blender's names."""
    data = obj.data
    editing_bones = obj.mode == 'EDIT'
    active = data.edit_bones.active if editing_bones else data.bones.active
    values = [('display_type', data.display_type), ('pose_position', data.pose_position),
              ('show_names', data.show_names), ('show_axes', data.show_axes),
              ('show_in_front', obj.show_in_front),
              ('shown_names', '\t'.join(_shown_names(obj))), ('bone_points', _points(obj)),
              ('bones', len(data.edit_bones) if editing_bones else len(data.bones)),
              ('posing', obj.mode == 'POSE'),
              ('active', active.name if active is not None else '')]
    # The header's Options (X-Axis Mirror, Auto IK) and the Data tab's Bone
    # Collections: name, visible, solo, and whether the active bone is in it.
    values += [('opt.use_mirror_x', data.use_mirror_x)]
    if obj.pose is not None:
        for prop in ('use_mirror_x', 'use_auto_ik'):
            if hasattr(obj.pose, prop):
                values.append(('opt.pose.' + prop, getattr(obj.pose, prop)))
    groups = getattr(data, 'collections_all', None)
    if groups is not None:
        held = set()
        if active is not None:
            held = {c.name for c in active.collections}
        values.append(('collections', '\t'.join(
            '%s\x1f%d\x1f%d\x1f%d' % (c.name, c.is_visible, getattr(c, 'is_solo', False), c.name in held)
            for c in groups)))
        chosen = data.collections.active
        values.append(('active_collection', chosen.name if chosen is not None else ''))
    if active is None:
        return values
    names = [b.name for b in (data.edit_bones if editing_bones else data.bones)]
    values += [('bone_editing', editing_bones),
               ('bone_names', '\t'.join(names)),
               ('bone_parent', active.parent.name if active.parent else ''),
               ('bone_connect', active.use_connect),
               ('bone_deform', active.use_deform),
               ('bone_length', '%.6g' % active.length)]
    # The Bone tab's Relations, Deform, Bendy Bones and Viewport Display rows,
    # each by Blender's property name (`bx.<name>`); one this Blender lacks is
    # left out and its row is not drawn.
    for prop in _EXTRAS:
        try:
            value = getattr(active, prop)
        except AttributeError:
            continue
        values.append(('bx.' + prop, value if isinstance(value, (bool, str)) else '%.6g' % value))
    if editing_bones:
        values += [('bone_head', _numbers(active.head)), ('bone_tail', _numbers(active.tail)),
                   ('bone_roll', '%.6g' % active.roll)]
    elif obj.pose is not None and active.name in obj.pose.bones:
        pose = obj.pose.bones[active.name]
        mode = pose.rotation_mode
        rotation = (pose.rotation_quaternion if mode == 'QUATERNION'
                    else pose.rotation_axis_angle if mode == 'AXIS_ANGLE' else pose.rotation_euler)
        for prop in ('lock_location', 'lock_rotation', 'lock_scale'):
            values.append(('bx.' + prop, ','.join('1' if v else '0' for v in getattr(pose, prop))))
        values += [('bone_location', _numbers(pose.location)), ('bone_rotation_mode', mode),
                   ('bone_rotation', _numbers(rotation)), ('bone_scale', _numbers(pose.scale))]
    return values


_EXTRAS = ('use_local_location', 'use_inherit_rotation', 'inherit_scale', 'envelope_distance',
           'envelope_weight', 'use_envelope_multiply', 'head_radius', 'tail_radius', 'bbone_segments', 'hide')
_POSE = {'location', 'rotation_euler', 'rotation_quaternion', 'rotation_axis_angle', 'scale', 'rotation_mode',
         'lock_location', 'lock_rotation', 'lock_scale'}
_EDIT = {'head', 'tail', 'roll', 'length', 'use_connect', 'parent'}


def set_bone(name, prop, value):
    """One field of the Bone tab, written to the active bone: the edit bone in
    Edit Mode, the pose bone's channels otherwise. Head, Tail, Roll, Parent
    and Connected are Edit Mode's alone, as Blender greys them out elsewhere."""
    obj = bpy.data.objects[name]
    if obj.mode == 'EDIT':
        bone = obj.data.edit_bones.active
        if bone is None:
            raise RuntimeError("No active bone")
        if prop in _POSE:
            raise RuntimeError("A bone is posed in Pose Mode")
        if prop == 'parent':
            parent = obj.data.edit_bones.get(value) if value else None
            if value and parent is None:
                raise RuntimeError("No bone named " + value)
            bone.parent = parent
        else:
            setattr(bone, prop, value)
    else:
        bone = obj.data.bones.active
        if bone is None:
            raise RuntimeError("No active bone")
        if prop in _EDIT:
            raise RuntimeError("That is set in Edit Mode")
        if prop in _POSE:
            setattr(obj.pose.bones[bone.name], prop, value)
        else:
            setattr(bone, prop, value)
    obj.data.update_tag()
    obj.update_tag()


def collection(name, action, group='', value=None):
    """The Data tab's Bone Collections panel (`DATA_PT_bone_collections`):
    Blender's operators on the armature's active collection, which `group`
    names first. `action` is add, remove, up, down, assign, unassign, select,
    deselect, active, visible, solo or rename."""
    obj = bpy.data.objects[name]
    data = obj.data
    if group:
        chosen = data.collections_all.get(group)
        if chosen is None:
            raise RuntimeError(obj.name + " has no bone collection called " + group)
        data.collections.active = chosen
    chosen = data.collections.active
    if action == 'add':
        result = bpy.ops.armature.collection_add()
    elif action == 'active':
        return
    elif chosen is None:
        raise RuntimeError("Pick a bone collection first")
    elif action == 'visible':
        chosen.is_visible = bool(value); result = {'FINISHED'}
    elif action == 'solo':
        chosen.is_solo = bool(value); result = {'FINISHED'}
    elif action == 'rename':
        wanted = str(value).strip()
        if not wanted:
            raise RuntimeError("A bone collection needs a name")
        chosen.name = wanted; result = {'FINISHED'}
    elif action == 'remove':
        result = bpy.ops.armature.collection_remove()
    elif action in ('up', 'down'):
        moved = chosen.name
        result = bpy.ops.armature.collection_move(direction=action.upper())
        # Measured in the app's bpy: the move leaves no collection active.
        data.collections.active = data.collections_all.get(moved)
    elif action in ('assign', 'unassign', 'select', 'deselect'):
        if obj.mode not in ('EDIT', 'POSE'):
            raise RuntimeError("Bones are assigned and selected in the armature's Edit Mode or Pose Mode")
        if action in ('assign', 'unassign'):
            bones = obj.data.edit_bones if obj.mode == 'EDIT' else obj.pose.bones
            if not any(b.select for b in bones):
                raise RuntimeError("Select the bones to " + action + " first")
        if action == 'assign':
            result = bpy.ops.armature.collection_assign(name=chosen.name)
        elif action == 'unassign':
            result = bpy.ops.armature.collection_unassign(name=chosen.name)
        else:
            result = getattr(bpy.ops.armature, 'collection_' + action)()
    else:
        raise RuntimeError("No such control: " + action)
    if 'FINISHED' not in result:
        raise RuntimeError("Blender did not do that to the bone collection")
    data.update_tag()
    obj.update_tag()


def set_option(name, prop, value):
    """A header option: `use_mirror_x` on the armature, `pose.use_mirror_x`
    and `pose.use_auto_ik` on its pose."""
    obj = bpy.data.objects[name]
    if prop.startswith('pose.'):
        setattr(obj.pose, prop[5:], bool(value))
    else:
        setattr(obj.data, prop, bool(value))


def deformed(obj):
    """The names of the objects this armature deforms or carries: those with
    an Armature modifier naming it, and its children."""
    names = []
    for other in bpy.context.view_layer.objects:
        if other == obj:
            continue
        if other.parent == obj or any(m.type == 'ARMATURE' and m.object == obj for m in other.modifiers):
            names.append(other.name)
    return names


_KEYED = {'Location': ('location',), 'Rotation': ('rotation',), 'Scale': ('scale',),
          'LocRotScale': ('location', 'rotation', 'scale')}


def insert_keyframe(kind):
    """Pose ▸ Animation ▸ Insert Keyframe on the selected bones, at the
    current frame: Location, Rotation, Scale or all three. A bone's rotation
    is keyed in the channel its Rotation Mode uses."""
    obj = bpy.context.view_layer.objects.active
    if not posing(obj):
        raise RuntimeError("Insert Keyframe on bones works in Pose Mode")
    bones = [p for p in obj.pose.bones if p.select]
    if not bones:
        raise RuntimeError("No bones are selected")
    for bone in bones:
        for channel in _KEYED[kind]:
            if channel == 'rotation':
                channel = {'QUATERNION': 'rotation_quaternion',
                           'AXIS_ANGLE': 'rotation_axis_angle'}.get(bone.rotation_mode, 'rotation_euler')
            bone.keyframe_insert(channel, group=bone.name)
    return len(bones)
