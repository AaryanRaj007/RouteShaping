"""Hand-drawn explanatory diagrams for the README and docs.

    python release/tools/make_diagrams.py

Writes release/assets/diagrams/<name>.svg and .png. Every number comes from the project
files named next to it (docs/rl.md, docs/physics.md, python/swarm_data_readme.md,
godot/scripts/rl_reward.gd, python/train.py, godot/scripts/truck_ai.gd,
godot/scripts/swarm_ai.gd, godot/scripts/swarm_view.gd, godot/data/mountain_time_route.json,
godot/tests/rl_reward_test.gd).
"""
import json
import re
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
OUT = HERE.parent / "assets" / "diagrams"
sys.path.insert(0, str(HERE))

import sketch_style as s  # noqa: E402
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import Circle, Ellipse, FancyBboxPatch, Polygon, Rectangle  # noqa: E402

C, F, INK = s.COLORS, s.FILL, s.INK
GREY = C["grey"]


def route():
    """The fastest line (godot/data/mountain_time_route.json): x, z, height and metres along it."""
    d = json.loads((ROOT / "godot" / "data" / "mountain_time_route.json").read_text())
    p = np.array(d["points"])[:, :3]
    along = np.concatenate([[0.0], np.cumsum(np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2])))])
    return p[:, 0], p[:, 2], p[:, 1], along, d["length"]


def save(fig, name):
    """s.save, then shrink the SVG: the hand-drawn wobble puts a vertex every point, written
    with 6 decimals. Path coordinates rounded to 0.1 pt (invisible) cut the size by about half."""
    s.save(fig, OUT / name)
    svg = OUT / f"{name}.svg"
    num = re.compile(r"(-?\d+\.\d)\d+")
    text = re.sub(r' d="[^"]*"', lambda m: re.sub(r"\s+", " ", num.sub(r"\1", m.group(0))), svg.read_text())
    svg.write_text(text)


# --- drawing helpers (data units: x 0..100 across the figure, same scale on y)

def canvas(w, h, title, sub=None):
    fig = plt.figure(figsize=(w, h))
    ax = fig.add_axes([0, 0, 1, 1])
    H = 100 * h / w
    ax.set_xlim(0, 100)
    ax.set_ylim(0, H)
    ax.axis("off")
    ax.text(50, H - 3.3, title, ha="center", va="center", fontsize=21, weight="bold")
    if sub:
        ax.text(50, H - 7.2, sub, ha="center", va="center", fontsize=11.5, color=GREY)
    return fig, ax, H


def box(ax, x, y, w, h, text="", c="blue", fs=10, title=None, tfs=12.5, ha="center", lw=2, pad=1.5):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=1.4",
                                fc=F[c], ec=C[c], lw=lw))
    tx = x + w / 2 if ha == "center" else x + pad
    if title:
        ax.text(tx, y + h - 2.1, title, ha=ha, va="center", fontsize=tfs, weight="bold", color=C[c])
        if text:
            ax.text(tx, y + h - 4.0, text, ha=ha, va="top", fontsize=fs, linespacing=1.35)
    elif text:
        ax.text(tx, y + h / 2, text, ha=ha, va="center", fontsize=fs, linespacing=1.35)


def arrow(ax, a, b, c=INK, rad=0.0, lw=2, ls="-"):
    ax.annotate("", xy=b, xytext=a, arrowprops=dict(arrowstyle="-|>", lw=lw, color=c, ls=ls,
                connectionstyle=f"arc3,rad={rad}", shrinkA=0, shrinkB=0, mutation_scale=16))


def truck(ax, x, y, k=1.0, c="orange", alpha=1.0, face=1):
    """A boxy cartoon truck: x is the middle, y the ground."""
    ec = C[c]
    ax.add_patch(Rectangle((x - 3 * k, y + 1.7 * k), 6 * k, 1.5 * k, fc=F[c], ec=ec, lw=1.6, alpha=alpha))
    cx = x - 0.3 * k if face > 0 else x - 2.1 * k
    ax.add_patch(Rectangle((cx, y + 3.2 * k), 2.4 * k, 1.3 * k, fc=F[c], ec=ec, lw=1.6, alpha=alpha))
    for dx in (-1.9, 1.9):
        ax.add_patch(Circle((x + dx * k, y + 1.15 * k), 1.15 * k, fc="#4a4a4a", ec=INK, lw=1.2, alpha=alpha))
        ax.add_patch(Circle((x + dx * k, y + 1.15 * k), 0.4 * k, fc=s.PAPER, ec=INK, lw=0.8, alpha=alpha))


def flag(ax, x, y, k=1.0, c="red"):
    ax.plot([x, x], [y, y + 4 * k], color=INK, lw=1.8)
    ax.add_patch(Polygon([(x, y + 4 * k), (x + 2.6 * k, y + 3.3 * k), (x, y + 2.6 * k)], fc=C[c], ec=C[c], lw=1))


def dots(ax, x, y, gap=1.0, c=INK, r=0.28):
    for k in range(3):
        ax.add_patch(Circle((x, y - k * gap), r, fc=c, ec=c, lw=0.5))


# --- a. pipeline

