"""VRM (.vrm) import and export.

A .vrm file is a glTF binary with VRM's own data beside it: which bones are
the humanoid's, which shape keys make each expression, the spring bones, the
MToon materials, the licence. Blender's glTF importer and exporter read and
write the model; this module carries the VRM data across.

What makes that work is that VRM points at things by their place in the
file ("node 12", "mesh 3, morph target 7", "texture 5"), and those places
change when Blender writes the file again. So on import every node, mesh and
material is tagged with the place it had (a custom property, which glTF
carries as `extras`), each shape key reference is kept by the key's name and
each texture by its image's name. On export the tags and names are looked up
in the file Blender wrote, and the VRM data is written with the new places.

Both VRM 0.x (`extensions.VRM`, what VRoid Studio writes by default) and VRM
1.0 (`VRMC_vrm`, `VRMC_springBone`, `VRMC_materials_mtoon`,
`VRMC_node_constraint`) are carried.

The data is kept on the scene (`scene["blenderlocal_vrm"]`), so it is saved
in the .blend. A shape key added after the import is written with an expression of its own
name (VRM 0.x: a blend shape group; VRM 1.0: a custom expression), since a
VRM app shows expressions, not bare shape keys.

A scene that never had a .vrm imported has none, and Export
refuses: a VRM needs its humanoid bones named, and there is nothing here to
name them with.
"""

import copy
import hashlib
import json
import os
import struct
import tempfile

import bpy

KEY = "blenderlocal_vrm"
TAG = "vrm_index"
KINDS = ("nodes", "meshes", "materials")


# --- the glTF binary container ---------------------------------------------

def read_glb(path):
    """A .glb/.vrm file's JSON and its binary chunk."""
    with open(path, "rb") as handle:
        data = memoryview(handle.read())
    if bytes(data[:4]) != b"glTF":
        raise RuntimeError("Not a VRM file: it is not a glTF binary.")
    doc, blob, at = None, memoryview(b""), 12
    while at + 8 <= len(data):
        length, kind = struct.unpack_from("<I4s", data, at)
        at += 8
        if kind == b"JSON":
            doc = json.loads(bytes(data[at:at + length]).decode("utf-8"))
        elif kind == b"BIN\x00" and not len(blob):
            blob = data[at:at + length]
        at += length
    if doc is None:
        raise RuntimeError("Not a VRM file: it has no glTF scene in it.")
    return doc, blob


def write_glb(path, doc, blob):
    text = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    text += b" " * (-len(text) % 4)
    pad = b"\0" * (-len(blob) % 4)
    body = len(blob) + len(pad)
    with open(path, "wb") as handle:
        handle.write(struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(text) + (8 + body if body else 0)))
        handle.write(struct.pack("<I4s", len(text), b"JSON"))
        handle.write(text)
        if body:
            handle.write(struct.pack("<I4s", body, b"BIN\x00"))
            handle.write(blob)
            handle.write(pad)


def _view(doc, blob, index):
    """The bytes of one bufferView of the file's own binary chunk."""
    views = doc.get("bufferViews") or []
    if not isinstance(index, int) or not 0 <= index < len(views) or views[index].get("buffer", 0) != 0:
        return None
    start = views[index].get("byteOffset", 0)
    return blob[start:start + views[index].get("byteLength", 0)]


def _digest(data):
    return hashlib.sha1(data).hexdigest()


def _mime(data):
    head = bytes(data[:4])
    if head.startswith(b"\x89PNG"):
        return "image/png"
    if head.startswith(b"\xff\xd8"):
        return "image/jpeg"
    return None


# --- one walk over every reference VRM holds -------------------------------
#
# The same walk runs both ways with a different mapper: on import it turns
# places into names, on export names into the new places. A mapper answers
# None for a thing that is gone, and the reference is dropped.

def _put(holder, key, change):
    value = change(holder.get(key))
    if value is None:
        return False
    holder[key] = value
    return True


def _optional(holder, key, change, missing=None):
    """A reference that may say "none": absent, or -1 in VRM 0.x."""
    value = holder.get(key)
    if value is None or (isinstance(value, int) and value < 0):
        return
    value = change(value)
    if value is not None:
        holder[key] = value
    elif missing is None:
        del holder[key]
    else:
        holder[key] = missing


