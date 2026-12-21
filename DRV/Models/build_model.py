# SPDX-License-Identifier: MIT
"""Bake the two photographic projections into one sensor-frame triangle mesh.
Run with Python 3.9+ from any directory. No runtime model importer is required.
TCM1 uses little-endian groups of non-indexed P3/N3/UV2 float32 triangles.
Materials 0 and 1 are front and back. Other values are opaque 0xRRGGBB.
"""
from collections import defaultdict
from math import cos, sin, tau, dist
from pathlib import Path
import struct

groups = defaultdict(list)
pcb, edge, black = 0x0D223B, 0x466785, 0x1B202B
silver, steel, gold, brass = 0xD7DDE6, 0x778698, 0xFFCA59, 0xBF812C


def triangle(material, a, b, c, uv=None):
    # Model in front photo pixels, converted to a right-handed sensor frame.
    vertices = [((x - 780) / 750, (470 - y) / 750, (z - 30) / 750) for x, y, z in (a, b, c)]
    def delta(p):
        return [v - u for v, u in zip(p, vertices[0])]
    x, y, z = delta(vertices[1])
    i, j, k = delta(vertices[2])
    normal = (y*k - z*j, z*i - x*k, x*j - y*i)
    length = dist(normal, (0, 0, 0))
    assert length > 1e-10
    normal = [v / length for v in normal]
    for point, tex in zip(vertices, uv or [(0, 0)] * 3):
        groups[material].append((*point, *normal, *tex))


def quad(mat, a, b, c, d, tex=None):
    triangle(mat, a, b, c, tex[:3] if tex else None)
    triangle(mat, a, c, d, [tex[0], tex[2], tex[3]] if tex else None)


def panel(x, y, right, bottom, low, high, side, top=None, reverse=None):
    p = [(x, y), (x, bottom), (right, bottom), (right, y)]
    a = [(u, v, low) for u, v in p]
    b = [(u, v, high) for u, v in p]
    for j in range(4):
        quad(side, a[j-1], a[j], b[j], b[j-1])
    quad(side if top is None else top, *b, [(u/1536, v/1024) for u, v in p])
    if reverse:
        l, t, r, base = reverse
        quad(1, *a[::-1], [(l/1536, t/1024), (l/1536, base/1024),
                            (r/1536, base/1024), (r/1536, t/1024)])
    else:
        quad(side, *a[::-1])


def barrel(x, y, z, length, radius, color, cap):
    def ring(j, dx):
        angle = j * tau / 20
        return (x+dx, y+radius*cos(angle), z+radius*sin(angle))
    for j in range(20):
        quad(color, ring(j, 0), ring(j, length), ring(j+1, length), ring(j+1, 0))
        triangle(cap, (x, y, z), ring(j, 0), ring(j+1, 0))
        triangle(color, (x+length, y, z), ring(j+1, length), ring(j, length))


# Register both faces independently. Reverse the rear projection exactly once.
panel(185, 53, 1471, 794, -12, 0, edge, 0, (59, 61, 1366, 814))
for left, bottom, right, reverse in [
    (185, 851, 284, (1264, 814, 1365, 894)),
    (441, 853, 489, (1053, 814, 1094, 884)),
    (530, 894, 605, (926, 814, 1001, 916)),
    (632, 894, 776, (736, 814, 894, 916)),
]:
    panel(left, 794, right, bottom, -12, 0, gold if bottom == 894 else edge, 0, reverse)

# Use the front texture on raised component lids as well as the circuit board.
for x, y, r, b, height, color in [
    (346, 337, 777, 758, 104, black), (648, 53, 1205, 313, 68, 0x165A45),
    (933, 472, 1118, 654, 21, black), (1409, 151, 1519, 262, 86, black),
    (1438, 551, 1508, 677, 73, black), (1250, 307, 1331, 402, 46, black),
    (1355, 307, 1434, 403, 46, black), (529, 93, 592, 153, 30, steel),
    (1280, 524, 1346, 587, 31, steel), (1210, 230, 1281, 282, 14, black),
    (932, 724, 1001, 766, 10, black), (820, 429, 858, 469, 14, black),
    (551, 202, 647, 240, 57, brass)
]:
    panel(x, y, r, b, 0, height, color, 0)
# Rear ICs, fasteners and bracket lands.
for x, y, r, b in [(98, 575, 146, 622), (977, 219, 1016, 259), (354, 447, 387, 481),
                   (347, 86, 378, 116), (832, 86, 862, 116), (1299, 147, 1364, 209)]:
    panel(185+(1366-r)*1286/1307, 53+(y-61)*741/753,
          185+(1366-x)*1286/1307, 53+(b-61)*741/753, -24, -12, steel, reverse=(x,y,r,b))
# Folded metal bracket with two mounting ears and five threaded SMA connectors.
panel(122, 31, 131, 926, -42, 116, silver)
panel(26, 22, 131, 32, -42, 116, silver)
panel(122, 926, 131, 992, -6, 71, steel)
for y in [172, 820]:
    panel(130, y-24, 241, y+24, -23, -12, silver)
for y in [302, 418, 535, 651, 768]:
    panel(150, y-26, 229, y+26, 0, 57, brass)
    barrel(48, y, 32, 116, 23, gold, brass)
    barrel(47, y, 32, 2, 17, brass, black)
    barrel(46, y, 32, 2, 5, gold, gold)
    for x in range(55, 115, 11):
        barrel(x, y, 32, 4, 25, brass, gold)

with Path(__file__).with_name("TimeCard.mesh").open("wb") as stream:
    stream.write(struct.pack("<4sI", b"TCM1", len(groups)))
    for material, vertices in groups.items():
        stream.write(struct.pack("<II", material, len(vertices)))
        for vertex in vertices:
            stream.write(struct.pack("<8f", *vertex))