def pipeline():
    fig, ax, H = canvas(12, 6, "RouteShaping: how it fits together",
                        "an AI learns to drive a monster truck up a mountain, as fast as it can, by any route")
    top, bot, bh, bw = 23, 5, 13, 19.5
    xs = [3, 27.5, 52, 76.5]
    boxes = [
        ("The game", "Godot 4.6.3 + Jolt physics\na mountain, a flag and\n24 trucks while training", "green"),
        ("AI brain (PPO)", "Stable-Baselines3\n53 numbers in, 20 times/s\nthrottle + steer out", "blue"),
        ("Reward", "pays progress in seconds\nto the flag, summit bonuses;\ncrashes cost", "yellow"),
        ("PB memory", "remembers its fastest lap\nand pays for beating it\n(the green ghost)", "purple"),
    ]
    for x, (t, txt, c) in zip(xs, boxes):
        box(ax, x, top, bw, bh, txt, c, fs=10.3, title=t)
    for a, b in zip(xs, xs[1:]):
        arrow(ax, (a + bw + 0.3, top + bh / 2), (b - 0.3, top + bh / 2))
    # actions go back to the game
    arrow(ax, (xs[1] + 4, top + bh + 0.3), (xs[0] + bw - 4, top + bh + 0.3), c=C["blue"], rad=0.45)
    ax.text((xs[0] + xs[1] + bw) / 2, top + bh + 3.3, "actions", ha="center", fontsize=9.5, color=C["blue"])

    lower = [
        (xs[3], "Swarm", "100 trucks drive the frozen\nchampion, each respawn a\nlittle different", "teal"),
        (xs[2], "Raw data", "every decision of every lap,\nreplay-checked, append only\n(.npz, .csv, .jsonl)", "grey"),
        (xs[1], "Self-improvement", "swarm record 25.917 s\nbecomes the PB the\nnext model must beat", "orange"),
    ]
    for x, t, txt, c in lower:
        box(ax, x, bot, bw, bh, txt, c, fs=10.3, title=t)
    arrow(ax, (xs[3] + bw / 2, top - 0.3), (xs[3] + bw / 2, bot + bh + 0.3))
    arrow(ax, (xs[3] - 0.3, bot + bh / 2), (xs[2] + bw + 0.3, bot + bh / 2))
    arrow(ax, (xs[2] - 0.3, bot + bh / 2), (xs[1] + bw + 0.3, bot + bh / 2))
    arrow(ax, (xs[1] + bw / 2, bot + bh + 0.3), (xs[1] + bw / 2, top - 0.3), c=C["orange"], lw=2.6)
    ax.text(xs[1] + bw / 2 - 1.2, (top + bot + bh) / 2, "feeds\nback", ha="right", va="center",
            fontsize=9.5, color=C["orange"])

    ax.plot([2, 13, 21], [9, 9, 14], color=C["green"], lw=2)
    truck(ax, 7.5, 9, k=1.1)
    flag(ax, 20, 13.4, k=1.1)
    ax.text(11.5, 5.8, "spawn to summit flag", ha="center", fontsize=9.5, color=GREY)
    save(fig, "pipeline")


# --- b. brain

def neuron_col(ax, x, ys, r=1.05, c="blue"):
    for y in ys:
        ax.add_patch(Circle((x, y), r, fc=F[c], ec=C[c], lw=1.5, zorder=3))


