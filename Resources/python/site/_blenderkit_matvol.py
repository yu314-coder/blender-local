"""Material Preview's pattern: what feeds a Base Color, worked out over the
object's Generated coordinates as a small grid of colours the 3D View samples.

Blender's Material Preview runs the node tree per pixel. The 3D View here
shades a material with one colour, so a Noise Texture into a Color Ramp reads
as a flat tone. This module evaluates the chain into Base Color with numpy,
node by node as Cycles does (`svm_noise.h`, `BLI_noise.cc`,
`BKE_colorband_evaluate`), at the centres of an N×N×N grid over the texture
space, and hands the grid over. A chain with a node it does not know raises
`Unsupported`, and the flat colour stays.

Measured against a Cycles bake of the same chain to a mesh's vertices
(`tests/nodes/blender/verify.py`).
"""

import hashlib
import math

import bpy

try:
    import numpy as np
except Exception:  # pragma: no cover - the embedded Python carries numpy
    np = None

try:
    import _blenderkit_paint as _native
except Exception:
    _native = None

# The grid's side. 64 holds a Noise Texture of Scale 5, Detail 2 to within a
# texel or two of its finest octave.
N = 64

# What a grid's image is named by when it is handed over.
MARK = '⟨vol⟩'

F = None if np is None else np.float32


class Unsupported(Exception):
    """A node, an option or a link this module does not evaluate."""


# ---------------------------------------------------------------------------
# Blender's noise (BLI_noise.cc; Cycles' svm_noise.h is the same arithmetic)

def _rot(x, k):
    return (x << np.uint32(k)) | (x >> np.uint32(32 - k))


def _final(a, b, c):
    c = c ^ b; c = c - _rot(b, 14)
    a = a ^ c; a = a - _rot(c, 11)
    b = b ^ a; b = b - _rot(a, 25)
    c = c ^ b; c = c - _rot(b, 16)
    a = a ^ c; a = a - _rot(c, 4)
    b = b ^ a; b = b - _rot(a, 14)
    c = c ^ b; c = c - _rot(b, 24)
    return c


def _hash3(x, y, z):
    start = np.uint32((0xdeadbeef + (3 << 2) + 13) & 0xFFFFFFFF)
    return _final(start + x, start + y, start + z)


def _hash2(x, y):
    start = np.uint32((0xdeadbeef + (2 << 2) + 13) & 0xFFFFFFFF)
    return _final(start + x, start + y, start + np.uint32(0))


def _float_bits(value):
    return np.array([value], dtype=np.float32).view(np.uint32)


def _offset3(seed):
    """`random_float3_offset`."""
    out = []
    with np.errstate(over='ignore'):
        for k in (0.0, 1.0, 2.0):
            h = _hash2(_float_bits(seed), _float_bits(k))[0]
            out.append(100.0 + float(h) / float(0xFFFFFFFF) * 100.0)
    return np.array(out, dtype=np.float32)


def _grad(h, x, y, z):
    h = h & np.uint32(15)
    u = np.where(h < 8, x, y)
    vt = np.where((h == 12) | (h == 14), x, z)
    v = np.where(h < 4, y, vt)
    return np.where((h & np.uint32(1)) != 0, -u, u) + np.where((h & np.uint32(2)) != 0, -v, v)


def perlin_signed(p):
    """`perlin_signed(float3)` for an (M, 3) float32 array."""
    p = np.fmod(p, F(100000.0))
    floor = np.floor(p)
    f = (p - floor).astype(np.float32)
    cell = floor.astype(np.int64).astype(np.int32).view(np.uint32)
    X, Y, Z = cell[:, 0], cell[:, 1], cell[:, 2]
    fx, fy, fz = f[:, 0], f[:, 1], f[:, 2]
    fade = f * f * f * (f * (f * F(6.0) - F(15.0)) + F(10.0))
    u, v, w = fade[:, 0], fade[:, 1], fade[:, 2]
    one = np.uint32(1)
    with np.errstate(over='ignore'):
        X1, Y1, Z1 = X + one, Y + one, Z + one
        v0 = _grad(_hash3(X, Y, Z), fx, fy, fz)
        v1 = _grad(_hash3(X1, Y, Z), fx - 1, fy, fz)
        v2 = _grad(_hash3(X, Y1, Z), fx, fy - 1, fz)
        v3 = _grad(_hash3(X1, Y1, Z), fx - 1, fy - 1, fz)
        v4 = _grad(_hash3(X, Y, Z1), fx, fy, fz - 1)
        v5 = _grad(_hash3(X1, Y, Z1), fx - 1, fy, fz - 1)
        v6 = _grad(_hash3(X, Y1, Z1), fx, fy - 1, fz - 1)
        v7 = _grad(_hash3(X1, Y1, Z1), fx - 1, fy - 1, fz - 1)
    u1, w1, t1 = 1 - u, 1 - v, 1 - w
    r = t1 * (w1 * (v0 * u1 + v1 * u) + v * (v2 * u1 + v3 * u)) \
        + w * (w1 * (v4 * u1 + v5 * u) + v * (v6 * u1 + v7 * u))
    return (r * F(0.9820)).astype(np.float32)


def perlin_fbm(p, detail, roughness, lacunarity, normalize):
    """`perlin_fbm`."""
    fscale, amp, maxamp = 1.0, 1.0, 0.0
    total = np.zeros(len(p), dtype=np.float32)
    for _ in range(int(detail) + 1):
        total = total + perlin_signed(p * F(fscale)) * F(amp)
        maxamp += amp
        amp *= roughness
        fscale *= lacunarity
    rmd = detail - math.floor(detail)
    if rmd != 0.0:
        more = total + perlin_signed(p * F(fscale)) * F(amp)
        if normalize:
            a = F(0.5) * total / F(maxamp) + F(0.5)
            b = F(0.5) * more / F(maxamp + amp) + F(0.5)
        else:
            a, b = total, more
        return (a * F(1.0 - rmd) + b * F(rmd)).astype(np.float32)
    return (F(0.5) * total / F(maxamp) + F(0.5)).astype(np.float32) if normalize else total


def perlin_multi_fractal(p, detail, roughness, lacunarity):
    value = np.ones(len(p), dtype=np.float32)
    pwr = 1.0
    for _ in range(int(detail) + 1):
        value = value * (F(pwr) * perlin_signed(p) + F(1.0))
        pwr *= roughness
        p = p * F(lacunarity)
    rmd = detail - math.floor(detail)
    if rmd != 0.0:
        value = value * (F(rmd * pwr) * perlin_signed(p) + F(1.0))
    return value.astype(np.float32)


def perlin_hetero_terrain(p, detail, roughness, lacunarity, offset):
    pwr = roughness
    value = F(offset) + perlin_signed(p)
    p = p * F(lacunarity)
    for _ in range(1, int(detail) + 1):
        value = value + (perlin_signed(p) + F(offset)) * F(pwr) * value
        pwr *= roughness
        p = p * F(lacunarity)
    rmd = detail - math.floor(detail)
    if rmd != 0.0:
        value = value + F(rmd) * (perlin_signed(p) + F(offset)) * F(pwr) * value
    return value.astype(np.float32)


