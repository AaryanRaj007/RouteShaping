"""Checks the swarm data in data/swarm/ and says plainly what is wrong. Changes nothing.

    python/.venv/bin/python python/swarm_verify.py               # checks + drive 10 random best laps again
    python/.venv/bin/python python/swarm_verify.py --sample 30 --from all
    python/.venv/bin/python python/swarm_verify.py --sample 0    # file checks only

1. Every lap file: NaN, gaps (decision index, lap timer steps, row count against the lap
   time), the game received exactly the actions Python sent, duplicate laps, the model hash.
2. A random sample is driven again: a headless game starts one truck per lap from the lap's
   seed, variety settings and phase, the same frozen model drives, and the new lap is
   compared with the stored one: outcome, lap time, the path (position at every decision)
   and every action. IDENTICAL = all equal to the last bit.
"""
import argparse
import hashlib
import json
import random
import sys
import tempfile
import time
from pathlib import Path

import numpy as np

import swarm_watch as sw
from swarm_watch import ROOT, check_arrays

ARRAY_NAMES = [k for k in sw.ARRAYS if k not in ("meta", "replay")]


def load(f):
    z = np.load(f)
    return {k: z[k] for k in z.files if k != "meta"}, json.loads(str(z["meta"]))


def file_checks(files):
    bad, seen = 0, {}
    hashes = {}
    for f in files:
        try:
            a, m = load(f)
        except Exception as e:
            print(f"  UNREADABLE {f.name}: {e!r}")
            bad += 1
            continue
        problems = check_arrays({k: a[k] for k in ARRAY_NAMES if k in a}, m["lap_time"], m["episode_seconds"])
        missing = [k for k in ARRAY_NAMES if k not in a]
        if missing:
            problems.append(f"missing arrays {missing}")
        elif not np.array_equal(a["action_sent"], a["action_received"]):
            problems.append("the game received other actions than Python sent")
        if m["problems"]:
            problems.append("recorded at save time: " + "; ".join(m["problems"]))
        if f.parent.name == "best_laps" and (m["outcome"] != "legit summit" or not (m.get("replay_check") or {}).get("ok")):
            problems.append(f"in best_laps but outcome is {m['outcome']!r}")
        key = hashlib.sha1(a["pos"].tobytes() + a["action_sent"].tobytes()).hexdigest() if "pos" in a else None
        if key in seen:
            problems.append(f"duplicate of {seen[key]}")
        seen[key] = f.name
        hashes.setdefault((m["model_sha256"], m["game_files_sha256"]), 0)
        hashes[(m["model_sha256"], m["game_files_sha256"])] += 1
        if problems:
            bad += 1
            print(f"  PROBLEM {f.parent.name}/{f.name}: " + "; ".join(problems))
    return bad, hashes


def drive_again(picks, model_path, timeout_s):
    """One headless game, one truck per picked lap; returns the new arrays and info per lap."""
    jobs = []
    for f in picks:
        _, m = load(f)
        job = {"settings": m["settings"], "seed": m["episode_seed"], "phase": m["phase"]}
        if m.get("pre_actions"):  # older files lack them: their phase-0 laps may drift
            job["pre_actions"] = m["pre_actions"]
        jobs.append(job)
    tmp = Path(tempfile.mkdtemp(prefix="swarm_verify_"))
    (tmp / "jobs.json").write_text(json.dumps(jobs))
    model = sw.PPO.load(model_path, device="cpu")
    physics = load(picks[0])[1].get("physics", "classic")  # files without it: classic
    env, vn, procs = sw.open_env(model_path, 1, len(jobs), 0, True, tmp, verify=str(tmp / "jobs.json"), physics=physics)
    out = {}

    def on_end(j, info, py, s0, k):
        if info.get("job") and j not in out:
            out[j] = (info, *sw.build(info, py, s0, k))

    t0 = time.time()
    try:
        sw.drive(vn, model, len(jobs), on_end, lambda k: len(out) < len(jobs) and time.time() - t0 < timeout_s)
    finally:
        env.close()
    return out, tmp


