# RL: the AI driver

> **In this repository.** This is the full training log of the project. The `runs/<name>/`
> folders it mentions are not included (they are large); their small files (configs,
> evaluations, records, record replays, and the v4ft and v7 best models) are in
> `results/runs/<name>/`. Run the commands from the repository root.

PPO (Stable-Baselines3) learns to drive from the spawn to the summit flag of
`mountain.tscn` as fast as it can, by any route. Godot RL Agents connects the two.

| What | Where |
|---|---|
| Training scene: the mountain (instanced, unchanged) + N AI trucks + Sync | `godot/scenes/mountain_rl.tscn`, `godot/scripts/rl_env.gd` |
| Observations, actions, episodes, replays | `godot/scripts/truck_ai.gd` (observation table at the top) |
| Reward: every term and weight | `godot/scripts/rl_reward.gd` |
| Time field: seconds to the flag, anchored to the fastest line found (progress reward, observations 51-52) | `tools/time_field.py` writes `godot/data/mountain_time_field.bin` (+ the line `mountain_time_route.json`); `godot/scripts/route_field.gd` reads it |
| Distance field: drivable metres to the flag ("stalled" episode end) | `tools/route_field.py` writes `godot/data/mountain_route_field.bin` (+ its shortest route `mountain_field_route.json`) |
| Reward exploit test | `godot/tests/rl_reward_test.gd` |
| Replay viewer | `godot/scenes/replay.tscn`, `godot/scripts/replay_player.gd` |
| Python: launcher, record tracker | `python/mtrl.py` |
| Truck physics version (classic or pro_v1), the selector, the changelog | `docs/physics.md`, `godot/scripts/physics_select.gd`; train with `--physics pro_v1` |
| Python: training, smoke test, watching | `python/train.py`, `python/smoke.py`, `python/watch.py` |
| Long runs: start/resume, stop, status, benchmark | `python/start_training.sh`, `python/stop_training.sh`, `python/status.py`, `python/bench_rl.py` |
| Run output | `runs/<name>/`, see below |

## Versions

Godot 4.6.3 standard, plugin protocol 0.7 (`addons/godot_rl_agents/sync.gd`),
godot-rl 0.8.2 (protocol 0.7), stable-baselines3 2.4.0, torch 2.15.0, gymnasium 1.0.0.
One plugin patch: `sync.gd` `handle_message` returns when Python has gone away
(it crashed on a null message at shutdown). The plugin's ONNX inference needs C#
(.NET), so it is not used: watch models with `python/watch.py`.

No exported build is needed: `python/mtrl.py` starts `tools/godot` on the project.

## Knobs (one place each)

| Knob | Where | Default |
|---|---|---|
| Decision every N physics steps (action repeat) | `action_repeat` on MountainRL (`mountain_rl.tscn`) | 3 (20 decisions/s) |
| Episode time limit | `episode_seconds` on MountainRL | 180 s |
| Trucks per Godot process | `agents` on MountainRL; `--agents` of train.py | 4 |
| Spawn randomization | `spawn_jitter_m`, `spawn_jitter_deg` on MountainRL | 3 m, 15 deg |
| Reward weights | `W` in `rl_reward.gd` | |
| PPO settings, evaluation, checkpoints | constants and `new_model()` at the top of `train.py` | see Long runs |

Spawn randomization is seeded: process k gets `--env_seed=seed+k`, truck i uses
`env_seed * 1000 + i`.

## Episodes