def brain():
    fig, ax, H = canvas(12, 7.5, "The AI brain: what it sees and what it does",
                        "53 numbers in; 2 actions and 1 value out; 20 decisions a second")
    groups = [  # truck_ai.gd observation table / python/swarm_data_readme.md
        (10, "velocity, speed, spin, up direction", "0-9"),
        (12, "wheels: on ground, compression, grip", "10-21"),
        (2, "gear and engine rpm", "22-23"),
        (1, "steering angle", "24"),
        (4, "flag direction and distance", "25-28"),
        (4, "ground slope and grade ahead", "29-32"),
        (2, "previous action", "33-34"),
        (1, "episode time used", "35"),
        (15, "ground rays: 8 high + 7 low", "36-50"),
        (2, "fastest-route direction", "51-52"),
    ]
    assert sum(g[0] for g in groups) == 53
    y0, step = 50.5, 4.85
    pal = ["blue", "blue", "orange", "orange", "red", "green", "purple", "grey", "teal", "red"]
    for i, (n, txt, idx) in enumerate(groups):
        y = y0 - i * step
        ax.add_patch(FancyBboxPatch((1.5, y - 2.0), 29.5, 4.0, boxstyle="round,pad=0,rounding_size=1",
                                    fc=F[pal[i]], ec=C[pal[i]], lw=1.5))
        ax.add_patch(Circle((3.7, y), 1.55, fc=s.PAPER, ec=C[pal[i]], lw=1.5))
        ax.text(3.7, y, str(n), ha="center", va="center", fontsize=9, weight="bold")
        ax.text(6.0, y, txt, ha="left", va="center", fontsize=9)
        ax.text(30.3, y, idx, ha="right", va="center", fontsize=7.5, color=GREY)
        arrow(ax, (31.2, y), (33.4, y), c=GREY, lw=1.2)
    ax.text(16, y0 - 9 * step - 4.2, "53 inputs, all in the truck's own frame", ha="center", fontsize=9.5, color=GREY)

    # VecNormalize
    ax.add_patch(FancyBboxPatch((33.6, 4.5), 5.6, 48, boxstyle="round,pad=0,rounding_size=1.4",
                                fc=F["yellow"], ec=C["yellow"], lw=2))
    ax.text(36.4, 28.5, "VecNormalize: each input scaled by its running mean and spread, clipped to ±10",
            rotation=90, ha="center", va="center", fontsize=9.5)

    def net(ytop, ybot, title, outs, c):
        ax.add_patch(FancyBboxPatch((42, ybot), 56, ytop - ybot, boxstyle="round,pad=0,rounding_size=1.4",
                                    fc="none", ec=C[c], lw=2))
        ax.text(42, ytop + 1.6, title, ha="left", va="center", fontsize=11.5, weight="bold", color=C[c])
        mid = (ytop + ybot) / 2
        ys = [mid + 6.0, mid + 3.3, mid + 0.6, mid - 2.1]
        last = mid - 7.6
        for x in (54, 68):
            ax.text(x, ytop - 1.5, "256 units", ha="center", va="center", fontsize=9, weight="bold")
        for a in ys + [last]:
            ax.plot([44, 54], [mid, a], color=GREY, lw=0.6, alpha=0.6, zorder=1)
            for b in ys + [last]:
                ax.plot([54, 68], [a, b], color=GREY, lw=0.5, alpha=0.45, zorder=1)
            for _, oy in outs:
                ax.plot([68, 80], [a, oy], color=GREY, lw=0.5, alpha=0.45, zorder=1)
        for x in (54, 68):
            neuron_col(ax, x, ys + [last], c=c)
            dots(ax, x, mid - 3.9, gap=0.9, c=C[c], r=0.22)
        arrow(ax, (39.4, mid), (43.8, mid), c=INK, lw=1.6)
        for lab, oy in outs:
            ax.add_patch(Circle((80, oy), 1.35, fc=C[c], ec=INK, lw=1.5, zorder=3))
            ax.text(82.5, oy, lab, ha="left", va="center", fontsize=9.5, linespacing=1.2)

    net(50.5, 30.5, "policy net: picks the action", [("throttle / brake\n(-1 to 1)", 44), ("steer\n(-1 to 1)", 37)], "blue")
    ax.text(82.5, 33, "+ an exploring spread\n(std, starts at 0.6)", ha="left", va="center", fontsize=8, color=GREY)
    net(23.5, 3.5, "value net: judges the moment (training only)",
        [("value: how much\nreward is still\nto come", 13.5)], "green")
    save(fig, "brain")


# --- c. reward