def perlin_hybrid_multi_fractal(p, detail, roughness, lacunarity, offset, gain):
    pwr = 1.0
    value = np.zeros(len(p), dtype=np.float32)
    weight = np.ones(len(p), dtype=np.float32)
    live = np.ones(len(p), dtype=bool)
    for _ in range(int(detail) + 1):
        # The loop ends, a point at a time, where its weight has run out.
        live = live & (weight > F(0.001))
        capped = np.minimum(weight, F(1.0))
        signal = (perlin_signed(p) + F(offset)) * F(pwr)
        pwr *= roughness
        value = np.where(live, value + capped * signal, value)
        weight = np.where(live, capped * F(gain) * signal, weight)
        p = p * F(lacunarity)
    rmd = detail - math.floor(detail)
    if rmd != 0.0:
        more = weight > F(0.001)
        signal = (perlin_signed(p) + F(offset)) * F(pwr)
        value = np.where(more, value + F(rmd) * np.minimum(weight, F(1.0)) * signal, value)
    return value.astype(np.float32)


def perlin_ridged_multi_fractal(p, detail, roughness, lacunarity, offset, gain):
    pwr = roughness
    signal = F(offset) - np.abs(perlin_signed(p))
    signal = signal * signal
    value = signal
    for _ in range(1, int(detail) + 1):
        p = p * F(lacunarity)
        weight = np.clip(signal * F(gain), 0, 1)
        signal = F(offset) - np.abs(perlin_signed(p))
        signal = signal * signal * weight
        value = value + signal * F(pwr)
        pwr *= roughness
    return value.astype(np.float32)


def _pcg3(cell):
    """`hash_int3_to_float3` for an (M, 3) int32 array: three numbers in 0…1
    per cell."""
    with np.errstate(over='ignore'):
        v = cell.astype(np.int32) * np.int32(1664525) + np.int32(1013904223)
        x, y, z = v[:, 0].copy(), v[:, 1].copy(), v[:, 2].copy()
        x += y * z; y += z * x; z += x * y
        x ^= x >> 16; y ^= y >> 16; z ^= z >> 16
        x += y * z; y += z * x; z += x * y
    scale = F(1.0) / F(0x7fffffff)
    return np.stack([(x & 0x7fffffff).astype(np.float32) * scale, (y & 0x7fffffff).astype(np.float32) * scale,
                     (z & 0x7fffffff).astype(np.float32) * scale], axis=1)


def voronoi_f1(p, randomness, metric):
    """`voronoi_f1(float3)`: the distance to the nearest point, its cell's
    colour and its position."""
    floor = np.floor(p)
    local = (p - floor).astype(np.float32)
    cell = floor.astype(np.int64).astype(np.int32)
    best = np.full(len(p), np.inf, dtype=np.float32)
    target = np.zeros((len(p), 3), dtype=np.float32)
    chosen = np.zeros((len(p), 3), dtype=np.int32)
    for k in (-1, 0, 1):
        for j in (-1, 0, 1):
            for i in (-1, 0, 1):
                offset = np.array([i, j, k], dtype=np.int32)
                with np.errstate(over='ignore'):
                    point = offset.astype(np.float32) + _pcg3(cell + offset) * F(randomness)
                d = point - local
                if metric == 'EUCLIDEAN':
                    bound = (d * d).sum(axis=1)
                elif metric == 'MANHATTAN':
                    bound = np.abs(d).sum(axis=1)
                else:
                    bound = np.abs(d).max(axis=1)
                nearer = bound < best
                best = np.where(nearer, bound, best)
                target = np.where(nearer[:, None], point, target)
                chosen = np.where(nearer[:, None], offset, chosen)
    distance = np.sqrt(best) if metric == 'EUCLIDEAN' else best
    with np.errstate(over='ignore'):
        colour = _pcg3(cell + chosen)
    return distance.astype(np.float32), colour, (target + floor).astype(np.float32)


def _points_of(cell, offset, randomness):
    with np.errstate(over='ignore'):
        return offset.astype(np.float32) + _pcg3(cell + offset) * F(randomness)


def _distance(d, metric, exponent):
    """`voronoi_distance` of difference vectors (M, 3)."""
    if metric == 'EUCLIDEAN':
        return np.sqrt((d * d).sum(axis=1))
    if metric == 'MANHATTAN':
        return np.abs(d).sum(axis=1)
    if metric == 'CHEBYCHEV':
        return np.abs(d).max(axis=1)
    with np.errstate(all='ignore'):
        return np.power(np.power(np.abs(d), F(exponent)).sum(axis=1), F(1.0 / exponent) if exponent else F(0))


def _cells(p):
    floor = np.floor(p).astype(np.float32)
    return floor, (p - floor).astype(np.float32), floor.astype(np.int64).astype(np.int32)


def _offsets(reach):
    span = range(-reach, reach + 1)
    return [np.array([i, j, k], dtype=np.int32) for k in span for j in span for i in span]


def voronoi_any_f1(p, randomness, metric, exponent):
    """`voronoi_f1` under any metric."""
    if metric != 'MINKOWSKI':
        return voronoi_f1(p, randomness, metric)
    floor, local, cell = _cells(p)
    best = np.full(len(p), np.inf, dtype=np.float32)
    target = np.zeros((len(p), 3), dtype=np.float32)
    chosen = np.zeros((len(p), 3), dtype=np.int32)
    for offset in _offsets(1):
        point = _points_of(cell, offset, randomness)
        d = _distance(point - local, metric, exponent)
        nearer = d < best
        best = np.where(nearer, d, best)
        target = np.where(nearer[:, None], point, target)
        chosen = np.where(nearer[:, None], offset, chosen)
    with np.errstate(over='ignore'):
        colour = _pcg3(cell + chosen)
    return best.astype(np.float32), colour, (target + floor).astype(np.float32)


def voronoi_f2(p, randomness, metric, exponent):
    """`voronoi_f2(float3)`: the second nearest point."""
    floor, local, cell = _cells(p)
    count = len(p)
    d1 = np.full(count, np.inf, dtype=np.float32)
    d2 = np.full(count, np.inf, dtype=np.float32)
    o1 = np.zeros((count, 3), dtype=np.int32); o2 = np.zeros((count, 3), dtype=np.int32)
    p1 = np.zeros((count, 3), dtype=np.float32); p2 = np.zeros((count, 3), dtype=np.float32)
    for offset in _offsets(1):
        point = _points_of(cell, offset, randomness)
        d = _distance(point - local, metric, exponent).astype(np.float32)
        first = d < d1
        second = ~first & (d < d2)
        d2 = np.where(first, d1, np.where(second, d, d2))
        o2 = np.where(first[:, None], o1, np.where(second[:, None], offset, o2))
        p2 = np.where(first[:, None], p1, np.where(second[:, None], point, p2))
        d1 = np.where(first, d, d1)
        o1 = np.where(first[:, None], offset, o1)
        p1 = np.where(first[:, None], point, p1)
    with np.errstate(over='ignore'):
        colour = _pcg3(cell + o2)
    return d2, colour, (p2 + floor).astype(np.float32)


