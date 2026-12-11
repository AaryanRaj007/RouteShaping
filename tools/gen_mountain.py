#!/usr/bin/env python3
"""Builds the mountain from a seed: heights and texture paint here, then Godot
imports them into terrain_data/mountain and writes scenes/mountain.tscn.

    python/.venv/bin/python tools/gen_mountain.py --seed 1
    python/.venv/bin/python tools/gen_mountain.py --seed 3 --force   # replace it

--force moves the old terrain to terrain_data/mountain_backup_N first.
--preview only generates, checks the routes and writes a shaded picture.
"""
import argparse
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_mountain as check

HALF = check.HALF
SIZE = 2 * HALF

# Layout, metres. Angles are measured from the summit: 0 = +x, 90 = +z, spawn is at about 225.
SPAWN = (-210.0, -210.0)
SUMMIT = (70.0, 70.0)
PEAK = 185.0          # height of the main cone
RISE = 154.0          # summit above the start pad, every seed is scaled to this
FOOT_RADIUS = 455.0   # where the cone reaches the valley floor
PLATEAU = 11.0        # summit plateau radius
WALL_AT = 238.0       # edge walls start this far from the centre
# [radius, from angle, to angle, step height, width of the face]
CLIFFS = [[170.0, 196, 256, 20.0, 8.0], [85.0, 202, 284, 16.0, 7.0], [190.0, 20, 70, 18.0, 8.0]]
FACES = [[130.0, 140, 180, 9.0, 24.0], [110.0, 300, 350, 9.0, 24.0], [60.0, 60, 130, 8.0, 20.0]]
SHOULDERS = [[150, 110.0, 24.0], [305, 160.0, 28.0], [232, 250.0, 26.0]]  # angle, radius, size
GULLIES = [[181, 6.0], [263, 6.0], [335, 5.0], [100, 5.0]]                 # angle, depth
BOULDERS = (252, 245.0, 26.0)   # angle, radius from summit, field size
MUD_PIT = (214, 268.0, 17.0)


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def noise(rng, x, z, wavelength):
    """Gradient noise, about -1..1."""
    grid = int(SIZE / wavelength) + 8
    angle = rng.uniform(0, 2 * math.pi, (grid, grid))
    gx, gz = np.cos(angle), np.sin(angle)
    u = (x + HALF) / wavelength + 3 + rng.uniform()
    v = (z + HALF) / wavelength + 3 + rng.uniform()
    u, v = np.clip(u, 0, grid - 2.001), np.clip(v, 0, grid - 2.001)
    i, j = u.astype(int), v.astype(int)
    fu, fv = u - i, v - j
    dot = lambda di, dj: gx[j + dj, i + di] * (fu - di) + gz[j + dj, i + di] * (fv - dj)
    ease = lambda t: t * t * t * (t * (t * 6 - 15) + 10)
    a = dot(0, 0) + (dot(1, 0) - dot(0, 0)) * ease(fu)
    b = dot(0, 1) + (dot(1, 1) - dot(0, 1)) * ease(fu)
    return 1.5 * (a + (b - a) * ease(fv))


def in_sector(angle, start, stop, fade=7.0):
    mid, half = (start + stop) / 2.0, (stop - start) / 2.0
    off = np.abs((angle - mid + 180.0) % 360.0 - 180.0)
    return 1.0 - smooth(half - fade, half + fade, off)


def polar(centre, angle, radius):
    return (centre[0] + radius * math.cos(math.radians(angle)), centre[1] + radius * math.sin(math.radians(angle)))