def reward():
    fig, ax, H = canvas(12, 7.5, "The reward: what the AI is paid for",
                        "weights W in godot/scripts/rl_reward.gd; records only ever use the real summit time")
    rows = [  # term, weight, when, colour
        ("progress_time", "10", "potential: share of the time to the flag\nclosed (0 at the spawn, 10 at the flag)", "blue"),
        ("time", "-0.03", "per second", "red"),
        ("summit", "+10", "reaching the flag", "green"),
        ("summit_speed", "+20", "x (1 - summit time / 180 s episode)", "green"),
        ("fast", "+5", "per second of summit time under 30 s", "green"),
        ("crash", "-10", "flip, fall off, leave the map,\nor summit on the side or roof", "red"),
        ("spin", "-0.05", "per second of full wheelspin\nwhile not making progress", "red"),
        ("steer_jerk", "-0.002", "per decision x (change of steer)²", "red"),
        ("pb_gap", "1.5", "potential: seconds ahead of the PB\nhere, clamped to ±2 s", "purple"),
        ("pb_beat", "+30", "summit faster than the PB", "purple"),
    ]
    ax.text(2, 52.2, "term", fontsize=11, weight="bold")
    ax.text(21.5, 52.2, "weight", fontsize=11, weight="bold", ha="center")
    ax.text(27, 52.2, "paid when", fontsize=11, weight="bold")
    y = 48.3
    for i, (t, w, when, c) in enumerate(rows):
        if i == 8:
            ax.plot([2, 57], [y + 1.3, y + 1.3], color=GREY, lw=1, ls="--")
            ax.text(57, y + 0.1, "with a PB (mountain_v5 on)", ha="right", va="center", fontsize=8.5, color=C["purple"])
            y -= 2.6
        ax.add_patch(FancyBboxPatch((2, y - 1.6), 15, 3.2, boxstyle="round,pad=0,rounding_size=1",
                                    fc=F[c], ec=C[c], lw=1.5))
        ax.text(9.5, y, t, ha="center", va="center", fontsize=9.5)
        ax.text(21.5, y, w, ha="center", va="center", fontsize=11, weight="bold", color=C[c])
        ax.text(27, y, when, ha="left", va="center", fontsize=9, linespacing=1.15)
        y -= 4.55 if "\n" in when else 4.0
    ax.text(29.5, 3.2, "Every summit beats every crash: the slowest summit earns 14.6, the best crash 0.",
            ha="center", fontsize=9.5, color=C["green"])

    # clip panel
    box(ax, 60, 30, 38.5, 23.5, c="yellow", title="VecNormalize and the reward clip", tfs=11.5)
    ax.text(61.5, 48.2, "Rewards are divided by the spread of returns, then clipped.",
            fontsize=8.6, va="center")
    x0, u = 70, 0.62  # scaled reward 0..40 -> x
    for lab, val, yb, c in (("v2 summit", 12, 44.6, "orange"), ("v7 summit", 35, 40.6, "green")):
        ax.text(x0 - 1, yb, lab, ha="right", va="center", fontsize=8.8)
        ax.add_patch(Rectangle((x0, yb - 1), min(val, 10) * u if c == "orange" else val * u, 2, fc=F[c], ec=C[c], lw=1.4))
        if c == "orange":  # the part the old clip cut off
            ax.add_patch(Rectangle((x0 + 10 * u, yb - 1), (val - 10) * u, 2, fc="none", ec=C["red"], lw=1.2, hatch="///"))
        ax.text(x0 + val * u + 0.8, yb, f"~{val}", va="center", fontsize=8.8)
    ax.plot([x0 + 10 * u] * 2, [38.5, 46.6], color=C["red"], lw=2, ls="--")
    ax.text(x0 + 10 * u, 37.6, "old clip 10", ha="center", va="center", fontsize=8.5, color=C["red"])
    ax.text(61.5, 34.8, "Old clip 10: v2's summit step (~27 raw / 2.2 = 12) was cut\nto 10, so a 26 s and a 28 s summit looked the same.",
            fontsize=8.4, va="center", linespacing=1.2)
    ax.text(61.5, 31.6, "Now CLIP_REWARD = 100: v7's biggest (~82 / 2.36 = ~35) is kept.",
            fontsize=8.4, va="center", color=C["green"])

    # potential panel
    box(ax, 60, 2, 38.5, 25.5, c="blue", title="Why circles and see-saws earn nothing", tfs=11.5)
    sx, sy = 69, 9
    th = np.linspace(0, 2 * np.pi, 80)
    ax.plot(sx - 3.2 + 3.2 * np.cos(th), sy + 3.2 * np.sin(th), color=C["orange"], lw=1.8)
    ax.text(sx - 3.2, sy + 4.3, "donut", ha="center", fontsize=8.8, color=C["orange"])
    zx = sx + np.array([0, 2.5, 4.5, 6.5, 8.5, 10.5])
    zy = sy + np.array([0, 3, 0.5, 3.2, 0.8, 0])
    ax.plot(np.concatenate([zx, zx[::-1][1:]]), np.concatenate([zy, zy[::-1][1:] - 0.4]), color=C["purple"], lw=1.6)
    ax.text(sx + 7.5, sy + 4.4, "see-saw", ha="center", fontsize=8.8, color=C["purple"])
    ax.add_patch(Circle((sx, sy), 0.8, fc=INK, ec=INK, zorder=4))
    ax.text(sx + 1, sy - 2.6, "start = end", ha="center", fontsize=8.5)
    ax.text(sx + 7.5, sy - 2.6, "net 0", ha="left", fontsize=9.5, weight="bold", color=C["red"])
    ax.plot([sx + 13, 95], [sy, sy + 7], color=C["green"], lw=2)
    flag(ax, 95, sy + 7, k=0.9)
    ax.text(90, sy - 2.6, "to the flag: +10", ha="center", fontsize=9, weight="bold", color=C["green"])
    ax.text(79.25, 21.3, "Each frame pays $\\phi$(now) - $\\phi$(before), so an episode\nearns $\\phi$(end) - $\\phi$(start), whatever the route.",
            ha="center", va="center", fontsize=9, linespacing=1.3)
    save(fig, "reward")


# --- d. why v1 got stuck

