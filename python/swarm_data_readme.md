# Swarm data

Written by `python/swarm_watch.py`.

- **The driver.** The frozen v4ft champion, `runs/mountain_v4ft/best/model.zip`, with its VecNormalize. It is never trained.
- **The variety.** Each respawn gets its own variety (`godot/scripts/swarm_ai.gd`).
- **Rules and physics.** Every truck starts in the normal spawn box under the normal lap rules, with the game's physics unchanged.
- **Append only.** Nothing is ever rounded, smoothed, resampled or fixed. Problems are recorded, not hidden.

## Record categories (from 2026-12-12)

Every lap belongs to one of two record categories (`godot/scripts/lap_manager.gd`):

- **back edge**: while waiting in the spawn area, the truck was at box z <= -5 m (the last 2 m of the box). It gets a run-up worth about 0.35 s.
- **standard**: every other start. No lap falls in neither category.

Records, PBs and "beat the PB" are kept per category.

- **New runs.** `python/swarm_watch.py` writes to `data/swarm2/`. The category is stored in the lap file's `meta.category`, `all_laps.csv` (column `category`), `laps.jsonl` and `data.txt`. Record replays are named `record_<category>_<n>_<time>.json` and carry `"category"`.
- **Laps from before.** `data/swarm/` is left exactly as it was. Its laps get their category on the fly from the start position (`swarm_watch.category_of`): every swarm truck starts at rest, so a start at z <= -5 m is a back-edge lap.
- **Window.** The board lists both records; the red truck is the faster of the two. Copying picks a category at random (50/50), then one of that category's 5 fastest laps.
- **Training PB.** mountain_v4ft's 26.267 s (a standard start) is listed as its own entry, apart from the swarm records.
- **Summaries.** `python/swarm_data.py --dir data/swarm` gives the per-category records of the laps from before. On 2026-12-12 these were back edge 25.917 s (387 laps) and standard 26.017 s (409 laps).
- **Checked copies.** `records/` (see its README) holds checked copies of the record laps, one per category.
- **Physics version** (`docs/physics.md`). `swarm_watch.py --physics pro_v1` drives the pro_v1 truck and writes to `data/swarm2_pro_v1/` by default, never into a classic folder. The version is in each lap file's `meta.physics`, each lap's `laps.jsonl` entry and every replay file. Files with no `physics` are classic. `swarm_verify.py` drives each lap again under its own version. PBs and records are kept per version and per category.

## Files

| File | What |
|---|---|
| `data.txt` | One entry per legit fast lap, in plain text: lap time, date and time, run, game, truck, settings, whether it beat the PB at that moment, and its file. Append only. |
| `laps.jsonl` | The same entries as JSON, one per line. |
| `best_laps/*.npz` | Full data of the legit fast laps. **Legit** means: started in the normal spawn box, upright at the summit, passed by the replay checker (`godot/tests/replay_check.gd`), no game flags, and every data check passed. **Fast** means: faster than `--save-below` (default 27.0 s). |
| `all_laps/*.npz` | Full data of every other episode, labelled with its outcome. See the outcome list below. |
| `all_laps.csv` | One line per episode, whichever folder its file is in: outcome, times, seeds, settings, start, row count, data problems, file. |
| `exploits.txt`, `exploits/` | Possible exploits, with the replay of each. Their full data is in `all_laps/`, never in `best_laps/`. |
| `deleted.txt` | Lap files deleted because the folder reached its size cap (`--data-cap-mb`). The entries in the text files and the csv stay. |
| `runs/<date_time>/` | One run: `stats.csv` (speed, RAM and CPU each minute), records (replay and ghost files), the game logs. |

File names are `<lap time, or outcome>_<run>_g<game>_t<truck>_e<episode>.npz`.

The outcomes in `all_laps/` are:

- `summit, not checked (slower than X s)`
- `flip`
- `fall` (fell off the map)
- `stall` (no progress for 30 s)
- `time limit`
- `possible exploit (...)`: flagged in the game, rejected by the replay checker, or a summit by a route much shorter than the drivable one
- `legit summit, but its data failed a check`
- `summit, replay check did not run`

## One lap file

A lap file is a `.npz`: `numpy.load(path)`. It has one row per decision, at 20 decisions per second. The rows run from the moment the respawn settled (in the spawn box, before the lap timer starts) to the last decision before the episode ended. Index `[i]` of every array is the same decision.

