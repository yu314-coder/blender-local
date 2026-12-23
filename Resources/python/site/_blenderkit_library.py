"""Bringing in what was made elsewhere: File ▸ Append and Link, the Asset
Browser's libraries, a World's Environment Texture and a set of PBR textures.

All of it is Blender's own work. Append and Link are `wm.append` and
`wm.link`; an asset is a data-block a .blend file marks as one
(`ID.asset_data`), read with `bpy.data.libraries.load(assets_only=True)`; an
environment is a `ShaderNodeTexEnvironment` on the World's Background.

The interface asks through `contents`, `assets` and `environment_state`, which
answer in JSON, and acts through the rest, which raise with a sentence the
interface can show.
"""

import json
import os
import struct
import zlib

import bpy


# What a .blend file holds, as File ▸ Append lists it: the folder name in the
# file browser, the name on `bpy.data` and on `libraries.load`, in the file
# browser's order.
KINDS = (
    ('Collection', 'collections'), ('Object', 'objects'), ('Material', 'materials'),
    ('World', 'worlds'), ('NodeTree', 'node_groups'), ('Action', 'actions'),
    ('Mesh', 'meshes'), ('Image', 'images'), ('Camera', 'cameras'), ('Light', 'lights'),
    ('Curve', 'curves'), ('Curves', 'hair_curves'), ('GreasePencil', 'grease_pencils'),
    ('Armature', 'armatures'), ('Texture', 'textures'),
    ('Brush', 'brushes'), ('Text', 'texts'),
)
ATTRIBUTE = dict(KINDS)

# What an asset library shows: the kinds an asset can be put in a scene as.
ASSET_KINDS = ('Collection', 'Object', 'Material', 'World', 'NodeTree', 'Action')


def contents(path):
    """What `path` (a .blend) holds, by kind: `{"Object": ["Cube", ...], ...}`,
    kinds with nothing left out."""
    if not os.path.isfile(path):
        raise RuntimeError("%s is not there." % os.path.basename(path))
    found = {}
    with bpy.data.libraries.load(path) as (source, _):
        for kind, attribute in KINDS:
            names = sorted(getattr(source, attribute, []) or [], key=str.lower)
            if names:
                found[kind] = names
    return json.dumps(found)


def append(path, picks, link=False):
    """File ▸ Append (or Link, with `link`): `picks` is `{kind: [names]}`.
    Blender's operator, a call a kind, as its file browser runs it on the
    files selected in one folder. Returns how many data-blocks arrived."""
    before = _census()
    operator = bpy.ops.wm.link if link else bpy.ops.wm.append
    # Blender's Link and Append refuse outside Object Mode ("context is
    # incorrect" from Edit Mode, build 27). Here they run in Object Mode and
    # the object that was being worked on goes back to its mode after.
    view_layer = bpy.context.view_layer
    worked_on = view_layer.objects.active
    mode = worked_on.mode if worked_on is not None else 'OBJECT'
    if mode != 'OBJECT':
        bpy.ops.object.mode_set(mode='OBJECT')
    try:
        for kind, names in picks.items():
            if kind not in ATTRIBUTE or not names:
                continue
            directory = os.path.join(path, kind) + os.sep
            result = operator(filepath=os.path.join(directory, names[0]), directory=directory,
                              filename=names[0], files=[{'name': name} for name in names])
            if 'FINISHED' not in result:
                raise RuntimeError("%s did not finish." % ("Link" if link else "Append"))
    finally:
        if mode != 'OBJECT' and worked_on is not None:
            try:
                if worked_on.name in view_layer.objects:
                    for other in view_layer.objects:
                        other.select_set(False)
                    view_layer.objects.active = worked_on
                    worked_on.select_set(True)
                    bpy.ops.object.mode_set(mode=mode)
            except Exception as error:                      # noqa: BLE001
                print("[bk-library] %s stays in Object Mode: %s" % (worked_on.name, error))
    arrived = sum(_census().values()) - sum(before.values())
    print("[bk-library] %s %s from %s: %d data-blocks" % (
        "linked" if link else "appended", {k: len(v) for k, v in picks.items()},
        os.path.basename(path), arrived))
    return arrived


