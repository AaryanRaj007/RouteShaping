#!/usr/bin/env python3
"""Time to the flag from every point of the mountain, anchored to the fastest line found:
the RL progress reward (godot/scripts/rl_reward.gd) and the route-direction observation
(scripts/route_field.gd, observations 51-52) read it.

    python/.venv/bin/python tools/time_field.py      # after any change to the mountain

1. Vehicle: a point mass with the traction the record runs really reached on this terrain
   at each speed (ENV, 90th percentile of mountain_v2/v3 records: bumps, airtime, side slopes
   and the automatic box are in it; flat-plane physics is ~10% stronger), grip per surface,
   rolling resistance, drag, less load over crests, cornering up to A_LAT.
2. Lap sim of a line: full throttle forwards, braking backwards, cornering cap.
3. Fastest line: start from the seed (by default the mountain_v2 record), then move control
   points every 12/8/6 m sideways while the lap sim gets faster (coordinate search).
   A field of time-to-go per cell alone can't find it: it can't see momentum or cornering and
   always routes the shorter, steeper 460 m corridor, which the lap sim says is ~2 s slower.
4. Field: on the line, the lap-sim time left; elsewhere, the drivable time to join it
   (effective speed of each move x OFF_LINE) plus the time left from there. Ground the truck
   can't keep driving is filled like the route field (farthest filled neighbour + the way
   from it at FILL_SPEED), so climbing onto a wall never pays.
Writes godot/data/mountain_time_field.bin (256 x 256 float32 seconds, same grid as the route
field) and godot/data/mountain_time_route.json (the line, points [x, y, z, km/h]).
Checks: every drivable cell has a move to a cell nearer the flag in time; along the line the
field's way down points forward (none more than 90 deg off). Exits 1 if a check fails.
"""
import argparse
import heapq
import json
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_mountain as cm  # noqa: E402
import route_field as rf  # noqa: E402

OUT = cm.ROOT / "godot" / "data" / "mountain_time_field.bin"
ROUTE_OUT = cm.ROOT / "godot" / "data" / "mountain_time_route.json"
SEED = cm.ROOT / "runs" / "mountain_v2" / "replays" / "record_4500000.json"

G, CELL, N = 9.81, cm.CELL, 256
M, M_EFF = 4000.0, 4000.0 + 4 * 180.0 / 0.99 ** 2     # + spinning wheels
DRAG = 0.5 * 1.2 * 3.0 / M                             # per kg
MU = [0.739 * 1.15, 0.65 * 1.18, 1.0 * 0.97, 0.45 * 1.30]  # peak drive grip with tread: dirt grass rock mud
CRR = [0.03, 0.035, 0.015, 0.17]
BRAKE = (2 * 12000 + 2 * 4500) / 0.99 / M_EFF          # m/s^2
A_LAT = 0.85 * G       # cornering the records reach (99th percentile 0.7-1.0 g)
PRO_ACCEL = 2.82 / 2.87  # pro_v1 against classic, tests/pro_physics_test.gd
PRO_BRAKE = 18.8 / 19.8
GOAL_R = 6.0           # the lap stops within 6 m of the flag
# Tractive force per kg (net of nothing: gravity, rolling and drag are added back) the
# mountain_v2/v3 record runs reached, 90th percentile per 5 km/h band, measured 2026-12-11.
ENV_KMH = [12.5, 17.5, 22.5, 27.5, 32.5, 37.5, 42.5, 47.5, 52.5, 57.5, 62.5, 67.5, 72.5, 77.5, 82.5, 87.5]
ENV = [7.86, 8.25, 8.55, 7.4, 7.24, 6.02, 5.19, 5.51, 6.03, 5.63, 5.44, 5.38, 3.98, 3.99, 4.14, 4.08]
TQ_RPM = [3000, 4000, 5000, 6000, 7000]  # above the data: 3rd gear torque curve, scaled to meet it
TQ_NM = [790, 850, 850, 800, 680]
OFF_LINE = 1.3         # joining the line costs this much more than the effective speed says
V_IN, SPAN = 20.0, 100.0  # effective speed of a slope: average over SPAN m, arriving at V_IN m/s
FILL_SPEED = 3.0       # m/s, ground the truck can't keep driving
SIDE_LIM = math.tan(math.radians(30.0))  # the route field's limit across the slope
UP, DOWN, SIDE = (math.tan(math.radians(a)) for a in (45.0, 45.0, 35.0))  # hard limits of a move
MOVES = rf.MOVES