def compare(f, new):
    a, m = load(f)
    if new is None:
        return "MISMATCH", "did not finish its episode in time"
    info, b, problems = new
    notes = []
    if problems:
        notes.append("new run's data problems: " + "; ".join(problems))
    if info["end"] != m["end"]:
        notes.append(f"outcome {m['end']} then, {info['end']} now")
    if m.get("category") and info.get("category") != m["category"]:
        notes.append(f"record category {m['category']} then, {info.get('category')} now")
    t_old, t_new = m["lap_time"], info.get("summit_time")
    if t_old != t_new:
        notes.append(f"lap time {t_old} then, {t_new} now")
    n = min(len(a["pos"]), len(b["pos"]))
    if len(a["pos"]) != len(b["pos"]):
        notes.append(f"{len(a['pos'])} decisions then, {len(b['pos'])} now")
    d = np.linalg.norm(a["pos"][:n] - b["pos"][:n], axis=1) if n else np.array([np.inf])
    same = {k: np.array_equal(a[k][:n], b[k][:n]) for k in ["pos", "obs_raw", "action_sent", "action_applied"]}
    first = int(np.argmax(d > 1e-3)) if (d > 1e-3).any() else None
    path = f"path: largest gap {d.max():.4f} m" + (f", first over 1 mm at decision {first} of {n}" if first is not None else "")
    if not notes and all(same.values()):
        return "IDENTICAL", path
    if not notes and d.max() < 0.01:
        return "MATCH (within 1 cm)", path + "; not bit-identical: " + ", ".join(k for k, v in same.items() if not v)
    return "MISMATCH", "; ".join(notes + [path, "equal: " + ", ".join(k for k, v in same.items() if v)])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=str(ROOT / "data" / "swarm2"), help="data/swarm2 (default) or data/swarm (laps from before)")
    ap.add_argument("--sample", type=int, default=10, help="laps to drive again (0: file checks only)")
    ap.add_argument("--from", dest="src", choices=["best", "all", "both"], default="best")
    ap.add_argument("--seed", type=int, help="for picking the sample")
    ap.add_argument("--timeout", type=float, default=600, help="s of wall time for driving the sample")
    ap.add_argument("--lap", help="one lap file to drive again --repeat times (instead of a sample)")
    ap.add_argument("--repeat", type=int, default=20)
    a = ap.parse_args()
    d = Path(a.dir)
    best = sorted((d / "best_laps").glob("*.npz"))
    other = sorted((d / "all_laps").glob("*.npz"))
    if a.lap:  # one lap, many times
        best, other = [Path(a.lap)], []
    print(f"1. file checks: {len(best)} best-lap files, {len(other)} other episode files")
    bad, hashes = file_checks(best + other)
    print(f"  {bad} files with problems, {len(best) + len(other) - bad} clean")
    for (mh, gh), c in hashes.items():
        print(f"  model {mh[:12]}..., game files {gh[:12]}...: {c} files")
    if len(hashes) > 1:
        print("  NOTE: the files come from more than one model or game version (see the hashes above)")
    if a.sample <= 0:
        sys.exit(1 if bad else 0)

    pool = {"best": best, "all": other, "both": best + other}[a.src]
    startup = [f for f in pool if not load(f)[1].get("replayable", True)]
    if startup:
        print(f"  {len(startup)} laps are each truck's first episode after a game start (their first decision came "
              "before Python's first observation): left out of the sample")
    pool = [f for f in pool if f not in startup]
    picks = pool * a.repeat if a.lap else random.Random(a.seed).sample(pool, min(a.sample, len(pool)))
    if not picks:
        print("2. nothing to drive again")
        sys.exit(1 if bad else 0)
    _, m0 = load(picks[0])
    model_path = ROOT / m0["model"]
    if sw.sha256(model_path) != m0["model_sha256"]:
        print(f"2. the model file {m0['model']} changed since the laps were recorded: cannot drive them again")
        sys.exit(1)
    if sw.versions(model_path)["game_files_sha256"] != m0["game_files_sha256"]:
        print("2. NOTE: the game files changed since these laps were recorded: differences are expected")
    print(f"2. driving {len(picks)} laps again (headless)...")
    out, tmp = drive_again(picks, model_path, a.timeout)
    verdicts = {}
    for j, f in enumerate(picks):
        if j in out:  # the new run's arrays, for a closer look
            sw.write_npz(tmp / f"again_{f.name}", {**out[j][1], "meta": np.array(json.dumps({"info": {
                k: v for k, v in out[j][0].items() if k not in ("rows", "replay", "terms")}}, default=float))})
        v, why = compare(f, out.get(j))
        verdicts[v] = verdicts.get(v, 0) + 1
        print(f"  {v:20s} {f.parent.name}/{f.name}: {why}")
    print("  " + ", ".join(f"{v}: {c}" for v, c in verdicts.items()) + f"   (game log: {tmp})")
    sys.exit(1 if bad or verdicts.get("MISMATCH") else 0)


if __name__ == "__main__":
    main()
