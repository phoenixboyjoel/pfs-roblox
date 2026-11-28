"""build_kit.py - model the build-a-chibi character kit in Blender, from code.

Run inside Blender (5.2), in background mode:

    blender --background --factory-startup --python scripts/assets/chibi_kit/build_kit.py -- \
        --preview <dir>            # lineup renders of all twelve characters, to look at
        --export assets/out/chibi_kit.glb   # the one file that gets uploaded to Roblox (.fbx also works)
        --report assets/out/chibi_kit.json  # piece list with triangle counts
        --art <dir>                # store art: a 512x512 icon and a 1920x1080 key image

Why one file: every piece is its own mesh object in a single FBX, so Roblox gets one Model
asset holding one MeshPart per piece. The game loads that model once and clones pieces out
of it (games/build-a-chibi/src/server/services/ChibiKit.luau).

How the game finds things, with no hard-coded axes or scale:
  * Piece names are `<S>_<group>_<style>__<role>`, e.g. `H_hair_bob__hair`. S is the mannequin
    slot (H head, B body, L legs); role says which color of the character's look it takes.
  * Each slot's pieces are modelled around that slot's origin and then moved to an anchor
    spaced ANCHOR_GAP apart. `A_anchor_<slot>__ink` marks the origin and `A_front_<slot>__ink`
    sits FRONT_GAP in front of it. The game measures the imported anchors to recover the
    scale and which way is forward, whatever the exporter and importer did to the axes.

Units are studs: the head is 2.4 across, the body 1.5 x 1.4, the legs 1.3 x 1.0, the same
proportions the primitive figures use. Front is -Y, up is +Z (Blender's convention).

Content rules (docs/decisions/ADR-0003): toy proportions, everyone plainly and fully dressed,
neutral faces, original characters only.
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector

ANCHOR_GAP = 12.0
FRONT_GAP = 2.0
SLOT_ANCHOR = {"H": Vector((0, 0, 0)), "B": Vector((ANCHOR_GAP, 0, 0)), "L": Vector((2 * ANCHOR_GAP, 0, 0))}

R = 1.2  # head radius
HEAD_SCALE = (1.0, 0.97, 0.93)
BODY = (1.5, 1.05, 1.4)  # width (x), depth (y), height (z)
LEGS = (1.3, 0.9, 1.0)

PIECES: list[tuple[str, bpy.types.Object]] = []

# Detail knob. Segment counts in the calls below are written at "hero" quality; every helper
# multiplies them by this, so the whole kit can be made lighter or heavier in one place.
# 0.62 puts a finished figure near 3,000 triangles, which matters with 72 on screen.
DETAIL = 0.62


def q(n: int, floor: int = 6) -> int:
    return max(floor, int(round(n * DETAIL)))


# ---------------------------------------------------------------------------------------------
# geometry helpers (bmesh only: no operators, so this runs headless without a context)
# ---------------------------------------------------------------------------------------------

def _finish(name: str, bm: bmesh.types.BMesh, smooth: bool = True) -> bpy.types.Object:
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    for face in bm.faces:
        face.smooth = smooth
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    mesh.polygons.foreach_set("use_smooth", [smooth] * len(mesh.polygons))
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def _xform(loc=(0, 0, 0), rot=(0, 0, 0), scale=(1, 1, 1)) -> Matrix:
    return (
        Matrix.Translation(Vector(loc))
        @ Euler(tuple(math.radians(a) for a in rot)).to_matrix().to_4x4()
        @ Matrix.Diagonal((scale[0], scale[1], scale[2], 1.0))
    )


def ell(name, rx, ry, rz, loc=(0, 0, 0), rot=(0, 0, 0), seg=20, rings=10):
    """Ellipsoid."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=q(seg), v_segments=q(rings, 4), radius=1.0)
    bmesh.ops.transform(bm, matrix=_xform(loc, rot, (rx, ry, rz)), verts=bm.verts)
    return _finish(name, bm)


def drop(name, rx, ry, rz, tail, loc=(0, 0, 0), rot=(0, 0, 0), seg=12, rings=8, power=1.25, curl=0.0):
    """Teardrop: a ball whose lower half is drawn out to a point `tail` radii long (toward -Z
    before rotation). `curl` swings the tip toward -Y, for locks that follow a curve."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=q(seg), v_segments=q(rings, 5), radius=1.0)
    for v in bm.verts:
        if v.co.z < 0:
            t = min(1.0, -v.co.z)
            k = max(0.0, 1.0 - t) ** power
            v.co.x *= k
            v.co.y = v.co.y * k - curl * t * t
            v.co.z = -t * tail
    bmesh.ops.transform(bm, matrix=_xform(loc, rot, (rx, ry, rz)), verts=bm.verts)
    return _finish(name, bm)


def rbox(name, sx, sy, sz, loc=(0, 0, 0), rot=(0, 0, 0), bevel=0.15, segs=3, taper=0.0):
    """Box with rounded edges. `taper` > 0 widens the top (x and y), < 0 narrows it."""
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    bmesh.ops.scale(bm, vec=(sx, sy, sz), verts=bm.verts)
    bevel = min(bevel, min(sx, sy, sz) * 0.49)
    if bevel > 0:
        bmesh.ops.bevel(bm, geom=bm.edges[:], offset=bevel, segments=max(1, int(round(segs * DETAIL))), profile=0.5, affect="EDGES")
    if taper:
        for v in bm.verts:
            k = 1.0 + taper * (v.co.z / (sz / 2))
            v.co.x *= k
            v.co.y *= k
    bmesh.ops.transform(bm, matrix=_xform(loc, rot), verts=bm.verts)
    return _finish(name, bm)


def cyl(name, r1, r2, depth, loc=(0, 0, 0), rot=(0, 0, 0), seg=20, bevel=0.0):
    """Cylinder or cone frustum along Z: r1 at the bottom, r2 at the top."""
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, cap_tris=False, segments=q(seg, 8), radius1=r1, radius2=max(r2, 0.001), depth=depth)
    if bevel > 0 and DETAIL >= 0.9:
        rim = [e for e in bm.edges if abs(abs(e.verts[0].co.z) - depth / 2) < 1e-5 and abs(abs(e.verts[1].co.z) - depth / 2) < 1e-5]
        bmesh.ops.bevel(bm, geom=rim, offset=bevel, segments=2, profile=0.5, affect="EDGES")
    bmesh.ops.transform(bm, matrix=_xform(loc, rot), verts=bm.verts)
    return _finish(name, bm)


def capsule(name, r, length, loc=(0, 0, 0), rot=(0, 0, 0), seg=14, rings=8, scale=(1, 1, 1)):
    """Capsule along Z: `length` is the straight section between the two caps."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=q(seg), v_segments=q(rings, 4), radius=r)
    for v in bm.verts:
        v.co.z += length / 2 if v.co.z > 1e-6 else -length / 2
    bmesh.ops.transform(bm, matrix=_xform(loc, rot, scale), verts=bm.verts)
    return _finish(name, bm)


