"""Render Properties ▸ Bake (Cycles): the panel's settings and its Bake button.

`state` is the panel as Blender's `CYCLES_RENDER_PT_bake` and its subpanels
draw it (`intern/cycles/blender/addon/ui.py`): Bake Type, Influence, Selected
to Active, Output and Margin, each row Blender's own setting by its name, shown
or left out by the same conditions. `bake` is `object.bake` with the scene's
settings, as the panel's button calls it.

Measured in desktop Blender 5.2.1 under `-b --factory-startup`:

  * `object.bake` with only `type` given takes every other setting from
    `scene.render.bake` (`bake_set_props`), so the button is one call.
  * With Image Textures as the target it needs an Image Texture node, with an
    image, active in every material of the object: without one it reports
    'No active image found in material "Material" (0) for object "Cube"' and
    bakes nothing. The message is shown as it is.
  * The baked image is left dirty and is in no file. It is packed here, so the
    bake is in the .blend when the scene is saved, as a painted texture is.
"""
import json

import bpy

import _blenderkit_physics as _ph

Refusal = RuntimeError

SCENE = 'bpy.context.scene'
# The passes each Bake Type's Influence panel offers (`CYCLES_RENDER_PT_bake_influence`).
_LIGHT = ('use_pass_direct', 'use_pass_indirect')
INFLUENCE = {
    'COMBINED': _LIGHT + ('use_pass_diffuse', 'use_pass_glossy', 'use_pass_transmission', 'use_pass_emit'),
    'DIFFUSE': _LIGHT + ('use_pass_color',),
    'GLOSSY': _LIGHT + ('use_pass_color',),
    'TRANSMISSION': _LIGHT + ('use_pass_color',),
    'NORMAL': ('normal_space', 'normal_r', 'normal_g', 'normal_b'),
}


def _target_image(obj):
    """The image a bake to Image Textures writes for the active material:
    its active Image Texture node's."""
    material = obj.active_material if obj is not None and hasattr(obj.data, 'materials') else None
    tree = material.node_tree if material is not None else None
    node = tree.nodes.active if tree is not None else None
    if node is not None and node.bl_idname == 'ShaderNodeTexImage' and node.image is not None:
        return node.image
    return None


def state():
    scene = bpy.context.scene
    cycles = getattr(scene, 'cycles', None)
    out = {'engine': scene.render.engine, 'panels': []}
    if cycles is None:
        return out
    bake = scene.render.bake
    panels = out['panels']
    multires = bool(bake.use_multires)
    tangent_or_uv = (cycles.bake_type == 'NORMAL' and bake.normal_space == 'TANGENT') or cycles.bake_type == 'UV'
    if multires:
        top = ['use_multires', 'type']
        _ph._panel(panels, 'bake', 'Bake', SCENE + '.render.bake', bake, top,
                   buttons=[{'id': 'bake', 'label': 'Bake from Multires'}])
        output = ['use_clear']
        if bake.type in ('DISPLACEMENT', 'VECTOR_DISPLACEMENT'):
            output.append('use_lores_mesh')
        if bake.type == 'VECTOR_DISPLACEMENT':
            output.append('displacement_space')
        _ph._panel(panels, 'bake.output', 'Output', SCENE + '.render.bake', bake, output, sub=True)
    else:
        _ph._panel(panels, 'bake', 'Bake', SCENE + '.render.bake', bake, ('use_multires',),
                   buttons=[{'id': 'bake', 'label': 'Bake'}])
        _ph._panel(panels, 'bake.type', 'Bake Type', SCENE + '.cycles', cycles, ('bake_type',), sub=True)
        if cycles.bake_type not in ('AO', 'POSITION', 'NORMAL', 'UV', 'ROUGHNESS', 'ENVIRONMENT'):
            _ph._panel(panels, 'bake.view', 'View From', SCENE + '.render.bake', bake, ('view_from',), sub=True)
        influence = INFLUENCE.get(cycles.bake_type)
        if influence:
            _ph._panel(panels, 'bake.influence', 'Influence', SCENE + '.render.bake', bake, influence, sub=True)
        selected = ['use_selected_to_active']
        if bake.use_selected_to_active:
            selected += ['use_cage', 'cage_object', 'cage_extrusion', 'max_ray_distance']
        _ph._panel(panels, 'bake.selected', 'Selected to Active', SCENE + '.render.bake', bake, selected, sub=True)
        output = ['target']
        if bake.target == 'IMAGE_TEXTURES':
            output.append('use_clear')
        _ph._panel(panels, 'bake.output', 'Output', SCENE + '.render.bake', bake, output, sub=True)
    if multires or bake.target == 'IMAGE_TEXTURES':
        _ph._panel(panels, 'bake.margin', 'Margin', SCENE + '.render.bake', bake,
                   ('margin',) if tangent_or_uv else ('margin_type', 'margin'), sub=True)
    obj = bpy.context.view_layer.objects.active
    out['object'] = obj.name if obj is not None else None
    image = _target_image(obj)
    if image is not None:
        out['image'] = image.name
        out['size'] = [int(image.size[0]), int(image.size[1])]
    out['images'] = bool(multires or bake.target == 'IMAGE_TEXTURES')
    out['material'] = (obj.active_material.name if obj is not None and getattr(obj, 'active_material', None)
                       else None)
    return out


