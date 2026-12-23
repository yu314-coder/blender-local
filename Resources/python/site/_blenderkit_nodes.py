"""The Shader Editor: a material's node tree as Blender's node editor shows it,
and what its tools do.

`state` reads the tree for the canvas (one JSON line): every node with its
place, its sockets and what each unlinked input holds, every link, and the
active node's buttons and inputs as the Material tab draws a node's
(`_blenderkit_material.node_items`). Every other public function is one of the
editor's tools, each refusing in words where Blender would do nothing.

Measured in desktop Blender 5.2.1 under `-b --factory-startup`
(scripts/run-nodes-blender-check.sh):

  * A node's `location` is its top-left corner in the tree's own units, Y up;
    a new material's Principled BSDF sits at (-200, 100), 240 wide, and its
    Material Output at (200, 100), 140 wide. `dimensions` reads (0, 0)
    headless (no region has drawn the node), so the canvas lays a node out
    itself and only `location` and `width` are Blender's.
  * `node.add_node`, `node.delete`, `node.link` and the rest poll on a node
    editor space, which a headless Blender has none of. The tools here are the
    data API those operators end in: `nodes.new`, `nodes.remove`, `links.new`
    (which replaces what an input already had, as dragging a link onto a used
    input does), `links.remove`. Undo names are the operators' own
    (`Add Node`, `Delete`, `Link Nodes`, `Cut Links`, `Duplicate`,
    `Toggle Node Mute`, `Move`).
  * `links.new` between sockets Blender cannot convert (a Shader into a
    Color) still makes a link, with `is_valid` False, drawn red in Blender;
    it is reported so the canvas can draw it red too.
  * The Add menu is `bl_ui/node_add_menu_shader.py`, read as text from the
    Blender the app ships, so a newer Blender's nodes show up in its own
    order. Entries for a World, a Light or a Line Style tree are left out: the
    editor edits an object's material.
"""
import math
import json
import os
import re

import bpy

import _blenderkit_material as _mat

Refusal = RuntimeError

# Nodes the Add menu offers only in a World, Light or Line Style tree.
NOT_MATERIAL = {'ShaderNodeBackground', 'ShaderNodeOutputWorld', 'ShaderNodeOutputLight',
                'ShaderNodeOutputLineStyle', 'ShaderNodeUVAlongStroke'}

# Nodes whose value is an output's own (`RGB`, `Value`): shown as an input row
# with a negative index, which `_blenderkit_material.set_input` reads as an
# output.
OUTPUT_VALUE = {'ShaderNodeRGB', 'ShaderNodeValue'}

_BASE_PROPS = None


def _base_props():
    global _BASE_PROPS
    if _BASE_PROPS is None:
        _BASE_PROPS = set(bpy.types.Node.bl_rna.properties.keys())
    return _BASE_PROPS


def _tree(material_name):
    material = _mat._material(material_name)
    tree = material.node_tree
    if tree is None:
        raise Refusal(material.name + " has no node tree.")
    return material, tree


def _own_enums(node):
    """A node's own enum buttons, in RNA order, for a node the Material tab
    has no table for."""
    found = []
    base = _base_props()
    for prop in node.bl_rna.properties:
        if prop.identifier in base or prop.type != 'ENUM' or prop.is_readonly or prop.is_hidden:
            continue
        if prop.is_enum_flag:
            continue
        found.append(prop.identifier)
    return found


# The checkboxes a node's own buttons draw (`node_shader_buts_*`,
# `node_shader_*_layout`), after its menus.
BOOL_BUTTONS = {
    'ShaderNodeVectorRotate': ('invert',),
    'ShaderNodeRadialTiling': ('normalize',),
    'ShaderNodeRaycast': ('only_local',),
    'ShaderNodeTexSky': ('sun_disc',),
    'ShaderNodeTexNoise': ('normalize',),
    'ShaderNodeTexVoronoi': ('normalize',),
    'ShaderNodeMath': ('use_clamp',),
    'ShaderNodeMapRange': ('clamp',),
    'ShaderNodeMix': ('clamp_factor', 'clamp_result'),
    'ShaderNodeMixRGB': ('use_clamp',),
    'ShaderNodeBump': ('invert',),
    'ShaderNodeAmbientOcclusion': ('inside', 'only_local'),
    'ShaderNodeWireframe': ('use_pixel_size',),
    'ShaderNodeUVMap': ('from_instancer',),
    'ShaderNodeTexCoord': ('from_instancer',),
}


def _own_bools(node):
    """A Geometry or Function node's own checkboxes, in RNA order."""
    base = _base_props()
    return [p.identifier for p in node.bl_rna.properties
            if p.identifier not in base and p.identifier not in _SIDEBAR_BOOLS
            and p.type == 'BOOLEAN' and not p.is_readonly and not p.is_hidden
            and not getattr(p, 'is_array', False)]


# Checkboxes Blender draws in the sidebar, not on the node.
_SIDEBAR_BOOLS = {'is_active_output', 'use_custom_color', 'active_item', 'warning_propagation'}


def _bools(node):
    found = []
    names = BOOL_BUTTONS.get(node.bl_idname)
    if names is None:
        names = () if node.bl_idname.startswith('ShaderNode') else _own_bools(node)
    for identifier in names:
        rna = node.bl_rna.properties.get(identifier)
        if rna is None or rna.type != 'BOOLEAN':
            continue
        # Mix draws Clamp Result for colours only, Voronoi Normalize for the
        # features that have a distance to normalize.
        if identifier == 'clamp_result' and getattr(node, 'data_type', '') != 'RGBA':
            continue
        if node.bl_idname == 'ShaderNodeTexVoronoi' and (
                getattr(node, 'feature', '') == 'N_SPHERE_RADIUS'):
            continue
        found.append({'id': identifier, 'label': rna.name, 'kind': 'bool', 'on': bool(getattr(node, identifier))})
    return found


def _ramp(node):
    """A Color Ramp's band, as the node's widget draws it."""
    ramp = getattr(node, 'color_ramp', None)
    if ramp is None:
        return None
    rna = ramp.bl_rna.properties

    def name(identifier):
        value = getattr(ramp, identifier)
        return next((i.name for i in rna[identifier].enum_items if i.identifier == value), value)

    def options(identifier):
        return [[i.identifier, i.name] for i in rna[identifier].enum_items]

    return {'mode': ramp.color_mode, 'mode_name': name('color_mode'), 'modes': options('color_mode'),
            'interp': ramp.interpolation, 'interp_name': name('interpolation'),
            'interps': options('interpolation'),
            'hue': ramp.hue_interpolation, 'hue_name': name('hue_interpolation'),
            'hues': options('hue_interpolation'),
            'stops': [[round(_mat._finite(e.position), 6)] + [round(_mat._finite(c), 6) for c in e.color]
                      for e in ramp.elements]}


CURVE_LABELS = {'ShaderNodeRGBCurve': ['R', 'G', 'B', 'C'], 'ShaderNodeVectorCurve': ['X', 'Y', 'Z'],
                'ShaderNodeFloatCurve': ['']}
CURVE_SAMPLES = 48


