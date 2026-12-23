"""What Blender's own hair node groups make, for the vertex budget.

Quick Fur, Empty Hair and Add Modifier ▸ Hair are node groups of Blender's
essentials (`datafiles/assets/nodes/procedural_hair_node_assets.blend` and the
two files beside it). `_blenderkit_nodecount` counts a group node by node and
refuses what hangs on a field, and these are made of fields: measured in
desktop 5.2.1 with the app's modules loaded, `object.quick_fur()` was refused
at Capture Rest Geometry and left an empty hair object with its modifiers
hidden, 19 of the 21 hair groups were refused, and once a mesh carried Capture
Rest Geometry every later modifier on it was refused too.

But the groups are Blender's and their files are the app's own, so what each
makes is known. Measured on 10,000 hairs in desktop 5.2.1:

  * Generate Hair Curves keeps what it is given and adds Density × the
    surface's area × Viewport Amount hairs of Control Points points each;
  * Interpolate Hair Curves replaces its guides by as many hairs, each with
    its guides' points (Poisson Disk made 3% more than the area says);
  * Duplicate Hair Curves makes 1 + Amount of what it is given;
  * Curl and Braid Hair Curves (Subdivision) and Roll Hair Curves (its own)
    turn each segment into 2^Subdivision;
  * the others move, mark or shorten the points they are given.

The area is the surface mesh's own, unscaled and before its modifiers: a
surface scaled by 2, under a Subdivision Surface or displaced to twice its
size kept its 1,003 hairs (Resting Surface on, as Quick Fur has it).

A group counts as Blender's while it is linked and packed from one of the
three files (`bundled`), or is a copy of one, node for node (`name_of`): Append
makes the groups it brings the file's own. An edited copy has the same name and
could make anything, and goes to the node counter like any other."""

import math
import os

FILES = frozenset(('procedural_hair_node_assets.blend', 'geometry_nodes_essentials.blend',
                   'geometry_nodes_dynamics_assets.blend'))

# The groups that make no more points than they are given.
KEEPS = frozenset((
    'Attach Hair Curves to Surface', 'Blend Hair Curves', 'Clump Hair Curves', 'Create Guide Index Map',
    'Displace Hair Curves', 'Frizz Hair Curves', 'Hair Curves Noise', 'Redistribute Curve Points',
    'Restore Curve Segment Length', 'Rotate Hair Curves', 'Set Hair Curve Profile', 'Shrinkwrap Hair Curves',
    'Smooth Hair Curves', 'Straighten Hair Curves', 'Trim Hair Curves',
    'Capture Rest Geometry', 'Hair Dynamics', 'Collider'))
# Those of them that only mark the geometry: its shape too stays as it was.
MARKS = frozenset(('Capture Rest Geometry', 'Collider'))
# The groups that split each segment into 2^s, and the input that is s.
SUBDIVIDES = {'Curl Hair Curves': 'Input_5', 'Braid Hair Curves': 'Input_5', 'Roll Hair Curves': 'Input_13'}
GENERATE, INTERPOLATE, DUPLICATE = 'Generate Hair Curves', 'Interpolate Hair Curves', 'Duplicate Hair Curves'
# Generate's and Interpolate's inputs: the same identifiers in both.
_DENSITY, _AMOUNT, _RESTING = 'Input_15', 'Input_17', 'Input_12'
_CONTROL_POINTS, _COPIES, _SOURCE, _SURFACE = 'Input_27', 'Input_2', 'Socket_3', 'Input_2'
COUNTED = KEEPS | frozenset(SUBDIVIDES) | {GENERATE, INTERPOLATE, DUPLICATE}

# Hairs a mesh gets at each of Quick Fur's densities, and the points of each
# (`object_quick_effects.py`: `count`, and Generate's Control Points as it is).
QUICK_FUR = {'LOW': 1000, 'MEDIUM': 10000, 'HIGH': 100000}
QUICK_FUR_POINTS = 12
# A subdivision past this is past any count a device holds.
_MOST_LEVELS = 40


class Varies(Exception):
    """What a count hangs on is known only once Blender has run: the words
    say what it is, and `instead` what to do about it."""

    def __init__(self, words, instead="give it a constant value"):
        super().__init__(words)
        self.instead = instead


