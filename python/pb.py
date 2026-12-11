"""PB memory for training (mountain_v5 on): the files Godot reads (godot/scripts/pb_memory.gd)
and how a verified faster lap replaces the PB while training runs.

    python/.venv/bin/python python/pb.py init   --pool runs/mountain_v5/pb_pool --dir runs/mountain_v5/pb
    python/.venv/bin/python python/pb.py update --dir runs/mountain_v5/pb --replay <record.json> --source "<text>"
    python/.venv/bin/python python/pb.py init   --replay <lap.json> --category "back edge" --source "<text>" --dir runs/mountain_v7/pb_back_edge

Record categories (mountain_v7 on, godot/scripts/lap_manager.gd): a PB folder belongs to one
category ("standard" or "back edge", in pb.json; folders from before are standard). init
--replay starts it from one lap (no other practice laps); update only takes a lap of the
folder's category, as godot/tests/replay_check.gd works it out.

<dir>/
  version.txt          bumped after every change, last; Godot reloads the PB when it changes
  current/pb.json      the PB: time, source, frames [t, x, y, z, speed] at 10 Hz from the lap start
  current/field.bin    256 x 256 float32 seconds to the flag along the PB's own path and timing
                       (tools/time_field.py's line-anchored field, anchored to the PB): the gap
                       reward and observation use PB time at a spot = PB time - this
  current/starts.json  practice starts: laps [{source, time, states [[t, x, y, z, qx, qy, qz, qw,
                       vx, vy, vz, wx, wy, wz, gear, weight], ...]}]; lap 0 is the PB
  history/NNN_<time>.json        every PB in replay format (replay.tscn plays it)
  history/NNN_<time>_ghost.json  the same lap in ghost.gd's format (30 Hz)
  log.jsonl            every update tried, with the replay check's verdict
"""
import argparse
import json
import math
import os
import subprocess
import sys
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import check_mountain as cm  # noqa: E402
import time_field as tf  # noqa: E402

GODOT = ROOT / "tools" / "godot"
PRACTICE_MAX = 28.0          # s: pool laps this fast or faster give practice starts
CRESTS = [12.0, 65.0, 122.0, 418.0]  # m along the time-field line: three crests and the wall
CREST_BEFORE, CREST_AFTER = 45.0, 5.0  # practice starts weighted from this far before each crest to just after
CREST_WEIGHT = 4.0
SKIP_START, SKIP_END = 0.3, 1.5  # s of lap not used as starts
# Spawn area of scenes/mountain.tscn (the lap timer starts when the truck leaves it)
SPAWN_O = np.array([-217.0, 3.0, -201.0])
SPAWN_R = np.array([[0.7046301, 0, 0.7095748], [0, 1, 0], [-0.7095748, 0, 0.7046301]])
SPAWN_HALF = np.array([7.0, 4.0, 7.0])
# Gearbox at full throttle (truck_tuning.tres): ratios x final drive, shift rpm
RATIOS = np.array([2.48, 1.48, 1.0]) * 23.0
UP_RPM, DOWN_RPM, WHEEL_R = 6500.0, 3200.0, 0.99


def _mountain():
    h, surface, meta = cm.load_from_godot(ROOT / "godot")
    return tf.Mountain(h, surface, meta["summit"])


def lap_frames(replay):
    """Replay -> lap time of each frame (0 = the moment the truck leaves the spawn area)."""
    F = np.array(replay["frames"], dtype=float)
    dt = replay["dt"]
    local = (F[:, :3] - SPAWN_O) @ SPAWN_R  # rows: world -> spawn frame
    inside = np.all(np.abs(local) <= SPAWN_HALF, axis=1)
    out = np.nonzero(~inside)[0]
    k = int(out[0])  # first frame outside
    a, b = np.max(np.abs(local[k - 1, [0, 2]]) / 7.0), np.max(np.abs(local[k, [0, 2]]) / 7.0)
    cross = (k - 1) + (1.0 - a) / max(b - a, 1e-6)
    t = (np.arange(len(F)) - cross) * dt
    t[-1] = replay["summit_time"]  # the last frame is written at the summit, off the 10 Hz grid
    return t, F