def _curves(node):
    """A curve node's widget (RGB Curves, Vector Curves, Float Curve): each
    curve's points, and the curve itself sampled across the clip range as
    Blender evaluates it, for the drawing."""
    labels = CURVE_LABELS.get(node.bl_idname)
    mapping = getattr(node, 'mapping', None)
    if labels is None or mapping is None:
        return None
    mapping.initialize()
    lo_x, lo_y, hi_x, hi_y = mapping.clip_min_x, mapping.clip_min_y, mapping.clip_max_x, mapping.clip_max_y
    curves = []
    for curve in mapping.curves:
        samples = [round(_mat._finite(mapping.evaluate(curve, lo_x + (hi_x - lo_x) * i / (CURVE_SAMPLES - 1))), 5)
                   for i in range(CURVE_SAMPLES)]
        curves.append({'points': [[round(_mat._finite(p.location[0]), 5), round(_mat._finite(p.location[1]), 5),
                                   p.handle_type] for p in curve.points],
                       'samples': samples})
    return {'labels': labels[:len(curves)], 'clip': [lo_x, lo_y, hi_x, hi_y], 'curves': curves}


# A node's name fields (`prop_search` in Blender's node buttons): a UV map, a
# color attribute, an attribute or an AOV, chosen among the active object's.
NAME_BUTTONS = {
    'ShaderNodeUVMap': ('uv_map',), 'ShaderNodeNormalMap': ('uv_map',), 'ShaderNodeTangent': ('uv_map',),
    'ShaderNodeVertexColor': ('layer_name',), 'ShaderNodeAttribute': ('attribute_name',),
    'ShaderNodeOutputAOV': ('aov_name',),
}


OBJECT_BUTTONS = {'ShaderNodeTexCoord', 'ShaderNodeTexPointDensity'}


def _name_choices(identifier):
    obj = bpy.context.view_layer.objects.active
    data = getattr(obj, 'data', None)
    if identifier == 'uv_map':
        return [l.name for l in getattr(data, 'uv_layers', ())]
    if identifier == 'layer_name':
        return [a.name for a in getattr(data, 'color_attributes', ())]
    if identifier == 'attribute_name':
        return [a.name for a in getattr(data, 'attributes', ()) if not a.name.startswith('.')]
    if identifier == 'aov_name':
        return [a.name for a in bpy.context.view_layer.aovs]
    return []


def _name_props(node):
    found = []
    for identifier in NAME_BUTTONS.get(node.bl_idname, ()):
        rna = node.bl_rna.properties.get(identifier)
        if rna is None or rna.type != 'STRING':
            continue
        # A Tangent's UV map is drawn for its UV Map direction only.
        if node.bl_idname == 'ShaderNodeTangent' and getattr(node, 'direction_type', '') != 'UV_MAP':
            continue
        value = getattr(node, identifier)
        names = _name_choices(identifier)
        if value and value not in names:
            names.insert(0, value)
        found.append({'kind': 'prop', 'id': identifier, 'label': rna.name, 'value': value,
                      'options': [['', 'None']] + [[n, n] for n in names]})
    # An Object field (Texture Coordinate's, Point Density's): the scene's objects.
    rna = node.bl_rna.properties.get('object')
    if rna is not None and rna.type == 'POINTER' and node.bl_idname in OBJECT_BUTTONS:
        held = node.object
        found.append({'kind': 'prop', 'id': 'object', 'label': rna.name, 'value': held.name if held else '',
                      'options': [['', 'None']] + [[o.name, o.name] for o in bpy.context.scene.objects]})
    return found


def _images_prop(node):
    """An Image Texture's image, as a choice among the file's images."""
    if not hasattr(node, 'image') or node.bl_rna.properties.get('image') is None:
        return None
    names = sorted(i.name for i in bpy.data.images if i.type in ('IMAGE', 'UV_TEST', 'MULTILAYER'))
    return {'kind': 'prop', 'id': 'image', 'label': 'Image',
            'value': node.image.name if node.image is not None else '',
            'options': [['', 'None']] + [[n, n] for n in names]}


def inspector_items(node):
    """The active node's rows: Blender's own order where the Material tab
    knows the node, its enum buttons then its inputs otherwise."""
    if node.bl_idname in _mat.NODE_BUTTONS or node.bl_idname in _mat.PANELS:
        return _mat.node_items(node)
    items = []
    image = _images_prop(node)
    if image is not None:
        items.append(image)
    for identifier in _own_enums(node):
        prop = _mat._prop(node, identifier)
        if prop is not None and prop['options']:
            items.append(prop)
    items += _name_props(node)
    items += _mat.number_items(node)
    if node.bl_idname in OUTPUT_VALUE:
        for index, socket in enumerate(node.outputs):
            entry = {'kind': 'input', 'id': socket.identifier, 'index': -1 - index, 'label': socket.name,
                     'type': socket.type, 'hide_value': False, 'inactive': False, 'link': None,
                     'value': _mat._value(socket)}
            rna = socket.bl_rna.properties.get('default_value')
            if rna is not None:
                entry['subtype'] = getattr(rna, 'subtype', 'NONE')
            items.append(entry)
    for index, socket in enumerate(node.inputs):
        entry = _mat._input(node, socket, index)
        if entry is not None:
            items.append(entry)
    return items


def _summary(socket):
    """What an unlinked input holds, as the node's own row shows it."""
    if socket.is_linked or getattr(socket, 'hide_value', False):
        return None
    return _mat._value(socket)


def _socket(index, socket, is_input, in_panel=None):
    entry = {'i': index, 'id': socket.identifier, 'name': socket.name, 'type': socket.type,
             'linked': bool(socket.is_linked)}
    if in_panel and socket.identifier in in_panel:
        panel = in_panel[socket.identifier]
        entry['panel'] = panel
        # Its name inside the panel (`node_socket_get_label`): Thin Film
        # Thickness reads Thickness.
        short = _mat.SHORT_LABELS.get(socket.node.bl_idname, {}).get(socket.identifier)
        if short is None and socket.name.startswith(panel + ' '):
            short = socket.name[len(panel) + 1:]
        if short is not None:
            entry['label'] = short
    if is_input:
        value = _summary(socket)
        if value is not None:
            entry['value'] = value
            # A Factor is drawn as a slider, filled to its value.
            rna = socket.bl_rna.properties.get('default_value')
            subtype = getattr(rna, 'subtype', 'NONE') if rna is not None else 'NONE'
            if subtype != 'NONE':
                entry['sub'] = subtype
            soft = _mat.SOFT_RANGES.get(socket.node.bl_idname, {}).get(socket.identifier)
            if soft is not None:
                entry['min'], entry['max'] = soft
            elif rna is not None and socket.type in ('VALUE', 'INT'):
                entry['min'], entry['max'] = float(rna.soft_min), float(rna.soft_max)
    return entry