def _walk0(vrm, m):
    """VRM 0.x: `extensions.VRM`."""
    _optional(vrm.get("meta") or {}, "texture", m.texture, missing=-1)
    humanoid = vrm.get("humanoid") or {}
    if "humanBones" in humanoid:
        humanoid["humanBones"] = [b for b in humanoid["humanBones"] if _put(b, "node", m.node)]
    first = vrm.get("firstPerson") or {}
    _optional(first, "firstPersonBone", m.node, missing=-1)
    if "meshAnnotations" in first:
        first["meshAnnotations"] = [a for a in first["meshAnnotations"] if _put(a, "mesh", m.mesh)]
    for group in (vrm.get("blendShapeMaster") or {}).get("blendShapeGroups") or []:
        binds = []
        for bind in group.get("binds") or []:
            found = m.target(bind.get("mesh"), bind.get("index"))
            if found is not None:
                bind["mesh"], bind["index"] = found
                binds.append(bind)
        group["binds"] = binds
    secondary = vrm.get("secondaryAnimation") or {}
    for group in secondary.get("boneGroups") or []:
        group["bones"] = [n for n in (m.node(b) for b in group.get("bones") or []) if n is not None]
        _optional(group, "center", m.node, missing=-1)
    for group in secondary.get("colliderGroups") or []:
        # Bone groups name collider groups by place, so one whose bone is
        # gone stays in the list, with nothing in it.
        if not _put(group, "node", m.node):
            group["node"], group["colliders"] = 0, []
    for props in vrm.get("materialProperties") or []:
        textures = props.get("textureProperties")
        if textures:
            props["textureProperties"] = {
                name: new for name, new in ((n, m.texture(t)) for n, t in textures.items())
                if new is not None}


def _walk1(kept, m):
    """VRM 1.0: the root extensions, and the ones on materials and nodes."""
    vrm = kept.get("VRMC_vrm") or {}
    _optional(vrm.get("meta") or {}, "thumbnailImage", m.image)
    bones = (vrm.get("humanoid") or {}).get("humanBones") or {}
    for name in list(bones):
        if not _put(bones[name], "node", m.node):
            del bones[name]
    first = vrm.get("firstPerson") or {}
    if "meshAnnotations" in first:
        first["meshAnnotations"] = [a for a in first["meshAnnotations"] if _put(a, "node", m.node)]
    expressions = vrm.get("expressions") or {}
    for family in ("preset", "custom"):
        for expression in (expressions.get(family) or {}).values():
            if "morphTargetBinds" in expression:
                binds = []
                for bind in expression["morphTargetBinds"]:
                    found = m.node_target(bind.get("node"), bind.get("index"))
                    if found is not None:
                        bind["node"], bind["index"] = found
                        binds.append(bind)
                expression["morphTargetBinds"] = binds
            for key in ("materialColorBinds", "textureTransformBinds"):
                if key in expression:
                    expression[key] = [b for b in expression[key] if _put(b, "material", m.material)]
    spring = kept.get("VRMC_springBone") or {}
    for collider in spring.get("colliders") or []:
        # Collider groups name colliders by place: kept, on the first node.
        if not _put(collider, "node", m.node):
            collider["node"] = 0
    for one in spring.get("springs") or []:
        one["joints"] = [j for j in one.get("joints") or [] if _put(j, "node", m.node)]
        _optional(one, "center", m.node)
    for extensions in (kept.get("materials") or {}).values():
        mtoon = extensions.get("VRMC_materials_mtoon") or {}
        for key in list(mtoon):
            info = mtoon[key]
            if key.endswith("Texture") and isinstance(info, dict) and "index" in info:
                if not _put(info, "index", m.texture):
                    del mtoon[key]
    for extensions in (kept.get("nodes") or {}).values():
        constraint = (extensions.get("VRMC_node_constraint") or {}).get("constraint") or {}
        for kind in constraint.values():
            if isinstance(kind, dict) and "source" in kind and not _put(kind, "source", m.node):
                extensions["gone"] = True


# --- import ----------------------------------------------------------------