def torus(name, major, minor, loc=(0, 0, 0), rot=(0, 0, 0), seg=20, tube=8, scale=(1, 1, 1)):
    """Ring around Z."""
    seg, tube = q(seg, 8), q(tube, 5)
    bm = bmesh.new()
    grid = []
    for i in range(seg):
        a = 2 * math.pi * i / seg
        ring = []
        for j in range(tube):
            b = 2 * math.pi * j / tube
            rad = major + minor * math.cos(b)
            ring.append(bm.verts.new((rad * math.cos(a), rad * math.sin(a), minor * math.sin(b))))
        grid.append(ring)
    for i in range(seg):
        for j in range(tube):
            bm.faces.new((grid[i][j], grid[(i + 1) % seg][j], grid[(i + 1) % seg][(j + 1) % tube], grid[i][(j + 1) % tube]))
    bmesh.ops.transform(bm, matrix=_xform(loc, rot, scale), verts=bm.verts)
    return _finish(name, bm)


def star(name, outer, inner, depth, loc=(0, 0, 0), rot=(0, 0, 0), points=5):
    """Flat star in the XZ plane (so it faces -Y), `depth` thick."""
    bm = bmesh.new()
    ring_front, ring_back = [], []
    for i in range(points * 2):
        a = math.pi / 2 + math.pi * i / points
        rad = outer if i % 2 == 0 else inner
        ring_front.append(bm.verts.new((rad * math.cos(a), -depth / 2, rad * math.sin(a))))
        ring_back.append(bm.verts.new((rad * math.cos(a), depth / 2, rad * math.sin(a))))
    cf = bm.verts.new((0, -depth / 2 - depth * 0.6, 0))
    cb = bm.verts.new((0, depth / 2, 0))
    n = points * 2
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((cf, ring_front[i], ring_front[j]))
        bm.faces.new((cb, ring_back[j], ring_back[i]))
        bm.faces.new((ring_front[i], ring_back[i], ring_back[j], ring_front[j]))
    bmesh.ops.transform(bm, matrix=_xform(loc, rot), verts=bm.verts)
    return _finish(name, bm, smooth=False)