def _node_view(node):
    props = []
    buttons = []
    # A menu Blender draws inside a panel (Subsurface's Method, Specular's
    # Distribution) is that panel's first row, not one of the node's own.
    node_panels = _mat.PANELS.get(node.bl_idname, ())
    inside = {identifier for _, identifier, _ in node_panels if identifier}
    panel_props = {}
    for panel_name, identifier, _ in node_panels:
        prop = _mat._prop(node, identifier) if identifier else None
        if prop is not None:
            name = next((o[1] for o in prop['options'] if o[0] == prop['value']), prop['value'])
            panel_props[panel_name] = {'id': identifier, 'label': name, 'kind': 'enum'}
    for identifier in (_mat.NODE_BUTTONS.get(node.bl_idname) or [i for i in _own_enums(node) if i not in inside]):
        prop = _mat._prop(node, identifier)
        if prop is not None:
            name = next((o[1] for o in prop['options'] if o[0] == prop['value']), prop['value'])
            props.append(name)
            buttons.append({'id': identifier, 'label': name, 'kind': 'enum'})
    image = getattr(node, 'image', None) if hasattr(node, 'image') else None
    if image is not None:
        props.insert(0, image.name)
        buttons.insert(0, {'id': 'image', 'label': image.name, 'kind': 'image'})
    for prop in _name_props(node):
        # Drawn as the image's name is: a name, not a word to translate.
        buttons.append({'id': prop['id'], 'label': prop['value'] or prop['label'], 'kind': 'image'})
    if node.bl_idname == 'ShaderNodeTexIES':
        # The light profile: Blender's file field. The picked file is kept in
        # the .blend as a text, the node's Internal source.
        held = node.ies.name if node.ies is not None else os.path.basename(node.filepath or '')
        buttons.append({'id': 'ies', 'label': held or 'Open', 'kind': 'file'})
    buttons += _bools(node)
    # The node's own numbers (Sky Texture's Sun Elevation, Brick's Offset,
    # Bevel's Samples): a field each on the node, as Blender draws them.
    for item in _mat.number_items(node):
        value = item['value']
        if item.get('subtype') == 'ANGLE':
            shown = '%.1f°' % math.degrees(value)
        elif item['type'] == 'INT':
            shown = str(int(value))
        else:
            shown = '%.3f' % value
        buttons.append({'id': item['id'], 'label': item['label'], 'kind': 'number', 'shown': shown})
    # A node's panels (the Principled BSDF's Subsurface, Specular, …) are
    # closed on a new node in Blender: one row each, their inputs inside.
    panels = _mat.PANELS.get(node.bl_idname, ())
    in_panel = {sid: name for name, _, ids in panels for sid in ids}
    view = {
        'name': node.name,
        'label': node.label or node.bl_rna.name,
        'idname': node.bl_idname,
        'tag': getattr(node, 'color_tag', 'NONE'),
        'x': round(_mat._finite(node.location.x), 3),
        'y': round(_mat._finite(node.location.y), 3),
        'width': round(_mat._finite(node.width, 140.0), 3),
        'hide': bool(node.hide),
        'mute': bool(node.mute),
        'select': bool(node.select),
        'props': props,
        'buttons': buttons,
        'panel_props': panel_props,
        'ins': [_socket(i, s, True, in_panel) for i, s in enumerate(node.inputs)
                if s.enabled and not s.hide and s.bl_idname != 'NodeSocketVirtual'],
        'panels': [name for name, _, _ in panels],
        'outs': [_socket(i, s, False) for i, s in enumerate(node.outputs)
                 if s.enabled and not s.hide and s.bl_idname != 'NodeSocketVirtual'],
    }
    if node.bl_idname in OUTPUT_VALUE and node.outputs:
        view['holds'] = _mat._value(node.outputs[0])
    ramp = _ramp(node)
    if ramp is not None:
        view['ramp'] = ramp
    curves = _curves(node)
    if curves is not None:
        view['curves'] = curves
    if node.bl_idname == 'NodeFrame':
        view['frame'] = True
    if node.parent is not None:
        view['parent'] = node.parent.name
        # A framed node's location is its own in Blender 4.x and later
        # (`location_absolute`); read the absolute one where there is one.
        absolute = getattr(node, 'location_absolute', None)
        if absolute is not None:
            view['x'] = round(_mat._finite(absolute[0]), 3)
            view['y'] = round(_mat._finite(absolute[1]), 3)
    return view


def _index_of(sockets, socket):
    for i, s in enumerate(sockets):
        if s == socket:
            return i
    return -1


def tree_view(material, key=None):
    """`key` is what the tools name the tree's owner by, where that is not
    its own name (a World's)."""
    key = key or material.name
    tree = material.node_tree
    if tree is None:
        return {'material': key, 'nodes': [], 'links': [], 'active': None}
    links = []
    for link in tree.links:
        links.append({'fn': link.from_node.name, 'fs': _index_of(link.from_node.outputs, link.from_socket),
                      'tn': link.to_node.name, 'ts': _index_of(link.to_node.inputs, link.to_socket),
                      'valid': bool(link.is_valid), 'muted': bool(link.is_muted),
                      'type': link.from_socket.type})
    active = tree.nodes.active
    view = {'material': key, 'library': material.library is not None,
            'nodes': [_node_view(n) for n in tree.nodes], 'links': links,
            'active': active.name if active is not None else None}
    if active is not None and active.bl_idname != 'NodeFrame':
        view['inspector'] = {'name': active.name, 'type': active.bl_idname,
                             'label': active.label or active.bl_rna.name, 'items': inspector_items(active)}
    return view


def state(object_name, shader='OBJECT'):
    """The active object's active material's tree; with the editor's type
    set to World (`space.shader_type`), the scene's world's."""
    obj = bpy.data.objects.get(object_name)
    if shader == 'GEOMETRY':
        return geometry_state(obj)
    if shader == 'WORLD':
        scene = bpy.context.scene
        world = scene.world
        view = {'object': scene.name, 'mode': obj.mode if obj is not None else 'OBJECT', 'shader': 'WORLD',
                'takes': True, 'world': world.name if world is not None else None}
        if world is not None:
            view['tree'] = tree_view(world, _mat.WORLD + world.name)
        return view
    if obj is None:
        return {'object': None}
    view = {'object': obj.name, 'mode': obj.mode, 'type': obj.type,
            'data': obj.data.name if obj.data is not None else None,
            'takes': obj.data is not None and hasattr(obj.data, 'materials')}
    material = obj.active_material if view['takes'] else None
    if material is not None:
        view['tree'] = tree_view(material)
    return view


# ---------------------------------------------------------------------------
# The Add menu

_MENU = None
_RENAMED = {'ShaderNodeBsdfGlossy': 'ShaderNodeBsdfAnisotropic'}


def _menu_source():
    for base in bpy.utils.script_paths():
        path = os.path.join(base, 'startup', 'bl_ui', 'node_add_menu_shader.py')
        if os.path.exists(path):
            with open(path, encoding='utf-8') as handle:
                return handle.read()
    return None


