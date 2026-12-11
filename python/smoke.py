"""Smoke test: one random-policy episode and one scripted-driver episode on truck 0,
printing observations and rewards, then a table of each reward term's total.

    python/.venv/bin/python python/smoke.py            # launches the game headless
    python/.venv/bin/python python/smoke.py --editor   # uses the game you start in the editor
"""
import argparse
import math
from pathlib import Path

import numpy as np

from mtrl import make_env

# Observation indexes (see the table at the top of godot/scripts/truck_ai.gd).
SPEED, UP_Y, CONTACT, GEAR, RPM, FLAG_DIR, FLAG_DIST, AHEAD8, TIME, RAYS = 3, 8, 10, 22, 23, 25, 28, 31, 35, 36


def random_driver(rng):
    return lambda obs, state: rng.uniform(-1, 1, 2)


def scripted_driver(obs, state):
    """Head for the flag at full throttle; back out for 2 s when stuck for 3 s."""
    o = obs
    if state.get("reverse", 0) > 0:
        state["reverse"] -= 1
        return np.array([-1.0, -state["steer"]])
    steer = float(np.clip(3 * math.atan2(o[FLAG_DIR], o[FLAG_DIR + 2]), -1, 1))
    state["slow"] = state.get("slow", 0) + 1 if o[SPEED] * 25 < 0.5 else 0
    if state["slow"] > 60:  # 3 s at 20 decisions/s
        state.update(slow=0, reverse=40, steer=steer)
    return np.array([1.0, steer])


def episode(env, driver, title):
    """Run until truck 0's episode ends. Other trucks get the same driver."""
    print(f"\n=== {title}: every 20th decision of truck 0")
    print(" step   reward  speed km/h  up.y  wheels  gear  rpm   flag m  grade8  nearest ray m")
    obs = env.reset()["obs"]
    states = [{} for _ in range(env.num_envs)]
    step, total = 0, 0.0
    while True:
        actions = np.array([driver(obs[i], states[i]) for i in range(env.num_envs)])
        new, reward, done, infos = env.step(actions)
        o = obs[0]
        total += reward[0]
        if step % 20 == 0:
            print(f"{step:5d} {reward[0]:+8.4f} {o[SPEED] * 25 * 3.6:10.1f} {o[UP_Y]:5.2f}  {int(sum(o[CONTACT:CONTACT + 4]))}/4"
                  f"  {o[GEAR] * 3:4.0f} {o[RPM]:4.2f} {o[FLAG_DIST] * 600:7.0f} {o[AHEAD8]:+6.2f} {min(o[RAYS:RAYS + 15]) * 40:8.1f}")
        assert np.all(np.abs(new["obs"]) <= 1.0) and np.all(np.isfinite(new["obs"])), "obs out of range"
        obs = new["obs"]
        step += 1
        if done[0]:
            info = infos[0]
            print(f"end: {info['end']} after {info['seconds']:.1f} s, {step} decisions, "
                  f"summed reward {total:.2f} (Godot's total {info['return']:.2f})"
                  + (f", practice start at lap time {info['start_lap_time']:.2f} s" if info.get("midlap") else ""))
            return info


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--editor", action="store_true")
    ap.add_argument("--agents", type=int, default=1)
    ap.add_argument("--pb", help="PB memory folder (python/pb.py): 59 observations and the PB terms")
    ap.add_argument("--practice", type=float, default=0.0, help="share of mid-lap practice starts (with --pb)")
    a = ap.parse_args()
    extra = {"pb": str(Path(a.pb).resolve()), "practice": a.practice} if a.pb else {}
    env = make_env(1, a.agents, editor=a.editor, **extra)
    o = env.reset()["obs"][0]
    print(f"{env.num_envs} trucks, {len(o)} observations; truck 0 at reset:\n{np.round(o, 3)}")
    results = {"random policy": episode(env, random_driver(np.random.default_rng(0)), "random policy"),
               "scripted driver": episode(env, scripted_driver, "scripted driver (head for the flag)")}
    print(f"\n{'term':<14}" + "".join(f"{k:>17}" for k in results))
    for term in results["random policy"]["terms"]:
        print(f"{term:<14}" + "".join(f"{r['terms'][term]:17.2f}" for r in results.values()))
    print(f"{'TOTAL':<14}" + "".join(f"{r['return']:17.2f}" for r in results.values()))
    print(f"{'end':<14}" + "".join(f"{r['end']:>17}" for r in results.values()))
    env.close()


if __name__ == "__main__":
    main()
