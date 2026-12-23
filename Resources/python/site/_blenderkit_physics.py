"""Blender's Physics tab (Properties ▸ Physics) for the active object.

`state(name)` says which simulations the object has, in the order of the
tab's buttons (`PHYSICS_PT_add`, properties_physics_common.py), and their
panels: each a title, the data path of the struct its rows belong to, and
the rows as `_blenderkit_sync.property_info` describes them, so the tab
draws every setting with Blender's own name, range and unit. The rows of a
panel are the ones Blender's panel draws (properties_physics_*.py, 5.2.1),
those a row of this tab can show: numbers, switches, menus, names.

`toggle(name, kind)` is the button: it adds the simulation or takes it away,
as Blender's does (a modifier for Collision, Cloth, Soft Body, Fluid and
Dynamic Paint; `object.forcefield_toggle` for a Force Field; `rigidbody.*`
for a Rigid Body and its constraint).
"""

import bpy

import _blenderkit_sync as _sync

Refusal = RuntimeError
_missing = set()

MESH_ONLY = ('MESH',)
SOFT_TYPES = ('MESH', 'LATTICE', 'CURVE', 'SURFACE', 'FONT')

# id, Blender's label, the modifier type (or None), the object types it is offered on (None: all).
KINDS = (
    ('FORCE_FIELD', 'Force Field', None, None),
    ('COLLISION', 'Collision', 'COLLISION', MESH_ONLY),
    ('CLOTH', 'Cloth', 'CLOTH', MESH_ONLY),
    ('DYNAMIC_PAINT', 'Dynamic Paint', 'DYNAMIC_PAINT', MESH_ONLY),
    ('SOFT_BODY', 'Soft Body', 'SOFT_BODY', SOFT_TYPES),
    ('FLUID', 'Fluid', 'FLUID', MESH_ONLY),
    ('RIGID_BODY', 'Rigid Body', None, MESH_ONLY),
    ('RIGID_BODY_CONSTRAINT', 'Rigid Body Constraint', None, None),
)

EFFECTOR_WEIGHTS = ('collection', 'gravity', 'all', 'force', 'vortex', 'magnetic', 'harmonic', 'charge', 'lennardjones',
                    'wind', 'curve_guide', 'texture', 'smokeflow', 'turbulence', 'drag', 'boid')


def _object(name):
    obj = bpy.data.objects.get(name)
    if obj is None:
        raise Refusal("There is no object named " + repr(name) + ".")
    return obj


def _quote(text):
    return '"' + str(text).replace('\\', '\\\\').replace('"', '\\"') + '"'


def _path(obj):
    return 'bpy.data.objects[' + _quote(obj.name) + ']'


def _modifier(obj, kind):
    return next((m for m in obj.modifiers if m.type == kind), None)


def _has(obj, kind):
    if kind == 'FORCE_FIELD':
        return obj.field is not None and obj.field.type != 'NONE'
    if kind == 'RIGID_BODY':
        return obj.rigid_body is not None
    if kind == 'RIGID_BODY_CONSTRAINT':
        return obj.rigid_body_constraint is not None
    return _modifier(obj, kind) is not None


# ---------------------------------------------------------------------------
# The panels

def _rows(owner, identifiers):
    rows = []
    if owner is None:
        return rows
    for identifier in identifiers:
        prop = owner.bl_rna.properties.get(identifier)
        if prop is None:
            _missing.add(type(owner).__name__ + '.' + identifier)
            continue
        if prop.is_hidden:
            continue
        try:
            info = _sync.property_info(prop, owner)
        except Exception:                           # noqa: BLE001 - a row Blender cannot describe is left out
            continue
        if info is not None:
            rows.append(info)
    return rows


def _panel(panels, key, title, path, owner, identifiers, sub=False, buttons=None):
    rows = _rows(owner, identifiers)
    if rows or buttons:
        panels.append({'id': key, 'title': title, 'path': path, 'sub': sub, 'rows': rows,
                       'buttons': buttons or []})


