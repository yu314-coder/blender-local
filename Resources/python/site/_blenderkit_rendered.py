"""Viewport Shading ▸ Rendered: Blender draws the 3D View with the scene's
render engine, as desktop Blender's Rendered shading does, and the app shows
that picture under its own overlays.

The view is drawn offscreen (`gpu.types.GPUOffScreen.draw_view3d`) through
the 3D View the app borrows for sculpting and Knife Project, with that view's
shading set to RENDERED and its overlays off. The offscreen keeps its
viewport between calls, so Eevee keeps its samples while the view is still.

Measured on a Mac with the app's context, 1600 x 1200: Eevee's first draw
0.9 s (its shaders), then about 1 ms a draw and 10 to 30 ms to read the
picture back.

Cycles is asked through the same draw. Blender's offscreen loop gives an
external engine no context and so never calls it (the picture was black);
the bpy this app ships takes one from `DRW_external_offscreen_context_set`
(external_engine.cc), and its Cycles keeps a display for a viewport session
though the app has no window. Measured: the same ball, plane and sun as
EEVEE, within a few levels of a Cycles final render, 820 MB in all.

Each of the app's 3D Views has its own picture (`view`): a Quad View is
four. Cycles renders through the one 3D View Blender's screen has, so for
one of the app's views at a time; the others are told.

What `frame` refuses with is a code the app turns into a sentence in the
user's language (RenderedViewBpy.swift):
    NO memory <GB needed> <GB left>
    NO one-view <engine>
    NO lens <mm>
    NO text <Blender's own words>
"""

import math
import time

import bpy
from mathutils import Matrix, Vector

import _blenderkit_knife as _knife

WHAT = "Rendered shading"

# view id -> {'offscreen', 'size', 'buffer', 'array', 'seen'}
_views = {}
# The shading Blender's 3D View had before the first view went Rendered.
_kept = [None]
# The app view an external engine (Cycles) renders for, and when it last did.
_owner = {'view': None, 'seen': 0.0}
# A view not drawn for this long has gone (its tab closed): its picture and
# EEVEE's buffers for it, 1 GB and more, are freed at the next frame.
STALE_SECONDS = 4.0


class _Refused(Exception):
    """`frame` prints its words after NO."""


def _rotation(camera):
    """The app camera's axes in world space, as `_blenderkit_sculpt` has them
    (right, up, back), without importing that module for one function."""
    a, e = camera['azimuth'], camera['elevation']
    right = Vector((math.cos(a), math.sin(a), 0.0))
    up = Vector((-math.sin(e) * math.sin(a), math.sin(e) * math.cos(a), math.cos(e)))
    back = Vector((math.cos(e) * math.sin(a), -math.cos(e) * math.cos(a), math.sin(e)))
    r = camera.get('roll', 0.0)
    if r:
        right, up = right * math.cos(r) + up * math.sin(r), up * math.cos(r) - right * math.sin(r)
    return Matrix((right, up, back)).transposed()


def matrices(camera, width, height):
    """(view, projection) for the app's camera, the projection as OpenGL's:
    `ViewportCamera.viewMatrix` and `projectionMatrix(aspect:)`."""
    rotation = _rotation(camera)
    eye = Vector(camera['target']) + rotation.col[2] * camera['distance']
    world = rotation.to_4x4()
    world.translation = eye
    view = world.inverted()
    aspect = max(width / max(height, 1), 0.01)
    far = max(camera.get('far', 1000.0), 1e-3)
    if camera.get('ortho'):
        half_height = camera['distance'] * math.tan(camera['fov_y'] / 2.0)
        half_width = half_height * aspect
        near = -far
        projection = Matrix(((1.0 / half_width, 0.0, 0.0, 0.0),
                             (0.0, 1.0 / half_height, 0.0, 0.0),
                             (0.0, 0.0, -2.0 / (far - near), -(far + near) / (far - near)),
                             (0.0, 0.0, 0.0, 1.0)))
    else:
        near = max(camera.get('near', 0.05), 1e-4)
        f = 1.0 / math.tan(camera['fov_y'] / 2.0)
        projection = Matrix(((f / aspect, 0.0, 0.0, 0.0),
                             (0.0, f, 0.0, 0.0),
                             (0.0, 0.0, (far + near) / (near - far), 2.0 * far * near / (near - far)),
                             (0.0, 0.0, -1.0, 0.0)))
    return view, projection