def traction(v):
    """Tractive force per kg at v m/s."""
    kmh = v * 3.6
    if kmh <= ENV_KMH[-1]:
        return float(np.interp(kmh, ENV_KMH, ENV))
    rpm = v / 0.99 * 23.0 * 60.0 / (2 * math.pi)  # 3rd gear
    if rpm >= 7000.0:
        return 0.0
    v_last = ENV_KMH[-1] / 3.6
    rpm_last = v_last / 0.99 * 23.0 * 60.0 / (2 * math.pi)
    return ENV[-1] * float(np.interp(rpm, TQ_RPM, TQ_NM) / np.interp(rpm_last, TQ_RPM, TQ_NM))


def step(v, length, sin_t, load, surf):
    """Full throttle over `length` m of slope. load = normal force / (m g). -> (v_end, s) or None."""
    def accel(u):
        f = min(traction(u), MU[surf] * G * max(load, 0.0))
        return (f - G * sin_t - G * CRR[surf] * max(load, 0.0) - DRAG * u * u) * M / M_EFF
    vm2 = v * v + accel(v) * length
    if vm2 <= 0.0:
        return None
    v2 = v * v + 2 * accel(math.sqrt(vm2)) * length
    if v2 <= 0.04:
        return None
    ve = math.sqrt(v2)
    return ve, 2 * length / (v + ve)


def effective_speed(deg, surf):
    """Average speed over SPAN m of this slope, full throttle, arriving at V_IN. 0 = stalls."""
    th = math.radians(deg)
    v, t, s = V_IN, 0.0, 0.0
    while s < SPAN:
        r = step(v, 0.5, math.sin(th), math.cos(th), surf)
        if r is None:
            return 0.0
        v, dt = r
        t, s = t + dt, s + 0.5
    return SPAN / t


def gauss(a, sigma):
    r = int(3 * sigma)
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / sigma) ** 2)
    return np.convolve(np.pad(a, r, mode="edge"), k / k.sum(), "valid")