def _cache(panels, key, path, cache, kind):
    """The Cache panel: the simulation's frames, and Bake."""
    if cache is None:
        return
    baked = bool(cache.is_baked)
    buttons = [{'id': 'free:' + kind, 'label': 'Delete Bake'}] if baked else [{'id': 'bake:' + kind, 'label': 'Bake'}]
    _panel(panels, key, 'Cache', path, cache, ('frame_start', 'frame_end'), buttons=buttons)


def _field_panels(obj, panels):
    field = obj.field
    path = _path(obj) + '.field'
    kind = field.type
    rows = ['type']
    if kind not in ('NONE', 'GUIDE', 'TEXTURE', 'FLUID_FLOW'):
        rows += ['shape']
    if kind == 'GUIDE':
        rows += ['guide_minimum', 'guide_free', 'falloff_power', 'use_guide_path_add', 'use_guide_path_weight',
                 'guide_clump_amount', 'guide_clump_shape', 'use_max_distance', 'distance_max']
    elif kind == 'TEXTURE':
        rows += ['strength', 'texture_mode', 'texture_nabla', 'use_object_coords', 'use_2d_force']
    elif kind == 'FLUID_FLOW':
        rows += ['strength', 'flow', 'use_smoke_density']
    elif kind != 'NONE':
        rows += ['strength']
        if kind == 'TURBULENCE':
            rows += ['size', 'flow']
        elif kind == 'HARMONIC':
            rows += ['harmonic_damping', 'rest_length']
        elif kind == 'VORTEX':
            rows += ['inflow']
        elif kind == 'DRAG':
            rows = ['type', 'shape', 'linear_drag', 'quadratic_drag']
        elif kind == 'WIND':
            rows += ['flow']
        elif kind in ('FORCE', 'CHARGE', 'LENNARDJ'):
            rows += ['flow'] if kind == 'FORCE' else []
        rows += ['apply_to_location', 'apply_to_rotation', 'noise', 'seed', 'use_absorption']
        if kind == 'WIND':
            rows += ['wind_factor']
        if kind == 'TURBULENCE':
            rows += ['use_global_coords']
        if kind == 'HARMONIC':
            rows += ['use_multiple_springs']
        if kind == 'FORCE':
            rows += ['use_gravity_falloff']
    _panel(panels, 'field', 'Force Field', path, field, rows)
    if kind not in ('NONE', 'GUIDE'):
        fall = ['falloff_type', 'z_direction', 'falloff_power', 'use_min_distance', 'distance_min',
                'use_max_distance', 'distance_max']
        if field.falloff_type == 'CONE':
            fall += ['use_radial_min', 'radial_min', 'use_radial_max', 'radial_max']
        elif field.falloff_type == 'TUBE':
            fall += ['radial_falloff', 'use_radial_min', 'radial_min', 'use_radial_max', 'radial_max']
        _panel(panels, 'field.falloff', 'Falloff', path, field, fall, sub=True)


def _collision_panels(obj, panels):
    settings = obj.collision
    if settings is None:
        return
    path = _path(obj) + '.collision'
    _panel(panels, 'collision', 'Collision', path, settings, ('use', 'absorption'))
    _panel(panels, 'collision.particle', 'Particle', path, settings,
           ('permeability', 'stickiness', 'use_particle_kill', 'damping_factor', 'damping_random',
            'friction_factor', 'friction_random'), sub=True)
    _panel(panels, 'collision.softbody', 'Soft Body & Cloth', path, settings,
           ('damping', 'thickness_outer', 'thickness_inner', 'cloth_friction', 'use_culling', 'use_normal'), sub=True)


def _weights(panels, key, path, weights):
    _panel(panels, key, 'Field Weights', path, weights, EFFECTOR_WEIGHTS, sub=True)