def _census():
    return {attribute: len(getattr(bpy.data, attribute)) for _, attribute in KINDS}


# ---------------------------------------------------------------------------
# Asset libraries


def assets(folder, cache, skip=()):
    """The assets in every .blend under `folder`, with a preview each written
    into `cache` as a PNG when the file carries one:
    `[{"file", "kind", "name", "preview"}]`.

    A file is read again only when it has changed (its date and size are the
    cache's key), so opening the Asset Browser a second time reads nothing."""
    os.makedirs(cache, exist_ok=True)
    found = []
    seen = set()
    for root, folders, files in os.walk(folder):
        folders[:] = sorted(d for d in folders if not d.startswith('.'))
        for name in sorted(files):
            # `name.blend1` is Blender's backup of the save before.
            if not name.lower().endswith('.blend') or name.startswith('.') or name in skip:
                continue
            path = os.path.join(root, name)
            try:
                listed = _assets_of(path, cache)
            except Exception as error:                      # noqa: BLE001
                print("[bk-library] %s not read: %s" % (name, error))
                continue
            for entry in listed:
                seen.add(os.path.basename(entry.get('preview') or ''))
                found.append(entry)
    # Previews of files that are gone.
    for name in os.listdir(cache):
        if name.endswith('.png') and name not in seen:
            try:
                os.remove(os.path.join(cache, name))
            except OSError:
                pass
    print("[bk-library] %d assets under %s" % (len(found), folder))
    return json.dumps(found)


def _key(path):
    stat = os.stat(path)
    text = "%s|%d|%d" % (path, int(stat.st_mtime), stat.st_size)
    return "%08x" % (zlib.crc32(text.encode('utf-8')) & 0xffffffff)


def _assets_of(path, cache):
    key = _key(path)
    record = os.path.join(cache, key + '.json')
    if os.path.isfile(record):
        with open(record, 'r', encoding='utf-8') as handle:
            return json.load(handle)
    listed = []
    # A file the scene already links is listed by name alone: linking it again
    # to read previews and taking that out would take the scene's own linked
    # data with it (measured December 15: a linked material went).
    real = os.path.realpath(path)
    if any(os.path.realpath(bpy.path.abspath(library.filepath)) == real for library in bpy.data.libraries):
        with bpy.data.libraries.load(path, assets_only=True) as (source, _):
            for kind in ASSET_KINDS:
                for name in getattr(source, ATTRIBUTE[kind], []) or []:
                    listed.append({'file': path, 'kind': kind, 'name': name, 'preview': None})
        listed.sort(key=lambda e: (ASSET_KINDS.index(e['kind']), e['name'].lower()))
        return listed
    with bpy.data.libraries.load(path, link=True, assets_only=True) as (source, target):
        for kind in ASSET_KINDS:
            attribute = ATTRIBUTE[kind]
            names = list(getattr(source, attribute, []) or [])
            setattr(target, attribute, names)
    # Linked only to read each one's preview, and taken out again: the scene
    # is as it was.
    loaded = []
    for kind in ASSET_KINDS:
        for block in getattr(target, ATTRIBUTE[kind], []) or []:
            if block is None:
                continue
            loaded.append(block)
            entry = {'file': path, 'kind': kind, 'name': block.name, 'preview': None}
            try:
                entry['preview'] = _write_preview(block, os.path.join(
                    cache, "%s-%s-%s.png" % (key, kind, _safe(block.name))))
            except Exception as error:                      # noqa: BLE001
                print("[bk-library] no preview for %s: %s" % (block.name, error))
            listed.append(entry)
    libraries = {block.library for block in loaded if block.library is not None}
    try:
        bpy.data.batch_remove(loaded)
    except Exception:                                       # noqa: BLE001
        pass
    for library in libraries:
        try:
            bpy.data.libraries.remove(library)
        except Exception:                                   # noqa: BLE001
            pass
    # No `orphans_purge`: it also took a material the scene links from
    # another file and has not used yet. Removing the library takes what
    # came with it.
    listed.sort(key=lambda e: (ASSET_KINDS.index(e['kind']), e['name'].lower()))
    with open(record, 'w', encoding='utf-8') as handle:
        json.dump(listed, handle)
    return listed