def shell(name, rx, ry, rz, keep, loc=(0, 0, 0), thickness=0.07, seg=28, rings=16, droop=1.0):
    """Part of an ellipsoid surface, given thickness. `keep(x, y, z)` is asked about each face
    centre on the UNIT sphere (z up, -y front). `droop` stretches the lower half downward."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=q(seg, 12), v_segments=q(rings, 8), radius=1.0)
    doomed = [f for f in bm.faces if not keep(*f.calc_center_median())]
    bmesh.ops.delete(bm, geom=doomed, context="FACES")
    for v in bm.verts:
        if v.co.z < 0:
            v.co.z *= droop
    bmesh.ops.transform(bm, matrix=_xform(loc, (0, 0, 0), (rx, ry, rz)), verts=bm.verts)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=-thickness)
    return _finish(name, bm)


def join(name, objs):
    """One object from several (their object transforms are identity by construction)."""
    bm = bmesh.new()
    for obj in objs:
        bm.from_mesh(obj.data)
        bpy.data.objects.remove(obj, do_unlink=True)
    return _finish(name, bm)


def mirror_x(name, make):
    """Join a left and a right copy: `make(side)` builds one for side -1 and +1."""
    return join(name, [make(-1), make(1)])


def piece(slot, group, style, role, obj):
    obj.name = f"{slot}_{group}_{style}__{role}"
    obj.data.name = obj.name
    PIECES.append((slot, obj))
    return obj


# ---------------------------------------------------------------------------------------------
# head
# ---------------------------------------------------------------------------------------------

def on_face(x, z, lift=0.0):
    """A point on the front of the head at side offset x and height z, pushed out by `lift`."""
    hx, hy, hz = R * HEAD_SCALE[0], R * HEAD_SCALE[1], R * HEAD_SCALE[2]
    inside = max(0.0, 1.0 - (x / hx) ** 2 - (z / hz) ** 2)
    return (x, -hy * math.sqrt(inside) - lift, z)


def build_head():
    sx, sy, sz = (R * s for s in HEAD_SCALE)
    head = ell("head", sx, sy, sz, seg=46, rings=28)
    ears = mirror_x("ears", lambda s: ell("ear", 0.16, 0.12, 0.2, loc=(s * (sx - 0.02), 0.05, -0.1), seg=10, rings=6))
    piece("H", "base", "head", "skin", join("head", [head, ears]))

    # Face: tall oval eyes are most of the charm. Everything sits just proud of the skin.
    def eye(s):
        x, y, z = on_face(s * 0.43, -0.08, 0.0)
        return ell("eye", 0.2, 0.07, 0.3, loc=(x, y + 0.02, z), rot=(0, 0, s * 20), seg=14, rings=8)

    piece("H", "face", "eyes", "ink", mirror_x("eyes", eye))

    def glint(s):
        x, y, z = on_face(s * 0.43 - 0.07, 0.07, 0.06)
        big = ell("g", 0.075, 0.03, 0.095, loc=(x, y, z), seg=8, rings=6)
        x2, y2, z2 = on_face(s * 0.43 + 0.06, -0.2, 0.06)
        small = ell("g", 0.04, 0.02, 0.045, loc=(x2, y2, z2), seg=8, rings=6)
        return join("glint", [big, small])

    piece("H", "face", "glints", "white", mirror_x("glints", glint))

    def blush(s):
        x, y, z = on_face(s * 0.74, -0.36, 0.0)
        return ell("blush", 0.17, 0.035, 0.09, loc=(x, y + 0.01, z), rot=(0, 0, s * 38), seg=10, rings=6)

    piece("H", "face", "blush", "blush", mirror_x("blush", blush))

    x, y, z = on_face(0, -0.46, 0.0)
    piece("H", "face", "mouth", "mouth", ell("mouth", 0.085, 0.03, 0.045, loc=(x, y + 0.012, z), seg=10, rings=6))


def scalp(name, hairline=0.34, temple=0.22, nape=-0.42, droop=1.0, thickness=0.08):
    """The cap every hair style starts from: the top and back of the head, open at the face."""

    def keep(x, y, z):
        if z < nape:
            return False
        in_front = y < temple
        return not (in_front and z < hairline)

    sx, sy, sz = (R * s * 1.035 for s in HEAD_SCALE)
    return shell(name, sx, sy, sz, keep, loc=(0, 0.02, 0.02), thickness=thickness, droop=droop)


def fringe(name, spec):
    """Bangs: teardrop locks hung along the hairline. spec = [(angle, length, width, tilt)]."""
    locks = []
    for angle, length, width, tilt in spec:
        a = math.radians(angle)
        rad = R * 1.0
        x = math.sin(a) * rad
        y = -math.cos(a) * rad * HEAD_SCALE[1]
        locks.append(
            drop(
                "lock",
                width,
                0.17,
                0.3,
                tail=length / 0.3,
                loc=(x * 0.93, y * 0.9, 0.62),
                rot=(-24, tilt, angle),
                seg=10,
                rings=8,
                curl=0.45,
            )
        )
    return join(name, locks)


SOFT_BANGS = [(-52, 1.0, 0.3, 10), (-26, 0.72, 0.3, 6), (0, 0.62, 0.32, 0), (26, 0.72, 0.3, -6), (52, 1.0, 0.3, -10)]
SIDE_BANGS = [(-55, 1.05, 0.3, 12), (-28, 0.8, 0.3, 14), (2, 0.66, 0.34, 16), (30, 0.6, 0.3, 8), (55, 0.95, 0.28, -8)]
SHORT_BANGS = [(-44, 0.55, 0.3, 8), (-15, 0.45, 0.3, 4), (15, 0.45, 0.3, -4), (44, 0.55, 0.3, -8)]


def build_hair():
    def style(name, parts):
        piece("H", "hair", name, "hair", join(name, parts))

    style("short", [scalp("s"), fringe("f", SHORT_BANGS),
                    drop("cowlick", 0.2, 0.2, 0.24, tail=1.5, loc=(0.2, 1.0, 0.5), rot=(118, 14, 0), seg=10, rings=8)])

    style("bob", [scalp("s", nape=-0.82, droop=1.18, temple=0.3), fringe("f", SOFT_BANGS)])

    style("bun", [scalp("s"), fringe("f", SOFT_BANGS),
                  ell("bun", 0.46, 0.44, 0.42, loc=(0, 0.42, 1.28), seg=14, rings=10),
                  torus("tie", 0.3, 0.07, loc=(0, 0.36, 1.02), rot=(-16, 0, 0), seg=14, tube=6)])

    def tail(s):
        knot = ell("knot", 0.3, 0.3, 0.3, loc=(s * 1.16, 0.2, 0.55), seg=12, rings=8)
        hang = drop("tail", 0.4, 0.36, 0.42, tail=3.4, loc=(s * 1.34, 0.26, 0.4), rot=(6, s * -8, 0), seg=12, rings=10, curl=-0.2)
        return join("tail", [knot, hang])

    style("twin", [scalp("s"), fringe("f", SOFT_BANGS), mirror_x("tails", tail)])

    spikes = []
    for ax, ay, length in [(-58, -8, 1.0), (-28, -22, 1.15), (0, -30, 1.25), (28, -22, 1.15), (58, -8, 1.0), (-35, 28, 1.0), (35, 28, 1.0), (0, 40, 1.1)]:
        spikes.append(drop("spike", 0.3, 0.26, 0.3, tail=length / 0.3 * 0.75, loc=(math.sin(math.radians(ax)) * 0.6, math.sin(math.radians(ay)) * 0.6, 0.95),
                           rot=(180 - ay, ax, 0), seg=8, rings=8, power=1.0))
    style("spiky", [scalp("s"), fringe("f", SHORT_BANGS)] + spikes)

    curtain = shell("curtain", R * 1.07, R * 1.02, R * 1.0, lambda x, y, z: y > 0.0 and z < 0.3, loc=(0, 0.06, 0), thickness=0.1, droop=1.85)
    for v in curtain.data.vertices:
        # Narrow toward the tips and tuck them in toward the back, so it hangs like hair.
        fall = max(0.0, -v.co.z) / (R * 1.85)
        v.co.x *= 1.0 - 0.32 * fall * fall
        v.co.y -= 0.22 * fall * fall
    style("long", [scalp("s", nape=-0.3), fringe("f", SIDE_BANGS), curtain,
                   mirror_x("locks", lambda s: drop("front", 0.2, 0.17, 0.3, tail=4.2, loc=(s * 1.08, -0.3, 0.3), rot=(4, s * -3, 0), seg=10, rings=8))])

    # Shaved sides (a thin, close cap) and a tall crest of overlapping fins down the midline.
    crest = []
    for i in range(7):
        t = i / 6
        height = 0.75 + 0.55 * math.sin(math.pi * (0.15 + 0.8 * t))
        a_deg = -34 + t * 140
        a_rad = math.radians(a_deg)
        y, z = math.sin(a_rad) * 1.02, math.cos(a_rad) * 1.02
        crest.append(drop("fin", 0.27, 0.36, 0.3, tail=height / 0.3, loc=(0, y, z * HEAD_SCALE[2]),
                          rot=(180 + a_deg, 0, 0), seg=8, rings=8, power=0.7))
    sx, sy, sz = (R * k * 1.03 for k in HEAD_SCALE)
    strip = shell("strip", sx, sy, sz, lambda x, y, z: abs(x) < 0.34 and z > -0.25 and not (y < 0 and z < 0.5),
                  loc=(0, 0.02, 0.02), thickness=0.06, seg=30, rings=16)
    style("mohawk", [strip] + crest)

    style("tied", [scalp("s"), fringe("f", SIDE_BANGS),
                   ell("knot", 0.26, 0.26, 0.26, loc=(0, 1.12, 0.5), seg=12, rings=8),
                   drop("pony", 0.34, 0.3, 0.36, tail=3.3, loc=(0, 1.3, 0.42), rot=(-14, 0, 0), seg=12, rings=10, curl=0.25)])


def build_hats():
    top = R * HEAD_SCALE[2]

    # toque: a banded, puffy baker's hat
    piece("H", "hat", "toque", "white", join("toque", [
        cyl("band", 0.86, 0.84, 0.42, loc=(0, 0.1, top - 0.05), seg=24, bevel=0.05),
        ell("puff", 1.02, 1.0, 0.62, loc=(0, 0.1, top + 0.55), seg=20, rings=12),
        ell("puff2", 0.5, 0.5, 0.36, loc=(0.42, -0.1, top + 0.72), seg=12, rings=8),
        ell("puff3", 0.5, 0.5, 0.36, loc=(-0.4, 0.32, top + 0.76), seg=12, rings=8),
    ]))

    # cap: crown plus a brim that leans down over the eyes
    piece("H", "hat", "cap", "accent", shell("crown", R * 1.2, R * 1.17, R * 1.12, lambda x, y, z: z > 0.36, loc=(0, 0.02, 0.0), thickness=0.1))
    piece("H", "hat", "cap", "accentdark", join("brim", [
        ell("brim", 0.92, 0.7, 0.07, loc=(0, -1.36, 0.52), rot=(-10, 0, 0), seg=18, rings=6),
        ell("button", 0.13, 0.13, 0.07, loc=(0, 0.02, top * 1.12 + 0.02), seg=10, rings=6),
    ]))

    # bandana: a band with a knot and two tails at the back
    piece("H", "hat", "bandana", "accent", join("bandana", [
        shell("wrap", R * 1.17, R * 1.14, R * 1.07, lambda x, y, z: z > 0.4, loc=(0, 0.02, 0.0), thickness=0.08),
        torus("roll", 1.3, 0.09, loc=(0, 0.02, 0.5), scale=(1.0, 0.975, 1.0), seg=26, tube=6),
        ell("knot", 0.19, 0.16, 0.16, loc=(0, 1.3, 0.62), seg=10, rings=6),
        drop("tail", 0.16, 0.07, 0.2, tail=2.6, loc=(-0.16, 1.36, 0.56), rot=(-28, -22, 0), seg=8, rings=6),
        drop("tail", 0.16, 0.07, 0.2, tail=2.2, loc=(0.16, 1.36, 0.56), rot=(-28, 22, 0), seg=8, rings=6),
    ]))

    # headset: band over the top, a cup on each ear, a boom mic
    piece("H", "hat", "headset", "ink", join("band", [
        shell("band", R * 1.12, R * 0.3, R * 1.1, lambda x, y, z: z > 0.05, loc=(0, 0.05, 0.0), thickness=0.09, seg=24, rings=12),
        capsule("boom", 0.045, 0.75, loc=(-1.08, -0.5, -0.38), rot=(-72, 0, 14), seg=8, rings=6),
        ell("mic", 0.1, 0.1, 0.1, loc=(-0.98, -0.9, -0.5), seg=8, rings=6),
    ]))
    piece("H", "hat", "headset", "accent", mirror_x("cups", lambda s: cyl("cup", 0.4, 0.34, 0.3, loc=(s * 1.24, 0.05, -0.08), rot=(0, 90, 0), seg=18, bevel=0.06)))

    # aviator: leather flight cap with ear flaps, goggles pushed up on the forehead
    def flap(s):
        return ell("flap", 0.16, 0.42, 0.52, loc=(s * 1.14, 0.08, -0.32), seg=12, rings=8)

    piece("H", "hat", "aviator", "leather", join("cap", [
        shell("cap", R * 1.07, R * 1.05, R * 1.0, lambda x, y, z: z > -0.05 and not (y < -0.25 and z < 0.42), loc=(0, 0.02, 0.02), thickness=0.1),
        mirror_x("flaps", flap),
    ]))
    piece("H", "hat", "aviator", "ink", shell("strap", R * 1.1, R * 1.07, R * 1.0, lambda x, y, z: 0.42 < z < 0.6, loc=(0, 0.02, 0.02), thickness=0.06))

    def goggle(s):
        x, y, z = on_face(s * 0.4, 0.62, 0.12)
        return cyl("rim", 0.27, 0.27, 0.16, loc=(x, y, z), rot=(62, 0, 0), seg=16, bevel=0.04)

    piece("H", "hat", "aviator", "steel", mirror_x("rims", goggle))

    def lens(s):
        x, y, z = on_face(s * 0.4, 0.62, 0.2)
        return ell("lens", 0.2, 0.2, 0.05, loc=(x, y, z), rot=(62, 0, 0), seg=12, rings=6)

    piece("H", "hat", "aviator", "accent", mirror_x("lenses", lens))

    # helmet: open-faced, with a nose guard and a crest
    piece("H", "hat", "helmet", "steel", join("helmet", [
        shell("dome", R * 1.1, R * 1.07, R * 1.03, lambda x, y, z: z > -0.5 and not (y < 0.05 and z < 0.3 and abs(x) < 0.78), loc=(0, 0.02, 0.02), thickness=0.11),
        rbox("nose", 0.16, 0.12, 0.62, loc=(0, -1.2, 0.2), rot=(8, 0, 0), bevel=0.05),
        torus("rim", 1.22, 0.07, loc=(0, 0.02, 0.36), scale=(1.0, 0.97, 1.0), seg=24, tube=6),
    ]))
    piece("H", "hat", "helmet", "accent", join("crest", [
        drop("plume", 0.16, 0.5, 0.42, tail=1.4, loc=(0, 0.3, top + 0.4), rot=(-118, 0, 0), seg=10, rings=8, power=0.8),
        rbox("mount", 0.2, 0.6, 0.2, loc=(0, 0.1, top + 0.1), bevel=0.06),
    ]))

    # witch: wide brim, a cone that kinks over, a buckled ribbon
    cone = []
    z = top - 0.05
    tiers = [(0.92, 0.78, 0.5, 0.0), (0.78, 0.56, 0.5, 0.05), (0.56, 0.34, 0.5, 0.16), (0.34, 0.14, 0.5, 0.36), (0.14, 0.0, 0.42, 0.62)]
    for r1, r2, h, lean in tiers:
        cone.append(cyl("tier", r1, r2, h + 0.02, loc=(0, 0.1 + lean, z + h / 2), rot=(-lean * 38, 0, 0), seg=18))
        z += h * (1 - lean * 0.25)
    piece("H", "hat", "witch", "hatmain", join("witch", cone + [
        cyl("brim", 1.78, 1.7, 0.1, loc=(0, 0.1, top - 0.08), rot=(-4, 0, 0), seg=28, bevel=0.03),
    ]))
    piece("H", "hat", "witch", "accent", join("ribbon", [
        cyl("ribbon", 0.95, 0.9, 0.2, loc=(0, 0.1, top + 0.08), seg=22),
        rbox("buckle", 0.3, 0.1, 0.26, loc=(0, -0.84, top + 0.08), bevel=0.04),
    ]))

    # bubble: a clear helmet on a collar ring
    piece("H", "hat", "bubble", "glass", ell("bubble", R * 1.34, R * 1.32, R * 1.3, loc=(0, 0, 0.12), seg=28, rings=16))
    piece("H", "hat", "bubble", "white", torus("collar", 1.08, 0.2, loc=(0, 0, -1.05), seg=24, tube=8))
    piece("H", "hat", "bubble", "accent", torus("stripe", 1.2, 0.07, loc=(0, 0, -1.02), seg=24, tube=6))

    # glasses: round frames, clear lenses
    def frame(s):
        x, y, z = on_face(s * 0.43, -0.08, 0.1)
        return torus("frame", 0.3, 0.035, loc=(x, y, z), rot=(90, 0, 0), seg=30, tube=6)

    piece("H", "hat", "glasses", "ink", join("frames", [
        mirror_x("frames", frame),
        capsule("bridge", 0.03, 0.2, loc=on_face(0, -0.06, 0.12), rot=(0, 90, 0), seg=6, rings=4),
        mirror_x("arms", lambda s: capsule("arm", 0.03, 0.75, loc=(s * 0.98, -0.62, -0.04), rot=(90, 0, s * -24), seg=6, rings=4)),
    ]))

    def lens2(s):
        x, y, z = on_face(s * 0.43, -0.08, 0.1)
        return ell("lens", 0.27, 0.025, 0.27, loc=(x, y, z), seg=24, rings=6)

    piece("H", "hat", "glasses", "glass", mirror_x("lenses", lens2))

    # star: a clip in the hair
    piece("H", "hat", "star", "accent", star("clip", 0.3, 0.13, 0.08, loc=(0.78, -0.82, 0.72), rot=(-18, 0, -38)))


# ---------------------------------------------------------------------------------------------
# body
# ---------------------------------------------------------------------------------------------

BW, BD, BH = BODY
FRONT = -BD / 2


def build_body():
    piece("B", "base", "torso", "torso", rbox("torso", BW * 0.94, BD, BH, bevel=0.36, segs=4, taper=-0.14))

    def arm(s):
        return capsule("arm", 0.22, 0.56, loc=(s * (BW / 2 + 0.02), 0, 0.02), rot=(0, s * 9, 0), seg=12, rings=8)

    piece("B", "base", "arms", "sleeve", mirror_x("arms", arm))
    piece("B", "base", "hands", "skin", mirror_x("hands", lambda s: ell("hand", 0.2, 0.2, 0.2, loc=(s * (BW / 2 + 0.11), 0, -0.52), seg=10, rings=8)))

    # apron: bib and skirt panel, a pocket, straps over the shoulders
    piece("B", "outfit", "apron", "accent", join("apron", [
        rbox("panel", 1.05, 0.12, 0.92, loc=(0, FRONT - 0.03, -0.2), bevel=0.05, taper=-0.06),
        rbox("bib", 0.7, 0.12, 0.5, loc=(0, FRONT - 0.02, 0.38), bevel=0.05),
        mirror_x("straps", lambda s: rbox("strap", 0.12, 0.1, 0.5, loc=(s * 0.3, FRONT + 0.1, 0.62), rot=(-38, 0, 0), bevel=0.03)),
    ]))
    piece("B", "outfit", "apron", "accentdark", rbox("pocket", 0.46, 0.1, 0.3, loc=(0, FRONT - 0.09, -0.3), bevel=0.04))

    # jacket: collar, zip, hem band
    def collar(s):
        return rbox("collar", 0.5, 0.12, 0.26, loc=(s * 0.3, FRONT - 0.0, 0.56), rot=(-10, 0, s * 26), bevel=0.05)

    jacket_trim = [mirror_x("collar", collar), cyl("hem", BW * 0.5, BW * 0.5, 0.2, loc=(0, 0, -0.56), seg=22, bevel=0.05)]
    piece("B", "outfit", "jacket", "maindark", join("trim", jacket_trim))
    piece("B", "outfit", "jacket", "accent", join("zip", [
        rbox("zip", 0.08, 0.08, 1.05, loc=(0, FRONT - 0.03, -0.02), bevel=0.02),
        ell("pull", 0.07, 0.05, 0.09, loc=(0, FRONT - 0.08, 0.34), seg=8, rings=6),
    ]))
    piece("B", "outfit", "flightjacket", "maindark", join("trim", [
        mirror_x("collar", collar), cyl("hem", BW * 0.5, BW * 0.5, 0.2, loc=(0, 0, -0.56), seg=22, bevel=0.05),
        rbox("zip", 0.08, 0.08, 0.9, loc=(0, FRONT - 0.03, -0.1), bevel=0.02),
    ]))
    piece("B", "outfit", "flightjacket", "accent", join("scarf", [
        torus("scarf", 0.5, 0.2, loc=(0, 0, 0.66), scale=(1.1, 0.95, 0.8), seg=20, tube=8),
        drop("end", 0.2, 0.08, 0.2, tail=3.0, loc=(0.3, FRONT - 0.06, 0.56), rot=(4, -8, 0), seg=8, rings=6, power=0.5),
    ]))

    # vest and cardigan: open front panels; the cardigan carries a book
    def panel(s):
        return rbox("panel", 0.5, 0.14, 1.08, loc=(s * 0.44, FRONT - 0.0, 0.04), rot=(0, s * -8, 0), bevel=0.07, taper=-0.1)

    piece("B", "outfit", "vest", "accent", mirror_x("vest", panel))
    piece("B", "outfit", "cardigan", "accent", mirror_x("cardigan", panel))
    piece("B", "outfit", "cardigan", "accentdark", rbox("book", 0.2, 0.52, 0.66, loc=(-(BW / 2 + 0.2), -0.3, -0.5), rot=(0, 0, 12), bevel=0.04))
    piece("B", "outfit", "cardigan", "white", rbox("pages", 0.14, 0.46, 0.6, loc=(-(BW / 2 + 0.2), -0.34, -0.5), rot=(0, 0, 12), bevel=0.02))

    # chef coat: double row of buttons, a neckerchief
    buttons = [ell("btn", 0.075, 0.05, 0.075, loc=(x, FRONT - 0.02 + abs(z) * 0.05, z), seg=8, rings=6) for z in (0.34, 0.02, -0.3) for x in (-0.22, 0.22)]
    piece("B", "outfit", "chefcoat", "accent", join("chef", buttons + [
        torus("kerchief", 0.46, 0.13, loc=(0, 0, 0.66), scale=(1.1, 0.95, 0.8), seg=18, tube=8),
        drop("knot", 0.16, 0.08, 0.14, tail=2.0, loc=(0, FRONT - 0.02, 0.6), seg=8, rings=6),
    ]))

    # hoodie: hood resting on the back, pouch pocket, drawstrings
    piece("B", "outfit", "hoodie", "maindark", join("hoodie", [
        ell("hood", 0.62, 0.42, 0.44, loc=(0, 0.42, 0.6), rot=(18, 0, 0), seg=14, rings=10),
        rbox("pouch", 0.9, 0.12, 0.4, loc=(0, FRONT - 0.03, -0.32), bevel=0.08),
        cyl("hem", BW * 0.5, BW * 0.5, 0.18, loc=(0, 0, -0.58), seg=22, bevel=0.05),
    ]))
    piece("B", "outfit", "hoodie", "accent", mirror_x("cords", lambda s: join("cord", [
        capsule("cord", 0.035, 0.34, loc=(s * 0.16, FRONT - 0.03, 0.34), seg=6, rings=4),
        ell("tip", 0.06, 0.06, 0.07, loc=(s * 0.16, FRONT - 0.04, 0.14), seg=8, rings=6),
    ])))

    # armor: breastplate, pauldrons, belt
    piece("B", "outfit", "armor", "steel", join("armor", [
        rbox("plate", 1.2, 0.24, 0.86, loc=(0, FRONT + 0.03, 0.14), bevel=0.11, segs=3, taper=0.08),
        mirror_x("pauldrons", lambda s: ell("pauldron", 0.4, 0.4, 0.34, loc=(s * (BW / 2 + 0.08), 0, 0.46), seg=12, rings=8)),
    ]))
    piece("B", "outfit", "armor", "accent", join("trim", [
        cyl("belt", BW * 0.49, BW * 0.49, 0.2, loc=(0, 0, -0.42), seg=22, bevel=0.04),
        star("badge", 0.2, 0.09, 0.06, loc=(0, FRONT - 0.1, 0.2)),
    ]))

    # robe: flared skirt, a sash
    piece("B", "outfit", "robe", "maindark", cyl("hem", 1.06, 0.72, 0.82, loc=(0, 0, -0.46), seg=24, bevel=0.06))
    piece("B", "outfit", "robe", "accent", join("sash", [
        cyl("sash", 0.76, 0.74, 0.2, loc=(0, 0, -0.02), seg=22, bevel=0.04),
        rbox("clasp", 0.24, 0.1, 0.26, loc=(0, FRONT - 0.12, -0.02), bevel=0.05),
    ]))

    # suit: chest panel, backpack, hose
    piece("B", "outfit", "suit", "accent", join("panel", [
        rbox("panel", 0.74, 0.14, 0.46, loc=(0, FRONT - 0.02, 0.2), bevel=0.06),
        cyl("belt", BW * 0.49, BW * 0.49, 0.16, loc=(0, 0, -0.44), seg=22, bevel=0.04),
    ]))
    piece("B", "outfit", "suit", "white", join("lights", [ell("light", 0.07, 0.05, 0.07, loc=(x, FRONT - 0.1, 0.26), seg=8, rings=6) for x in (-0.2, 0.0, 0.2)]))
    piece("B", "outfit", "suit", "steel", rbox("pack", 1.0, 0.5, 1.1, loc=(0, BD / 2 + 0.2, 0.06), bevel=0.14))

    # stage: lapels, a star, a microphone in hand
    def lapel(s):
        return rbox("lapel", 0.36, 0.12, 0.92, loc=(s * 0.34, FRONT - 0.0, 0.16), rot=(0, 0, s * -14), bevel=0.05, taper=0.35)

    piece("B", "outfit", "stage", "accent", join("stage", [
        mirror_x("lapels", lapel),
        star("emblem", 0.2, 0.09, 0.06, loc=(0, FRONT - 0.08, -0.34)),
    ]))
    piece("B", "outfit", "stage", "ink", capsule("handle", 0.06, 0.36, loc=(BW / 2 + 0.11, -0.16, -0.4), rot=(-40, 0, 0), seg=8, rings=6))
    piece("B", "outfit", "stage", "steel", ell("mic", 0.15, 0.15, 0.17, loc=(BW / 2 + 0.11, -0.36, -0.16), seg=12, rings=8))


# ---------------------------------------------------------------------------------------------
# legs
# ---------------------------------------------------------------------------------------------

LW, LD, LH = LEGS
FLOOR = -LH / 2


def build_legs():
    piece("L", "base", "hips", "maindark", join("hips", [
        rbox("hips", LW * 0.98, LD * 0.98, 0.5, loc=(0, 0, 0.26), bevel=0.2, segs=3),
        mirror_x("legs", lambda s: capsule("leg", 0.3, 0.3, loc=(s * 0.33, 0, -0.12), seg=12, rings=8)),
    ]))

    def shoe(name, role, make, extra=None):
        piece("L", "shoes", name, role, mirror_x(name, make))
        if extra:
            piece("L", "shoes", name, extra[0], mirror_x(name + "x", extra[1]))

    shoe("plain", "maindark", lambda s: ell("shoe", 0.32, 0.56, 0.2, loc=(s * 0.33, -0.16, FLOOR + 0.2), seg=12, rings=8))
    shoe("sneakers", "accent", lambda s: ell("shoe", 0.33, 0.58, 0.24, loc=(s * 0.33, -0.18, FLOOR + 0.26), seg=14, rings=8),
         ("sole", lambda s: ell("sole", 0.35, 0.61, 0.11, loc=(s * 0.33, -0.18, FLOOR + 0.1), seg=14, rings=6)))
    shoe("boots", "leatherdark", lambda s: join("boot", [
        ell("toe", 0.33, 0.5, 0.27, loc=(s * 0.33, -0.2, FLOOR + 0.27), seg=12, rings=8),
        cyl("shaft", 0.33, 0.35, 0.42, loc=(s * 0.33, 0.02, FLOOR + 0.42), seg=14, bevel=0.04),
    ]), ("accent", lambda s: torus("cuff", 0.33, 0.07, loc=(s * 0.33, 0.02, FLOOR + 0.62), seg=14, tube=6)))
    shoe("clogs", "leather", lambda s: join("clog", [
        ell("toe", 0.35, 0.44, 0.28, loc=(s * 0.33, -0.28, FLOOR + 0.24), seg=12, rings=8),
        rbox("heel", 0.6, 0.7, 0.2, loc=(s * 0.33, 0.06, FLOOR + 0.1), bevel=0.07),
    ]))
    shoe("loafers", "leatherdark", lambda s: ell("shoe", 0.32, 0.56, 0.2, loc=(s * 0.33, -0.17, FLOOR + 0.2), seg=12, rings=8),
         ("accent", lambda s: rbox("bar", 0.44, 0.16, 0.08, loc=(s * 0.33, -0.34, FLOOR + 0.36), bevel=0.03)))
    shoe("greaves", "steel", lambda s: join("greave", [
        ell("toe", 0.33, 0.52, 0.22, loc=(s * 0.33, -0.2, FLOOR + 0.22), seg=12, rings=8),
        cyl("shin", 0.34, 0.37, 0.5, loc=(s * 0.33, 0.0, FLOOR + 0.5), seg=14, bevel=0.05),
        ell("knee", 0.2, 0.14, 0.2, loc=(s * 0.33, -0.32, FLOOR + 0.66), seg=10, rings=6),
    ]))
    shoe("moonboots", "white", lambda s: join("moon", [
        ell("toe", 0.38, 0.6, 0.3, loc=(s * 0.33, -0.16, FLOOR + 0.3), seg=14, rings=8),
        cyl("shaft", 0.36, 0.38, 0.3, loc=(s * 0.33, 0.04, FLOOR + 0.5), seg=14, bevel=0.05),
    ]), ("accent", lambda s: torus("stripe", 0.38, 0.06, loc=(s * 0.33, 0.04, FLOOR + 0.5), seg=14, tube=6)))


# ---------------------------------------------------------------------------------------------
# the twelve looks (mirrors games/build-a-chibi/src/shared/Roster.luau, for previews only)
# ---------------------------------------------------------------------------------------------

LOOKS = [
    ("mochi", (255, 224, 196), "bun", (120, 80, 50), "toque", "apron", (244, 214, 170), "clogs", (255, 252, 244)),
    ("kite", (240, 200, 160), "short", (60, 50, 45), "cap", "jacket", (120, 190, 230), "sneakers", (255, 200, 60)),
    ("quill", (255, 220, 190), "bob", (90, 60, 110), "glasses", "cardigan", (150, 120, 90), "loafers", (200, 60, 60)),
    ("miso", (230, 180, 140), "tied", (40, 35, 35), "bandana", "chefcoat", (230, 120, 80), "clogs", (220, 60, 50)),
    ("pixel", (255, 214, 180), "spiky", (255, 150, 40), "headset", "hoodie", (110, 220, 150), "sneakers", (255, 80, 160)),
    ("nimbus", (200, 150, 110), "short", (240, 240, 245), "aviator", "flightjacket", (200, 210, 235), "boots", (250, 120, 60)),
    ("bramble", (245, 205, 170), "short", (150, 90, 50), "helmet", "armor", (120, 150, 110), "greaves", (200, 50, 50)),
    ("tempo", (160, 110, 80), "mohawk", (255, 60, 90), "none", "vest", (240, 90, 120), "sneakers", (40, 40, 48)),
    ("taffy", (255, 226, 205), "twin", (255, 150, 190), "none", "apron", (250, 170, 200), "loafers", (120, 80, 60)),
    ("ember", (235, 200, 175), "long", (255, 120, 40), "witch", "robe", (170, 90, 200), "boots", (255, 190, 60)),
    ("comet", (225, 180, 150), "short", (50, 50, 70), "bubble", "suit", (90, 100, 180), "moonboots", (255, 120, 40)),
    ("echo", (250, 215, 190), "long", (90, 60, 200), "star", "stage", (255, 210, 90), "boots", (255, 110, 170)),
]

# Hair that a hat replaces rather than sits on.
HAT_HIDES_HAIR = {"helmet", "aviator"}


def shade(c, amount):
    target = 255 if amount >= 0 else 0
    k = abs(amount)
    return tuple(v + (target - v) * k for v in c)


def role_color(role, look):
    _, skin, _, hair, hat, outfit, main, _, accent = look
    table = {
        "skin": skin, "hair": hair, "main": main, "accent": accent,
        "maindark": shade(main, -0.3), "accentdark": shade(accent, -0.25),
        "sleeve": shade((250, 248, 244) if outfit in ("chefcoat", "suit") else main, -0.08),
        "torso": (250, 248, 244) if outfit in ("chefcoat", "suit") else main,
        "hatmain": shade(main, -0.35),
        "white": (250, 248, 244), "ink": (26, 24, 30), "steel": (170, 176, 188),
        "leather": (92, 62, 44), "leatherdark": (64, 43, 31), "sole": (240, 238, 232),
        "blush": (255, 150, 150), "mouth": (150, 70, 70), "glass": (190, 225, 255),
    }
    return table[role]


def wanted(name, look):
    """Does character `look` use the piece called `name`?"""
    _, _, hair, _, hat, outfit, _, shoes, _ = look
    slot, rest = name.split("_", 1)
    group, rest = rest.split("_", 1)
    style = rest.split("__")[0]
    if group in ("base", "face"):
        return True
    if group == "hair":
        return style == hair and hat not in HAT_HIDES_HAIR
    if group == "hat":
        return style == hat
    if group == "outfit":
        return style == outfit
    if group == "shoes":
        return style == shoes
    return False


# ---------------------------------------------------------------------------------------------
# outputs
# ---------------------------------------------------------------------------------------------

def tri_count(obj):
    return sum(len(p.vertices) - 2 for p in obj.data.polygons)


def material(rgb, glass=False, metal=False):
    key = f"m_{int(rgb[0])}_{int(rgb[1])}_{int(rgb[2])}_{glass}_{metal}"
    mat = bpy.data.materials.get(key)
    if mat:
        return mat
    mat = bpy.data.materials.new(key)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    lin = [((c / 255) ** 2.2) for c in rgb]
    bsdf.inputs["Base Color"].default_value = (lin[0], lin[1], lin[2], 1)
    bsdf.inputs["Roughness"].default_value = 0.25 if metal else 0.55
    bsdf.inputs["Metallic"].default_value = 0.8 if metal else 0.0
    if glass:
        bsdf.inputs["Alpha"].default_value = 0.28
        mat.surface_render_method = "BLENDED"
    return mat


def render_previews(out_dir: Path):
    out_dir.mkdir(parents=True, exist_ok=True)
    scene = bpy.context.scene
    source = {obj.name: obj for _, obj in PIECES}
    for obj in source.values():
        obj.hide_render = True
    stack = {"L": 0.7, "B": 1.9, "H": 3.65}
    made = []
    for index, look in enumerate(LOOKS):
        col, row = index % 6, index // 6
        origin = Vector((col * 3.3, 0, 0)) + Vector((0, 0, 0))
        for name, src in source.items():
            if not wanted(name, look):
                continue
            role = name.split("__")[1]
            inst = bpy.data.objects.new(f"{look[0]}_{name}", src.data.copy())
            inst.location = origin + Vector((0, row * 40.0, stack[name[0]]))
            inst.data.materials.clear()
            inst.data.materials.append(material(role_color(role, look), glass=role == "glass", metal=role == "steel"))
            scene.collection.objects.link(inst)
            made.append(inst)
        base = cyl(f"base_{index}", 1.7, 1.7, 0.2, loc=tuple(origin + Vector((0, row * 40.0, 0.1))), seg=32, bevel=0.04)
        base.data.materials.append(material((255, 201, 77)))
        made.append(base)

    world = bpy.data.worlds.new("w")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs[0].default_value = (0.62, 0.72, 0.86, 1)
    world.node_tree.nodes["Background"].inputs[1].default_value = 0.9
    scene.world = world
    floor = rbox("floor", 60, 120, 0.2, loc=(8, 20, -0.1), bevel=0)
    floor.data.materials.append(material((235, 228, 215)))

    def light(kind, loc, rot, energy, size=1.0):
        data = bpy.data.lights.new(kind, kind)
        data.energy = energy
        data.use_shadow = False
        if kind == "AREA":
            data.size = size
        obj = bpy.data.objects.new(kind, data)
        obj.location = loc
        obj.rotation_euler = Euler(tuple(math.radians(a) for a in rot))
        scene.collection.objects.link(obj)

    light("SUN", (0, -10, 20), (52, 0, 28), 3.2)
    light("SUN", (0, -10, 20), (62, 0, -150), 1.0)

    cam_data = bpy.data.cameras.new("cam")
    cam_data.lens = 70
    cam = bpy.data.objects.new("cam", cam_data)
    scene.collection.objects.link(cam)
    scene.camera = cam
    scene.render.engine = "BLENDER_EEVEE"
    scene.render.image_settings.file_format = "PNG"
    scene.view_settings.view_transform = "Standard"

    def shoot(name, target, distance, yaw, pitch, res):
        t = Vector(target)
        yaw_r, pitch_r = math.radians(yaw), math.radians(pitch)
        cam.location = t + Vector((math.sin(yaw_r) * math.cos(pitch_r), -math.cos(yaw_r) * math.cos(pitch_r), math.sin(pitch_r))) * distance
        cam.rotation_euler = (t - cam.location).to_track_quat("-Z", "Y").to_euler()
        scene.render.resolution_x, scene.render.resolution_y = res
        scene.render.filepath = str(out_dir / name)
        bpy.ops.render.render(write_still=True)

    shoot("lineup_a.png", (8.25, 0, 3.0), 34, 0, 8, (1900, 760))
    shoot("lineup_b.png", (8.25, 40, 3.0), 34, 0, 8, (1900, 760))
    shoot("side_a.png", (8.25, 0, 3.0), 34, 152, 10, (1900, 760))
    shoot("side_b.png", (8.25, 40, 3.0), 34, 152, 10, (1900, 760))
    for row in range(2):
        for third in range(2):
            x = 3.3 + third * 9.9
            shoot(f"close_{row}{third}.png", (x, row * 40.0, 2.9), 17, 18 if third == 0 else -18, 7, (1700, 900))

    for obj in made + [floor]:
        bpy.data.objects.remove(obj, do_unlink=True)
    for obj in source.values():
        obj.hide_render = False


def render_art(out_dir: Path):
    """Store art from the same meshes: an icon and a key image. Drafts for Joel to judge; the
    recipe wants real gameplay in the thumbnails, so these are the icon and a banner at most."""
    out_dir.mkdir(parents=True, exist_ok=True)
    scene = bpy.context.scene
    source = {obj.name: obj for _, obj in PIECES}
    for obj in source.values():
        obj.hide_render = True
    stack = {"L": 0.7, "B": 1.9, "H": 3.65}
    made = []

    def place(look, origin, yaw=0.0, with_base=True):
        turn = Matrix.Rotation(math.radians(yaw), 4, "Z")
        for name, src in source.items():
            if not wanted(name, look):
                continue
            role = name.split("__")[1]
            inst = bpy.data.objects.new(f"art_{look[0]}_{name}", src.data.copy())
            inst.matrix_world = Matrix.Translation(Vector(origin)) @ turn @ Matrix.Translation(Vector((0, 0, stack[name[0]])))
            inst.data.materials.clear()
            inst.data.materials.append(material(role_color(role, look), glass=role == "glass", metal=role == "steel"))
            scene.collection.objects.link(inst)
            made.append(inst)
        if with_base:
            base = cyl("artbase", 1.7, 1.7, 0.2, loc=(origin[0], origin[1], origin[2] + 0.1), seg=48, bevel=0.04)
            base.data.materials.append(material((255, 201, 77)))
            made.append(base)

    def clear():
        for obj in made:
            bpy.data.objects.remove(obj, do_unlink=True)
        made.clear()

    world = bpy.data.worlds.new("art")
    world.use_nodes = True
    scene.world = world
    bg = world.node_tree.nodes["Background"]
    bg.inputs[1].default_value = 0.75
    for kind, rot, energy in (("SUN", (50, 0, 30), 2.3), ("SUN", (60, 0, -140), 0.7)):
        data = bpy.data.lights.new(kind, kind)
        data.energy = energy
        data.use_shadow = False
        obj = bpy.data.objects.new("artlight", data)
        obj.rotation_euler = Euler(tuple(math.radians(a) for a in rot))
        scene.collection.objects.link(obj)
    cam_data = bpy.data.cameras.new("artcam")
    cam = bpy.data.objects.new("artcam", cam_data)
    scene.collection.objects.link(cam)
    scene.camera = cam
    scene.render.engine = "BLENDER_EEVEE"
    scene.render.image_settings.file_format = "PNG"
    scene.view_settings.view_transform = "Standard"

    def shoot(name, target, distance, yaw, pitch, res, lens):
        cam_data.lens = lens
        t = Vector(target)
        yaw_r, pitch_r = math.radians(yaw), math.radians(pitch)
        cam.location = t + Vector((math.sin(yaw_r) * math.cos(pitch_r), -math.cos(yaw_r) * math.cos(pitch_r), math.sin(pitch_r))) * distance
        cam.rotation_euler = (t - cam.location).to_track_quat("-Z", "Y").to_euler()
        scene.render.resolution_x, scene.render.resolution_y = res
        scene.render.filepath = str(out_dir / name)
        bpy.ops.render.render(write_still=True)

    by_key = {look[0]: look for look in LOOKS}

    def backdrop(rgb, y):
        """A flat, self-lit wall behind the scene. Coloring the world instead tints every
        character with the background color."""
        mat = bpy.data.materials.new("backdrop")
        mat.use_nodes = True
        bsdf = mat.node_tree.nodes.get("Principled BSDF")
        lin = [(c / 255) ** 2.2 for c in rgb]
        bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
        bsdf.inputs["Emission Color"].default_value = (lin[0], lin[1], lin[2], 1)
        bsdf.inputs["Emission Strength"].default_value = 1.0
        wall = rbox("backdrop", 400, 0.2, 400, loc=(0, y, 0), bevel=0)
        wall.data.materials.append(mat)
        made.append(wall)

    bg.inputs[0].default_value = (0.8, 0.8, 0.8, 1)

    # Icon: one head, three-quarter view, a gold ring behind it, flat pad orange.
    backdrop((255, 138, 61), 9)
    # The baker: a white hat and brown hair hold against the orange where the witch did not.
    place(by_key["mochi"], (0, 0, 0), yaw=-24, with_base=False)
    ring = torus("ring", 2.05, 0.2, loc=(0, 1.9, 4.1), rot=(90, 0, 0), seg=64, tube=14)
    ring.data.materials.append(material((255, 201, 77)))
    made.append(ring)
    shoot("icon_512.png", (0.0, 0, 4.25), 13.0, 0, 3, (512, 512), 85)
    clear()

    # Key image: all twelve in two rows, the back row raised so every face shows.
    backdrop((96, 140, 214), 30)
    floor = rbox("artfloor", 90, 60, 0.2, loc=(0, 10, -0.1), bevel=0)
    floor.data.materials.append(material((250, 214, 150)))
    order_front = ["kite", "taffy", "mochi", "ember", "pixel", "quill"]
    order_back = ["bramble", "miso", "comet", "echo", "nimbus", "tempo"]
    for i, key in enumerate(order_front):
        x = (i - 2.5) * 3.5
        place(by_key[key], (x, abs(i - 2.5) * 0.5, 0), yaw=-(i - 2.5) * 5)
    step = rbox("artstep", 30, 5, 3.3, loc=(0, 6.0, 1.65), bevel=0.2)
    step.data.materials.append(material((255, 138, 61)))
    for i, key in enumerate(order_back):
        # Half a place over, and high enough that every face clears the row in front.
        x = (i - 2.5) * 3.9
        place(by_key[key], (x, 5.6 + abs(i - 2.5) * 0.3, 3.3), yaw=-(i - 2.5) * 5)
    shoot("key_1920x1080.png", (0, 2.4, 4.6), 40, 0, 6, (1920, 1080), 60)
    clear()
    for obj in (floor, step):
        bpy.data.objects.remove(obj, do_unlink=True)
    for obj in source.values():
        obj.hide_render = False


def add_anchors():
    for slot, at in SLOT_ANCHOR.items():
        name = {"H": "head", "B": "body", "L": "legs"}[slot]
        piece("A", "anchor", name, "ink", rbox("anchor", 0.2, 0.2, 0.2, bevel=0))
        PIECES[-1][1].location = at
        piece("A", "front", name, "ink", rbox("front", 0.2, 0.2, 0.2, bevel=0))
        PIECES[-1][1].location = at + Vector((0, -FRONT_GAP, 0))
        piece("A", "up", name, "ink", rbox("up", 0.2, 0.2, 0.2, bevel=0))
        PIECES[-1][1].location = at + Vector((0, 0, FRONT_GAP))


def export(fbx_path: Path, report_path: Path | None):
    add_anchors()
    report = []
    for slot, obj in PIECES:
        if slot in SLOT_ANCHOR:
            obj.location = SLOT_ANCHOR[slot]
        # Bake the location into the mesh: every object leaves here with an identity transform.
        obj.data.transform(Matrix.Translation(obj.location))
        obj.location = (0, 0, 0)
        bm = bmesh.new()
        bm.from_mesh(obj.data)
        bmesh.ops.triangulate(bm, faces=bm.faces[:])
        bm.to_mesh(obj.data)
        bm.free()
        obj.data.materials.clear()
        obj.data.materials.append(material((200, 200, 200)))
        bbox = [Vector(c) for c in obj.bound_box]
        size = [max(c[i] for c in bbox) - min(c[i] for c in bbox) for i in range(3)]
        report.append({"name": obj.name, "tris": tri_count(obj), "size": [round(s, 3) for s in size]})
    for obj in bpy.context.scene.objects:
        obj.select_set(obj.type == "MESH")
    fbx_path.parent.mkdir(parents=True, exist_ok=True)
    total = sum(r["tris"] for r in report)
    worst = max(report, key=lambda r: r["tris"])
    print(f"KIT pieces={len(report)} tris_total={total} worst={worst['name']}:{worst['tris']} -> {fbx_path}")
    if report_path:
        report_path.write_text(json.dumps({"anchor_gap": ANCHOR_GAP, "front_gap": FRONT_GAP, "pieces": report}, indent=1))
    if fbx_path.suffix.lower() == ".glb":
        # One file, one mesh node per piece. Colors are set in the game, so no materials.
        bpy.ops.export_scene.gltf(
            filepath=str(fbx_path),
            export_format="GLB",
            use_selection=True,
            export_apply=True,
            export_yup=True,
            export_materials="NONE",
            export_animations=False,
            export_cameras=False,
            export_lights=False,
        )
        return
    # The studio's Roblox FBX preset (Q:\PFS-Media PIPELINE-3D.md section 4.2).
    bpy.ops.export_scene.fbx(
        filepath=str(fbx_path),
        use_selection=True,
        global_scale=1.0,
        apply_scale_options="FBX_SCALE_UNITS",
        axis_forward="-Z",
        axis_up="Y",
        apply_unit_scale=True,
        bake_space_transform=True,
        mesh_smooth_type="OFF",
        use_mesh_modifiers=True,
        use_tspace=False,
        add_leaf_bones=False,
        bake_anim=False,
        object_types={"MESH"},
    )


def main():
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    opts = dict(zip(argv[::2], argv[1::2]))
    for obj in list(bpy.data.objects):
        bpy.data.objects.remove(obj, do_unlink=True)
    build_head()
    build_hair()
    build_hats()
    build_body()
    build_legs()
    per_look = []
    for look in LOOKS:
        per_look.append((look[0], sum(tri_count(obj) for _, obj in PIECES if wanted(obj.name, look))))
    print("KIT built", len(PIECES), "pieces; tris per figure:", ", ".join(f"{k}={v}" for k, v in per_look))
    if "--preview" in opts:
        render_previews(Path(opts["--preview"]))
    if "--art" in opts:
        render_art(Path(opts["--art"]))
    if "--export" in opts:
        export(Path(opts["--export"]), Path(opts["--report"]) if "--report" in opts else None)


main()