def generate(seed):
    rng = np.random.default_rng(seed)
    axis = np.arange(SIZE) - HALF
    x, z = np.meshgrid(axis.astype(float), axis.astype(float))
    jitter = lambda spread: rng.uniform(-spread, spread)
    summit = (round(SUMMIT[0] + jitter(15)), round(SUMMIT[1] + jitter(15)))
    spawn = (round(SPAWN[0] + jitter(10)), round(SPAWN[1] + jitter(10)))
    turn = jitter(8)  # rotates cliffs, gullies and shoulders a little

    # Main cone, warped so ridges and valleys are not straight, with a few big spurs.
    wx = x + 20 * noise(rng, x, z, 130) + 6 * noise(rng, x, z, 45) - summit[0]
    wz = z + 20 * noise(rng, x, z, 130) + 6 * noise(rng, x, z, 45) - summit[1]
    r = np.hypot(wx, wz)
    angle = np.degrees(np.arctan2(wz, wx))
    p3, p7 = jitter(3.1), jitter(3.1)
    spurs = lambda a: 0.13 * np.sin(np.radians(3 * a) + p3) + 0.06 * np.sin(np.radians(7 * a) + p7)
    # Spurs everywhere, but the same reach towards the spawn on every seed, so the climb is the same height.
    reach = FOOT_RADIUS * (1.0 + spurs(angle) - spurs(225.0) * in_sector(angle, 180.0, 270.0, 40.0))
    h = PEAK * np.clip(1.0 - r / reach, 0.0, 1.0) ** 1.03

    inside = smooth(PLATEAU, 55.0, r)  # keeps the top clean
    for a, depth in GULLIES:
        off = np.radians((angle - (a + turn + jitter(5)) + 180.0) % 360.0 - 180.0) * r
        h -= depth * np.exp(-((off / 11.0) ** 2)) * smooth(50.0, 90.0, r) * (1.0 - smooth(230.0, 300.0, r))
    for radius, a, b, step, width in CLIFFS + FACES:
        edge = radius + 9 * noise(rng, x, z, 50)
        face = 1.0 - smooth(edge - width / 2, edge + width / 2, r)
        spread = 1.0 - smooth(edge - 45.0, edge + 45.0, r)  # same step, gently: no net height change
        h += step * (face - spread) * in_sector(angle, a + turn, b + turn)

    # Ridged noise for crests and eroded flanks, then finer roughness.
    ridged = (1.0 - np.abs(noise(rng, wx + summit[0], wz + summit[1], 105))) ** 2
    h += (ridged - 0.55) * 5.5 * inside
    h += noise(rng, x, z, 42) * 1.4 * inside + noise(rng, x, z, 17) * 0.5 * inside + noise(rng, x, z, 7) * 0.12

    for a, radius, size in SHOULDERS:  # flat benches
        px, pz = polar(summit, a + turn, radius)
        d = np.hypot(x - px, z - pz)
        level = h[int(pz) + HALF, int(px) + HALF]
        h += (level - h) * (1.0 - smooth(size * 0.4, size, d)) * 0.9

    # Humps low down, and two kickers facing the summit.
    for _ in range(14):
        px, pz = polar(summit, rng.uniform(190, 262), rng.uniform(215, 330))
        d2 = (x - px) ** 2 + (z - pz) ** 2
        h += rng.uniform(0.8, 1.7) * np.exp(-d2 / (2 * rng.uniform(2.8, 4.0) ** 2))
    for a, radius in [(206, 235.0), (243, 200.0)]:
        px, pz = polar(summit, a + turn, radius)
        d = math.hypot(summit[0] - px, summit[1] - pz)
        ux, uz = (summit[0] - px) / d, (summit[1] - pz) / d
        along = (x - px) * ux + (z - pz) * uz
        across = -(x - px) * uz + (z - pz) * ux
        ramp = np.where(along <= 8.0, np.clip(along / 8.0, 0, 1) ** 1.5, np.clip(9.5 - along, 0, 1.5) / 1.5)
        h += 1.4 * ramp * (1.0 - smooth(3.0, 4.5, np.abs(across)))

    bx, bz = polar(summit, BOULDERS[0] + turn, BOULDERS[1])
    boulders = 1.0 - smooth(BOULDERS[2] * 0.8, BOULDERS[2] * 1.1, np.hypot(x - bx, z - bz))
    for _ in range(110):
        a, d = rng.uniform(0, 2 * math.pi), BOULDERS[2] * math.sqrt(rng.uniform())
        px, pz = bx + d * math.cos(a), bz + d * math.sin(a)
        d2 = (x - px) ** 2 + (z - pz) ** 2
        h += rng.uniform(0.3, 0.8) * np.exp(-d2 / (2 * rng.uniform(0.8, 1.3) ** 2))

    mx, mz = polar(summit, MUD_PIT[0] + turn, MUD_PIT[1])
    pit = 1.0 - smooth(MUD_PIT[2] * 0.55, MUD_PIT[2], np.hypot(x - mx, z - mz) + 3 * noise(rng, x, z, 12))
    level = h[int(mz) + HALF, int(mx) + HALF]
    h += (level - 0.9 - h) * pit

    # Flat summit and flat start.
    ground = float(h[spawn[1] + HALF, spawn[0] + HALF])
    d = np.hypot(x - summit[0], z - summit[1])
    top = float(np.mean(h[(d > 14.0) & (d < 20.0)])) + 4.0  # just above what surrounds it
    h += (top - h) * (1.0 - smooth(PLATEAU, PLATEAU + 18.0, d))
    h += (ground - h) * (1.0 - smooth(9.0, 36.0, np.hypot(x - spawn[0], z - spawn[1])))
    h = (h - ground) * (RISE / (top - ground))

    # The flag has to be visible from the start: shave whatever pokes into that line of sight.
    d = math.hypot(summit[0] - spawn[0], summit[1] - spawn[1])
    ux, uz = (summit[0] - spawn[0]) / d, (summit[1] - spawn[1]) / d
    along = (x - spawn[0]) * ux + (z - spawn[1]) * uz
    across = np.abs(-(x - spawn[0]) * uz + (z - spawn[1]) * ux)
    eye, flag = 6.0, RISE + check.FLAG_HEIGHT
    line = eye + (flag - eye) * np.clip((along + 13.0) / (d + 13.0), 0.0, 1.0)  # camera sits 13 m behind
    cut = np.maximum(h - (line - 2.0), 0.0) * (1.0 - smooth(8.0, 22.0, across))
    h -= cut * smooth(22.0, 50.0, along) * (1.0 - smooth(d - 40.0, d - 22.0, along))

    # Rock wall around the edge.
    out = np.maximum(np.abs(x), np.abs(z)) - WALL_AT
    h += np.clip(out * 2.2, 0.0, 17.0)

    control, surface = paint(rng, x, z, h, RISE, pit, boulders, np.hypot(x - spawn[0], z - spawn[1]))
    return h.astype(np.float32), control, surface, spawn, summit