def voronoi_smooth_f1(p, randomness, metric, exponent, smoothness):
    """`voronoi_smooth_f1(float3)`."""
    floor, local, cell = _cells(p)
    count = len(p)
    distance = np.zeros(count, dtype=np.float32)
    colour = np.zeros((count, 3), dtype=np.float32)
    position = np.zeros((count, 3), dtype=np.float32)
    smoothness = F(smoothness)
    first = True
    for offset in _offsets(2):
        point = _points_of(cell, offset, randomness)
        d = _distance(point - local, metric, exponent).astype(np.float32)
        if first:
            h = np.ones(count, dtype=np.float32)
            first = False
        else:
            x = np.clip(F(0.5) + F(0.5) * (distance - d) / smoothness, 0, 1)
            h = (x * x * (3 - 2 * x)).astype(np.float32)
        correction = smoothness * h * (1 - h)
        distance = distance + (d - distance) * h - correction
        correction = (correction / (F(1.0) + F(3.0) * smoothness))[:, None]
        with np.errstate(over='ignore'):
            tint = _pcg3(cell + offset)
        colour = colour + (tint - colour) * h[:, None] - correction
        position = position + (point - position) * h[:, None] - correction
    return distance.astype(np.float32), colour.astype(np.float32), (floor + position).astype(np.float32)


def voronoi_distance_to_edge(p, randomness):
    """`voronoi_distance_to_edge(float3)`."""
    floor, local, cell = _cells(p)
    count = len(p)
    best = np.full(count, np.inf, dtype=np.float32)
    closest = np.zeros((count, 3), dtype=np.float32)
    vectors = []
    for offset in _offsets(1):
        v = _points_of(cell, offset, randomness) - local
        vectors.append(v)
        d = (v * v).sum(axis=1)
        nearer = d < best
        best = np.where(nearer, d, best)
        closest = np.where(nearer[:, None], v, closest)
    edge = np.full(count, np.inf, dtype=np.float32)
    for v in vectors:
        across = v - closest
        length = (across * across).sum(axis=1)
        far = length > F(0.0001)
        unit = across / np.sqrt(np.where(far, length, F(1.0)))[:, None]
        d = (((closest + v) / F(2.0)) * unit).sum(axis=1)
        edge = np.where(far, np.minimum(edge, d), edge)
    return edge.astype(np.float32)


def voronoi_n_sphere_radius(p, randomness):
    """`voronoi_n_sphere_radius(float3)`."""
    floor, local, cell = _cells(p)
    count = len(p)
    best = np.full(count, np.inf, dtype=np.float32)
    closest = np.zeros((count, 3), dtype=np.float32)
    chosen = np.zeros((count, 3), dtype=np.int32)
    for offset in _offsets(1):
        point = _points_of(cell, offset, randomness)
        d = ((point - local) ** 2).sum(axis=1)
        nearer = d < best
        best = np.where(nearer, d, best)
        closest = np.where(nearer[:, None], point, closest)
        chosen = np.where(nearer[:, None], offset, chosen)
    best = np.full(count, np.inf, dtype=np.float32)
    other = np.zeros((count, 3), dtype=np.float32)
    for offset in _offsets(1):
        if not offset.any():
            continue
        shifted = chosen + offset
        with np.errstate(over='ignore'):
            point = shifted.astype(np.float32) + _pcg3(cell + shifted) * F(randomness)
        d = ((closest - point) ** 2).sum(axis=1)
        nearer = d < best
        best = np.where(nearer, d, best)
        other = np.where(nearer[:, None], point, other)
    return (np.sqrt(((other - closest) ** 2).sum(axis=1)) / F(2.0)).astype(np.float32)


def _lerp(a, b, t):
    return a + (b - a) * F(t)


def fractal_voronoi(p, feature, randomness, metric, exponent, smoothness, detail, roughness, lacunarity,
                    normalize, max_distance):
    """`fractal_voronoi_x_fx<float3>` before its division of the position by
    the node's Scale: (distance, colour, position)."""
    def octave(at):
        if feature == 'F2':
            return voronoi_f2(at, randomness, metric, exponent)
        if feature == 'SMOOTH_F1' and smoothness != 0.0:
            return voronoi_smooth_f1(at, randomness, metric, exponent, smoothness)
        return voronoi_any_f1(at, randomness, metric, exponent)
    if detail == 0.0 or roughness == 0.0:
        distance, colour, position = octave(p)
        top = 1.0
    else:
        amplitude, top, scale = 1.0, 0.0, 1.0
        distance = np.zeros(len(p), dtype=np.float32)
        colour = np.zeros((len(p), 3), dtype=np.float32)
        position = np.zeros((len(p), 3), dtype=np.float32)
        for i in range(int(math.ceil(detail)) + 1):
            d, c, q = octave((p * F(scale)).astype(np.float32))
            if i <= detail:
                top += amplitude
                distance = distance + d * F(amplitude)
                colour = colour + c * F(amplitude)
                position = _lerp(position, q / F(scale), amplitude)
                scale *= lacunarity
                amplitude *= roughness
            else:
                rest = detail - math.floor(detail)
                if rest != 0.0:
                    top = top + (amplitude) * rest
                    distance = _lerp(distance, distance + d * F(amplitude), rest)
                    colour = _lerp(colour, colour + c * F(amplitude), rest)
                    position = _lerp(position, _lerp(position, q / F(scale), amplitude), rest)
    if normalize:
        distance = distance / F(top * max_distance)
        colour = colour / F(top)
    return distance.astype(np.float32), colour.astype(np.float32), position.astype(np.float32)


def fractal_voronoi_edge(p, randomness, detail, roughness, lacunarity, normalize, max_distance):
    """`fractal_voronoi_distance_to_edge<float3>`."""
    if detail == 0.0 or roughness == 0.0:
        distance, top = voronoi_distance_to_edge(p, randomness), max_distance
    else:
        amplitude, top, scale = 1.0, max_distance, 1.0
        distance = np.full(len(p), 8.0, dtype=np.float32)
        for i in range(int(math.ceil(detail)) + 1):
            d = voronoi_distance_to_edge((p * F(scale)).astype(np.float32), randomness) / F(scale)
            if i <= detail:
                top = top + (max_distance / scale - top) * amplitude
                distance = _lerp(distance, np.minimum(distance, d), amplitude)
                scale *= lacunarity
                amplitude *= roughness
            else:
                rest = detail - math.floor(detail)
                if rest != 0.0:
                    top = top + ((top + (max_distance / scale - top) * amplitude) - top) * rest
                    blended = _lerp(distance, np.minimum(distance, d), amplitude)
                    distance = _lerp(distance, np.minimum(distance, blended), rest)
    if normalize:
        distance = distance / F(top)
    return distance.astype(np.float32)


