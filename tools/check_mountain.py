#!/usr/bin/env python3
"""Can the truck get up the mountain? Searches the heightmap for routes from the
spawn to the summit, using the truck's from-rest climb limits per surface.

    python/.venv/bin/python tools/check_mountain.py          # the real mountain, hand edits included

It reads the current terrain through Godot, prints the report and writes the
routes to godot/terrain_data/mountain_routes.json (the headless drive test follows them).
--project <dir> checks a copy of the Godot project instead.
This is a search over the map, not physics: tests/mountain_test.gd drives the routes.
"""
import argparse
import heapq
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
GODOT = ROOT / "tools" / "godot"
HALF = 256                      # world x = column - HALF, world z = row - HALF
CELL = 2                        # m, search grid (the truck is about 3 m wide)
CLIMB = [31.0, 29.0, 34.0, 23.0]  # from-rest limits, deg: dirt, grass, rock, mud
MARGIN = 3.0                    # deg kept in hand below those limits
SIDE_LIMIT = 24.0               # deg across the slope before it counts as tipping
DOWN_LIMIT = 32.0               # deg downhill
WALL = 45.0                     # deg, ground the truck must not touch with a wheel
CORRIDOR = 35.0                 # m, a "different" route keeps this far from the earlier ones
MAX_ROUTES = 4
FLAG_HEIGHT = 15.0              # m above the summit, the middle of the flag


def box_blur(a, r):
    pad = np.pad(a, r + 1, mode="edge")
    c = np.cumsum(np.cumsum(pad, axis=0), axis=1)
    k = 2 * r + 1
    out = c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]
    return out[: a.shape[0], : a.shape[1]] / (k * k)


def slope_deg(h):
    gz, gx = np.gradient(h)
    return np.degrees(np.arctan(np.hypot(gx, gz)))


def slope_report(h):
    s = slope_deg(h)[24:-24, 24:-24]  # without the edge walls
    bands = [(0, 10), (10, 25), (25, 30), (30, 45), (45, 90)]
    return "slopes (inside the walls): " + "  ".join(
        "%d-%d deg %.0f%%" % (a, b, 100 * np.mean((s >= a) & (s < b))) for a, b in bands)


def summit_visible(h, eye, top):
    """Is a straight line from eye (x, y, z) to top clear of the ground?"""
    for t in np.linspace(0.02, 0.97, 600):
        x, y, z = (eye[i] + (top[i] - eye[i]) * t for i in range(3))
        if h[int(round(z)) + HALF, int(round(x)) + HALF] > y:
            return False
    return True


class Grid:
    def __init__(self, h, surface):
        smooth = box_blur(h, 1)
        self.h = smooth[::CELL, ::CELL]
        self.n = self.h.shape[0]
        gz, gx = np.gradient(self.h, CELL)
        self.gx, self.gz = gx, gz
        self.surface = surface[::CELL, ::CELL]
        steep = slope_deg(smooth)[::CELL, ::CELL] > WALL
        near = steep.copy()
        for dz in (-1, 0, 1):
            for dx in (-1, 0, 1):
                near |= np.roll(np.roll(steep, dz, 0), dx, 1)
        self.blocked = near
        self.blocked[:2, :] = self.blocked[-2:, :] = self.blocked[:, :2] = self.blocked[:, -2:] = True

    def cell(self, x, z):
        return (int(round((z + HALF) / CELL)), int(round((x + HALF) / CELL)))

    def world(self, c):
        return (c[1] * CELL - HALF, float(self.h[c]), c[0] * CELL - HALF)

    def search(self, start, goal, goal_radius, closed):
        """Shortest drivable path (3D length) from start to within goal_radius of goal."""
        moves = [(dz, dx) for dz in (-2, -1, 0, 1, 2) for dx in (-2, -1, 0, 1, 2) if math.gcd(abs(dz), abs(dx)) == 1]
        moves = [(dz, dx, math.hypot(dz, dx) * CELL, dz / math.hypot(dz, dx), dx / math.hypot(dz, dx)) for dz, dx in moves]
        n = self.n
        h, gx, gz = self.h.tolist(), self.gx.tolist(), self.gz.tolist()
        surf = self.surface.tolist()
        blocked = (self.blocked | closed).tolist()
        up = [math.tan(math.radians(a - MARGIN)) for a in CLIMB]
        down = math.tan(math.radians(DOWN_LIMIT))
        side = math.tan(math.radians(SIDE_LIMIT))
        best = {start: 0.0}
        came = {}
        queue = [(0.0, start)]
        reach = (goal_radius / CELL) ** 2
        while queue:
            d, c = heapq.heappop(queue)
            if d > best[c]:
                continue
            if (c[0] - goal[0]) ** 2 + (c[1] - goal[1]) ** 2 <= reach:
                path = [c]
                while path[-1] in came:
                    path.append(came[path[-1]])
                return path[::-1], d
            z, x = c
            for dz, dx, length, uz, ux in moves:
                nz, nx = z + dz, x + dx
                if not (0 <= nz < n and 0 <= nx < n) or blocked[nz][nx]:
                    continue
                grade = (h[nz][nx] - h[z][x]) / length
                if grade > up[surf[nz][nx]] or grade < -down:
                    continue
                if abs(gx[nz][nx] * uz - gz[nz][nx] * ux) > side:
                    continue
                total = d + math.hypot(length, h[nz][nx] - h[z][x])
                if total < best.get((nz, nx), 1e18):
                    best[(nz, nx)] = total
                    came[(nz, nx)] = c
                    heapq.heappush(queue, (total, (nz, nx)))
        return None, 0.0