Start at a random spot and heading inside the spawn area. End on the summit, 3 s on
the side or roof, falling off or leaving the map (the lap manager's rules), the
time limit, or "stalled": 30 s without getting 1 m nearer the flag by route than ever
before in the episode (`STALL_SECONDS`, `STALL_GAIN` in `truck_ai.gd`; no penalty).
Training never writes the player's records (`records_path` is empty).

## Reward (`rl_reward.gd`)

| Term | Weight | When |
|---|---|---|
| progress_time | 10 | potential: whole time to the flag from the spawn (time field) |
| time | -0.03 | per second |
| summit | 10 | reaching the flag |
| summit_speed | 20 | times (1 - summit time / episode length) |
| fast | 5 | per second of summit time under 30 s |
| crash | -10 | flipped, fell off, left the map, or reached the flag on its side or roof |
| spin | -0.05 | per second of full wheelspin while not progressing |
| steer_jerk | -0.002 | per decision, times (change of steer)^2 |

Progress pays phi(now) - phi(before) every frame, so an episode's progress is
phi(end) - phi(start) whatever the route: circles, donuts and see-sawing net zero.

phi is the time to the flag from the time field (mountain_v4 on). mountain_v1 used
straight-line distance + height (5 + 5): it learned to drive 22 s to a dead-end ridge
(x -88, z -12) that paid 55% of the way, and parked there for 10M steps. mountain_v2/v3
used drivable distance (`progress_route`); its shortest way is a steeper 460 m corridor
that the time model says is about 2 s slower than the 513 m line the truck found itself.

mountain_v2 stopped at 26.93 s because the speed bonus never reached PPO: VecNormalize
capped every scaled reward at 10, and the summit step (about 27, scaled by the return
spread 2.2 to 12) was cut to 10, so a 26 s and a 28 s summit looked the same. The cap is
now 100 (`CLIP_REWARD` in train.py), and `fast` pays 5 per second saved below 30 s.
Every summit still beats every crash: the slowest summit earns 14.6, the best crash 0
(the reward test checks this).

The time field (`tools/time_field.py`): a point-mass lap sim (full throttle forwards,
braking backwards, cornering up to 0.85 g, less load over crests) with the traction the
v2/v3 records really reached on this terrain at each speed (90th percentile; flat-plane
physics is stronger: 0-60 km/h 2.8 s, top 114 km/h, but bumps, airtime and side slopes
cut it). It optimises a line from the v2 record (sideways offsets of control points) and
predicts 22.55 s for it (the v2 record line itself: 24.2 s; a point mass with no cornering
limit: about 18.9 s, the floor). On the line the field holds the lap-sim time left;
elsewhere the drivable time to join it (1.3x the effective speed of each move); ground
the truck can't keep driving is filled as the distance field does, so nosing up a wall
never pays. A per-cell time field alone (no line) always routed the 460 m corridor: it
can't see momentum or cornering. Checks: no dead ends on its own graph; along the line
the field's way points forward. Re-run both tools after any change to the mountain.
Observations 51-52 give the way the time field continues.

The distance field (`tools/route_field.py`) is the check_mountain.py grid search run
backwards from the flag with run-up climb limits (from-rest + 6 deg, 30 deg across, 40
down); it now only drives the "stalled" episode end.

The automatic box kicks down 3rd to 2nd only below 52 km/h at full throttle (3200 rpm);
part throttle lowers that to 1800 rpm and upshifts early, so on the wall the best the
policy can do is keep the throttle floored. Gear and rpm are observations 22-23.

The test drives every driver with real physics and checks path independence, that
the route climb, the field's own route and a straight-up climb reach the summit,
that mountain_v1's ridge dash earns less than a real route, and that no exploit earns
as much as climbing:

    tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd

Records only use the summit time from the lap timer, never the reward.

## Champion

Classic physics: `runs/mountain_v7/best/model.zip` (mountain_v7, a fine-tune of v4ft;
best/ is from step 3,200,016). It is only slightly ahead of v4ft. Both models were driven
on the same 20 fixed starts per category (`fixed_starts=1`). Each model's repeat
evaluations gave identical times, so the repeat noise is 0. All 40 starts summited for both:

| category | model | mean | best | v7 against v4ft, start by start |
|---|---|---|---|---|
| standard | mountain_v7 best | 26.999 s | 26.317 s | faster in 12, slower in 6, tied in 2 |
| standard | mountain_v4ft best | 27.015 s | 26.433 s | |
| back edge | mountain_v7 best | 26.423 s | 25.933 s | faster in 11, slower in 7, tied in 2 |
| back edge | mountain_v4ft best | 26.485 s | 25.917 s | |

The gap is 0.016 s (standard) and 0.062 s (back edge). The mean of the two category means
is 26.711 s for v7 and 26.750 s for v4ft. Start by start, the gap has a standard error of
0.017 s (standard) and 0.040 s (back edge), so the standard lead is within one standard
error and the back-edge lead is about 1.5. v7's training records are back edge 25.717 s and standard 26.083 s, both
replay-checked.

Pro_v1 physics has no champion yet: mountain_p1 is the first run (see below).

mountain_v4ft, the champion before v7: a fine-tune of mountain_v4's best (5M steps, lr
1e-4 to 1e-5, ent_coef 0.005; best/ is from 4.2M steps). On 30 runs from the same
jittered starts (an older test, not the 20 fixed starts above) it summited every time:

| model | mean | best | worst | vs the champion before it |
|---|---|---|---|---|
| mountain_v4ft | 27.26 s | 26.45 s | 28.73 s | faster than v4 in 19 runs, slower in 7, tied in 4; 0.02 s better on average |
| mountain_v4 | 27.28 s | 26.67 s | 28.88 s | faster than v2 in all 30 runs; 0.55 s better on average |
| mountain_v2 | 27.83 s | 27.10 s | 29.32 s | |

The fine-tune is consistent but tiny: the same driving with a slightly better best run.
The training record is 26.27 s (v4ft); v4's was 26.42 s.

The time field's 22.55 s is optimistic. v4's measured traction in each section reproduces
its 27.3 s on the line, so the gap is not the driving: v4 is at full throttle for 89-100%
of the climb and stays within a few metres of the line.
- About 2.8 s is airtime. Crests at 12, 65 and 122 m along the line launch the truck
  above 31-66 km/h on every parallel line within 40 m, about 1.2 s per jump. The lap
  sim's height smoothing hides them.
- About 1.4 s is grip on the ground below the 90th-percentile envelope.
- About 0.5 s is the start-area exit speed: 33 km/h on average, against the 43 km/h of
  the record seed. It depends mostly on the start position.

A realistic mean on this track and truck is about 26.5 s.

## PB memory (mountain_v5)

The AI remembers its personal best (PB) lap and trains to beat it. Off unless train.py
gets `--pb <dir>`; older models (53 inputs) still load and run as before.

