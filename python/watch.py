"""Watch a trained model drive in a game window, in real time. Ctrl+C to stop.

    python/.venv/bin/python python/watch.py                     # best model of the newest run
    python/.venv/bin/python python/watch.py runs/test/checkpoints/step_10240.zip
    python/.venv/bin/python python/watch.py --editor            # drive the game you start in the editor
    python/.venv/bin/python python/watch.py --ghosts-from-pool  # all 5 ghosts from the start: the pool's 5 fastest laps
"""
import argparse
import json
import tempfile
from pathlib import Path

from stable_baselines3 import PPO
from stable_baselines3.common.vec_env import VecNormalize

from mtrl import ROOT, make_env


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model", nargs="?", help="checkpoint .zip (default: best/model.zip of the newest run)")
    ap.add_argument("--editor", action="store_true")
    ap.add_argument("--stochastic", action="store_true", help="sample actions as in training")
    ap.add_argument("--headless", action="store_true", help="no window (quick check)")
    ap.add_argument("--physics", choices=["classic", "pro_v1"],
                    help="truck physics (default: the run's config.json, else classic)")
    ap.add_argument("--ghosts-from-pool", nargs="?", const="runs/mountain_v5/pb_pool", metavar="POOL",
                    help="show the 5 fastest verified laps of a PB pool as ghosts from the first lap "
                         "(default runs/mountain_v5/pb_pool; read only)")
    a = ap.parse_args()
    if a.model:
        path = Path(a.model)
    else:
        newest = max(ROOT.glob("runs/*/checkpoints/*.zip"), key=lambda p: p.stat().st_mtime)
        best = newest.parent.parent / "best" / "model.zip"
        path = best if best.exists() else newest
    stats = path.with_name(path.stem + "_vecnormalize.pkl")  # saved with every checkpoint
    print("model:", path, "\nnormalization:", stats if stats.exists() else "none")
    model = PPO.load(path, device="cpu")
    pb_args = {}
    if model.observation_space["obs"].shape[0] > 53:  # mountain_v5 on: the run's PB memory
        pb_args = {"pb": str((path.parent.parent / "pb").resolve())}
        print("PB memory:", pb_args["pb"])
    ghost_file = None
    if a.ghosts_from_pool:
        import pb  # replay -> ghost frames
        pool = ROOT / a.ghosts_from_pool
        laps = sorted(json.loads((pool / "pool.json").read_text())["laps"], key=lambda l: l["time"])[:5]
        ghost_file = tempfile.NamedTemporaryFile("w", suffix="_ghosts.json", delete=False)
        json.dump({"ghosts": [pb.ghost_of(json.loads((pool / l["file"]).read_text())) for l in laps]}, ghost_file)
        ghost_file.close()
        pb_args["ghosts"] = ghost_file.name
        print("ghosts:", ", ".join(f"{l['time']:.2f} s" for l in laps), "from", pool)
    cfg_file = path.parent.parent / "config.json"
    physics = a.physics or (json.loads(cfg_file.read_text()).get("physics", "classic") if cfg_file.exists() else "classic")
    pb_args["physics"] = physics
    print("physics:", physics)
    env = make_env(1, 1, editor=a.editor, show_window=not a.headless, **pb_args)
    if stats.exists():
        env = VecNormalize.load(str(stats), env)
        env.training = False     # use the saved statistics as they are
        env.norm_reward = False
    try:
        obs = env.reset()
        while True:
            action, _ = model.predict(obs, deterministic=not a.stochastic)
            obs, _, _, infos = env.step(action)
            for i, info in enumerate(infos):
                if "end" in info:
                    t = f", summit in {info['summit_time']:.2f} s" if "summit_time" in info else ""
                    print(f"truck {i}: {info['end']} after {info['seconds']:.1f} s{t}", flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        env.close()
        if ghost_file:
            Path(ghost_file.name).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
