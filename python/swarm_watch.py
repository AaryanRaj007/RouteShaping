"""Swarm: many identical trucks from the normal spawn under the normal lap rules, driven by a
frozen model (no learning, nothing written to runs/), each respawn with its own mix of start,
action noise and crest approach (godot/scripts/swarm_ai.gd), hunting for the fastest lap and
recording every episode, decision by decision. Close the window (or Ctrl+C here) to stop:
what is still waiting is checked and written first.

    python/.venv/bin/python python/swarm_watch.py                         # window, 100 trucks
    python/.venv/bin/python python/swarm_watch.py --headless --games 2    # fast data collection
    python/.venv/bin/python python/swarm_data.py                          # what is collected
    python/.venv/bin/python python/swarm_verify.py                        # drive a sample again

Data: data/swarm/ (README.md there explains every file and column). In short:
  data.txt, laps.jsonl   the legit fast laps (--save-below), append only
  best_laps/*.npz        their full data: legit = normal spawn, upright at the summit, passed
                         by the replay checker (godot/tests/replay_check.gd), clean data
  all_laps/*.npz         every other episode, with its outcome (slower summits, flips, falls,
                         stalls, time limits, possible exploits)
  all_laps.csv           one line per episode, whichever folder its file is in
  exploits.txt           possible exploits (also in all_laps/, never in best_laps/)
  runs/<date_time>/      this run: stats.csv, records, game logs
Exact data: the observations are stored as the game sent them (float64 as parsed) and as the
model saw them (after the frozen VecNormalize, float32); the actions as the policy output
them (before clipping), as sent (clipped), as the truck received them, after the variety and
as applied. Inference runs in fixed blocks of 64 rows on one thread, so a truck's action
does not depend on the other trucks: python/swarm_verify.py can drive any lap again.
"""
import argparse
import base64
import csv
import hashlib
import json
import os
import queue
import shutil
import subprocess
import threading
import time
import zipfile
from pathlib import Path

import numpy as np
import psutil
import torch

import mtrl
from mtrl import GODOT, ROOT, footprint_mb, make_env

mtrl.SCENE = "res://scenes/swarm_view.tscn"  # mtrl's launcher starts this scene instead

import pb  # noqa: E402  (ghost_of: replay -> ghost format)
from stable_baselines3 import PPO  # noqa: E402
from stable_baselines3.common.vec_env import VecNormalize  # noqa: E402

torch.set_num_threads(1)  # same numbers every time
DATA = ROOT / "data" / "swarm2"  # from 2026-12-12 (record categories); data/swarm holds the laps from before, untouched
CATEGORIES = ["standard", "back edge"]  # record categories (godot/scripts/lap_manager.gd)
BACK_EDGE_Z = -5.0


def category_of(entry):
    """A lap's record category: as the game decided it, or (laps from before 2026-12-12) from
    its start, since every swarm truck starts at rest: back edge if it started at box z <= -5 m."""
    if entry.get("category"):
        return entry["category"]
    st = entry.get("start")
    if isinstance(st, dict):
        st = [st["x_m"], st["z_m"], st["heading_deg"]]
    return "back edge" if st and st[1] <= BACK_EDGE_Z else "standard"
OLD_PB_FILE = "runs/mountain_v5/pb_pool/laps/001_26.27_mountain_v4ft_record_4158648.json"  # read only
OLD_PB = 26.267
SPAWN_ROUTE_M = 500.0  # drivable metres from the spawn to the flag (route field)
SHORT_ROUTE = 0.85     # a summit route under this share of it is reported
CHUNK = 64             # inference block (rows padded): results independent of the truck count
DT = 0.05              # s per decision (action_repeat 3 at 60 Hz)
CHECK_EVERY = 20.0     # s between replay-checker batches
CHECK_BATCH = 40       # or sooner, once this many laps wait
FINISH = object()
W = ["fl", "fr", "bl", "br"]
# Godot row (swarm_ai.gd), float32: name, unit
GODOT_COLS = ([("decision", "count"), ("lap_time", "s"), ("running", "0/1"),
               ("pos_x", "m"), ("pos_y", "m"), ("pos_z", "m"),
               ("quat_x", ""), ("quat_y", ""), ("quat_z", ""), ("quat_w", ""),
               ("vel_x", "m/s"), ("vel_y", "m/s"), ("vel_z", "m/s"),
               ("angvel_x", "rad/s"), ("angvel_y", "rad/s"), ("angvel_z", "rad/s"),
               ("speed", "m/s"), ("forward_speed", "m/s"), ("gear", "-1 reverse, 1-3"), ("rpm", "1/min"), ("airborne", "0/1")]
              + [(f"{k}_{w}", u) for k, u in [("wheel_contact", "0/1"), ("wheel_load", "N"), ("wheel_slip_ratio", ""),
                                              ("wheel_slip_angle", "rad"), ("wheel_surface", "0 dirt 1 grass 2 rock 3 mud, -1 air"),
                                              ("wheel_omega", "rad/s"), ("wheel_compression", "m"), ("wheel_grip_used", "0-1")]
                 for w in W]
              + [("received_throttle", "-1..1"), ("received_steer", "-1..1"), ("noisy_throttle", ""), ("noisy_steer", ""),
                 ("applied_throttle", "-1..1"), ("applied_steer", "-1..1")])