- PB folder: `python/pb.py init` builds `runs/mountain_v5/pb` from the verified pool
  (`python/pb_pool.py`, `runs/mountain_v5/pb_pool`: 158 laps checked by
  `tests/replay_check.gd`). Starting PB 26.267 s (mountain_v4ft record_4158648).
  `current/` holds the PB lap, its ghost, its time field (time left to the summit along
  the PB's way) and the practice start states. `history/` keeps every earlier PB.
- Observations 53-58 (`truck_ai.gd`): direction to where the PB was at this lap time
  (truck frame, x/y/z), distance / 50 m, the PB's speed there / 25 m/s, and the time gap
  to the PB at the nearest point of its path / 5 s. All 0 when no PB is loaded.
- Warm start (`train.py widen`): every v4ft layer copied; the first layers of policy and
  value net get zero weights for the 6 new inputs, so the first actions and values equal
  v4ft's exactly (checked on 500 states). Input scaling: v4ft's statistics kept for the
  old 53 inputs at their full weight; the new inputs' mean and variance come from 48,000
  steps of v4ft driving before training. (First try gave the old statistics a small weight:
  they drifted within a few updates and summits fell to 0%.)
- Reward: `pb_gap` = 1.5 x (PB time at this spot - lap time), clamped to +-2 s, as a
  potential (so waiting, circling or driving back never gains). `pb_beat` 30 for a summit
  faster than the PB, the biggest single prize. The reward test checks both, plus every
  summit still beating every crash with the gap at its worst.
- Practice starts (`--practice 0.5`): half the episodes start mid-lap from a pool lap of
  28 s or less (position, rotation, speed, spin, gear, small noise), weighted toward the
  three crests and the wall. The lap timer starts at that state's lap time, so the summit
  time is the full-lap equivalent. The episode clock (observation 35) starts at lap time
  + 1.65 s, as on a normal lap: without that, v4ft summited only 23% of practice starts
  (99% with it). Practice laps never count as records or PBs.
- Moving target: a normal-start lap faster than the PB, in training or evaluation, goes
  to `pb.py update`. It replays the lap through `replay_check.gd`, and if it passes,
  publishes the new PB. Godot picks it up within 5 s, with no restart (`PB UPDATE` in
  train.log).
- Exploration: `--ent-coef 0.01` and `--min-std 0.15` (action std never below 0.15);
  status.py shows the action std.

    python/start_training.sh mountain_v5 10000000 --init runs/mountain_v4ft/best/model.zip --lr 1e-4 1e-5 \
        --ent-coef 0.01 --min-std 0.15 --patience 50 --pb runs/mountain_v5/pb --practice 0.5
    python/.venv/bin/python python/smoke.py --pb runs/mountain_v5/pb --practice 1

mountain_v5 result: it stopped by patience at 5.0M steps. Every evaluation reached 100%
summits, with a mean of 26.94-27.4 s. No evaluation beat v4ft's bar of 26.82 s, so there
is no best/ folder, and no lap beat the PB (26.27 s).

mountain_v6 (prepared, not launched) adds two options, both off by default:
- `--vary <share>`: crest variants. That share of practice starts before a crest or the
  wall is moved up to 4 m sideways, turned up to 8 deg, and set to 0.75-1.1x the speed,
  so the truck tries other speeds, angles and lines there. Not used in evaluation.
- `--sil <weight>`: self-imitation (`python/sil.py`). It keeps the 40 fastest summit
  episodes (crest variants excluded) and, before each PPO update, makes 4 steps that push
  the policy toward their actions where the return beat the value net's estimate.

    python/start_training.sh mountain_v6 10000000 --init runs/mountain_v5/checkpoints/step_5000016.zip \
        --lr 1e-4 1e-5 --ent-coef 0.01 --min-std 0.15 --patience 50 --pb runs/mountain_v6/pb \
        --practice 0.5 --vary 0.5 --sil 0.1

## Records

On a new best summit time in a run, Python prints `NEW RECORD: X.XX s (previous Y.YY)`,
adds a row to `runs/<name>/records.csv` (summit time, step, route length, max speed)
and saves `runs/<name>/replays/record_<step>.json`. Watch one:

    tools/godot --path godot res://scenes/replay.tscn -- --replay=$PWD/runs/<name>/replays/record_<step>.json

Without `--replay` it plays the newest record of any run.

The mountain scene has ghosts (`scripts/ghost.gd`): the 5 fastest laps play back as
see-through trucks with no collision. Ghost 1, the PB, is green and the others are blue.
They fill in lap by lap, and a faster lap replaces the slowest. The HUD shows the gap to
the PB under the lap time, and to the nearest ghost ahead when that is not the PB. H
cycles: all, PB only, off. The player's laps are saved in
`user://mountain_records_ghosts.json`; the older single `_ghost.json` becomes the first
entry. In watch.py and replays the ghosts are this session's laps, kept in memory only.
`watch.py --ghosts-from-pool [POOL]` shows the 5 fastest verified laps of a PB pool
(default `runs/mountain_v5/pb_pool`, read only) from the first lap. In headless runs the
node removes itself, so training never runs it. Test:

    tools/godot --headless --fixed-fps 60 --path godot -s res://tests/ghost_test.gd

Chase camera zoom (`scripts/chase_camera.gd`, human game and watch.py): pinch, two-finger
scroll, mouse wheel, + and -; 0 resets. The range is 25% closer to 25% farther than the
default, which is now 12% closer than before (`CHASE_SCALE` 0.88). The zoom is kept in
`user://camera.cfg`.

## Record categories and mountain_v7

Two record categories (`scripts/lap_manager.gd`), from 2026-12-12:

- **back edge**: the lowest box z the truck reached while waiting in the spawn area was <= -5 m (`BACK_EDGE_Z`).
- **standard**: everything else.

The category is fixed when the lap timer starts.

**In the game.** The HUD shows the pending start category and a PB for each category. Ghosts (`scripts/ghost.gd`) are stored with their category, keep the top 5 per category, and only show on laps of their own category. `user://mountain_records.json` keeps `best` (standard) and `best_back_edge`; an older file counts as standard.

**Checks.** `tests/replay_check.gd` works out a replay's category and needs a standing start (below 0.5 m/s in the spawn area before the timer starts). A replay that names a category must match. Tests: `tests/category_test.gd` (14 checks) and `python/exploit_test.py` (real records pass; forged category, teleport, flying start, underground, upside-down summit and a faked time all fail; a PB folder refuses a lap of the other category).

**PB folders.** One per category:

    python/pb.py init --replay <lap.json> --category "back edge" --dir <dir>

`update` only takes laps of the folder's category. The record laps are in `records/`.

**mountain_v7** (fine-tune of v4ft; finished at 4M steps, best/ from step 3,200,016, now the classic champion, see Champion):

- **Start.** It starts from `runs/mountain_v4ft/best/model.zip` with the 53 observations unchanged. The PB is in the reward only (`--pb-reward-only`: pb_gap 1.5, pb_beat 30), against the PB of the lap's own category.
- **PB folders.** `runs/mountain_v7/pb_standard` (26.267 s, the v4ft training PB) and `pb_back_edge` (25.917 s, swarm record).
- **Spawns** (`--start-mix 0.45,0.40,0.15`):
  - 45 % training spread (standard)
  - 40 % back edge: x within +-6.5 m, z -6.5 to -5 m, heading -10 to +30 deg
  - 15 % elsewhere in the box: standard, heading +-25 deg
- **Practice.** 20 % mid-lap practice starts from the back-edge PB lap (`--practice-from back_edge`). They never count as records.
- **Training settings.** Entropy 0.005, learning rate 1e-4 falling to 1e-5, about 4M steps, patience 30.
- **Evaluation** (`--standard-bar 27.015`): 20 deterministic standard-spread starts and 20 back-edge starts, the same 20 at every evaluation (`fixed_starts=1`: each eval truck gets its seed back on every reset, and the respawn teleport is repeated 4 ticks to clear leftover velocity). The exact v4ft files score standard 27.015 s and back edge 26.485 s, bit-identical on three evaluations in a row; that 27.015 is the bar. best/ is saved only when both categories reach 100 % summits, the standard mean is at most the bar (27.015 s), and the mean of the two category means is the lowest so far. The starting model is scored first. In the real run that score (step 0 in `evals.csv`: standard 26.998 s, back edge 26.447 s with 19 of 20 summits, one flip) differs from the separate v4ft evaluation above and did not qualify, so best/ never held v4ft; the cause was not investigated.
- **Records and outputs.** Records, replays (`replays/<category>/`), `records_<category>.csv` and PB updates are kept per category. `evals.csv` has one row per category.
- **Reward clip.** The largest summit step is about 82 raw. Scaled by v4ft's return std (2.36) that is about 35, below CLIP_REWARD 100.

## mountain_p1: the first run on pro_v1 physics

The truck physics changed (docs/physics.md), so p1 trains from scratch, not from a classic
champion. Settings: `--physics pro_v1`, 15M steps, learning rate 3e-4 falling to 3e-5,
entropy 0.01, patience 30, 53 inputs (`--pb-reward-only`), starts 60 % standard and 40 % back
edge (`--start-mix 0.6,0.4,0`), 20 % practice starts from the back-edge PB, the pro route and
time fields, and the same reward (with `fast`). Its PB folders start from v7 best's fastest
laps driven on pro_v1 (`records/pro_v1/`: standard 27.317 s, back edge 26.417 s, both
replay-checked under pro_v1). Evaluation uses the same 20 fixed starts per category. Its
noise was measured first, with v7 best on pro_v1: two evaluations in a row gave
bit-identical times and paths (repeat noise 0). The spread over the 20 starts gives a
standard error of 0.19 s (standard) and 0.11 s (back edge). best/ is saved only when both
categories summit 100 %; there is no standard bar. From scratch, a higher summit rate also
counts as improvement for patience. The classic v7 on pro_v1 scores standard 28.175 s and
back edge 27.483 s, against 26.999 s and 26.423 s on classic.

## Commands

    python/.venv/bin/python python/smoke.py                    # random + scripted episode, term table
    python/.venv/bin/python python/train.py --name test --steps 100000   # foreground test run
    python/start_training.sh <name> [total_steps]              # long run in the background; same command resumes
    python/start_training.sh <name> <steps> --init runs/<old>/best/model.zip --lr 1e-4 3e-5 --ent-coef 0.01 --patience 50
                                                               # fine-tune: old model + VecNormalize; old bests are the bars
    python/.venv/bin/python python/status.py [<name>]          # live status
    python/stop_training.sh <name>                             # saves a checkpoint, then stops
    python/.venv/bin/tensorboard --logdir runs                 # then http://localhost:6006
    python/.venv/bin/python python/watch.py [model.zip]        # default: best/model.zip of the newest run

`--editor` on smoke.py, train.py and watch.py uses the game you run in the editor
instead (start Python first, then open `scenes/mountain_rl.tscn` and press F6).

## Long runs

Benchmark (`bench_rl.py`, random actions, M2 8 GB, editor open):

| processes x trucks | decisions/s | Godot RAM (all processes) | Python RAM |
|---|---|---|---|
| 1 x 4 | 1,500 | not measured | |
| 1 x 8 | 1,720 | not measured | |
| 2 x 4 | 2,710 | not measured | |
| 2 x 8 | 3,130-3,160 | 150 MB | 223 MB |
| 3 x 4 | 3,700 | not measured | |
| 3 x 8 | 4,210-4,490 | 225 MB | 223 MB |

RAM is the physical footprint (`footprint`); the first pass read RSS, which macOS
undercounts, so only the second pass (2 x 8, 3 x 8) has RAM figures.

Default: 3 x 8 (24 trucks). With PPO updates about 3,600 steps/s; with the evaluations
about 2,900. The whole run (training, evaluation game, Godot) takes about 680 MB.
A Godot process waiting for Python uses about 16% of a core.

PPO (`new_model()` in train.py): separate policy and value nets of 256-256; learning
rate 3e-4 falling linearly to 3e-5 over the planned steps; 512 steps per truck per
update (12,288 decisions), minibatches of 2,048, 10 epochs; gamma 0.998 (looks about
500 decisions = 25 s ahead), gae_lambda 0.95; entropy 0.005 (0.001 let the action std collapse to 0.08 in mountain_v1); initial action std 0.6;
target_kl 0.03. VecNormalize normalizes observations and rewards; its statistics are
saved next to every model as `<model>_vecnormalize.pkl` and watch.py loads them.

Every 100,000 steps a separate game (2 x 5 trucks, its own seed) drives 10
deterministic episodes; only the summit rate and summit times count (`evals.csv`,
TensorBoard `eval/*`). The run stops by itself after 20 evaluations (`--patience`) in a row without a
higher summit rate or a best evaluation time at least 0.1 s faster; this patience only
starts counting once an evaluation has reached the summit. It also stops if the run
folder passes 3 GB.

`runs/<name>/`: `train.log` (summary every 5 minutes), `train.pid` while running,
`config.json`, `state.json` (evaluation history, for resuming), `status.json`,
`checkpoints/` (every 10 minutes, newest 5), `best/` (highest evaluation summit rate,
ties go to the faster mean), `evals.csv`, `records.csv`, `replays/`, `tb/`,
`godot_<port>.log`.
