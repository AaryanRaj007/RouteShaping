#!/usr/bin/env python3
"""Drivable distance to the flag from every point of the mountain: the RL progress
reward (godot/scripts/rl_reward.gd) and the route-direction observation read it.

    python/.venv/bin/python tools/route_field.py      # after any change to the mountain

Same grid and move rule as tools/check_mountain.py, run backwards from the flag over
the whole map, but with what the truck climbs with a run-up (DRIVE_*) instead of that
script's cautious from-rest limits: with those, ground the truck really drives (steep
side slopes near the routes) fell outside the field and made dead ends.
Ground the search can't drive (walls, ground next to them) gets the value of its
farthest already-filled neighbour plus the way from it, working outwards from the
drivable ground: climbing onto a wall never pays, only reaching the top does.
Writes godot/data/mountain_route_field.bin: 256 x 256 float32 metres, row = z, column = x,
cell (r, c) at world x = 2c - 256, z = 2r - 256. Also writes the field's own shortest
route from the spawn, godot/data/mountain_field_route.json: tests/rl_reward_test.gd
drives it with physics to show the field's way up is really drivable.

Then checks the field for dead ends, twice:
  1. on its own drivable graph: every cell must have a drivable neighbour nearer the flag;
  2. with a truck stronger than the field assumes (REAL_*: it reaches ground the field
     calls undrivable, walls included): spots the truck can reach from the spawn where every move goes
     further from the flag. Each must be left by giving up at most ESCAPE_LIMIT m.
     Cells with no move out at all are counted apart: there the truck slides or tips
     whatever the reward.
Exits 1 if a check fails.
"""
import heapq
import json
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_mountain as cm  # noqa: E402

OUT = cm.ROOT / "godot" / "data" / "mountain_route_field.bin"
ROUTE_OUT = cm.ROOT / "godot" / "data" / "mountain_field_route.json"
GOAL_RADIUS = 5.0     # m, as check_mountain's routes (the lap stops within 6 m)
DRIVE_EXTRA = 6.0     # deg the truck climbs above the from-rest limits with a run-up (39 on dirt)
DRIVE_SIDE, DRIVE_DOWN = 30.0, 40.0  # deg across the slope / downhill the field allows
REAL_EXTRA = 9.0      # check 2's truck: more than the field allows, so it can reach ground the field calls undrivable
REAL_SIDE, REAL_DOWN = 35.0, 45.0
ESCAPE_LIMIT = 10.0   # m of route distance a dead end may cost to leave

MOVES = [(dz, dx) for dz in (-2, -1, 0, 1, 2) for dx in (-2, -1, 0, 1, 2) if math.gcd(abs(dz), abs(dx)) == 1]


def make_step(g, climb, side_deg, down_deg):
    """step(a, b) -> 3D length of a drivable move a -> b, or None. Same rule as Grid.search."""
    up = [math.tan(math.radians(a)) for a in climb]
    down, side = math.tan(math.radians(down_deg)), math.tan(math.radians(side_deg))
    h, gx, gz, surf, n = g.h, g.gx, g.gz, g.surface, g.n

    def step(a, b):
        (z, x), (nz, nx) = a, b
        if not (0 <= nz < n and 0 <= nx < n):
            return None
        dz, dx = nz - z, nx - x
        length = math.hypot(dz, dx) * cm.CELL
        grade = (h[nz, nx] - h[z, x]) / length
        if grade > up[surf[nz, nx]] or grade < -down:
            return None
        if abs(gx[nz, nx] * dz / math.hypot(dz, dx) - gz[nz, nx] * dx / math.hypot(dz, dx)) > side:
            return None
        return math.hypot(length, h[nz, nx] - h[z, x])
    return step


def dijkstra(sources, edges, n):
    """sources: {cell: start value}; edges(c) -> [(next, cost)]."""
    dist = np.full((n, n), np.inf)
    queue = []
    for c, v in sources.items():
        dist[c] = v
        queue.append((v, c))
    heapq.heapify(queue)
    while queue:
        d, c = heapq.heappop(queue)
        if d > dist[c]:
            continue
        for b, cost in edges(c):
            if d + cost < dist[b]:
                dist[b] = d + cost
                heapq.heappush(queue, (d + cost, b))
    return dist


def build(g, spawn, summit):
    n = g.n
    step = make_step(g, [a + DRIVE_EXTRA for a in cm.CLIMB], DRIVE_SIDE, DRIVE_DOWN)
    goal = g.cell(*summit)
    near_goal = {(z, x): 0.0 for z in range(n) for x in range(n)
                 if (z - goal[0]) ** 2 + (x - goal[1]) ** 2 <= (GOAL_RADIUS / cm.CELL) ** 2}

    def backwards(c):  # moves a -> c that the truck can drive
        for dz, dx in MOVES:
            a = (c[0] - dz, c[1] - dx)
            if 0 <= a[0] < n and 0 <= a[1] < n:
                length = step(a, c)
                if length is not None:
                    yield a, length
    drive = dijkstra(near_goal, backwards, n)

    # The rest, outwards from the drivable ground: the FARTHEST neighbour already filled,
    # plus the way from it. So a wall between a low and a high bench reads as the low
    # bench (climbing onto it gains nothing) until the truck really reaches the top.
    on = np.isfinite(drive)
    away = dijkstra({c: 0.0 for c in zip(*np.nonzero(on))},
                    lambda c: (((c[0] + dz, c[1] + dx), math.hypot(dz, dx)) for dz, dx in MOVES
                               if 0 <= c[0] + dz < n and 0 <= c[1] + dx < n), n)
    field = drive.copy()
    for z, x in sorted(zip(*np.nonzero(~on)), key=lambda c: away[c]):
        field[z, x] = max(field[z + dz, x + dx] + math.hypot(dz, dx) * cm.CELL for dz, dx in MOVES
                          if 0 <= z + dz < n and 0 <= x + dx < n and away[z + dz, x + dx] < away[z, x])
    return field, step, drive


