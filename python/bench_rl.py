"""Throughput of the headless training path for processes x trucks combinations.

    python/.venv/bin/python python/bench_rl.py                 # 1,2,3 processes x 4,8 trucks
    python/.venv/bin/python python/bench_rl.py --combos 2x8

Random actions, no PPO updates: decisions/s is the ceiling for training.
RAM = physical footprint of the Godot processes and of this Python process.
"""
import argparse
import tempfile
import time

import numpy as np
import psutil

from mtrl import footprint_mb, make_env


def bench(parallel, agents, seconds):
    env = make_env(parallel, agents, log_dir=tempfile.mkdtemp())
    n = env.num_envs
    procs = [psutil.Process(e.proc.pid) for e in env.venv.envs]
    env.reset()
    rng = np.random.default_rng(0)
    for _ in range(100):  # warm up
        env.step(rng.uniform(-1, 1, (n, 2)))
    steps, start = 0, time.perf_counter()
    while time.perf_counter() - start < seconds:
        env.step(rng.uniform(-1, 1, (n, 2)))
        steps += 1
    rate = steps * n / (time.perf_counter() - start)
    godot_mb = sum(footprint_mb(p.pid) for p in procs)
    py_mb = footprint_mb(psutil.Process().pid)
    free_mb = psutil.virtual_memory().available / 2**20
    env.close()
    return rate, godot_mb, py_mb, free_mb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--combos", default="1x4,1x8,2x4,2x8,3x4,3x8")
    ap.add_argument("--seconds", type=float, default=20)
    a = ap.parse_args()
    print(f"{'procs x trucks':>15} {'decisions/s':>12} {'Godot RAM MB':>13} {'Python MB':>10} {'Mac free MB':>12}")
    for c in a.combos.split(","):
        p, t = map(int, c.split("x"))
        rate, g, py, free = bench(p, t, a.seconds)
        print(f"{c:>15} {rate:12.0f} {g:13.0f} {py:10.0f} {free:12.0f}", flush=True)
        time.sleep(3)  # let the processes exit and ports free


if __name__ == "__main__":
    main()