def _parse_menu(source):
    """Blender's Add menu from its own file: each `NodeMenu` class with its
    label and the nodes it lists, submenus by their `menu_path`."""
    classes = re.split(r'\nclass ', source)
    by_path = {}
    order = []
    for body in classes[1:]:
        label = re.search(r'bl_label = "([^"]+)"', body)
        if label is None or '(node_add_menu.NodeMenu)' not in body.split('\n', 1)[0]:
            continue
        path = re.search(r'menu_path = "([^"]+)"', body)
        path = path.group(1) if path else label.group(1)
        entries = []
        found = list(re.finditer(r'draw_menu\(\s*layout,\s*"([^"]+)"|node_operator(?:_with_\w+)?\(\s*'
                                 r'(?:context,\s*)?layout,\s*"(\w+)"|layout\.separator\(\)', body))
        for place, match in enumerate(found):
            if match.group(1):
                entries.append(('menu', match.group(1), None))
            elif match.group(2):
                # The node's `poll=`, written before the next entry.
                rest = body[match.end():found[place + 1].start() if place + 1 < len(found) else len(body)]
                poll = re.search(r'poll=([^\n]+)', rest)
                entries.append(('node', match.group(2), poll.group(1) if poll else None))
            else:
                entries.append(('sep', None, None))
        if path not in by_path:
            order.append(path)
        by_path[path] = {'label': label.group(1), 'entries': entries}
    return by_path, order


def _in_world(poll):
    """Whether a node's poll lets it into a World's tree: no poll, one that
    names the World, or one that only keeps a light's tree out."""
    return poll is None or 'world_shader_nodes_poll' in poll or poll.startswith('not object_light')


def _resolve(by_path, path, world=False):
    menu = by_path.get(path)
    if menu is None:
        return None
    items = []
    for kind, value, poll in menu['entries']:
        if kind == 'menu':
            sub = _resolve(by_path, value, world)
            if sub is not None and sub['items']:
                items.append(sub)
        elif kind == 'node':
            if (not _in_world(poll)) if world else value in NOT_MATERIAL:
                continue
            # Glossy BSDF's type is still named for the Anisotropic BSDF it took in.
            value = _RENAMED.get(value, value) if getattr(bpy.types, value, None) is None else value
            cls = getattr(bpy.types, value, None)
            if cls is None or not value.startswith('ShaderNode'):
                continue
            items.append({'node': value, 'label': cls.bl_rna.name})
        elif items and items[-1] != 'sep':
            items.append('sep')
    while items and items[-1] == 'sep':
        items.pop()
    return {'menu': menu['label'], 'items': [({'sep': True} if i == 'sep' else i) for i in items]}


def world_new():
    """`world.new` from the editor's header: a world with its Background
    wired to the World Output, made the scene's."""
    world = bpy.data.worlds.new('World')
    if world.node_tree is None:
        world.use_nodes = True
    bpy.context.scene.world = world
    return world.name


def add_menu(shader='OBJECT'):
    """Blender's Add menu for a material, or for a World: `[{menu, items:
    [{node, label} | {menu, items} | {sep}]}]`."""
    global _MENU
    if shader == 'GEOMETRY':
        return geometry_add_menu()
    world = shader == 'WORLD'
    if _MENU is None:
        _MENU = {}
    if world in _MENU:
        return _MENU[world]
    source = _menu_source()
    menus = []
    if source is not None:
        by_path, order = _parse_menu(source)
        nested = {value for menu in by_path.values() for kind, value, _ in menu['entries'] if kind == 'menu'}
        for path in order:
            if path in nested or '/' in path:
                continue
            resolved = _resolve(by_path, path, world)
            if resolved is not None and resolved['items']:
                menus.append(resolved)
    _MENU[world] = menus
    return menus


# ---------------------------------------------------------------------------
# The tools

def _select_only(tree, nodes):
    wanted = set(n.name for n in nodes)
    for node in tree.nodes:
        node.select = node.name in wanted
    if nodes:
        tree.nodes.active = nodes[-1]


_DATA_TYPES = {'VALUE', 'INT', 'BOOLEAN', 'VECTOR', 'RGBA', 'ROTATION'}


def _fit(a, b):
    """How well an output of type `a` goes into an input of type `b`: 2 the
    same type, 1 one Blender converts, 0 not at all."""
    if a == b:
        return 2
    if a in _DATA_TYPES and b in _DATA_TYPES:
        return 1
    if {a, b} <= {'RGBA', 'SHADER'} or {a, b} <= {'ROTATION', 'MATRIX'}:
        return 1
    return 0


def _shown(sockets):
    return [s for s in sockets if s.enabled and not s.hide and s.bl_idname != 'NodeSocketVirtual']


def _best_input(node, kind):
    """The node's first free input that takes `kind`, one of its own type first."""
    best = None
    for socket in _shown(node.inputs):
        if socket.is_linked and not socket.is_multi_input:
            continue
        score = _fit(kind, socket.type)
        if score and (best is None or score > best[0]):
            best = (score, socket)
    return best[1] if best else None


def _best_output(node, kind):
    best = None
    for socket in _shown(node.outputs):
        score = _fit(socket.type, kind)
        if score and (best is None or score > best[0]):
            best = (score, socket)
    return best[1] if best else None


def _insert(tree, node, link, align=False):
    """`node` put into `link`, as a node dropped on a link is in Blender
    (`node_insert_on_link_flags`): the link's source into the node's first
    input of its kind, the node's first output of the kind into what the link
    fed. False where the node has no such pair of sockets."""
    source, target = link.from_socket, link.to_socket
    taken, given = _best_input(node, source.type), _best_output(node, target.type)
    if taken is None or given is None:
        return False
    before, after = source.node, target.node
    tree.links.new(source, taken)
    tree.links.new(given, target)
    # Room made for it, as Blender's Auto-offset does: the node sits after
    # the link's source, and what the link fed moves right with all it feeds.
    margin = 40.0
    left = before.location.x + before.width + margin
    short = left + node.width + margin - after.location.x
    if short > 0:
        moved, queue = set(), [after]
        while queue:
            one = queue.pop()
            if one.name in moved or one == node or one == before:
                continue
            moved.add(one.name)
            one.location.x += short
            queue += [l.to_node for o in one.outputs for l in o.links]
    node.location.x = left
    if align:
        node.location.y = before.location.y
    return True


def _link_into(tree, material, to_node, to_index):
    node = _mat._node(material, to_node)
    if not 0 <= to_index < len(node.inputs):
        raise Refusal("There is no such socket.")
    found = next((l for l in tree.links if l.to_socket == node.inputs[to_index]), None)
    if found is None:
        raise Refusal("That link is gone.")
    return found


def insert_on_link(material_name, node_name, to_node, to_index):
    """A node dropped on a link."""
    material, tree = _tree(material_name)
    node = _mat._node(material, node_name)
    link = _link_into(tree, material, to_node, to_index)
    if link.from_node == node or link.to_node == node:
        return False
    done = _insert(tree, node, link)
    tree.update_tag()
    return done


def add_node(material_name, idname, x, y, on_link=None, wire=None):
    """Add ▸ a node, at a place in the tree, selected and active as
    `node.add_node` leaves it. `on_link` (the node and input a link ends at)
    puts it into that link; `wire` (a node, a socket's index, whether it is
    an output) is a link dragged to empty space, which the new node takes."""
    name = _add_node(material_name, idname, x, y)
    material, tree = _tree(material_name)
    node = tree.nodes[name]
    if on_link is not None:
        try:
            _insert(tree, node, _link_into(tree, material, on_link[0], on_link[1]), align=True)
        except Refusal:
            pass
    elif wire is not None:
        other = _mat._node(material, wire[0])
        if wire[2] and 0 <= wire[1] < len(other.outputs):
            taken = _best_input(node, other.outputs[wire[1]].type)
            if taken is not None:
                tree.links.new(other.outputs[wire[1]], taken)
        elif not wire[2] and 0 <= wire[1] < len(other.inputs):
            given = _best_output(node, other.inputs[wire[1]].type)
            if given is not None:
                tree.links.new(given, other.inputs[wire[1]])
    tree.update_tag()
    return name