def _safe(name):
    return "".join(c if c.isalnum() else '_' for c in name)[:60] + "%04x" % (zlib.crc32(name.encode('utf-8')) & 0xffff)


def _write_preview(block, path):
    """The data-block's stored preview as a PNG, or None when it has none."""
    preview = block.preview
    if preview is None:
        return None
    width, height = preview.image_size
    if width <= 0 or height <= 0:
        return None
    pixels = preview.image_pixels_float[:]
    if len(pixels) != width * height * 4 or not any(pixels[3::4]):
        return None
    rows = []
    # Blender's rows run bottom to top.
    for y in range(height - 1, -1, -1):
        start = y * width * 4
        rows.append(b'\x00' + bytes(max(0, min(255, int(v * 255.0 + 0.5)))
                                    for v in pixels[start:start + width * 4]))

    def chunk(tag, data):
        body = tag + data
        return struct.pack('>I', len(data)) + body + struct.pack('>I', zlib.crc32(body) & 0xffffffff)
    with open(path, 'wb') as handle:
        handle.write(b'\x89PNG\r\n\x1a\n')
        handle.write(chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)))
        handle.write(chunk(b'IDAT', zlib.compress(b''.join(rows), 6)))
        handle.write(chunk(b'IEND', b''))
    return path


def use_asset(path, kind, name, link=False):
    """An asset put in the scene, as dropping it in the 3D Viewport does: an
    object or a collection at the 3D cursor, a material on the active object,
    a world as the scene's World. Other kinds arrive as data."""
    scene = bpy.context.scene
    attribute = ATTRIBUTE[kind]
    had = set(getattr(bpy.data, attribute))
    append(path, {kind: [name]}, link=link)
    new = [block for block in getattr(bpy.data, attribute) if block not in had]
    block = next((b for b in new if b.name.split('.')[0] == name.split('.')[0]), new[0] if new else None)
    if block is None:
        # Linked a second time, or appended where Blender reuses what is there.
        block = getattr(bpy.data, attribute).get(name)
    if block is None:
        raise RuntimeError("%s did not arrive." % name)
    if kind == 'Object':
        if not link:
            block.location = scene.cursor.location
    elif kind == 'Material':
        target = bpy.context.view_layer.objects.active
        if target is None or not hasattr(target.data, 'materials'):
            return "%s is in the file. Select an object to give it to." % block.name
        slot = target.active_material_index
        if target.material_slots:
            target.material_slots[slot].material = block
        else:
            target.data.materials.append(block)
        return "%s is on %s." % (block.name, target.name)
    elif kind == 'World':
        scene.world = block
        return "%s is the scene's World." % block.name
    return "%s is in the scene." % block.name


def mark_asset(mark=True, material=False):
    """Asset ▸ Mark as Asset and Clear Asset, on the selected objects, or with
    `material` on the active object's active material. A marked one gets a
    preview drawn here (`draw_preview`)."""
    if material:
        target = bpy.context.view_layer.objects.active
        block = getattr(target, 'active_material', None) if target is not None else None
        targets = [block] if block is not None else []
    else:
        targets = list(bpy.context.selected_objects or [])
    changed = 0
    for target in targets:
        if mark and target.asset_data is None:
            # Not `asset_generate_preview`: it renders in Blender's preview
            # scene, which this Blender does not have, and it crashed there
            # (`preview_prepare_scene`, December 15).
            target.asset_mark()
            try:
                draw_preview(target)
            except Exception as error:                      # noqa: BLE001
                print("[bk-library] no preview drawn for %s: %s" % (target.name, error))
            changed += 1
        elif not mark and target.asset_data is not None:
            target.asset_clear()
            changed += 1
    return changed


# ---------------------------------------------------------------------------
# An asset's preview, drawn here

PREVIEW_SIZE = 128
# The light and the eye of every preview: from the upper left front, as
# Blender's own previews are lit.
_LIGHT = (-0.45, -0.55, 0.70)
_EYE = (0.60, -0.70, 0.40)