| Array | Type, shape | What |
|---|---|---|
| `decision` | int64 (n) | Index of the observation for this truck in its game. It counts every decision, so consecutive rows differ by exactly 1. |
| `python_step` | int64 (n) | Step of the vectorized env in this run. |
| `obs_raw` | float64 (n,53) | The 53 observations as the game sent them (JSON, parsed as float64), before VecNormalize. |
| `obs_norm` | float32 (n,53) | The same after the frozen VecNormalize (clipped at ±10). This is exactly what the policy network got. |
| `action_policy` | float32 (n,2) | Throttle and steer as the policy output them: the deterministic mean, before clipping. |
| `action_sent` | float32 (n,2) | Clipped to -1..1 and sent to the game. This is what the champion "did". |
| `action_received` | float32 (n,2) | As the game received them. It must equal `action_sent`; a mismatch is reported as misaligned data. |
| `action_noisy` | float32 (n,2) | After the variety (noise, crest steering bias, crest speed cap), before clamping. |
| `action_applied` | float32 (n,2) | Clamped to -1..1 and given to the truck. |
| `lap_time` | float32 (n) | s. The lap timer when the observation was taken; 0 before the lap starts. |
| `running` | bool (n) | The lap timer is running. |
| `pos` | float32 (n,3) | m, world (x, y up, z). |
| `quat` | float32 (n,4) | Rotation x, y, z, w, world. |
| `vel` | float32 (n,3) | m/s, world. |
| `angvel` | float32 (n,3) | rad/s, world. |
| `speed` | float32 (n) | m/s. |
| `forward_speed` | float32 (n) | m/s along the truck's nose. |
| `gear` | int8 (n) | -1 is reverse; 1 to 3. |
| `rpm` | float32 (n) | Engine speed, 1/min. |
| `airborne` | bool (n) | No wheel is on the ground. |
| `wheel_contact` | bool (n,4) | Wheel on the ground. |
| `wheel_load` | float32 (n,4) | N, suspension force. |
| `wheel_slip_ratio` | float32 (n,4) | Longitudinal slip. |
| `wheel_slip_angle` | float32 (n,4) | rad. |
| `wheel_surface` | int8 (n,4) | 0 dirt, 1 grass, 2 rock, 3 mud; -1 is in the air. |
| `wheel_omega` | float32 (n,4) | rad/s. |
| `wheel_compression` | float32 (n,4) | m above ride height (+ is compressed). |
| `wheel_grip_used` | float32 (n,4) | Tire force divided by what the tire could give, 0..1. |
| `replay` | float32 (m,7) | Summits only: x, y, z, qx, qy, qz, qw at 10 Hz. This is what the replay checker read. |
| `meta` | JSON string | `json.loads(str(f["meta"]))`. See the next section. |

The wheel order is FL, FR, BL, BR (front left, front right, back left, back right). The state in a row is taken when its observation was taken, so it is the state the action answered.

### meta