def _add_node(material_name, idname, x, y):
    material, tree = _tree(material_name)
    if getattr(bpy.types, idname, None) is None:
        raise Refusal("This Blender has no node type " + repr(idname) + ".")
    try:
        node = tree.nodes.new(idname)
    except RuntimeError as error:
        raise Refusal(str(error).strip())
    node.location = (x, y)
    if idname in ZONES:
        # A zone is its two nodes, paired, its Geometry carried across
        # (`node.add_zone`).
        output = tree.nodes.new(ZONES[idname])
        output.location = (x + 300, y)
        node.pair_with_output(output)
        carried = next((s for s in node.outputs if s.type == 'GEOMETRY'), None)
        taken = next((s for s in output.inputs if s.type == 'GEOMETRY'), None)
        if carried is not None and taken is not None:
            tree.links.new(carried, taken)
        _select_only(tree, [output, node])
        tree.update_tag()
        return node.name
    _select_only(tree, [node])
    tree.update_tag()
    return node.name


def select(material_name, names, extend=False):
    material, tree = _tree(material_name)
    picked = [tree.nodes[n] for n in names if n in tree.nodes]
    if extend:
        for node in picked:
            node.select = not node.select
        if picked and picked[-1].select:
            tree.nodes.active = picked[-1]
    else:
        _select_only(tree, picked)


def move(material_name, places):
    """`places`: `[[name, x, y], …]`, each node's new top-left corner."""
    material, tree = _tree(material_name)
    for name, x, y in places:
        node = tree.nodes.get(name)
        if node is None:
            continue
        if node.parent is not None and hasattr(node, 'location_absolute'):
            node.location_absolute = (x, y)
        else:
            node.location = (x, y)
    tree.update_tag()


def delete(material_name, names):
    material, tree = _tree(material_name)
    removed = 0
    for name in names:
        node = tree.nodes.get(name)
        if node is not None:
            tree.nodes.remove(node)
            removed += 1
    if removed == 0:
        raise Refusal("No node is selected.")
    tree.update_tag()


def duplicate(material_name, names, dx=40.0, dy=-40.0):
    """Shift D without the move: copies of the nodes with their settings, their
    unlinked values and the links between them, offset and selected."""
    material, tree = _tree(material_name)
    sources = [tree.nodes[n] for n in names if n in tree.nodes]
    if not sources:
        raise Refusal("No node is selected.")
    base = _base_props()
    copies = {}
    for node in sources:
        copy = tree.nodes.new(node.bl_idname)
        for prop in node.bl_rna.properties:
            if prop.identifier in base or prop.is_readonly:
                continue
            try:
                setattr(copy, prop.identifier, getattr(node, prop.identifier))
            except (AttributeError, TypeError, ValueError, RuntimeError):
                pass
        copy.label, copy.mute, copy.hide, copy.width = node.label, node.mute, node.hide, node.width
        copy.location = (node.location.x + dx, node.location.y + dy)
        for a, b in list(zip(node.inputs, copy.inputs)) + list(zip(node.outputs, copy.outputs)):
            if hasattr(a, 'default_value'):
                try:
                    b.default_value = a.default_value
                except (AttributeError, TypeError, ValueError):
                    pass
        copies[node.name] = copy
    for link in list(tree.links):
        if link.to_node.name in copies:
            target = copies[link.to_node.name].inputs[_index_of(link.to_node.inputs, link.to_socket)]
            if link.from_node.name in copies:
                source = copies[link.from_node.name].outputs[_index_of(link.from_node.outputs, link.from_socket)]
            else:
                source = link.from_socket
            tree.links.new(source, target)
    _select_only(tree, list(copies.values()))
    tree.update_tag()
    return [c.name for c in copies.values()]


def link(material_name, from_node, from_index, to_node, to_index):
    """A link dragged from an output to an input. An input takes one link, so
    what it had goes, as Blender's drag replaces it."""
    material, tree = _tree(material_name)
    a, b = _mat._node(material, from_node), _mat._node(material, to_node)
    if a == b:
        raise Refusal("A node cannot be linked to itself.")
    if not 0 <= from_index < len(a.outputs) or not 0 <= to_index < len(b.inputs):
        raise Refusal("There is no such socket.")
    made = tree.links.new(a.outputs[from_index], b.inputs[to_index])
    tree.update_tag()
    return bool(made.is_valid)


def unlink(material_name, to_node, to_index):
    """The link into an input, cut."""
    material, tree = _tree(material_name)
    node = _mat._node(material, to_node)
    if not 0 <= to_index < len(node.inputs):
        raise Refusal("There is no such socket.")
    cut = [l for l in tree.links if l.to_node == node and l.to_socket == node.inputs[to_index]]
    if not cut:
        raise Refusal(node.inputs[to_index].name + " has no link.")
    for l in cut:
        tree.links.remove(l)
    tree.update_tag()


def mute(material_name, names):
    """M: each node's mute, toggled."""
    material, tree = _tree(material_name)
    nodes = [tree.nodes[n] for n in names if n in tree.nodes]
    if not nodes:
        raise Refusal("No node is selected.")
    for node in nodes:
        node.mute = not node.mute
    tree.update_tag()


def collapse(material_name, names):
    """H: each node's Collapse, toggled together as `node.hide_toggle` does."""
    material, tree = _tree(material_name)
    nodes = [tree.nodes[n] for n in names if n in tree.nodes]
    if not nodes:
        raise Refusal("No node is selected.")
    hide = not all(n.hide for n in nodes)
    for node in nodes:
        node.hide = hide


def set_bool(material_name, node_name, identifier, on):
    """A node's checkbox (Normalize, Clamp, …)."""
    material, tree = _tree(material_name)
    node = _mat._node(material, node_name)
    if identifier not in [b['id'] for b in _bools(node)]:
        raise Refusal(node.name + " has no checkbox " + repr(identifier) + ".")
    setattr(node, identifier, bool(on))
    tree.update_tag()


def _color_ramp(material_name, node_name):
    material, tree = _tree(material_name)
    node = _mat._node(material, node_name)
    ramp = getattr(node, 'color_ramp', None)
    if ramp is None:
        raise Refusal(node.name + " has no color ramp.")
    return tree, ramp


def ramp_add(material_name, node_name, active):
    """The ramp's +: a stop halfway to the active stop's neighbour, in the
    ramp's colour there (`colorband_add`). Returns the new stop's index."""
    tree, ramp = _color_ramp(material_name, node_name)
    stops = ramp.elements
    if len(stops) >= 32:
        raise Refusal("A color ramp holds 32 stops.")
    cur = min(max(int(active), 0), len(stops) - 1)
    position = 0.5
    if len(stops) > 1:
        other = cur - 1 if cur > 0 else cur + 1
        position = (stops[other].position + stops[cur].position) * 0.5
    new = stops.new(position)
    tree.update_tag()
    for i, e in enumerate(stops):
        if e == new:
            return i
    return cur


