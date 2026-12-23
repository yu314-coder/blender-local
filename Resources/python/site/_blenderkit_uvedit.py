"""The UV Editor while a mesh is in Edit Mode: its UVs to draw, select and move.

Blender's UV Editor edits the active UV map of the mesh in Edit Mode, with UV
Sync Selection on — the default in 5.2.1 (`ToolSettings.use_uv_select_sync`
read True under `--factory-startup`): a selection made in the UV Editor shows
in the 3D View, and one made in the 3D View shows here.

Since 5.0 the synced selection is still one per face corner. Measured in
5.2.1 with `bpy.ops.uv.select(location=...)` on the default cube: a click on
the UV at (0.375, 0) selects that one corner, not the vertex's other two
corners elsewhere on the map, and `uv.pin` then pins that one. A click picks
every corner at the same place (`uv_sticky_select_mode`, SHARED_LOCATION), and
the mesh's vertex, edge or face is selected with it. So what is selected here
is the corner's own flag (`BMLoop.uv_select_vert`) while
`BMesh.uv_select_sync_valid` holds, and the mesh's selection once a selection
made in the 3D View has cleared it — by face in face mode, by vertex
otherwise, as `uvedit_uv_select_test` reads it. `_tests` is that rule; taps
and boxes here go through `BMesh.uv_select_foreach_set`, Blender's own
"equivalent to selecting in the UV editor".

Measured in desktop 5.2.1 under `-b --factory-startup`:

  * In Edit Mode the mesh's arrays do not read (`uv_layers.active.uv`
    `foreach_get`: "needed 0"), so the edit BMesh is read, face by face. A UV
    sphere of 130,560 face corners read in 0.07 s.

  * `transform.translate` and the other transform operators move UVs only
    from an Image Editor's region, which the app does not have. Move, Rotate
    and Scale in UV space are one 2 x 3 matrix applied to each selected UV,
    which is exactly what Blender's transform does there with no snapping or
    proportional editing; the canvas previews it with the same matrix.
"""

import base64
import json
from array import array

import bpy

# One byte per face corner.
SELECTED = 1        # its UV is selected
PINNED = 2
FACE_SELECTED = 4
EDGE_SELECTED = 8   # the UV edge from this corner to the face's next
SEAM = 16           # that edge is a seam

# UVs this close are one (`STD_UV_CONNECT_LIMIT`).
_CONNECT = 0.0001


def _edited():
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.type != 'MESH' or obj.mode != 'EDIT':
        raise RuntimeError("The UV Editor edits a mesh in Edit Mode")
    return obj


def _bmesh(obj):
    import bmesh
    bm = bmesh.from_edit_mesh(obj.data)
    return bm, bm.loops.layers.uv.active


def _b64(values):
    return base64.b64encode(values.tobytes()).decode('ascii')


def _modes():
    """(face mode, edge mode) of the mesh's select mode."""
    mode = bpy.context.scene.tool_settings.mesh_select_mode
    return bool(mode[2]), bool(mode[1]) and not mode[2]


def _sticky():
    return bpy.context.scene.tool_settings.uv_sticky_select_mode


def _tests(bm, layer):
    """Whether a corner's UV, the edge from a corner to the next, and a face
    are selected in the UV Editor.

    With a UV selection in step with the mesh's, each is its own flag. After
    a selection made in the 3D View it is the mesh's: by vertex in vertex and
    edge mode; in face mode a selected face's corners and every corner at
    the same place as one (measured with `uv.pin` on a cube with one face
    selected from the mesh: six corners pinned, the face's four and the two
    its neighbour has there)."""
    if _trusted(bm):
        return (lambda l: l.uv_select_vert), (lambda l: l.uv_select_edge), (lambda f: f.uv_select)
    face_mode, edge_mode = _modes()
    if not face_mode:
        return ((lambda l: l.vert.select),
                (lambda l: l.edge.select) if edge_mode
                else (lambda l: l.vert.select and l.link_loop_next.vert.select),
                (lambda f: f.select))
    sticky = _sticky()
    chosen = set()
    for face in bm.faces:
        if not face.select or face.hide:
            continue
        for loop in face.loops:
            chosen.add(loop)
            if sticky == 'DISABLED' or layer is None:
                continue
            uv = loop[layer].uv
            for other in loop.vert.link_loops:
                if other.face.hide or other in chosen:
                    continue
                if sticky == 'SHARED_VERTEX' or _same(other[layer].uv, uv):
                    chosen.add(other)
    return ((lambda l: l in chosen), (lambda l: l in chosen and l.link_loop_next in chosen),
            (lambda f: f.select))


