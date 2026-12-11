# Troubleshooting

Every problem below happened during this project. Each entry gives the symptom, the cause
and the fix.

## Setup and running

**`tools/godot: No such file or directory` (Python or shell).** Godot is not installed in
`tools/`. See [SETUP.md](SETUP.md#2-godot-463-standard-build-not-net). The launcher always
runs `tools/godot`.

**Godot opens the wrong project or shows "Invalid project".** Pass the project folder:
`tools/godot --path godot ...` (the Godot project is `godot/`, not the repository root).

**First run prints import errors or a grey truck.** Run the import once:
`tools/godot --headless --path godot --import`.

**`ERROR: Terrain3D ... Cannot find the active camera` in headless tests.** Harmless:
headless runs have no camera, so Terrain3D stops its own camera tracking. Physics and
collision are unaffected.

**`WARNING: Jolt Physics job system exceeded the maximum number of jobs`.** Seen once in a
heavy test; Jolt waits for a free job and carries on. Results were unchanged.

**"Leaked at exit" / "RID allocations" messages when Godot quits.** Harmless engine
shutdown messages.

**The game runs slowly on a laptop (Retina screen).** The cost is the terrain shader's
per-pixel work, not triangles or physics. The project uses the Mobile renderer and a capped
3D resolution; `godot/tests/render_bench.gd -- --toggles` measures the options.

**Screenshots from a script come out identical (stale).** macOS does not draw a window that
is hidden behind another one. Call `RenderingServer.force_draw(false)` on two physics
frames in a row and read the viewport image on the second.

**The editor shows a parse error in a script that the headless run loads fine.** Usually a
stale message from while the file was being changed. Don't save the file from the editor;
use Project > Reload Current Project. `tools/godot --headless --path godot --check-only -s res://scripts/<file>.gd`
checks the file on disk.

## Training

**Training crashes on shutdown with a null message in `sync.gd`.** Fixed in the plugin copy
here (two lines, see `godot/addons/godot_rl_agents/PATCH.md`).

**VecNormalize crashes on `None` observations.** Terrain3D's `get_height` and `get_normal`
return NaN beyond ±256 m; JSON turns NaN into null. `truck_ai.gd` cleans its observations,
and a truck that leaves the map ends its episode.

**`stop_training.sh` doesn't stop the run.** A job started with `&` from a non-interactive
shell ignores SIGINT. Always start long runs with `start_training.sh`; SIGTERM also saves a
checkpoint.

**The policy parks somewhere and never summits.** The progress reward pays for a place that
isn't on the way (mountain_v1's dead-end ridge). Use drivable distance or the time field,
never straight-line distance, and run `rl_reward_test.gd`.

**Faster summits stop being rewarded more.** `VecNormalize`'s reward clip (default 10)
was cutting the summit bonus. Keep `CLIP_REWARD` (100) above the largest scaled terminal
reward: largest raw step divided by the return spread.

**The action spread collapses (std near 0.08) and learning stalls.** The entropy
coefficient was too low (0.001). Use 0.005-0.01, or `--min-std 0.15`.

**A fine-tune with new inputs collapses to 0 % summits.** When widening `VecNormalize`, keep
the old inputs' statistics at their full count; with a small count they drifted within a
few updates.

**Mid-lap practice starts fail (23 % summits instead of 99 %).** The policy reads the
episode clock (observation 35). Practice starts must set it to lap time + 1.65 s, as on a
normal lap.

**Godot can't find the PB folder or replay lists.** Godot runs from `godot/`, so pass
absolute paths.

**`patience` stops a from-scratch run before it ever summits.** mountain_p1 (pro physics,
from scratch) stopped at 2.9M steps after 30 evaluations without improvement and 0 %
summits. Raise `--patience` for runs that start from zero.

**Training is slow with one truck per Godot process.** Each Jolt world costs about 105 µs
per physics step whatever the number of bodies; an extra truck adds 3-4 µs of physics and
about 45 µs of script. Put 8 trucks in each world (`--agents 8`).

## Replays and the swarm

**A replay does not drive exactly the same again.** Three known causes:
1. Phase-0 respawns: the first action comes from the pose before the teleport. Lap files
   since 2026-12-11 store it in `meta.pre_actions`, and `swarm_verify.py` applies it.
2. Leftover velocity from the episode before (about 1e-5 m/s). The respawn teleport is
   repeated for 4 ticks.
3. Rollovers: when the truck's body touches the ground, Jolt's result depends on the body's
   slot in the world. Laps that stayed on their wheels replay bit-identically.

**A ghost doesn't show.** Ghosts only show on laps of their own start category and physics
version.

**Terrain painted by a script shows black patches.** Terrain3D 1.0.2 renders black where a
control-map pixel has base texture = overlay texture with blend > 0. Set blend to 0.

**Trucks fall through the world far from the centre.** Jolt's `WorldBoundaryShape3D` only
reaches about 1,000 m. Keep the course inside that.