def bundled(tree):
    """Whether `tree` is one of Blender's own groups as its file has it."""
    if tree is None or not getattr(tree, 'is_linked_packed', False):
        return False
    library = getattr(tree, 'library', None)
    return library is not None and os.path.basename(getattr(library, 'filepath', '')) in FILES


# --------------------------------------------------------------------------
# Copies of Blender's groups
#
# Desktop 5.2.1: a furred ball appended from another file came in with 29 of its
# node groups local, and every one of them was refused, so its modifiers stayed
# hidden and a file saved with such copies could be neither moved nor rendered.

# What each local group read so far is, by its session id: (the name of
# Blender's it carries, its digest, the session ids of it and the local groups
# in it).
_copies = {}
# The digests taken for Blender's: its own files', and those of copies whose
# object Blender holds as this module counts it (`trust`).
_digests = {}
_read_files = set()
# Settings of a node that only say how it is drawn.
_DRAWN = frozenset(('rna_type', 'location', 'location_absolute', 'width', 'height', 'dimensions', 'color',
                    'use_custom_color', 'label', 'select', 'hide', 'parent', 'color_tag', 'warning_propagation',
                    'show_options', 'show_preview', 'show_texture', 'internal_links', 'inputs', 'outputs'))
_settings = {}


def _file_of(name):
    return {'Capture Rest Geometry': 'geometry_nodes_essentials.blend',
            'Collider': 'geometry_nodes_dynamics_assets.blend',
            'Hair Dynamics': 'geometry_nodes_dynamics_assets.blend'}.get(name, 'procedural_hair_node_assets.blend')


def carried(tree):
    """The name of Blender's that a local group carries ("Interpolate Hair
    Curves.001" too), or None."""
    if tree is None or getattr(tree, 'library', None) is not None:
        return None
    name = tree.name
    stem, dot, number = name.rpartition('.')
    if dot and number.isdigit() and len(number) >= 3:
        name = stem
    return name if name in COUNTED else None


def _written(struct, digests, depth=0):
    """The settings of `struct` as plain values, two structs deep."""
    import bpy
    rna = struct.bl_rna
    key = (rna.identifier, rna.as_pointer())
    known = _settings.get(key)
    if known is None:
        known = _settings[key] = [(p.identifier, p.type) for p in rna.properties
                                  if p.identifier not in _DRAWN
                                  and (p.type in ('POINTER', 'COLLECTION') or not p.is_readonly)]
    out = []
    for name, kind in known:
        value = getattr(struct, name, None)
        if value is None:
            continue
        if kind == 'COLLECTION':
            value = [_written(item, digests, depth + 1) for item in value] if depth < 3 else len(value)
        elif kind == 'POINTER':
            if isinstance(value, bpy.types.NodeTree):
                value = digest(value, digests)
            elif isinstance(value, (bpy.types.ID, bpy.types.Node)):
                value = value.name
            elif depth < 3:
                value = _written(value, digests, depth + 1)
            else:
                continue
        elif isinstance(value, set):
            value = sorted(value)
        elif not isinstance(value, (str, int, float, bool)) and hasattr(value, '__len__'):
            value = [list(row) if hasattr(row, '__len__') else row for row in value]
        out.append((name, value))
    return out


def digest(tree, digests=None):
    """What `tree` is made of, in one word: the same for a group and a copy of
    it wherever its nodes were moved to, another for any node, link or value
    changed. `digests` keeps those of the groups inside it."""
    import hashlib
    digests = {} if digests is None else digests
    key = tree.session_uid or tree.as_pointer()
    if key in digests:
        return digests[key]
    digests[key] = ''                               # a group inside itself
    nodes = sorted((node.name, node.bl_idname, repr(_written(node, digests)),
                    repr([(s.identifier, None if s.is_linked else _written(s, digests, 2)) for s in node.inputs]))
                   for node in tree.nodes if node.bl_idname != 'NodeFrame')
    links = sorted((link.from_node.name, link.from_socket.identifier, link.to_node.name, link.to_socket.identifier,
                    link.is_muted) for link in tree.links)
    face = [_written(item, digests, 1) for item in tree.interface.items_tree]
    digests[key] = hashlib.sha1(repr((nodes, links, face)).encode()).hexdigest()
    return digests[key]