GROW = len(GODOT_COLS)  # 59
OBS = 53
PCOLS = 2 * OBS + 4     # python row: raw obs, normalized obs, policy action, sent action
OUTCOMES = {"summit": "summit", "flipped": "flip", "fell off the map": "fall", "stalled": "stall", "time limit": "time limit"}
# What the arrays in a lap file hold (also in data/swarm/README.md)
ARRAYS = {
    "decision": "int64: index of the observation for this truck in its game (counts every decision)",
    "python_step": "int64: step of the vectorized env in this run",
    "obs_raw": "float64 (n,53): observations as the game sent them (JSON, parsed as float64), before VecNormalize",
    "obs_norm": "float32 (n,53): the same after the frozen VecNormalize: exactly what the policy network saw",
    "action_policy": "float32 (n,2): throttle, steer as the policy output them (mean, before clipping)",
    "action_sent": "float32 (n,2): clipped to -1..1, sent to the game",
    "action_received": "float32 (n,2): as the game received them (must equal action_sent)",
    "action_noisy": "float32 (n,2): after the variety (noise, crest bias, speed cap), before clamping",
    "action_applied": "float32 (n,2): clamped to -1..1, given to the truck",
    "lap_time": "float32 s: lap timer when the observation was taken (0 before the lap starts)",
    "running": "bool: lap timer running", "pos": "float32 (n,3) m, world", "quat": "float32 (n,4) x y z w, world",
    "vel": "float32 (n,3) m/s, world", "angvel": "float32 (n,3) rad/s, world", "speed": "float32 m/s",
    "forward_speed": "float32 m/s along the truck's nose", "gear": "int8: -1 reverse, 1-3", "rpm": "float32 1/min",
    "airborne": "bool: no wheel on the ground", "wheel_contact": "bool (n,4) FL FR BL BR",
    "wheel_load": "float32 (n,4) N", "wheel_slip_ratio": "float32 (n,4)", "wheel_slip_angle": "float32 (n,4) rad",
    "wheel_surface": "int8 (n,4): 0 dirt, 1 grass, 2 rock, 3 mud, -1 in the air",
    "wheel_omega": "float32 (n,4) rad/s", "wheel_compression": "float32 (n,4) m above ride height",
    "wheel_grip_used": "float32 (n,4): tire force / what the tire could give",
    "replay": "float32 (m,7) x y z qx qy qz qw at 10 Hz (summits only): what the replay checker read",
    "meta": "JSON string: everything else (outcome, seeds, settings, model hash, versions, checks)",
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def versions(model_path):
    """Model, game and engine identity, stored with every lap."""
    files = ["scripts/truck.gd", "scripts/physics_select.gd", "scenes/truck_tuning_pro.tres", "scripts/truck_ai.gd", "scripts/swarm_ai.gd", "scripts/swarm_view.gd", "scripts/lap_manager.gd",
             "scripts/route_field.gd", "scripts/rl_reward.gd", "scenes/truck_tuning.tres", "scenes/truck.tscn",
             "scenes/mountain.tscn", "scenes/swarm_view.tscn", "addons/godot_rl_agents/sync.gd"]
    g = hashlib.sha256()
    for f in files + sorted(str(p.relative_to(ROOT / "godot")) for p in (ROOT / "godot/terrain_data").rglob("*") if p.is_file()):
        g.update(f.encode())
        g.update(sha256(ROOT / "godot" / f).encode())
    git = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    vn = model_path.with_name(model_path.stem + "_vecnormalize.pkl")
    return {"model": str(model_path.relative_to(ROOT)), "model_sha256": sha256(model_path),
            "vecnormalize": str(vn.relative_to(ROOT)), "vecnormalize_sha256": sha256(vn),
            "game_files_sha256": g.hexdigest(), "game_files": files + ["terrain_data/*"], "git_commit": git,
            "godot": subprocess.run([str(GODOT), "--version"], capture_output=True, text=True).stdout.strip(),
            "torch": torch.__version__, "numpy": np.__version__}


def policy_actions(model, norm):
    """The policy's raw actions (deterministic mean, before clipping), in padded blocks of CHUNK rows."""
    out = np.empty((len(norm), 2), np.float32)
    with torch.no_grad():
        for a in range(0, len(norm), CHUNK):
            part = norm[a:a + CHUNK]
            x = np.zeros((CHUNK, norm.shape[1]), np.float32)
            x[:len(part)] = part
            t, _ = model.policy.obs_to_tensor({"obs": x})
            out[a:a + len(part)] = model.policy._predict(t, deterministic=True).numpy()[:len(part)]
    return out


class Steps:
    """Each truck's python rows since its episode began (copies, so a step's arrays can go)."""

    def __init__(self, n):
        self.rows = [[] for _ in range(n)]
        self.start = [0] * n

    def add(self, raw, norm, pol, sent):
        step = np.concatenate([raw, norm.astype(np.float64), pol, sent], axis=1)
        for j, r in enumerate(self.rows):
            r.append(step[j].copy())

    def take(self, j, k):
        """Rows of truck j's episode that ended before step k (whose observation starts the next)."""
        rows, s0 = self.rows[j], self.start[j]
        self.rows[j], self.start[j] = [], k
        return np.array(rows).reshape(-1, PCOLS), s0


def build(info, py, s0, k):
    """One episode's arrays: Godot rows joined to the python rows by decision index. Returns
    (arrays, problems): problems lists everything wrong with the data, nothing is fixed."""
    g = np.frombuffer(base64.b64decode(info["rows"]), np.float32).reshape(-1, GROW)
    problems, notes = [], []
    c = info["decision_now"] - k  # godot decision = python step + c
    dec = g[:, 0].astype(np.int64)
    idx = dec - c - s0
    if s0 == 0:
        notes.append("first episode of the run: it starts with the game's reset handshake, whose decision timing "
                     "differs, so it cannot be driven again exactly")
    early = idx + s0 < 0  # only in a truck's first episode: rows from the handshake before Python's first observation
    if early.any():
        notes.append(f"{int(early.sum())} decision(s) before Python's first observation are not stored (startup handshake)")
        g, dec, idx = g[~early], dec[~early], idx[~early]
    ok = (idx >= 0) & (idx < len(py))
    if not ok.all():
        problems.append(f"{int((~ok).sum())} decisions have no python row")
        g, dec, idx = g[ok], dec[ok], idx[ok]
    p = py[idx]
    unanswered = np.isnan(g[:, -6:]).any(axis=1)
    if unanswered.any():
        problems.append(f"{int(unanswered.sum())} decisions without an action")
    sent = p[:, 2 * OBS + 2:].astype(np.float32)
    if not np.array_equal(sent, g[:, 53:55]):
        problems.append(f"received action differs from the sent one in {int((sent != g[:, 53:55]).any(axis=1).sum())} rows (misaligned)")
    a = {
        "decision": dec, "python_step": idx + s0,
        "obs_raw": p[:, :OBS], "obs_norm": p[:, OBS:2 * OBS].astype(np.float32),
        "action_policy": p[:, 2 * OBS:2 * OBS + 2].astype(np.float32), "action_sent": sent,
        "action_received": g[:, 53:55], "action_noisy": g[:, 55:57], "action_applied": g[:, 57:59],
        "lap_time": g[:, 1], "running": g[:, 2] > 0.5, "pos": g[:, 3:6], "quat": g[:, 6:10], "vel": g[:, 10:13],
        "angvel": g[:, 13:16], "speed": g[:, 16], "forward_speed": g[:, 17], "gear": g[:, 18].astype(np.int8),
        "rpm": g[:, 19], "airborne": g[:, 20] > 0.5, "wheel_contact": g[:, 21:25] > 0.5, "wheel_load": g[:, 25:29],
        "wheel_slip_ratio": g[:, 29:33], "wheel_slip_angle": g[:, 33:37], "wheel_surface": g[:, 37:41].astype(np.int8),
        "wheel_omega": g[:, 41:45], "wheel_compression": g[:, 45:49], "wheel_grip_used": g[:, 49:53],
    }
    problems += check_arrays(a, info.get("summit_time"), info["seconds"])
    info["notes"] = notes
    return a, problems


def check_arrays(a, summit_time, seconds):
    """Integrity checks on one lap's arrays (also used by swarm_verify.py)."""
    problems = []
    for k, v in a.items():
        if v.dtype.kind == "f" and np.isnan(v).any():
            problems.append(f"NaN in {k}")
    n = len(a["decision"])
    if n == 0:
        return problems + ["no rows"]
    if (np.diff(a["decision"]) != 1).any():
        problems.append("decision index not consecutive (gap or repeat)")
    run = a["running"]
    lt = a["lap_time"][run]
    if len(lt) > 1 and np.abs(np.diff(lt) - DT).max() > 1e-3:
        problems.append(f"lap time step not {DT} s in {int((np.abs(np.diff(lt) - DT) > 1e-3).sum())} places (gap)")
    if summit_time is not None:
        want = summit_time / DT  # decisions while the lap timer ran
        if abs(run.sum() - want) > 1.5:
            problems.append(f"{int(run.sum())} decisions during the lap, {want:.1f} expected for {summit_time:.3f} s")
    elif abs(n - seconds / DT) > 2.5:
        problems.append(f"{n} decisions for a {seconds:.2f} s episode ({seconds / DT:.1f} expected)")
    return problems


def describe(s, start):
    """The variety settings in words, for data.txt."""
    at = f"start x {start[0]:+.2f} z {start[1]:+.2f} m (z<0: back of the box), heading {start[2]:+.1f} deg" if start else "start ?"
    if s["kind"] == "control":
        return f"control (no variety; training jitter): {at}"
    n = s["noise"]
    noise = "no noise" if n[0] == 0 and n[1] == 0 else \
        f"noise throttle {n[0]:.3f} steer {n[1]:.3f} " + (f"smooth ({n[2]:.2f} s)" if n[2] > 0 else "white")
    crest = [f"{k + 1}: " + " ".join(([f"steer {c[0]:+.3f}"] if c[0] else []) + ([f"cap {c[1]:.0f} km/h"] if c[1] else []))
             for k, c in enumerate(s["crests"]) if c[0] or c[1]]
    parent = f" (copy of a {s['parent']:.3f} s lap)" if s["kind"] == "copy" else ""
    return f"{s['kind']}{parent}: {at}; {noise}; crests " + ("; ".join(crest) if crest else "as the model drives")


def write_npz(path, arrays):
    """A plain .npz (numpy.load reads it), deflate level 1: a third of the time of savez_compressed, 4 % bigger."""
    tmp = path.with_suffix(".tmp")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as zf:
        for k, v in arrays.items():
            with zf.open(k + ".npy", "w", force_zip64=True) as f:
                np.lib.format.write_array(f, np.asanyarray(v), allow_pickle=False)
    os.replace(tmp, path)


def folder_mb(path):
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file()) / 2**20