def ramp_remove(material_name, node_name, index):
    """The ramp's −: the active stop deleted; the last one stays."""
    tree, ramp = _color_ramp(material_name, node_name)
    stops = ramp.elements
    if len(stops) < 2:
        raise Refusal("A color ramp keeps one stop.")
    if not 0 <= int(index) < len(stops):
        raise Refusal("The color ramp has no stop " + str(index) + ".")
    stops.remove(stops[int(index)])
    tree.update_tag()


def ramp_set(material_name, node_name, index, position=None, color=None):
    """A stop's position or colour. A stop moved past another keeps the
    band sorted, as dragging one does (`BKE_colorband_update_sort`).
    Returns the stop's index afterwards."""
    tree, ramp = _color_ramp(material_name, node_name)
    stops = ramp.elements
    index = int(index)
    if not 0 <= index < len(stops):
        raise Refusal("The color ramp has no stop " + str(index) + ".")
    if color is not None:
        values = [float(c) for c in color]
        if len(values) == 3:
            values.append(stops[index].color[3])
        stops[index].color = values
    if position is not None:
        stops[index].position = min(max(float(position), 0.0), 1.0)
        held = [(e.position, tuple(e.color), i == index) for i, e in enumerate(stops)]
        ordered = sorted(held, key=lambda h: h[0])
        if ordered != held:
            for e, (p, c, _) in zip(stops, ordered):
                e.position = p
                e.color = c
            index = next(i for i, h in enumerate(ordered) if h[2])
    tree.update_tag()
    return index


def ramp_prop(material_name, node_name, identifier, value):
    """The ramp's Color Mode, Interpolation or hue interpolation."""
    tree, ramp = _color_ramp(material_name, node_name)
    if identifier not in ('color_mode', 'interpolation', 'hue_interpolation'):
        raise Refusal("The color ramp has no menu " + repr(identifier) + ".")
    setattr(ramp, identifier, value)
    tree.update_tag()


def ramp_flip(material_name, node_name):
    """The ramp's Flip Color Ramp."""
    tree, ramp = _color_ramp(material_name, node_name)
    held = [(e.position, tuple(e.color)) for e in ramp.elements]
    for e, (p, c) in zip(ramp.elements, reversed(held)):
        e.position = 1.0 - p
        e.color = c
    tree.update_tag()


def ramp_distribute(material_name, node_name, evenly=False):
    """Distribute Stops from Left, or Evenly (`colorband_distribute`): the
    stops spaced 1/n apart from 0, or 1/(n-1) so the last sits at 1."""
    tree, ramp = _color_ramp(material_name, node_name)
    stops = ramp.elements
    count = len(stops)
    if count > 1:
        gap = 1.0 / (count - 1 if evenly else count)
        for k in range(count):
            stops[k].position = gap * k
    tree.update_tag()


def ramp_reset(material_name, node_name):
    """Reset Color Ramp (`BKE_colorband_init`): black at 0, white at 1,
    RGB, Linear."""
    tree, ramp = _color_ramp(material_name, node_name)
    stops = ramp.elements
    while len(stops) > 1:
        stops.remove(stops[len(stops) - 1])
    stops[0].position = 0.0
    stops[0].color = (0.0, 0.0, 0.0, 1.0)
    last = stops.new(1.0)
    last.color = (1.0, 1.0, 1.0, 1.0)
    ramp.color_mode = 'RGB'
    ramp.interpolation = 'LINEAR'
    tree.update_tag()


def _mapping(material_name, node_name, curve):
    material, tree = _tree(material_name)
    node = _mat._node(material, node_name)
    mapping = getattr(node, 'mapping', None)
    if mapping is None or node.bl_idname not in CURVE_LABELS:
        raise Refusal(node.name + " has no curve.")
    if not 0 <= int(curve) < len(mapping.curves):
        raise Refusal(node.name + " has no curve " + str(curve) + ".")
    return tree, mapping, mapping.curves[int(curve)]


def _clipped(mapping, x, y):
    return (min(max(float(x), mapping.clip_min_x), mapping.clip_max_x),
            min(max(float(y), mapping.clip_min_y), mapping.clip_max_y))


def _curve_done(tree, mapping):
    mapping.update()
    tree.update_tag()


def ies_open(material_name, node_name, path):
    """An IES Texture's light profile, read from the picked file."""
    material, tree = _tree(material_name)
    node = _mat._node(material, node_name)
    if node.bl_idname != 'ShaderNodeTexIES':
        raise Refusal(node.name + " takes no IES file.")
    try:
        with open(path, 'r', encoding='latin-1') as handle:
            content = handle.read()
    except OSError as error:
        raise Refusal("The file could not be read: " + str(error))
    if 'IESNA' not in content[:200].upper() and 'TILT' not in content.upper():
        raise Refusal(os.path.basename(path) + " is not an IES light profile.")
    text = bpy.data.texts.new(os.path.basename(path))
    text.from_string(content)
    node.mode = 'INTERNAL'
    node.ies = text
    tree.update_tag()


def curve_move(material_name, node_name, curve, index, x, y):
    """A curve point dragged. Returns its index after Blender sorts the points."""
    tree, mapping, line = _mapping(material_name, node_name, curve)
    if not 0 <= int(index) < len(line.points):
        raise Refusal("The curve has no point " + str(index) + ".")
    place = _clipped(mapping, x, y)
    point = line.points[int(index)]
    point.location = place
    for p in line.points:
        p.select = False
    point.select = True
    _curve_done(tree, mapping)
    return next((i for i, p in enumerate(line.points) if p.select), int(index))


def curve_add(material_name, node_name, curve, x, y):
    """A point added where the curve was tapped. Returns its index."""
    tree, mapping, line = _mapping(material_name, node_name, curve)
    place = _clipped(mapping, x, y)
    for p in line.points:
        p.select = False
    line.points.new(*place).select = True
    _curve_done(tree, mapping)
    return next((i for i, p in enumerate(line.points) if p.select), 0)


def curve_remove(material_name, node_name, curve, index):
    """Delete Points: the curve keeps two."""
    tree, mapping, line = _mapping(material_name, node_name, curve)
    if len(line.points) <= 2:
        raise Refusal("A curve keeps two points.")
    if not 0 <= int(index) < len(line.points):
        raise Refusal("The curve has no point " + str(index) + ".")
    line.points.remove(line.points[int(index)])
    _curve_done(tree, mapping)


def curve_handle(material_name, node_name, curve, index, handle):
    """The point's handle type: AUTO, AUTO_CLAMPED or VECTOR."""
    tree, mapping, line = _mapping(material_name, node_name, curve)
    if not 0 <= int(index) < len(line.points):
        raise Refusal("The curve has no point " + str(index) + ".")
    line.points[int(index)].handle_type = handle
    _curve_done(tree, mapping)