- **Outcome and times:** `outcome`, `end` (the game's reason), `lap_time` (s; null if not a summit), `episode_seconds`, `route_length_m`, `max_speed_ms`, `wall_clock`.
- **Identity and start:** `run`, `game`, `truck`, `episode`, `start` (x_m and z_m in the spawn box frame, where z < 0 is the back of the box; heading_deg relative to the spawn heading).
- **Repeatability:** `env_seed`, `episode_seed`, `phase`.
  - `episode_seed` seeds everything random in the episode: the spawn jitter and the action noise.
  - `phase` is the physics tick of the respawn within the 3-tick action cycle.
  - With `settings`, these let `python/swarm_verify.py` drive the lap again.
- **Variety:** `settings`.
  - `kind` is `control` (no variety), `random` or `copy`.
  - `start` is [x, z] in m in the spawn box; `yaw` is in degrees.
  - `noise` is [throttle sd, steer sd, smooth time constant in s; 0 means white noise].
  - `crests` has one entry each for crests 1, 2 and 3 and the wall: [steer bias, speed cap in km/h; 0 means none].
- **Checks:** `flags`, `problems` (data checks; an empty list means clean), `notes`, `replayable`, `replay_check` (the replay checker's result; null if not checked), `beat_pb`, `pb_before`, `decisions`.
- **Model and game:**
  - `model` and `model_sha256`; `vecnormalize` and `vecnormalize_sha256`.
  - `game_files_sha256`: one hash over the driving scripts, scenes and terrain data listed in `game_files`.
  - `git_commit`, `godot`, `torch`, `numpy`.
  - `action_repeat`, `decision_dt_s`, `inference_block`, `torch_threads`.
- **Descriptions:** `arrays` (this table, short form) and `godot_row_columns` (names and units).

## The 53 observations (`obs_raw` columns)

| Index | What (in the truck's frame unless noted) |
|---|---|
| 0-3 | Velocity x, y, z and its length, each divided by 25 m/s. |
| 4-6 | Angular velocity divided by 4 rad/s. |
| 7-9 | The world's up direction. |
| 10-13 | Wheel on the ground (FL, FR, BL, BR). |
| 14-17 | Wheel compression divided by 0.4 m. |
| 18-21 | Grip of the surface under each wheel (0 in the air). |
| 22 | gear / 3. |
| 23 | rpm, from idle (0) to redline (1). |
| 24 | Front steer angle divided by its maximum. |
| 25-27 | Direction to the flag. |
| 28 | Distance to the flag divided by 600 m. |
| 29-30 | Ground normal x, z. |
| 31-32 | Ground grade 8 m and 20 m ahead (-1 means past the edge). |
| 33-34 | The previous action as applied (throttle, steer). |
| 35 | Episode time divided by 180 s. |
| 36-43 | 8 ground rays, 5° down, spread ±70°: hit distance divided by the ray length (1 means no hit). |
| 44-50 | 7 ground rays, 25° down, spread ±45°. |
| 51-52 | Direction of the fastest route (x, z). |

Values are clamped to -1..1 in the game.

## Checks

These checks run when a lap is saved; `python/swarm_verify.py` runs them again.

- **No NaN** in any array.
- **`decision` consecutive:** no gaps and no repeats.
- **Lap timer step:** the timer moves exactly 0.05 s per decision while it runs.
- **Row count:** for summits, the decisions during the lap equal the lap time × 20 (±1.5). For other episodes, the rows equal the episode length × 20 (±2.5).
- **Actions match:** `action_received` equals `action_sent` (Python and the game agree on every row).

Each truck's first episode after a game starts has one decision taken during the startup handshake, before Python's first observation. That row is not stored. `meta.notes` says so, and `meta.replayable` is false. The lap itself is complete, because that decision is in the spawn box before the lap timer starts. But it cannot be driven again exactly, so `swarm_verify.py` leaves these laps out of its sample.

## Driving a lap again (how exact it is)

`swarm_verify.py` respawns a truck with the lap's seed, settings and phase, and compares the new run with the file. `--lap FILE --repeat N` drives one lap N times.

- **Respawn:** at each respawn the swarm repeats the same teleport for 4 more physics ticks while the truck sits in the spawn box. The lap timer is not running then. This clears a tiny leftover velocity (about 1e-5 m/s) from the episode before.
- **Truck 1 in runs up to 20261211_220928:** that truck was the scene's own truck. It was set up before the others and did not drive bit-identically to them from the same start.
  - Of the laps it recorded (`_t001_` in the file name), 15 of 15 tested did not replay exactly.
  - Since 2026-12-11 22:28, every swarm truck is a fresh truck.tscn instance, and laps recorded on truck 1 replay bit-identically (3 of 3 tested).
  - The physics settings were the same on all trucks, so its laps are real. They just cannot be driven again exactly.
- **Record 25.917 s:** driven again 20 times; 20 of 20 bit-identical.
- **Pre-start actions** (`meta.pre_actions`, base64 of float64 pairs [throttle, steer], since 2026-12-11 23:50):
  - When a respawn falls on a decision tick, the game sends Python the old pose (the teleport is not done yet). The action computed from it drives the first ticks, before decision 0.
  - These actions are stored, and `swarm_verify.py` applies them. Older files lack them, so their phase-0 laps can drift from the start.
- **60 random laps with pre-start actions:** 38 bit-identical; 20 with the same path, but `obs_raw` columns 24 and 34 differ by at most 1e-15; 2 MISMATCH.
  - Both mismatches are rollovers. They diverge only once the truck is upside down with no wheel on the ground, so the cab is touching the terrain.
  - Driving one such lap on 10 trucks of the same world gives several outcomes. Trucks in some slots agree with each other exactly.
  - So when the truck's body touches the ground, Jolt's result depends on which body it is in the world, not only on the truck's own state. That is an engine property, and the physics stay unchanged.
  - It only matters while the body (cab, roof, bump stops) touches the ground. All checked laps that stayed on their wheels replayed exactly.