def paint(rng, x, z, h, peak, pit, boulders, from_start):
    """Textures by height and slope. Ids: 0 dirt, 1 grass, 2 rock, 3 mud."""
    slope = check.slope_deg(check.box_blur(h, 1))
    wobble = noise(rng, x, z, 24) + 0.5 * noise(rng, x, z, 9)
    alt = h / peak + 0.05 * wobble
    steep = slope + 2.5 * wobble
    dirt = np.maximum(smooth(17.0, 23.0, steep), smooth(0.34, 0.46, alt))
    rock = np.maximum(smooth(30.0, 35.0, steep), smooth(0.70, 0.78, alt))
    rock = np.maximum(rock, boulders)
    hollow = check.box_blur(h, 6) - h
    wet = smooth(0.25, 0.55, hollow + 0.1 * wobble) * (1.0 - smooth(0.14, 0.20, alt)) * (1.0 - smooth(9.0, 13.0, slope))
    mud = np.maximum(wet * smooth(40.0, 60.0, from_start), pit)  # no puddle ring round the start pad

    base = np.where(dirt > 0.5, 0, 1)
    over = np.zeros_like(base)
    blend = np.where(dirt > 0.5, 0.0, dirt)  # grass with some dirt over it
    over = np.where(dirt > 0.5, 1, over)     # or dirt with some grass over it
    blend = np.where(dirt > 0.5, 1.0 - dirt, blend)
    stony = rock > 0.02
    base = np.where(stony, np.where(dirt > 0.5, 0, 1), base)
    over = np.where(stony, 2, over)
    blend = np.where(stony, rock, blend)
    muddy = mud > 0.02
    base = np.where(muddy, np.where(base == 3, 1, base), base)
    over = np.where(muddy, 3, over)
    blend = np.where(muddy, mud, blend)
    # Terrain3D draws black where base == overlay with blend > 0; none of the above does that.
    assert not np.any((base == over) & (blend > 0))
    word = (base.astype(np.uint32) << 27) | (over.astype(np.uint32) << 22) | ((blend * 255).astype(np.uint32) << 14)
    surface = np.where((blend * 255).astype(np.uint32) / 255.0 > 0.5, over, base).astype(np.uint8)
    return word, surface