class _Arrays:
    """The edited mesh as arrays, from its evaluated copy.

    A mesh in Edit Mode is a BMesh, read a corner at a time from Python:
    285 ms for the canvas's state at 163,328 corners (measured in the app,
    2026-12-10). Its evaluated copy holds the same elements in the same
    order with the UVs, the pins, the seams and every selection flag as
    attributes, read whole. None of it when the copy is not the mesh's own
    elements (a modifier shown in Edit Mode that rebuilds it)."""

    def __init__(self, obj, bm, layer=None):
        import numpy as np
        self.ok = False
        obj.data.update_tag()
        evaluated = obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
        mesh = evaluated.to_mesh()
        try:
            if mesh is None or (len(mesh.vertices), len(mesh.edges), len(mesh.polygons)) != (
                    len(bm.verts), len(bm.edges), len(bm.faces)):
                return
            nv, ne, nf, nl = len(mesh.vertices), len(mesh.edges), len(mesh.polygons), len(mesh.loops)

            def flag(name, count):
                found = np.zeros(count, dtype=bool)
                held = mesh.attributes.get(name)
                if held is not None:
                    if held.data_type != 'BOOLEAN' or len(held.data) != count:
                        raise ValueError(name)
                    held.data.foreach_get('value', found)
                return found

            self.start = np.empty(nf, dtype=np.int32)
            mesh.polygons.foreach_get('loop_start', self.start)
            self.total = np.empty(nf, dtype=np.int32)
            mesh.polygons.foreach_get('loop_total', self.total)
            if nf and (int(self.total.sum()) != nl or (np.diff(self.start) != self.total[:-1]).any()):
                return
            self.corner_vert = np.empty(nl, dtype=np.int32)
            mesh.loops.foreach_get('vertex_index', self.corner_vert)
            self.corner_edge = np.empty(nl, dtype=np.int32)
            mesh.loops.foreach_get('edge_index', self.corner_edge)
            self.corner_face = np.repeat(np.arange(nf, dtype=np.int32), self.total)
            self.vert_select = flag('.select_vert', nv)
            self.edge_select = flag('.select_edge', ne)
            self.face_select = flag('.select_poly', nf)
            self.vert_hide = flag('.hide_vert', nv)
            self.face_hide = flag('.hide_poly', nf)
            self.uv_vert = flag('.uv_select_vert', nl)
            self.uv_edge = flag('.uv_select_edge', nl)
            self.uv_face = flag('.uv_select_face', nf)
            self.seam = flag('uv_seam', ne)
            if layer is not None:
                held = mesh.uv_layers.get(layer.name)
                if held is None or len(held.uv) != nl:
                    return
                self.uv = np.empty(nl * 2, dtype=np.float32)
                held.uv.foreach_get('vector', self.uv)
                self.pin = flag('.pn.' + layer.name, nl)
            self.shown = ~self.face_hide[self.corner_face]
            self.counts = (nv, nl)
            self.ok = True
        except Exception:
            self.ok = False
        finally:
            evaluated.to_mesh_clear()

    def following(self):
        """For each corner, the next one round its face."""
        import numpy as np
        after = np.arange(1, self.counts[1] + 1, dtype=np.int64)
        held = self.total > 0
        after[(self.start + self.total - 1)[held]] = self.start[held]
        return after

    def trusted(self):
        """`_trusted`'s test: every shown vertex selected exactly when one of
        its shown corners is."""
        import numpy as np
        lit = np.zeros(self.counts[0], dtype=bool)
        lit[self.corner_vert[self.shown & self.uv_vert]] = True
        visible = ~self.vert_hide
        return bool((lit[visible] == self.vert_select[visible]).all())


def _arrays(bm, layer=None):
    """The edited mesh's arrays, or None where they cannot stand for it."""
    try:
        found = _Arrays(_edited(), bm, layer)
        return found if found.ok else None
    except Exception:
        return None


def _trusted(bm, arrays=None):
    """Whether the per-corner selection is the one to read. Blender's own
    operators clear `uv_select_sync_valid` when they select in the mesh;
    Python that writes `select` through bmesh does not (measured in 5.2.1),
    and leaves the old corners behind. A vertex is selected exactly when one
    of its shown corners is, in every selection `uv.select` made here, so a
    mesh that disagrees was selected from outside and the flag is cleared,
    as Blender would have."""
    if not getattr(bm, 'uv_select_sync_valid', False):
        return False
    if arrays is None:
        arrays = _arrays(bm)
    if arrays is not None:
        if not arrays.trusted():
            bm.uv_select_sync_valid = False
            return False
        return True
    for vert in bm.verts:
        if vert.hide:
            continue
        if vert.select != any(l.uv_select_vert for l in vert.link_loops if not l.face.hide):
            bm.uv_select_sync_valid = False
            return False
    return True