def _cloth_panels(obj, panels):
    modifier = _modifier(obj, 'CLOTH')
    base = _path(obj) + '.modifiers[' + _quote(modifier.name) + ']'
    cloth, path = modifier.settings, base + '.settings'
    _panel(panels, 'cloth', 'Cloth', path, cloth, ('quality', 'time_scale'))
    _panel(panels, 'cloth.physical', 'Physical Properties', path, cloth,
           ('mass', 'air_damping', 'bending_model'), sub=True)
    stiff = ['tension_stiffness', 'compression_stiffness', 'shear_stiffness', 'bending_stiffness']
    damp = ['tension_damping', 'compression_damping', 'shear_damping', 'bending_damping']
    if cloth.bending_model == 'LINEAR':
        stiff.remove('compression_stiffness')
        damp.remove('compression_damping')
    _panel(panels, 'cloth.stiffness', 'Stiffness', path, cloth, stiff, sub=True)
    _panel(panels, 'cloth.damping', 'Damping', path, cloth, damp, sub=True)
    springs = ['use_internal_springs']
    if cloth.use_internal_springs:
        springs += ['internal_spring_max_length', 'internal_spring_max_diversion', 'internal_spring_normal_check',
                    'internal_tension_stiffness', 'internal_compression_stiffness', 'vertex_group_intern',
                    'internal_tension_stiffness_max', 'internal_compression_stiffness_max']
    _panel(panels, 'cloth.springs', 'Internal Springs', path, cloth, springs, sub=True)
    pressure = ['use_pressure']
    if cloth.use_pressure:
        pressure += ['uniform_pressure_force', 'use_pressure_volume', 'target_volume', 'pressure_factor',
                     'fluid_density', 'vertex_group_pressure']
    _panel(panels, 'cloth.pressure', 'Pressure', path, cloth, pressure, sub=True)
    _cache(panels, 'cloth.cache', base + '.point_cache', modifier.point_cache, 'CLOTH')
    shape = ['vertex_group_mass', 'pin_stiffness', 'use_sewing_springs']
    if cloth.use_sewing_springs:
        shape += ['sewing_force_max']
    shape += ['shrink_min', 'use_dynamic_mesh']
    _panel(panels, 'cloth.shape', 'Shape', path, cloth, shape, sub=True)
    collision, cpath = modifier.collision_settings, base + '.collision_settings'
    _panel(panels, 'cloth.collisions', 'Collisions', cpath, collision, ('collision_quality',), sub=True)
    rows = ['use_collision']
    if collision.use_collision:
        rows += ['distance_min', 'impulse_clamp', 'collection']
    _panel(panels, 'cloth.collisions.object', 'Object Collisions', cpath, collision, rows, sub=True)
    rows = ['use_self_collision']
    if collision.use_self_collision:
        rows += ['self_friction', 'self_distance_min', 'self_impulse_clamp', 'vertex_group_self_collisions']
    _panel(panels, 'cloth.collisions.self', 'Self Collisions', cpath, collision, rows, sub=True)
    _weights(panels, 'cloth.weights', path + '.effector_weights', cloth.effector_weights)


def _soft_panels(obj, panels):
    modifier = _modifier(obj, 'SOFT_BODY')
    base = _path(obj) + '.modifiers[' + _quote(modifier.name) + ']'
    soft, path = modifier.settings, base + '.settings'
    _panel(panels, 'soft', 'Soft Body', path, soft, ())
    _panel(panels, 'soft.object', 'Object', path, soft, ('friction', 'mass', 'vertex_group_mass'), sub=True)
    _panel(panels, 'soft.simulation', 'Simulation', path, soft, ('speed',), sub=True)
    _cache(panels, 'soft.cache', base + '.point_cache', modifier.point_cache, 'SOFT_BODY')
    goal = ['use_goal']
    if soft.use_goal:
        goal += ['vertex_group_goal', 'goal_spring', 'goal_friction', 'goal_default', 'goal_min', 'goal_max']
    _panel(panels, 'soft.goal', 'Goal', path, soft, goal, sub=True)
    edges = ['use_edges']
    if soft.use_edges:
        edges += ['vertex_group_spring', 'pull', 'push', 'damping', 'plastic', 'bend', 'spring_length',
                  'use_edge_collision', 'use_face_collision', 'aerodynamics_type', 'aero',
                  'use_stiff_quads', 'shear']
    _panel(panels, 'soft.edges', 'Edges', path, soft, edges, sub=True)
    collide = ['use_self_collision']
    if soft.use_self_collision:
        collide += ['collision_type', 'ball_size', 'ball_stiff', 'ball_damp']
    _panel(panels, 'soft.self', 'Self Collision', path, soft, collide, sub=True)
    _panel(panels, 'soft.solver', 'Solver', path, soft,
           ('step_min', 'step_max', 'use_auto_step', 'error_threshold', 'choke', 'fuzzy'), sub=True)
    _weights(panels, 'soft.weights', path + '.effector_weights', soft.effector_weights)


