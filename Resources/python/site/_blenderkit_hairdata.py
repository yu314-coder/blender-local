"""Object Data Properties of a Curves (hair) object, and the scene's Render
Properties ▸ Curves.

The panels are Blender's (`properties_data_curves.py`: the data-block,
Attributes, Surface; `draw_curves_settings` and Cycles' Curves for the Render
tab). `state` and `render_state` answer what they show, everything else is one
edit: Blender's own operator or property, or a sentence that says why not.

Three things Blender lets happen are refused or put right here, each measured
in 5.2.1:

  * renaming an attribute to a name another has takes the other's place, and
    its values are gone (a mesh's gets a number instead): it gets a number;
  * an attribute with one of the names Blender's curves keep for themselves
    (`BUILT_IN`) must have that name's domain and data type: converted to
    another it is deleted, and Blender says FINISHED;
  * a String has no numbers: converted from or to one, the values are lost.
"""

import re

import bpy

Refusal = RuntimeError

# The names Blender's curves read themselves, with the domain and the data type
# each must have (`builtin_attributes`, curves_attributes.cc).
BUILT_IN = {
    'position': ('POINT', 'FLOAT_VECTOR'), 'radius': ('POINT', 'FLOAT'), 'tilt': ('POINT', 'FLOAT'),
    'handle_left': ('POINT', 'FLOAT_VECTOR'), 'handle_right': ('POINT', 'FLOAT_VECTOR'),
    'handle_type_left': ('POINT', 'INT8'), 'handle_type_right': ('POINT', 'INT8'),
    'nurbs_weight': ('POINT', 'FLOAT'), 'custom_normal': ('POINT', 'FLOAT_VECTOR'),
    'nurbs_order': ('CURVE', 'INT8'), 'normal_mode': ('CURVE', 'INT8'), 'knots_mode': ('CURVE', 'INT8'),
    'curve_type': ('CURVE', 'INT8'), 'resolution': ('CURVE', 'INT'), 'cyclic': ('CURVE', 'BOOLEAN'),
    'material_index': ('CURVE', 'INT'),
}
# Curves have points and splines; Blender's list of domains has a mesh's too.
DOMAINS = ('POINT', 'CURVE')
# One value of each data type, in bytes.
_BYTES = {'FLOAT': 4, 'INT': 4, 'BOOLEAN': 1, 'FLOAT_VECTOR': 12, 'FLOAT_COLOR': 16, 'QUATERNION': 16,
          'FLOAT4X4': 64, 'STRING': 256, 'INT8': 1, 'INT16_2D': 4, 'INT32_2D': 8, 'FLOAT2': 8, 'FLOAT4': 16,
          'BYTE_COLOR': 4}
# The most one attribute may take of an iPad's memory: a 4x4 Matrix on a
# million points. Undo keeps it a second time.
MOST_BYTES = 64 * 1024 * 1024


def _hair(name):
    obj = bpy.data.objects.get(name)
    if obj is None:
        raise Refusal("There is no object named " + repr(name) + ".")
    if obj.type != 'CURVES':
        raise Refusal(name + " is not a hair object.")
    return obj, obj.data


def _editable(name):
    obj, data = _hair(name)
    if data.library is not None:
        raise Refusal(data.name + " is linked from a library and cannot be edited here.")
    return obj, data


def _attribute(data, name):
    layer = data.attributes.get(name)
    if layer is None:
        raise Refusal(data.name + " has no attribute named " + repr(name) + ".")
    return layer


def _items(prop):
    """[identifier, name] of an attribute's domains or data types."""
    return [[i.identifier, i.name] for i in bpy.types.Attribute.bl_rna.properties[prop].enum_items]


def _name(prop, identifier):
    return next((name for key, name in _items(prop) if key == identifier), identifier)


def _override(obj):
    window = bpy.context.window or bpy.context.window_manager.windows[0]
    return bpy.context.temp_override(window=window, object=obj, active_object=obj)