def brick(p, mortar_size, mortar_smooth, bias, brick_width, row_height, offset_amount, offset_frequency,
          squash_amount, squash_frequency):
    """Cycles' `svm_brick`: (tint, mortar) at each point."""
    with np.errstate(all='ignore'):
        row = np.floor(p[:, 1] / F(row_height)).astype(np.int64).astype(np.int32)
        width = np.full(len(p), brick_width, dtype=np.float32)
        offset = np.zeros(len(p), dtype=np.float32)
        if offset_frequency and squash_frequency:
            width = np.where(np.fmod(row, squash_frequency) != 0, width, width * F(squash_amount)).astype(np.float32)
            offset = np.where(np.fmod(row, offset_frequency) != 0, F(0.0), width * F(offset_amount)).astype(np.float32)
        number = np.floor((p[:, 0] + offset) / width).astype(np.int64).astype(np.int32)
        x = (p[:, 0] + offset) - width * number.astype(np.float32)
        y = p[:, 1] - F(row_height) * row.astype(np.float32)
        n = ((row.astype(np.int64) << 16) + (number.astype(np.int64) & 0xFFFF)).astype(np.uint32)
        n = (n + np.uint32(1013)) & np.uint32(0x7fffffff)
        n = (n >> np.uint32(13)) ^ n
        nn = (n * (n * n * np.uint32(60493) + np.uint32(19990303)) + np.uint32(1376312589)) & np.uint32(0x7fffffff)
        tint = np.clip(F(0.5) * (nn.astype(np.float32) / F(1073741824.0)) + F(bias), 0, 1)
        nearest = np.minimum(np.minimum(x, y), np.minimum(width - x, F(row_height) - y))
        if mortar_smooth == 0.0:
            mortar = np.where(nearest >= F(mortar_size), F(0.0), F(1.0))
        else:
            t = np.clip((1 - nearest / F(mortar_size)) / F(mortar_smooth), 0, 1)
            mortar = np.where(nearest >= F(mortar_size), F(0.0), t * t * (3 - 2 * t))
    return tint.astype(np.float32), mortar.astype(np.float32)


# ---------------------------------------------------------------------------
# Values: a scalar is an (M,) or (1,) array, a colour or vector (M, 3) or (1, 3)

def _scalar(value):
    return np.array([value], dtype=np.float32)


def _triple(value):
    return np.array([list(value)[:3]], dtype=np.float32)


def _is_triple(value):
    return value.ndim == 2


def _to_scalar(value, source_type):
    if not _is_triple(value):
        return value
    if source_type == 'RGBA':
        return (value[:, 0] * F(0.2126) + value[:, 1] * F(0.7152) + value[:, 2] * F(0.0722)).astype(np.float32)
    return ((value[:, 0] + value[:, 1] + value[:, 2]) / F(3.0)).astype(np.float32)


def _to_triple(value):
    if _is_triple(value):
        return value
    return np.stack([value, value, value], axis=1)


def _mix(a, b, t):
    if _is_triple(a) or _is_triple(b):
        a, b = _to_triple(a), _to_triple(b)
        if not _is_triple(t):
            t = t[:, None]
    return a * (1 - t) + b * t


def _by_id(node, identifier):
    """An input by its identifier: a Mix node's inputs share their names."""
    for socket in node.inputs:
        if socket.identifier == identifier:
            return socket
    raise Unsupported(node.bl_idname + ' has no input ' + identifier)


_TEXTURES = ('ShaderNodeTexNoise', 'ShaderNodeTexChecker', 'ShaderNodeTexGradient', 'ShaderNodeTexWave',
             'ShaderNodeTexMagic', 'ShaderNodeTexVoronoi', 'ShaderNodeTexBrick')