def curve_reset(material_name, node_name, curve):
    """Reset Curve: the straight line from corner to corner of the clip range."""
    tree, mapping, line = _mapping(material_name, node_name, curve)
    while len(line.points) > 2:
        line.points.remove(line.points[1])
    line.points[0].location = (mapping.clip_min_x, mapping.clip_min_y)
    line.points[1].location = (mapping.clip_max_x, mapping.clip_max_y)
    for p in line.points:
        p.handle_type = 'AUTO'
    _curve_done(tree, mapping)


# ---------------------------------------------------------------------------
# Geometry Nodes

GEOMETRY = _mat.GEOMETRY
ZONES = {'GeometryNodeSimulationInput': 'GeometryNodeSimulationOutput',
         'GeometryNodeRepeatInput': 'GeometryNodeRepeatOutput',
         'GeometryNodeForeachGeometryElementInput': 'GeometryNodeForeachGeometryElementOutput',
         'NodeClosureInput': 'NodeClosureOutput'}
_ZONE_CALLS = {'simulation_zone': 'GeometryNodeSimulationInput', 'repeat_zone': 'GeometryNodeRepeatInput',
               'for_each_element_zone': 'GeometryNodeForeachGeometryElementInput',
               'closure_zone': 'NodeClosureInput'}
# What a Geometry Nodes modifier goes on (`BKE_modifier` object types).
GEOMETRY_TYPES = {'MESH', 'CURVE', 'CURVES', 'SURFACE', 'FONT', 'POINTCLOUD', 'VOLUME', 'GREASEPENCIL', 'LATTICE'}
_GEOMETRY_MENU = None


def _nodes_modifier(obj):
    """The Geometry Nodes modifier the editor shows: the active modifier
    where it is one, the first otherwise."""
    if obj is None:
        return None
    active = obj.modifiers.active
    if active is not None and active.type == 'NODES':
        return active
    return next((m for m in obj.modifiers if m.type == 'NODES'), None)


def geometry_state(obj):
    if obj is None:
        return {'object': None, 'shader': 'GEOMETRY'}
    view = {'object': obj.name, 'mode': obj.mode, 'type': obj.type, 'shader': 'GEOMETRY',
            'data': obj.data.name if obj.data is not None else None,
            'takes': obj.type in GEOMETRY_TYPES,
            'modifiers': [m.name for m in obj.modifiers if m.type == 'NODES'],
            'groups': []}
    modifier = _nodes_modifier(obj) if view['takes'] else None
    view['groups'] = modifier_groups(modifier.node_group if modifier is not None else None)
    if modifier is not None:
        view['modifier'] = modifier.name
        group = modifier.node_group
        if group is not None:
            view['group'] = group.name
            view['tree'] = tree_view(_mat._GroupOwner(group), GEOMETRY + group.name)
            view['interface'] = interface_view(group)
    return view


def _new_group(name='Geometry Nodes'):
    """Blender's `geometry_node_group_empty_new`: a Geometry in, a Geometry
    out, wired straight through."""
    group = bpy.data.node_groups.new(name, 'GeometryNodeTree')
    group.interface.new_socket('Geometry', in_out='INPUT', socket_type='NodeSocketGeometry')
    group.interface.new_socket('Geometry', in_out='OUTPUT', socket_type='NodeSocketGeometry')
    group.is_modifier = True
    source = group.nodes.new('NodeGroupInput')
    source.location = (-340, 0)
    source.select = False
    result = group.nodes.new('NodeGroupOutput')
    result.location = (200, 0)
    result.is_active_output = True
    result.select = False
    group.links.new(source.outputs[0], result.inputs[0])
    return group


def _object(object_name):
    obj = bpy.data.objects.get(object_name)
    if obj is None:
        raise Refusal("There is no object called " + repr(object_name) + ".")
    if obj.type not in GEOMETRY_TYPES:
        raise Refusal(obj.name + " takes no Geometry Nodes modifier.")
    if obj.library is not None:
        raise Refusal(obj.name + " is linked from a library and cannot be edited here.")
    return obj


def geometry_new(object_name):
    """The header's New (`node.new_geometry_nodes_modifier`): a new group on
    the shown modifier where it has none, on a new modifier otherwise."""
    obj = _object(object_name)
    modifier = _nodes_modifier(obj)
    if modifier is None or modifier.node_group is not None:
        modifier = obj.modifiers.new('GeometryNodes', 'NODES')
        if modifier is None:
            raise Refusal(obj.name + " takes no Geometry Nodes modifier.")
    modifier.node_group = _new_group()
    obj.modifiers.active = modifier
    obj.update_tag()
    return modifier.name


def geometry_assign(object_name, modifier_name, group_name):
    """The header's node group menu: another group for the modifier ('' for
    none)."""
    obj = _object(object_name)
    modifier = obj.modifiers.get(modifier_name)
    if modifier is None or modifier.type != 'NODES':
        raise Refusal(obj.name + " has no Geometry Nodes modifier called " + repr(modifier_name) + ".")
    group = bpy.data.node_groups.get(group_name) if group_name else None
    if group_name and (group is None or group.bl_idname != 'GeometryNodeTree'):
        raise Refusal("There is no Geometry Nodes group called " + repr(group_name) + ".")
    if group is not None and not group.is_modifier:
        raise Refusal(group.name + " is not a modifier's node group.")
    if group is not None:
        # Before it is assigned: the gate refuses a group too heavy to make as
        # well, but by then it is on the modifier and all it can do is hide
        # the object's modifiers.
        import _blenderkit_budget
        _blenderkit_budget.price(modifier, 'node_group', group, change=group.name,
                                 instead="Lower the group's counts first, or choose another")
    modifier.node_group = group
    obj.update_tag()


def geometry_modifier(object_name, modifier_name):
    """Which of the object's Geometry Nodes modifiers the editor shows: the
    active modifier, as a click on it in the Modifiers tab makes it."""
    obj = _object(object_name)
    modifier = obj.modifiers.get(modifier_name)
    if modifier is None or modifier.type != 'NODES':
        raise Refusal(obj.name + " has no Geometry Nodes modifier called " + repr(modifier_name) + ".")
    obj.modifiers.active = modifier


def geometry_rename(group_name, name):
    owner, tree = _tree(GEOMETRY + group_name)
    name = name.strip()
    if not name:
        raise Refusal("A node group needs a name.")
    tree.name = name
    return tree.name


# The group's sockets (its Group Input and Group Output), as the sidebar's
# Group tab lists them.
SOCKET_TYPES = [('NodeSocketGeometry', 'Geometry'), ('NodeSocketFloat', 'Float'), ('NodeSocketInt', 'Integer'),
                ('NodeSocketBool', 'Boolean'), ('NodeSocketVector', 'Vector'), ('NodeSocketColor', 'Color'),
                ('NodeSocketRotation', 'Rotation'), ('NodeSocketMatrix', 'Matrix'), ('NodeSocketString', 'String'),
                ('NodeSocketMenu', 'Menu'), ('NodeSocketObject', 'Object'), ('NodeSocketCollection', 'Collection'),
                ('NodeSocketMaterial', 'Material'), ('NodeSocketImage', 'Image')]


def _interface_sockets(group):
    return [i for i in group.interface.items_tree if i.item_type == 'SOCKET']


