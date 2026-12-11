"""Blender's Annotate tools: its own `gpencil.annotate`, executed with the
stroke the finger drew (the operator's `stroke`, as its modal records one),
so the layer, its colour, the placement and the eraser are Blender's.

Measured in the app's Blender: a first stroke makes the Annotations data
block with a layer "Note" of colour (0.38, 0.61, 0.78), thickness 3, the
points on the view's plane through the 3D cursor (the scene's Placement)."""
import bpy

import _blenderkit_knife as _knife
import _blenderkit_sculpt as _sculpt

MODES = ('DRAW', 'DRAW_STRAIGHT', 'DRAW_POLY', 'ERASER')


def strokes():
    """What the 3D View shows of the scene's annotations: each visible
    layer's strokes on its active frame, in world space."""
    data = bpy.context.scene.annotation
    shown = []
    if data is None:
        return shown
    for layer in data.layers:
        frame = layer.active_frame
        if layer.annotation_hide or frame is None:
            continue
        colour = [round(c, 4) for c in layer.color]
        for stroke in frame.strokes:
            points = [[round(c, 5) for c in point.co] for point in stroke.points]
            if points:
                shown.append(dict(c=colour, o=round(layer.annotation_opacity, 3), t=layer.thickness, p=points))
    return shown


def draw(points, camera, view, mode='DRAW'):
    """One drag of Annotate (DRAW), Annotate Line (DRAW_STRAIGHT) or Annotate
    Eraser (ERASER) through `points`, the 3D View's points, or Annotate
    Polygon (DRAW_POLY) with a corner at each. Blender's polygon takes a
    click per corner, each one a stroke session that adds to the same
    stroke: here each corner is the start of one (`is_start`)."""
    if mode not in MODES:
        raise RuntimeError("Annotate has no mode " + repr(mode) + ".")
    if len(points) < 2:
        raise RuntimeError("Drag to annotate.")
    window, area, region = _knife.view3d("Annotate")
    space = area.spaces.active
    with bpy.context.temp_override(window=window, area=area, region=region):
        mapped = _sculpt.aim(space, space.region_3d, region, camera, view)
        placed = [_sculpt.to_region(p, mapped) for p in points]
        if mode == 'DRAW_STRAIGHT':
            placed = [placed[0], placed[-1]]
        known = {p.identifier for p in bpy.types.OperatorStrokeElement.bl_rna.properties}
        elements = []
        for i, (x, y) in enumerate(placed):
            element = dict(name='', mouse=(float(x), float(y)), mouse_event=(float(x), float(y)),
                           location=(0.0, 0.0, 0.0), pressure=1.0, size=0.0, time=i / 60.0,
                           is_start=i == 0 or mode == 'DRAW_POLY', x_tilt=0.0, y_tilt=0.0, pen_flip=False)
            elements.append({k: v for k, v in element.items() if k in known})
        if not bpy.ops.gpencil.annotate.poll():
            raise RuntimeError("Blender's Annotate cannot run here.")
        result = bpy.ops.gpencil.annotate('EXEC_DEFAULT', mode=mode, stroke=elements, wait_for_input=False)
    if 'FINISHED' not in result:
        raise RuntimeError("Blender's Annotate drew nothing here.")
    return strokes()
