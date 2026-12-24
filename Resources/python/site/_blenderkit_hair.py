"""Hair for the 3D View: the strands of Curves objects, and of a mesh whose
Geometry Nodes make curves, as Blender evaluated them.

One strand is its own points and nothing more: the shader bends it (Blender's
Catmull-Rom, `hair_point` in Shaders.metal). Sending the points Blender
evaluates instead would be 213 MB for Quick Fur at High where its own are 19.

What is handed over (`_blenderkit.sync_hair(name, record, points, strands,
selection)`, HairCurves.swift):

  * `points`: four float32 a point, its place in the object's space and its
    radius;
  * `strands`: for each strand its first point (uint32), how many points it
    has (uint16) and Workbench's random number for its curve (uint16), in an
    order whose every beginning is spread evenly over the surface
    (`display_order`), so a view that draws fewer simply stops earlier;
  * `selection`: Sculpt Mode's, a byte a point, when not everything is
    selected;
  * `record`: JSON. `kind` is 'full', 'keep' (what is empty is what the 3D
    View has already) or 'none'.

It answers False when it is told to keep what it does not have (after a
rename, an undo, a file), and everything is sent."""

import json
import math
import zlib

import bpy

try:
    import _blenderkit
except ImportError:                                 # a host test without the app
    _blenderkit = None

# What the 3D View draws of one object where the app does not say
# (`_blenderkit.hair_limit`): strands, and points.
LIMIT = (100_000, 4_000_000)
# Blender's radius for hair without the attribute (curves.cc).
RADIUS = 0.01
# Strands the mean length is measured on.
_MEASURED = 256

# What the 3D View holds of each object: the checksums of its strand table,
# its points and its selection.
_sent = {}


def limit():
    asked = getattr(_blenderkit, 'hair_limit', None) if _blenderkit is not None else None
    if asked is None:
        return LIMIT
    strands, points = asked() or LIMIT
    return max(1, int(strands)), max(2, int(points))


def display_order(total, shown):
    """The indices of the first `shown` of `total` strands, in an order whose
    every beginning is spread evenly. Strands lie in memory face by face: the
    first tenth of a cube's had 92% of their roots on one face. A step of the
    golden ratio, made coprime with the total, gave each of the six faces 16.4
    to 16.9% of the first tenth; a fixed prime left whole faces bare at some
    counts (3,959, 7,920)."""
    import numpy as np
    step = max(1, int(total * 0.6180339887498949))
    while math.gcd(step, total) != 1:
        step += 1
    return (np.arange(shown, dtype=np.int64) * step) % total


def strand_noise(ids):
    """Workbench's random number for each curve (`integer_noise`, 0 to 2), in
    1/32768ths: it tilts the strand's normal and shades its colour."""
    import numpy as np
    n = ids.astype(np.uint32)
    n = (n >> np.uint32(13)) ^ n
    n = (n * (n * n * np.uint32(60493) + np.uint32(19990303)) + np.uint32(1376312589)) & np.uint32(0x7fffffff)
    return (n >> np.uint32(15)).astype(np.uint16)


def curves_of(obj, depsgraph):
    """(what keeps them alive, the Curves Blender evaluated for `obj`, the Mesh
    it evaluated beside them), None where there are none. A Curves object's
    Geometry Nodes may make a mesh of its hair, a mesh's may grow hair."""
    evaluated = obj.evaluated_get(depsgraph)
    if obj.type == 'CURVES' and not _has_nodes(obj):
        return evaluated, evaluated.data, None
    ask = getattr(evaluated, 'evaluated_geometry', None)
    if ask is None:
        return evaluated, evaluated.data if obj.type == 'CURVES' else None, None
    # Blender frees what these point into with the set itself.
    geometry = ask()
    return (evaluated, geometry), geometry.curves, geometry.mesh


def _has_nodes(obj):
    return any(m.type == 'NODES' and m.show_viewport and m.node_group is not None for m in obj.modifiers)


def grows(obj):
    """Whether the 3D View may have strands to draw for `obj`."""
    return obj.type == 'CURVES' or (obj.type == 'MESH' and _has_nodes(obj))


