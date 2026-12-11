"""The Video Sequencer: the scene's strips read out, edited by Blender's own
operators, and the frame they make rendered for the preview.

Editing borrows the startup screen's Timeline area, as `_blenderkit_keys`
does, switched for the call to a Sequencer (`area.ui_type =
'SEQUENCE_EDITOR'`) and back. Blender 5 edits the *workspace's* sequencer
scene (`workspace.sequencer_scene`), which a headless start leaves unset, so
every `sequencer.*` operator polls False until it is given the scene.
Measured in the app's bpy (5.3) on this Mac, 2026-11-26: with it set,
`sequencer.select_all`, `split`, `delete`, `effect_strip_add`,
`movie_strip_add`, `fades_add` poll True, and `transform.seq_slide` and
`sequencer.split` finish.

The preview is the render pipeline's: `render.render` of the one frame with
the sequencer on, small (480 x 270 took 0.14 s for a colour and a text
strip), to a PNG the editor shows. `render.opengl(sequencer=True)` has no
context here.

What Blender does by pointer position — a click on a strip or one of its
handles — is done by strip name, with Blender's rules (sequencer_select.cc):
a click replaces the selection and makes the strip active, Shift toggles.
"""

import os

import bpy

import _blenderkit_keys as keys

# The default theme's strip colours (`sequence_editor.*_strip`).
COLOURS = {
    'MOVIE': (0.384, 0.51, 0.639), 'IMAGE': (0.549, 0.329, 0.549), 'SOUND': (0.337, 0.561, 0.427),
    'SCENE': (0.6, 0.6, 0.6), 'META': (0.482, 0.6, 0.361), 'MASK': (0.561, 0.337, 0.337),
    'MOVIECLIP': (0.561, 0.431, 0.337), 'COLOR': (0.6, 0.6, 0.361), 'TEXT': (0.624, 0.573, 0.435),
    'CROSS': (0.525, 0.478, 0.8), 'GAMMA_CROSS': (0.525, 0.478, 0.8), 'WIPE': (0.525, 0.478, 0.8),
}
EFFECT = (0.482, 0.373, 0.502)

NOTHING_SELECTED = 'No strips are selected'


def _scene():
    return bpy.context.scene


def _editor(create=False):
    scene = _scene()
    if scene.sequence_editor is None and create:
        scene.sequence_editor_create()
    return scene.sequence_editor


class sequencer_override:
    """The startup screen's Timeline as a Sequencer for one operator."""

    def __init__(self, what):
        self.what = what
        self.area = None
        self.was = None
        self.workspace = None
        self.scene_was = None
        self._override = None

    def __enter__(self):
        if not keys._real():
            raise RuntimeError(self.what + " needs Blender's Sequencer, which the stand-in has not")
        if not keys._is_main_thread():
            raise RuntimeError(self.what + " works through Blender's Sequencer, which exists on the "
                               "main thread only")
        found = keys.temp_override_timeline.find()
        if found is None:
            raise RuntimeError(self.what + " works through Blender's Timeline, and Blender's "
                               "screen has none to borrow")
        window, area, _ = found
        self.area, self.was = area, area.ui_type
        self.workspace = window.workspace
        try:
            _editor(create=True)
            if hasattr(self.workspace, 'sequencer_scene'):
                self.scene_was = self.workspace.sequencer_scene
                self.workspace.sequencer_scene = _scene()
            area.ui_type = 'SEQUENCE_EDITOR'
            region = next((r for r in area.regions if r.type == 'WINDOW'), None)
            if region is None:
                raise RuntimeError(self.what + ': the Sequencer has no region to work in')
            self._override = bpy.context.temp_override(window=window, area=area, region=region)
            self._override.__enter__()
        except BaseException:
            self._restore()
            raise
        return self

    def _restore(self):
        if self.area is not None and self.was is not None and self.area.ui_type != self.was:
            try:
                self.area.ui_type = self.was
            except (TypeError, RuntimeError):
                pass

    def __exit__(self, *exc):
        try:
            if self._override is not None:
                return self._override.__exit__(*exc)
        finally:
            self._restore()
        return False


def _op(what, name, refusal=None, module=None, **arguments):
    with sequencer_override(what):
        try:
            result = getattr(module or bpy.ops.sequencer, name)(**arguments)
        except RuntimeError as error:
            raise RuntimeError(keys._words(error)) from None
    if 'CANCELLED' in result and refusal:
        raise RuntimeError(refusal)
    return result


# ---------------------------------------------------------------------------
# Reading
# ---------------------------------------------------------------------------

def _colour(strip):
    return COLOURS.get(strip.type, EFFECT)