def _fluid_panels(obj, panels):
    modifier = _modifier(obj, 'FLUID')
    base = _path(obj) + '.modifiers[' + _quote(modifier.name) + ']'
    _panel(panels, 'fluid', 'Fluid', base, modifier, ('fluid_type',))
    if modifier.fluid_type == 'DOMAIN':
        domain, path = modifier.domain_settings, base + '.domain_settings'
        gas = domain.domain_type == 'GAS'
        _panel(panels, 'fluid.settings', 'Settings', path, domain,
               ('domain_type', 'resolution_max', 'use_adaptive_timesteps', 'time_scale', 'cfl_condition',
                'timesteps_max', 'timesteps_min', 'gravity', 'clipping', 'delete_in_obstacle'), sub=True)
        _panel(panels, 'fluid.border', 'Border Collisions', path, domain,
               ('use_collision_border_front', 'use_collision_border_back', 'use_collision_border_right',
                'use_collision_border_left', 'use_collision_border_top', 'use_collision_border_bottom'), sub=True)
        if gas:
            _panel(panels, 'fluid.gas', 'Gas', path, domain,
                   ('alpha', 'beta', 'vorticity'), sub=True)
            rows = ['use_dissolve_smoke']
            if domain.use_dissolve_smoke:
                rows += ['dissolve_speed', 'use_dissolve_smoke_log']
            _panel(panels, 'fluid.dissolve', 'Dissolve', path, domain, rows, sub=True)
            rows = ['use_noise']
            if domain.use_noise:
                rows += ['noise_scale', 'noise_strength', 'noise_pos_scale', 'noise_time_anim']
            _panel(panels, 'fluid.noise', 'Noise', path, domain, rows, sub=True)
            _panel(panels, 'fluid.fire', 'Fire', path, domain,
                   ('burning_rate', 'flame_vorticity', 'flame_max_temp', 'flame_ignition', 'flame_smoke',
                    'flame_smoke_color'), sub=True)
            rows = ['use_adaptive_domain']
            if domain.use_adaptive_domain:
                rows += ['additional_res', 'adapt_margin', 'adapt_threshold']
            _panel(panels, 'fluid.adaptive', 'Adaptive Domain', path, domain, rows, sub=True)
        else:
            rows = ['use_flip_particles']
            if domain.use_flip_particles:
                rows += ['simulation_method', 'flip_ratio', 'sys_particle_maximum', 'particle_radius',
                         'particle_number', 'particle_min', 'particle_max', 'particle_randomness',
                         'particle_band_width', 'use_fractions', 'fractions_distance', 'fractions_threshold']
            _panel(panels, 'fluid.liquid', 'Liquid', path, domain, rows, sub=True)
            rows = ['use_diffusion']
            if domain.use_diffusion:
                rows += ['viscosity_base', 'viscosity_exponent', 'surface_tension']
            _panel(panels, 'fluid.diffusion', 'Diffusion', path, domain, rows, sub=True)
            rows = ['use_mesh']
            if domain.use_mesh:
                rows += ['mesh_scale', 'mesh_particle_radius', 'use_speed_vectors', 'mesh_generator',
                         'mesh_smoothen_pos', 'mesh_smoothen_neg', 'mesh_concave_upper', 'mesh_concave_lower']
            _panel(panels, 'fluid.mesh', 'Mesh', path, domain, rows, sub=True)
        baked = bool(getattr(domain, 'has_cache_baked_any', False) or getattr(domain, 'has_cache_baked_data', False))
        cache = ['cache_type', 'cache_frame_start', 'cache_frame_end', 'cache_frame_offset']
        buttons = []
        if domain.cache_type != 'REPLAY':
            buttons = [{'id': 'free:FLUID', 'label': 'Free All'}] if baked else [{'id': 'bake:FLUID', 'label': 'Bake All'}]
        _panel(panels, 'fluid.cache', 'Cache', path, domain, cache, sub=True, buttons=buttons)
        _weights(panels, 'fluid.weights', path + '.effector_weights', domain.effector_weights)
    elif modifier.fluid_type == 'FLOW':
        flow, path = modifier.flow_settings, base + '.flow_settings'
        rows = ['flow_type', 'flow_behavior', 'use_inflow', 'subframes']
        if flow.flow_type in ('SMOKE', 'BOTH', 'FIRE'):
            rows += ['smoke_color', 'use_absolute', 'temperature', 'density', 'fuel_amount']
        _panel(panels, 'fluid.flow', 'Settings', path, flow, rows, sub=True)
        _panel(panels, 'fluid.flow.source', 'Flow Source', path, flow,
               ('flow_source', 'use_plane_init', 'surface_distance', 'volume_density'), sub=True)
        rows = ['use_initial_velocity']
        if flow.use_initial_velocity:
            rows += ['velocity_factor', 'velocity_normal', 'velocity_coord']
        _panel(panels, 'fluid.flow.velocity', 'Initial Velocity', path, flow, rows, sub=True)
    elif modifier.fluid_type == 'EFFECTOR':
        effector, path = modifier.effector_settings, base + '.effector_settings'
        _panel(panels, 'fluid.effector', 'Settings', path, effector,
               ('effector_type', 'subframes', 'surface_distance', 'use_effector', 'use_plane_init',
                'velocity_factor', 'guide_mode'), sub=True)


