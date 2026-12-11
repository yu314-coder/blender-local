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


def _bools(node):
    found = []
    for identifier in BOOL_BUTTONS.get(node.bl_idname, ()):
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
    buttons += _bools(node)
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
        'ins': [_socket(i, s, True, in_panel) for i, s in enumerate(node.inputs) if s.enabled and not s.hide],
        'panels': [name for name, _, _ in panels],
        'outs': [_socket(i, s, False) for i, s in enumerate(node.outputs) if s.enabled and not s.hide],
    }
    if node.bl_idname in OUTPUT_VALUE and node.outputs:
        view['holds'] = _mat._value(node.outputs[0])
    ramp = _ramp(node)
    if ramp is not None:
        view['ramp'] = ramp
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


def add_node(material_name, idname, x, y):
    """Add ▸ a node, at a place in the tree, selected and active as
    `node.add_node` leaves it."""
    material, tree = _tree(material_name)
    if getattr(bpy.types, idname, None) is None:
        raise Refusal("This Blender has no node type " + repr(idname) + ".")
    try:
        node = tree.nodes.new(idname)
    except RuntimeError as error:
        raise Refusal(str(error).strip())
    node.location = (x, y)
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
    if identifier not in BOOL_BUTTONS.get(node.bl_idname, ()):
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


def dump(object_name):
    return json.dumps(state(object_name))