class Evaluator:
    def __init__(self, points, object_points=None):
        self.points = points.astype(np.float32)
        # The same places in the object's own space, where they are known.
        self.object_points = None if object_points is None else object_points.astype(np.float32)
        self.cache = {}

    # -- sockets

    def input(self, socket, want):
        """An input's value: `want` is 'f' for a number, 'c' for a triple."""
        if socket.is_linked and socket.links:
            link = socket.links[0]
            if link.is_muted or not link.is_valid:
                raise Unsupported('a muted or invalid link')
            source = link.from_socket
            value = self.output(link.from_node, source)
            return _to_scalar(value, source.type) if want == 'f' else _to_triple(value)
        if socket.type == 'VECTOR' and socket.node.bl_idname in _TEXTURES:
            # A texture's unlinked Vector is the Generated coordinate.
            return self.points
        default = getattr(socket, 'default_value', None)
        if default is None:
            raise Unsupported('an input with no value')
        if isinstance(default, (int, float)):
            value = _scalar(float(default))
            return value if want == 'f' else _to_triple(value)
        value = _triple(default)
        return _to_scalar(value, socket.type) if want == 'f' else value

    def constant(self, socket):
        """A number that has to be the same everywhere (a Scale, a Detail)."""
        if socket.is_linked:
            raise Unsupported(socket.name + ' is linked')
        return float(socket.default_value)

    def output(self, node, socket):
        key = (node.as_pointer(), socket.identifier)
        if key not in self.cache:
            if node.mute:
                raise Unsupported('a muted node')
            handler = getattr(self, '_' + node.bl_idname, None)
            if handler is None:
                raise Unsupported(node.bl_idname)
            self.cache[key] = handler(node, socket)
        return self.cache[key]

    # -- nodes

    def _NodeReroute(self, node, socket):
        source = node.inputs[0]
        if not source.is_linked:
            raise Unsupported('a reroute with nothing in it')
        link = source.links[0]
        return self.output(link.from_node, link.from_socket)

    def _ShaderNodeTexCoord(self, node, socket):
        if node.object is not None or node.from_instancer:
            raise Unsupported('Texture Coordinate of another object')
        if socket.identifier == 'Generated':
            return self.points
        if socket.identifier == 'Object' and self.object_points is not None:
            return self.object_points
        raise Unsupported('Texture Coordinate ' + socket.identifier)

    def _ShaderNodeRGB(self, node, socket):
        return _triple(node.outputs[0].default_value)

    def _ShaderNodeValue(self, node, socket):
        return _scalar(node.outputs[0].default_value)

    def _ShaderNodeMapping(self, node, socket):
        from mathutils import Euler
        v = self.input(node.inputs['Vector'], 'c')
        for name in ('Location', 'Rotation', 'Scale'):
            if node.inputs[name].is_linked:
                raise Unsupported('Mapping with ' + name + ' linked')
        loc = np.array(node.inputs['Location'].default_value, dtype=np.float32)
        scale = np.array(node.inputs['Scale'].default_value, dtype=np.float32)
        rot = np.array(Euler(node.inputs['Rotation'].default_value, 'XYZ').to_matrix(), dtype=np.float32)
        kind = node.vector_type
        if kind == 'POINT':
            return ((v * scale) @ rot.T + loc).astype(np.float32)
        if kind == 'TEXTURE':
            safe = np.where(scale == 0, F(1.0), scale)
            return (((v - loc) @ rot) / safe).astype(np.float32)
        if kind == 'VECTOR':
            return ((v * scale) @ rot.T).astype(np.float32)
        raise Unsupported('Mapping ' + kind)

    def _ShaderNodeTexNoise(self, node, socket):
        if node.noise_dimensions != '3D':
            raise Unsupported('Noise Texture ' + node.noise_dimensions)
        kind = node.noise_type
        p = _to_triple(self.input(node.inputs['Vector'], 'c')) * F(self.constant(node.inputs['Scale']))
        p = np.broadcast_to(p, (len(self.points), 3)).astype(np.float32) if len(p) == 1 else p
        detail = min(max(self.constant(node.inputs['Detail']), 0.0), 15.0)
        roughness = max(self.constant(node.inputs['Roughness']), 0.0)
        lacunarity = self.constant(node.inputs['Lacunarity'])
        distortion = self.constant(node.inputs['Distortion'])
        if distortion != 0.0:
            warp = [perlin_signed(p + _offset3(k)) * F(distortion) for k in (0.0, 1.0, 2.0)]
            p = (p + np.stack(warp, axis=1)).astype(np.float32)
        normalize = bool(node.normalize)
        offset = self.constant(node.inputs['Offset']) if kind not in ('FBM', 'MULTIFRACTAL') else 0.0
        gain = self.constant(node.inputs['Gain']) if kind in ('HYBRID_MULTIFRACTAL', 'RIDGED_MULTIFRACTAL') else 0.0

        def fbm(at):
            if kind == 'FBM':
                return perlin_fbm(at, detail, roughness, lacunarity, normalize)
            if kind == 'MULTIFRACTAL':
                return perlin_multi_fractal(at, detail, roughness, lacunarity)
            if kind == 'HETERO_TERRAIN':
                return perlin_hetero_terrain(at, detail, roughness, lacunarity, offset)
            if kind == 'HYBRID_MULTIFRACTAL':
                return perlin_hybrid_multi_fractal(at, detail, roughness, lacunarity, offset, gain)
            if kind == 'RIDGED_MULTIFRACTAL':
                return perlin_ridged_multi_fractal(at, detail, roughness, lacunarity, offset, gain)
            raise Unsupported('Noise Texture ' + kind)

        factor_key = (node.as_pointer(), '\x00factor')
        if factor_key not in self.cache:
            self.cache[factor_key] = fbm(p)
        if socket.identifier != 'Color':
            return self.cache[factor_key]
        return np.stack([self.cache[factor_key], fbm(p + _offset3(3.0)), fbm(p + _offset3(4.0))], axis=1)

    def _full(self, value):
        """A triple for every point, where it may be one for them all."""
        return np.broadcast_to(value, (len(self.points), 3)).astype(np.float32) if len(value) == 1 else value

    def _ShaderNodeTexWave(self, node, socket):
        p = self._full(_to_triple(self.input(node.inputs['Vector'], 'c')) * F(self.constant(node.inputs['Scale'])))
        p = (p + F(0.000001)) * F(0.999999)
        if node.wave_type == 'BANDS':
            direction = node.bands_direction
            if direction == 'DIAGONAL':
                n = (p[:, 0] + p[:, 1] + p[:, 2]) * F(10.0)
            else:
                n = p[:, 'XYZ'.index(direction)] * F(20.0)
        else:
            direction = node.rings_direction
            rp = p.copy()
            if direction != 'SPHERICAL':
                rp[:, 'XYZ'.index(direction)] = 0
            n = np.sqrt((rp * rp).sum(axis=1)) * F(20.0)
        n = n + F(self.constant(node.inputs['Phase Offset']))
        distortion = self.constant(node.inputs['Distortion'])
        if distortion != 0.0:
            detail = self.constant(node.inputs['Detail'])
            fbm = perlin_fbm(p * F(self.constant(node.inputs['Detail Scale'])), detail,
                             self.constant(node.inputs['Detail Roughness']), 2.0, True)
            n = n + F(distortion) * (fbm * F(2.0) - F(1.0))
        profile = node.wave_profile
        if profile == 'SIN':
            f = F(0.5) + F(0.5) * np.sin(n - F(math.pi / 2))
        else:
            n = n / F(2 * math.pi)
            f = n - np.floor(n) if profile == 'SAW' else np.abs(n - np.floor(n + F(0.5))) * F(2.0)
        f = f.astype(np.float32)
        return f if socket.identifier != 'Color' else _to_triple(f)

    def _ShaderNodeTexMagic(self, node, socket):
        p = self._full(_to_triple(self.input(node.inputs['Vector'], 'c')))
        scale = self.constant(node.inputs['Scale'])
        distortion = self.constant(node.inputs['Distortion'])
        q = np.fmod(p * F(scale), F(2 * math.pi))
        px, py, pz = q[:, 0], q[:, 1], q[:, 2]
        x = np.sin((px + py + pz) * F(5.0))
        y = np.cos((-px + py - pz) * F(5.0))
        z = -np.cos((-px - py + pz) * F(5.0))
        n = int(node.turbulence_depth)
        d = F(distortion)
        if n > 0:
            x = x * d; y = y * d; z = z * d
            y = -np.cos(x - y + z) * d
        if n > 1:
            x = np.cos(x - y - z) * d
        if n > 2:
            z = np.sin(-x - y - z) * d
        if n > 3:
            x = -np.cos(-x + y - z) * d
        if n > 4:
            y = -np.sin(-x + y + z) * d
        if n > 5:
            y = -np.cos(-x + y + z) * d
        if n > 6:
            x = np.cos(x + y + z) * d
        if n > 7:
            z = np.sin(x + y - z) * d
        if n > 8:
            x = -np.cos(-x - y + z) * d
        if n > 9:
            y = -np.sin(x - y + z) * d
        if distortion != 0.0:
            x = x / (2 * d); y = y / (2 * d); z = z / (2 * d)
        colour = np.stack([F(0.5) - x, F(0.5) - y, F(0.5) - z], axis=1).astype(np.float32)
        return colour if socket.identifier == 'Color' else _to_scalar(colour, 'VECTOR')

    def _ShaderNodeTexVoronoi(self, node, socket):
        if node.voronoi_dimensions != '3D':
            raise Unsupported('Voronoi Texture ' + node.voronoi_dimensions)
        feature, metric = node.feature, node.distance
        scale = self.constant(node.inputs['Scale'])
        randomness = min(max(self.constant(node.inputs['Randomness']), 0.0), 1.0)
        held = (node.as_pointer(), '\x00cells')
        if held not in self.cache:
            p = self._full(_to_triple(self.input(node.inputs['Vector'], 'c')) * F(scale))
            if feature == 'N_SPHERE_RADIUS':
                self.cache[held] = (voronoi_n_sphere_radius(p, randomness), None, None)
            else:
                detail = min(max(self.constant(node.inputs['Detail']), 0.0), 15.0)
                roughness = min(max(self.constant(node.inputs['Roughness']), 0.0), 1.0)
                lacunarity = self.constant(node.inputs['Lacunarity'])
                reach = 0.5 + 0.5 * randomness
                if feature == 'DISTANCE_TO_EDGE':
                    self.cache[held] = (fractal_voronoi_edge(p, randomness, detail, roughness, lacunarity,
                                                             node.normalize, reach), None, None)
                else:
                    exponent = self.constant(node.inputs['Exponent']) if 'Exponent' in node.inputs else 1.0
                    smoothness = (min(max(self.constant(node.inputs['Smoothness']) / 2.0, 0.0), 0.5)
                                  if 'Smoothness' in node.inputs else 0.0)
                    corner = np.array([[reach, reach, reach]], dtype=np.float32)
                    furthest = float(_distance(corner, metric, exponent)[0]) * (2.0 if feature == 'F2' else 1.0)
                    self.cache[held] = fractal_voronoi(p, feature, randomness, metric, exponent, smoothness, detail,
                                                       roughness, lacunarity, node.normalize, furthest)
        distance, colour, position = self.cache[held]
        if socket.identifier in ('Distance', 'Radius'):
            return distance
        if socket.identifier == 'Color' and colour is not None:
            return colour
        if socket.identifier == 'Position' and position is not None:
            return (position / F(scale)).astype(np.float32) if scale != 0 else position * 0
        raise Unsupported('Voronoi Texture ' + socket.identifier)

    def _ShaderNodeTexBrick(self, node, socket):
        p = self._full(_to_triple(self.input(node.inputs['Vector'], 'c')) * F(self.constant(node.inputs['Scale'])))
        tint, mortar = brick(p, self.constant(node.inputs['Mortar Size']), self.constant(node.inputs['Mortar Smooth']),
                             self.constant(node.inputs['Bias']), self.constant(node.inputs['Brick Width']),
                             self.constant(node.inputs['Row Height']), node.offset, node.offset_frequency,
                             node.squash, node.squash_frequency)
        if socket.identifier != 'Color':
            return mortar
        a = self._full3(self.input(node.inputs['Color1'], 'c'), len(p))
        b = self.input(node.inputs['Color2'], 'c')
        a = np.where((mortar != 1.0)[:, None], a * (1 - tint[:, None]) + b * tint[:, None], a)
        between = self.input(node.inputs['Mortar'], 'c')
        return (a * (1 - mortar[:, None]) + between * mortar[:, None]).astype(np.float32)

    def _full3(self, value, count):
        return np.broadcast_to(value, (count, 3)).astype(np.float32)

    def _ShaderNodeTexChecker(self, node, socket):
        p = _to_triple(self.input(node.inputs['Vector'], 'c')) * F(self.constant(node.inputs['Scale']))
        p = (p + F(0.000001)) * F(0.999999)
        cell = np.abs(np.floor(p).astype(np.int64))
        check = ((cell[:, 0] % 2) == (cell[:, 1] % 2)) == ((cell[:, 2] % 2) != 0)
        if socket.identifier != 'Color':
            return check.astype(np.float32)
        a = self.input(node.inputs['Color1'], 'c')
        b = self.input(node.inputs['Color2'], 'c')
        return np.where(check[:, None], a, b).astype(np.float32)

    def _ShaderNodeTexGradient(self, node, socket):
        p = _to_triple(self.input(node.inputs['Vector'], 'c'))
        x, y, z = p[:, 0], p[:, 1], p[:, 2]
        kind = node.gradient_type
        if kind == 'LINEAR':
            f = x
        elif kind == 'QUADRATIC':
            r = np.maximum(x, 0)
            f = r * r
        elif kind == 'EASING':
            r = np.clip(x, 0, 1)
            t = r * r
            f = 3 * t - 2 * t * r
        elif kind == 'DIAGONAL':
            f = (x + y) * F(0.5)
        elif kind == 'RADIAL':
            f = np.arctan2(y, x) / F(2 * math.pi) + F(0.5)
        else:
            r = np.maximum(1 - np.sqrt(x * x + y * y + z * z), 0)
            f = r * r if kind == 'QUADRATIC_SPHERE' else r
        f = np.clip(f, 0, 1).astype(np.float32)
        return f if socket.identifier != 'Color' else _to_triple(f)

    def _ShaderNodeValToRGB(self, node, socket):
        ramp = node.color_ramp
        t = self.input(node.inputs[0], 'f')
        if ramp.color_mode != 'RGB' or ramp.interpolation not in ('LINEAR', 'EASE', 'CONSTANT'):
            # As Cycles: 256 colours read off the band, and a straight line
            # between neighbours.
            table = np.array([list(ramp.evaluate(i / 255.0)) for i in range(256)], dtype=np.float32)
            at = np.clip(t, 0, 1).astype(np.float32) * F(255.0)
            low = np.clip(at.astype(np.int32), 0, 255)
            part = (at - low.astype(np.float32))[:, None]
            out = table[low]
            if ramp.interpolation != 'CONSTANT':
                out = out * (1 - part) + table[np.minimum(low + 1, 255)] * part
            return out[:, 3].astype(np.float32) if socket.identifier == 'Alpha' else out[:, :3].astype(np.float32)
        stops = sorted(ramp.elements, key=lambda e: e.position)
        pos = np.array([e.position for e in stops], dtype=np.float32)
        col = np.array([list(e.color) for e in stops], dtype=np.float32)
        last = len(stops) - 1
        right = np.clip(np.searchsorted(pos, t, side='right'), 0, last)
        left = np.clip(right - 1, 0, last)
        span = pos[right] - pos[left]
        f = np.where(span > 0, (t - pos[left]) / np.where(span > 0, span, F(1.0)), F(0.0))
        f = np.clip(f, 0, 1)
        # Before the first stop and past the last the band holds their colour.
        f = np.where(t <= pos[0], F(0.0), f)
        left = np.where(t <= pos[0], 0, left)
        if ramp.interpolation == 'EASE':
            f = f * f * (3 - 2 * f)
        elif ramp.interpolation == 'CONSTANT':
            f = np.where(t >= pos[right], F(1.0), F(0.0)) if last else f * 0
        out = col[left] * (1 - f[:, None]) + col[right] * f[:, None]
        if socket.identifier == 'Alpha':
            return out[:, 3].astype(np.float32)
        return out[:, :3].astype(np.float32)

    def _blend(self, kind, a, b, t):
        a, b = _to_triple(a), _to_triple(b)
        t = t[:, None]
        if kind == 'MIX':
            return a * (1 - t) + b * t
        if kind == 'MULTIPLY':
            return a * (1 - t + t * b)
        if kind == 'ADD':
            return a + t * b
        if kind == 'SUBTRACT':
            return a - t * b
        if kind == 'SCREEN':
            return 1 - (1 - t + t * (1 - b)) * (1 - a)
        if kind == 'DARKEN':
            return a * (1 - t) + np.minimum(a, b) * t
        if kind == 'LIGHTEN':
            return a * (1 - t) + np.maximum(a, b) * t
        if kind == 'DIFFERENCE':
            return a * (1 - t) + np.abs(a - b) * t
        if kind == 'EXCLUSION':
            return np.maximum(a * (1 - t) + (a + b - 2 * a * b) * t, 0)
        if kind == 'OVERLAY':
            low = a * (1 - t + 2 * t * b)
            high = 1 - (1 - t + 2 * t * (1 - b)) * (1 - a)
            return np.where(a < 0.5, low, high)
        raise Unsupported('Mix ' + kind)

    def _ShaderNodeMix(self, node, socket):
        kind = node.data_type
        if kind == 'RGBA':
            t = self.input(_by_id(node, 'Factor_Float'), 'f')
            if node.clamp_factor:
                t = np.clip(t, 0, 1)
            out = self._blend(node.blend_type, self.input(_by_id(node, 'A_Color'), 'c'),
                              self.input(_by_id(node, 'B_Color'), 'c'), t)
            return (np.clip(out, 0, 1) if node.clamp_result else out).astype(np.float32)
        if kind == 'FLOAT':
            t = self.input(_by_id(node, 'Factor_Float'), 'f')
            if node.clamp_factor:
                t = np.clip(t, 0, 1)
            return _mix(self.input(_by_id(node, 'A_Float'), 'f'), self.input(_by_id(node, 'B_Float'), 'f'),
                        t).astype(np.float32)
        if kind == 'VECTOR' and node.factor_mode == 'UNIFORM':
            t = self.input(_by_id(node, 'Factor_Float'), 'f')
            if node.clamp_factor:
                t = np.clip(t, 0, 1)
            return _mix(self.input(_by_id(node, 'A_Vector'), 'c'), self.input(_by_id(node, 'B_Vector'), 'c'),
                        t).astype(np.float32)
        raise Unsupported('Mix ' + kind)

    def _ShaderNodeMixRGB(self, node, socket):
        t = np.clip(self.input(node.inputs['Fac'], 'f'), 0, 1)
        out = self._blend(node.blend_type, self.input(node.inputs['Color1'], 'c'),
                          self.input(node.inputs['Color2'], 'c'), t)
        return (np.clip(out, 0, 1) if node.use_clamp else out).astype(np.float32)

    def _ShaderNodeInvert(self, node, socket):
        t = self.input(node.inputs['Fac'], 'f')
        c = self.input(node.inputs['Color'], 'c')
        return (c * (1 - t[:, None]) + (1 - c) * t[:, None]).astype(np.float32)

    def _ShaderNodeRGBToBW(self, node, socket):
        return _to_scalar(self.input(node.inputs[0], 'c'), 'RGBA')

    def _ShaderNodeBrightContrast(self, node, socket):
        c = self.input(node.inputs['Color'], 'c')
        bright = self.input(node.inputs['Bright'], 'f')[:, None]
        contrast = self.input(node.inputs['Contrast'], 'f')[:, None]
        return np.maximum((1 + contrast) * c + (bright - contrast * F(0.5)), 0).astype(np.float32)

    def _ShaderNodeGamma(self, node, socket):
        c = self.input(node.inputs['Color'], 'c')
        gamma = self.input(node.inputs['Gamma'], 'f')[:, None]
        with np.errstate(invalid='ignore'):
            return np.where(c > 0, np.power(np.maximum(c, 0), gamma), c).astype(np.float32)

    def _ShaderNodeSeparateXYZ(self, node, socket):
        v = self.input(node.inputs[0], 'c')
        return v[:, 'XYZ'.index(socket.identifier)].astype(np.float32)

    def _ShaderNodeCombineXYZ(self, node, socket):
        parts = [self.input(node.inputs[k], 'f') for k in range(3)]
        size = max(len(p) for p in parts)
        return np.stack([np.broadcast_to(p, (size,)) for p in parts], axis=1).astype(np.float32)

    def _ShaderNodeSeparateColor(self, node, socket):
        if node.mode != 'RGB':
            raise Unsupported('Separate Color ' + node.mode)
        c = self.input(node.inputs[0], 'c')
        return c[:, [s.identifier for s in node.outputs].index(socket.identifier)].astype(np.float32)

    def _ShaderNodeCombineColor(self, node, socket):
        if node.mode != 'RGB':
            raise Unsupported('Combine Color ' + node.mode)
        return self._ShaderNodeCombineXYZ(node, socket)

    def _ShaderNodeClamp(self, node, socket):
        if node.clamp_type != 'MINMAX':
            raise Unsupported('Clamp ' + node.clamp_type)
        v = self.input(node.inputs['Value'], 'f')
        return np.minimum(np.maximum(v, self.input(node.inputs['Min'], 'f')),
                          self.input(node.inputs['Max'], 'f')).astype(np.float32)

    def _ShaderNodeMath(self, node, socket):
        a = self.input(node.inputs[0], 'f')
        b = self.input(node.inputs[1], 'f')
        c = self.input(node.inputs[2], 'f')
        op = node.operation
        with np.errstate(divide='ignore', invalid='ignore'):
            if op == 'ADD':
                out = a + b
            elif op == 'SUBTRACT':
                out = a - b
            elif op == 'MULTIPLY':
                out = a * b
            elif op == 'DIVIDE':
                out = np.where(b != 0, a / np.where(b != 0, b, F(1.0)), F(0.0))
            elif op == 'MULTIPLY_ADD':
                out = a * b + c
            elif op == 'POWER':
                out = np.where(a >= 0, np.power(np.maximum(a, 0), b), F(0.0))
            elif op == 'MINIMUM':
                out = np.minimum(a, b)
            elif op == 'MAXIMUM':
                out = np.maximum(a, b)
            elif op == 'LESS_THAN':
                out = (a < b).astype(np.float32)
            elif op == 'GREATER_THAN':
                out = (a > b).astype(np.float32)
            elif op == 'ABSOLUTE':
                out = np.abs(a)
            elif op == 'FLOOR':
                out = np.floor(a)
            elif op == 'CEIL':
                out = np.ceil(a)
            elif op == 'FRACT':
                out = a - np.floor(a)
            elif op == 'SINE':
                out = np.sin(a)
            elif op == 'COSINE':
                out = np.cos(a)
            elif op == 'SQRT':
                out = np.sqrt(np.maximum(a, 0))
            else:
                raise Unsupported('Math ' + op)
        return (np.clip(out, 0, 1) if node.use_clamp else out).astype(np.float32)

    def _ShaderNodeVectorMath(self, node, socket):
        a = self.input(node.inputs[0], 'c')
        op = node.operation
        if op == 'LENGTH':
            return np.sqrt((a * a).sum(axis=1)).astype(np.float32)
        if op == 'ABSOLUTE':
            return np.abs(a)
        if op == 'FRACTION':
            return (a - np.floor(a)).astype(np.float32)
        if op == 'SCALE':
            return (a * self.input(node.inputs['Scale'], 'f')[:, None]).astype(np.float32)
        b = self.input(node.inputs[1], 'c')
        if op == 'ADD':
            return a + b
        if op == 'SUBTRACT':
            return a - b
        if op == 'MULTIPLY':
            return a * b
        raise Unsupported('Vector Math ' + op)