def check(g, field, step, drive, spawn):
    n = g.n
    ok = True
    # 1. own graph
    dead = 0
    for z, x in zip(*np.nonzero(np.isfinite(drive) & (drive > 0))):
        if not any(step((z, x), (z + dz, x + dx)) is not None and drive[z + dz, x + dx] < drive[z, x]
                   for dz, dx in MOVES if 0 <= z + dz < n and 0 <= x + dx < n):
            dead += 1
    print("check 1, the field's own drivable graph: %d cells, %d dead ends" % (np.isfinite(drive).sum(), dead))
    ok &= dead == 0

    # 2. what the truck can really reach and climb
    real = make_step(g, [a + REAL_EXTRA for a in cm.CLIMB], REAL_SIDE, REAL_DOWN)
    start = g.cell(*spawn)
    reach = dijkstra({start: 0.0}, lambda c: ((b, l) for dz, dx in MOVES for b in [(c[0] + dz, c[1] + dx)]
                                              for l in [real(c, b)] if l is not None), n)
    traps, stuck = [], 0
    for z, x in zip(*np.nonzero(np.isfinite(reach) & (field > 0))):
        c = (z, x)
        nbrs = [b for dz, dx in MOVES for b in [(z + dz, x + dx)] if real(c, b) is not None]
        if not nbrs:  # no move out at all: the truck slides or tips here, whatever the reward
            stuck += 1
            continue
        if any(field[b] < field[c] for b in nbrs):
            continue
        # escape cost: least rise of route distance before reaching a cell nearer the flag
        f0, cost = field[c], None
        best = {c: 0.0}
        queue = [(0.0, c)]
        while queue:
            worst, a = heapq.heappop(queue)
            if field[a] < f0 - 1e-6:
                cost = worst
                break
            if worst > best.get(a, np.inf):
                continue
            for dz, dx in MOVES:
                b = (a[0] + dz, a[1] + dx)
                if real(a, b) is None:
                    continue
                w = max(worst, field[b] - f0)
                if w < best.get(b, np.inf) and w <= 4 * ESCAPE_LIMIT:
                    best[b] = w
                    heapq.heappush(queue, (w, b))
        traps.append((np.inf if cost is None else cost, c))
    traps.sort(reverse=True)
    worst = traps[0][0] if traps else 0.0
    print("check 2, with a stronger truck than the field assumes (+%.0f deg, onto walls too): %d cells reachable from the spawn, "
          "%d local dead ends, worst costs %.1f m of route to leave (limit %.0f m); "
          "%d more cells have no move out at all (steep side slopes: the truck slides or tips, not counted)"
          % (REAL_EXTRA, np.isfinite(reach).sum(), len(traps), worst, ESCAPE_LIMIT, stuck))
    for cost, (z, x) in traps[:5]:
        wx, wy, wz = g.world((z, x))
        print("    x %4.0f z %4.0f h %5.1f: %.0f m from the flag by route, %.1f m to leave" % (wx, wz, wy, field[z, x], cost))
    ok &= worst <= ESCAPE_LIMIT
    return ok


def shortest_route(g, step, drive, spawn):
    c, points = g.cell(*spawn), []
    while drive[c] > 0:
        points.append(g.world(c))
        c = min(((c[0] + dz, c[1] + dx) for dz, dx in MOVES if step(c, (c[0] + dz, c[1] + dx)) is not None),
                key=lambda b: drive[b] + step(c, b))
    points.append(g.world(c))
    return {"length": float(drive[g.cell(*spawn)]), "points": points}


def main():
    global OUT, ROUTE_OUT
    if "--physics" in sys.argv and sys.argv[sys.argv.index("--physics") + 1] == "pro_v1":
        # pro_v1 climbs exactly as classic (tests/grip_test.gd -- --physics=pro: 39/35/39/28 deg
        # from rest, as classic), so the same limits; its own file all the same, never shared.
        OUT, ROUTE_OUT = (p.with_name(p.stem + "_pro_v1" + p.suffix) for p in (OUT, ROUTE_OUT))
    h, surface, meta = cm.load_from_godot(cm.ROOT / "godot")
    g = cm.Grid(h, surface)
    field, step, drive = build(g, meta["spawn"], meta["summit"])
    OUT.parent.mkdir(exist_ok=True)
    field.astype(np.float32).tofile(OUT)
    ROUTE_OUT.write_text(json.dumps(shortest_route(g, step, drive, meta["spawn"])))
    sd = field[g.cell(*meta["spawn"])]
    print("wrote %s: spawn is %.0f m from the flag by route, %.0f%% of the map drivable to the flag"
          % (OUT.relative_to(cm.ROOT), sd, 100 * np.isfinite(drive).mean()))
    ok = check(g, field, step, drive, meta["spawn"])
    print("RESULT:", "PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
