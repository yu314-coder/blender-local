"""What the terminal's `viewport` command prints of Blender's side: the scene
as Blender holds it, to set beside the app's copy the viewport draws from."""
import bpy


def _v(vec, digits=4):
    return "(" + ", ".join(f"{x:.{digits}g}" for x in vec) + ")"


def _mesh_lines(obj):
    me = obj.data
    out = []
    polys = len(me.polygons)
    smooth = 0
    if polys:
        import numpy as np
        flags = np.empty(polys, dtype=bool)
        me.polygons.foreach_get("use_smooth", flags)
        smooth = int(flags.sum())
    sharp_edges = 0
    attr = me.attributes.get("sharp_edge")
    if attr is not None and len(attr.data):
        import numpy as np
        flags = np.empty(len(attr.data), dtype=bool)
        attr.data.foreach_get("value", flags)
        sharp_edges = int(flags.sum())
    out.append(f"  mesh '{me.name}': {len(me.vertices)} vertices, {len(me.edges)} edges, {polys} faces, "
               f"{len(me.loops)} corners, {len(me.loop_triangles) or '?'} triangles")
    out.append(f"  faces smooth {smooth} flat {polys - smooth} | sharp edges {sharp_edges} | "
               f"normals by {getattr(me, 'normals_domain', '?')} | custom normals {me.has_custom_normals}")
    out.append(f"  uv maps {[u.name for u in me.uv_layers]} | colour attributes {[c.name for c in me.color_attributes]} | "
               f"shape keys {len(me.shape_keys.key_blocks) if me.shape_keys else 0} | "
               f"attributes {[a.name for a in me.attributes if not a.is_internal][:12]}")
    return out


def viewport():
    out = []
    ctx = bpy.context
    scene = ctx.scene
    out.append(f"Blender {bpy.app.version_string} | scene '{scene.name}' | frame {scene.frame_current} "
               f"({scene.frame_start} to {scene.frame_end}) | mode {ctx.mode}")
    view_layer = ctx.view_layer
    active = view_layer.objects.active
    out.append(f"active {active.name if active else 'none'} | selected "
               f"{[o.name for o in view_layer.objects if o.select_get()][:20]}")
    r = scene.render
    out.append(f"render engine {r.engine} | {r.resolution_x}x{r.resolution_y} at {r.resolution_percentage}% | "
               f"camera {scene.camera.name if scene.camera else 'none'} | film transparent {r.film_transparent}")
    try:
        e = scene.eevee
        out.append(f"eevee: samples {e.taa_render_samples} (viewport {e.taa_samples}) | raytracing {e.use_raytracing} | "
                   f"shadows {getattr(e, 'use_shadows', '?')} | volumetric shadows {getattr(e, 'use_volumetric_shadows', '?')}")
    except Exception as error:
        out.append(f"eevee: {error}")
    try:
        c = scene.cycles
        out.append(f"cycles: device {c.device} | samples {c.samples} (viewport {c.preview_samples}) | denoise {c.use_denoising}")
    except Exception as error:
        out.append(f"cycles: {error}")
    d = scene.display
    sh = d.shading
    out.append(f"workbench: light {sh.light} | colour {sh.color_type} | cavity {sh.show_cavity} | "
               f"shadows {sh.show_shadows} | backface culling {sh.show_backface_culling}")
    vs = scene.view_settings
    out.append(f"colour: view transform {vs.view_transform} | look {vs.look} | exposure {vs.exposure:.3g} | "
               f"gamma {vs.gamma:.3g} | display {scene.display_settings.display_device}")
    world = scene.world
    if world is None:
        out.append("world: none")
    else:
        out.append(f"world '{world.name}': colour {_v(world.color)} | nodes {bool(world.node_tree)}")
    u = scene.unit_settings
    out.append(f"units {u.system} scale {u.scale_length:.4g} | cursor {_v(scene.cursor.location)}")
    ts = scene.tool_settings
    out.append(f"select mode (vertex, edge, face) {tuple(ts.mesh_select_mode)} | snap {ts.use_snap} "
               f"{sorted(ts.snap_elements)} | proportional {ts.use_proportional_edit}")

    objects = list(scene.objects)
    out.append("")
    out.append(f"{len(objects)} objects in the scene")
    for obj in objects[:40]:
        flags = []
        if not obj.visible_get():
            flags.append("not visible")
        if obj.hide_get():
            flags.append("hidden")
        if obj.hide_viewport:
            flags.append("disabled in viewports")
        if obj.hide_render:
            flags.append("off in renders")
        out.append(f"{obj.name} [{obj.type}] mode {obj.mode}{' ' + ', '.join(flags) if flags else ''}")
        out.append(f"  loc {_v(obj.location)} rot {_v(obj.rotation_euler)} scale {_v(obj.scale)} | "
                   f"parent {obj.parent.name if obj.parent else 'none'} | display {obj.display_type} | "
                   f"in front {obj.show_in_front} | colour {_v(obj.color)}")
        out.append(f"  modifiers {[(m.type, m.show_viewport) for m in obj.modifiers]} | "
                   f"materials {[s.material.name if s.material else None for s in obj.material_slots]}")
        try:
            if obj.type == "MESH":
                out += _mesh_lines(obj)
                multires = [m for m in obj.modifiers if m.type == "MULTIRES"]
                if multires:
                    m = multires[0]
                    out.append(f"  multires levels: viewport {m.levels} sculpt {m.sculpt_levels} total {m.total_levels}")
                if obj.mode == "SCULPT":
                    out.append(f"  sculpt: dyntopo {obj.use_dynamic_topology_sculpting} | "
                               f"face sets shown {getattr(scene.tool_settings.sculpt, 'show_face_sets', '?')}")
            elif obj.type == "LIGHT":
                light = obj.data
                out.append(f"  light {light.type} energy {light.energy:.4g} colour {_v(light.color)}")
            elif obj.type == "CAMERA":
                cam = obj.data
                out.append(f"  camera {cam.type} lens {cam.lens:.4g} clip {cam.clip_start:.4g} to {cam.clip_end:.4g}")
        except Exception as error:
            out.append(f"  (could not read its data: {error})")
    if len(objects) > 40:
        out.append(f"... and {len(objects) - 40} more objects")

    for mat in list(bpy.data.materials)[:20]:
        line = f"material '{mat.name}': users {mat.users} | viewport colour {_v(mat.diffuse_color)} | metallic {mat.metallic:.3g} roughness {mat.roughness:.3g}"
        tree = mat.node_tree
        if tree:
            line += f" | nodes {[n.bl_idname for n in tree.nodes][:10]}"
        out.append(line)
    return "\n".join(out)