def _row(strip, active):
    row = {
        'name': strip.name, 'type': strip.type, 'channel': strip.channel,
        'start': strip.frame_final_start, 'end': strip.frame_final_end,
        'select': bool(strip.select), 'left': bool(strip.select_left_handle),
        'right': bool(strip.select_right_handle),
        'mute': bool(strip.mute), 'lock': bool(strip.lock),
        'colour': [round(c, 3) for c in _colour(strip)],
        'active': strip == active,
        'blend': getattr(strip, 'blend_type', ''),
        'opacity': round(getattr(strip, 'blend_alpha', 1.0), 4),
    }
    if strip.type == 'TEXT':
        row['text'] = strip.text
        row['size'] = round(strip.font_size, 2)
        row['tint'] = [round(c, 4) for c in strip.color]
    elif strip.type == 'COLOR':
        row['tint'] = ([round(c, 4) for c in strip.color] + [1.0])[:4]
    elif strip.type == 'SOUND':
        row['volume'] = round(strip.volume, 4)
    if strip.type in ('MOVIE', 'IMAGE', 'TEXT', 'COLOR', 'SCENE', 'META') and hasattr(strip, 'transform'):
        t = strip.transform
        row['offset'] = [round(t.offset_x, 2), round(t.offset_y, 2)]
        row['scale'] = [round(t.scale_x, 4), round(t.scale_y, 4)]
        row['rotation'] = round(t.rotation, 5)
    return row


def state():
    scene = _scene()
    editor = scene.sequence_editor
    strips = list(editor.strips) if editor is not None else []
    active = editor.active_strip if editor is not None else None
    render = scene.render
    return {
        'real': True,
        'strips': [_row(s, active) for s in strips],
        'active': active.name if active is not None else None,
        'frame': scene.frame_current, 'start': scene.frame_start, 'end': scene.frame_end,
        'fps': round(render.fps / render.fps_base, 4),
        'width': render.resolution_x, 'height': render.resolution_y,
        'uses': bool(render.use_sequencer),
    }


def _enum(operator, name):
    try:
        prop = operator.get_rna_type().properties[name]
    except (AttributeError, KeyError):
        return []
    return [[item.identifier, item.name] for item in prop.enum_items]


def menus():
    """The operators' own choices, by Blender's names."""
    blend = bpy.types.Strip.bl_rna.properties['blend_type']
    return {
        'effects': _enum(bpy.ops.sequencer.effect_strip_add, 'type'),
        'fades': _enum(bpy.ops.sequencer.fades_add, 'type'),
        'blend': [[item.identifier, item.name] for item in blend.enum_items],
    }


# ---------------------------------------------------------------------------
# The preview
# ---------------------------------------------------------------------------

def preview(path, width=480):
    """The current frame as the sequencer renders it, written to `path` as a
    PNG `width` pixels across. The scene's render settings are put back."""
    scene = _scene()
    editor = scene.sequence_editor
    if editor is None or not len(editor.strips):
        raise RuntimeError('The Sequencer has no strips')
    render = scene.render
    settings = render.image_settings
    keep = (render.resolution_x, render.resolution_y, render.resolution_percentage, render.filepath,
            settings.file_format, settings.color_mode, render.use_sequencer, render.use_file_extension)
    media = getattr(settings, 'media_type', None)
    try:
        # By percentage, not by resolution: a strip's scale is measured
        # against the scene's resolution, so a smaller resolution would crop
        # the picture rather than shrink it.
        render.resolution_percentage = max(1, min(100, int(round(100.0 * width / max(render.resolution_x, 1)))))
        render.use_sequencer = True
        render.use_file_extension = False
        if media is not None:
            settings.media_type = 'IMAGE'
        settings.file_format = 'PNG'
        settings.color_mode = 'RGB'
        render.filepath = path
        bpy.ops.render.render(write_still=True)
    finally:
        if media is not None:
            settings.media_type = media
        (render.resolution_x, render.resolution_y, render.resolution_percentage, render.filepath,
         settings.file_format, settings.color_mode, render.use_sequencer, render.use_file_extension) = keep
    if not os.path.exists(path):
        raise RuntimeError('The frame was not written')
    return path


# ---------------------------------------------------------------------------
# Selecting
# ---------------------------------------------------------------------------

def _strip(name):
    editor = _editor()
    strip = editor.strips.get(name) if editor is not None else None
    if strip is None:
        raise RuntimeError('No strip named ' + str(name))
    return strip


def _deselect():
    editor = _editor()
    if editor is None:
        return
    for strip in editor.strips:
        strip.select = False
        strip.select_left_handle = False
        strip.select_right_handle = False


def click_strip(name, side='NONE', extend=False):
    """A click on a strip, or on its LEFT or RIGHT handle."""
    strip = _strip(name)
    editor = _editor()
    if extend and side == 'NONE':
        strip.select = not strip.select
        if strip.select:
            editor.active_strip = strip
        return
    if not extend:
        _deselect()
    strip.select = True
    strip.select_left_handle = side == 'LEFT'
    strip.select_right_handle = side == 'RIGHT'
    editor.active_strip = strip