def preview(h, surface, routes, spawn, summit, path):
    from PIL import Image, ImageDraw
    gz, gx = np.gradient(h.astype(float))
    light = np.clip((1.0 + 0.7 * gx + 0.7 * gz) / np.sqrt(1 + gx * gx + gz * gz) / 1.4, 0.25, 1.1)
    colors = np.array([[150, 112, 74], [96, 128, 56], [130, 126, 120], [70, 52, 40]], float)
    image = Image.fromarray(np.clip(colors[surface] * light[..., None], 0, 255).astype(np.uint8)[::-1])
    image = image.resize((1024, 1024))
    draw = ImageDraw.Draw(image)
    to = lambda px, pz: ((px + HALF) * 2, (HALF - pz) * 2)
    for i, route in enumerate(routes):
        draw.line([to(p[0], p[2]) for p in route["points"]], fill=[(255, 230, 0), (0, 220, 255), (255, 80, 200), (255, 255, 255)][i], width=3)
    for point, color in [(spawn, (40, 220, 40)), (summit, (230, 30, 20))]:
        cx, cz = to(*point)
        draw.ellipse([cx - 8, cz - 8, cx + 8, cz + 8], fill=color)
    image.save(path)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--preview", metavar="PNG", help="only generate, check and draw")
    parser.add_argument("--project", default=str(check.ROOT / "godot"))
    args = parser.parse_args()
    data = Path(args.project) / "terrain_data" / "mountain"
    if not args.preview and data.exists() and any(data.iterdir()) and not args.force:
        sys.exit("%s exists. Add --force to move it aside and build a new mountain." % data)

    h, control, surface, spawn, summit = generate(args.seed)
    print("seed %d" % args.seed)
    ok, routes = check.report(h.astype(float), surface, spawn, summit)
    if args.preview:
        preview(h, surface, routes, spawn, summit, args.preview)
        sys.exit(0 if ok else 1)

    with tempfile.TemporaryDirectory() as tmp:
        h.tofile(Path(tmp) / "height.bin")
        control.tofile(Path(tmp) / "control.bin")
        (Path(tmp) / "meta.json").write_text(json.dumps({"seed": args.seed, "spawn": spawn, "summit": summit}))
        run = subprocess.run([str(check.GODOT), "--headless", "--path", args.project, "-s", "res://tools/import_mountain.gd",
                              "--", "--in=" + tmp] + (["--force"] if args.force else []), capture_output=True, text=True)
        wanted = [l for l in run.stdout.splitlines() + run.stderr.splitlines() if l.startswith(("mountain", "SCRIPT", "old "))]
        print("\n".join(wanted))
        if run.returncode != 0 or not any(l.startswith("mountain scene") for l in wanted):
            sys.exit("import failed:\n" + run.stdout + run.stderr)
    (Path(args.project) / "terrain_data" / "mountain_routes.json").write_text(json.dumps(routes))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