class _Reading:
    """Import's mapper: places in the file read, turned into names."""

    def __init__(self, doc, blob, images, key_names):
        self.doc, self.blob = doc, blob
        self.images = images          # digest of an image's bytes -> a Blender image's name
        self.key_names = key_names    # mesh place -> its shape keys' names, in order
        self.made = {}

    def _place(self, kind, index):
        return index if isinstance(index, int) and 0 <= index < len(self.doc.get(kind) or []) else None

    def node(self, index):
        return self._place("nodes", index)

    def mesh(self, index):
        return self._place("meshes", index)

    def material(self, index):
        return self._place("materials", index)

    def image(self, index):
        if self._place("images", index) is None:
            return None
        if index in self.made:
            return self.made[index]
        entry = self.doc["images"][index]
        data = _view(self.doc, self.blob, entry.get("bufferView"))
        name = None
        if data is not None and len(data):
            name = self.images.get(_digest(data))
            if name is None:
                # An image no Blender material shows (the thumbnail, a shade
                # or outline texture): kept packed in the .blend as it was.
                image = bpy.data.images.new(entry.get("name") or "VRM image %d" % index, 8, 8)
                image.pack(data=bytes(data), data_len=len(data))
                image.source = "FILE"
                image.use_fake_user = True
                name = image.name
        self.made[index] = name
        return name

    def texture(self, index):
        if self._place("textures", index) is None:
            return None
        return self.image(self.doc["textures"][index].get("source"))

    def target(self, mesh, index):
        names = self.key_names.get(mesh) or []
        if self._place("meshes", mesh) is None or not isinstance(index, int) or not 0 <= index < len(names):
            return None
        return mesh, names[index]

    def node_target(self, node, index):
        if self._place("nodes", node) is None:
            return None
        found = self.target(self.doc["nodes"][node].get("mesh"), index)
        return None if found is None else (node, found[1])


def _options(operator, wanted):
    """The options this Blender's operator has, of the ones wanted."""
    known = operator.get_rna_type().properties
    return {name: value for name, value in wanted.items() if name in known}


def _clear_tags():
    """Takes an earlier VRM's tags off: the scene keeps one VRM's data, and
    two models' tags would be told apart by nothing."""
    blocks = list(bpy.data.objects) + list(bpy.data.meshes) + list(bpy.data.materials)
    for armature in bpy.data.armatures:
        blocks += list(armature.bones)
    for block in blocks:
        if TAG in block:
            del block[TAG]


def import_vrm(path):
    """Reads a .vrm into the scene. On the main thread only: the glTF
    importer sets `bpy.context.window.scene` before it makes an armature's
    bones, and off the main thread Blender's context has no window."""
    doc, blob = read_glb(path)
    extensions = doc.get("extensions") or {}
    version = 1 if "VRMC_vrm" in extensions else 0 if "VRM" in extensions else None

    # The file Blender reads is a copy with each thing's place written on it.
    for kind in KINDS:
        for index, item in enumerate(doc.get(kind) or []):
            if not isinstance(item.get("extras"), dict):
                item["extras"] = {}
            item["extras"][TAG] = index
    for mesh in doc.get("meshes") or []:
        # UniVRM writes the shape key names on the primitives; Blender reads
        # them from the mesh.
        if "targetNames" not in mesh["extras"]:
            for primitive in mesh.get("primitives") or []:
                names = (primitive.get("extras") or {}).get("targetNames")
                if names:
                    mesh["extras"]["targetNames"] = list(names)
                    break
    if "extensionsRequired" in doc:
        doc["extensionsRequired"] = [e for e in doc["extensionsRequired"] if not e.startswith("VRM")]
        if not doc["extensionsRequired"]:
            del doc["extensionsRequired"]

    if version is not None:
        _clear_tags()
    before_images = set(bpy.data.images)
    before_meshes = set(bpy.data.meshes)
    copy_path = os.path.join(tempfile.gettempdir(), "vrm-import-%d.glb" % os.getpid())
    write_glb(copy_path, doc, blob)
    try:
        # 'BLENDER' keeps every bone's own axes, so the bones are written
        # back as they were read: VRM 0.x wants them unturned.
        wanted = {"filepath": copy_path}
        heuristic = bpy.ops.import_scene.gltf.get_rna_type().properties.get("bone_heuristic")
        if heuristic and "BLENDER" in [item.identifier for item in heuristic.enum_items]:
            wanted["bone_heuristic"] = "BLENDER"
        result = bpy.ops.import_scene.gltf(**wanted)
    finally:
        try:
            os.remove(copy_path)
        except OSError:
            pass
    if "FINISHED" not in result:
        raise RuntimeError("Blender's glTF importer could not read this file.")
    if version is None:
        return "Imported as glTF: the file has no VRM data in it."

    images = {}
    for image in bpy.data.images:
        if image not in before_images and image.packed_file:
            images.setdefault(_digest(image.packed_file.data), image.name)
    key_names = {}
    for mesh in bpy.data.meshes:
        if mesh not in before_meshes and isinstance(mesh.get(TAG), int) and mesh.shape_keys:
            key_names[mesh[TAG]] = [key.name for key in mesh.shape_keys.key_blocks[1:]]
    for index, mesh in enumerate(doc.get("meshes") or []):
        key_names.setdefault(index, list(mesh["extras"].get("targetNames") or []))

    reading = _Reading(doc, blob, images, key_names)
    kept = {"version": version,
            "names": {kind: [item.get("name") for item in doc.get(kind) or []] for kind in KINDS},
            # The shape keys the file came with: one added later is new, and
            # export gives it an expression of its own.
            "keys": {str(index): names for index, names in key_names.items()}}
    if version == 0:
        kept["VRM"] = copy.deepcopy(extensions["VRM"])
        _walk0(kept["VRM"], reading)
    else:
        for name in ("VRMC_vrm", "VRMC_springBone"):
            if name in extensions:
                kept[name] = copy.deepcopy(extensions[name])
        for kind, wanted in (("materials", "VRMC_materials_mtoon"), ("nodes", "VRMC_node_constraint")):
            kept[kind] = {
                str(index): {wanted: copy.deepcopy(item["extensions"][wanted])}
                for index, item in enumerate(doc.get(kind) or [])
                if wanted in (item.get("extensions") or {})}
        _walk1(kept, reading)
    bpy.context.scene[KEY] = json.dumps(kept, separators=(",", ":"), ensure_ascii=False)
    return "{'FINISHED'}"