_step = []


def _render_step():
    """Blender's end of a frame (`GPU_render_step`): the Metal backend
    returns its read-back buffers to their pool only there, and a window's
    redraw is what calls it. Nothing redraws a window in this app, so each
    picture read left its 10 MB behind (measured: 30 MB a second in
    Rendered shading, 2.6 GB after 20 s and 3.8 GB after 60 s)."""
    if not _step:
        try:
            import ctypes
            function = getattr(ctypes.CDLL(None), "_ZN7blender15GPU_render_stepEb")
            function.argtypes = [ctypes.c_bool]
            function.restype = None
            _step.append(function)
        except Exception:
            _step.append(None)
    if _step[0] is not None:
        _step[0](False)


def _refuse_for_memory(width, height, external):
    """Raises when the engine's viewport would not fit in what this process
    has left.

    Measured on a Mac at 2048 x 1241 (footprint): Solid 277 MB, EEVEE
    1748 MB, Cycles 820 MB. Of EEVEE's 1.47 GB, 0.5 GB is the scene's Shadow
    Pool (512 MB by default; 128 MB gave 1364 MB in all, shadows off
    1195 MB), about 90 bytes a pixel is the picture's own buffers (a quarter
    of the size gave 1474 MB), and the rest, 0.6 GB, EEVEE allocates
    whatever the scene. All of it comes back when the view leaves Rendered
    (453 MB after). Hair adds its strands' own buffers
    (`_blenderkit_budget.rendered_view_hair`)."""
    import _blenderkit_budget
    available = _blenderkit_budget.available_memory()
    if available is None:
        return
    if external:
        need = (550 << 20) + width * height * 40
    else:
        eevee = bpy.context.scene.eevee
        pool = 0
        if getattr(eevee, 'use_shadows', True):
            try:
                pool = int(eevee.shadow_pool_size)
            except (TypeError, ValueError):
                pool = 512
        need = (600 + pool) * (1 << 20) + width * height * 90
    need += _blenderkit_budget.rendered_view_hair()
    if available < need + (300 << 20):
        raise _Refused("memory %.1f %.1f" % (need / 2.0 ** 30, available / 2.0 ** 30))


_context_set = []


def _external_context(pointer):
    """Hands Blender's offscreen draw the context an external engine (Cycles)
    needs to be asked for its picture, or takes it away (None).

    Blender's offscreen loop has no context, and without one the engine is
    never called: Cycles in Rendered shading was a black picture. The bpy
    this app ships has `DRW_external_offscreen_context_set` for it
    (external_engine.cc); on a bpy without it `frame` says so."""
    if not _context_set:
        try:
            import ctypes
            function = ctypes.CDLL(None).DRW_external_offscreen_context_set
            function.argtypes = [ctypes.c_void_p]
            function.restype = None
            _context_set.append(function)
        except Exception:
            _context_set.append(None)
    if _context_set[0] is None:
        if pointer is not None:
            raise RuntimeError("This copy of Blender cannot show an external render engine "
                               "in the viewport.")
        return
    _context_set[0](pointer)


def _aim(space, rv3d, camera, width, height):
    """Cycles reads the view from the 3D View itself (its lens, its clipping,
    perspective or orthographic, the distance), not from the matrices the
    draw is given: so the borrowed view is set to the app's camera.

    Blender's focal length is lens x max(W, H) / 72 pixels, and one world
    unit in orthographic is lens x max(W, H) / (72 x view_distance) pixels
    (`_blenderkit_sculpt.aim`); the app's is (H / 2) / tan(fovY / 2)."""
    focal = (height / 2.0) / math.tan(camera['fov_y'] / 2.0)
    lens = 72.0 * focal / max(width, height)
    if not 1.0 <= lens <= 250.0:
        raise _Refused("lens %.1f" % lens)
    space.lens = lens
    if not camera.get('ortho'):
        space.clip_start = max(camera.get('near', 0.05), 1e-4)
    space.clip_end = max(camera.get('far', 1000.0), space.clip_start * 2)
    rv3d.view_rotation = _rotation(camera).to_quaternion()
    rv3d.view_location = Vector(camera['target'])
    rv3d.view_distance = camera['distance']
    rv3d.view_perspective = 'ORTHO' if camera.get('ortho') else 'PERSP'


