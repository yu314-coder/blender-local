"""The smoke of gas Fluid domains, for the 3D View.

Blender's Solid view draws a gas domain's density inside its box whatever
the material. `volumes()` hands the app each domain's density grid as bytes
in a cache file (one per domain, rewritten in place), with the box it fills:
the app draws it as a volume. The grid is at most `max_side` cells along a
side — a 3D View's smoke, not the simulation's resolution — so a 256³ bake
costs the view what a 64³ one does.
"""

import json
import os
import tempfile

import bpy

MAX_SIDE = 64


def _domains():
    for obj in bpy.context.scene.objects:
        if obj.type != 'MESH' or not obj.visible_get():
            continue
        for modifier in obj.modifiers:
            if modifier.type == 'FLUID' and modifier.fluid_type == 'DOMAIN' and modifier.show_viewport:
                settings = modifier.domain_settings
                if settings is not None and settings.domain_type == 'GAS':
                    yield obj, modifier.name
                break


def has_domains():
    return next(_domains(), None) is not None


def volumes(max_side=MAX_SIDE):
    """JSON: a list of {file, res, lo, hi, matrix, stamp, color, thickness}."""
    found = []
    domains = list(_domains())
    if not domains:
        return '[]'
    import numpy as np
    depsgraph = bpy.context.evaluated_depsgraph_get()
    folder = os.path.join(tempfile.gettempdir(), 'bk_smoke')
    os.makedirs(folder, exist_ok=True)
    for place, (obj, name) in enumerate(domains):
        evaluated = obj.evaluated_get(depsgraph)
        modifier = evaluated.modifiers.get(name)
        settings = modifier.domain_settings if modifier is not None else None
        if settings is None:
            continue
        res = [int(v) for v in settings.domain_resolution]
        count = len(settings.density_grid)
        if count == 0 or min(res) <= 0:
            continue
        # With Noise the grid is finer than the domain's resolution by its scale.
        cells = res[0] * res[1] * res[2]
        if count != cells:
            scale = round((count / cells) ** (1.0 / 3.0))
            res = [v * scale for v in res]
            if res[0] * res[1] * res[2] != count:
                continue
        grid = np.empty(count, dtype=np.float32)
        settings.density_grid.foreach_get(grid)
        if not float(grid.max()) > 0.0:
            continue
        grid = grid.reshape((res[2], res[1], res[0]))
        step = max(1, -(-max(res) // int(max_side)))
        if step > 1:
            grid = grid[::step, ::step, ::step]
        data = np.clip(grid * 255.0, 0.0, 255.0).astype(np.uint8)
        path = os.path.join(folder, 'domain%d.raw' % place)
        with open(path, 'wb') as handle:
            handle.write(data.tobytes())
        # The grid fills the domain's box, which is the base mesh's bounds
        # (an adaptive domain's smaller box is not followed).
        corners = [tuple(c) for c in obj.bound_box]
        lo = [min(c[i] for c in corners) for i in range(3)]
        hi = [max(c[i] for c in corners) for i in range(3)]
        matrix = [float(obj.matrix_world[r][c]) for c in range(4) for r in range(4)]
        found.append({'name': obj.name, 'file': path, 'res': [int(data.shape[2]), int(data.shape[1]), int(data.shape[0])],
                      'lo': lo, 'hi': hi, 'matrix': matrix,
                      'stamp': '%s|%d|%d' % (obj.name, bpy.context.scene.frame_current, int(data.sum())),
                      'thickness': float(getattr(settings, 'display_thickness', 1.0))})
    return json.dumps(found)