def interface_view(group):
    items = []
    for place, item in enumerate(_interface_sockets(group)):
        entry = {'index': place, 'id': item.identifier, 'name': item.name, 'in_out': item.in_out,
                 'socket': item.socket_type, 'type': _SOCKET_KIND.get(item.socket_type, 'CUSTOM')}
        items.append(entry)
    return {'items': items, 'types': [list(t) for t in SOCKET_TYPES]}


_SOCKET_KIND = {'NodeSocketGeometry': 'GEOMETRY', 'NodeSocketFloat': 'VALUE', 'NodeSocketInt': 'INT',
                'NodeSocketBool': 'BOOLEAN', 'NodeSocketVector': 'VECTOR', 'NodeSocketColor': 'RGBA',
                'NodeSocketRotation': 'ROTATION', 'NodeSocketMatrix': 'MATRIX', 'NodeSocketString': 'STRING',
                'NodeSocketMenu': 'MENU', 'NodeSocketObject': 'OBJECT', 'NodeSocketCollection': 'COLLECTION',
                'NodeSocketMaterial': 'MATERIAL', 'NodeSocketImage': 'IMAGE'}


def _retag_users(group):
    group.update_tag()
    for obj in bpy.data.objects:
        if any(m.type == 'NODES' and m.node_group == group for m in obj.modifiers):
            obj.update_tag()


def interface_add(group_name, in_out='INPUT', socket_type='NodeSocketFloat', name=''):
    """The Group tab's + ▸ Input or Output (`node.interface_item_new`)."""
    owner, tree = _tree(GEOMETRY + group_name)
    if in_out not in ('INPUT', 'OUTPUT'):
        raise Refusal("A group socket is an Input or an Output.")
    if socket_type not in _SOCKET_KIND:
        raise Refusal("A Geometry Nodes group has no socket type " + repr(socket_type) + ".")
    try:
        item = tree.interface.new_socket(name or 'Socket', in_out=in_out, socket_type=socket_type)
    except (RuntimeError, TypeError) as error:
        raise Refusal(str(error).strip())
    _retag_users(tree)
    return item.identifier


def _interface_item(tree, index):
    sockets = _interface_sockets(tree)
    if not 0 <= index < len(sockets):
        raise Refusal(tree.name + " has no group socket " + str(index) + ".")
    return sockets[index]


def interface_remove(group_name, index):
    owner, tree = _tree(GEOMETRY + group_name)
    tree.interface.remove(_interface_item(tree, index))
    _retag_users(tree)


def interface_rename(group_name, index, name):
    owner, tree = _tree(GEOMETRY + group_name)
    name = name.strip()
    if not name:
        raise Refusal("A group socket needs a name.")
    _interface_item(tree, index).name = name
    _retag_users(tree)


def interface_type(group_name, index, socket_type):
    owner, tree = _tree(GEOMETRY + group_name)
    if socket_type not in _SOCKET_KIND:
        raise Refusal("A Geometry Nodes group has no socket type " + repr(socket_type) + ".")
    _interface_item(tree, index).socket_type = socket_type
    _retag_users(tree)


def modifier_groups(shown=None):
    """The names a modifier's Node Group menu offers: the file's groups that
    are modifiers (`rna_NodesModifier_node_group_poll`), and the one it has."""
    return sorted({g.name for g in bpy.data.node_groups
                   if g.bl_idname == 'GeometryNodeTree' and (g.is_modifier or g == shown)})


def _parse_geometry_menu(source):
    classes = re.split(r'\nclass ', source)
    by_path = {}
    for body in classes[1:]:
        head = body.split('\n', 1)[0]
        label = re.search(r'bl_label = "([^"]*)"', body)
        if label is None or '(node_add_menu.NodeMenu)' not in head:
            continue
        path = re.search(r'menu_path = "([^"]+)"', body)
        path = path.group(1) if path else label.group(1)
        entries = []
        pattern = (r'draw_menu\(\s*layout,\s*(?:path=)?"([^"]+)"'
                   r'|node_operator(?:_with_\w+)?\(\s*(?:context,\s*)?layout,\s*"(\w+)"'
                   r'|self\.(simulation_zone|repeat_zone|for_each_element_zone|closure_zone)\(\s*layout,\s*label="([^"]+)"'
                   r'|self\.(color_mix_node)\('
                   r'|layout\.separator\(\)')
        for match in re.finditer(pattern, body):
            if match.group(1):
                entries.append(('menu', match.group(1), None))
            elif match.group(2):
                entries.append(('node', match.group(2), None))
            elif match.group(3):
                entries.append(('node', _ZONE_CALLS[match.group(3)], match.group(4)))
            elif match.group(5):
                entries.append(('node', 'ShaderNodeMix', 'Mix Color'))
            else:
                entries.append(('sep', None, None))
        by_path.setdefault(path, {'label': label.group(1), 'entries': entries})
    return by_path


def _resolve_geometry(by_path, path, usable, seen=()):
    menu = by_path.get(path)
    if menu is None or path in seen:
        return None
    items = []
    listed = set()
    for kind, value, label in menu['entries']:
        if kind == 'menu':
            sub = _resolve_geometry(by_path, value, usable, seen + (path,))
            if sub is not None and sub['items']:
                items.append(sub)
        elif kind == 'node':
            if value not in usable or value in listed:
                continue
            listed.add(value)
            items.append({'node': value, 'label': label or usable[value]})
        elif items and items[-1] != 'sep':
            items.append('sep')
    while items and items[-1] == 'sep':
        items.pop()
    return {'menu': menu['label'] or path, 'items': [({'sep': True} if i == 'sep' else i) for i in items]}


def geometry_add_menu():
    """Blender's Add menu for a Geometry Nodes tree, from its own file; a
    node this Blender cannot make in such a tree is left out."""
    global _GEOMETRY_MENU
    if _GEOMETRY_MENU is not None:
        return _GEOMETRY_MENU
    source = None
    for base in bpy.utils.script_paths():
        path = os.path.join(base, 'startup', 'bl_ui', 'node_add_menu_geometry.py')
        if os.path.exists(path):
            with open(path, encoding='utf-8') as handle:
                source = handle.read()
            break
    menus = []
    if source is not None:
        by_path = _parse_geometry_menu(source)
        wanted = {value for menu in by_path.values() for kind, value, _ in menu['entries'] if kind == 'node'}
        scratch = bpy.data.node_groups.new('.bk-menu', 'GeometryNodeTree')
        usable = {}
        try:
            for idname in sorted(wanted):
                if getattr(bpy.types, idname, None) is None:
                    continue
                try:
                    node = scratch.nodes.new(idname)
                except RuntimeError:
                    continue
                usable[idname] = node.bl_rna.name
        finally:
            bpy.data.node_groups.remove(scratch)
        root = by_path.get('Root')
        order = [value for kind, value, _ in root['entries'] if kind == 'menu'] if root else []
        for path in order:
            if path == 'Group':
                continue
            resolved = _resolve_geometry(by_path, path, usable)
            if resolved is not None and resolved['items']:
                menus.append(resolved)
    _GEOMETRY_MENU = menus
    return menus


def dump(object_name):
    return json.dumps(state(object_name))