# --- export ----------------------------------------------------------------

class _Writing:
    """Export's mapper: names, turned into places in the file being written."""

    def __init__(self, doc, blob, maps, key_names):
        self.doc, self.blob = doc, blob
        self.maps = maps              # kind -> {old place: new place}
        self.key_names = key_names    # new mesh place -> its shape keys' names
        self.digests = None
        self.placed = {}

    def node(self, index):
        return self.maps["nodes"].get(index)

    def mesh(self, index):
        return self.maps["meshes"].get(index)

    def material(self, index):
        return self.maps["materials"].get(index)

    def image(self, name):
        if name in self.placed:
            return self.placed[name]
        image = bpy.data.images.get(name) if isinstance(name, str) else None
        data = None
        if image is not None and image.packed_file:
            data = bytes(image.packed_file.data)
        elif image is not None and image.filepath:
            try:
                with open(bpy.path.abspath(image.filepath), "rb") as handle:
                    data = handle.read()
            except OSError:
                data = None
        index = None
        if data and _mime(data):
            images = self.doc.setdefault("images", [])
            if self.digests is None:
                self.digests = {}
                for at, entry in enumerate(images):
                    have = _view(self.doc, self.blob, entry.get("bufferView"))
                    if have is not None:
                        self.digests.setdefault(_digest(have), at)
            index = self.digests.get(_digest(data))
            if index is None:
                self.blob += b"\0" * (-len(self.blob) % 4)
                views = self.doc.setdefault("bufferViews", [])
                views.append({"buffer": 0, "byteOffset": len(self.blob), "byteLength": len(data)})
                self.blob += data
                images.append({"bufferView": len(views) - 1, "mimeType": _mime(data), "name": name})
                index = len(images) - 1
                self.digests[_digest(data)] = index
        self.placed[name] = index
        return index

    def texture(self, name):
        image = self.image(name)
        if image is None:
            return None
        textures = self.doc.setdefault("textures", [])
        for index, texture in enumerate(textures):
            if texture.get("source") == image:
                return index
        textures.append({"source": image})
        return len(textures) - 1

    def target(self, mesh, key):
        new = self.maps["meshes"].get(mesh)
        names = self.key_names.get(new) or []
        return (new, names.index(key)) if key in names else None

    def node_target(self, node, key):
        new = self.maps["nodes"].get(node)
        if new is None:
            return None
        names = self.key_names.get(self.doc["nodes"][new].get("mesh")) or []
        return (new, names.index(key)) if key in names else None