def _values(attributes, name, count, kinds, dtype, np):
    """An attribute's numbers with its domain, None where there is none such."""
    layer = attributes.get(name)
    if layer is None or layer.data_type not in kinds:
        return None, None
    out = np.empty(len(layer.data), dtype)
    layer.data.foreach_get('value', out)
    return out, layer.domain


def _selection(curves, total, count, offsets, np):
    """Sculpt Mode's selection, a byte a point, or None where all of it is
    selected: a missing `.selection` means everything (Select ▸ All removes
    it), as Blender's own overlay reads it."""
    layer = curves.attributes.get('.selection')
    if layer is None or layer.data_type not in ('FLOAT', 'BOOLEAN'):
        return None
    out = np.empty(len(layer.data), np.float32 if layer.data_type == 'FLOAT' else np.bool_)
    layer.data.foreach_get('value', out)
    picked = np.clip(out.astype(np.float32), 0.0, 1.0)
    if layer.domain == 'CURVE':
        if len(picked) != total:
            return None
        picked = np.repeat(picked, np.diff(offsets))
    if len(picked) != count or bool((picked >= 1.0).all()):
        return None
    return np.round(picked * 255.0).astype(np.uint8)


def _info(obj, total, count, shown):
    """What the panels say of it, whatever else is sent."""
    data = obj.data if obj.type == 'CURVES' else None
    surface = getattr(data, 'surface', None)
    return {'total': total, 'points': count, 'shown': shown, 'data': data.name if data is not None else '',
            'surface': surface.name if surface is not None else '',
            'uv_map': getattr(data, 'surface_uv_map', '') or ''}


def forget(name=None):
    """The next push of `name` (or of everything) sends all of it."""
    if name is None:
        _sent.clear()
    else:
        _sent.pop(name, None)


def push(obj, depsgraph=None, hidden=False):
    """Hands the 3D View `obj`'s strands: during a mirroring pass onto the
    object the pass just pushed, outside one onto the one on screen. Sends only
    what changed. True when it has strands to draw."""
    send = getattr(_blenderkit, 'sync_hair', None) if _blenderkit is not None else None
    if send is None:
        return False
    if depsgraph is None:
        depsgraph = bpy.context.evaluated_depsgraph_get()
    keep, curves, _mesh = (None, None, None) if hidden else curves_of(obj, depsgraph)
    total = 0 if curves is None else len(curves.curves)
    if total == 0:
        # An offset array one long is what an empty one answers, with nothing
        # behind it.
        return _none(obj, send)
    import numpy as np
    count = len(curves.points)
    offsets = np.empty(total + 1, np.int32)
    curves.curve_offset_data.foreach_get('value', offsets)
    # float32 as Blender holds it: a straight copy (0.02 ms where float64 took
    # 8.6, 120,168 points in desktop 5.2.1).
    places = np.empty(count * 3, np.float32)
    curves.position_data.foreach_get('vector', places)
    if not np.isfinite(places).all():
        np.nan_to_num(places, copy=False, nan=0.0, posinf=0.0, neginf=0.0)
    radius, domain = _values(curves.attributes, 'radius', count, ('FLOAT',), np.float32, np)
    if radius is None or domain != 'POINT' or len(radius) != count:
        radius = np.full(count, RADIUS, np.float32)
    elif not np.isfinite(radius).all():
        np.nan_to_num(radius, copy=False, nan=0.0, posinf=0.0, neginf=0.0)
    kinds, _ = _values(curves.attributes, 'curve_type', total, ('INT8',), np.int8, np)
    # Poly curves are straight from point to point; anything else is bent.
    straight = kinds is not None and len(kinds) == total and bool((kinds == 1).all())
    selection = _selection(curves, total, count, offsets, np) if obj.mode == 'SCULPT_CURVES' else None
    most, most_points = limit()
    shown = max(1, min(total, most, int(total * most_points / max(count, 1))))
    shape = depsgraph.scene.render.hair_type
    table_key = (zlib.crc32(offsets), total, count, shown, shape, straight)
    points_key = (zlib.crc32(places), zlib.crc32(radius))
    picked_key = None if selection is None else zlib.crc32(selection)
    record = _info(obj, total, count, shown)
    record.update(shape=shape, straight=straight,
                  low=places.reshape(-1, 3).min(0).tolist(), high=places.reshape(-1, 3).max(0).tolist())
    known = _sent.get(obj.name)
    if known is not None and known[0] == table_key:
        points = b'' if known[1] == points_key else _points(places, radius, offsets, total, shown, np)[0]
        picked, record['selection'] = b'', 'keep'
        if selection is None:
            record['selection'] = 'all'
        elif known[2] != picked_key:
            picked, record['selection'] = _pick(selection, offsets, total, shown, np), 'sent'
        record['kind'], record['length'] = 'keep', known[3]
        if send(obj.name, json.dumps(record), points, b'', picked):
            _sent[obj.name] = (table_key, points_key, picked_key, known[3])
            return True
    points, first, size, order = _points(places, radius, offsets, total, shown, np)
    if not len(size):
        return _none(obj, send)
    strands = np.empty(len(size), dtype=[('first', '<u4'), ('points', '<u2'), ('noise', '<u2')])
    strands['first'], strands['points'], strands['noise'] = first, size, strand_noise(order)
    length = _length(points, first, size, np)
    picked, record['selection'] = b'', 'all'
    if selection is not None:
        picked, record['selection'] = _pick(selection, offsets, total, shown, np), 'sent'
    record['kind'], record['length'], record['shown'] = 'full', length, len(size)
    if send(obj.name, json.dumps(record), points, strands, picked):
        _sent[obj.name] = (table_key, points_key, picked_key, length)
        return True
    return False