def why_v1_stuck():
    fig, ax, H = canvas(12, 6.6, "Why mountain_v1 got stuck",
                        "top view of the mountain; the reward measured the wrong kind of distance")
    m = fig.add_axes([0.02, 0.03, 0.56, 0.78])
    m.set_aspect("equal")
    m.axis("off")
    x, z, _, _, length = route()
    m.set_xlim(-235, 125)
    m.set_ylim(-225, 105)
    m.plot(x, z, color=C["green"], lw=3.2, zorder=3)
    m.add_patch(Rectangle((x[0] - 7, z[0] - 7), 14, 14, fc=F["orange"], ec=C["orange"], lw=1.5))
    m.text(x[0], z[0] - 15, "spawn", ha="center", va="top", fontsize=10)
    fx, fz = x[-1], z[-1]
    m.plot([fx, fx], [fz, fz + 16], color=INK, lw=2, zorder=5)
    m.add_patch(Polygon([(fx, fz + 16), (fx + 13, fz + 12), (fx, fz + 8)], fc=C["red"], ec=C["red"], zorder=5))
    m.text(fx - 6, fz + 2, "flag", ha="right", fontsize=10)
    m.plot([x[0], fx], [z[0], fz], color=C["red"], lw=1.8, ls="--")
    m.text(-35, -95, "straight line:\nwhat v1 measured", fontsize=9.5, color=C["red"], ha="left", rotation=0)
    rx, rz = -88, -12  # godot/tests/rl_reward_test.gd V1_RIDGE, docs/rl.md
    m.add_patch(Ellipse((rx, rz), 52, 26, angle=35, fc=F["red"], ec=C["red"], lw=1.8, hatch="//"))
    m.plot([rx, fx], [rz, fz], color=GREY, lw=1.2, ls=":")
    m.text((rx + fx) / 2 - 8, (rz + fz) / 2 + 12, "no way up", fontsize=9, color=GREY, rotation=28, ha="center")
    tt = np.linspace(0, 1, 60)  # a hand-drawn guess at v1's drive, not recorded data
    m.plot(x[0] + (rx - x[0]) * tt - 25 * np.sin(np.pi * tt), z[0] + (rz - z[0]) * tt - 10 * np.sin(2 * np.pi * tt),
           color=C["orange"], lw=2, ls="-.")
    m.text(-232, -110, "v1: 22 s to the ridge,\nthen parked there\nfor 10M steps", fontsize=9.5, color=C["orange"])
    m.text(-232, 30, "dead-end ridge (x -88, z -12)\n195 m from the flag,\nbut paid 55% of the way", fontsize=9.5,
           color=C["red"], va="center")
    m.text(40, -175, f"the real fastest line\n(about {length:.0f} m)", fontsize=9.5, color=C["green"])

    box(ax, 61, 31.5, 37, 12.5, "progress = straight-line distance\n+ height (weights 5 + 5).\nThe ridge looked halfway there.",
        "red", fs=9.5, title="v1: as the crow flies", ha="left")
    box(ax, 61, 16.5, 37, 12.5, "progress = metres left along a drivable\nroute. Its shortest way: a steeper 460 m\ncorridor, ~2 s slower than the real line.",
        "orange", fs=9.5, title="v2 / v3: drivable distance", ha="left")
    box(ax, 61, 1.5, 37, 12.5, "progress = seconds left to the flag,\nfrom a lap sim on the fastest line.\nNosing up a wall never pays.",
        "green", fs=9.5, title="v4 on: the time field", ha="left")
    for y in (31.3, 16.3):
        arrow(ax, (79.5, y), (79.5, y - 2.0), lw=1.8)
    save(fig, "why_v1_stuck")


# --- e. training loop

def training_loop():
    fig, ax, H = canvas(12, 7, "The training loop",
                        "python/train.py, 3 headless games x 8 trucks, PPO on the CPU, about 3,600 steps a second")
    for g in range(3):
        y = 34 - g * 15
        box(ax, 2, y, 21, 11, c="green", title=f"Godot game {g + 1}", tfs=10.5)
        for i in range(8):
            truck(ax, 5 + (i % 4) * 4.8, y + 0.8 + (3.9 if i < 4 else 0), k=0.52, c="orange")
    ax.text(12.5, 1.8, "24 trucks, 20 decisions/s each", ha="center", va="center", fontsize=9.5, color=GREY)

    box(ax, 35, 16, 31, 22, c="blue", title="PPO update", tfs=13, ha="left", pad=2,
        text="512 steps per truck = 12,288 decisions\n"
             "minibatches of 2,048, 10 epochs\n"
             "gamma 0.998 (looks ~25 s ahead)\n"
             "GAE lambda 0.95, clip 0.2, target KL 0.03\n"
             "learning rate 3e-4 falling to 3e-5\n"
             "  (v7 fine-tune: 1e-4 to 1e-5)\n"
             "policy and value nets, 256-256 each\n"
             "VecNormalize, reward clip 100", fs=9.3)
    arrow(ax, (23.5, 39), (34.6, 32), c=C["green"])
    ax.text(28.5, 41.5, "observations\n53 each", ha="center", va="center", fontsize=8.8, color=C["green"])
    arrow(ax, (34.6, 22), (23.5, 9.5), c=C["blue"])
    ax.text(31.8, 11, "actions\nthrottle, steer", ha="center", va="center", fontsize=8.8, color=C["blue"])
    ax.text(50.5, 12.5, "repeat: collect, update, collect...", ha="center", fontsize=9, color=GREY)

    box(ax, 71, 37, 27.5, 9.5, "saved with its VecNormalize\nstatistics; newest 5 kept", "grey",
        fs=9, title="Every 10 min: checkpoint", tfs=10.5)
    box(ax, 71, 20.5, 27.5, 13.5, "20 fixed starts per category\n(standard and back edge),\nsame starts every time,\ndeterministic driving",
        "teal", fs=9, title="Every 100,000 steps: eval", tfs=10.5)
    box(ax, 71, 1.5, 27.5, 16, "only if:\n- both categories 100% summits\n- standard mean at most 27.015 s\n- mean of the two category\n  means is the lowest so far\nstops after 30 evals with no gain",
        "green", fs=9, title="best/ gate (mountain_v7)", tfs=10.5, ha="left")
    arrow(ax, (66.4, 35), (70.6, 41))
    arrow(ax, (66.4, 27), (70.6, 27))
    arrow(ax, (84.75, 20.2), (84.75, 17.8))
    save(fig, "training_loop")


# --- f. PB memory