def draw_preview(block):
    """The data-block's preview, kept in the file with it: a lit ball in the
    material's colours, or the object from three quarters."""
    import numpy as np
    if isinstance(block, bpy.types.Material):
        pixels = _ball_pixels(np, block)
    elif isinstance(block, bpy.types.Object):
        pixels = _object_pixels(np, [block])
    elif isinstance(block, bpy.types.Collection):
        pixels = _object_pixels(np, list(block.all_objects))
    else:
        return False
    if pixels is None:
        return False
    preview = block.preview_ensure()
    preview.image_size = (PREVIEW_SIZE, PREVIEW_SIZE)
    preview.image_pixels_float.foreach_set(pixels.ravel())
    return True


def _look(material):
    """Base colour, metallic, roughness and emission of a material, from its
    Principled BSDF when it has one."""
    color, metallic, roughness, emission = tuple(material.diffuse_color[:3]), material.metallic, material.roughness, (0, 0, 0)
    tree = material.node_tree
    if tree is not None:
        for node in tree.nodes:
            if node.bl_idname == 'ShaderNodeBsdfPrincipled':
                color = tuple(node.inputs['Base Color'].default_value[:3])
                metallic = float(node.inputs['Metallic'].default_value)
                roughness = float(node.inputs['Roughness'].default_value)
                strength = float(node.inputs['Emission Strength'].default_value)
                emission = tuple(c * strength for c in node.inputs['Emission Color'].default_value[:3])
                break
    return color, metallic, roughness, emission


def _ball_pixels(np, material):
    size = PREVIEW_SIZE
    color, metallic, roughness, emission = _look(material)
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32)
    x = (xs + 0.5) / size * 2.2 - 1.1
    y = (ys + 0.5) / size * 2.2 - 1.1
    r2 = x * x + y * y
    inside = r2 <= 1.0
    z = np.sqrt(np.clip(1.0 - r2, 0.0, 1.0))
    light = np.array((-0.45, 0.55, 0.70), dtype=np.float32)
    light /= np.linalg.norm(light)
    diffuse = np.clip(x * light[0] + y * light[1] + z * light[2], 0.0, 1.0)
    half = light + np.array((0, 0, 1), dtype=np.float32)
    half /= np.linalg.norm(half)
    gloss = max(1.0 - roughness, 0.0)
    shine = np.clip(x * half[0] + y * half[1] + z * half[2], 0.0, 1.0) ** (4.0 + 200.0 * gloss * gloss)
    base = np.array(color, dtype=np.float32)
    # A metal has no diffuse part: it shows its colour in what it reflects,
    # here a sky above and a ground below.
    sky = np.clip(0.5 + 0.5 * y, 0.0, 1.0)[..., None] * 0.9 + 0.1
    lit = (base * (0.12 + 0.88 * diffuse[..., None])) * (1.0 - metallic) + base * sky * metallic * 0.9
    tint = base * metallic + (1.0 - metallic)
    lit = lit + tint * shine[..., None] * (0.25 + 0.75 * gloss) + np.array(emission, dtype=np.float32)
    out = np.zeros((size, size, 4), dtype=np.float32)
    out[..., :3] = np.clip(lit, 0.0, 1.0) ** (1.0 / 2.2)
    # A soft edge.
    out[..., 3] = np.clip((1.0 - np.sqrt(r2)) * size / 2.2 + 0.5, 0.0, 1.0)
    out[~inside & (out[..., 3] <= 0)] = 0
    return out