def _state_arrays(bm, layer):
    """`state`'s five lists from the evaluated copy, or None: where the copy
    cannot stand for the mesh, and in face mode with a selection made in the
    3D View, whose corners follow the sticky mode (`_tests`)."""
    import numpy as np
    arrays = _arrays(bm, layer)
    if arrays is None:
        return None
    face_mode, edge_mode = _modes()
    if _trusted(bm, arrays):
        corner_on, edge_on, face_on = arrays.uv_vert, arrays.uv_edge, arrays.uv_face
    elif face_mode:
        return None
    else:
        corner_on = arrays.vert_select[arrays.corner_vert]
        if edge_mode:
            edge_on = arrays.edge_select[arrays.corner_edge]
        else:
            edge_on = corner_on & corner_on[arrays.following()]
        face_on = arrays.face_select
    shown = arrays.shown
    flags = (corner_on.astype(np.uint8) * SELECTED | arrays.pin.astype(np.uint8) * PINNED
             | face_on[arrays.corner_face].astype(np.uint8) * FACE_SELECTED
             | edge_on.astype(np.uint8) * EDGE_SELECTED
             | arrays.seam[arrays.corner_edge].astype(np.uint8) * SEAM)
    kept = ~arrays.face_hide
    return (np.nonzero(kept)[0].astype(np.uint32), arrays.total[kept].astype(np.uint32),
            arrays.uv.reshape(-1, 2)[shown].astype(np.float32).ravel(),
            arrays.corner_vert[shown].astype(np.uint32), flags[shown].astype(np.uint8))


def _same(p, q):
    return abs(p.x - q.x) < _CONNECT and abs(p.y - q.y) < _CONNECT


def _begin(bm, arrays=None):
    """The UV selection, made the mesh's own where a selection in the 3D View
    left it behind, ready to be changed."""
    if not _trusted(bm, arrays):
        bm.uv_select_sync_from_mesh(sticky_select_mode=_sticky())
        bm.uv_select_sync_valid = True


def _clear(bm, arrays=None):
    """Nothing selected, in the mesh and in the map (`uv.select_all`). With
    the mesh's arrays only what is selected is visited: the rest is off
    already."""
    if arrays is not None and not _SLOW:
        import numpy as np
        for held, flags in ((bm.faces, arrays.face_select), (bm.edges, arrays.edge_select),
                            (bm.verts, arrays.vert_select)):
            held.ensure_lookup_table()
            for i in np.flatnonzero(flags).tolist():
                held[i].select_set(False)
    else:
        for f in bm.faces:
            f.select_set(False)
        for e in bm.edges:
            e.select_set(False)
        for v in bm.verts:
            v.select_set(False)
    bm.select_history.clear()
    bm.uv_select_sync_valid = False
    _begin(bm)


def _set(bm, layer, on, verts=(), edges=(), faces=()):
    """Corners, corner edges and faces selected or not, with every corner at
    the same place, and the mesh's selection made to agree.

    Selecting is `BMesh.uv_select_foreach_set`, which gave `uv.select`'s
    flags exactly for every vertex, edge and face of a cube tried. Switching
    a vertex off is too (30 of 30 random cases). Switching an edge or a face
    off is not: the call takes the corners with it even where a neighbour
    still selected keeps them in `uv.select(deselect=True)`, so those two
    are written out below."""
    if on or verts:
        bm.uv_select_foreach_set(on, loop_verts=verts, loop_edges=edges if on else (),
                                 faces=faces if on else (), sticky_select_mode=_sticky())
        bm.uv_select_flush_mode()
    if not on and edges:
        _edges_off(bm, layer, edges)
    if not on and faces:
        _faces_off(bm, layer, faces)
    bm.uv_select_sync_to_mesh()


def _here(loop, layer):
    """The shown corners at this corner's place, itself among them."""
    uv = loop[layer].uv
    return [x for x in loop.vert.link_loops if not x.face.hide and _same(x[layer].uv, uv)]


def _edges_off(bm, layer, loops):
    """UV edges switched off, each with the edges lying on it; an end stays
    selected while another selected edge still reaches it."""
    ends = set()
    for loop in loops:
        after = loop.link_loop_next
        for x in _here(loop, layer):
            # The edge of `x` the same way round, or of the corner before it
            # the other way.
            if _same(x.link_loop_next[layer].uv, after[layer].uv):
                x.uv_select_edge_set(False)
            before = x.link_loop_prev
            if _same(before[layer].uv, after[layer].uv):
                before.uv_select_edge_set(False)
        ends.update(_here(loop, layer))
        ends.update(_here(after, layer))
    for end in ends:
        end.uv_select_vert_set(any(x.uv_select_edge or x.link_loop_prev.uv_select_edge
                                   for x in _here(end, layer)))
    # A face that had all its edges loses its own flag, and nothing else:
    # `BMFace.uv_select_set(False)` would take its other edges with it.
    bm.uv_select_flush_mode()