def _rotvec(q):
    """Quaternions (x, y, z, w) -> rotation vectors."""
    q = q * np.sign(q[:, 3:4] + 1e-12)
    s = np.linalg.norm(q[:, :3], axis=1)
    ang = 2 * np.arctan2(s, q[:, 3])
    return q[:, :3] * (ang / np.maximum(s, 1e-9))[:, None]


def _qmul(a, b):
    ax, ay, az, aw = a.T
    bx, by, bz, bw = b.T
    return np.stack([aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
                     aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz], 1)


def _conj(q):
    return q * np.array([-1, -1, -1, 1])


def states_of(replay, line_xz, line_s):
    """Every usable frame of a lap as a start state, with its weight."""
    t, F = lap_frames(replay)
    n = len(F)
    tt = np.concatenate([np.arange(n - 1) * replay["dt"], [np.nan]])
    tt[-1] = tt[-2] + max(t[-1] - t[-2], 1e-3)  # episode time of each frame
    P, Q = F[:, :3], F[:, 3:7]
    V = np.gradient(P, tt, axis=0)
    W = np.zeros_like(P)
    W[1:-1] = _rotvec(_qmul(Q[2:], _conj(Q[:-2]))) / (tt[2:] - tt[:-2])[:, None]
    speed = np.linalg.norm(V, axis=1)
    gear, gears = 1, []
    for v in speed:  # the automatic box at full throttle, from the standing start
        rpm = v / WHEEL_R * RATIOS[gear - 1] * 60 / (2 * math.pi)
        if rpm > UP_RPM and gear < 3:
            gear += 1
        elif rpm < DOWN_RPM and gear > 1:
            gear -= 1
        gears.append(gear)
    s_idx, S = 0, []
    for x, z in P[:, [0, 2]]:
        lo, hi = max(s_idx - 3, 0), min(s_idx + 60, len(line_xz))
        d = np.hypot(line_xz[lo:hi, 0] - x, line_xz[lo:hi, 1] - z)
        s_idx = lo + int(np.argmin(d))
        S.append(line_s[s_idx])
    S = np.array(S)
    T = replay["summit_time"]
    out = []
    for k in range(1, n - 1):
        if not SKIP_START <= t[k] <= T - SKIP_END:
            continue
        w = CREST_WEIGHT if any(c - CREST_BEFORE <= S[k] <= c + CREST_AFTER for c in CRESTS) else 1.0
        out.append([round(float(x), 4) for x in [t[k], *P[k], *Q[k], *V[k], *W[k]]] + [gears[k], w])
    return out


def pb_frames(replay):
    t, F = lap_frames(replay)
    keep = (t >= -0.2) & (t <= replay["summit_time"] + 1e-6)
    P = F[:, :3]
    v = np.linalg.norm(np.gradient(P, axis=0), axis=1) / replay["dt"]
    return [[round(float(a), 4) for a in [t[k], *P[k], v[k]]] for k in np.nonzero(keep)[0]]


def ghost_of(replay, category="standard"):
    """ghost.gd format: 30 Hz from the lap start, wheels still."""
    t, F = lap_frames(replay)
    T = replay["summit_time"]
    out = []
    for g in np.arange(0.0, T + 1e-6, 1.0 / 30.0):
        k = min(max(int(np.searchsorted(t, g)) - 1, 0), len(t) - 2)
        w = float(np.clip((g - t[k]) / max(t[k + 1] - t[k], 1e-6), 0, 1))
        p = F[k, :3] * (1 - w) + F[k + 1, :3] * w
        qa, qb = F[k, 3:7], F[k + 1, 3:7] * (1 if np.dot(F[k, 3:7], F[k + 1, 3:7]) >= 0 else -1)
        q = qa * (1 - w) + qb * w
        q /= np.linalg.norm(q)
        out.append([round(float(x), 4) for x in [*p, *q]] + [0.0] * 6)
    return {"time": T, "hz": 30.0, "category": category, "physics": replay.get("physics", "classic"), "frames": out}