def _object_pixels(np, objects):
    """The objects' evaluated meshes as points over their faces, the nearest
    kept at each pixel: every face is covered whatever its size, with no loop
    over faces."""
    size = PREVIEW_SIZE
    depsgraph = bpy.context.evaluated_depsgraph_get()
    corners, colors = [], []
    for target in objects:
        if target.type not in {'MESH', 'CURVE', 'SURFACE', 'FONT', 'META'}:
            continue
        evaluated = target.evaluated_get(depsgraph) if target.name in bpy.context.view_layer.objects else target
        try:
            mesh = evaluated.to_mesh()
        except RuntimeError:
            continue
        if mesh is None or not mesh.polygons:
            evaluated.to_mesh_clear()
            continue
        mesh.calc_loop_triangles()
        count = len(mesh.loop_triangles)
        triangles = np.empty(count * 3, dtype=np.int32)
        mesh.loop_triangles.foreach_get('vertices', triangles)
        slots = np.empty(count, dtype=np.int32)
        mesh.loop_triangles.foreach_get('material_index', slots)
        points = np.empty(len(mesh.vertices) * 3, dtype=np.float32)
        mesh.vertices.foreach_get('co', points)
        matrix = np.array(target.matrix_world, dtype=np.float32)
        points = points.reshape(-1, 3) @ matrix[:3, :3].T + matrix[:3, 3]
        corners.append(points[triangles].reshape(-1, 3, 3))
        palette = [(_look(m)[0] if m is not None else (0.8, 0.8, 0.8)) for m in mesh.materials] or [tuple(target.color[:3])]
        if not mesh.materials:
            palette = [(0.8, 0.8, 0.8)]
        colors.append(np.array(palette, dtype=np.float32)[np.clip(slots, 0, len(palette) - 1)])
        evaluated.to_mesh_clear()
    if not corners:
        return None
    tris = np.concatenate(corners)
    tint = np.concatenate(colors)
    # The view: looking along -eye, Z up.
    eye = np.array(_EYE, dtype=np.float32)
    eye /= np.linalg.norm(eye)
    right = np.cross((0, 0, 1), eye).astype(np.float32)
    right /= np.linalg.norm(right)
    up = np.cross(eye, right)
    normal = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    area = np.linalg.norm(normal, axis=1)
    keep = area > 1e-12
    tris, tint, normal, area = tris[keep], tint[keep], normal[keep], area[keep]
    if not len(tris):
        return None
    normal /= area[:, None]
    # Each face gets points by its share of the area, 1 at least.
    budget = 260000
    share = np.maximum((area / area.sum() * budget).astype(np.int64), 1)
    index = np.repeat(np.arange(len(tris)), share)
    rng = np.random.default_rng(7)
    u, v = rng.random(len(index), dtype=np.float32), rng.random(len(index), dtype=np.float32)
    flip = u + v > 1.0
    u[flip], v[flip] = 1.0 - u[flip], 1.0 - v[flip]
    t = tris[index]
    points = t[:, 0] + (t[:, 1] - t[:, 0]) * u[:, None] + (t[:, 2] - t[:, 0]) * v[:, None]
    all_points = tris.reshape(-1, 3)
    sx, sy = all_points @ right, all_points @ up
    cx, cy = (sx.min() + sx.max()) / 2, (sy.min() + sy.max()) / 2
    extent = max(sx.max() - sx.min(), sy.max() - sy.min(), 1e-6) * 1.12
    px = ((points @ right - cx) / extent + 0.5) * size
    py = ((points @ up - cy) / extent + 0.5) * size
    depth = points @ eye
    ix, iy = px.astype(np.int64), py.astype(np.int64)
    inside = (ix >= 0) & (ix < size) & (iy >= 0) & (iy < size)
    ix, iy, depth, index = ix[inside], iy[inside], depth[inside], index[inside]
    order = np.argsort(depth, kind='stable')          # the nearest written last
    ix, iy, index = ix[order], iy[order], index[order]
    light = np.array(_LIGHT, dtype=np.float32)
    light /= np.linalg.norm(light)
    facing = normal[index]
    # A face seen from behind is lit as from its front.
    facing = np.where((facing @ eye)[:, None] < 0, -facing, facing)
    shade = 0.22 + 0.78 * np.clip(facing @ light, 0.0, 1.0)
    out = np.zeros((size, size, 4), dtype=np.float32)
    out[iy, ix, :3] = np.clip(tint[index] * shade[:, None], 0.0, 1.0) ** (1.0 / 2.2)
    out[iy, ix, 3] = 1.0
    return out


# ---------------------------------------------------------------------------
# World ▸ Surface ▸ Color ▸ Environment Texture


def _world_background():
    import _blenderkit_render
    scene = bpy.context.scene
    if scene.world is None:
        _blenderkit_render.world_new()
    return scene.world, _blenderkit_render._background(scene.world)


