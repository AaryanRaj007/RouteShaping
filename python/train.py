"""PPO training on the mountain. Everything goes to runs/<name>/.

Start or resume (same command; resumes from the newest checkpoint if there is one):
    python/start_training.sh <name> [total_steps]       # background, survives closing the terminal
    python/.venv/bin/python python/train.py --name <name> --steps 100000   # foreground (tests)
Fine-tune from another run's model (its VecNormalize statistics come along; the bars to
beat, best eval time and records, start at that run's):
    python/start_training.sh <name> <steps> --init runs/<old>/best/model.zip --lr 1e-4 3e-5 --ent-coef 0.01 --patience 50
Race a PB (mountain_v5 on): --pb <dir made by python/pb.py init> adds the PB-memory
observations and reward terms, --practice 0.5 starts half the training episodes mid-lap
(evaluation always starts at the spawn). A normal-spawn lap faster than the PB is checked
(godot/tests/replay_check.gd) and, if it passes, becomes the PB for every truck while
training runs (python/pb.py update). --init from a 53-input model widens its first layer
with zero weights for the new inputs, so it drives exactly as before on the first step.
Record categories (mountain_v7 on; godot/scripts/lap_manager.gd): --pb-standard <dir> and
--pb-back-edge <dir> give each category its own PB (python/pb.py init --replay ... --category),
--pb-reward-only keeps the PB out of the observations (53 inputs: a v4ft model loads as is),
--start-mix a,b,c sets the shares of training-spread, back-edge and elsewhere spawns, and
--practice-from back_edge takes the practice starts from that category's PB. Evaluation then
runs per category (20 standard-spread spawns, 20 back-edge spawns, deterministic; the same
20 spawns of each at every evaluation, from fixed seeds), and best/
only updates when both summit 100 %, the standard mean is at most --standard-bar s, and the
mean of the two category means is the lowest so far (the first evaluation, before any
training, scores the starting model). Records, replays and PB updates are kept per category.
Stop (saves a checkpoint first):
    python/stop_training.sh <name>
Status:
    python/.venv/bin/python python/status.py [<name>]
    python/.venv/bin/tensorboard --logdir runs

runs/<name>/: train.log, train.pid, config.json, state.json (evaluation history, for
resuming), status.json, checkpoints/ (newest 5, each with its VecNormalize statistics),
best/ (highest evaluation summit rate), evals.csv, records.csv, replays/, tb/.
"""
import argparse
import collections
import csv
import json
import os
import signal
import subprocess
import sys
import time
from collections import deque
from pathlib import Path

import numpy as np
import psutil
import torch
from sil import SelfImitation
from stable_baselines3 import PPO
from stable_baselines3.common.callbacks import BaseCallback
from stable_baselines3.common.utils import set_random_seed
from stable_baselines3.common.vec_env import VecNormalize

from mtrl import ENDS, ROOT, RecordTracker, footprint_mb, format_status, make_env

DEFAULTS = {"steps": 10_000_000, "parallel": 3, "agents": 8, "seed": 0,
            "init": None, "lr": [3e-4, 3e-5], "ent_coef": 0.005, "patience": 20, "beat": None,
            "pb": None, "practice": 0.0, "min_std": 0.0, "vary": 0.0, "sil": 0.0,
            "pb_standard": None, "pb_back_edge": None, "pb_reward_only": False, "start_mix": None,
            "practice_from": "standard", "standard_bar": None, "physics": "classic"}
CATEGORIES = {"standard": "pb_standard", "back edge": "pb_back_edge"}  # record category -> its PB setting
CATEGORY_EVAL_AGENTS = 20                # evaluation episodes per category: the same 20 starts every time (fixed_starts)
CATEGORY_EVAL_MIX = {"standard": "1,0,0", "back edge": "0,1,0"}  # evaluation spawns of each category
GAMMA = 0.998
# VecNormalize caps each scaled reward. At 10 (SB3's default) the summit step (about 27,
# scaled by the return spread 2.2 to 12) was cut to 10 all through mountain_v2: a 26 s and
# a 28 s summit looked the same. 100 is above any reward the game can pay.
CLIP_REWARD = 100.0
CHECKPOINT_MINUTES = 10
KEEP_CHECKPOINTS = 5
EVAL_EVERY = 100_000      # steps (decisions over all trucks)
EVAL_PARALLEL, EVAL_AGENTS = 2, 5  # 10 evaluation episodes at once
STATUS_SECONDS = 60       # status.json
SUMMARY_MINUTES = 5       # summary in train.log
DISK_LIMIT_MB = 3000
CALIBRATE_STEPS = 2000    # widened warm start: env steps of the old policy that set the new inputs' statistics