class Collector:
    """All saving, in one background thread: the main loop only hands over finished episodes."""

    def __init__(self, run_dir, meta, save_below, cap_mb, checkers=2):
        self.run, self.meta, self.save_below, self.cap_mb, self.checkers = run_dir, meta, save_below, cap_mb, checkers
        for d in ["best_laps", "all_laps", "exploits"]:
            (DATA / d).mkdir(parents=True, exist_ok=True)
        if not (DATA / "README.md").exists():
            shutil.copy(ROOT / "python" / "swarm_data_readme.md", DATA / "README.md")
        self.check_dir = run_dir / "checking"
        self.check_dir.mkdir()
        # per category; the classic training PB counts as standard (pro_v1 data has its own folder and PBs)
        self.pb = {"standard": OLD_PB if meta.get("physics", "classic") == "classic" else None, "back edge": None}
        if (DATA / "laps.jsonl").exists():
            for line in open(DATA / "laps.jsonl"):
                e = json.loads(line)
                c = category_of(e)
                self.pb[c] = e["time"] if self.pb[c] is None else min(self.pb[c], e["time"])
        self.record = {c: None for c in CATEGORIES}  # this run's records
        self.shown = {}  # game 0's record per category: {time, truck, replay} (the window's red truck: the fastest)
        self.n_record = self.n_best = self.n_all = self.n_problem = 0
        self.mb = folder_mb(DATA)
        new = not (DATA / "all_laps.csv").exists()
        self.all = open(DATA / "all_laps.csv", "a", newline="")
        self.all_csv = csv.writer(self.all)
        if new:
            self.all_csv.writerow(["wall_clock", "run", "game", "truck", "episode", "seed", "phase", "end", "outcome",
                                   "seconds", "lap_time", "route_m", "max_kmh", "kind", "start_x", "start_z",
                                   "start_heading", "decisions", "problems", "file", "settings", "flags", "category"])
        with open(run_dir / "records.csv", "w", newline="") as f:
            csv.writer(f).writerow(["wall_clock", "time_s", "game", "truck", "kind", "settings", "replay", "ghost", "category"])
        self.q = queue.Queue()      # finished episodes, from the main loop
        self.cands = queue.Queue()  # fast summits waiting for the replay checker
        self.lock = threading.Lock()  # the files both threads write
        self.procs = set()
        self.taken = self.driven = 0
        self.saver_done = threading.Event()
        self.done = threading.Event()
        self.closed = 0
        threading.Thread(target=self._loop, daemon=True).start()
        for c in range(checkers):  # each runs its own replay-checker process
            threading.Thread(target=self._check_loop, args=(c,), daemon=True).start()

    def put(self, item):
        self.driven += 1
        self.q.put(item)

    def finish(self):
        """Write everything still waiting (every episode, every replay check), then close the files.
        Waits as long as that takes and says how much is left."""
        self.q.put(FINISH)
        while not self.done.wait(10):
            print(f"  still saving: {self.q.qsize()} episodes, {self.cands.qsize()} laps to check", flush=True)

    def _loop(self):
        """Saver thread: every finished episode is built and written here (fast summits go on to the checker)."""
        while True:
            item = self.q.get()
            if item is FINISH:
                if not self.saver_done.is_set():
                    self.saver_done.set()
                    for _ in range(self.checkers):
                        self.cands.put(FINISH)
                continue
            try:
                self._take(*item)
            except Exception as e:  # never lose the thread; say what happened
                print(f"SAVE FAILED for an episode: {e!r}", flush=True)
            self.taken += 1

    def _check_loop(self, c):
        """Checker thread c: replay-checks fast summits in batches, so saving never waits for it."""
        pending, last, closing = [], time.time(), False
        folder = self.check_dir / str(c)
        folder.mkdir()
        while True:
            try:
                item = self.cands.get(timeout=1.0)
            except queue.Empty:
                item = None
            if item is FINISH:
                closing = True
            elif item is not None:
                pending.append(item)
            urgent = any(self.record[category_of(p[0])] is None or p[0]["summit_time"] < self.record[category_of(p[0])]
                         for p in pending)
            if pending and (closing or urgent or len(pending) >= CHECK_BATCH or time.time() - last > CHECK_EVERY):
                try:
                    self._check(pending, folder)
                except Exception as e:  # never lose the thread; say what happened
                    print(f"SAVE FAILED for a batch of {len(pending)} laps: {e!r}", flush=True)
                pending, last = [], time.time()
                with self.lock:
                    self.all.flush()
            if closing and not pending:
                with self.lock:
                    self.closed += 1
                    if self.closed == self.checkers:  # the last checker out closes the files
                        self.all.close()
                        shutil.rmtree(self.check_dir, ignore_errors=True)
                        self.done.set()
                return

    def _take(self, info, py, s0, k):
        info["wall_clock"] = time.strftime("%Y-%m-%d %H:%M:%S")
        arrays, problems = build(info, py, s0, k)
        t = info.get("summit_time")
        outcome = OUTCOMES.get(info["end"], info["end"])
        exploit = None
        if info["flags"]:
            exploit = "flagged in the game: " + ", ".join(info["flags"])
        elif t is not None and info["route_length"] < SHORT_ROUTE * SPAWN_ROUTE_M:
            exploit = f"summit by a {info['route_length']:.0f} m route (drivable {SPAWN_ROUTE_M:.0f} m)"
        if exploit:
            self._exploit(exploit, info)
            outcome = f"possible exploit ({outcome}): {exploit}"
        elif t is not None and t < self.save_below:  # a candidate for the best laps: check its replay first
            self.cands.put((info, arrays, problems))
            return
        elif t is not None:
            outcome = f"summit, not checked (slower than {self.save_below} s)"
        self._save(info, arrays, problems, outcome, None)

    def _replay(self, info):
        return {"summit_time": info.get("summit_time"), "step": 0, "category": category_of(info), "physics": info.get("physics", "classic"), "dt": info.get("replay_dt", 0.1), "frames": info.get("replay", []),
                "truck": info["truck"] + 1, "game": info["game"], "settings": info["settings"], "wall_clock": info["wall_clock"]}

    def _exploit(self, why, info, replay_file=None):
        if replay_file is None and info.get("replay"):
            replay_file = DATA / "exploits" / f"{self.run.name}_g{info['game']}_t{info['truck'] + 1:03d}_e{info['episode_index']}.json"
            replay_file.write_text(json.dumps(self._replay(info)))
        t = info.get("summit_time")
        with self.lock, open(DATA / "exploits.txt", "a") as f:
            f.write(f"{info['wall_clock']}  game {info['game']} truck {info['truck'] + 1}  {info['end']}"
                    f"{f' {t:.3f} s' if t else ''}  {why}\n    {describe(info['settings'], info.get('start'))}\n"
                    f"    replay: {replay_file.relative_to(DATA) if replay_file else 'none'}\n")
        print(f"possible exploit (game {info['game']} truck {info['truck'] + 1}): {why}", flush=True)

    def _check(self, batch, folder):
        paths = []
        for n, (info, _, _) in enumerate(batch):
            p = folder / f"{n:03d}.json"
            p.write_text(json.dumps(self._replay(info)))
            paths.append(str(p))
        lst, res = folder / "list.json", folder / "result.json"
        lst.write_text(json.dumps(paths))
        res.unlink(missing_ok=True)
        try:
            proc = subprocess.Popen([str(GODOT), "--headless", "--fixed-fps", "60", "--path", str(ROOT / "godot"), "-s",
                                          "res://tests/replay_check.gd", "--", f"--list={lst}", f"--out={res}",
                                     f"--physics={self.meta.get('physics', 'classic')}"],  # laps pass only under their own version
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.procs.add(proc)
            proc.wait(timeout=60 + 10 * len(batch))
            results = json.loads(res.read_text())
        except Exception as e:  # killed on close, or Godot failed: saved as unchecked, said so
            print(f"replay check of {len(batch)} laps failed: {e!r}", flush=True)
            results = [{"ok": None, "reasons": [f"replay check did not run: {e!r}"]}] * len(batch)
        finally:
            self.procs = {p for p in self.procs if p.poll() is None}
        best = {}  # per category
        for (info, arrays, problems), path, r in zip(batch, paths, results):
            t = info["summit_time"]
            if r["ok"] is None:
                self._save(info, arrays, problems, "summit, replay check did not run", r)
            elif not r["ok"]:
                keep = DATA / "exploits" / f"{self.run.name}_g{info['game']}_t{info['truck'] + 1:03d}_e{info['episode_index']}.json"
                shutil.move(path, keep)
                why = "replay checker rejected it: " + ", ".join(r["reasons"])
                self._exploit(why, info, keep)
                self._save(info, arrays, problems, f"possible exploit (summit): {why}", r)
            else:
                self._save(info, arrays, problems, "legit summit", r)
                c = category_of(info)
                if not problems and (self.record[c] is None or t < self.record[c]) and (c not in best or t < best[c][0]["summit_time"]):
                    best[c] = (info, r)
        for c, b in best.items():
            with self.lock:
                if self.record[c] is None or b[0]["summit_time"] < self.record[c]:
                    self._new_record(*b)
        with self.lock:
            self.mb = folder_mb(DATA)
            if self.mb > self.cap_mb:
                self._trim()

    def _save(self, *args):
        with self.lock:  # the saver and the checkers all write here
            self._save_locked(*args)

    def _save_locked(self, info, arrays, problems, outcome, check):
        t = info.get("summit_time")
        legit = outcome == "legit summit" and not problems
        if outcome == "legit summit" and problems:
            outcome = "legit summit, but its data failed a check"
        folder = "best_laps" if legit else "all_laps"
        tag = f"{t:07.3f}" if t is not None else OUTCOMES.get(info["end"], "other").replace(" ", "_")
        name = f"{folder}/{tag}_{self.run.name}_g{info['game']}_t{info['truck'] + 1:03d}_e{info['episode_index']:05d}.npz"
        cat = category_of(info)
        beat = legit and (self.pb[cat] is None or t < self.pb[cat])
        st = info.get("start") or []
        meta = dict(self.meta, outcome=outcome, end=info["end"], lap_time=t, episode_seconds=info["seconds"],
                    route_length_m=info["route_length"], max_speed_ms=info["max_speed"], wall_clock=info["wall_clock"],
                    run=self.run.name, game=info["game"], truck=info["truck"] + 1, episode=info["episode_index"],
                    env_seed=info["env_seed"], episode_seed=info["seed"], phase=info["phase"],
                    pre_actions=info.get("pre_actions", ""),
                    start={"x_m": st[0], "z_m": st[1], "heading_deg": st[2]} if st else None,
                    settings=info["settings"], flags=info["flags"], problems=problems, notes=info.get("notes", []),
                    replayable=not info.get("notes"), replay_check=check,
                    category=cat, beat_pb=beat, pb_before=self.pb[cat] if legit else None, decisions=len(arrays["decision"]),
                    arrays=ARRAYS, godot_row_columns=GODOT_COLS)
        extra = {"replay": np.array(info["replay"], np.float32)} if info.get("replay") else {}
        write_npz(DATA / name, {**arrays, **extra, "meta": np.array(json.dumps(meta))})
        self._log(info, arrays, problems, outcome, name, legit, beat, st, t, cat)

    def _log(self, info, arrays, problems, outcome, name, legit, beat, st, t, cat):
        if problems:
            self.n_problem += 1
            print(f"DATA PROBLEM in {name}: {'; '.join(problems)}", flush=True)
        s = info["settings"]
        self.all_csv.writerow([info["wall_clock"], self.run.name, info["game"], info["truck"] + 1, info["episode_index"], info["seed"],
                               info["phase"], info["end"], outcome, f"{info['seconds']:.4f}", f"{t:.4f}" if t is not None else "",
                               f"{info['route_length']:.1f}", f"{info['max_speed'] * 3.6:.1f}", s["kind"], *(st or ["", "", ""]),
                               len(arrays["decision"]), "; ".join(problems), name, json.dumps(s), ";".join(info["flags"]), cat])
        if not legit:
            self.n_all += 1
            return
        self.n_best += 1
        entry = {"time": t, "wall_clock": info["wall_clock"], "run": self.run.name, "game": info["game"],
                 "truck": info["truck"] + 1, "settings": s, "start": st, "category": cat, "beat_pb": beat, "pb_before": self.pb[cat],
                 "file": name, "decisions": len(arrays["decision"]), "physics": info.get("physics", "classic")}
        with open(DATA / "laps.jsonl", "a") as f:
            f.write(json.dumps(entry) + "\n")
        with open(DATA / "data.txt", "a") as f:
            was = f"{self.pb[cat]:.3f}" if self.pb[cat] is not None else "none"
            f.write(f"{t:.3f} s  {cat} start  {info['wall_clock']}  run {self.run.name} game {info['game']} truck {info['truck'] + 1}"
                    f"{f'  NEW {cat.upper()} PB (was {was})' if beat else ''}  file {name}\n"
                    f"    {describe(s, st)}\n")
        if beat:
            self.pb[cat] = t

    def _new_record(self, info, check):
        t = info["summit_time"]
        c = category_of(info)
        self.record[c] = t
        self.n_record += 1
        stem = f"record_{c.replace(' ', '_')}_{self.n_record:03d}_{t:.2f}"
        replay = self._replay(info)
        path = self.run / f"{stem}.json"
        path.write_text(json.dumps(replay))
        ghost = self.run / f"{stem}_ghost.json"
        ghost.write_text(json.dumps(pb.ghost_of(replay, c)))
        if info["game"] == 0:  # the window shows game 0: red = its fastest record, the board lists both
            self.shown[c] = {"time": t, "truck": info["truck"], "replay": str(path)}
            top = min(self.shown, key=lambda k: self.shown[k]["time"])
            tmp = self.run / "current_record.json.tmp"
            tmp.write_text(json.dumps({**self.shown[top], "category": top, "version": self.n_record,
                                       "records": {k: v["time"] for k, v in self.shown.items()}}))
            os.replace(tmp, self.run / "current_record.json")
        with open(self.run / "records.csv", "a", newline="") as f:
            csv.writer(f).writerow([time.strftime("%H:%M:%S"), f"{t:.3f}", info["game"], info["truck"] + 1,
                                    info["settings"]["kind"], json.dumps(info["settings"]), path.name, ghost.name, c])
        print(f"NEW RECORD ({c} start) {t:.3f} s by game {info['game']} truck {info['truck'] + 1} ({info['settings']['kind']}; replay checked: "
              f"upright {check['upright']:.2f}, max {check['max_speed_kmh']:.0f} km/h)", flush=True)

    def _trim(self):
        """Over the cap: delete other-episode files (oldest first), then the slowest best laps,
        until 90 % of it. Every deletion is written to deleted.txt; the logs keep every entry."""
        files = sorted((DATA / "all_laps").glob("*.npz"), key=lambda f: f.stat().st_mtime) \
            + sorted((DATA / "best_laps").glob("*.npz"), reverse=True)
        gone = []
        while files and self.mb > 0.9 * self.cap_mb:
            f = files.pop(0)
            self.mb -= f.stat().st_size / 2**20
            f.unlink()
            gone.append(str(f.relative_to(DATA)))
        with open(DATA / "deleted.txt", "a") as f:
            f.write("".join(f"{time.strftime('%Y-%m-%d %H:%M:%S')}  size cap {self.cap_mb:.0f} MB  {g}\n" for g in gone))
        print(f"data folder over {self.cap_mb:.0f} MB: deleted {len(gone)} lap files (see deleted.txt), now {self.mb:.0f} MB",
              flush=True)


def drive(vn, model, n, on_end, keep_going):
    """The loop: predict in blocks, step, hand each finished episode (with its python rows) to on_end."""
    steps = Steps(n)
    obs = vn.reset()
    k = 0
    while keep_going(k):
        norm = obs["obs"]
        raw = vn.get_original_obs()["obs"]
        pol = policy_actions(model, norm)
        sent = np.clip(pol, -1.0, 1.0)
        steps.add(raw, norm, pol, sent)
        obs, _, _, infos = vn.step(sent)
        k += 1
        for j, info in enumerate(infos):
            if "end" in info:
                py, s0 = steps.take(j, k)
                on_end(j, info, py, s0, k)
    return k


def open_env(model_path, games, trucks, seed, headless, log_dir, **godot_args):
    """The games and the frozen VecNormalize around them."""
    env = make_env(games, trucks, seed, show_window=not headless, log_dir=log_dir, **godot_args)
    vn = VecNormalize.load(str(model_path.with_name(model_path.stem + "_vecnormalize.pkl")), env)
    vn.training = False  # the scaling as saved; never updated
    vn.norm_reward = False
    return env, vn, [e.proc for e in env.venv.envs]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="runs/mountain_v4ft/best/model.zip", help="frozen model (read only)")
    ap.add_argument("--trucks", type=int, default=100, help="trucks per game")
    ap.add_argument("--headless", action="store_true", help="no window: data collection as fast as the CPU goes")
    ap.add_argument("--games", type=int, default=1, help="games side by side (headless; each uses one CPU core)")
    ap.add_argument("--graphics", choices=["low", "medium"], default="low")
    ap.add_argument("--view", choices=["dots", "none", "all"], default="dots",
                    help="dots: trucks invisible, one dot each (V toggles); none: no dots; all: every truck model drawn")
    ap.add_argument("--checkers", type=int, default=2, help="replay-checker processes side by side")
    ap.add_argument("--save-below", type=float, default=27.0, help="legit laps faster than this (s) go to best_laps/")
    ap.add_argument("--data-cap-mb", type=float, default=2048, help="size cap of the data folder")
    ap.add_argument("--data-dir", help="where the data goes (default data/swarm; tests: somewhere else)")
    ap.add_argument("--minutes", type=float, help="stop by itself after this long")
    ap.add_argument("--physics", choices=["classic", "pro_v1"], default="classic",
                    help="truck physics; pro_v1 data goes to data/swarm2_pro_v1 by default (never mixed)")
    ap.add_argument("--seed", type=int, default=0, help="game g uses seed + g")
    ap.add_argument("--shot", help="save a screenshot to this .png every minute")
    a = ap.parse_args()
    global DATA
    DATA = Path(a.data_dir).resolve() if a.data_dir else ROOT / "data" / ("swarm2" if a.physics == "classic" else "swarm2_" + a.physics)
    if a.games > 1 and not a.headless:
        ap.error("--games needs --headless (one window only)")

    run = DATA / "runs" / time.strftime("%Y%m%d_%H%M%S")
    run.mkdir(parents=True)
    path = ROOT / a.model
    model = PPO.load(path, device="cpu")  # frozen: only the policy's forward pass is used
    meta = versions(path)
    meta.update(action_repeat=3, decision_dt_s=DT, inference_block=CHUNK, torch_threads=1, save_below_s=a.save_below,
                physics=a.physics)
    n = a.trucks * a.games
    print(f"model {path} ({model.observation_space['obs'].shape[0]} inputs), {a.games} game(s) x {a.trucks} trucks, "
          f"{'headless' if a.headless else 'window, view ' + a.view}, data to {DATA}", flush=True)
    extra = {"shot": str(Path(a.shot).resolve())} if a.shot and not a.headless else {}
    env, vn, procs = open_env(path, a.games, a.trucks, a.seed, a.headless, run, records=str(run),
                              old_pb=str(ROOT / OLD_PB_FILE), graphics=a.graphics, view=a.view, physics=a.physics, **extra)
    col = Collector(run, meta, a.save_below, a.data_cap_mb, a.checkers)

    def watchdog():  # godot_rl spins forever on a closed socket: stop when a game closes
        while all(p.poll() is None for p in procs):
            time.sleep(0.5)
        print("game closed: checking and saving the laps still waiting...", flush=True)
        for p in procs:
            if p.poll() is None:
                p.terminate()
        col.finish()
        print(f"saved: {col.n_best} best laps + {col.n_all} other episodes = {col.n_best + col.n_all} of the "
              f"{col.driven} episodes driven this run. stopped.", flush=True)
        os._exit(0)
    threading.Thread(target=watchdog, daemon=True).start()

    stat_file = open(run / "stats.csv", "w", newline="")
    stats = csv.writer(stat_file)
    stats.writerow(["minute", "episodes", "summits", "best_laps", "decisions_per_s", "real_time_factor", "game_ram_mb",
                    "script_ram_mb", "free_ram_mb", "game_cpu_pct", "script_cpu_pct", "data_mb"])
    gps, me = [psutil.Process(p.pid) for p in procs], psutil.Process()
    for p in gps + [me]:
        p.cpu_percent()
    t0 = last = time.time()
    count = {"ep": 0, "sum": 0, "k": 0}

    def on_end(j, info, py, s0, k):
        info["game"] = j // a.trucks
        info["env_seed"] = a.seed + info["game"]
        count["ep"] += 1
        count["sum"] += info["end"] == "summit"
        col.put((info, py, s0, k))

    def keep_going(k):
        nonlocal last
        if time.time() - last > 60:
            dps = (k - count["k"]) * n / (time.time() - last)
            count["k"], last = k, time.time()
            row = [round((last - t0) / 60, 1), count["ep"], count["sum"], col.n_best, round(dps), round(dps / (n * 20), 2),
                   round(sum(footprint_mb(p.pid) for p in procs)), round(footprint_mb(os.getpid())),
                   round(psutil.virtual_memory().available / 2**20), round(sum(p.cpu_percent() for p in gps)),
                   round(me.cpu_percent()), round(col.mb)]
            stats.writerow(row)
            stat_file.flush()
            print(f"{row[0]:.0f} min: {row[1]} episodes, {row[2]} summits, {row[3]} legit laps under {a.save_below} s, "
                  f"{row[4]} decisions/s (x{row[5]} real time per truck); RAM games {row[6]} MB, script {row[7]} MB, "
                  f"free {row[8]} MB; CPU games {row[9]} %, script {row[10]} %; data {row[11]} MB; "
                  f"waiting: {col.q.qsize()} to save, {col.cands.qsize()} to check; record {col.record}", flush=True)
        return a.minutes is None or time.time() - t0 < a.minutes * 60

    try:
        drive(vn, model, n, on_end, keep_going)
    except KeyboardInterrupt:
        print("stopping: checking and saving the laps still waiting...", flush=True)
    finally:
        stat_file.close()
        env.close()
        col.finish()
        print(f"saved: {col.n_best} best laps + {col.n_all} other episodes = {col.n_best + col.n_all} of the "
              f"{col.driven} episodes driven this run. stopped.", flush=True)
        os._exit(0)


if __name__ == "__main__":
    main()