def _faces_off(bm, layer, faces):
    """UV faces switched off: a corner stays selected where a face still
    selected has one, and an edge where one lies on it."""
    for face in faces:
        face.uv_select_set(False)
    near = {c for face in faces for v in face.verts for c in v.link_loops if not c.face.hide}
    edges = near | {c.link_loop_prev for c in near}

    def edge_on(c):
        if c.face.uv_select:
            return True
        a, b = c[layer].uv, c.link_loop_next[layer].uv
        return any(x.face.uv_select and x.face is not c.face
                   and _same(x[layer].uv, b) and _same(x.link_loop_next[layer].uv, a)
                   for x in c.edge.link_loops)

    for c in edges:
        c.uv_select_edge_set(edge_on(c))
    # Last: switching an edge off takes its two corners with it.
    for c in edges | {c.link_loop_next for c in edges}:
        c.uv_select_vert_set(any(x.face.uv_select for x in _here(c, layer)))


# A test's switch: the canvas's state read a corner at a time, as it was.
_SLOW_STATE = False
# And the same for the tools below.
_SLOW = False


def state():
    """JSON for the canvas: the map's name, each shown face's index and corner
    count, and per corner its UV, its vertex and a byte of flags. `map` is
    null for a mesh with no UV map; `edit` false outside Edit Mode."""
    obj = bpy.context.view_layer.objects.active
    if obj is None or obj.type != 'MESH':
        return json.dumps({'object': obj.name if obj is not None else None, 'edit': False})
    if obj.mode != 'EDIT':
        return json.dumps({'object': obj.name, 'edit': False})
    bm, layer = _bmesh(obj)
    face_mode, edge_mode = _modes()
    mode = 'FACE' if face_mode else 'EDGE' if edge_mode else 'VERT'
    if layer is None:
        return json.dumps({'object': obj.name, 'edit': True, 'map': None, 'mode': mode, 'island': _island_on()})
    fast = None if _SLOW_STATE else _state_arrays(bm, layer)
    if fast is not None:
        faces, counts, uvs, verts, flags = fast
        return json.dumps({'object': obj.name, 'edit': True, 'map': obj.data.uv_layers.active.name,
                           'mode': mode, 'island': _island_on(), 'faces': _b64(faces), 'counts': _b64(counts), 'uvs': _b64(uvs),
                           'verts': _b64(verts), 'flags': _b64(flags)})
    corner_on, edge_on, face_on = _tests(bm, layer)
    faces, counts, uvs, verts, flags = array('I'), array('I'), array('f'), array('I'), array('B')
    for face in bm.faces:
        if face.hide:
            continue
        faces.append(face.index)
        counts.append(len(face.loops))
        chosen = FACE_SELECTED if face_on(face) else 0
        for loop in face.loops:
            data = loop[layer]
            uvs.extend(data.uv)
            verts.append(loop.vert.index)
            flags.append((SELECTED if corner_on(loop) else 0) | (PINNED if data.pin_uv else 0) | chosen
                         | (EDGE_SELECTED if edge_on(loop) else 0) | (SEAM if loop.edge.seam else 0))
    return json.dumps({'object': obj.name, 'edit': True, 'map': obj.data.uv_layers.active.name,
                       'mode': mode, 'island': _island_on(), 'faces': _b64(faces), 'counts': _b64(counts), 'uvs': _b64(uvs),
                       'verts': _b64(verts), 'flags': _b64(flags)})


def _chosen(bm, layer):
    """(the mesh's arrays, which corners of shown faces have their UV
    selected), or None where the arrays cannot say (`_state_arrays`)."""
    if _SLOW:
        return None
    if _modes()[0] and not getattr(bm, 'uv_select_sync_valid', False):
        return None
    arrays = _arrays(bm, layer)
    if arrays is None:
        return None
    if _trusted(bm, arrays):
        on = arrays.uv_vert
    elif _modes()[0]:
        return None
    else:
        on = arrays.vert_select[arrays.corner_vert]
    return arrays, on & arrays.shown


def _loops(bm, arrays, corners):
    """The BMesh corners at these places of the corner arrays."""
    bm.faces.ensure_lookup_table()
    faces = bm.faces
    face = arrays.corner_face[corners]
    return [faces[f].loops[c] for f, c in zip(face.tolist(), (corners - arrays.start[face]).tolist())]


def _selected(bm, layer):
    """The corners of shown faces whose UV is selected."""
    found = _chosen(bm, layer)
    if found is not None:
        import numpy as np
        return _loops(bm, found[0], np.flatnonzero(found[1]))
    corner_on = _tests(bm, layer)[0]
    return [loop for face in bm.faces if not face.hide for loop in face.loops if corner_on(loop)]


