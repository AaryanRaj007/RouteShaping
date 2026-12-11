# Data format

What every shipped data file holds, and how to read it. The full swarm format is in
[python/swarm_data_readme.md](../python/swarm_data_readme.md); this page is the overview.

## What is in `results/`

| Path | What |
|---|---|
| `results/runs/<run>/config.json` | The training settings of each run (mountain_v1 to v7, mountain_p1) |
| `results/runs/<run>/evals.csv` | Every evaluation: step, summit rate, mean and best summit time (v7 and p1: one row per start category) |
| `results/runs/<run>/records*.csv` | Every new training record: summit time, step, route length, top speed, replay file |
| `results/runs/<run>/replays/` | The replay of every training record (`replays/<category>/` from v7 on) |
| `results/runs/mountain_v4ft/best/`, `results/runs/mountain_v7/best/` | The two classic champions: `model.zip` (Stable-Baselines3 PPO) and `model_vecnormalize.pkl` (input statistics); v7 also has `eval.json` |
| `results/evaluations/` | The champion comparison on the 20 fixed starts per category: `v4ft_classic_fixed_starts.json` (3 identical repeats), `v7_classic_and_pro_fixed_starts.json` (classic and pro_v1, 2 identical repeats each). Each holds the 20 summit times per repeat, in start order |
| `results/swarm_sample/` | A small sample of the swarm data: the summaries of all 2,232 episodes of one run, and the full per-decision data of 7 of them |
| `results/chart_data/` | Small files extracted by `tools/make_charts.py extract`; every chart is drawn from these |
| `records/` | The checked record laps, one per category, with ghosts (see `records/README.md`) |

The models were trained on the **classic** physics. Every time in these files is in
seconds, from the lap timer (60 physics steps per second).

## Replay files (`records/*.json`, `results/runs/*/replays/**.json`)

```json
{"summit_time": 25.9166666666665, "dt": 0.1, "category": "back edge",
 "frames": [[x, y, z, qx, qy, qz, qw], ...]}
```

- `frames`: the truck's position (m, y up) and rotation (quaternion) every `dt` seconds,
  from the lap start to the summit.
- `godot/tests/replay_check.gd` plays a replay back under the lap rules and rejects it on a
  teleport, a flying start, going underground, an upside-down summit or a faked time.
- Watch one: `tools/godot --path godot res://scenes/replay.tscn -- --replay=$PWD/records/back_edge_25.917.json`

## Ghost files (`*_ghost.json`)

```json
{"time": 25.9166666666665, "hz": 30.0, "category": "back edge",
 "frames": [[x, y, z, qx, qy, qz, qw, spin_FL, spin_FR, spin_BL, spin_BR, steer_L, steer_R], ...]}
```

The see-through ghost truck in the game. 30 frames per second; wheel spin and steer
angles in radians. Race one:
`tools/godot --path godot res://scenes/mountain.tscn -- --ghosts=$PWD/records/back_edge_25.917_ghost.json`

## Swarm lap files (`results/swarm_sample/**/*.npz`)

One row per decision (20 per second), from the settled respawn to the episode's end.
`numpy.load(path)`; `json.loads(str(f["meta"]))` for the metadata. The arrays include the
53 raw and normalised observations, the actions (as the policy gave them, as sent, as
received, with the variety noise, as applied), the lap timer, position, rotation, velocity,
spin, speed, gear, rpm, and per wheel: contact, load, slip ratio, slip angle, surface,
spin, compression and grip used. Every array, unit and check is listed in
[python/swarm_data_readme.md](../python/swarm_data_readme.md).

`all_laps.csv`, `laps.jsonl` and `data.txt` in `results/swarm_sample/` describe all 2,232
episodes of the run; their `file` column names lap files, of which only the 7 in the sample
are included.

## What was changed in the shipped copies

The original files in the development machine's `runs/` and `data/` were not modified.
In the copies shipped here:

- **Personal paths rewritten.** Absolute paths of the development machine
  (`/Users/...` and `/private/tmp/...`) were rewritten to paths relative to the repository
  root. This touched:
  - the `tensorboard_log` field inside both `model.zip` files (`runs/<run>/tb`); the network
    weights are byte-identical, checked by loading both versions and comparing 500 actions;
  - the `meta` of the 4 lap files in `results/swarm_sample/best_laps/` (the replay checker's
    file path). Every other array in those files is bit-identical to the original
    (checked when copying).
- **Neutral model name.** In the lap files' `meta.game_files`, the truck model's file name
  was replaced by `truck_model`. `meta.game_files_sha256` still refers to the files as they
  were on the development machine, which included the original truck model (not
  redistributed, see [THIRD_PARTY.md](../THIRD_PARTY.md)), so it will not match a hash of
  this repository's files.
- **No logs.** Training logs (`train.log`), Godot logs, TensorBoard event files, PB folders,
  checkpoints and the full swarm data (about 730 MB) are not included.

## Physics version

Every record, ghost, replay, swarm file, PB folder and training config stores the physics
version it was driven with (`physics`: `classic` or `pro_v1`). Files without the field are
classic. Never compare times across versions. See [PHYSICS.md](PHYSICS.md).