def pb_memory():
    fig, ax, H = canvas(12, 7, "PB memory: racing its own best lap",
                        "a personal best (PB) per start category; mountain_v5 added it, mountain_v7 races it")
    # start categories: spawn box top view, 14 x 14 m
    ax.text(16, 47.5, "Two start categories", ha="center", fontsize=12, weight="bold")
    bx, by, u = 5, 14, 22 / 14
    ax.add_patch(Rectangle((bx, by), 22, 22, fc=F["blue"], ec=C["blue"], lw=2))
    ax.add_patch(Rectangle((bx, by), 22, 2 * u, fc=F["orange"], ec=C["orange"], lw=2, hatch="//"))
    ax.text(bx + 11, by + 13.5, "standard\nevery other start\nPB 26.267 s", ha="center", va="center", fontsize=9.5,
            color=C["blue"], linespacing=1.3)
    truck(ax, bx + 11, by + 4.2, k=0.65, c="orange")
    arrow(ax, (bx + 11, by + 22.5), (bx + 11, by + 27.5), c=C["green"])
    ax.text(bx + 12.2, by + 25.5, "to the flag", ha="left", va="center", fontsize=9, color=C["green"])
    ax.text(bx + 22.8, by + 11, "14 m", ha="left", va="center", fontsize=8.5, color=GREY, rotation=90)
    ax.text(16, 9.5, "back edge: box z of -5 m or less\n(the last 2 m), a run-up worth\nabout 0.35 s.  PB 25.917 s",
            ha="center", va="top", fontsize=9.2, color=C["orange"], linespacing=1.3)

    # ghosts
    ax.text(48, 47.5, "Ghosts", ha="center", fontsize=12, weight="bold")
    ax.plot([33, 64], [17, 31], color=INK, lw=2)
    ax.fill_between([33, 64], [17, 31], [12, 12], color=F["green"], lw=0)
    for gx, c, a, lab in ((59, "green", 0.55, "PB ghost"), (52.5, "blue", 0.45, ""), (46, "blue", 0.45, ""),
                          (39.5, "orange", 1.0, "the truck")):
        gy = 17 + (gx - 33) * 14 / 31 - 0.6
        truck(ax, gx, gy, k=0.75, c=c, alpha=a)
        if lab:
            ax.text(gx, gy + 5.2, lab, ha="center", fontsize=9, color=C[c])
    ax.text(48.5, 10, "5 fastest laps per category play as\nsee-through trucks: the PB is green,\nthe others blue. "
            "A faster lap\nreplaces the slowest.", ha="center", va="top", fontsize=9, linespacing=1.3)

    # what the AI gets
    box(ax, 66, 31, 32.5, 16, c="purple", title="6 PB inputs (mountain_v5, 53-58)", tfs=10.5, ha="left",
        text="- direction to where the PB was at\n  this lap time (x, y, z)\n- distance to it / 50 m\n"
             "- the PB's speed there / 25 m/s\n- time gap to the PB / 5 s\nv7: PB in the reward only (53 inputs)", fs=9)
    box(ax, 66, 8, 32.5, 19.5, c="green", title="PB reward", tfs=10.5, ha="left",
        text="pb_gap = 1.5 x (PB time here - lap\ntime), clamped to ±2 s, as a potential:\n"
             "each second gained pays 1.5, and\nwaiting or circling never gains.\n\npb_beat = +30 for a summit faster\nthan the PB: the biggest single prize.",
        fs=9)
    save(fig, "pb_memory")


# --- g. swarm