def transform(a, b, c, d, tx, ty):
    """Every selected UV becomes (a u + b v + tx, c u + d v + ty). Raises when
    nothing is selected, so no undo step is pushed for nothing."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        raise RuntimeError(obj.name + " has no UV map. Unwrap it first (UV ▸ Unwrap).")
    found = _chosen(bm, layer)
    if found is not None:
        import numpy as np
        arrays, on = found
        corners = np.flatnonzero(on)
        if not corners.size:
            raise RuntimeError("No UVs are selected")
        was = arrays.uv.reshape(-1, 2)[corners].astype(np.float64)
        u, v = was[:, 0], was[:, 1]
        for loop, x, y in zip(_loops(bm, arrays, corners), (a * u + b * v + tx).tolist(),
                              (c * u + d * v + ty).tolist()):
            loop[layer].uv = (x, y)
        bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
        return int(corners.size)
    chosen = _selected(bm, layer)
    if not chosen:
        raise RuntimeError("No UVs are selected")
    for loop in chosen:
        uv = loop[layer].uv
        u, v = uv.x, uv.y
        uv.x = a * u + b * v + tx
        uv.y = c * u + d * v + ty
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
    return len(chosen)


def pick(face_index, corner, action='SET'):
    """A tap on the canvas: the UV vertex, edge or face — by the mesh's select
    mode — at `corner` of face `face_index`. SET selects it alone, TOGGLE
    switches it and keeps the rest, as Blender's click and Shift+click do
    (`uv.select`)."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    bm.faces.ensure_lookup_table()
    if not 0 <= face_index < len(bm.faces):
        raise RuntimeError("That face is no longer in the mesh")
    face = bm.faces[face_index]
    loops = face.loops
    if not 0 <= corner < len(loops):
        raise RuntimeError("That face no longer has that corner")
    loop = loops[corner]
    face_mode, edge_mode = _modes()
    if _island_on():
        # Island selection: the click takes the whole island (`uv.select`
        # with `use_uv_select_island`).
        island = _island_faces(bm, layer, [face])
        if action == 'SET':
            _clear(bm)
            on = True
        else:
            _begin(bm)
            face_on = _tests(bm, layer)[2]
            on = not all(face_on(f) for f in island)
        _set(bm, layer, on, faces=island)
        bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
        return
    element = face if face_mode else loop.edge if edge_mode else loop.vert
    if action == 'SET':
        _clear(bm)
        on = True
    else:
        _begin(bm)
        corner_on, edge_on, face_on = _tests(bm, layer)
        on = not (face_on(face) if face_mode else edge_on(loop) if edge_mode else corner_on(loop))
    if face_mode:
        _set(bm, layer, on, faces=[face])
    elif edge_mode:
        _set(bm, layer, on, edges=[loop])
    else:
        _set(bm, layer, on, verts=[loop])
    if on:
        bm.select_history.add(element)
    elif not element.select:
        bm.select_history.discard(element)
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)


def box(x0, y0, x1, y1, extend=False):
    """Box Select in UV space: the UVs inside, the edges with both ends
    inside, or the faces whose centre is inside, by the mesh's select mode —
    Blender's `uv.select_box` with sync selection."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        return
    lo_x, hi_x = min(x0, x1), max(x0, x1)
    lo_y, hi_y = min(y0, y1), max(y0, y1)
    if _island_on():
        _region(lambda u, v: (lo_x <= u) & (u <= hi_x) & (lo_y <= v) & (v <= hi_y), extend)
        return

    def inside(uv):
        return lo_x <= uv.x <= hi_x and lo_y <= uv.y <= hi_y

    face_mode, edge_mode = _modes()
    arrays = None if _SLOW else _arrays(bm, layer)
    if extend:
        _begin(bm, arrays)
    else:
        _clear(bm, arrays)
    verts, edges, faces = [], [], []
    if arrays is not None:
        import numpy as np
        uvs = arrays.uv.reshape(-1, 2).astype(np.float64)
        if face_mode:
            # A face's centre: its corners' UVs summed in order and divided.
            held = np.flatnonzero(arrays.total > 0)
            sums = np.add.reduceat(uvs, arrays.start[held], axis=0) if held.size else uvs[:0]
            shown = ~arrays.face_hide[held]
            kept = held[shown]
            centre = sums[shown] / arrays.total[kept][:, None]
            within = ((lo_x <= centre[:, 0]) & (centre[:, 0] <= hi_x)
                      & (lo_y <= centre[:, 1]) & (centre[:, 1] <= hi_y))
            bm.faces.ensure_lookup_table()
            faces = [bm.faces[i] for i in kept[within].tolist()]
        else:
            within = ((lo_x <= uvs[:, 0]) & (uvs[:, 0] <= hi_x) & (lo_y <= uvs[:, 1]) & (uvs[:, 1] <= hi_y))
            if edge_mode:
                within &= within[arrays.following()]
            found = _loops(bm, arrays, np.flatnonzero(within & arrays.shown))
            if edge_mode:
                edges = found
            else:
                verts = found
    for face in bm.faces if arrays is None else ():
        if face.hide:
            continue
        loops = face.loops
        if face_mode:
            n = len(loops)
            cx = sum(l[layer].uv.x for l in loops) / n
            cy = sum(l[layer].uv.y for l in loops) / n
            if lo_x <= cx <= hi_x and lo_y <= cy <= hi_y:
                faces.append(face)
        elif edge_mode:
            edges.extend(l for l in loops if inside(l[layer].uv) and inside(l.link_loop_next[layer].uv))
        else:
            verts.extend(l for l in loops if inside(l[layer].uv))
    _set(bm, layer, True, verts=verts, edges=edges, faces=faces)
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)


def _island(arrays, face_index):
    """The shown faces reached from one through vertices whose UV is at the
    same place on both, as indices: `select_linked`'s walk on arrays."""
    import numpy as np
    corners = np.flatnonzero(arrays.shown)
    corners = corners[np.argsort(arrays.corner_vert[corners], kind='stable')]
    vert = arrays.corner_vert[corners]
    count = len(corners)
    # How many corners of the same vertex follow each one.
    cut = np.flatnonzero(vert[1:] != vert[:-1]) + 1
    first, end = np.concatenate(([0], cut)), np.concatenate((cut, [count]))
    left = np.repeat(end, end - first) - np.arange(count) - 1
    uvs = arrays.uv.reshape(-1, 2).astype(np.float64)[corners]
    face = arrays.corner_face[corners]
    # Every pair of corners at one vertex, a step apart, then two, ...
    one, other = [], []
    at, step = np.flatnonzero(left > 0), 1
    while at.size:
        near = (np.abs(uvs[at] - uvs[at + step]) < _CONNECT).all(axis=1)
        one.append(face[at[near]])
        other.append(face[at[near] + step])
        step += 1
        at = at[left[at] >= step]
    faces = len(arrays.total)
    seeds = np.unique(np.atleast_1d(np.asarray(face_index, dtype=np.int64)))
    seen = np.zeros(faces, dtype=bool)
    seen[seeds] = True
    if one:
        a, b = np.concatenate(one + other), np.concatenate(other + one)
        order = np.argsort(a, kind='stable')
        reached = b[order]
        begin = np.concatenate(([0], np.cumsum(np.bincount(a, minlength=faces))))
        edge = seeds
        while edge.size:
            start, many = begin[edge], begin[edge + 1] - begin[edge]
            total = int(many.sum())
            if not total:
                break
            places = np.repeat(start - (np.cumsum(many) - many), many) + np.arange(total)
            found = reached[places]
            edge = np.unique(found[~seen[found]])
            seen[edge] = True
    return np.flatnonzero(seen)