def _places(items, old_names):
    """Where each thing the VRM file had is in the file Blender wrote: by its
    tag, and for a thing that lost its tag by its name."""
    new_of = {}
    for index, item in enumerate(items):
        extras = item.get("extras")
        old = extras.get(TAG) if isinstance(extras, dict) else None
        if isinstance(old, int) and not isinstance(old, bool):
            new_of.setdefault(old, index)
            del extras[TAG]
            if not extras:
                del item["extras"]
    taken = set(new_of.values())
    by_name = {}
    for index, item in enumerate(items):
        if index not in taken:
            by_name.setdefault(item.get("name"), index)
    for old, name in enumerate(old_names):
        if old not in new_of and name is not None and name in by_name:
            new_of[old] = by_name.pop(name)
    return new_of


# The textures a Blender material is written with, and the MToon properties
# of VRM 0.x that mean the same thing: a texture changed in Blender is the
# one the VRM material must show.
_FOLLOW = (("_MainTex", lambda m: (m.get("pbrMetallicRoughness") or {}).get("baseColorTexture")),
           ("_BumpMap", lambda m: m.get("normalTexture")),
           ("_EmissionMap", lambda m: m.get("emissiveTexture")))


def _materials0(vrm, doc, maps):
    """VRM 0.x keeps one entry per material, in the materials' order."""
    old = vrm.get("materialProperties") or []
    old_of = {new: was for was, new in maps["materials"].items()}
    out = []
    for index, material in enumerate(doc.get("materials") or []):
        was = old_of.get(index)
        if was is not None and was < len(old):
            props = old[was]
            props["name"] = material.get("name", props.get("name"))
        else:
            props = {"name": material.get("name", "Material"), "shader": "VRM_USE_GLTFSHADER",
                     "renderQueue": 2000, "floatProperties": {}, "vectorProperties": {},
                     "textureProperties": {}, "keywordMap": {}, "tagMap": {}}
        props["follow"] = material
        out.append(props)
    vrm["materialProperties"] = out


def _new_keys(kept, maps, key_names, bound):
    """Shape keys added since the import, on the VRM's own meshes, that no
    expression uses: name -> [(mesh place in the new file, key place)]. A key
    of one name on two meshes (a face and its brows) is one expression."""
    came_with = kept.get("keys")
    if came_with is None:
        return {}
    found = {}
    for old, new in sorted(maps["meshes"].items()):
        if new is None or str(old) not in came_with:
            continue
        had = set(came_with[str(old)])
        for index, name in enumerate(key_names.get(new) or []):
            if name not in had and (new, index) not in bound:
                found.setdefault(name, []).append((new, index))
    return found


def _free_name(name, taken):
    """`name`, or `name 2`, `name 3`... when an expression has it already."""
    lowered = {t.lower() for t in taken}
    if name.lower() not in lowered:
        return name
    count = 2
    while ("%s %d" % (name, count)).lower() in lowered:
        count += 1
    return "%s %d" % (name, count)