def engine():
    return bpy.context.scene.render.engine


def frame(camera, width, height, view=0):
    """Draws the app's 3D View `view` and prints where its picture is:
    `OK <address> <width> <height> <engine>`, RGBA bytes, bottom row first,
    display colours; or `NO <code>` (see the top of this file).

    The picture stays where it is until that view's next call or `stop`."""
    import gpu
    import numpy
    try:
        width, height = max(int(width), 8), max(int(height), 8)
        now = time.monotonic()
        for other in [v for v, s in _views.items() if v != view and now - s['seen'] > STALE_SECONDS]:
            _free(other)
        external = engine() not in ('BLENDER_EEVEE', 'BLENDER_EEVEE_NEXT', 'BLENDER_WORKBENCH')
        if external:
            # One Cycles session, on the one 3D View Blender's screen has:
            # two of the app's views aiming it in turn would each restart it
            # at its first sample, every frame.
            # A Quad View's perspective view has it before its three axis
            # views: it is the one being worked in.
            taken = _owner['view'] not in (None, view) and now - _owner['seen'] < STALE_SECONDS
            if taken and not (_owner.get('ortho') and not camera.get('ortho')):
                _free(view)
                raise _Refused("one-view " + engine().title())
            if taken:
                _free(_owner['view'])
            _owner.update(view=view, seen=now, ortho=bool(camera.get('ortho')))
        elif _owner['view'] is not None:
            _owner['view'] = None
        _knife.require_gpu_context(WHAT)
        window, area, region = _knife.view3d(WHAT)
        space = area.spaces.active
        if _kept[0] is None:
            _kept[0] = space.shading.type
        if space.shading.type != 'RENDERED':
            space.shading.type = 'RENDERED'
        state = _views.get(view)
        if state is None or state['size'] != (width, height):
            _free(view)
            if external:
                _owner.update(view=view, seen=now, ortho=bool(camera.get('ortho')))
            _refuse_for_memory(width, height, external)
            state = _views[view] = {'offscreen': gpu.types.GPUOffScreen(width, height),
                                    'size': (width, height), 'buffer': None, 'array': None,
                                    'seen': now}
        state['seen'] = now
        offscreen = state['offscreen']
        view_matrix, projection = matrices(camera, width, height)
        if external:
            _aim(space, space.region_3d, camera, width, height)
        overlays = space.overlay.show_overlays
        space.overlay.show_overlays = False
        try:
            with bpy.context.temp_override(window=window, area=area, region=region):
                if external:
                    _external_context(bpy.context.as_pointer())
                # Colour managed for Cycles too: measured against a Cycles
                # final render of the same scene (AgX), the ball 182,101,94
                # here and 195,113,109 there; unmanaged it was 194,48,37.
                offscreen.draw_view3d(bpy.context.scene, bpy.context.view_layer, space, region,
                                      view_matrix, projection, do_color_management=True)
        finally:
            if external:
                _external_context(None)
            space.overlay.show_overlays = overlays
        buffer = offscreen.texture_color.read()
        _render_step()
        array = numpy.array(buffer, copy=False)
        state['buffer'], state['array'] = buffer, array
        print("OK %d %d %d %s" % (array.__array_interface__['data'][0], width, height, engine()))
    except _Refused as refused:
        _settle()
        print("NO " + str(refused))
    except Exception as error:   # a sentence for the app, not a traceback in its console
        _settle()
        print("NO text " + str(error).replace("\n", " "))


def _free(view):
    state = _views.pop(view, None)
    if _owner['view'] == view:
        _owner['view'] = None
    if state is None:
        return
    state['buffer'] = state['array'] = None
    try:
        state['offscreen'].free()
    except Exception:
        pass


def _settle():
    """With no view left in Rendered, Blender's 3D View goes back to the
    shading it had: that is what ends EEVEE's buffers and Cycles' session."""
    if _views or _kept[0] is None:
        return
    kept, _kept[0] = _kept[0], None
    try:
        _, area, _ = _knife.view3d(WHAT)
        area.spaces.active.shading.type = kept
    except Exception:
        pass
    _render_step()


def stop(view=None):
    """The app's view `view` left Rendered (every view, for None): its
    picture and its offscreen go."""
    for one in ([view] if view is not None else list(_views)):
        _free(one)
    _settle()
