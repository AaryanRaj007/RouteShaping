"""What the swarm (python/swarm_watch.py) has collected: data/swarm2/ (default, from 2026-12-12)
or --dir data/swarm (the laps from before). Laps are counted per record category (standard,
back edge); laps from before the categories get theirs from their start (swarm_watch.category_of).

    python/.venv/bin/python python/swarm_data.py              # summary
    python/.venv/bin/python python/swarm_data.py --top 20     # the 20 fastest saved laps
    python/.venv/bin/python python/swarm_data.py --check      # the fastest lap file: do its
        # stored observations give the stored policy actions again?
    (full checks and driving laps again: python/swarm_verify.py)
"""
import argparse
import collections
import csv
import json
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
TRAINING_PB = 26.267  # mountain_v4ft's training record (records/standard_26.267_training_pb.json), listed on its own


def load(d):
    laps = [json.loads(line) for line in open(d / "laps.jsonl")] if (d / "laps.jsonl").exists() else []
    every = list(csv.DictReader(open(d / "all_laps.csv"))) if (d / "all_laps.csv").exists() else []
    return sorted(laps, key=lambda e: e["time"]), every


def groups(row):
    """The variety settings of one all_laps.csv row, as named groups."""
    s = json.loads(row["settings"])
    out = [f"kind: {s['kind']}"]
    if row["start_z"]:
        z = float(row["start_z"])
        out.append("start: back of the box (z < -4)" if z < -4 else "start: front of the box (z > 4)" if z > 4 else "start: middle of the box")
    if s["kind"] != "control":
        n = s["noise"]
        out.append("noise: none" if n[0] == n[1] == 0 else "noise: smooth" if n[2] > 0 else "noise: white")
        out.append("crest 1: speed cap" if s["crests"][0][1] else "crest 1: no cap")
        out.append("crest 3: steer right > 0.05" if s["crests"][2][0] > 0.05 else "crest 3: no right bias")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=str(ROOT / "data" / "swarm2"))
    ap.add_argument("--top", type=int)
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()
    d = Path(a.dir)
    laps, every = load(d)
    from swarm_watch import category_of
    for e in laps:
        e["category"] = category_of(e)

    if a.top:
        for k, e in enumerate(laps[:a.top]):
            here = "" if (d / e["file"]).exists() else "  (file deleted for space)"
            print(f"{k + 1:3d}. {e['time']:.3f} s  {e['category']:9s}  {e['wall_clock']}  truck {e['truck']:3d}  {e['settings']['kind']:7s}"
                  f"{'  beat the PB' if e['beat_pb'] else ''}  {e['file']}{here}")
        return

    if a.check:
        from stable_baselines3 import PPO
        f = next(d / e["file"] for e in laps if (d / e["file"]).exists())
        z = np.load(f)
        meta = json.loads(str(z["meta"]))
        model = PPO.load(ROOT / meta["model"], device="cpu")
        import torch
        torch.set_num_threads(1)
        from swarm_watch import policy_actions
        err = np.abs(policy_actions(model, z["obs_norm"]) - z["action_policy"]).max()
        print(f"{f.name}: {len(z['obs_norm'])} decisions, largest difference between the model's action now and the stored one: {err:.1e}")
        assert err < 1e-4, "the stored observations do not give the stored actions"
        import pickle
        vn = pickle.load(open(ROOT / meta["vecnormalize"], "rb"))
        rms = vn.obs_rms["obs"]  # the env gives a dict observation {"obs": ...}
        norm = np.clip((z["obs_raw"] - rms.mean) / np.sqrt(rms.var + vn.epsilon), -vn.clip_obs, vn.clip_obs)
        nerr = np.abs(norm.astype(np.float32) - z["obs_norm"]).max()
        print(f"largest difference between normalize(obs_raw) and the stored obs_norm: {nerr:.1e}")
        assert nerr < 1e-5, "obs_norm is not the frozen VecNormalize of obs_raw"
        print("OK: the stored observations are what the model saw")
        return

    summits = [r for r in every if r["lap_time"]]
    print(f"episodes logged {len(every)}, summits {len(summits)}; outcomes:")
    for o, c in collections.Counter(r["outcome"].split(":")[0] for r in every).most_common():
        print(f"  {c:7d}  {o}")
    print(f"episodes with data problems: {sum(bool(r['problems']) for r in every)}")
    print(f"legit laps saved (data.txt): {len(laps)}; their files on disk {sum((d / e['file']).exists() for e in laps)}")
    print("records by category:")
    for cat in ["back edge", "standard"]:
        c = [e for e in laps if e["category"] == cat]
        under = ", ".join(f"under {t}: {sum(e['time'] < t for e in c)}" for t in [27.0, 26.5, 26.267, 26.0])
        print(f"  {cat:9s} record {c[0]['time'] if c else float('nan'):.3f} s  ({len(c)} legit laps; {under})")
    print(f"  training PB (mountain_v4ft, standard start, its own entry): {TRAINING_PB:.3f} s")
    print("best 10:")
    for e in laps[:10]:
        print(f"  {e['time']:.3f} s  {e['category']:9s}  {e['wall_clock']}  truck {e['truck']:3d}  {e['settings']['kind']}")
    print("by variety setting (all logged episodes): summit share, mean and best lap time")
    by = collections.defaultdict(list)
    for r in every:
        for g in groups(r):
            by[g].append(float(r["lap_time"]) if r["lap_time"] else None)
    for g in sorted(by):
        t = [x for x in by[g] if x is not None]
        print(f"  {g:34s} n {len(by[g]):6d}  summit {len(t) / len(by[g]):5.0%}" +
              (f"  mean {np.mean(t):6.2f}  best {min(t):6.3f}" if t else ""))
    mb = sum(f.stat().st_size for f in d.rglob("*") if f.is_file()) / 2**20
    print(f"on disk: {mb:.0f} MB in {d}")


if __name__ == "__main__":
    main()
