"""Drive a model on the 20 fixed evaluation starts of each start category, deterministically,
and print the summit times. This is how the champion table in the README was measured.

    python/.venv/bin/python python/eval_fixed_starts.py results/runs/mountain_v7/best/model.zip
    python/.venv/bin/python python/eval_fixed_starts.py results/runs/mountain_v4ft/best/model.zip --repeats 3
    python/.venv/bin/python python/eval_fixed_starts.py results/runs/mountain_v7/best/model.zip --physics pro_v1

Same starts as the v7 evaluations in train.py: one game of 20 trucks per category, seed
10000 (standard) and 10001 (back edge), fixed_starts=1 (every truck gets its own seed back on
every reset). Writes the times as JSON with --out.
"""
import argparse
import json
import pickle
import sys
from pathlib import Path

import numpy as np
import torch
from stable_baselines3 import PPO

sys.path.insert(0, str(Path(__file__).resolve().parent))
import train  # noqa: E402
from mtrl import make_env  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model", help="model .zip (its _vecnormalize.pkl next to it)")
    ap.add_argument("--physics", choices=["classic", "pro_v1"], default="classic")
    ap.add_argument("--repeats", type=int, default=1, help="evaluations in a row (they should be identical)")
    ap.add_argument("--out", help="write the times to this JSON file")
    a = ap.parse_args()
    torch.set_num_threads(1)
    path = Path(a.model)
    model = PPO.load(path, device="cpu")
    vn = pickle.load(open(path.with_name(path.stem + "_vecnormalize.pkl"), "rb"))
    out = {}
    for k, cat in enumerate(["standard", "back edge"]):
        env = make_env(1, train.CATEGORY_EVAL_AGENTS, seed=10_000 + k, port=12208 + k,
                       start_mix=train.CATEGORY_EVAL_MIX[cat], fixed_starts=1, practice=0.0, physics=a.physics)
        runs = []
        for _ in range(a.repeats):
            obs = env.reset()
            res = [None] * env.num_envs
            while any(r is None for r in res):
                act, _ = model.predict(vn.normalize_obs(obs), deterministic=True)
                obs, _, done, infos = env.step(act)
                for i, info in enumerate(infos):
                    if done[i] and res[i] is None and "end" in info:
                        res[i] = info
            runs.append([r.get("summit_time") for r in res])
        env.close()
        t = runs[0]
        ok = [x for x in t if x is not None]
        print(f"{a.physics} {cat}: summits {len(ok)}/{len(t)}, mean {np.mean(ok):.3f} s, best {min(ok):.3f} s"
              if ok else f"{a.physics} {cat}: no summits", flush=True)
        if a.repeats > 1:
            print(f"  repeats identical: {all(r == t for r in runs[1:])}")
        out[cat] = runs
    if a.out:
        Path(a.out).write_text(json.dumps(out))


if __name__ == "__main__":
    main()