def _paint_panels(obj, panels):
    modifier = _modifier(obj, 'DYNAMIC_PAINT')
    base = _path(obj) + '.modifiers[' + _quote(modifier.name) + ']'
    canvas, brush = modifier.canvas_settings, modifier.brush_settings
    kind = modifier.ui_type
    has = canvas is not None if kind == 'CANVAS' else brush is not None
    buttons = [{'id': 'dpaint:' + kind, 'label': ('Remove ' if has else 'Add ') + ('Canvas' if kind == 'CANVAS' else 'Brush')}]
    _panel(panels, 'paint', 'Dynamic Paint', base, modifier, ('ui_type',), buttons=buttons)
    if kind == 'CANVAS' and canvas is not None:
        surface = canvas.canvas_surfaces.active
        many = len(canvas.canvas_surfaces) > 0
        _panel(panels, 'paint.surfaces', 'Surfaces', base + '.canvas_settings.canvas_surfaces',
               canvas.canvas_surfaces, ('active_index',) if many else (), sub=True,
               buttons=[{'id': 'dsurface:add', 'label': 'Add Surface Slot'}]
               + ([{'id': 'dsurface:remove', 'label': 'Remove Surface Slot'}] if many else []))
        if surface is not None:
            index = canvas.canvas_surfaces.active_index
            path = base + '.canvas_settings.canvas_surfaces[' + str(index) + ']'
            _panel(panels, 'paint.surface', 'Surface', path, surface,
                   ('name', 'is_active', 'surface_format', 'surface_type', 'use_antialiasing', 'frame_start',
                    'frame_end', 'frame_substeps', 'brush_radius_scale', 'brush_influence_scale'), sub=True)
            rows = ['use_dissolve']
            if surface.use_dissolve:
                rows += ['dissolve_speed', 'use_dissolve_log']
            _panel(panels, 'paint.dissolve', 'Dissolve', path, surface, rows, sub=True)
            rows = ['use_drying']
            if surface.use_drying:
                rows += ['dry_speed', 'color_dry_threshold', 'use_dry_log']
            if surface.surface_type == 'PAINT':
                _panel(panels, 'paint.dry', 'Dry', path, surface, rows, sub=True)
            if surface.surface_type == 'DISPLACE':
                _panel(panels, 'paint.displace', 'Displace', path, surface,
                       ('use_incremental_displace', 'displace_factor', 'depth_clamp'), sub=True)
            if surface.surface_type == 'WAVE':
                _panel(panels, 'paint.wave', 'Wave', path, surface,
                       ('use_wave_open_border', 'wave_timescale', 'wave_speed', 'wave_damping', 'wave_spring',
                        'wave_smoothness'), sub=True)
            _panel(panels, 'paint.output', 'Output', path, surface, ('output_name_a', 'output_name_b'), sub=True)
    elif kind == 'BRUSH' and brush is not None:
        path = base + '.brush_settings'
        _panel(panels, 'paint.brush', 'Settings', path, brush,
               ('paint_color', 'paint_alpha', 'paint_wetness', 'use_absolute_alpha', 'use_paint_erase'), sub=True)
        rows = ['paint_source']
        if brush.paint_source in ('DISTANCE', 'VOLUME_DISTANCE', 'POINT'):
            rows += ['paint_distance', 'proximity_falloff']
        if brush.paint_source in ('VOLUME_DISTANCE',):
            rows += ['invert_proximity', 'use_negative_volume']
        if brush.paint_source in ('DISTANCE', 'VOLUME_DISTANCE'):
            rows += ['use_proximity_project', 'ray_direction', 'use_proximity_ramp_alpha']
        _panel(panels, 'paint.source', 'Source', path, brush, rows, sub=True)
        rows = ['use_velocity_alpha', 'use_velocity_depth', 'use_velocity_color', 'velocity_max']
        _panel(panels, 'paint.velocity', 'Velocity', path, brush, rows, sub=True)
        rows = ['wave_type', 'wave_factor', 'wave_clamp']
        _panel(panels, 'paint.waves', 'Waves', path, brush, rows, sub=True)