def click_nothing():
    _deselect()


def select_all(action):
    _op('Select All', 'select_all', action=action)


# ---------------------------------------------------------------------------
# Adding
# ---------------------------------------------------------------------------

def _free_channel(first, last):
    """The lowest channel with nothing between the two frames."""
    editor = _editor(create=True)
    taken = {s.channel for s in editor.strips if s.frame_final_start < last and s.frame_final_end > first}
    channel = 1
    while channel in taken:
        channel += 1
    return channel


# Blender's add operators are not used: measured in desktop 5.2.1 run headless,
# `sequencer.effect_strip_add` crashes in `sequencer_add_generic_exec`, which
# reaches for the editor's drawn view. The strips collection's own `new_*`
# make the same strips; what the operators do after — the new strip alone
# selected and active — is done here.

GENERATORS = ('COLOR', 'TEXT', 'ADJUSTMENT')
TWO_INPUTS = ('CROSS', 'GAMMA_CROSS', 'WIPE', 'ADD', 'SUBTRACT', 'MULTIPLY', 'ALPHA_OVER', 'ALPHA_UNDER',
              'COLORMIX')
ONE_INPUT = ('GLOW', 'GAUSSIAN_BLUR', 'SPEED')


def _finish(new):
    editor = _editor()
    _deselect()
    for strip in new:
        strip.select = True
    editor.active_strip = new[0]
    return [strip.name for strip in new]


def _label(kind):
    for identifier, name in _enum(bpy.ops.sequencer.effect_strip_add, 'type'):
        if identifier == kind:
            return name
    return kind.title()


def add_effect(kind, length=None):
    """Add ▸ Color, Text, Adjustment Layer, or an effect or transition over
    the selected strips, as `sequencer.effect_strip_add` makes them."""
    scene = _scene()
    editor = _editor(create=True)
    strips = editor.strips
    if kind in GENERATORS:
        length = int(length or round(4 * scene.render.fps / scene.render.fps_base))
        start = scene.frame_current
        strip = strips.new_effect(name=_label(kind), type=kind, channel=_free_channel(start, start + length),
                                  frame_start=start, length=length)
        if kind == 'COLOR' and not any(strip.color):
            # Measured in the app's bpy (5.3): a Color strip made this way
            # starts all zeros, alpha too, and shows nothing. The operator's
            # is mid grey (5.2.1's `new_effect` gives that itself).
            strip.color = (0.5, 0.5, 0.5, 1.0)[:len(strip.color)]
        return _finish([strip])
    chosen = [s for s in strips if s.select and s.type != 'SOUND']
    active = editor.active_strip
    if kind in TWO_INPUTS:
        if len(chosen) != 2:
            raise RuntimeError('%s needs two strips selected' % _label(kind))
        # From the earlier strip to the later one, as Blender orders them.
        first, second = sorted(chosen, key=lambda s: (s.frame_final_start, s.channel))
        if kind not in ('CROSS', 'GAMMA_CROSS', 'WIPE') and active in chosen:
            second = active
            first = chosen[0] if chosen[1] == active else chosen[1]
        channel = max(first.channel, second.channel) + 1
        strip = strips.new_effect(name=_label(kind), type=kind, channel=channel,
                                  frame_start=max(first.frame_final_start, second.frame_final_start),
                                  input1=first, input2=second)
    elif kind in ONE_INPUT:
        if len(chosen) != 1:
            raise RuntimeError('%s needs one strip selected' % _label(kind))
        strip = strips.new_effect(name=_label(kind), type=kind, channel=chosen[0].channel + 1,
                                  frame_start=chosen[0].frame_final_start, input1=chosen[0])
    else:
        raise RuntimeError('%s cannot be added here' % _label(kind))
    return _finish([strip])


def _stem(path):
    return os.path.splitext(os.path.basename(path))[0] or 'Strip'


def add_movie(path, sound=True):
    """Add ▸ Movie: the picture, and its sound on the channel under it when
    the file has any."""
    if not os.path.exists(path):
        raise RuntimeError('No file at ' + path)
    scene = _scene()
    strips = _editor(create=True).strips
    start = scene.frame_current
    channel = _free_channel(start, start + 1000000)
    new = []
    if sound:
        try:
            new.append(strips.new_sound(name=_stem(path), filepath=path, channel=channel, frame_start=start))
            channel += 1
        except RuntimeError:
            pass
    movie = strips.new_movie(name=_stem(path), filepath=path, channel=channel, frame_start=start, fit_method='FIT')
    new.insert(0, movie)
    return _finish(new)