def linear(start, end):
    """Learning rate from start to end over the planned steps."""
    return lambda progress_remaining: end + (start - end) * progress_remaining


def new_model(env, run, cfg):
    return PPO(
        "MultiInputPolicy", env, device="cpu", verbose=0, tensorboard_log=str(run / "tb"),
        policy_kwargs=dict(net_arch=dict(pi=[256, 256], vf=[256, 256]), log_std_init=-0.5),
        learning_rate=linear(*cfg["lr"]),
        n_steps=512,            # per truck: 24 trucks -> 12,288 decisions per update
        batch_size=2048,        # 6 minibatches
        n_epochs=10,
        gamma=GAMMA,            # 1 / (1 - gamma) = 500 decisions = 25 s of driving
        gae_lambda=0.95,
        clip_range=0.2,
        ent_coef=cfg["ent_coef"],  # 0.001 let the action spread collapse to 0.08 in mountain_v1
        max_grad_norm=0.5,
        target_kl=0.03,         # cut an update short if the policy moves too far
    )


def dir_mb(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file()) / 2**20


class Trainer(BaseCallback):
    """Checkpoints, evaluation with the real goal, early stop, status and summaries."""

    def __init__(self, run, cfg, state, eval_env, records, pb=None):
        super().__init__()
        self.run, self.cfg, self.st, self.eval_env, self.records, self.pb = run, cfg, state, eval_env, records, pb
        self.recent = deque(maxlen=100)
        self.starts = collections.Counter()  # v7: every training episode by (practice or spawn, category)
        now = time.time()
        self.last_ckpt = self.last_status = self.last_summary = self.t0 = now
        self.steps0 = None
        self.rate = 0.0
        self.rate_mark = (now, 0)
        self.sil = SelfImitation(cfg["parallel"] * cfg["agents"], GAMMA, cfg["sil"]) if cfg["sil"] else None
        self.prev_raw = None

    # --- saving
    def save(self, folder, stem):
        folder.mkdir(parents=True, exist_ok=True)
        self.model.save(folder / f"{stem}.zip")
        self.training_env.save(str(folder / f"{stem}_vecnormalize.pkl"))

    def checkpoint(self):
        ck = self.run / "checkpoints"
        self.save(ck, f"step_{self.num_timesteps}")
        zips = sorted(ck.glob("step_*.zip"), key=lambda p: int(p.stem[5:]))
        for z in zips[:-KEEP_CHECKPOINTS]:
            z.unlink()
            z.with_name(z.stem + "_vecnormalize.pkl").unlink(missing_ok=True)
        (self.run / "state.json").write_text(json.dumps(self.st, indent=1))
        self.last_ckpt = time.time()

    # --- evaluation: deterministic, real goal only
    def _run_eval(self, venv):
        obs = venv.reset()
        results = [None] * venv.num_envs
        while any(r is None for r in results):
            action, _ = self.model.predict(self.training_env.normalize_obs(obs), deterministic=True)
            obs, _, done, infos = venv.step(action)
            for i, info in enumerate(infos):
                if done[i] and results[i] is None and "end" in info:
                    results[i] = info
                    self.records.see(info, "eval")
        return results

    def evaluate_categories(self):
        """v7: one evaluation per record category; best/ only on 100 % in both, the standard
        mean at most the bar, and the lowest mean of the category means so far."""
        res = {}
        for cat, venv in self.eval_env.items():
            results = self._run_eval(venv)
            ok = [r for r in results if "summit_time" in r and r.get("category") == cat]
            times = [r["summit_time"] for r in ok]
            res[cat] = {"success_rate": len(ok) / len(results), "mean_time": float(np.mean(times)) if times else None,
                        "best_time": min(times) if times else None,
                        "other_category": sum("summit_time" in r and r.get("category") != cat for r in results),
                        "ends": "|".join(r["end"] for r in results)}
        st = self.st
        c = st.setdefault("categories", {"best_score": None, "best_time": {}})
        bar = self.cfg["standard_bar"]
        std = res.get("standard")
        qualifies = all(v["success_rate"] == 1.0 for v in res.values()) and (
            bar is None or std is None or (std["mean_time"] is not None and std["mean_time"] <= bar))
        score = float(np.mean([v["mean_time"] for v in res.values()])) if qualifies else None
        improved = saved = False
        if qualifies and (c["best_score"] is None or score < c["best_score"]):
            c["best_score"] = score
            self.save(self.run / "best", "model")
            (self.run / "best" / "eval.json").write_text(json.dumps({"step": self.num_timesteps, "score": score, "categories": res}))
            improved = saved = True
        rates = c.setdefault("best_rate", {})  # p1: a run from scratch improves by summiting more before it is timed
        for cat, v in res.items():
            if v["success_rate"] > rates.get(cat, 0.0):
                improved = True
                rates[cat] = v["success_rate"]
            old = c["best_time"].get(cat)
            if v["best_time"] is not None and (old is None or v["best_time"] < old):
                improved = improved or old is None or v["best_time"] < old - 0.1
                c["best_time"][cat] = v["best_time"]
        st["evals_since_improvement"] = 0 if improved else st["evals_since_improvement"] + 1
        st["eval"] = {"step": self.num_timesteps, "qualifies": qualifies, "score": score,
                      **{cat: {k: v[k] for k in ("success_rate", "mean_time", "best_time", "other_category")} for cat, v in res.items()}}
        for cat, v in res.items():
            key = cat.replace(" ", "_")
            self.logger.record(f"eval_{key}/success_rate", v["success_rate"])
            if v["mean_time"] is not None:
                self.logger.record(f"eval_{key}/mean_summit_time", v["mean_time"])
                self.logger.record(f"eval_{key}/best_summit_time", v["best_time"])
        new = not (self.run / "evals.csv").exists()
        with open(self.run / "evals.csv", "a", newline="") as f:
            w = csv.writer(f)
            if new:
                w.writerow(["step", "category", "success_rate", "mean_summit_time_s", "best_summit_time_s", "other_category",
                            "qualifies", "score", "saved_best", "ends", "wall_clock"])
            for cat, v in res.items():
                w.writerow([self.num_timesteps, cat, v["success_rate"], v["mean_time"], v["best_time"], v["other_category"],
                            qualifies, score, saved, v["ends"], time.strftime("%Y-%m-%d %H:%M:%S")])
        def t(x):
            return "-" if x is None else f"{x:.3f}"
        print(f"eval at {self.num_timesteps:,}: " + "; ".join(
            f"{cat} {v['success_rate']:.0%} mean {t(v['mean_time'])} best {t(v['best_time'])}" for cat, v in res.items())
            + f"; qualifies {qualifies}, score {t(score)} (best {t(c['best_score'])}{', saved to best/' if saved else ''}), "
            f"no improvement for {st['evals_since_improvement']}; RAM {self.ram_mb():.0f} MB", flush=True)

    def evaluate(self):
        if isinstance(self.eval_env, dict):
            return self.evaluate_categories()
        results = self._run_eval(self.eval_env)
        times = [r["summit_time"] for r in results if "summit_time" in r]
        rate = len(times) / len(results)
        mean_t, best_t = (float(np.mean(times)), min(times)) if times else (None, None)
        st = self.st
        improved = rate > st["best_eval_rate"] or (best_t is not None and (st["best_eval_time"] is None or best_t < st["best_eval_time"] - 0.1))
        if rate > st["best_eval_rate"] or (times and rate == st["best_eval_rate"] and mean_t < st["best_eval_rate_mean"]):
            st["best_eval_rate"], st["best_eval_rate_mean"] = rate, mean_t if times else 1e9
            self.save(self.run / "best", "model")
            (self.run / "best" / "eval.json").write_text(json.dumps({"step": self.num_timesteps, "success_rate": rate, "mean_time": mean_t}))
        if best_t is not None and (st["best_eval_time"] is None or best_t < st["best_eval_time"]):
            st["best_eval_time"] = best_t
        if improved:
            st["evals_since_improvement"] = 0
        elif st["best_eval_rate"] > 0:  # patience only counts once the summit has been reached
            st["evals_since_improvement"] += 1
        st["eval"] = {"step": self.num_timesteps, "success_rate": rate, "mean_time": mean_t, "best_time": best_t}
        self.logger.record("eval/success_rate", rate)
        if times:
            self.logger.record("eval/mean_summit_time", mean_t)
            self.logger.record("eval/best_summit_time", best_t)
        new = not (self.run / "evals.csv").exists()
        with open(self.run / "evals.csv", "a", newline="") as f:
            w = csv.writer(f)
            if new:
                w.writerow(["step", "success_rate", "mean_summit_time_s", "best_summit_time_s", "ends", "wall_clock"])
            w.writerow([self.num_timesteps, rate, mean_t, best_t, "|".join(r["end"] for r in results), time.strftime("%Y-%m-%d %H:%M:%S")])
        print(f"eval at {self.num_timesteps:,}: success {rate:.0%}, mean summit {mean_t}, best {best_t}, "
              f"no improvement for {st['evals_since_improvement']}", flush=True)

    # --- status
    def status(self, state="running"):
        now = time.time()
        r = list(self.recent)
        terms = {k: float(np.mean([i["terms"][k] for i in r])) for k in r[0]["terms"]} if r else {}
        done = self.num_timesteps - self.steps0
        avg = done / max(now - self.t0, 1e-6)
        st = {
            "name": self.run.name, "pid": os.getpid(), "state": state, "updated": now,
            "planned_steps": self.cfg["steps"], "steps": self.num_timesteps, "steps_per_s": self.rate or avg,
            "eta_s": (self.cfg["steps"] - self.num_timesteps) / avg if avg > 0 else None,
            "recent_episodes": len(r),
            "train_success_rate": float(np.mean([i["is_success"] for i in r])) if r else 0.0,
            "ep_reward_mean": float(np.mean([i["episode"]["r"] for i in r])) if r else 0.0,
            "ep_seconds_mean": float(np.mean([i["seconds"] for i in r])) if r else 0.0,
            "terms": terms, "ends": {e: float(np.mean([i["end"] == e for i in r])) if r else 0.0 for e in ENDS},
            "best_summit_time": self.records.best, "eval": self.st.get("eval"),
            "best_eval_rate": self.st["best_eval_rate"], "evals_since_improvement": self.st["evals_since_improvement"],
            "disk_mb": dir_mb(self.run),
        }
        if isinstance(self.pb, dict):  # v7: a PB per record category
            mid = [i for i in r if i.get("midlap")]
            st["categories"] = {cat: {"pb": {k: u.current()[k] for k in ("time", "version", "source")}, "updates": u.results[-5:],
                                      "record": self.records.by[cat].best,
                                      "train_share": float(np.mean([i.get("category") == cat for i in r])) if r else 0.0,
                                      "train_success": float(np.mean([i["is_success"] for i in r if i.get("category") == cat] or [0.0]))}
                                for cat, u in self.pb.items()}
            st["midlap_share"] = len(mid) / len(r) if r else 0.0
            st["midlap_success"] = float(np.mean([i["is_success"] for i in mid])) if mid else 0.0
            st["action_std"] = [round(float(x), 3) for x in self.model.policy.log_std.exp().detach()]
            st["starts_all_episodes"] = dict(self.starts)
        elif self.pb:
            cur = self.pb.current()
            mid = [i for i in r if i.get("midlap")]
            st["pb"] = {"time": cur["time"], "version": cur["version"], "source": cur["source"],
                        "midlap_share": len(mid) / len(r) if r else 0.0,
                        "midlap_success": float(np.mean([i["is_success"] for i in mid])) if mid else 0.0,
                        "varied_share": float(np.mean([bool(i.get("varied")) for i in r])) if r else 0.0,
                        "varied_success": float(np.mean([i["is_success"] for i in r if i.get("varied")] or [0.0])),
                        "action_std": [round(float(x), 3) for x in self.model.policy.log_std.exp().detach()],
                        "updates": self.pb.results[-5:]}
        if self.sil:
            st["sil"] = self.sil.last
        (self.run / "status.json").write_text(json.dumps(st, indent=1))
        return st

    def ram_mb(self):
        me = psutil.Process()
        return sum(footprint_mb(p.pid) for p in [me] + me.children(recursive=True))

    def _on_rollout_start(self):
        if self.sil:  # between PPO updates: copy the fastest laps where they beat the value net's guess
            self.sil.update(self.model.policy, self.training_env.normalize_obs)
        # Exploration floor: the action spread never collapses below min_std (mountain_v1 fell to 0.08)
        if self.cfg["min_std"] > 0:
            with torch.no_grad():
                self.model.policy.log_std.clamp_(min=float(np.log(self.cfg["min_std"])))

    def _on_training_start(self):
        self.steps0 = self.num_timesteps
        self.rate_mark = (time.time(), self.num_timesteps)
        if isinstance(self.eval_env, dict) and self.num_timesteps == 0:  # v7: score the starting model first
            self.evaluate()
        if self.sil:
            self.prev_raw = self.training_env.get_original_obs()["obs"].copy()

    def _on_step(self):
        if self.sil:
            self.sil.step(self.prev_raw, self.locals["actions"], self.locals["rewards"], self.locals["dones"], self.locals["infos"])
            self.prev_raw = self.training_env.get_original_obs()["obs"].copy()
        for info in self.locals["infos"]:
            if "terms" in info:
                self.recent.append(info)
                self.starts[("practice" if info.get("midlap") else "spawn") + ", " + info.get("category", "standard")] += 1
        now = time.time()
        for u in (self.pb.values() if isinstance(self.pb, dict) else [self.pb] if self.pb else []):
            u.poll()
        if self.num_timesteps >= self.st["next_eval"]:
            self.st["next_eval"] = self.num_timesteps - self.num_timesteps % EVAL_EVERY + EVAL_EVERY
            self.evaluate()
        if now - self.last_status > STATUS_SECONDS:
            t, n = self.rate_mark
            self.rate = (self.num_timesteps - n) / (now - t)
            self.rate_mark = (now, self.num_timesteps)
            self.last_status = now
            st = self.status()
            if now - self.last_summary > SUMMARY_MINUTES * 60:
                self.last_summary = now
                print("\n" + format_status(st, self.ram_mb()) + "\n", flush=True)
            if st["disk_mb"] > DISK_LIMIT_MB:
                print(f"STOP: run folder is {st['disk_mb']:.0f} MB, over {DISK_LIMIT_MB} MB", flush=True)
                self.st["stopped"] = "disk limit"
                return False
        if now - self.last_ckpt > CHECKPOINT_MINUTES * 60:
            self.checkpoint()
        if self.st["evals_since_improvement"] >= self.cfg["patience"]:
            print(f"STOP: no better success rate or best summit time in {self.cfg['patience']} evaluations", flush=True)
            self.st["stopped"] = "no improvement"
            return False
        return True