def find_routes(h, surface, spawn, summit):
    """Shortest route, then the shortest one that stays away from it, and so on."""
    grid = Grid(h, surface)
    start, goal = grid.cell(spawn[0], spawn[1]), grid.cell(summit[0], summit[1])
    rows, cols = np.mgrid[0: grid.n, 0: grid.n]
    xs, zs = cols * CELL - HALF, rows * CELL - HALF
    ends = (np.hypot(xs - spawn[0], zs - spawn[1]) < 60) | (np.hypot(xs - summit[0], zs - summit[1]) < 40)
    closed = np.zeros_like(grid.blocked)
    routes = []
    while len(routes) < MAX_ROUTES:
        path, length = grid.search(start, goal, 5.0, closed)
        if path is None:
            break
        points = [grid.world(c) for c in path]
        routes.append({"length": length, "points": points})
        for x, _, z in points[::3]:
            closed |= ((xs - x) ** 2 + (zs - z) ** 2 < CORRIDOR ** 2) & ~ends
    return routes


def describe(routes, summit):
    lines = ["routes to the summit: %d (counting up to %d, each at least %d m from the others between the ends)"
             % (len(routes), MAX_ROUTES, CORRIDOR)]
    for i, r in enumerate(routes):
        p = np.array(r["points"])
        climb = np.diff(p[:, 1])
        grade = np.degrees(np.arctan(climb / np.maximum(np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2])), 0.1)))
        near = p[np.argmin(np.abs(np.hypot(p[:, 0] - summit[0], p[:, 2] - summit[1]) - 90.0))]
        side = ["east", "north-east", "north", "north-west", "west", "south-west", "south", "south-east"]
        bearing = math.degrees(math.atan2(near[2] - summit[1], near[0] - summit[0]))
        lines.append("  route %d: %.0f m, climbs %.0f m, steepest %.0f deg, reaches the top from the %s"
                     % (i + 1, r["length"], climb[climb > 0].sum(), np.percentile(grade, 99), side[int((bearing + 22.5) // 45) % 8]))
    return "\n".join(lines)


def report(h, surface, spawn, summit):
    routes = find_routes(h, surface, spawn, summit)
    sx, sz = spawn
    tx, tz = summit
    ground = lambda x, z: float(h[int(round(z)) + HALF, int(round(x)) + HALF])
    d = math.hypot(tx - sx, tz - sz)
    eye = (sx - 13 * (tx - sx) / d, ground(sx, sz) + 6.0, sz - 13 * (tz - sz) / d)
    visible = summit_visible(h, eye, (tx, ground(tx, tz) + FLAG_HEIGHT, tz))
    shortest = min((r["length"] for r in routes), default=0.0)
    ok = len(routes) >= 2 and visible
    print("summit %.0f m above the spawn, %.0f m away in a straight line" % (ground(tx, tz) - ground(sx, sz), d))
    print("flag visible from the spawn camera:", "yes" if visible else "NO")
    print(slope_report(h))
    print(describe(routes, summit))
    print("shortest route %.0f m" % shortest)
    print("RESULT:", "PASS" if ok else "FAIL")
    return ok, routes


def load_from_godot(project):
    """Current heights and painted surface ids of terrain_data/mountain."""
    with tempfile.TemporaryDirectory() as tmp:
        out = subprocess.run([str(GODOT), "--headless", "--path", str(project), "-s", "res://tools/export_mountain.gd", "--", "--out=" + tmp],
                             capture_output=True, text=True)
        if not (Path(tmp) / "meta.json").exists():
            sys.exit("export failed:\n" + out.stdout + out.stderr)
        meta = json.loads((Path(tmp) / "meta.json").read_text())
        h = np.fromfile(Path(tmp) / "height.bin", dtype=np.float32).reshape(2 * HALF, 2 * HALF).astype(np.float64)
        surface = np.fromfile(Path(tmp) / "surface.bin", dtype=np.uint8).reshape(2 * HALF, 2 * HALF)
    return h, surface, meta


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--project", default=str(ROOT / "godot"))
    args = parser.parse_args()
    h, surface, meta = load_from_godot(args.project)
    ok, routes = report(h, surface, meta["spawn"], meta["summit"])
    (Path(args.project) / "terrain_data" / "mountain_routes.json").write_text(json.dumps(routes))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