def environment_state():
    """The image lighting the World, when its Background's Color is an
    Environment Texture: `{"node", "image", "path"}`, else null."""
    world = bpy.context.scene.world
    if world is None or world.node_tree is None:
        return json.dumps(None)
    for node in world.node_tree.nodes:
        if node.bl_idname != 'ShaderNodeBackground' or not node.inputs['Color'].is_linked:
            continue
        source = node.inputs['Color'].links[0].from_node
        if source.bl_idname == 'ShaderNodeTexEnvironment':
            image = source.image
            return json.dumps({'node': source.name, 'image': image.name if image else None,
                               'path': bpy.path.abspath(image.filepath) if image else None,
                               'strength': float(node.inputs['Strength'].default_value)})
    return json.dumps(None)


def environment(path):
    """An image, usually an HDRI, lights the scene: an Environment Texture on
    the Background's Color, as Blender's Color socket menu makes one, with
    the image opened in it."""
    world, background = _world_background()
    tree = world.node_tree
    color = background.inputs['Color']
    node = color.links[0].from_node if color.is_linked else None
    if node is not None and node.bl_idname != 'ShaderNodeTexEnvironment':
        raise RuntimeError("The Color is a %s. Disconnect it in the Shading workspace's node editor first."
                           % node.bl_label)
    image = bpy.data.images.load(path, check_existing=True)
    if node is None:
        node = tree.nodes.new('ShaderNodeTexEnvironment')
        node.location = (background.location.x - 300, background.location.y)
        tree.links.new(node.outputs['Color'], color)
    node.image = image
    return image.name


def environment_clear():
    """The Color socket's Remove: the Environment Texture taken off, and the
    Background lit by its plain Color again."""
    world = bpy.context.scene.world
    if world is None or world.node_tree is None:
        return
    tree = world.node_tree
    # Found first, removed after: a removed node must not be read again.
    textures = []
    for node in tree.nodes:
        if node.bl_idname == 'ShaderNodeBackground' and node.inputs['Color'].is_linked:
            source = node.inputs['Color'].links[0].from_node
            if source.bl_idname == 'ShaderNodeTexEnvironment' and source not in textures:
                textures.append(source)
    for source in textures:
        tree.nodes.remove(source)



# ---------------------------------------------------------------------------
# A set of PBR textures as one material

# The words a file's name says its map with, the longest first so that
# "basecolor" is not read as "color" and "roughness" not as "rough".
MAPS = (
    ('base_color', ('basecolor', 'base_color', 'base-color', 'albedo', 'diffuse', 'diff', 'color', 'col')),
    ('roughness', ('roughness', 'rough', 'rgh')),
    ('metallic', ('metallic', 'metalness', 'metal', 'mtl')),
    ('normal', ('normalgl', 'normal_gl', 'nor_gl', 'normal', 'nrm', 'nor')),
    ('displacement', ('displacement', 'height', 'disp')),
    ('ao', ('ambientocclusion', 'ambient_occlusion', 'occlusion', 'ao')),
    ('emission', ('emission', 'emissive', 'emit')),
    ('alpha', ('opacity', 'alpha')),
)


def map_of(filename):
    """Which map a texture file is, by its name: 'roughness' for
    `Wood_049_Roughness_2K.jpg`, None when the name does not say."""
    stem = os.path.splitext(os.path.basename(filename))[0].lower()
    words = [w for w in "".join(c if c.isalnum() else ' ' for c in stem).split() if w]
    joined = "".join(words)
    best = None
    for kind, names in MAPS:
        for name in names:
            plain = "".join(c for c in name if c.isalnum())
            # A whole word, or the end of the name: "woodcolor", "rock_nor_gl".
            if plain in words or joined.endswith(plain) or any(w.endswith(plain) and len(plain) >= 5 for w in words):
                if best is None or len(plain) > best[1]:
                    best = (kind, len(plain))
    # DirectX normals read as normals too, and are flipped below.
    return best[0] if best else None