# ---------------------------------------------------------------------------
# What the Data tab shows

def state(name):
    obj, data = _hair(name)
    active = data.attributes.active
    surface = data.surface
    maps = surface.data.uv_layers if surface is not None and surface.type == 'MESH' else ()
    return {
        'data': data.name, 'users': data.users - (1 if data.use_fake_user else 0), 'fake': data.use_fake_user,
        'linked': data.library is not None, 'blocks': [c.name for c in bpy.data.hair_curves],
        # Blender's list leaves out its own (`is_internal`: a name with a dot first).
        'attributes': [{'name': a.name, 'domain': a.domain, 'type': a.data_type, 'required': a.is_required}
                       for a in data.attributes if not a.is_internal],
        'active': active.name if active is not None else None,
        'domains': [d for d in _items('domain') if d[0] in DOMAINS], 'types': _items('data_type'),
        'surface': surface.name if surface is not None else None,
        'meshes': [o.name for o in bpy.data.objects if o.type == 'MESH'],
        'uvMap': data.surface_uv_map, 'uvMaps': [layer.name for layer in maps],
    }


# ---------------------------------------------------------------------------
# The data-block

def rename(name, wanted):
    _, data = _editable(name)
    wanted = wanted.strip()
    if not wanted:
        raise Refusal("A name cannot be empty.")
    data.name = wanted


def browse(name, block):
    """Another hair data-block of the file on this object."""
    obj, _ = _hair(name)
    other = bpy.data.hair_curves.get(block)
    if other is None:
        raise Refusal("There is no hair named " + repr(block) + ".")
    if obj.mode != 'OBJECT':
        raise Refusal("Go to Object Mode first: this hair is being sculpted.")
    obj.data = other


def single_user(name):
    """The number of users, tapped: a copy that is this object's alone."""
    obj, data = _hair(name)
    if obj.mode != 'OBJECT':
        raise Refusal("Go to Object Mode first: this hair is being sculpted.")
    if data.users - (1 if data.use_fake_user else 0) < 2:
        raise Refusal(data.name + " has one user already.")
    obj.data = data.copy()


def fake_user(name, on):
    _, data = _editable(name)
    data.use_fake_user = bool(on)


# ---------------------------------------------------------------------------
# Surface

def set_surface(name, mesh):
    """The mesh the hair grows on, or None. Blender's field offers meshes only
    but a script may give it anything: hair on itself is a dependency cycle."""
    _, data = _editable(name)
    if mesh is None:
        data.surface = None
        return
    target = bpy.data.objects.get(mesh)
    if target is None:
        raise Refusal("There is no object named " + repr(mesh) + ".")
    if target.type != 'MESH':
        raise Refusal(mesh + " is not a mesh, and hair grows on a mesh.")
    data.surface = target


def set_uv_map(name, uv_map):
    _, data = _editable(name)
    surface = data.surface
    if surface is None or surface.type != 'MESH':
        raise Refusal("Pick a Surface first: the UV map is one of that mesh's.")
    if uv_map not in surface.data.uv_layers:
        raise Refusal(surface.name + " has no UV map named " + repr(uv_map) + ".")
    data.surface_uv_map = uv_map


# ---------------------------------------------------------------------------
# Attributes

def _wanted(text):
    text = text.strip()
    if not text:
        raise Refusal("Attribute name cannot be empty.")
    if text.startswith('.'):
        raise Refusal("A name that begins with a dot is Blender's own, and its list does not show it.")
    # Blender keeps 63 bytes of a name: room for a number after it.
    return text.encode('utf-8')[:59].decode('utf-8', 'ignore')


def _fits(name, domain, kind):
    """Refuses one of Blender's own names with another domain or data type."""
    own = BUILT_IN.get(name)
    if own is not None and own != (domain, kind):
        raise Refusal("Blender reads " + name + " itself, as " + _name('data_type', own[1]) + " on each "
                      + _name('domain', own[0]) + ".")