def _rigid_panels(obj, panels):
    body = obj.rigid_body
    path = _path(obj) + '.rigid_body'
    rows = ['type']
    if body.type == 'ACTIVE':
        rows += ['mass', 'enabled']
    rows += ['kinematic']
    _panel(panels, 'rigid', 'Rigid Body', path, body, rows)
    rows = ['collision_shape']
    if body.collision_shape in ('MESH', 'CONVEX_HULL'):
        rows += ['mesh_source']
    if body.collision_shape == 'MESH' and body.mesh_source == 'DEFORM':
        rows += ['use_deform']
    _panel(panels, 'rigid.collisions', 'Collisions', path, body, rows, sub=True)
    _panel(panels, 'rigid.surface', 'Surface Response', path, body, ('friction', 'restitution'), sub=True)
    rows = ['use_margin']
    if body.use_margin or body.collision_shape in ('MESH', 'CONE'):
        rows += ['collision_margin']
    _panel(panels, 'rigid.sensitivity', 'Sensitivity', path, body, rows, sub=True)
    _panel(panels, 'rigid.collections', 'Collections', path, body, ('collision_collections',), sub=True)
    if body.type == 'ACTIVE':
        _panel(panels, 'rigid.dynamics', 'Dynamics', path, body, ('linear_damping', 'angular_damping'), sub=True)
        rows = ['use_deactivation']
        if body.use_deactivation:
            rows += ['use_start_deactivated', 'deactivate_linear_velocity', 'deactivate_angular_velocity']
        _panel(panels, 'rigid.deactivation', 'Deactivation', path, body, rows, sub=True)
    world = bpy.context.scene.rigidbody_world
    if world is not None:
        # Blender keeps these in the Scene tab's Rigid Body World panel; the
        # simulation's own frames are needed where the simulation is set up.
        _panel(panels, 'rigid.world', 'Rigid Body World', 'bpy.context.scene.rigidbody_world', world,
               ('collection', 'constraints', 'enabled', 'time_scale', 'substeps_per_frame', 'solver_iterations'), sub=True)
        _cache(panels, 'rigid.cache', 'bpy.context.scene.rigidbody_world.point_cache', world.point_cache, 'RIGID_BODY')


