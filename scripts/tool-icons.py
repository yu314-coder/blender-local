#!/usr/bin/env python3
"""Blender's toolbar pictures, as PNG files the app can show.

Blender keeps each toolbar picture as coloured triangles
(Resources/<version>/datafiles/icons/*.dat: 'VCO', a version byte, the size,
the origin, then three corners a triangle and four colour bytes a corner).
This draws each one, as Blender's dark theme does, into Resources/ToolIcons.

    python3 scripts/tool-icons.py [/Applications/Blender.app]
"""
import glob
import os
import sys

import numpy as np
from PIL import Image

SIDE = 96          # pixels a picture
OVER = 4           # samples a pixel, each way


def draw(path):
    data = open(path, 'rb').read()
    if data[:3] != b'VCO':
        raise ValueError(path + ' is not a toolbar picture')
    body = np.frombuffer(data[8:], dtype=np.uint8)
    count = len(body) // 18
    corners = body[:count * 6].reshape(count, 3, 2).astype(np.float64)
    colours = body[count * 6:count * 18].reshape(count, 3, 4).astype(np.float64) / 255.0
    side = SIDE * OVER
    corners = corners / 255.0 * side
    corners[:, :, 1] = side - corners[:, :, 1]          # Blender's y runs up
    canvas = np.zeros((side, side, 4))                  # premultiplied
    ys, xs = np.mgrid[0:side, 0:side] + 0.5
    for tri, col in zip(corners, colours):
        (x0, y0), (x1, y1), (x2, y2) = tri
        area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
        if abs(area) < 1e-9:
            continue
        lo_x, hi_x = int(max(0, np.floor(tri[:, 0].min()))), int(min(side, np.ceil(tri[:, 0].max())))
        lo_y, hi_y = int(max(0, np.floor(tri[:, 1].min()))), int(min(side, np.ceil(tri[:, 1].max())))
        if lo_x >= hi_x or lo_y >= hi_y:
            continue
        px, py = xs[lo_y:hi_y, lo_x:hi_x], ys[lo_y:hi_y, lo_x:hi_x]
        w1 = ((px - x0) * (y2 - y0) - (x2 - x0) * (py - y0)) / area
        w2 = ((x1 - x0) * (py - y0) - (px - x0) * (y1 - y0)) / area
        w0 = 1.0 - w1 - w2
        inside = (w0 >= 0) & (w1 >= 0) & (w2 >= 0)
        rgba = w0[..., None] * col[0] + w1[..., None] * col[1] + w2[..., None] * col[2]
        alpha = np.where(inside, rgba[..., 3], 0.0)[..., None]
        patch = canvas[lo_y:hi_y, lo_x:hi_x]
        patch[..., :3] = rgba[..., :3] * alpha + patch[..., :3] * (1 - alpha)
        patch[..., 3:] = alpha + patch[..., 3:] * (1 - alpha)
    small = canvas.reshape(SIDE, OVER, SIDE, OVER, 4).mean(axis=(1, 3))
    alpha = small[..., 3:]
    rgb = np.divide(small[..., :3], alpha, out=np.zeros_like(small[..., :3]), where=alpha > 1e-6)
    out = np.concatenate([rgb, alpha], axis=2)
    return Image.fromarray((out * 255 + 0.5).clip(0, 255).astype(np.uint8), 'RGBA')


def main():
    app = sys.argv[1] if len(sys.argv) > 1 else '/Applications/Blender.app'
    found = sorted(glob.glob(os.path.join(app, 'Contents/Resources/*/datafiles/icons/*.dat')))
    if not found:
        sys.exit('no toolbar pictures under ' + app)
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = os.path.join(here, 'Resources', 'ToolIcons')
    os.makedirs(out, exist_ok=True)
    for path in found:
        name = os.path.basename(path)[:-4]
        if name == 'none':
            continue
        draw(path).save(os.path.join(out, name + '.png'), optimize=True)
    print(len(found) - 1, 'pictures in', out)


if __name__ == '__main__':
    main()
