"""Pool of good laps: every record replay of the given runs plus fresh laps driven by their
best/ models, each checked in the real game (godot/tests/replay_check.gd) and ranked by
lap time. The fastest verified lap is the starting PB. Old run folders are only read.

    python/.venv/bin/python python/pb_pool.py --out runs/mountain_v5/pb_pool

out/: laps/<rank>_<time>_<source>.json (replay format + "source"), pb.json (the fastest),
pool.json (ranked index: time, source, length, where each lap crosses the crests),
rejected.json (with reasons), model_laps.json (every model lap, kept or not).
"""
import argparse
import json
import multiprocessing as mp
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy as np

from mtrl import GODOT, ROOT, make_env

RUNS = ["mountain_v2", "mountain_v3", "mountain_v4", "mountain_v4ft"]
CRESTS = [12.0, 65.0, 122.0, 418.0, 495.0]  # m along the time-field line (see docs/rl.md, Champion)


def drive(job):
    """30 deterministic laps of one run's best model from the env's seeded starts."""
    run, laps, seed, port = job
    from stable_baselines3 import PPO
    from stable_baselines3.common.vec_env import VecNormalize
    best = ROOT / "runs" / run / "best" / "model.zip"
    env = VecNormalize.load(str(best.with_name("model_vecnormalize.pkl")),
                            make_env(1, 1, seed=seed, port=port, log_dir=tempfile.mkdtemp()))
    env.training = False
    env.norm_reward = False
    model = PPO.load(best, device="cpu")
    out = []
    obs = env.reset()
    try:
        while len(out) < laps:
            action, _ = model.predict(obs, deterministic=True)
            obs, _, _, infos = env.step(action)
            info = infos[0]
            if "end" in info:
                out.append({"run": run, "lap": len(out), "end": info["end"], "summit_time": info.get("summit_time"),
                            "route_length": info["route_length"], "max_speed": info["max_speed"],
                            "dt": info.get("replay_dt"), "frames": info.get("replay")})
    finally:
        env.close()
    return out


def crossings(frames, line_xz, line_s):
    """Signed sideways offset (m) from the line where the lap passes each crest (sign: which side)."""
    P = np.array(frames)[:, [0, 2]]
    out = []
    for s in CRESTS:
        k = int(np.argmin(np.abs(line_s - s)))
        a, b = line_xz[max(k - 1, 0)], line_xz[min(k + 1, len(line_xz) - 1)]
        t = (b - a) / np.linalg.norm(b - a)
        d = P - line_xz[k]
        along = d @ t
        near = np.argmin(np.abs(along) + 1e3 * (np.linalg.norm(d, axis=1) > 40))  # the pass over this spot
        out.append(round(float(t[0] * d[near, 1] - t[1] * d[near, 0]), 1))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="runs/mountain_v5/pb_pool")
    ap.add_argument("--runs", nargs="+", default=RUNS)
    ap.add_argument("--laps", type=int, default=30, help="model laps per run")
    ap.add_argument("--under", type=float, default=27.5, help="model laps faster than this join the pool")
    ap.add_argument("--seed", type=int, default=0, help="env seed: the same starts for every model")
    a = ap.parse_args()
    out = (ROOT / a.out).resolve()
    for r in a.runs:
        if out.is_relative_to((ROOT / "runs" / r).resolve()):
            raise SystemExit(f"--out is inside runs/{r}: old runs are read-only")
    if out.exists():
        shutil.rmtree(out)
    (out / "laps").mkdir(parents=True)
    cand = out / "candidates"
    cand.mkdir()

    # 1. every record replay (read in place, copied only once verified)
    entries = []
    for r in a.runs:
        for p in sorted((ROOT / "runs" / r / "replays").glob("record_*.json")):
            entries.append({"path": str(p), "source": f"{r} {p.stem}"})
    print(f"{len(entries)} record replays in {', '.join(a.runs)}")

    # 2. model laps, one process per run (each its own Godot on its own port)
    with mp.get_context("spawn").Pool(2) as pool:  # 8 GB Mac: two Godot + PyTorch pairs at a time
        results = pool.map(drive, [(r, a.laps, a.seed, 12008 + 10 * i) for i, r in enumerate(a.runs)])
    summary = []
    for run, laps in zip(a.runs, results):
        times = [l["summit_time"] for l in laps if l["end"] == "summit"]
        print(f"{run} best/: {len(times)}/{len(laps)} summits, mean {np.mean(times):.2f} s, best {min(times):.2f}, "
              f"worst {max(times):.2f}, {sum(t < a.under for t in times)} under {a.under} s")
        for l in laps:
            summary.append({k: l[k] for k in ("run", "lap", "end", "summit_time", "route_length", "max_speed")})
            if l["end"] == "summit" and l["summit_time"] < a.under:
                p = cand / f"{run}_lap{l['lap']:02d}.json"
                p.write_text(json.dumps({"summit_time": l["summit_time"], "step": None, "dt": l["dt"], "frames": l["frames"]}))
                entries.append({"path": str(p), "source": f"{run} best/ lap {l['lap']}"})
    (out / "model_laps.json").write_text(json.dumps(summary, indent=1))

    # 3. check every lap in the game
    lst, res = cand / "list.json", cand / "checked.json"
    lst.write_text(json.dumps([e["path"] for e in entries]))
    subprocess.run([str(GODOT), "--headless", "--fixed-fps", "60", "--path", str(ROOT / "godot"),
                    "-s", "res://tests/replay_check.gd", "--", f"--list={lst}", f"--out={res}"],
                   check=True, stdout=subprocess.DEVNULL, timeout=1800)
    checked = {c["path"]: c for c in json.loads(res.read_text())}

    # 4. rank, copy, index
    route = json.loads((ROOT / "godot" / "data" / "mountain_time_route.json").read_text())
    L = np.array(route["points"])[:, [0, 2]]
    S = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(L, axis=0), axis=1))])
    good, bad = [], []
    for e in entries:
        c = checked[e["path"]]
        (good if c["ok"] else bad).append({**e, **{k: c[k] for k in c if k not in ("path", "ok")}})
    good.sort(key=lambda g: g["recorded"])
    index = []
    for rank, g in enumerate(good, 1):
        data = json.loads(Path(g["path"]).read_text())
        data["source"] = g["source"]
        name = f"{rank:03d}_{g['recorded']:.2f}_{g['source'].replace(' ', '_').replace('/', '')}.json"
        (out / "laps" / name).write_text(json.dumps(data))
        P = np.array(data["frames"])[:, :3]
        index.append({"rank": rank, "time": round(g["recorded"], 3), "source": g["source"], "file": f"laps/{name}",
                      "path_m": round(float(np.linalg.norm(np.diff(P, axis=0), axis=1).sum()), 1),
                      "max_kmh": round(g["max_speed_kmh"], 1), "upright": round(g["upright"], 2),
                      "crest_offsets_m": crossings(data["frames"], L, S)})
    shutil.copy(out / index[0]["file"], out / "pb.json")
    (out / "pool.json").write_text(json.dumps({"crests_m_along_line": CRESTS, "laps": index}, indent=1))
    (out / "rejected.json").write_text(json.dumps([{k: b[k] for k in b if k != "path"} for b in bad], indent=1))
    shutil.rmtree(cand)
    print(f"verified {len(good)}, rejected {len(bad)}; PB {index[0]['time']:.2f} s ({index[0]['source']})")
    for b in bad:
        print(f"  rejected {b['source']}: {', '.join(b['reasons'])}")


if __name__ == "__main__":
    main()