def _limits(prefix, axes, extra=()):
    rows = []
    for axis in axes:
        rows += ['use_' + prefix + '_' + axis, prefix + '_' + axis + '_lower', prefix + '_' + axis + '_upper']
    return rows + list(extra)


def _constraint_panels(obj, panels):
    con = obj.rigid_body_constraint
    path = _path(obj) + '.rigid_body_constraint'
    _panel(panels, 'joint', 'Rigid Body Constraint', path, con, ('type',))
    rows = ['enabled', 'disable_collisions', 'use_breaking']
    if con.use_breaking:
        rows += ['breaking_threshold']
    _panel(panels, 'joint.settings', 'Settings', path, con, rows, sub=True)
    _panel(panels, 'joint.objects', 'Objects', path, con, ('object1', 'object2'), sub=True)
    rows = ['use_override_solver_iterations']
    if con.use_override_solver_iterations:
        rows += ['solver_iterations']
    _panel(panels, 'joint.iterations', 'Override Iterations', path, con, rows, sub=True)
    kind = con.type
    if kind == 'HINGE':
        _panel(panels, 'joint.limits', 'Limits', path, con,
               ('use_limit_ang_z', 'limit_ang_z_lower', 'limit_ang_z_upper'), sub=True)
    elif kind == 'SLIDER':
        _panel(panels, 'joint.limits', 'Limits', path, con,
               ('use_limit_lin_x', 'limit_lin_x_lower', 'limit_lin_x_upper'), sub=True)
    elif kind == 'PISTON':
        _panel(panels, 'joint.limits', 'Limits', path, con,
               ('use_limit_lin_x', 'limit_lin_x_lower', 'limit_lin_x_upper',
                'use_limit_ang_x', 'limit_ang_x_lower', 'limit_ang_x_upper'), sub=True)
    elif kind in ('GENERIC', 'GENERIC_SPRING'):
        _panel(panels, 'joint.limits.linear', 'Linear', path, con, _limits('limit_lin', 'xyz'), sub=True)
        _panel(panels, 'joint.limits.angular', 'Angular', path, con, _limits('limit_ang', 'xyz'), sub=True)
        if kind == 'GENERIC_SPRING':
            rows = []
            for axis in 'xyz':
                rows += ['use_spring_' + axis, 'spring_stiffness_' + axis, 'spring_damping_' + axis]
            for axis in 'xyz':
                rows += ['use_spring_ang_' + axis, 'spring_stiffness_ang_' + axis, 'spring_damping_ang_' + axis]
            _panel(panels, 'joint.springs', 'Springs', path, con, ['spring_type'] + rows, sub=True)
    elif kind == 'MOTOR':
        rows = ['use_motor_lin', 'motor_lin_target_velocity', 'motor_lin_max_impulse',
                'use_motor_ang', 'motor_ang_target_velocity', 'motor_ang_max_impulse']
        _panel(panels, 'joint.motor', 'Motor', path, con, rows, sub=True)


_PANELS = {
    'FORCE_FIELD': _field_panels, 'COLLISION': _collision_panels, 'CLOTH': _cloth_panels,
    'DYNAMIC_PAINT': _paint_panels, 'SOFT_BODY': _soft_panels, 'FLUID': _fluid_panels,
    'RIGID_BODY': _rigid_panels, 'RIGID_BODY_CONSTRAINT': _constraint_panels,
}


def state(name):
    """The tab for the object named `name`."""
    obj = _object(name)
    kinds, panels = [], []
    for kind, label, _modifier_type, types in KINDS:
        offered = types is None or obj.type in types
        on = offered and _has(obj, kind)
        kinds.append({'id': kind, 'label': label, 'on': bool(on), 'offered': bool(offered)})
        if on:
            before = len(panels)
            try:
                _PANELS[kind](obj, panels)
            except Exception as error:              # noqa: BLE001 - one simulation's panels, said in its place
                panels.append({'id': kind + '.error', 'title': label, 'path': '', 'sub': False, 'rows': [],
                               'buttons': [], 'note': str(error)})
            for panel in panels[before:]:
                panel['kind'] = kind
    scene = bpy.context.scene
    return {'object': obj.name, 'type': obj.type, 'kinds': kinds, 'panels': panels,
            'frame': scene.frame_current, 'frame_start': scene.frame_start, 'frame_end': scene.frame_end}