class Mountain:
    def __init__(self, h, surface, summit):
        self.h, self.surface, self.summit = h, surface, summit
        self.gz, self.gx = np.gradient(cm.box_blur(h, 1))
        self.grid = cm.Grid(h, surface)

    def at(self, X, Z, a=None):
        """Bilinear sample of a (default: heights) at world X, Z (arrays)."""
        a = self.h if a is None else a
        u, w = X + 256.0, Z + 256.0
        i, j = np.clip(u.astype(int), 0, 510), np.clip(w.astype(int), 0, 510)
        fu, fw = u - i, w - j
        return (a[j, i] * (1 - fu) + a[j, i + 1] * fu) * (1 - fw) + (a[j + 1, i] * (1 - fu) + a[j + 1, i + 1] * fu) * fw

    def lap_sim(self, X, Z, v0):
        """Smooth 1 m line from the spawn-area edge. -> (seconds to the goal or None, speeds m/s per metre)."""
        Y = gauss(self.at(X, Z), 1.5)
        run = np.maximum(np.hypot(np.diff(X), np.diff(Z)), 1e-3)
        dl = np.hypot(run, np.diff(Y))
        sin_t, cos_t = np.diff(Y) / dl, run / dl
        surf = self.surface[np.round(Z[:-1]).astype(int) + 256, np.round(X[:-1]).astype(int) + 256]
        kh = gauss(np.abs(np.gradient(np.unwrap(np.arctan2(np.diff(Z), np.diff(X))))) / np.maximum(run, 0.3), 2.0)
        kv = gauss(np.gradient(np.diff(Y) / np.maximum(run, 0.3)) / np.maximum(run, 0.3), 2.0)  # < 0 over a crest
        vb = np.sqrt(A_LAT / np.maximum(kh, 1e-5))
        for i in range(len(dl) - 2, -1, -1):  # braking
            dec = min(BRAKE, MU[surf[i]] * G * cos_t[i]) + G * sin_t[i] * M / M_EFF
            vb[i] = min(vb[i], math.sqrt(vb[i + 1] ** 2 + 2 * max(dec, 0.5) * dl[i]))
        v, t, speeds = v0, 0.0, []
        for i in range(len(dl)):
            r = step(v, dl[i], sin_t[i], cos_t[i] + v * v * kv[i] / G, surf[i])
            ve, dt = (1.0, dl[i]) if r is None else r  # stalls: crawls on at 1 m/s
            if ve > vb[i]:
                ve = vb[i]
                dt = 2 * dl[i] / (v + ve)
            v, t = ve, t + dt
            speeds.append(v)
            if math.hypot(X[i + 1] - self.summit[0], Z[i + 1] - self.summit[1]) <= GOAL_R:
                return t, np.array(speeds)
        return None, np.array(speeds)

    def cost(self, X, Z, v0):
        """Lap time + 2 s per metre-tan past the side-slope limit; 1e9 if the goal is missed."""
        if np.abs(X).max() > 250 or np.abs(Z).max() > 250:
            return 1e9
        t, _ = self.lap_sim(X, Z, v0)
        if t is None:
            return 1e9
        dx, dz = np.gradient(X), np.gradient(Z)
        n = np.hypot(dx, dz) + 1e-9
        side = np.abs(self.at(X, Z, self.gx) * (-dz / n) + self.at(X, Z, self.gz) * (dx / n))
        return t + 2.0 * np.clip(side - SIDE_LIM, 0, None).sum()

    def optimise(self, xz, v0, pre, spacing, sigma=4.0, steps=(16, 8, 4, 2, 1)):
        """Coordinate search on sideways offsets of control points every `spacing` m.
        xz: line points (x, z), ending at the flag; smoothed by `pre` m first."""
        s = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(xz, axis=0), axis=1))])
        keep = np.r_[True, np.diff(s) > 1e-6]
        xz, s = xz[keep], s[keep]
        ss = np.arange(0, s[-1], 1.0)
        X0, Z0 = (gauss(np.interp(ss, s, xz[:, k]), pre) for k in (0, 1))
        dx, dz = np.gradient(X0), np.gradient(Z0)
        n = np.hypot(dx, dz) + 1e-9
        ctrl = np.arange(0, ss[-1] + spacing, spacing)
        off = np.zeros(len(ctrl))

        def shape(o):
            d = gauss(np.interp(ss, ctrl, o), sigma)
            return X0 - dz / n * d, Z0 + dx / n * d

        best = self.cost(*shape(off), v0)
        for size in steps:
            improved = True
            while improved:
                improved = False
                for k in range(2, len(ctrl) - 1):  # the start and the flag stay put
                    for d in (size, -size):
                        o = off.copy()
                        o[k] += d
                        c = self.cost(*shape(o), v0)
                        if c < best - 1e-3:
                            best, off, improved = c, o, True
                            break
        X, Z = shape(off)
        return best, np.stack([X, Z], 1)

    def fastest_line(self, seed_xz, v0):
        # run on 50 m past the flag, so smoothing can't pull the end out of the goal (the lap sim stops there)
        d = seed_xz[-1] - seed_xz[-3]
        seed_xz = np.vstack([seed_xz, seed_xz[-1] + d / np.linalg.norm(d) * 50.0])
        best = None
        for pre in (4.0, 10.0, 16.0):
            _, xz = self.optimise(seed_xz, v0, pre, 12.0)
            for spacing in (12.0, 8.0, 6.0):
                c, xz = self.optimise(xz, v0, 0.01, spacing, sigma=3.0)
            print("  presmoothed %2.0f m: %.2f s" % (pre, c))
            if best is None or c < best[0]:
                best = (c, xz)
        return best

    def edges(self):
        """Per cell [(next cell, seconds)] at the effective speed of each drivable move."""
        g = self.grid
        v_eff = np.array([[effective_speed(d, sf) for d in range(-45, 46)] for sf in range(4)])
        out = [[] for _ in range(N * N)]
        for z in range(N):
            for x in range(N):
                for dz, dx in MOVES:
                    nz, nx = z + dz, x + dx
                    if not (0 <= nz < N and 0 <= nx < N):
                        continue
                    run = math.hypot(dz, dx) * CELL
                    dh = g.h[nz, nx] - g.h[z, x]
                    if not -DOWN <= dh / run <= UP:
                        continue
                    if abs(g.gx[nz, nx] * dz - g.gz[nz, nx] * dx) / math.hypot(dz, dx) > SIDE:
                        continue
                    v = v_eff[g.surface[nz, nx], int(round(math.degrees(math.atan(dh / run)))) + 45]
                    if v > 0.5:
                        out[z * N + x].append(((nz, nx), math.hypot(run, dh) / v))
        return out

    def field(self, line, t_left, moves):
        """Seconds to the flag: line cells hold the lap-sim time left, the rest join them."""
        g = self.grid
        sources = {}
        for (x, z), t in zip(line, t_left):
            c = g.cell(x, z)
            sources[c] = min(sources.get(c, np.inf), max(t, 0.0))
        gz_, gx_ = g.cell(*self.summit)
        for z in range(N):
            for x in range(N):
                if (z - gz_) ** 2 + (x - gx_) ** 2 <= (GOAL_R / CELL) ** 2:
                    sources[(z, x)] = 0.0
        back = [[] for _ in range(N * N)]
        for a in range(N * N):
            for b, dt in moves[a]:
                back[b[0] * N + b[1]].append(((a // N, a % N), OFF_LINE * dt))
        drive = rf.dijkstra(sources, lambda c: back[c[0] * N + c[1]], N)
        # the rest, outwards from the drivable ground (as tools/route_field.py)
        on = np.isfinite(drive)
        away = rf.dijkstra({c: 0.0 for c in zip(*np.nonzero(on))},
                           lambda c: (((c[0] + dz, c[1] + dx), math.hypot(dz, dx)) for dz, dx in MOVES
                                      if 0 <= c[0] + dz < N and 0 <= c[1] + dx < N), N)
        field = drive.copy()
        for z, x in sorted(zip(*np.nonzero(~on)), key=lambda c: away[c]):
            field[z, x] = max(field[z + dz, x + dx] + math.hypot(dz, dx) * CELL / FILL_SPEED for dz, dx in MOVES
                              if 0 <= z + dz < N and 0 <= x + dx < N and away[z + dz, x + dx] < away[z, x])
        return field, drive


def check(field, drive, moves, line):
    ok = True
    dead = 0
    for z, x in zip(*np.nonzero(np.isfinite(drive) & (drive > 0))):
        if not any(drive[b] < drive[z, x] for b, _ in moves[z * N + x]):
            dead += 1
    print("check 1, the field's own drivable graph: %d cells, %d dead ends" % (np.isfinite(drive).sum(), dead))
    ok &= dead == 0

    def sample(x, z):
        u, w = (x + 256) / CELL, (z + 256) / CELL
        i, j = int(u), int(w)
        fu, fw = u - i, w - j
        return (field[j, i] * (1 - fu) + field[j, i + 1] * fu) * (1 - fw) + (field[j + 1, i] * (1 - fu) + field[j + 1, i + 1] * fu) * fw
    ang = []
    for k in range(5, len(line) - 10, 3):
        x, z = line[k]
        gx = sample(x + CELL, z) - sample(x - CELL, z)
        gz = sample(x, z + CELL) - sample(x, z - CELL)
        tx, tz = line[k + 5] - line[k]
        cos = (-gx * tx - gz * tz) / max(math.hypot(gx, gz) * math.hypot(tx, tz), 1e-9)
        ang.append(math.degrees(math.acos(max(-1.0, min(1.0, cos)))))
    ang = np.array(ang)
    print("check 2, the field's way along the line: median %.0f deg off the line, 90th percentile %.0f, %d of %d points over 90 deg"
          % (np.median(ang), np.percentile(ang, 90), (ang > 90).sum(), len(ang)))
    ok &= (ang > 90).sum() == 0
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", default=str(SEED), help="replay whose line the search starts from")
    ap.add_argument("--physics", choices=["classic", "pro_v1"], default="classic")
    args = ap.parse_args()
    global OUT, ROUTE_OUT, ENV, BRAKE
    if args.physics == "pro_v1":
        # No pro records yet: the classic traction envelope and braking, scaled by what
        # tests/pro_physics_test.gd measures pro against classic on the flat (0-60 km/h
        # 2.82 -> 2.87 s, braking 60-0 18.8 -> 19.8 m). Grip and climb limits are unchanged.
        ENV = [e * PRO_ACCEL for e in ENV]
        BRAKE *= PRO_BRAKE
        OUT, ROUTE_OUT = (p.with_name(p.stem + "_pro_v1" + p.suffix) for p in (OUT, ROUTE_OUT))
    h, surface, meta = cm.load_from_godot(cm.ROOT / "godot")
    mt = Mountain(h, surface, meta["summit"])
    rep = json.loads(Path(args.seed).read_text())
    P = np.array(rep["frames"])[:, :3]
    i0 = int(round((len(P) * rep["dt"] - rep["summit_time"]) / rep["dt"]))  # the lap timer starts here
    v0 = float(np.linalg.norm(P[i0] - P[i0 - 1]) / rep["dt"])
    seed = np.vstack([P[i0 - 1:, [0, 2]], [meta["summit"]]])
    print("seed %s: %.2f s in the game, leaves the start area at %.0f km/h" % (Path(args.seed).name, rep["summit_time"], v0 * 3.6))
    ss = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(seed, axis=0), axis=1))])
    grid1 = np.arange(0, ss[-1], 1.0)
    t_seed, _ = mt.lap_sim(*(gauss(np.interp(grid1, ss, seed[:, k]), 6.0) for k in (0, 1)), v0)
    print("lap sim of the seed line: %.2f s" % t_seed)
    c, line = mt.fastest_line(seed, v0)
    t, speeds = mt.lap_sim(line[:, 0], line[:, 1], v0)
    line = line[:len(speeds) + 1]
    seg = np.linalg.norm(np.diff(line, axis=0), axis=1)
    t_left = t - np.concatenate([[0], np.cumsum(seg / np.maximum(speeds, 0.5))])
    print("fastest line: %.2f s predicted, %.0f m, top %.0f km/h" % (t, seg.sum(), speeds.max() * 3.6))
    moves = mt.edges()
    field, drive = mt.field(line, t_left, moves)
    OUT.parent.mkdir(exist_ok=True)
    field.astype(np.float32).tofile(OUT)
    kmh = np.concatenate([[v0], speeds]) * 3.6
    pts = [[float(x), float(mt.at(np.array([x]), np.array([z]))[0]), float(z), float(k)] for (x, z), k in zip(line, kmh)][::2]
    ROUTE_OUT.write_text(json.dumps({"time": t, "length": float(seg.sum()), "seed": Path(args.seed).name, "points": pts}))
    start = mt.grid.cell(*line[0])
    print("wrote %s: %.1f s from the start of the line, %.0f%% of the map drivable to it"
          % (OUT.relative_to(cm.ROOT), field[start], 100 * np.isfinite(drive).mean()))
    ok = check(field, drive, moves, line)
    print("RESULT:", "PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
