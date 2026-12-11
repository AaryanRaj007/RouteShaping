"""Shared bits for train.py, smoke.py and watch.py: start the Godot game(s) and track records.

The game runs from the project folder (no exported build): each env is one Godot process
running scenes/mountain_rl.tscn with --agents trucks, so it is `agents` PPO envs.
"""
import csv
import json
import subprocess
import time
from pathlib import Path

from godot_rl.core.godot_env import GodotEnv
from godot_rl.wrappers import stable_baselines_wrapper as sbw
from stable_baselines3.common.callbacks import BaseCallback
from stable_baselines3.common.vec_env import VecMonitor

ROOT = Path(__file__).resolve().parent.parent
GODOT = ROOT / "tools" / "godot"
SCENE = "res://scenes/mountain_rl.tscn"


class ProjectGodotEnv(GodotEnv):
    """GodotEnv that starts tools/godot on the project instead of an exported game."""

    log_dir = None  # Godot's console output goes to <log_dir>/godot_<port>.log

    def _set_platform_suffix(self, env_path):
        return env_path

    def check_platform(self, filename):
        pass

    def _launch_env(self, env_path, port, show_window, framerate, seed, action_repeat, speedup, **kwargs):
        cmd = [str(GODOT), "--path", str(ROOT / "godot"), SCENE, f"--port={port}", f"--env_seed={seed}"]
        if not show_window:
            # One 1/60 s physics step per frame, as fast as the CPU goes.
            cmd += ["--headless", "--fixed-fps", "60"]
        if action_repeat is not None:
            cmd.append(f"--action_repeat={action_repeat}")
        cmd += [f"--{k}={v}" for k, v in kwargs.items()]
        out = None
        if self.log_dir:
            out = open(Path(self.log_dir) / f"godot_{port}.log", "w")
        self.proc = subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT if out else None, start_new_session=True)


sbw.GodotEnv = ProjectGodotEnv


def make_env(parallel=1, agents=4, seed=0, editor=False, show_window=False, log_dir=None, port=11008, **godot_args):
    """VecEnv of parallel x agents trucks. editor=True waits for you to press Play in the editor."""
    ProjectGodotEnv.log_dir = log_dir
    if editor:
        print("Press Play on scenes/mountain_rl.tscn in the Godot editor (F6 with it open).")
        env = sbw.StableBaselinesGodotEnv(env_path=None, n_parallel=1, seed=seed, port=port)
    else:
        env = sbw.StableBaselinesGodotEnv(env_path="project", n_parallel=parallel, seed=seed, port=port,
                                          show_window=show_window, speedup=1, agents=agents, **godot_args)
    return VecMonitor(env)


ENDS = ["summit", "flipped", "fell off the map", "stalled", "time limit"]


def footprint_mb(pid):
    """Physical memory footprint of a process (Activity Monitor's Memory); RSS undercounts on macOS."""
    out = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "Footprint:" in line:
            num, unit = line.split("Footprint:")[1].split()[:2]
            return float(num) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[unit]
    return 0.0


class RecordTracker(BaseCallback):
    """Logs every reward term and the real goal; keeps the summit-time records of a run.

    Records only ever look at the summit time (the lap timer), never at the reward.
    On a new best: prints NEW RECORD, appends records.csv, saves replays/record_<step>.json.
    Training episodes come in through _on_step; evaluation episodes through see(info, "eval").
    """

    def __init__(self, run_dir, bar=None, category=None):
        super().__init__()
        self.dir = Path(run_dir)
        self.category = category  # v7: only laps of this record category (records_<category>.csv, replays/<category>/)
        slug = category.replace(" ", "_") if category else ""
        self.replays = self.dir / "replays" / slug
        self.replays.mkdir(parents=True, exist_ok=True)
        self.csv = self.dir / (f"records_{slug}.csv" if category else "records.csv")
        self.best = bar  # fine-tune: only times under the old run's best are records; v5: the PB
        self.on_record = None  # called with (replay path, time, source) after each new record
        if self.csv.exists():  # resuming: the best so far stays the bar
            times = [float(r["summit_time_s"]) for r in csv.DictReader(open(self.csv))]
            self.best = min(times + ([bar] if bar else [])) if times else bar

    def _on_step(self):
        for info in self.locals["infos"]:
            if "terms" not in info:
                continue
            for k, v in info["terms"].items():
                self.logger.record_mean(f"terms/{k}", v)
            self.logger.record_mean("goal/summit_rate", float(info["is_success"]))
            for end in ENDS:
                self.logger.record_mean(f"end/{end.replace(' ', '_')}", float(info["end"] == end))
            if "summit_time" in info:
                self.logger.record_mean("goal/summit_time", info["summit_time"])
            self.see(info, "train")
        return True

    def see(self, info, source):
        t = info.get("summit_time")
        if info.get("midlap"):  # practice starts begin with a free head start: never a record
            return
        if self.category and info.get("category", "standard") != self.category:
            return
        if t is None or (self.best is not None and t >= self.best):
            return
        prev = "none" if self.best is None else f"{self.best:.2f}"
        cat = f" ({self.category} start)" if self.category else ""
        print(f"NEW RECORD{cat}: {t:.2f} s (previous {prev})  at step {self.num_timesteps} ({source})", flush=True)
        self.best = t
        replay = self.replays / f"record_{self.num_timesteps}.json"
        extra = {"category": info["category"]} if "category" in info else {}  # replay_check.gd checks it
        if "physics" in info:
            extra["physics"] = info["physics"]
        replay.write_text(json.dumps({"summit_time": t, "step": self.num_timesteps, "dt": info["replay_dt"],
                                      "frames": info["replay"], **extra}))
        new = not self.csv.exists()
        with open(self.csv, "a", newline="") as f:
            w = csv.writer(f)
            if new:
                w.writerow(["summit_time_s", "step", "route_length_m", "max_speed_kmh", "wall_clock", "replay", "source"])
            w.writerow([f"{t:.3f}", self.num_timesteps, f"{info['route_length']:.1f}",
                        f"{info['max_speed'] * 3.6:.1f}", time.strftime("%Y-%m-%d %H:%M:%S"), replay.name, source])
        if self.on_record:
            self.on_record(replay, t, f"{self.dir.name} {source} step {self.num_timesteps}")