def field_of(mt, moves, replay):
    """Seconds to the flag anchored to this lap's path and timing."""
    t, F = lap_frames(replay)
    keep = (t >= 0) & (t <= replay["summit_time"])
    P, tl = F[keep][:, [0, 2]], replay["summit_time"] - t[keep]
    s = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))])
    g = np.arange(0, s[-1], 1.0)
    line = np.stack([np.interp(g, s, P[:, 0]), np.interp(g, s, P[:, 1])], 1)
    field, _ = mt.field(line, np.interp(g, s, tl), moves)
    return field


def _write(path, text):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(text) if isinstance(text, str) else tmp.write_bytes(text)
    os.replace(tmp, path)


def check_replay(path, physics="classic"):
    """godot/tests/replay_check.gd on one lap, under that physics version -> its verdict dict."""
    path = Path(path).resolve()  # Godot runs from godot/: relative paths would not resolve
    lst = Path(str(path) + ".list.json")
    res = Path(str(path) + ".check.json")
    lst.write_text(json.dumps([str(path)]))
    subprocess.run([str(GODOT), "--headless", "--fixed-fps", "60", "--path", str(ROOT / "godot"), "-s",
                    "res://tests/replay_check.gd", "--", f"--list={lst}", f"--out={res}", f"--physics={physics}"],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
    r = json.loads(res.read_text())[0]
    lst.unlink()
    res.unlink()
    return r


def _route():
    L = np.array(json.loads((ROOT / "godot/data/mountain_time_route.json").read_text())["points"])[:, [0, 2]]
    return L, np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(L, axis=0), axis=1))])


def _publish(d, pb, source, others, category="standard", physics="classic"):
    """Write current/ for this PB (others: replays for the other practice laps), then bump the version."""
    mt = _mountain()
    moves = mt.edges()
    L, S = _route()
    cur = d / "current"
    cur.mkdir(parents=True, exist_ok=True)
    version = int((d / "version.txt").read_text()) + 1 if (d / "version.txt").exists() else 1
    _write(cur / "field.bin", field_of(mt, moves, pb).astype(np.float32).tobytes())
    laps = [{"source": source, "time": pb["summit_time"], "states": states_of(pb, L, S)}]
    for o in others:
        laps.append({"source": o.get("source", ""), "time": o["summit_time"], "states": states_of(o, L, S)})
    _write(cur / "starts.json", json.dumps({"version": version, "laps": laps}))
    _write(cur / "pb.json", json.dumps({"version": version, "time": pb["summit_time"], "source": source, "hz": 10,
                                        "category": category, "physics": physics, "frames": pb_frames(pb)}))
    n = len(list((d / "history").glob("*_ghost.json")))
    stem = f"{n:03d}_{pb['summit_time']:.3f}"
    _write(d / "history" / f"{stem}.json", json.dumps({**pb, "source": source, "category": category, "physics": physics}))
    _write(d / "history" / f"{stem}_ghost.json", json.dumps(ghost_of(pb, category)))
    _write(d / "version.txt", str(version))
    return version, sum(len(l["states"]) for l in laps)


def _log(d, entry):
    with open(d / "log.jsonl", "a") as f:
        f.write(json.dumps({"wall_clock": time.strftime("%Y-%m-%d %H:%M:%S"), **entry}) + "\n")


def init_one(replay_path, d, source, category):
    """A PB folder from one lap (v7: one per record category); it checks the lap first."""
    if (d / "version.txt").exists():
        sys.exit(f"{d} already holds a PB: not overwritten")
    physics = json.loads(Path(replay_path).read_text()).get("physics", "classic")  # the folder keeps the lap's physics
    verdict = check_replay(replay_path, physics)
    if not verdict["ok"] or verdict.get("category") != category:
        sys.exit(f"{replay_path} rejected for a {category} PB: {verdict.get('reasons')}, category {verdict.get('category')}")
    d.mkdir(parents=True, exist_ok=True)
    (d / "history").mkdir(exist_ok=True)
    pb = json.loads(Path(replay_path).read_text())
    version, n = _publish(d, pb, source, [], category, physics)
    (d / "others.json").write_text("[]")
    _log(d, {"action": "init", "version": version, "time": pb["summit_time"], "source": source, "category": category,
             "physics": physics})
    print(f"{physics} {category} PB {pb['summit_time']:.3f} s ({source}), {n} start states, version {version}")


