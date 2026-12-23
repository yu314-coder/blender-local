"""A Geometry Nodes modifier's panel in the Modifiers tab: what Blender draws in
it, and what its rows set.

`state` is the panel as `draw_geometry_nodes_modifier_ui` draws it
(geometry_nodes_caller_ui.cc and node_caller_ui.cc, the same in 5.2.1 and in
the app's 5.3): the Node Group row where the modifier shows it, the group's
inputs in its interface's order with their panels inside each other, what
nodes warn of, and Output Attributes. Blender keeps every part of it, so
nothing here is the app's own:

  * `modifier.properties.inputs.<identifier>` holds an input: its `type`
    (a value, an attribute's name or a Grease Pencil layer's), `value` with
    its range, unit and choices in RNA, `attribute_name`, `layer_name`. A
    Geometry, a Matrix, a Bundle and a Closure have no `value`, and Blender
    draws no row for them.
  * `modifier.is_input_visible` is false for a row that only another choice of
    a menu would use, which Blender leaves out; `is_input_used` is false for
    one that changes nothing now, which it greys and still edits.
  * `modifier.properties.panels.open_<uid>` says which panels are open, saved
    with the file. A panel whose first input is marked as its toggle
    (`is_panel_toggle`) has that input's checkbox in its header. A panel with
    no row to show is left out.
  * A row's name without its panel's: "Randomness Bendiness" in the panel
    Randomness reads "Bendiness".
  * The button at a row's end, which gives the input an attribute instead of a
    value, is drawn where the group takes a field there
    (`input_has_attribute_toggle`). The `type` enum offers ATTRIBUTE on every
    number, so it does not say; the interface's `structure_type` does, or for
    an automatic one the type Blender inferred on the group's input nodes.
"""
import os

import bpy

import _blenderkit_nodes as _nodes

Refusal = RuntimeError

# What an input that holds a data-block picks from, by the type its property
# points at.
PICKED_FROM = {'Object': 'objects', 'Collection': 'collections', 'Material': 'materials', 'Image': 'images',
               'VectorFont': 'fonts', 'Sound': 'sounds'}
# Names nodes may not read (`allow_procedural_attribute_access`): Blender's
# list of attributes leaves them out.
RESERVED = ('.corner', '.edge', '.select', '.sculpt', '.hide', '.uv')
SEVERITY = {'ERROR': 0, 'WARNING': 1, 'INFO': 2}


def state(object_name, modifier_name):
    obj = bpy.data.objects.get(object_name)
    modifier = obj.modifiers.get(modifier_name) if obj is not None else None
    if modifier is None or modifier.type != 'NODES':
        return {'items': []}
    group = modifier.node_group
    view = {'object': obj.name, 'modifier': modifier.name, 'group': group.name if group is not None else None,
            'selector': modifier.show_group_selector, 'items': []}
    if view['selector']:
        view['groups'] = _nodes.modifier_groups(group)
    if group is None:
        return view
    panel = _Panel(obj, modifier)
    view['items'] = panel.rows(-1)
    view['lists'] = {kind: sorted(block.name for block in getattr(bpy.data, PICKED_FROM[kind]))
                     for kind in panel.picks}
    warnings = sorted(([w.type, w.message] for w in modifier.node_warnings),
                      key=lambda w: (SEVERITY.get(w[0], 3), w[1].lower()))
    if warnings:
        view['warnings'] = {'open': modifier.open_warnings_panel, 'items': warnings}
    outputs = panel.outputs()
    if outputs:
        view['outputs'] = {'open': modifier.open_output_attributes_panel, 'items': outputs}
    if panel.names_attributes or outputs and modifier.open_output_attributes_panel:
        view['attributes'] = attribute_names(obj)
    if panel.names_layers:
        view['layers'] = [layer.name for layer in getattr(obj.data, 'layers', ())]
    return view