def format_status(st, ram_mb=None):
    """The status summary printed by status.py and every few minutes in train.log."""
    def t(x):
        return "-" if x is None else f"{x:.2f} s"
    done, plan = st["steps"], st["planned_steps"]
    eta = st.get("eta_s")
    ev = st.get("eval") or {}
    cats = st.get("categories")
    lines = [
        f"run {st['name']}  [{st['state']}]  updated {time.strftime('%H:%M:%S', time.localtime(st['updated']))}",
        f"steps        {done:,} / {plan:,} ({100 * done / plan:.1f}%)   {st['steps_per_s']:.0f} steps/s"
        + (f"   ETA {eta / 3600:.1f} h" if eta else ""),
        f"training     summit rate {st['train_success_rate']:.0%} (last {st['recent_episodes']} episodes)"
        f"   reward {st['ep_reward_mean']:+.2f}   episode {st['ep_seconds_mean']:.0f} s",
        *([f"evaluation   step {ev.get('step', 0):,}: qualifies {ev.get('qualifies')}, score {t(ev.get('score'))}"
           f"   no improvement for {st['evals_since_improvement']} evals"]
          + [f"  {c:10s} summits {ev[c]['success_rate']:.0%}   mean {t(ev[c]['mean_time'])}   best {t(ev[c]['best_time'])}"
             for c in cats if c in ev]
          + [f"category   {c:10s} record {t(v['record'])}   PB {v['pb']['time']:.3f} s (version {v['pb']['version']})"
             f"   {v['train_share']:.0%} of recent episodes, summit rate {v['train_success']:.0%}" for c, v in cats.items()]
          + [f"starts       {st.get('starts_all_episodes')}   practice {st['midlap_share']:.0%} (summits {st['midlap_success']:.0%})"
             f"   action std {st['action_std']}"]
          if cats else
          [f"evaluation   success {ev.get('success_rate', 0):.0%} at step {ev.get('step', 0):,}"
           f"   mean summit {t(ev.get('mean_time'))}   best {t(ev.get('best_time'))}"
           f"   no improvement for {st['evals_since_improvement']} evals",
           f"best summit  {t(st['best_summit_time'])} (any episode)   best eval success {st['best_eval_rate']:.0%}"]),
        "terms        " + "  ".join(f"{k} {v:+.2f}" for k, v in st["terms"].items()),
        "ends         " + "  ".join(f"{k} {v:.0%}" for k, v in st["ends"].items()),
    ]
    if st.get("pb"):
        pb = st["pb"]
        lines.append(f"PB           {pb['time']:.2f} s (version {pb['version']}, {pb['source']})   practice starts "
                     f"{pb['midlap_share']:.0%} of episodes, their summit rate {pb['midlap_success']:.0%}   action std {pb['action_std']}")
        if pb.get("varied_share"):
            lines.append(f"crest vary   {pb['varied_share']:.0%} of episodes, their summit rate {pb['varied_success']:.0%}")
    if st.get("sil"):
        s = st["sil"]
        lines.append(f"self-imit.   {s['episodes']} laps kept ({s['lap_times'][0]:.2f}-{s['lap_times'][1]:.2f} s, {s['transitions']:,} steps), "
                     f"{s['share_better']:.0%} of sampled steps beat the value net, loss {s['loss']:.4f}")
    if ram_mb is not None:
        lines.append(f"RAM          {ram_mb:.0f} MB (training + Godot)   disk {st['disk_mb']:.0f} MB")
    return "\n".join(lines)