def evaluate(socket, points, bounds=None):
    """The linear colour a linked input takes at each of `points` (Generated
    coordinates, (M, 3)): an (M, 3) float32 array. `bounds` is the object's
    box in its own space, (min, size), which Object coordinates need. Raises
    `Unsupported`."""
    if np is None:
        raise Unsupported('no numpy')
    points = np.asarray(points, dtype=np.float32)
    own = None
    if bounds is not None:
        own = np.asarray(bounds[0], dtype=np.float32) + points * np.asarray(bounds[1], dtype=np.float32)
    value = _to_triple(Evaluator(points, own).input(socket, 'c'))
    return np.ascontiguousarray(np.broadcast_to(value, (len(points), 3)), dtype=np.float32)


# ---------------------------------------------------------------------------
# What a chain is named by: everything its result depends on

_SKIP = {'name', 'label', 'location', 'location_absolute', 'width', 'height', 'select', 'color', 'hide',
         'show_options', 'show_preview', 'show_texture', 'use_custom_color', 'warning_propagation',
         'dimensions', 'width_hidden', 'color_tag', 'type', 'rna_type', 'parent', 'inputs', 'outputs',
         'internal_links'}


def _props(node):
    out = []
    for prop in node.bl_rna.properties:
        name = prop.identifier
        if name in _SKIP or name.startswith('bl_') or prop.type not in ('ENUM', 'BOOLEAN', 'INT', 'FLOAT', 'STRING'):
            continue
        value = getattr(node, name, None)
        if prop.type == 'FLOAT' and getattr(prop, 'is_array', False):
            value = tuple(value)
        out.append((name, repr(value)))
    ramp = getattr(node, 'color_ramp', None)
    if ramp is not None:
        out.append(('ramp', ramp.color_mode, ramp.interpolation, ramp.hue_interpolation,
                    tuple((e.position, tuple(e.color)) for e in ramp.elements)))
    if node.bl_idname in ('ShaderNodeRGB', 'ShaderNodeValue'):
        held = node.outputs[0].default_value
        out.append(('held', tuple(held) if hasattr(held, '__len__') else held))
    if node.bl_idname == 'ShaderNodeTexCoord':
        out.append(('object', node.object.name if node.object is not None else None))
    return tuple(out)