def export_vrm(path, selected=False):
    raw = bpy.context.scene.get(KEY)
    if not raw:
        raise RuntimeError(
            "VRM export needs a model that came from a .vrm file: "
            "import one with File > Import > VRM (.vrm), edit it, then export.")
    kept = json.loads(raw)
    version = kept.get("version", 0)

    made = os.path.join(tempfile.gettempdir(), "vrm-export-%d.glb" % os.getpid())
    try:
        result = bpy.ops.export_scene.gltf(**_options(bpy.ops.export_scene.gltf, {
            "filepath": made, "export_format": "GLB", "use_selection": bool(selected),
            "export_extras": True, "export_animations": False, "export_cameras": False,
            "export_lights": False, "export_skins": True, "export_morph": True,
            "export_morph_normal": True, "export_apply": False, "export_yup": True,
            # Whole shape keys rather than sparse ones: not every VRM reader
            # reads the sparse kind.
            "export_try_sparse_sk": False,
            # The Armature object is Blender's; a VRM's bones hang off the scene.
            "export_armature_object_remove": True}))
        if "FINISHED" not in result:
            raise RuntimeError("Blender's glTF exporter did not finish.")
        doc, blob = read_glb(made)
    finally:
        try:
            os.remove(made)
        except OSError:
            pass

    maps = {kind: _places(doc.get(kind) or [], kept["names"].get(kind) or []) for kind in KINDS}
    key_names = {index: list((mesh.get("extras") or {}).get("targetNames") or [])
                 for index, mesh in enumerate(doc.get("meshes") or [])}
    # A VRM's face rests at neutral and its expressions drive the shape keys, so
    # a slider left up in Blender (a new key starts at 1.0) is not written as
    # the model's resting face.
    for mesh in doc.get("meshes") or []:
        if "weights" in mesh:
            mesh["weights"] = [0.0] * len(mesh["weights"])
    for node in doc.get("nodes") or []:
        node.pop("weights", None)
    writing = _Writing(doc, bytearray(blob), maps, key_names)
    del blob
    used = set(doc.get("extensionsUsed") or [])
    extensions = doc.setdefault("extensions", {})

    if version == 0:
        vrm = kept["VRM"]
        if not any(b.get("bone") == "hips" for b in (vrm.get("humanoid") or {}).get("humanBones") or []
                   if maps["nodes"].get(b.get("node")) is not None):
            raise RuntimeError("VRM export found no hips bone: the model's armature is not in what was exported.")
        _materials0(vrm, doc, maps)
        _walk0(vrm, writing)
        # A shape key made after the import becomes an expression of its
        # name, so a VRM app lists it beside the model's own.
        groups = vrm.setdefault("blendShapeMaster", {}).setdefault("blendShapeGroups", [])
        bound = {(b.get("mesh"), b.get("index")) for g in groups for b in g.get("binds") or []}
        for name, places in _new_keys(kept, maps, key_names, bound).items():
            groups.append({
                "name": _free_name(name, [g.get("name") or "" for g in groups]), "presetName": "unknown",
                "binds": [{"mesh": mesh, "index": index, "weight": 100} for mesh, index in places],
                "materialValues": [], "isBinary": False})
        for props in vrm["materialProperties"]:
            material = props.pop("follow")
            textures = props.setdefault("textureProperties", {})
            was_main = textures.get("_MainTex")
            for name, read in _FOLLOW:
                info = read(material)
                if isinstance(info, dict) and isinstance(info.get("index"), int) and name in textures:
                    if name == "_MainTex" and textures.get("_ShadeTexture") == was_main:
                        textures["_ShadeTexture"] = info["index"]
                    textures[name] = info["index"]
        extensions["VRM"] = vrm
        used.add("VRM")
    else:
        _walk1(kept, writing)
        if "VRMC_vrm" in kept:
            expressions = kept["VRMC_vrm"].setdefault("expressions", {})
            node_of = {}
            for index, node in enumerate(doc.get("nodes") or []):
                if isinstance(node.get("mesh"), int):
                    node_of.setdefault(node["mesh"], index)
            bound = {(doc["nodes"][b["node"]].get("mesh"), b.get("index"))
                     for family in ("preset", "custom") for e in (expressions.get(family) or {}).values()
                     for b in e.get("morphTargetBinds") or []}
            for name, places in _new_keys(kept, maps, key_names, bound).items():
                binds = [{"node": node_of[mesh], "index": index, "weight": 1.0}
                         for mesh, index in places if mesh in node_of]
                if not binds:
                    continue
                custom = expressions.setdefault("custom", {})
                taken = list(custom) + list(expressions.get("preset") or {})
                custom[_free_name(name, taken)] = {
                    "morphTargetBinds": binds, "isBinary": False, "overrideBlink": "none",
                    "overrideLookAt": "none", "overrideMouth": "none"}
        if "hips" not in (((kept.get("VRMC_vrm") or {}).get("humanoid") or {}).get("humanBones") or {}):
            raise RuntimeError("VRM export found no hips bone: the model's armature is not in what was exported.")
        for name in ("VRMC_vrm", "VRMC_springBone"):
            if name in kept:
                extensions[name] = kept[name]
                used.add(name)
        for kind in ("materials", "nodes"):
            for old, held in (kept.get(kind) or {}).items():
                new = maps[kind].get(int(old))
                if new is None or held.pop("gone", False):
                    continue
                doc[kind][new].setdefault("extensions", {}).update(held)
                used.update(held)
    doc["extensionsUsed"] = sorted(used)
    if writing.blob:
        doc.setdefault("buffers", [{}])[0]["byteLength"] = len(writing.blob)
    write_glb(path, doc, writing.blob)
    return "{'FINISHED'}"