def new_image(width=1024, height=1024, name='', alpha=False, float_buffer=False):
    """An image to bake to, on an Image Texture node made active in the
    active object's active material: what a bake to Image Textures writes.
    The node is not linked to anything, so the material looks as it did."""
    obj = bpy.context.view_layer.objects.active
    if obj is None or not hasattr(obj.data, 'materials'):
        raise Refusal("Bake needs an active object that takes materials.")
    material = obj.active_material
    if material is None:
        raise Refusal(obj.name + "'s active material slot is empty: there is nothing to bake.")
    if material.library is not None:
        raise Refusal(material.name + " is linked from a library and cannot be edited here.")
    tree = material.node_tree
    if tree is None:
        raise Refusal(material.name + " has no node tree.")
    width, height = int(min(max(width, 1), 16384)), int(min(max(height, 1), 16384))
    image = bpy.data.images.new(name or (obj.name + ' Bake'), width, height, alpha=alpha,
                                float_buffer=float_buffer)
    node = tree.nodes.new('ShaderNodeTexImage')
    node.image = image
    lowest = min((n.location.y - 300 for n in tree.nodes if n != node), default=0.0)
    leftmost = min((n.location.x for n in tree.nodes if n != node), default=0.0)
    node.location = (leftmost, lowest)
    for other in tree.nodes:
        other.select = other == node
    tree.nodes.active = node
    return image.name


def _override(obj):
    window = bpy.context.window or bpy.context.window_manager.windows[0]
    selected = [o for o in bpy.context.view_layer.objects if o.select_get()]
    if obj not in selected:
        selected.append(obj)
    return bpy.context.temp_override(window=window, object=obj, active_object=obj, selected_objects=selected)


def bake():
    """The panel's Bake (`object.bake`, or `object.bake_image` from
    Multires). Returns the names of the images it wrote."""
    scene = bpy.context.scene
    if scene.render.engine != 'CYCLES':
        raise Refusal("Baking is Cycles': set the Render Engine to Cycles.")
    obj = bpy.context.view_layer.objects.active
    if obj is None:
        raise Refusal("Bake needs an active object.")
    if obj.mode != 'OBJECT':
        raise Refusal("Bake works in Object Mode.")
    with _override(obj):
        try:
            if scene.render.bake.use_multires:
                result = bpy.ops.object.bake_image()
            else:
                result = bpy.ops.object.bake(type=scene.cycles.bake_type)
        except RuntimeError as error:
            # Blender's report, without the "Error: " it prints first.
            text = str(error).strip()
            raise Refusal(text[7:] if text.startswith('Error: ') else text)
    if 'FINISHED' not in result:
        raise Refusal(_why(obj) or "Blender baked nothing.")
    written = []
    for image in bpy.data.images:
        if image.is_dirty and image.type in ('IMAGE', 'UV_TEST') and image.source in ('GENERATED', 'FILE'):
            try:
                image.pack()
            except RuntimeError as error:
                print("[Blender Local] %s could not be packed: %s" % (image.name, error))
            written.append(image.name)
    for o in bpy.data.objects:
        if o.type == 'MESH':
            o.update_tag()
    return written


def _why(obj):
    """Why `object.bake` gave up without raising: it reports these as Info
    (`bake_objects_check`), which a call from Python never sees."""
    bake = bpy.context.scene.render.bake
    if bake.use_multires:
        if not any(m.type == 'MULTIRES' for m in obj.modifiers):
            return "Multires data baking requires a Multires modifier on " + obj.name + "."
        return None
    if obj.type != 'MESH':
        return 'Object "' + obj.name + '" is not a mesh.'
    if bake.target != 'IMAGE_TEXTURES':
        return None
    if not obj.data.uv_layers:
        return 'No active UV layer found in the object "' + obj.name + '".'
    slots = obj.material_slots
    if not slots:
        return 'No materials found in object "' + obj.name + '": a bake to Image Textures writes the image of a material\'s active Image Texture node.'
    for index, slot in enumerate(slots):
        material = slot.material
        if material is None:
            continue
        tree = material.node_tree
        node = tree.nodes.active if tree is not None else None
        if node is None or node.bl_idname != 'ShaderNodeTexImage' or not node.select or node.image is None:
            return ('No active and selected image texture node found in material "' + material.name
                    + '" (' + str(index) + ') for object "' + obj.name + '". Use New Image, or select an Image Texture node in the Shader Editor.')
    return None