def pbr_material(paths, name=None):
    """A Principled BSDF material from a set of texture files, each put where
    its name says (`map_of`), and given to the active object. Returns
    `{"material", "used": {map: file}, "unused": [files]}` in JSON."""
    used, unused = {}, []
    for path in paths:
        kind = map_of(path)
        if kind is None or kind in used:
            unused.append(os.path.basename(path))
        else:
            used[kind] = path
    if not used:
        raise RuntimeError("None of these files' names say which map they are. Name them with "
                           "Color, Roughness, Metallic, Normal, Displacement, AO, Emission or Opacity.")
    if name is None:
        first = os.path.splitext(os.path.basename(next(iter(used.values()))))[0]
        name = first
        for words in (w for _, ws in MAPS for w in ws):
            index = name.lower().rfind(words)
            if index > 0:
                name = name[:index]
                break
        name = name.strip(' _-.') or first
    material = bpy.data.materials.new(name)
    if not getattr(material, 'use_nodes', True):
        material.use_nodes = True
    tree = material.node_tree
    shader = next(n for n in tree.nodes if n.bl_idname == 'ShaderNodeBsdfPrincipled')
    output = next(n for n in tree.nodes if n.bl_idname == 'ShaderNodeOutputMaterial')
    mapping = tree.nodes.new('ShaderNodeMapping')
    mapping.location = (shader.location.x - 900, shader.location.y)
    coordinates = tree.nodes.new('ShaderNodeTexCoord')
    coordinates.location = (mapping.location.x - 200, mapping.location.y)
    tree.links.new(coordinates.outputs['UV'], mapping.inputs['Vector'])
    row = [0]

    def texture(kind, data):
        image = bpy.data.images.load(used[kind], check_existing=True)
        if data:
            image.colorspace_settings.name = 'Non-Color'
        node = tree.nodes.new('ShaderNodeTexImage')
        node.image = image
        node.label = kind.replace('_', ' ').title()
        node.location = (shader.location.x - 600, shader.location.y + 300 - row[0] * 290)
        row[0] += 1
        tree.links.new(mapping.outputs['Vector'], node.inputs['Vector'])
        return node

    if 'base_color' in used:
        color = texture('base_color', False)
        if 'ao' in used:
            occlusion = texture('ao', True)
            mix = tree.nodes.new('ShaderNodeMix')
            mix.data_type, mix.blend_type = 'RGBA', 'MULTIPLY'
            mix.inputs['Factor'].default_value = 1.0
            mix.location = (shader.location.x - 250, shader.location.y + 300)
            tree.links.new(color.outputs['Color'], mix.inputs['A'])
            tree.links.new(occlusion.outputs['Color'], mix.inputs['B'])
            tree.links.new(mix.outputs['Result'], shader.inputs['Base Color'])
        else:
            tree.links.new(color.outputs['Color'], shader.inputs['Base Color'])
        tree.nodes.active = color
    for kind, socket in (('metallic', 'Metallic'), ('roughness', 'Roughness'), ('alpha', 'Alpha')):
        if kind in used:
            tree.links.new(texture(kind, True).outputs['Color'], shader.inputs[socket])
    if 'emission' in used:
        tree.links.new(texture('emission', False).outputs['Color'], shader.inputs['Emission Color'])
        shader.inputs['Emission Strength'].default_value = 1.0
    if 'normal' in used:
        node = texture('normal', True)
        normal = tree.nodes.new('ShaderNodeNormalMap')
        normal.location = (shader.location.x - 250, node.location.y)
        tree.links.new(node.outputs['Color'], normal.inputs['Color'])
        tree.links.new(normal.outputs['Normal'], shader.inputs['Normal'])
    if 'displacement' in used:
        node = texture('displacement', True)
        displacement = tree.nodes.new('ShaderNodeDisplacement')
        displacement.location = (output.location.x - 200, output.location.y - 300)
        displacement.inputs['Scale'].default_value = 0.05
        tree.links.new(node.outputs['Color'], displacement.inputs['Height'])
        tree.links.new(displacement.outputs['Displacement'], output.inputs['Displacement'])
    target = bpy.context.view_layer.objects.active
    given = None
    if target is not None and hasattr(target.data, 'materials'):
        if target.material_slots:
            target.material_slots[target.active_material_index].material = material
        else:
            target.data.materials.append(material)
        given = target.name
    print("[bk-library] pbr material %s: %s; unused %s; on %s" % (
        material.name, {k: os.path.basename(v) for k, v in used.items()}, unused, given))
    return json.dumps({'material': material.name, 'object': given,
                       'used': {k: os.path.basename(v) for k, v in used.items()}, 'unused': unused})