class CategoryRecords(RecordTracker):
    """v7: logs like RecordTracker; records, replays and PB offers per record category."""

    def __init__(self, run_dir, categories):
        super().__init__(run_dir)
        self.by = {c: RecordTracker(run_dir, category=c) for c in categories}

    def see(self, info, source):
        for r in self.by.values():
            r.num_timesteps = self.num_timesteps
            r.see(info, source)


class PBUpdater:
    """Hands a new record lap to python/pb.py update in the background (one at a time;
    the fastest waiting lap goes next) and makes the records bar follow the PB."""

    def __init__(self, pb_dir, records):
        self.dir, self.records, self.proc, self.waiting, self.results = Path(pb_dir), records, None, None, []

    def current(self):
        return json.loads((self.dir / "current" / "pb.json").read_text())

    def offer(self, replay, t, source):
        if self.waiting is None or t < self.waiting[1]:
            self.waiting = (replay, t, source)
        self.poll()

    def poll(self):
        if self.proc is not None:
            if self.proc.poll() is None:
                return
            out = self.proc.stdout.read().strip().splitlines()
            r = json.loads(out[-1]) if out else {"result": "update failed", "replay": self.proc.args[-3]}
            self.proc = None
            self.results.append({k: r.get(k) for k in ("result", "time", "version", "source")})
            why = ", ".join(r.get("check", {}).get("reasons", []))
            print(f"PB UPDATE: {r.get('result')} {r.get('time', 0):.3f} s ({r.get('source')})"
                  + (f" -> version {r['version']}" if r.get("version") else "") + (f": {why}" if why else ""), flush=True)
        self.records.best = min(self.records.best or 1e9, self.current()["time"])
        if self.waiting is not None:
            replay, t, source = self.waiting
            self.waiting = None
            if t < self.current()["time"]:
                self.proc = subprocess.Popen([sys.executable, str(ROOT / "python" / "pb.py"), "update", "--dir", str(self.dir),
                                              "--replay", str(replay), "--source", source],
                                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=ROOT)