def _affordable(obj, domain, kind):
    """Refuses values that would not fit an iPad, counted on the hair the
    modifiers make: they carry the attribute to every strand they add."""
    data = obj.data
    shown = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
    if getattr(shown, 'curves', None) is None:
        shown = data
    count = max(len(data.points), len(shown.points)) if domain == 'POINT' else max(len(data.curves), len(shown.curves))
    size = count * _BYTES.get(kind, 16)
    if size > MOST_BYTES:
        words = ("%s on %s hair points would take %d MB of memory: use Spline, or a smaller Data Type."
                 if domain == 'POINT' else
                 "%s on %s strands would take %d MB of memory: use a smaller Data Type.")
        raise Refusal(words % (_name('data_type', kind), format(count, ','), size // 1_000_000))


def _free(attributes, wanted):
    """`wanted`, or with Blender's number where another attribute has it."""
    if wanted not in attributes:
        return wanted
    stem, number = re.sub(r'\.\d+$', '', wanted) or wanted, 1
    while '%s.%03d' % (stem, number) in attributes:
        number += 1
    return '%s.%03d' % (stem, number)


def attribute_active(name, attribute):
    _, data = _editable(name)
    data.attributes.active = _attribute(data, attribute)


def attribute_add(name, attribute, domain, kind):
    obj, data = _editable(name)
    wanted = _free(data.attributes, _wanted(attribute))
    _fits(wanted, domain, kind)
    _affordable(obj, domain, kind)
    with _override(obj):
        bpy.ops.geometry.attribute_add(name=wanted, domain=domain, data_type=kind)
    if data.attributes.get(wanted) is None:
        raise Refusal("Blender did not add " + wanted + ".")


def attribute_remove(name, attribute):
    obj, data = _editable(name)
    layer = _attribute(data, attribute)
    if layer.is_required:
        raise Refusal("Attribute '" + attribute + "' is required and cannot be removed.")
    data.attributes.active = layer
    with _override(obj):
        bpy.ops.geometry.attribute_remove()


def attribute_rename(name, attribute, wanted):
    _, data = _editable(name)
    layer = _attribute(data, attribute)
    if layer.is_required:
        raise Refusal("Attribute '" + attribute + "' is required and cannot be renamed.")
    wanted = _wanted(wanted)
    if wanted == attribute:
        return
    wanted = _free(data.attributes, wanted)
    _fits(wanted, layer.domain, layer.data_type)
    active = data.attributes.active
    was_active = active is not None and active.name == attribute
    layer.name = wanted
    if data.attributes.get(wanted) is None:
        raise Refusal("Blender kept the name " + attribute + ".")
    if was_active:
        data.attributes.active = data.attributes[wanted]


def attribute_convert(name, attribute, domain, kind):
    obj, data = _editable(name)
    layer = _attribute(data, attribute)
    if layer.is_required:
        raise Refusal("Attribute '" + attribute + "' is required and cannot be converted.")
    if (layer.domain, layer.data_type) == (domain, kind):
        raise Refusal(attribute + " is " + _name('data_type', kind) + " on each " + _name('domain', domain)
                      + " already: pick another Domain or Data Type.")
    if 'STRING' in (kind, layer.data_type):
        raise Refusal("A String has no numbers to convert: remove the attribute and add one of the type you need.")
    _fits(attribute, domain, kind)
    _affordable(obj, domain, kind)
    data.attributes.active = layer
    with _override(obj):
        bpy.ops.geometry.attribute_convert(domain=domain, data_type=kind)


# ---------------------------------------------------------------------------
# Render Properties ▸ Curves

def render_state():
    """The scene's settings for how every engine draws curves."""
    scene = bpy.context.scene
    render = scene.render
    cycles = getattr(scene, 'cycles_curves', None)
    return {'shape': render.hair_type, 'subdivision': render.hair_subdiv,
            'cycles': None if cycles is None else {'shape': cycles.shape, 'subdivisions': cycles.subdivisions}}