class _Panel:
    """One read of a modifier's rows."""

    def __init__(self, obj, modifier):
        self.modifier = modifier
        self.inputs = modifier.properties.inputs
        self.picks = set()
        self.names_attributes = self.names_layers = False
        group = modifier.node_group
        # The items of each panel by its place in the interface; -1 is the
        # panel's own top level.
        self.inside = {}
        for item in group.interface.items_tree:
            self.inside.setdefault(item.parent.index, []).append(item)
        node = next((n for n in group.nodes if n.bl_idname == 'NodeGroupInput'), None)
        self.inferred = {} if node is None else {s.identifier: s.inferred_structure_type for s in node.outputs}

    def rows(self, place, panel_name='', toggle=None):
        """The rows of the panel at `place`, but for the `toggle` its header
        has."""
        found = []
        for item in self.inside.get(place, ()):
            if item.item_type == 'PANEL':
                row = self.panel(item)
            elif item.in_out == 'OUTPUT' or item.hide_in_modifier or item == toggle \
                    or not self.modifier.is_input_visible(item.identifier):
                row = None
            else:
                row = self.input(item, panel_name)
            if row is not None:
                found.append(row)
        return found

    def drawn(self, place):
        """Every input under the panel at `place` that has not been hidden
        from the modifier."""
        for item in self.inside.get(place, ()):
            if item.item_type == 'PANEL':
                yield from self.drawn(item.index)
            elif item.in_out == 'INPUT' and not item.hide_in_modifier:
                yield item.identifier

    def panel(self, item):
        inputs = list(self.drawn(item.index))
        if not any(self.modifier.is_input_visible(i) for i in inputs):
            return None
        name = 'open_%d' % item.persistent_uid
        first = self.inside[item.index][0]
        toggle = first if (first.item_type == 'SOCKET' and first.in_out == 'INPUT' and first.is_panel_toggle
                           and first.socket_type == 'NodeSocketBool' and not first.hide_in_modifier) else None
        row = {'kind': 'panel', 'id': name, 'label': item.name, 'description': item.description,
               'open': getattr(self.modifier.properties.panels, name, not item.default_closed),
               'used': any(self.modifier.is_input_used(i) for i in inputs),
               'items': self.rows(item.index, item.name, toggle)}
        if toggle is not None:
            row['toggle'] = {'id': toggle.identifier, 'label': toggle.name,
                             'on': getattr(self.inputs, toggle.identifier).value}
        return row

    def input(self, item, panel_name):
        holder = getattr(self.inputs, item.identifier, None)
        rna = holder.bl_rna.properties.get('value') if holder is not None else None
        if rna is None:
            return None
        label = item.name
        if label.startswith(panel_name + ' ') and panel_name:
            label = label[len(panel_name) + 1:]
        row = {'kind': 'input', 'id': item.identifier, 'label': label, 'description': item.description,
               'used': self.modifier.is_input_used(item.identifier)}
        if item.socket_type == 'NodeSocketBool' and item.layer_selection_field:
            self.names_layers = True
            row.update(type='LAYER', value=holder.layer_name)
            return row
        value = holder.value
        if rna.type == 'POINTER':
            kind = rna.fixed_type.identifier
            if kind not in PICKED_FROM:
                return None
            self.picks.add(kind)
            row.update(type='DATA', value=value.name if value is not None else '', list=kind)
        elif rna.type == 'ENUM':
            row.update(type='MENU', value=value, expanded=item.menu_expanded,
                       options=[[choice.identifier, choice.name] for choice in rna.enum_items])
        elif rna.type in ('INT', 'FLOAT'):
            row.update(type=rna.type, subtype=rna.subtype, soft=[rna.soft_min, rna.soft_max],
                       hard=[rna.hard_min, rna.hard_max],
                       value=[_finite(v) for v in value] if rna.array_length else _finite(value))
        else:
            row.update(type=rna.type, value=value)
        if self.takes_field(item, holder):
            row['field'] = True
            if holder.type == 'ATTRIBUTE':
                self.names_attributes = True
                row['attribute'] = holder.attribute_name
        return row

    def takes_field(self, item, holder):
        if 'ATTRIBUTE' not in holder.bl_rna.properties['type'].enum_items:
            return False
        structure = item.structure_type
        if structure == 'AUTO':
            structure = self.inferred.get(item.identifier, 'DYNAMIC')
        return structure in ('FIELD', 'DYNAMIC')

    def outputs(self):
        """Output Attributes: the outputs a field can come out of, each with
        the attribute it is kept as."""
        kept = self.modifier.properties.outputs
        found = []
        for item in self.modifier.node_group.interface.items_tree:
            holder = getattr(kept, item.identifier, None) \
                if item.item_type == 'SOCKET' and item.in_out == 'OUTPUT' else None
            if holder is not None and 'attribute_name' in holder.bl_rna.properties:
                found.append({'id': item.identifier, 'label': item.name, 'description': item.description,
                              'attribute': holder.attribute_name})
        return found


def _finite(value):
    # Infinity is not JSON.
    return value if -3.5e38 < value < 3.5e38 else 0.0