def widen(init, env, run, cfg):
    """New model and VecNormalize for env from a model with fewer inputs: every layer is
    copied; the first layers get zero weights for the new inputs (appended at the end), so
    actions and values start exactly as the old model's. Input statistics: the old ones for
    the old inputs, kept at their full weight (a small weight let them drift within a few
    updates and wrecked the driving in the first test), and for the new inputs the mean and
    variance over CALIBRATE_STEPS steps of the old policy driving."""
    import pickle
    old = PPO.load(init, device="cpu")
    old_vn = pickle.loads(init.with_name(init.stem + "_vecnormalize.pkl").read_bytes())
    vn = VecNormalize(env, gamma=GAMMA, clip_obs=old_vn.clip_obs, clip_reward=CLIP_REWARD)
    n_old = old_vn.obs_rms["obs"].mean.shape[0]
    rms = vn.obs_rms["obs"]
    rms.mean[:n_old], rms.var[:n_old] = old_vn.obs_rms["obs"].mean, old_vn.obs_rms["obs"].var
    rms.count = old_vn.obs_rms["obs"].count
    vn.ret_rms = old_vn.ret_rms
    model = new_model(vn, run, cfg)
    new_sd, report = model.policy.state_dict(), []
    for k, v in old.policy.state_dict().items():
        if new_sd[k].shape == v.shape:
            new_sd[k] = v.clone()
        elif k.endswith("0.weight") and new_sd[k].shape[0] == v.shape[0] and new_sd[k].shape[1] > v.shape[1]:
            w = torch.zeros_like(new_sd[k])
            w[:, :v.shape[1]] = v
            new_sd[k] = w
            report.append(f"{k} {tuple(v.shape)} -> {tuple(w.shape)}, new columns 0")
        else:
            raise SystemExit(f"can't widen {k}: {tuple(v.shape)} -> {tuple(new_sd[k].shape)}")
    model.policy.load_state_dict(new_sd)
    vn.training = False  # calibrate: the new inputs' statistics from the old policy's driving
    obs, raw = vn.reset(), []
    for _ in range(CALIBRATE_STEPS):
        obs, _, _, _ = vn.step(model.predict(obs, deterministic=False)[0])
        raw.append(vn.get_original_obs()["obs"][:, n_old:])
    raw = np.concatenate(raw)
    rms.mean[n_old:], rms.var[n_old:] = raw.mean(0), np.maximum(raw.var(0), 1e-4)
    vn.training = True
    print(f"warm start from {init}: all layers copied; " + "; ".join(report)
          + f"; inputs {n_old} -> {rms.mean.shape[0]}: old input statistics kept (count {rms.count:.0f}), new ones from"
          f" {len(raw):,} samples: mean {np.round(rms.mean[n_old:], 3).tolist()}, std {np.round(np.sqrt(rms.var[n_old:]), 3).tolist()}"
          "; return statistics kept", flush=True)
    return model, vn