# ---------------------------------------------------------------------------
# The buttons

def _override(obj):
    window = bpy.context.window or bpy.context.window_manager.windows[0]
    return bpy.context.temp_override(window=window, object=obj, active_object=obj, selected_objects=[obj],
                                     selected_editable_objects=[obj])


def toggle(name, kind):
    """A button of the tab: the simulation added, or taken away."""
    obj = _object(name)
    entry = next((k for k in KINDS if k[0] == kind), None)
    if entry is None:
        raise Refusal("The Physics tab has no " + repr(kind) + ".")
    _, label, modifier_type, types = entry
    if types is not None and obj.type not in types:
        raise Refusal(label + " is not for this type of object.")
    on = _has(obj, kind)
    if modifier_type is not None:
        if on:
            obj.modifiers.remove(_modifier(obj, kind))
        else:
            obj.modifiers.new(label.replace('Soft Body', 'Softbody'), modifier_type)
        return not on
    view = bpy.context.view_layer
    if view.objects.active is not obj:
        view.objects.active = obj
    with _override(obj):
        if kind == 'FORCE_FIELD':
            if on:
                obj.field.type = 'NONE'
            elif obj.field is None:
                bpy.ops.object.forcefield_toggle()
            else:
                obj.field.type = 'FORCE'
        elif kind == 'RIGID_BODY':
            if on:
                bpy.ops.rigidbody.object_remove()
            else:
                if bpy.context.scene.rigidbody_world is None:
                    bpy.ops.rigidbody.world_add()
                bpy.ops.rigidbody.object_add(type='ACTIVE')
        elif kind == 'RIGID_BODY_CONSTRAINT':
            if on:
                bpy.ops.rigidbody.constraint_remove()
            else:
                if bpy.context.scene.rigidbody_world is None:
                    bpy.ops.rigidbody.world_add()
                bpy.ops.rigidbody.constraint_add(type='FIXED')
    if _has(obj, kind) == on:
        raise Refusal("Blender did not " + ("remove " if on else "add ") + label + " here.")
    return not on


def _point_cache(obj, kind):
    if kind == 'RIGID_BODY':
        world = bpy.context.scene.rigidbody_world
        return world.point_cache if world is not None else None
    modifier = _modifier(obj, kind)
    return getattr(modifier, 'point_cache', None) if modifier is not None else None


def button(name, identifier):
    """A panel's button: `bake:<kind>`, `free:<kind>`, `dpaint:<CANVAS|BRUSH>`."""
    obj = _object(name)
    action, _, kind = identifier.partition(':')
    view = bpy.context.view_layer
    if view.objects.active is not obj:
        view.objects.active = obj
    if action == 'dsurface':
        with _override(obj):
            if kind == 'add':
                bpy.ops.dpaint.surface_slot_add()
            else:
                bpy.ops.dpaint.surface_slot_remove()
        return
    if action == 'dpaint':
        with _override(obj):
            bpy.ops.dpaint.type_toggle(type=kind)
        return
    if kind == 'FLUID':
        with _override(obj):
            if action == 'bake':
                bpy.ops.fluid.bake_all()
            else:
                bpy.ops.fluid.free_all()
        return
    cache = _point_cache(obj, kind)
    if cache is None:
        raise Refusal("There is no cache to " + action + ".")
    window = bpy.context.window or bpy.context.window_manager.windows[0]
    with bpy.context.temp_override(window=window, object=obj, active_object=obj, point_cache=cache):
        if action == 'bake':
            bpy.ops.ptcache.bake(bake=True)
        else:
            bpy.ops.ptcache.free_bake()


def audit():
    """The identifiers the tables name that this Blender's structs do not
    have, for the check: adds every simulation to scratch objects and reads
    back which rows were left out."""
    return sorted(_missing)