def _none(obj, send):
    if _sent.pop(obj.name, None) is None and obj.type != 'CURVES':
        return False                                # a mesh that never had any
    send(obj.name, json.dumps(dict(_info(obj, 0, 0, 0), kind='none')), b'', b'', b'')
    return False


def _index(offsets, total, shown, np):
    """(where each shown point is in Blender's arrays, each shown strand's
    first point among the shown, its points, its curve)."""
    order = display_order(total, shown)
    first = offsets[order].astype(np.int64)
    size = offsets[order + 1] - first
    keep = size >= 2                                # one point draws nothing
    order, first, size = order[keep], first[keep], np.minimum(size[keep], 65535)
    starts = np.zeros(len(size), np.int64)
    if len(size):
        np.cumsum(size[:-1], out=starts[1:])
    return np.repeat(first - starts, size) + np.arange(int(size.sum())), starts, size, order


def _points(places, radius, offsets, total, shown, np):
    index, starts, size, order = _index(offsets, total, shown, np)
    out = np.empty((len(index), 4), np.float32)
    out[:, :3] = places.reshape(-1, 3)[index]
    out[:, 3] = radius[index]
    return out, starts, size, order


def _pick(selection, offsets, total, shown, np):
    return selection[_index(offsets, total, shown, np)[0]]


def _length(points, first, size, np):
    """The mean length of a strand, for how finely the view bends them."""
    n = min(_MEASURED, len(size))
    some = points[:int(size[:n].sum()), :3]
    steps = np.linalg.norm(np.diff(some, axis=0), axis=1)
    steps[first[1:n] - 1] = 0.0                     # from one strand's tip to the next one's root
    return float(steps.sum() / n)


def mesh_of(obj, depsgraph):
    """(positions, normals, triangles, edges) of the mesh a Curves object's
    Geometry Nodes make of its hair (Curve to Mesh, Curve to Tube), as the
    bytes `sync_push` takes; None where they make none."""
    if obj.type != 'CURVES' or not _has_nodes(obj):
        return None
    keep, _curves, mesh = curves_of(obj, depsgraph)
    if mesh is None or not len(mesh.polygons):
        return None
    mesh.calc_loop_triangles()
    from array import array
    from _blenderkit_anim import _read_mesh
    places, normals, triangles = _read_mesh(obj.name, mesh, len(mesh.vertices), len(mesh.loop_triangles))
    edges = array('I', [0]) * (2 * len(mesh.edges))
    mesh.edges.foreach_get('vertices', edges)
    return places.tobytes(), normals.tobytes(), triangles.tobytes(), edges.tobytes()