def select_linked(face_index):
    """The UV island a face belongs to, added to the selection: every face
    reached through a vertex whose UV is at the same place on both
    (`uv.select_linked_pick`, which links faces by their shared UVs)."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        return
    bm.faces.ensure_lookup_table()
    if not 0 <= face_index < len(bm.faces):
        raise RuntimeError("That face is no longer in the mesh")
    arrays = None if _SLOW or bm.faces[face_index].hide else _arrays(bm, layer)
    if arrays is not None:
        island = _island(arrays, face_index)
        _begin(bm, arrays)
        _set(bm, layer, True, faces=[bm.faces[i] for i in island.tolist()])
        bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
        return
    seen = {face_index}
    stack = [bm.faces[face_index]]
    while stack:
        face = stack.pop()
        for loop in face.loops:
            uv = loop[layer].uv
            for other in loop.vert.link_loops:
                neighbour = other.face
                if neighbour.hide or neighbour.index in seen:
                    continue
                if _same(other[layer].uv, uv):
                    seen.add(neighbour.index)
                    stack.append(neighbour)
    _begin(bm)
    _set(bm, layer, True, faces=[bm.faces[i] for i in seen])
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)


def _island_on():
    """Island selection, the button beside the select modes
    (`ToolSettings.use_uv_select_island`)."""
    return bool(getattr(bpy.context.scene.tool_settings, 'use_uv_select_island', False))


def set_island(on):
    bpy.context.scene.tool_settings.use_uv_select_island = bool(on)


def _island_faces(bm, layer, seeds, arrays=None):
    """Every shown face of the UV islands these faces belong to."""
    bm.faces.ensure_lookup_table()
    bm.faces.index_update()
    seeds = [f for f in seeds if not f.hide]
    if not seeds:
        return []
    if arrays is None and not _SLOW:
        arrays = _arrays(bm, layer)
    if arrays is not None:
        found = _island(arrays, [f.index for f in seeds])
        return [bm.faces[i] for i in found.tolist()]
    seen = {f.index for f in seeds}
    stack = list(seeds)
    while stack:
        face = stack.pop()
        for loop in face.loops:
            uv = loop[layer].uv
            for other in loop.vert.link_loops:
                neighbour = other.face
                if neighbour.hide or neighbour.index in seen:
                    continue
                if _same(other[layer].uv, uv):
                    seen.add(neighbour.index)
                    stack.append(neighbour)
    return [bm.faces[i] for i in seen]


def _region(inside, extend=False, deselect=False, edge=None):
    """What a region of UV space holds, selected: the UVs inside, the edges
    with both ends inside (or `edge`'s test), or the faces whose centre is
    inside, by the mesh's select mode — and with Island selection on, the
    islands of what it holds. `inside(u, v)` takes arrays. `deselect` takes
    them off instead, as Ctrl does in Blender's circle and lasso."""
    import bmesh
    import numpy as np
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        return 0
    face_mode, edge_mode = _modes()
    island = _island_on()
    arrays = None if _SLOW else _arrays(bm, layer)
    if extend or deselect:
        _begin(bm, arrays)
    else:
        _clear(bm, arrays)
    bm.faces.ensure_lookup_table()
    bm.faces.index_update()
    if arrays is not None:
        uvs = arrays.uv.reshape(-1, 2).astype(np.float64)
        after = arrays.following()
        shown = arrays.shown
        corner_face = arrays.corner_face
        faces_total = len(arrays.total)

        def loops_at(places):
            return _loops(bm, arrays, places)
    else:
        flat, of_face, nxt = [], [], []
        for face in bm.faces:
            base, n = len(flat), len(face.loops)
            for k, loop in enumerate(face.loops):
                flat.append(loop)
                of_face.append(face.index)
                nxt.append(base + (k + 1) % n)
        uvs = np.array([(l[layer].uv.x, l[layer].uv.y) for l in flat], dtype=np.float64).reshape(-1, 2)
        after = np.array(nxt, dtype=np.int64)
        shown = np.array([not l.face.hide for l in flat], dtype=bool)
        corner_face = np.array(of_face, dtype=np.int64)
        faces_total = len(bm.faces)

        def loops_at(places):
            return [flat[i] for i in places.tolist()]

    if not len(uvs):
        return 0
    within = np.asarray(inside(uvs[:, 0], uvs[:, 1]), dtype=bool) & shown
    verts, edges, faces = [], [], []
    if face_mode:
        count = np.bincount(corner_face[shown], minlength=faces_total)
        held = np.flatnonzero(count > 0)
        cu = np.bincount(corner_face[shown], weights=uvs[shown, 0], minlength=faces_total)[held] / count[held]
        cv = np.bincount(corner_face[shown], weights=uvs[shown, 1], minlength=faces_total)[held] / count[held]
        faces = [bm.faces[i] for i in held[np.asarray(inside(cu, cv), dtype=bool)].tolist()]
    elif edge_mode and not island:
        if edge is not None:
            on = np.asarray(edge(uvs[:, 0], uvs[:, 1], uvs[after, 0], uvs[after, 1]), dtype=bool) & shown
        else:
            on = within & within[after]
        edges = loops_at(np.flatnonzero(on))
    elif island:
        faces = [bm.faces[i] for i in np.unique(corner_face[within]).tolist()]
    else:
        verts = loops_at(np.flatnonzero(within))
    if island:
        faces = _island_faces(bm, layer, faces, arrays)
        verts, edges = [], []
    _set(bm, layer, not deselect, verts=verts, edges=edges, faces=faces)
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
    return len(verts) + len(edges) + len(faces)


def _points(flat):
    import numpy as np
    return np.asarray(flat, dtype=np.float64).reshape(-1, 2)


def circle(points, radius, extend=False, deselect=False):
    """Select Circle: a brush of `radius` (UV units) dragged through `points`
    (u0, v0, u1, v1, ...), taking what it passes over — `uv.select_circle`,
    which Blender runs at every step of the drag. An edge is taken when the
    brush reaches either end or its middle."""
    import numpy as np
    path = _points(points)
    if not len(path):
        return 0
    r2 = float(radius) ** 2

    def inside(u, v):
        hit = (u - path[0, 0]) ** 2 + (v - path[0, 1]) ** 2 <= r2
        for a, b in zip(path[:-1], path[1:]):
            d = b - a
            length = float(d @ d)
            if length < 1e-18:
                continue
            t = np.clip(((u - a[0]) * d[0] + (v - a[1]) * d[1]) / length, 0.0, 1.0)
            hit |= (u - (a[0] + t * d[0])) ** 2 + (v - (a[1] + t * d[1])) ** 2 <= r2
        return hit

    def edge(u0, v0, u1, v1):
        return inside(u0, v0) | inside(u1, v1) | inside((u0 + u1) / 2, (v0 + v1) / 2)

    return _region(inside, extend, deselect, edge)


def lasso(points, extend=False, deselect=False):
    """Select Lasso: what the closed outline through `points` holds
    (`uv.select_lasso`): UVs inside, edges with both ends inside, faces whose
    centre is inside."""
    import numpy as np
    path = _points(points)
    if len(path) < 3:
        return 0

    def inside(u, v):
        hit = np.zeros(len(u), dtype=bool)
        for a, b in zip(path, np.roll(path, -1, axis=0)):
            if a[1] == b[1]:
                continue
            crosses = (a[1] > v) != (b[1] > v)
            x = a[0] + (v - a[1]) * (b[0] - a[0]) / (b[1] - a[1])
            hit ^= crosses & (u < x)
        return hit

    return _region(inside, extend, deselect)


def more(less=False):
    """Select ▸ More and Less (`uv.select_more`, `uv.select_less`, which
    need an Image Editor): in face mode the faces sharing a UV with a
    selected one, otherwise the UVs one edge along from a selected one —
    and for Less the same from the unselected side."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        raise RuntimeError(obj.name + " has no UV map. Unwrap it first (UV ▸ Unwrap).")
    _begin(bm)
    face_mode, _ = _modes()
    grow = not less
    if face_mode:
        faces = []
        for face in bm.faces:
            if face.hide or face.uv_select == grow:
                continue
            # A face to add borders a selected one; a face to drop borders
            # an unselected one.
            if any(other.face.uv_select == grow and not other.face.hide and _same(other[layer].uv, loop[layer].uv)
                   for loop in face.loops for other in loop.vert.link_loops if other.face is not face):
                faces.append(face)
        if not faces:
            raise RuntimeError("Nothing more to select" if grow else "Nothing less to select")
        _set(bm, layer, grow, faces=faces)
    else:
        verts = set()
        for face in bm.faces:
            if face.hide:
                continue
            for loop in face.loops:
                if loop.uv_select_vert == grow:
                    for near in (loop.link_loop_next, loop.link_loop_prev):
                        if near.uv_select_vert != grow:
                            verts.add(near)
        if not verts:
            raise RuntimeError("Nothing more to select" if grow else "Nothing less to select")
        _set(bm, layer, grow, verts=list(verts))
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)


def pin(clear=False):
    """UV ▸ Pin and Unpin (`uv.pin`): on every selected UV."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        raise RuntimeError(obj.name + " has no UV map. Unwrap it first (UV ▸ Unwrap).")
    changed = 0
    found = _chosen(bm, layer)
    if found is not None:
        import numpy as np
        arrays, on = found
        chosen = _loops(bm, arrays, np.flatnonzero(on & (arrays.pin == bool(clear))))
    else:
        chosen = _selected(bm, layer)
    for loop in chosen:
        if loop[layer].pin_uv == bool(clear):
            loop[layer].pin_uv = not clear
            changed += 1
    if not changed:
        raise RuntimeError("No selected UV is pinned" if clear else "No UVs are selected to pin")
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
    return changed


def _image_size(obj):
    """The size Selected to Pixels snaps to: the active material's active
    image texture, or Blender's 256 with no image."""
    material = obj.active_material
    tree = material.node_tree if material is not None else None
    node = tree.nodes.active if tree is not None else None
    image = getattr(node, 'image', None) if node is not None and node.type == 'TEX_IMAGE' else None
    if image is not None and image.size[0] > 0 and image.size[1] > 0:
        return image.size[0], image.size[1]
    return 256, 256


def snap_pixels():
    """UV ▸ Snap ▸ Selected to Pixels (`uv.snap_selected(target='PIXELS')`):
    every selected UV to the nearest pixel corner."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        raise RuntimeError(obj.name + " has no UV map. Unwrap it first (UV ▸ Unwrap).")
    width, height = _image_size(obj)
    changed = 0
    for loop in _selected(bm, layer):
        uv = loop[layer].uv
        u, v = round(uv.x * width) / width, round(uv.y * height) / height
        if u != uv.x or v != uv.y:
            uv.x, uv.y = u, v
            changed += 1
    if not changed:
        raise RuntimeError("No selected UV is off a pixel corner")
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)


def snap_adjacent():
    """UV ▸ Snap ▸ Selected to Adjacent Unselected: each vertex's selected UVs
    go to the mean of its unselected ones (`uv_snap_uvs_adjacent_unselected`)."""
    import bmesh
    obj = _edited()
    bm, layer = _bmesh(obj)
    if layer is None:
        raise RuntimeError(obj.name + " has no UV map. Unwrap it first (UV ▸ Unwrap).")
    corner_on = _tests(bm, layer)[0]
    changed = 0
    for vert in bm.verts:
        if vert.hide:
            continue
        shown = [l for l in vert.link_loops if not l.face.hide]
        inside = [l for l in shown if corner_on(l)]
        outside = [l for l in shown if not corner_on(l)]
        if not inside or not outside:
            continue
        u = sum(l[layer].uv.x for l in outside) / len(outside)
        v = sum(l[layer].uv.y for l in outside) / len(outside)
        for l in inside:
            if abs(l[layer].uv.x - u) > 1e-7 or abs(l[layer].uv.y - v) > 1e-7:
                l[layer].uv.x, l[layer].uv.y = u, v
                changed += 1
    if not changed:
        raise RuntimeError("Snap needs selected UVs beside unselected ones")
    bmesh.update_edit_mesh(obj.data, loop_triangles=False, destructive=False)