def swarm():
    fig, ax, H = canvas(12, 7, "The swarm: 100 trucks hunting for the fastest lap",
                        "python/swarm_watch.py: a frozen champion (never trained) under the normal lap rules")
    # one dot per truck, as the swarm window shows them, spread along the real line
    m = fig.add_axes([0.005, 0.2, 0.29, 0.6])
    m.set_aspect("equal")
    m.axis("off")
    x, z, _, along, _ = route()
    m.plot(x, z, color=C["green"], lw=1.2, alpha=0.6)
    rng = np.random.default_rng(0)
    at = rng.uniform(0, along[-1], 100)
    px = np.interp(at, along, x) + rng.normal(0, 6, 100)
    pz = np.interp(at, along, z) + rng.normal(0, 6, 100)
    m.scatter(px, pz, s=16, color=C["teal"], edgecolor=INK, lw=0.4, zorder=3)
    m.scatter(px[:1], pz[:1], s=60, color=C["red"], edgecolor=INK, lw=0.8, zorder=4)
    m.plot([x[-1], x[-1]], [z[-1], z[-1] + 22], color=INK, lw=1.8)
    m.add_patch(Polygon([(x[-1], z[-1] + 22), (x[-1] + 18, z[-1] + 17), (x[-1], z[-1] + 12)], fc=C["red"], ec=C["red"]))
    m.text(x[0], z[0] - 18, "spawn", ha="center", va="top", fontsize=9)
    ax.text(15, 9.5, "100 trucks in one game, one dot\neach, all driven by the frozen\nv4ft champion. Red: the record holder.",
            ha="center", va="top", fontsize=9.2, linespacing=1.3)

    box(ax, 31, 19.5, 34, 28, c="purple", title="Each respawn gets its own variety", tfs=10.8, ha="left",
        text="control: no variety\n"
             "copy (after the first minute):\n"
             "  one of the 5 fastest laps' settings,\n"
             "  nudged: start ±0.5 m, yaw ±2°,\n"
             "  noise x0.8-1.2, bias ±0.02, cap ±3 km/h\n"
             "random:\n"
             "  start anywhere in the box (±6.5 m),\n"
             "  heading ±20°\n"
             "  75%: action noise (throttle sd up to\n"
             "  0.25, steer up to 0.15; white, or\n"
             "  smooth over 0.3-2 s)\n"
             "  at each crest and the wall: 50% a\n"
             "  steer bias up to ±0.12, 35% a speed\n"
             "  cap of 55-95 km/h", fs=9.2)
    x0, wbar = 31, 34
    for share, lab, c in ((0.2, "control 20%", "grey"), (0.3, "copy 30%", "orange"), (0.5, "random 50%", "purple")):
        ax.add_patch(Rectangle((x0, 11.5), share * wbar, 3.5, fc=F[c], ec=C[c], lw=1.5))
        ax.text(x0 + share * wbar / 2, 13.25, lab, ha="center", va="center", fontsize=8.8)
        x0 += share * wbar
    ax.text(48, 9.3, "shares after the first minute\n(before it: no copies, 80% random)", ha="center", va="center",
            fontsize=8, color=GREY)

    box(ax, 69, 38, 29.5, 9.5, "drives the replay again; only a\nlap it passes can be legit", "teal",
        fs=8.8, title="Replay checker", tfs=10.5)
    box(ax, 69, 21.5, 29.5, 14, "best_laps/*.npz  legit and faster\n    than 27.0 s\nall_laps/*.npz  every other episode,\n    with its outcome\nexploits.txt  possible exploits",
        "grey", fs=8.6, title="Data files", tfs=10.5, ha="left")
    box(ax, 69, 12, 29.5, 7, "all_laps.csv: one line per episode\ndata.txt, laps.jsonl: the fast laps",
        "grey", fs=8.6, ha="left")
    box(ax, 69, 1.5, 29.5, 8.5, "record 25.917 s (back edge): driven\nagain 20 times, 20 of 20 bit-identical;\nnow mountain_v7's back-edge PB",
        "red", fs=8.6, ha="left")
    arrow(ax, (65.4, 42.7), (68.6, 42.7))
    ax.text(67, 44.5, "laps", ha="center", fontsize=8.5, color=GREY)
    arrow(ax, (83.75, 37.7), (83.75, 35.8))
    save(fig, "swarm")


# --- h. physics

def physics():
    fig, ax, H = canvas(12, 7.5, "Truck physics, per wheel: classic and pro_v1",
                        "docs/physics.md; orange = changed in pro_v1, grey = the same in both")
    ax.text(30, 50.3, "classic", ha="center", fontsize=13, weight="bold")
    ax.text(60.5, 50.3, "pro_v1", ha="center", fontsize=13, weight="bold", color=C["orange"])
    rows = [
        ("Tire\n(up-down)", "rigid: no tire spring",
         "tire squish: spring + damper in series\n180 000 N/m, 20 000 N s/m, up to 0.20 m"),
        ("Suspension", "linear coil:\nF = preload + 64 000 x\n(the same rate both ways)",
         "bump: F = preload + 40 000 x + 560 000 $x^3$\ndroop: 64 000 N/m, as classic\n37% softer at ride height"),
        ("Drivetrain", None, "engine + 3-speed automatic; kicks down 3rd to 2nd\nbelow 52 km/h at full throttle (3200 rpm)"),
        ("Tire force", None, "combined slip: one grip budget for driving and cornering\n$s = \\sqrt{s_x^2 + s_y^2}$,  F(s) shaped like sin(C atan(B s)),\n$F_x = F\\,s_x/s$,  $F_y = F\\,s_y/s$,  plus a friction ellipse"),
        ("Chassis", "takes the drive force at the\ncontact patch, nothing more",
         "+ wheel spin reaction: $\\tau$ -= I $\\alpha$ axle\n+ gyro: $\\tau$ -= I $\\omega$ d(axle)/dt\nI = 180 kg m$^2$ per wheel"),
    ]
    y = 48
    for lab, cl, pro in rows:
        h = 7.4
        ax.text(2, y - h / 2, lab, ha="left", va="center", fontsize=11, weight="bold", linespacing=1.1)
        if cl is None:
            box(ax, 15, y - h, 60, h, pro, "grey", fs=9)
        else:
            box(ax, 15, y - h, 30, h, cl, "grey", fs=9)
            box(ax, 46, y - h, 29, h, pro, "orange", fs=9)
        y -= h + 1.0
    ax.text(45, 2.4, "Same in both: gas and helper springs, dampers (bump 5 600, rebound 7 200 N s/m),\n"
            "bump stop (last 0.10 m), anti-roll bars (front 10 000, rear 7 500 N/m).",
            ha="center", va="center", fontsize=8.6, color=GREY, linespacing=1.3)

    p = fig.add_axes([0.81, 0.33, 0.17, 0.4])
    p.patch.set_visible(False)
    x = np.linspace(-0.15, 0.30, 120)
    p.plot(x, 64_000 * x / 1000, color=GREY, lw=2, label="classic")
    pro = np.where(x > 0, 40_000 * x + 560_000 * x ** 3, 64_000 * x) / 1000
    p.plot(x, pro, color=C["orange"], lw=2.4, label="pro_v1")
    p.axhline(0, color=INK, lw=0.8)
    p.axvline(0, color=INK, lw=0.8)
    p.set_xlabel("compression (m)", fontsize=9)
    p.set_ylabel("coil force - preload (kN)", fontsize=9)
    p.set_xticks([-0.1, 0, 0.1, 0.2, 0.3])
    p.set_yticks([-5, 0, 10, 20])
    p.tick_params(labelsize=8)
    p.spines[["top", "right"]].set_visible(False)
    p.legend(fontsize=8.5, frameon=False, loc="lower right")
    p.set_title("the coil", fontsize=11, weight="bold")
    p.text(0.30, 27.1, "27.1", fontsize=8.5, color=C["orange"], ha="right", va="bottom")
    p.text(0.30, 17.5, "19.2", fontsize=8.5, color=GREY, ha="right", va="top")
    ax.text(89, 15.5, "ride frequency, front:\nclassic 1.22 Hz\npro_v1 0.97 Hz\n(0.87 with the tire)", ha="center",
            va="top", fontsize=8.8, linespacing=1.25)
    save(fig, "physics")