def init(pool, d):
    d.mkdir(parents=True, exist_ok=True)
    (d / "history").mkdir(exist_ok=True)
    index = json.loads((pool / "pool.json").read_text())["laps"]
    practice = [l for l in index if l["time"] <= PRACTICE_MAX]
    pb = json.loads((pool / index[0]["file"]).read_text())
    others = [json.loads((pool / l["file"]).read_text()) for l in practice[1:]]
    t0 = time.time()
    version, n = _publish(d, pb, index[0]["source"], others)
    (d / "others.json").write_text(json.dumps([str(pool / l["file"]) for l in practice[1:]]))
    _log(d, {"action": "init", "version": version, "time": pb["summit_time"], "source": index[0]["source"]})
    print(f"PB {pb['summit_time']:.3f} s ({index[0]['source']}), {len(practice)} practice laps, {n} start states, "
          f"version {version}, {time.time() - t0:.0f} s")


def update(d, replay_path, source):
    """Check a faster lap and make it the PB. Returns the log entry."""
    replay = json.loads(Path(replay_path).read_text())
    cur = json.loads((d / "current" / "pb.json").read_text())
    entry = {"action": "update", "replay": str(replay_path), "source": source, "time": replay["summit_time"],
             "old_pb": cur["time"]}
    if replay["summit_time"] >= cur["time"]:
        entry.update(result="not faster")
        _log(d, entry)
        return entry
    category = cur.get("category", "standard")
    physics = cur.get("physics", "classic")  # folders from before: classic; a lap of other physics fails the check
    verdict = check_replay(replay_path, physics)
    entry["check"] = {k: verdict[k] for k in ("ok", "reasons", "lap_time", "upright", "category", "physics") if k in verdict}
    if verdict["ok"] and verdict.get("category", "standard") != category:
        verdict["ok"] = False
        entry["check"]["reasons"] = [f"a {verdict.get('category')} lap, this is the {category} PB"]
    if not verdict["ok"]:
        entry.update(result="rejected")
        _log(d, entry)
        return entry
    old = json.loads(sorted((d / "history").glob("[0-9][0-9][0-9]_*[0-9].json"))[-1].read_text())
    others = [json.loads(Path(p).read_text()) for p in json.loads((d / "others.json").read_text())]
    hist = d / "history" / "previous_pbs.json"  # older PBs stay as practice laps
    prev = json.loads(hist.read_text()) if hist.exists() else []
    prev.append(sorted((d / "history").glob("[0-9][0-9][0-9]_*[0-9].json"))[-1].name)
    hist.write_text(json.dumps(prev))
    others = [json.loads((d / "history" / p).read_text()) for p in prev] + others
    version, n = _publish(d, replay, source, others, category, physics)
    entry.update(result="new PB", version=version, previous_source=old.get("source"))
    _log(d, entry)
    return entry


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("init")
    a.add_argument("--pool", help="a pool folder (python/pb_pool.py); or --replay")
    a.add_argument("--replay", help="one lap (v7)")
    a.add_argument("--category", default="standard", choices=["standard", "back edge"])
    a.add_argument("--source", default="")
    a.add_argument("--dir", required=True)
    u = sub.add_parser("update")
    u.add_argument("--dir", required=True)
    u.add_argument("--replay", required=True)
    u.add_argument("--source", default="")
    args = ap.parse_args()
    if args.cmd == "init" and args.replay:
        init_one((ROOT / args.replay).resolve(), (ROOT / args.dir).resolve(), args.source, args.category)
    elif args.cmd == "init":
        init((ROOT / args.pool).resolve(), (ROOT / args.dir).resolve())
    else:
        print(json.dumps(update((ROOT / args.dir).resolve(), args.replay, args.source)))


if __name__ == "__main__":
    main()
