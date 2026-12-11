"""Data charts for the release (release/assets/charts/<name>.png and .svg).

    python release/tools/make_charts.py extract   # full project only: ../runs, ../data, ... -> results/chart_data/
    python release/tools/make_charts.py           # plots from results/chart_data/ + results/evaluations/ only

Every plotted number comes from a file. extract copies the needed values unchanged (no
smoothing, no resampling); the plot stage only computes means, differences and counts.
"""
import csv
import json
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
RELEASE = HERE.parent
PROJECT = RELEASE.parent
DATA = RELEASE / "results" / "chart_data"
EVALS = RELEASE / "results" / "evaluations"
OUT = RELEASE / "assets" / "charts"

RUNS = ["mountain_v1", "mountain_v2", "mountain_v3", "mountain_v4", "mountain_v4ft",
        "mountain_v5", "mountain_v6", "mountain_v7", "mountain_p1"]
BACK_EDGE_Z = -5.0  # python/swarm_watch.py: a swarm start at box z <= -5 m is a back-edge lap
HUMAN_RECORDS = Path.home() / "Library/Application Support/Godot/app_userdata/Monster Truck RL/mountain_records.json"


def short(run):
    return run.replace("mountain_", "")


def write_csv(path, header, rows):
    with open(path, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        w.writerows(rows)


def read_csv(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def num(x):
    return float(x) if x not in ("", None) else None


# ---------------------------------------------------------------- extract (full project only)

def extract():
    from tensorboard.backend.event_processing.event_accumulator import EventAccumulator

    DATA.mkdir(parents=True, exist_ok=True)
    runs = PROJECT / "runs"

    # runs.csv: physics and how each run ended (config.json, state.json)
    rows = []
    for r in RUNS:
        cfg = json.load(open(runs / r / "config.json"))
        st = json.load(open(runs / r / "state.json"))
        rows.append([short(r), cfg.get("physics", "classic"), cfg["steps"],
                     short(Path(cfg["init"]).parts[1]) if cfg.get("init") else "", st.get("stopped", "")])
    write_csv(DATA / "runs.csv", ["run", "physics", "planned_steps", "init_from", "stopped"], rows)

    # evals.csv: every evaluation row, v1-v6 (one row, category "all") and v7/p1 (one row per category)
    rows = []
    for r in RUNS:
        for e in read_csv(runs / r / "evals.csv"):
            ends = e["ends"].split("|")
            rows.append([short(r), e["step"], e.get("category", "all"), e["success_rate"], e["mean_summit_time_s"],
                         e["best_summit_time_s"], len(ends), sum(x == "summit" for x in ends)])
    write_csv(DATA / "evals.csv", ["run", "step", "category", "success_rate", "mean_summit_time_s",
                                   "best_summit_time_s", "episodes", "summits"], rows)

    # records.csv: every new-record event (records.csv or records_<category>.csv)
    rows = []
    for r in RUNS:
        for f in sorted((runs / r).glob("records*.csv")):
            cat = f.stem.replace("records_", "").replace("_", " ") if f.stem != "records" else "all"
            for e in read_csv(f):
                rows.append([short(r), cat, e["step"], e["summit_time_s"], e["source"]])
    write_csv(DATA / "records.csv", ["run", "category", "step", "summit_time_s", "source"], rows)

    # reward_terms_<run>.csv: TensorBoard terms/* (mean per-episode total over the episodes that ended in each rollout)
    for r in ("mountain_v1", "mountain_v2"):
        ea = EventAccumulator(str(runs / r / "tb" / "ppo_0"), size_guidance={"scalars": 0})
        ea.Reload()
        tags = sorted(t for t in ea.Tags()["scalars"] if t.startswith("terms/"))
        cols = {t: {s.step: s.value for s in ea.Scalars(t)} for t in tags}
        steps = sorted(set().union(*cols.values()))
        write_csv(DATA / f"reward_terms_{short(r)}.csv", ["step"] + [t[6:] for t in tags],
                  [[s] + [repr(cols[t][s]) if s in cols[t] else "" for t in tags] for s in steps])

    # swarm_laps.csv: every swarm episode (data/swarm/all_laps.csv), category from the start z
    rows = []
    for e in read_csv(PROJECT / "data/swarm/all_laps.csv"):
        z = float(e["start_z"])
        rows.append([e["kind"], e["end"], e["outcome"], e["lap_time"], e["start_x"], e["start_z"],
                     "back edge" if z <= BACK_EDGE_Z else "standard"])
    write_csv(DATA / "swarm_laps.csv", ["kind", "end", "outcome", "lap_time_s", "start_x_m", "start_z_m", "category"], rows)

    # map.json: route field (drivable metres to the flag, 2 m cells) cropped to the course, and the lines
    N, CELL, HALF = 256, 2.0, 256.0  # godot/scripts/route_field.gd
    field = np.fromfile(PROJECT / "godot/data/mountain_route_field.bin", dtype="<f4").reshape(N, N)  # row = z, col = x
    c0, c1, r0, r1 = 4, 192, 6, 192  # x -248..126 m, z -244..126 m
    tr = json.load(open(PROJECT / "godot/data/mountain_time_route.json"))
    fr = json.load(open(PROJECT / "godot/data/mountain_field_route.json"))

    def replay(path):
        d = json.load(open(path))
        return {"summit_time_s": d["summit_time"], "x": [p[0] for p in d["frames"]], "z": [p[2] for p in d["frames"]]}

    m = {
        "field": {"what": "drivable metres to the flag (godot/data/mountain_route_field.bin)",
                  "x0": c0 * CELL - HALF, "z0": r0 * CELL - HALF, "cell": CELL,
                  "rows": [[round(float(v), 1) for v in row] for row in field[r0:r1, c0:c1]]},
        "time_line": {"predicted_s": tr["time"], "length_m": tr["length"],
                      "x": [p[0] for p in tr["points"]], "z": [p[2] for p in tr["points"]]},
        "shortest_route": {"length_m": fr["length"], "x": [p[0] for p in fr["points"]], "z": [p[2] for p in fr["points"]]},
        "laps": {
            "swarm back edge record (v4ft)": replay(PROJECT / "records/back_edge_25.917.json"),
            "v7 back edge record": replay(runs / "mountain_v7/replays/back_edge/record_649008.json"),
            "v7 standard record": replay(runs / "mountain_v7/replays/standard/record_638304.json"),
        },
    }
    json.dump(m, open(DATA / "map.json", "w"), separators=(",", ":"))

    # human_best.json: only the best lap time
    best = json.load(open(HUMAN_RECORDS))["best"]
    json.dump({"label": "human best (author)", "lap_time_s": best, "physics": "classic", "category": "standard"},
              open(DATA / "human_best.json", "w"), indent=1)
    for f in sorted(DATA.iterdir()):
        print(f"{f.name:28s} {f.stat().st_size / 1024:7.1f} KB")


# ---------------------------------------------------------------- plot (release/ only)

def load_evals():
    rows = read_csv(DATA / "evals.csv")
    for e in rows:
        e["step"] = int(e["step"])
        for k in ("success_rate", "mean_summit_time_s", "best_summit_time_s"):
            e[k] = num(e[k])
    return rows


def fixed_starts():
    """{(model, physics, category): array of 20 times}; checks that every repeat is identical."""
    out, identical = {}, {}
    for model, f in (("v4ft", "v4ft_classic_fixed_starts.json"), ("v7", "v7_classic_and_pro_fixed_starts.json")):
        for key, reps in json.load(open(EVALS / f)).items():
            phys, cat = ("classic", key) if model == "v4ft" else key.split(" ", 1)
            reps = np.array(reps)
            identical[(model, phys, cat)] = (len(reps), bool((reps == reps[0]).all()))
            out[(model, phys, cat)] = reps[0]
    return out, identical


def plot(s):
    import matplotlib.pyplot as plt
    from matplotlib.lines import Line2D

    C = s.COLORS
    OUT.mkdir(parents=True, exist_ok=True)
    evals = load_evals()
    runinfo = {r["run"]: r for r in read_csv(DATA / "runs.csv")}
    human = json.load(open(DATA / "human_best.json"))
    cat_color = {"standard": C["blue"], "back edge": C["orange"], "all": C["blue"]}

    def ev(run, cat=None):
        return [e for e in evals if e["run"] == run and (cat is None or e["category"] == cat)]

    # 1 success_rate ------------------------------------------------------------
    fig, axes = plt.subplots(3, 3, figsize=(12, 8.5), sharey=True)
    for ax, run in zip(axes.flat, [short(r) for r in RUNS]):
        cats = sorted({e["category"] for e in ev(run)}, key=["all", "standard", "back edge"].index)
        for cat in cats:
            rows = ev(run, cat)
            ax.plot([e["step"] / 1e6 for e in rows], [100 * e["success_rate"] for e in rows], color=cat_color[cat],
                    lw=1.8, label=None if cat == "all" else cat + " starts")
        pro = runinfo[run]["physics"] != "classic"
        ax.set_title(f"{run}" + ("  (pro_v1 physics)" if pro else "") +
                     (f"  from {runinfo[run]['init_from']}" if runinfo[run]["init_from"] else ""), fontsize=11)
        ax.set_ylim(-8, 108)
        if cats != ["all"]:
            ax.legend(fontsize=8, loc="center right", frameon=False)
    for ax in axes[-1]:
        ax.set_xlabel("training steps in this run (millions)")
    for ax in axes[:, 0]:
        ax.set_ylabel("summits in evaluation (%)")
    fig.suptitle("How often the AI reaches the summit flag in evaluation, run by run", fontsize=15)
    fig.text(0.5, -0.01, "Evaluation every 100,000 steps: v1-v6 drive 10 episodes; v7 and p1 drive 20 fixed starts per category.",
             ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "success_rate")

    # 2 lap_times ---------------------------------------------------------------
    records = read_csv(DATA / "records.csv")
    names = [short(r) for r in RUNS]
    stats = {}
    for run in names:
        cat = "all" if run not in ("v7", "p1") else "standard"
        rows = ev(run, cat)
        full = [e["mean_summit_time_s"] for e in rows if e["success_rate"] == 1.0]
        laps = [e["best_summit_time_s"] for e in rows if e["best_summit_time_s"] is not None]
        rec = [float(r["summit_time_s"]) for r in records if r["run"] == run and r["category"] in ("all", "standard")]
        stats[run] = (min(full) if full else None, min(laps) if laps else None, min(rec) if rec else None)
    fig, (a1, a2) = plt.subplots(1, 2, figsize=(13, 5.6), gridspec_kw={"width_ratios": [1, 1.25]})
    y = np.arange(len(names))[::-1]
    for yi, run in zip(y, names):
        m = stats[run][0]
        pro = runinfo[run]["physics"] != "classic"
        if m is not None:
            a1.barh(yi, m, color=C["purple"] if pro else C["green"], height=0.6)
            a1.text(m + 1, yi, f"{m:.2f} s", va="center", fontsize=9)
        else:
            reason = "never reached the summit" if all(e["success_rate"] == 0 for e in ev(run)) else "no 100 % evaluation"
            a1.text(1, yi, reason, va="center", fontsize=9, color=C["red"])
    a1.axvline(human["lap_time_s"], color=C["red"], lw=2, ls="--")
    a1.text(human["lap_time_s"] - 1, y[-1] - 0.75, f"{human['label']}\n{human['lap_time_s']:.3f} s", ha="right", va="bottom",
            fontsize=9, color=C["red"])
    labels = [n + (" (pro_v1)" if runinfo[n]["physics"] != "classic" else "") for n in names]
    a1.set_yticks(y, labels)
    a1.set_xlim(0, 80)
    a1.set_ylim(y[-1] - 0.9, y[0] + 0.6)
    a1.set_xlabel("lap time (s)")
    a1.set_title("Best evaluation mean (all summits)", fontsize=12)
    a1.legend(handles=[plt.Rectangle((0, 0), 1, 1, color=C["green"]), plt.Rectangle((0, 0), 1, 1, color=C["purple"])],
              labels=["classic physics", "pro_v1 physics"], fontsize=9, loc="upper right", frameon=False)
    for yi, run in zip(y, names):
        m, lap, rec = stats[run]
        if m is None and lap is None:
            a2.text(26.0, yi, "no lap time: 0 % summits" if all(e["success_rate"] == 0 for e in ev(run)) else "", va="center",
                    fontsize=9, color=C["red"])
            continue
        if rec is not None:
            a2.plot(rec, yi, "*", color=C["orange"], ms=16)
        if m is not None:
            a2.plot(m, yi, "o", color=C["green"], ms=9)
        if lap is not None:
            a2.plot(lap, yi, "^", color=C["blue"], ms=7)
    a2.set_yticks(y, labels)
    a2.set_xlim(25.9, 28.1)
    a2.set_ylim(y[-1] - 0.6, y[0] + 0.6)
    a2.set_xlabel("lap time (s)")
    a2.set_title("Zoom: the AI laps (lower is faster)", fontsize=12)
    a2.legend(handles=[Line2D([], [], ls="", marker=mk, color=c, ms=ms) for mk, c, ms in
                       (("o", C["green"], 9), ("^", C["blue"], 7), ("*", C["orange"], 16))],
              labels=["best evaluation mean", "fastest evaluation lap", "fastest training lap (record)"],
              fontsize=9, loc="lower right", frameon=False)
    fig.suptitle("Lap times per training run (classic physics unless marked)", fontsize=15)
    fig.text(0.5, -0.03, "v1-v6: 10 evaluation episodes from the standard spawn spread; v7 and p1: the standard category "
             "(20 fixed starts). p1 is the only pro_v1 run. A triangle inside a star: the record was set in an evaluation.\nBest evaluation mean = lowest mean among evaluations where every "
             "episode summited. v5 and v6 set no training records (no lap beat the bar they started with).",
             ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "lap_times")

    # 3 reward_terms_v1_v2 ------------------------------------------------------
    fig, axes = plt.subplots(1, 2, figsize=(13, 5.4), sharey=True)
    palette = {"progress_dist": C["blue"], "progress_alt": C["teal"], "progress_route": C["blue"], "time": C["grey"],
               "summit": C["green"], "summit_speed": C["yellow"], "crash": C["red"], "spin": C["purple"],
               "steer_jerk": C["orange"]}
    for ax, run, title in ((axes[0], "v1", "mountain_v1: progress = straight-line distance + height"),
                           (axes[1], "v2", "mountain_v2: progress = drivable distance")):
        rows = read_csv(DATA / f"reward_terms_{run}.csv")
        steps = np.array([int(r["step"]) for r in rows]) / 1e6
        for k in rows[0]:
            if k == "step":
                continue
            vals = np.array([num(r[k]) if r[k] else np.nan for r in rows])
            ax.plot(steps, vals, color=palette[k], lw=1.3, label=k.replace("_", " "))
            if k == "progress_route":  # it ends right under the summit line
                ax.annotate(f"progress route ends at {vals[-1]:.2f},\nunder the summit line", (steps[-1], vals[-1]),
                            xytext=(steps[-1], 6.0), ha="right", fontsize=9, color=palette[k],
                            arrowprops=dict(arrowstyle="->", color=palette[k]))
        ax.axhline(0, color=s.INK, lw=0.6)
        ax.set_title(title, fontsize=11)
        ax.set_xlabel("training steps (millions)")
        ax.legend(fontsize=9, loc="upper center", bbox_to_anchor=(0.5, -0.2), ncol=4, frameon=False)
    axes[0].set_ylabel("reward per episode\n(mean of the episodes ending in each update)")
    fig.suptitle("Reward terms during training: v1 (parked on a ridge, never summited) vs v2 (summits)", fontsize=14)
    fig.tight_layout()
    s.save(fig, OUT / "reward_terms_v1_v2")

    # 4 record_history ----------------------------------------------------------
    fig, (a1, a2) = plt.subplots(1, 2, figsize=(13, 5.4))
    rcol = {"v2": C["blue"], "v3": C["teal"], "v4": C["green"], "v4ft": C["purple"], "v7": C["orange"]}
    series = []
    for run in names:
        for cat in ("all", "standard", "back edge"):
            rows = [r for r in records if r["run"] == run and r["category"] == cat]
            if rows:
                series.append((run, cat, [int(r["step"]) / 1e6 for r in rows], [float(r["summit_time_s"]) for r in rows]))
    for ax in (a1, a2):
        for run, cat, xs, ts in series:
            lab = run if cat == "all" else f"{run} {cat}"
            ax.step(xs, ts, where="post", color=rcol[run], lw=1.8, ls="--" if cat == "back edge" else "-")
            ax.plot(xs, ts, "o", color=rcol[run], ms=4, label=lab)
        ax.set_xlabel("training steps in this run (millions)")
    a1.set_yscale("log")
    a1.set_yticks([26, 30, 40, 60, 100], ["26", "30", "40", "60", "100"])
    a1.minorticks_off()
    a1.set_ylabel("record lap time (s, log scale)")
    a1.set_title("Every new record", fontsize=12)
    a1.legend(fontsize=9, frameon=False, loc="upper right")
    a2.set_ylim(25.6, 27.2)
    a2.set_xlim(-0.3, 9.2)
    a2.set_ylabel("record lap time (s)")
    a2.set_title("Zoom below 27.2 s", fontsize=12)
    for run, cat, xs, ts in series:
        a2.annotate(f"{ts[-1]:.3f}", (xs[-1], ts[-1]), textcoords="offset points", xytext=(6, -12 if run == "v4ft" else 4),
                    fontsize=8.5, color=rcol[run])
    fig.suptitle("Training lap records: each point is a lap faster than every lap before it in that run", fontsize=14)
    fig.text(0.5, -0.03, "Fine-tunes (v3, v4ft, v7) only count laps under the bar they started with; v7 keeps one record per "
             "start category (dashed: back edge).\nv1 and p1 never summited; v5 and v6 never beat their bar, so they have no records.",
             ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "record_history")

    # 6 map ---------------------------------------------------------------------
    m = json.load(open(DATA / "map.json"))
    f = m["field"]
    grid = np.array(f["rows"])
    ny, nx = grid.shape
    ext = [f["x0"] - f["cell"] / 2, f["x0"] + (nx - 0.5) * f["cell"], f["z0"] + (ny - 0.5) * f["cell"], f["z0"] - f["cell"] / 2]
    fig, ax = plt.subplots(figsize=(10, 9.2))
    im = ax.imshow(grid, extent=ext, cmap="YlGnBu_r", alpha=0.55, interpolation="nearest")
    ax.contour(f["x0"] + f["cell"] * np.arange(nx), f["z0"] + f["cell"] * np.arange(ny), grid, levels=np.arange(50, 700, 50),
               colors=s.INK, linewidths=0.4, alpha=0.35)
    ax.plot(m["shortest_route"]["x"], m["shortest_route"]["z"], color=C["red"], lw=2.2, ls="--",
            label=f"shortest drivable route ({m['shortest_route']['length_m']:.0f} m)")
    ax.plot(m["time_line"]["x"], m["time_line"]["z"], color=s.INK, lw=2.6,
            label=f"time-field line ({m['time_line']['length_m']:.0f} m, lap sim {m['time_line']['predicted_s']:.2f} s)")
    lc = {"swarm back edge record (v4ft)": C["orange"], "v7 back edge record": C["purple"], "v7 standard record": C["green"]}
    lw = {"swarm back edge record (v4ft)": 5.5, "v7 back edge record": 3.2, "v7 standard record": 1.4}
    for name, lap in m["laps"].items():  # widest first, no white outline, so all three stay visible where they overlap
        ax.plot(lap["x"], lap["z"], color=lc[name], lw=lw[name], label=f"{name}: {lap['summit_time_s']:.3f} s",
                path_effects=[], solid_capstyle="round")
    x0, z0 = m["time_line"]["x"][-1], m["time_line"]["z"][-1]
    ax.plot(x0, z0, marker="^", color=C["red"], ms=14)
    ax.annotate("summit flag", (x0, z0), xytext=(8, 8), textcoords="offset points", fontsize=11)
    sx, sz = m["laps"]["v7 standard record"]["x"][0], m["laps"]["v7 standard record"]["z"][0]
    ax.annotate("spawn", (sx, sz), xytext=(-10, 14), textcoords="offset points", fontsize=11, ha="center")
    ax.set_xlim(-245, 120)
    ax.set_ylim(120, -235)  # z grows toward the viewer: drawn top-down with -z up
    ax.set_aspect("equal")
    ax.set_xlabel("x (m)")
    ax.set_ylabel("z (m)")
    cb = fig.colorbar(im, ax=ax, shrink=0.7, pad=0.02)
    cb.set_label("drivable distance to the flag (m)")
    ax.legend(fontsize=9, loc="lower left", frameon=True, facecolor=s.PAPER, edgecolor=s.EDGE)
    ax.set_title("The mountain from above: planned lines and the AI's record laps", fontsize=14)
    fig.tight_layout()
    s.save(fig, OUT / "map", dpi=135)

    # 7 swarm_distribution ------------------------------------------------------
    sw = read_csv(DATA / "swarm_laps.csv")
    summits = [r for r in sw if r["end"] == "summit"]
    kinds = [("control", C["blue"], "no variety"), ("random", C["teal"], "random start + noise"),
             ("copy", C["yellow"], "copies a fast lap")]
    bins = np.arange(25.8, 31.01, 0.1)
    fig, axes = plt.subplots(2, 1, figsize=(11, 7.5), sharex=True)
    for ax, cat in zip(axes, ("standard", "back edge")):
        rows = [r for r in summits if r["category"] == cat]
        data = [[float(r["lap_time_s"]) for r in rows if r["kind"] == k] for k, _, _ in kinds]
        ax.hist([np.clip(d, None, 30.99) for d in data], bins=bins, stacked=True, color=[c for _, c, _ in kinds],
                label=[f"{lab} ({len(d)})" for (_, _, lab), d in zip(kinds, data)], edgecolor=s.PAPER, linewidth=0.5)
        times = np.array([float(r["lap_time_s"]) for r in rows])
        over = int((times > 31).sum())
        n_all = sum(r["category"] == cat for r in sw)
        ax.axvline(times.min(), color=C["red"], lw=1.5, ls="--", label=f"fastest {times.min():.3f} s")
        ax.set_title(f"{cat} starts: {len(rows)} summits of {n_all} episodes, median {np.median(times):.2f} s"
                     + (f"; {over} slower than 31 s in the last bar" if over else ""), fontsize=11)
        ax.set_ylabel("laps per 0.1 s")
        ax.legend(fontsize=9, frameon=False, loc="upper right")
    axes[-1].set_xlabel("lap time (s)")
    fig.suptitle("Swarm laps of the frozen v4ft driver, by start category", fontsize=14)
    fig.text(0.5, -0.02, "Back edge = the truck waited at box z <= -5 m. Laps under 27.0 s were replay-checked; slower ones "
             "were not. Each truck gets a variety: none, random, or copying a fast lap.", ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "swarm_distribution")

    # 8 back_edge_effect --------------------------------------------------------
    fig, ax = plt.subplots(figsize=(11, 6))
    for k, c, lab in kinds:
        rows = [r for r in summits if r["kind"] == k]
        z = np.array([float(r["start_z_m"]) for r in rows])
        t = np.array([float(r["lap_time_s"]) for r in rows])
        ax.plot(z, t, ".", color=c, ms=4, alpha=0.45)
        edges = np.arange(-7, 7)
        mz, mt = edges + 0.5, []
        for lo in edges:  # NaN breaks the line where a bin has too few laps
            sel = (z >= lo) & (z < lo + 1)
            mt.append(np.median(t[sel]) if sel.sum() >= 20 else np.nan)
        ax.plot(mz, mt, "-o", color=c, lw=2.4, ms=6, label=f"{lab}: median per 1 m ({len(rows)} laps)")
    ax.axvline(BACK_EDGE_Z, color=C["red"], lw=1.5, ls="--")
    ax.text(BACK_EDGE_Z - 0.15, 30.85, "back edge\n(z <= -5 m)", ha="right", va="top", color=C["red"], fontsize=10)
    ax.set_ylim(25.7, 31)
    ax.set_xlabel("start position z in the spawn box (m; negative = back of the box)")
    ax.set_ylabel("lap time (s)")
    ax.set_title("Starting further back gives a faster lap (swarm, frozen v4ft driver)", fontsize=14)
    ax.legend(fontsize=9.5, frameon=True, facecolor=s.PAPER, edgecolor=s.EDGE, loc="lower right")
    hidden = sum(float(r["lap_time_s"]) > 31 for r in summits)
    fig.text(0.5, -0.02, f"Dots: one summit each ({hidden} laps slower than 31 s are off the chart). "
             "Medians only for 1 m bins with at least 20 laps.", ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "back_edge_effect", dpi=110)

    # fixed-start evaluations (9, 10, 11) ---------------------------------------
    fs, identical = fixed_starts()
    cats = ("standard", "back edge")

    def paired(ax, a, b, la, lb, ca, cb, x0):
        """20 starts as lines from a to b, means as big markers with values."""
        for ta, tb in zip(a, b):
            ax.plot([x0, x0 + 1], [ta, tb], color=s.COLORS["grey"], lw=0.8, alpha=0.6)
        ax.plot([x0] * len(a), a, "o", color=ca, ms=5)
        ax.plot([x0 + 1] * len(b), b, "o", color=cb, ms=5)
        for xx, v, c in ((x0, a.mean(), ca), (x0 + 1, b.mean(), cb)):
            ax.plot([xx - 0.18, xx + 0.18], [v, v], color=c, lw=4)
        ax.text(x0 - 0.22, a.mean(), f"{la}\nmean {a.mean():.3f}", ha="right", va="center", fontsize=9, color=ca)
        ax.text(x0 + 1.22, b.mean(), f"{lb}\nmean {b.mean():.3f}", ha="left", va="center", fontsize=9, color=cb)

    # 9 classic_vs_pro
    fig, ax = plt.subplots(figsize=(11, 6.2))
    for i, cat in enumerate(cats):
        a, b = fs[("v7", "classic", cat)], fs[("v7", "pro_v1", cat)]
        paired(ax, a, b, "classic", "pro_v1", C["green"], C["purple"], i * 3)
        ax.text(i * 3 + 0.5, 31.05, f"{cat} starts\npro_v1 slower by {b.mean() - a.mean():.3f} s on average,\n"
                f"slower on {int((b > a).sum())} of {len(a)} starts", ha="center", va="top", fontsize=10)
    ax.set_xticks([0, 1, 3, 4], ["classic", "pro_v1", "classic", "pro_v1"])
    ax.set_xlim(-1.3, 5.3)
    ax.set_ylim(25.7, 31.1)
    ax.set_ylabel("lap time (s)")
    ax.set_title("The same AI (v7 best) on the old and the new truck physics", fontsize=14)
    fig.text(0.5, -0.02, "20 fixed starts per category; a grey line joins the same start. v7 was trained on classic physics only. "
             "Two repeats per setting gave identical times.", ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "classic_vs_pro")

    # 11 champion
    fig, ax = plt.subplots(figsize=(11, 6.2))
    for i, cat in enumerate(cats):
        a, b = fs[("v4ft", "classic", cat)], fs[("v7", "classic", cat)]
        paired(ax, a, b, "v4ft", "v7", C["blue"], C["orange"], i * 3)
        fast, slow = int((b < a - 1e-9).sum()), int((b > a + 1e-9).sum())
        ax.text(i * 3 + 0.5, 28.35, f"{cat} starts: v7 {a.mean() - b.mean():.3f} s faster on average\n"
                f"faster on {fast}, slower on {slow}, tied on {len(a) - fast - slow}", ha="center", va="top", fontsize=10)
    ax.set_xticks([0, 1, 3, 4], ["v4ft", "v7", "v4ft", "v7"])
    ax.set_xlim(-1.3, 5.3)
    ax.set_ylim(25.7, 28.4)
    ax.set_ylabel("lap time (s)")
    ax.set_title("Champion check: v7 vs the old champion v4ft (classic physics)", fontsize=14)
    fig.text(0.5, -0.02, "Both best models on the same 20 fixed starts per category; a grey line joins the same start. "
             "All 80 laps summited.", ha="center", fontsize=9)
    fig.tight_layout()
    s.save(fig, OUT / "champion")

    # 10 eval_noise
    fig, (a1, a2) = plt.subplots(1, 2, figsize=(13, 5.6), gridspec_kw={"width_ratios": [1.5, 1]})
    for run, cat, c, lab in (("v4ft", "all", C["blue"], "v4ft (10 starts)"), ("v5", "all", C["teal"], "v5 (10 starts)"),
                             ("v6", "all", C["purple"], "v6 (10 starts)"),
                             ("v7", "standard", C["orange"], "v7 standard (20 fixed starts)")):
        rows = [e for e in ev(run, cat) if e["success_rate"] == 1.0]
        t = np.array([e["mean_summit_time_s"] for e in rows])
        a1.plot([e["step"] / 1e6 for e in rows], t, "-o", color=c, lw=1.3, ms=3,
                label=f"{lab}: {t.min():.2f} to {t.max():.2f} s")
    a1.set_xlabel("training steps in this run (millions)")
    a1.set_ylabel("evaluation mean lap time (s)")
    a1.set_title("Evaluation mean during fine-tuning\n(only evaluations where every episode summited)", fontsize=11)
    a1.legend(fontsize=9, frameon=False, loc="upper left")
    a1.set_ylim(26.75, 27.75)
    lines = []
    for i, cat in enumerate(cats):
        d = fs[("v7", "classic", cat)] - fs[("v4ft", "classic", cat)]
        se = d.std(ddof=1) / np.sqrt(len(d))
        a2.plot(np.full(len(d), i) + np.linspace(-0.15, 0.15, len(d)), d, "o", color=cat_color[cat], ms=5)
        a2.errorbar(i + 0.32, d.mean(), yerr=se, fmt="D", color=s.INK, capsize=5, ms=6)
        a2.text(i + 0.42, d.mean(), f"mean {d.mean():+.3f}\n+-{se:.3f} (1 SE)", va="center", fontsize=9)
        lines.append(f"{cat}: SE {se:.3f} s")
    a2.axhline(0, color=s.INK, lw=0.8)
    a2.set_xticks([0, 1], list(cats))
    a2.set_xlim(-0.4, 1.95)
    a2.set_ylabel("v7 minus v4ft, same start (s)")
    a2.set_title("Start by start on the 20 fixed starts\n(below 0: v7 faster)", fontsize=11)
    reps = ", ".join(f"{m} {p} {c}: {n}x" for (m, p, c), (n, same) in identical.items())
    all_same = all(same for _, same in identical.values())
    fig.suptitle("Evaluation noise: the start matters more than the repeat", fontsize=14)
    fig.text(0.5, -0.05, ("Repeats on the fixed starts gave identical times every time (repeat noise 0): " if all_same else
                          "Repeats on the fixed starts were NOT all identical: ") + reps + ".", ha="center", fontsize=8.5, wrap=True)
    fig.tight_layout()
    s.save(fig, OUT / "eval_noise", dpi=120)


def main():
    if sys.argv[1:] == ["extract"]:
        extract()
        return
    sys.path.insert(0, str(HERE))
    import sketch_style as s
    with s.setup():
        plot(s)
    for f in sorted(OUT.glob("*.png")):
        print(f"{f.name:28s} {f.stat().st_size / 1024:7.1f} KB")


if __name__ == "__main__":
    main()