def attribute_names(obj):
    """[name, domain, data type] of the attributes a node group on `obj` can
    be given, in Blender's words: what its data has, its vertex groups, and
    what its modifiers made of them when Blender evaluated it last."""
    rna = bpy.types.Attribute.bl_rna.properties
    domains = {e.identifier: e.name for e in rna['domain'].enum_items}
    types = {e.identifier: e.name for e in rna['data_type'].enum_items}
    found = {}

    def add(data):
        for a in getattr(data, 'attributes', None) or ():
            if not a.name.startswith(RESERVED) and a.name != '.reference_index':
                found.setdefault(a.name, [a.name, domains.get(a.domain, a.domain), types.get(a.data_type, a.data_type)])

    add(obj.data)
    for group in getattr(obj, 'vertex_groups', ()):
        found.setdefault(group.name, [group.name, domains['POINT'], types['FLOAT']])
    depsgraph = bpy.context.view_layer.depsgraph
    made = obj.evaluated_get(depsgraph) if depsgraph is not None else obj
    if made.is_evaluated:
        add(made.data)
        if obj.type != 'CURVES':
            # Hair a mesh's own modifiers grow. Not the set's `mesh`, which
            # can be a Subdivision Surface left for the GPU to make.
            add(made.evaluated_geometry().curves)
    return sorted(found.values(), key=lambda a: a[0].lower())


# --------------------------------------------------------------------------
# What the rows set

def _place(object_name, modifier_name):
    obj = _nodes._object(object_name)
    modifier = obj.modifiers.get(modifier_name)
    if modifier is None or modifier.type != 'NODES' or modifier.node_group is None:
        raise Refusal("%s has no Geometry Nodes modifier called %r." % (obj.name, modifier_name))
    return obj, modifier


def _holder(modifier, identifier, of='inputs'):
    holder = getattr(getattr(modifier.properties, of), identifier, None)
    if holder is None:
        raise Refusal("%s has no %s %r." % (modifier.name, 'input' if of == 'inputs' else 'output', identifier))
    return holder


def set_value(object_name, modifier_name, identifier, value):
    """An input's value; a data-block by its name, '' for none."""
    obj, modifier = _place(object_name, modifier_name)
    holder = _holder(modifier, identifier)
    rna = holder.bl_rna.properties.get('value')
    if rna is None:
        raise Refusal("%s takes no value there." % modifier.name)
    if rna.type == 'POINTER':
        name, kind = value, rna.fixed_type
        value = getattr(bpy.data, PICKED_FROM[kind.identifier]).get(name) if name else None
        if name and value is None:
            raise Refusal("There is no %s called %r." % (kind.name.lower(), name))
    elif rna.type == 'ENUM' and value not in rna.enum_items:
        raise Refusal("%s has no choice %r." % (modifier.name, value))
    elif rna.type == 'INT':
        value = [int(round(v)) for v in value] if rna.array_length else int(round(value))
    holder.value = value
    obj.update_tag()


def toggle_attribute(object_name, modifier_name, identifier):
    """The button at a row's end (`object.geometry_nodes_input_attribute_toggle`)."""
    obj, modifier = _place(object_name, modifier_name)
    holder = _holder(modifier, identifier)
    holder.type = 'VALUE' if holder.type == 'ATTRIBUTE' else 'ATTRIBUTE'
    obj.update_tag()


def set_attribute(object_name, modifier_name, identifier, name, output=False):
    """The attribute an input reads, or the one an output is kept as. Any name
    is taken, as in Blender: one the object does not have reads as zero."""
    obj, modifier = _place(object_name, modifier_name)
    name = name.strip()
    if name.startswith(RESERVED) or name == '.reference_index':
        raise Refusal("%s is one of Blender's own attributes, which nodes cannot use." % name)
    _holder(modifier, identifier, 'outputs' if output else 'inputs').attribute_name = name
    obj.update_tag()


def set_layer(object_name, modifier_name, identifier, name):
    """The Grease Pencil layer an input works on, by its name."""
    obj, modifier = _place(object_name, modifier_name)
    holder = _holder(modifier, identifier)
    holder.layer_name = name
    holder.type = 'LAYER'
    obj.update_tag()


def set_open(object_name, modifier_name, panel, is_open):
    """A panel's triangle: one of the group's (`open_<uid>`), Warnings or
    Output Attributes. Nothing is worked out again for it."""
    obj, modifier = _place(object_name, modifier_name)
    owner = modifier.properties.panels if panel[len('open_'):].isdigit() else modifier
    if not panel.startswith('open_') or panel not in owner.bl_rna.properties:
        raise Refusal("%s has no panel %r." % (modifier.name, panel))
    setattr(owner, panel, is_open)


def open_image(object_name, modifier_name, identifier, filepath):
    """An Image row's Open (`image.open`): the picture at `filepath` loaded,
    packed into the file and given to the input."""
    import _blenderkit_images
    obj, modifier = _place(object_name, modifier_name)
    holder = _holder(modifier, identifier)
    if not os.path.isfile(filepath):
        raise Refusal("Open Image: %s is not there to read." % os.path.basename(filepath))
    _blenderkit_images.refuse_picture(filepath, "Open Image")
    image = bpy.data.images.load(filepath, check_existing=False)
    _blenderkit_images._pack(image)
    holder.value = image
    obj.update_tag()
    return image.name