def background(run, argv):
    """Re-run this script detached: own session, caffeinate, output to train.log."""
    log = open(run / "train.log", "a")
    env = dict(os.environ, PYTHONUNBUFFERED="1")
    p = subprocess.Popen(["caffeinate", "-is", sys.executable, os.path.abspath(__file__), *argv],
                         stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                         start_new_session=True, cwd=ROOT, env=env)
    print(f"Training {run.name} in the background (caffeinate pid {p.pid}).\n  log:    {run / 'train.log'}\n"
          f"  status: python/.venv/bin/python python/status.py {run.name}\n  stop:   python/stop_training.sh {run.name}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True, help="run folder: runs/<name>")
    ap.add_argument("--steps", type=int, help=f"planned total decisions over all trucks (default {DEFAULTS['steps']:,})")
    ap.add_argument("--parallel", type=int, help=f"Godot processes (default {DEFAULTS['parallel']})")
    ap.add_argument("--agents", type=int, help=f"trucks per Godot process (default {DEFAULTS['agents']})")
    ap.add_argument("--seed", type=int)
    ap.add_argument("--init", help="new run only: start from this model .zip (and its _vecnormalize.pkl)")
    ap.add_argument("--lr", type=float, nargs=2, metavar=("START", "END"), help="learning rate, linear over the run (default 3e-4 3e-5)")
    ap.add_argument("--ent-coef", type=float, help="entropy bonus (default 0.005)")
    ap.add_argument("--patience", type=int, help="evaluations without improvement before stopping (default 20)")
    ap.add_argument("--pb", help="PB memory folder (python/pb.py init): PB observations, reward and updates")
    ap.add_argument("--practice", type=float, help="share of training episodes that start mid-lap (needs --pb)")
    ap.add_argument("--vary", type=float, help="share of crest practice starts varied widely: other speeds, angles, lines (mountain_v6)")
    ap.add_argument("--sil", type=float, help="self-imitation weight (python/sil.py; default 0 = off)")
    ap.add_argument("--pb-standard", help="v7: PB folder of the standard category (python/pb.py init --replay ... --category standard)")
    ap.add_argument("--pb-back-edge", help="v7: PB folder of the back-edge category")
    ap.add_argument("--pb-reward-only", action="store_true", default=None, help="v7: PB in the reward only, no PB observations (53 inputs)")
    ap.add_argument("--start-mix", help="v7: shares of training-spread, back-edge and elsewhere spawns, e.g. 0.45,0.40,0.15")
    ap.add_argument("--practice-from", choices=["standard", "back_edge"], help="v7: category whose PB gives the practice starts")
    ap.add_argument("--standard-bar", type=float, help="v7: best/ needs the standard evaluation mean at most this (s)")
    ap.add_argument("--physics", choices=["classic", "pro_v1"], help="truck physics (default classic; configs without it are classic)")
    ap.add_argument("--min-std", type=float, help="floor for each action's spread (default 0 = none)")
    ap.add_argument("--editor", action="store_true", help="use the game playing in the editor (no evaluation)")
    ap.add_argument("--background", action="store_true", help="detach and keep running after the terminal closes")
    a = ap.parse_args()

    run = ROOT / "runs" / a.name
    run.mkdir(parents=True, exist_ok=True)
    pid_file = run / "train.pid"
    if pid_file.exists() and psutil.pid_exists(int(pid_file.read_text())) and int(pid_file.read_text()) != os.getpid():
        sys.exit(f"{a.name} is already running (pid {pid_file.read_text()}). Stop it with python/stop_training.sh {a.name}")
    if a.background:
        return background(run, [x for x in sys.argv[1:] if x != "--background"])

    # Settings: first start writes config.json; a resume keeps it unless told otherwise.
    cfg_file = run / "config.json"
    cfg = dict(DEFAULTS, **(json.loads(cfg_file.read_text()) if cfg_file.exists() else {}))
    cfg.update({k: v for k, v in vars(a).items() if k in DEFAULTS and v is not None})
    cfg_file.write_text(json.dumps(cfg, indent=1))
    state_file = run / "state.json"
    state = {"best_eval_rate": 0.0, "best_eval_rate_mean": 1e9, "best_eval_time": None,
             "evals_since_improvement": 0, "next_eval": EVAL_EVERY}
    if state_file.exists():
        state.update(json.loads(state_file.read_text()))
    state.pop("stopped", None)
    if cfg["init"] and not state_file.exists():  # fine-tune: the old run's bests are the bars to beat
        old = json.loads((ROOT / cfg["init"]).parent.parent.joinpath("state.json").read_text())
        state.update({k: old[k] for k in ("best_eval_rate", "best_eval_rate_mean", "best_eval_time")})
        cfg["beat"] = old["best_eval_time"]
        cfg_file.write_text(json.dumps(cfg, indent=1))

    pid_file.write_text(str(os.getpid()))
    signal.signal(signal.SIGTERM, signal.default_int_handler)  # stop_training.sh: save, then exit
    set_random_seed(cfg["seed"])
    ckpts = sorted((run / "checkpoints").glob("step_*.zip"), key=lambda p: int(p.stem[5:]))
    ckpts = [c for c in ckpts if c.with_name(c.stem + "_vecnormalize.pkl").exists()]
    print(f"\n=== {time.strftime('%Y-%m-%d %H:%M:%S')} {'resuming from ' + ckpts[-1].name if ckpts else 'new run'}: {cfg}", flush=True)
    pb_args = {"pb": str((ROOT / cfg["pb"]).resolve())} if cfg["pb"] else {}
    if cfg["pb"]:
        pb_args["practice"] = cfg["practice"]
        if cfg["vary"]:
            pb_args["vary"] = cfg["vary"]
    if cfg["physics"] != "classic":  # pro_v1: the game picks scenes/truck_tuning_pro.tres and the _pro_v1 fields
        pb_args["physics"] = cfg["physics"]
    cats = {c: cfg[k] for c, k in CATEGORIES.items() if cfg[k]}
    if cats:  # v7: a PB per record category
        pb_args = {**({"physics": cfg["physics"]} if cfg["physics"] != "classic" else {}),
                   **{f"pb_{c.replace(' ', '_')}": str((ROOT / d).resolve()) for c, d in cats.items()}}
        pb_args.update(practice=cfg["practice"], practice_from=cfg["practice_from"])
        if cfg["pb_reward_only"]:
            pb_args["pb_reward_only"] = 1
        if cfg["start_mix"]:
            pb_args["start_mix"] = cfg["start_mix"]
    env = make_env(1 if a.editor else cfg["parallel"], cfg["agents"], cfg["seed"], editor=a.editor, log_dir=run, **pb_args)
    eval_env = None
    try:
        if ckpts:
            env = VecNormalize.load(str(ckpts[-1].with_name(ckpts[-1].stem + "_vecnormalize.pkl")), env)
            env.clip_reward = CLIP_REWARD
            model = PPO.load(ckpts[-1], env=env, device="cpu", tensorboard_log=str(run / "tb"))
        elif cfg["init"] and PPO.load(ROOT / cfg["init"], device="cpu").observation_space["obs"].shape != env.observation_space["obs"].shape:
            model, env = widen(ROOT / cfg["init"], env, run, cfg)
            model.ent_coef = cfg["ent_coef"]
        elif cfg["init"]:
            init = ROOT / cfg["init"]
            env = VecNormalize.load(str(init.with_name(init.stem + "_vecnormalize.pkl")), env)
            env.clip_reward = CLIP_REWARD
            sched = linear(*cfg["lr"])
            model = PPO.load(init, env=env, device="cpu", tensorboard_log=str(run / "tb"),
                             custom_objects={"learning_rate": sched, "lr_schedule": sched, "ent_coef": cfg["ent_coef"]})
            model.num_timesteps = 0  # this run counts its own steps
            print(f"fine-tuning {cfg['init']}: lr {cfg['lr']}, ent_coef {model.ent_coef}, clip_reward {env.clip_reward}, " + (
                  f"best/ per category (standard bar {cfg['standard_bar']} s)" if cats else
                  f"bars: eval best {state['best_eval_time']:.2f} s, best/ needs {state['best_eval_rate']:.0%} at mean < {state['best_eval_rate_mean']:.2f} s"), flush=True)
        else:
            env = VecNormalize(env, gamma=GAMMA, clip_obs=10.0, clip_reward=CLIP_REWARD)
            model = new_model(env, run, cfg)
        if not a.editor and cats:  # v7: one evaluation game per category, deterministic spawns of that category
            eval_env = {c: make_env(1, CATEGORY_EVAL_AGENTS, seed=10_000 + k, log_dir=run, port=11008 + cfg["parallel"] + k,
                                    **dict(pb_args, practice=0.0, start_mix=CATEGORY_EVAL_MIX[c], fixed_starts=1))
                        for k, c in enumerate(cats)}
        elif not a.editor:
            eval_args = dict(pb_args, practice=0.0, vary=0.0) if cfg["pb"] else {}
            eval_env = make_env(EVAL_PARALLEL, EVAL_AGENTS, seed=10_000, log_dir=run,
                                port=11008 + cfg["parallel"], **eval_args)
        records = CategoryRecords(run, cats) if cats else RecordTracker(run, bar=cfg["beat"])
        pb = None
        if cats:
            pb = {c: PBUpdater(ROOT / d, records.by[c]) for c, d in cats.items()}
            for c, u in pb.items():
                records.by[c].on_record = u.offer
                u.poll()  # each category's records bar starts at its PB
        elif cfg["pb"]:
            pb = PBUpdater(ROOT / cfg["pb"], records)
            records.on_record = pb.offer
            pb.poll()  # the records bar starts at the PB
        trainer = Trainer(run, cfg, state, eval_env, records, pb)
        if a.editor:
            state["next_eval"] = float("inf")
        print(f"{env.num_envs} trucks; planned {cfg['steps']:,} steps, at {model.num_timesteps:,} now", flush=True)
        try:
            model.learn(max(cfg["steps"] - model.num_timesteps, 0), callback=[records, trainer],
                        reset_num_timesteps=False, tb_log_name="ppo")
            end = state.get("stopped") or "finished"
        except KeyboardInterrupt:
            end = "stopped by you"
        except Exception:
            trainer.checkpoint()  # keep what was learned, then show the error
            trainer.status("crashed")
            raise
        trainer.checkpoint()
        trainer.status(end)
        print(f"=== {time.strftime('%Y-%m-%d %H:%M:%S')} {end} at {model.num_timesteps:,} steps; checkpoint saved", flush=True)
    finally:
        env.close()
        for e in (eval_env.values() if isinstance(eval_env, dict) else [eval_env] if eval_env else []):
            e.close()
        pid_file.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