def _read_blenders(name):
    """The digests of the groups in Blender's own file that has `name`, read
    beside the user's file and not into it."""
    import bpy
    file = _file_of(name)
    if file in _read_files:
        return
    _read_files.add(file)
    path = os.path.join(bpy.utils.system_resource('DATAFILES'), 'assets', 'nodes', file)
    if not os.path.isfile(path):
        return
    try:
        with bpy.data.temp_data() as beside:
            with beside.libraries.load(path, link=False) as (source, wanted):
                wanted.node_groups = [n for n in source.node_groups if n in COUNTED and _file_of(n) == file]
            for group in wanted.node_groups:
                if group is not None:
                    _digests[digest(group)] = group.name
    except Exception as error:                      # noqa: BLE001 - then copies are not taken for Blender's
        print("[Blender Local] Blender's hair groups could not be read to compare: %s" % error)


def _copy(tree):
    """(the name of Blender's that `tree` carries, its digest, the local groups
    in it), read once until `forget`; None for any other group."""
    name = carried(tree)
    if name is None:
        return None
    known = _copies.get(tree.session_uid)
    if known is None:
        inside, stack = set(), [tree]
        while stack:
            group = stack.pop()
            if group.library is None and group.session_uid not in inside:
                inside.add(group.session_uid)
                stack.extend(n.node_tree for n in group.nodes if getattr(n, 'node_tree', None) is not None)
        known = _copies[tree.session_uid] = (name, digest(tree), frozenset(inside))
    return known


def forget():
    """A node group changed, or a file came in: the copies are read again."""
    _copies.clear()


def name_of(tree):
    """The name of Blender's own group `tree` is, linked from its file or a
    copy of it; None for any other."""
    if bundled(tree):
        return tree.name
    known = _copy(tree)
    if known is None:
        return None
    if known[1] not in _digests:
        _read_blenders(known[0])
    return known[0] if _digests.get(known[1]) == known[0] else None


def unproven(tree):
    """The digest of a copy that is not what Blender's file has under its name
    (an earlier Blender's, or an edited one), or None."""
    return _copy(tree)[1] if carried(tree) is not None and name_of(tree) is None else None


def trust(tree, trusted=True):
    """Takes a copy for the group whose name it carries, or no longer does."""
    name, word, _ = _copy(tree)
    if trusted:
        _digests[word] = name
    else:
        _digests.pop(word, None)


def groups_in(tree):
    """The session ids of a copy and of the local groups in it."""
    known = _copy(tree)
    return known[2] if known is not None else frozenset()


def counted(tree):
    """Whether this module knows what `tree` makes."""
    return name_of(tree) in COUNTED


def marks(tree):
    """Whether `tree` is one of `MARKS`."""
    return name_of(tree) in MARKS


def spread(hairs):
    """The most hairs a random distribution expecting `hairs` makes: each
    face's share is rounded at random, so the sum strays (100 expected gave
    97 to 112; 1,000 gave 1,003 to 1,020)."""
    hairs = max(0.0, float(hairs))
    return hairs + 4.0 * math.sqrt(max(hairs, 1.0)) + 1.0


def setting_of(modifier, tree, identifier, read, input_of):
    """The modifier's input `identifier` as the price's changes leave it; for
    a modifier the price adds, the group's own default."""
    holder = input_of(modifier, identifier)
    if holder is not None:
        if read(holder, 'type') == 'ATTRIBUTE':
            raise Varies("%s's %s is read from an attribute" % (
                getattr(modifier, 'name', tree.name), _name(tree, identifier)))
        return read(holder, 'value')
    for item in tree.interface.items_tree:
        if getattr(item, 'item_type', '') == 'SOCKET' and item.in_out == 'INPUT' and item.identifier == identifier:
            return getattr(item, 'default_value', None)
    return None


def _name(tree, identifier):
    for item in tree.interface.items_tree:
        if getattr(item, 'identifier', None) == identifier and getattr(item, 'in_out', '') == 'INPUT':
            return item.name
    return identifier


def _number(value, least=0.0):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return least
    return number if number == number and number > least else least