def add_sound(path):
    if not os.path.exists(path):
        raise RuntimeError('No file at ' + path)
    start = _scene().frame_current
    strips = _editor(create=True).strips
    return _finish([strips.new_sound(name=_stem(path), filepath=path, channel=_free_channel(start, start + 1000000),
                                     frame_start=start)])


def add_image(path, length=None):
    scene = _scene()
    if not os.path.exists(path):
        raise RuntimeError('No file at ' + path)
    start = scene.frame_current
    length = int(length or round(4 * scene.render.fps / scene.render.fps_base))
    strips = _editor(create=True).strips
    strip = strips.new_image(name=_stem(path), filepath=path, channel=_free_channel(start, start + length),
                             frame_start=start, fit_method='FIT')
    strip.frame_final_end = start + length
    return _finish([strip])


def add_scene(name):
    scene = bpy.data.scenes.get(name)
    if scene is None:
        raise RuntimeError('No scene named ' + str(name))
    start = _scene().frame_current
    strips = _editor(create=True).strips
    return _finish([strips.new_scene(name=name, scene=scene, channel=_free_channel(start, start + 1000000),
                                     frame_start=start)])


# ---------------------------------------------------------------------------
# Editing
# ---------------------------------------------------------------------------

def move(frames, channels=0):
    """G and a drag: `transform.seq_slide` of the selected strips, or of the
    selected handles alone."""
    _op('Sequence Slide', 'seq_slide', refusal=NOTHING_SELECTED, module=bpy.ops.transform,
        value=(float(frames), float(channels)))


def drag(name, side, frames, channels=0):
    """A drag begun on a strip or a handle: selected first if it is not."""
    strip = _strip(name)
    if side == 'NONE':
        if not strip.select or strip.select_left_handle or strip.select_right_handle:
            click_strip(name)
    else:
        click_strip(name, side)
        channels = 0
    move(frames, channels)


def duplicate_move(frames, channels=0):
    _op('Duplicate Strips', 'duplicate_move', refusal=NOTHING_SELECTED,
        TRANSFORM_OT_seq_slide={'value': (float(frames), float(channels))})


def split(frame=None, kind='SOFT'):
    """K at the current frame, through the selected strips."""
    frame = _scene().frame_current if frame is None else int(frame)
    _op('Split Strips', 'split', refusal='No selected strip crosses the current frame',
        frame=frame, type=kind, side='BOTH', use_cursor_position=False)


def _require_selection():
    editor = _editor()
    if editor is None or not any(s.select for s in editor.strips):
        raise RuntimeError(NOTHING_SELECTED)


def delete():
    # Blender's answers FINISHED with nothing selected.
    _require_selection()
    _op('Delete Strips', 'delete', refusal=NOTHING_SELECTED)


def mute(on):
    _op('Mute Strips' if on else 'Unmute Strips', 'mute' if on else 'unmute', unselected=False)


def lock(on):
    _op('Lock Strips' if on else 'Unlock Strips', 'lock' if on else 'unlock')


def fades_add(kind):
    _op('Add Fades', 'fades_add', refusal=NOTHING_SELECTED, type=kind)


def fades_clear():
    _op('Clear Fades', 'fades_clear')


def gap_remove(all_gaps=False):
    _op('Remove Gaps', 'gap_remove', all=bool(all_gaps))


def set_range_to_strips():
    """The scene's range put round the selected strips."""
    _require_selection()
    _op('Set Range to Strips', 'set_range_to_strips')


def meta_make():
    _op('Make Meta Strip', 'meta_make', refusal=NOTHING_SELECTED)


def meta_separate():
    _op('UnMeta Strip', 'meta_separate')


PROPERTIES = {
    'name': None, 'opacity': 'blend_alpha', 'blend': 'blend_type', 'text': 'text', 'size': 'font_size',
    'tint': 'color', 'volume': 'volume', 'mute': 'mute', 'lock': 'lock',
}


def set_property(name, key, value):
    """One of the Strip sidebar's settings."""
    strip = _strip(name)
    if key == 'name':
        strip.name = str(value)
    elif key in ('offset', 'scale'):
        t = strip.transform
        if key == 'offset':
            t.offset_x, t.offset_y = float(value[0]), float(value[1])
        else:
            t.scale_x, t.scale_y = float(value[0]), float(value[1])
    elif key == 'rotation':
        strip.transform.rotation = float(value)
    elif key == 'tint':
        strip.color = tuple(value)[:len(strip.color)]
    elif key in PROPERTIES:
        setattr(strip, PROPERTIES[key], value)
    else:
        raise RuntimeError('No such strip setting: ' + str(key))
    if hasattr(strip, 'invalidate_cache'):
        for kind in ('RAW', 'PREPROCESSED', 'COMPOSITE'):
            try:
                strip.invalidate_cache(kind)
            except (TypeError, RuntimeError):
                pass


def set_use_sequencer(on):
    _scene().render.use_sequencer = bool(on)