def _describe(socket, depth=0):
    if depth > 64:
        raise Unsupported('too deep')
    if not (socket.is_linked and socket.links):
        default = getattr(socket, 'default_value', None)
        if default is None:
            return None
        return tuple(default) if hasattr(default, '__len__') else default
    link = socket.links[0]
    node = link.from_node
    return (node.bl_idname, link.from_socket.identifier, bool(link.is_muted), _props(node),
            tuple(_describe(s, depth + 1) for s in node.inputs if s.enabled))


# Whether a chain, by its key, is one this module evaluates.
_known = {}


def object_space(socket, depth=0):
    """Whether what feeds an input reads the object's own coordinates, so
    its pattern follows the object's size."""
    if depth > 64 or not (socket.is_linked and socket.links):
        return False
    link = socket.links[0]
    node = link.from_node
    if node.bl_idname == 'ShaderNodeTexCoord':
        return link.from_socket.identifier == 'Object'
    return any(object_space(s, depth + 1) for s in node.inputs if s.enabled)


def bounds_of(obj):
    """An object's box in its own space: (min, size), rounded so a key made
    of it holds still."""
    corners = [tuple(c) for c in obj.bound_box]
    low = tuple(round(min(c[k] for c in corners), 4) for k in range(3))
    high = tuple(round(max(c[k] for c in corners), 4) for k in range(3))
    return low, tuple(round(h - l, 4) for l, h in zip(low, high))