# --- i. mountain

def mountain():
    fig, ax, H = canvas(12, 6.2, "The climb, and where the lap time goes",
                        "side view along the fastest line (godot/data/mountain_time_route.json)")
    x, z, y, along, length = route()
    p = fig.add_axes([0.06, 0.12, 0.56, 0.68])
    p.patch.set_visible(False)
    p.fill_between(along, y, -10, color=F["green"], lw=0)
    p.plot(along, y, color=C["green"], lw=2.4)
    p.set_xlim(-15, length + 20)
    p.set_ylim(-10, 185)
    p.set_xlabel("metres along the line", fontsize=10)
    p.set_ylabel("height (m)", fontsize=10)
    p.tick_params(labelsize=9)
    p.spines[["top", "right"]].set_visible(False)
    for k, cs in enumerate((12, 65, 122)):  # docs/rl.md, swarm_ai.gd CRESTS
        cy = np.interp(cs, along, y)
        jx = np.linspace(cs, cs + 34, 30)
        p.plot(jx, cy + 0.5 + 16 * (1 - ((jx - cs - 17) / 17) ** 2), color=C["orange"], lw=1.6, ls="--")
        p.plot([cs], [cy], "o", color=C["orange"], ms=6)
        p.text(cs + 17, cy + 19 + k * 0, f"crest {k + 1}", ha="center", fontsize=9, color=C["orange"])
    p.text(70, 52, "each crest launches the truck\nfor about 1.2 s", ha="center", fontsize=9, color=C["orange"])
    wy = np.interp(418, along, y)
    p.annotate("the steep wall", xy=(418, wy), xytext=(300, 140), fontsize=9.5, color=C["red"],
               arrowprops=dict(arrowstyle="-|>", color=C["red"], lw=1.5))
    fx, fy = along[-1], y[-1]
    p.plot([fx, fx], [fy, fy + 22], color=INK, lw=2)
    p.fill([fx, fx + 22, fx], [fy + 22, fy + 18, fy + 14], color=C["red"])
    p.text(fx - 5, fy + 26, "summit flag", ha="right", fontsize=9.5)

    box(ax, 66, 4, 32.5, 39.5, c="purple", title="Where the time goes", tfs=12)
    ax.text(67.5, 37.5, "The time field predicts 22.55 s on this\nline; v4 drives it in about 27.3 s. The gap:",
            fontsize=8.8, va="center", linespacing=1.25)
    parts = [("airtime over the crests", 2.8, "orange"), ("grip below the envelope", 1.4, "blue"),
             ("start-area exit speed", 0.5, "teal")]
    for i, (lab, v, c) in enumerate(parts):
        yb = 31 - i * 6.2
        ax.text(67.5, yb + 1.6, lab, fontsize=9, va="center")
        ax.add_patch(Rectangle((67.5, yb - 1.7), v * 7.5, 2.4, fc=F[c], ec=C[c], lw=1.5))
        ax.text(67.5 + v * 7.5 + 1, yb - 0.5, f"~{v} s", fontsize=9.5, va="center", weight="bold", color=C[c])
    ax.text(67.5, 13.5, "(exit at 33 km/h on average, against\nthe record seed's 43 km/h)", fontsize=8.3, va="center",
            color=GREY, linespacing=1.2)
    ax.text(67.5, 7.5, "Realistic mean on this track:\nabout 26.5 s", fontsize=9.5, va="center", weight="bold",
            linespacing=1.25)
    save(fig, "mountain")


DIAGRAMS = [pipeline, brain, reward, why_v1_stuck, training_loop, pb_memory, swarm, physics, mountain]

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    names = sys.argv[1:]
    with s.setup():
        for fn in DIAGRAMS:
            if not names or fn.__name__ in names:
                fn()
                print("wrote", OUT / fn.__name__)