class Given:
    """What a hair group is asked to work on: `points` in all, and the
    `longest` curve among them (what an Interpolate gives each of its hairs)."""
    __slots__ = ('points', 'longest')

    def __init__(self, points, longest):
        self.points, self.longest = int(points), int(longest)


_MASK, _METHOD = 'Input_14', {'Interpolate Hair Curves': 'Socket_2', 'Generate Hair Curves': 'Socket_1'}


def _spread_over(name, density, setting, surface):
    # Density Mask multiplies the density, above 1 too. Poisson Disk scatters
    # twice the density and thins it out: at most 1.24 times the density was
    # left (desktop 5.2.1, a sphere, an ico sphere and a grid, 0.02 to 3
    # candidates a triangle; most at one each), 59,303 for 50,000 on 199,200
    # triangles.
    try:
        mask = _number(setting(_MASK), 0.0)
    except Varies:
        mask = setting.most(_MASK) if hasattr(setting, 'most') else float('inf')
    more = 1.3 if str(setting(_METHOD[name])).upper().startswith('POISSON') else 1.0
    return spread(more * density * mask * surface)


def makes(tree, given, setting, area, render=False):
    """`Given` after `tree`, one of Blender's own groups (`counted`):
    `setting(identifier)` reads its inputs and `area(resting, source,
    surface)` the surface's area. A render makes every hair, whatever the
    Viewport Amount."""
    name = name_of(tree)
    if name in KEEPS:
        return Given(given.points, given.longest)
    if name in SUBDIVIDES:
        level = min(_MOST_LEVELS, int(_number(setting(SUBDIVIDES[name]))))
        return Given(given.points << level, given.longest << level)
    if name == DUPLICATE:
        copies = 1 + int(_number(setting(_COPIES)))
        return Given(given.points * copies, given.longest)
    # The rest place hairs on a surface.
    density = _number(setting(_DENSITY))
    amount = 1.0 if render else min(1.0, _number(setting(_AMOUNT)))
    resting = bool(setting(_RESTING))
    if name == GENERATE:
        source, surface = setting(_SOURCE), setting(_SURFACE)
        hairs = _spread_over(name, density * amount, setting, area(resting, source, surface))
        each = max(1, int(_number(setting(_CONTROL_POINTS), 1.0)))
        return Given(given.points + int(hairs * each), max(given.longest, each))
    if not given.points:
        return Given(0, 0)
    hairs = _spread_over(name, density * amount, setting, area(resting, 'Attached', None))
    # Its guides as they are where the surface is missing, and Blender holds them either way.
    return Given(max(given.points, int(hairs * given.longest)), given.longest)


def longest_curve(curves):
    """The points of the longest curve of a Curves data-block (0 for none)."""
    total = len(curves.curves) if curves is not None else 0
    if not total:
        return 0
    try:
        import numpy
        starts = numpy.empty(total + 1, dtype=numpy.int32)
        curves.curve_offset_data.foreach_get('value', starts)
        return int(numpy.diff(starts).max())
    except Exception:                               # noqa: BLE001 - no numpy, or an array RNA has no copy for
        return max(curve.points_length for curve in curves.curves)


def plain_area(mesh):
    """The area of a mesh's own faces, as Generate and Interpolate read it."""
    count = len(mesh.polygons) if mesh is not None else 0
    if not count:
        return 0.0
    try:
        import numpy
        # by triangle, as Blender scatters: a face that is not flat has more
        mesh.calc_loop_triangles()
        areas = numpy.empty(len(mesh.loop_triangles), dtype=numpy.float32)
        mesh.loop_triangles.foreach_get('area', areas)
        total = float(areas.sum(dtype=numpy.float64))
    except ImportError:
        total = float(sum(p.area for p in mesh.polygons))
    return total if total == total else float('inf')


def quick_fur_points(density='MEDIUM', view_percentage=1.0, apply_hair_guides=True, **_):
    """The hair points Quick Fur gives one mesh, at most: its hairs as shown,
    and the guides it generates for them (a hundredth as many, applied to the
    hair object's own data when Apply Hair Guides is on)."""
    hairs = QUICK_FUR.get(density, QUICK_FUR['MEDIUM'])
    shown = 1.05 * spread(hairs * min(1.0, _number(view_percentage)))
    return int((shown + spread(hairs / 100.0)) * QUICK_FUR_POINTS)