# What `key` answers for a pattern in the object's space when it is not told
# the object: each object has its own (`object_key`).
PER_OBJECT = '@'


def key(socket, bounds=None):
    """What a linked input's pattern is named by, or None where this module
    does not evaluate what feeds it."""
    if np is None or not socket.is_linked:
        return None
    try:
        described = _describe(socket)
        own = object_space(socket)
    except Unsupported:
        return None
    if own and bounds is None:
        return PER_OBJECT
    text = repr((N, described, bounds if own else None))
    name = hashlib.sha1(text.encode('utf-8', 'replace')).hexdigest()[:20]
    if name not in _known:
        # A dry run over a handful of points finds an unknown node cheaply.
        probe = np.array([[0.1, 0.2, 0.3], [0.9, 0.5, 0.7]], dtype=np.float32)
        try:
            evaluate(socket, probe, bounds)
            _known[name] = True
        except Unsupported:
            _known[name] = False
        except Exception:
            _known[name] = False
        if len(_known) > 256:
            for old in list(_known)[:128]:
                del _known[old]
    return name if _known[name] else None


def grid_points(n=None):
    """The centres of the grid's cells in Generated coordinates, x fastest."""
    n = n or N
    axis = (np.arange(n, dtype=np.float32) + F(0.5)) / F(n)
    z, y, x = np.meshgrid(axis, axis, axis, indexing='ij')
    return np.stack([x.ravel(), y.ravel(), z.ravel()], axis=1)


def volume(socket, n=None, bounds=None):
    """The grid for a linked input: (n³, 3) linear colours, x fastest, then
    y, then z."""
    n = n or N
    return shaped(socket, (n, n, n), bounds)


# How many points are worked out at a time: what holds the peak down.
SLAB = 32768
# A pattern that does not change along an axis keeps one cell there, and the
# cells saved go to the axes it does change along.
FLAT_2D = 512
FLAT_1D = 1024


def box_points(shape):
    """The centres of an (nx, ny, nz) grid's cells, x fastest."""
    axes = [(np.arange(k, dtype=np.float32) + F(0.5)) / F(k) for k in shape]
    z, y, x = np.meshgrid(axes[2], axes[1], axes[0], indexing='ij')
    return np.stack([x.ravel(), y.ravel(), z.ravel()], axis=1)


def shaped(socket, shape, bounds=None):
    """The (nx·ny·nz, 3) colours of a grid of that shape, worked out a slab
    at a time."""
    points = box_points(shape)
    out = np.empty((len(points), 3), dtype=np.float32)
    for start in range(0, len(points), SLAB):
        out[start:start + SLAB] = evaluate(socket, points[start:start + SLAB], bounds)
    return out


def shape_of(socket, bounds=None):
    """The grid a pattern gets: (N, N, N), or flat along each axis the
    pattern does not change along."""
    rng = np.random.RandomState(7)
    base = rng.rand(1536, 3).astype(np.float32)
    first = evaluate(socket, base, bounds)
    still = []
    for axis in range(3):
        moved = base.copy()
        moved[:, axis] = rng.rand(len(base)).astype(np.float32)
        still.append(bool(np.abs(evaluate(socket, moved, bounds) - first).max() < 1e-6))
    if all(still):
        return (1, 1, 1)
    side = FLAT_1D if sum(still) == 2 else FLAT_2D if sum(still) == 1 else N
    return tuple(1 if flat else side for flat in still)


def _base(material):
    import _blenderkit_material as _mat
    base = _mat._base_input(_mat.surface_node(material))
    return base if base is not None and base.type == 'RGBA' else None


def object_key(material, obj):
    """The key of a material's pattern on one object, for a pattern in the
    object's space; None where there is none."""
    base = _base(material)
    if base is None or obj is None:
        return None
    try:
        return key(base, bounds_of(obj))
    except Exception:
        return None


def _srgb(linear):
    c = np.clip(linear, 0, 1)
    return np.where(c < 0.0031308, c * 12.92, 1.055 * np.power(c, 1 / 2.4) - 0.055).astype(np.float32)


def push(pairs):
    """Hands the 3D View the grid of each material's Base Color, for those
    that have one: `pairs` is (material, an object that wears it). Returns
    the keys handed over."""
    sent = []
    if _native is None or np is None:
        return sent
    for name, object_name in pairs:
        material = bpy.data.materials.get(name)
        if material is None:
            continue
        base = _base(material)
        if base is None:
            continue
        obj = bpy.data.objects.get(object_name)
        bounds = bounds_of(obj) if obj is not None and object_space(base) else None
        name_key = key(base, bounds)
        if name_key is None or name_key == PER_OBJECT or name_key in sent:
            continue
        try:
            shape = shape_of(base, bounds)
            colours = shaped(base, shape, bounds)
        except Exception:
            continue
        pixels = np.ones((len(colours), 4), dtype=np.float32)
        pixels[:, :3] = _srgb(colours)
        del colours
        # The name carries the grid's shape; the image is nx by ny·nz.
        _native.image_push(MARK + name_key + '@%d,%d,%d' % shape, shape[0], shape[1] * shape[2], 4, False,
                           pixels.tobytes())
        sent.append(name_key)
    return sent
