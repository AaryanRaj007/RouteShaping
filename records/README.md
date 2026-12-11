# Records by category

Two record categories (godot/scripts/lap_manager.gd), decided by where the truck waited in the spawn area before the lap timer started:

- **back edge**: the truck was in the last 2 m of the spawn area (box z <= -5 m), which gives a run-up worth about 0.35 s.
- **standard**: every other start.

| Category | Time | Files | Source |
|---|---|---|---|
| back edge | 25.917 s | back_edge_25.917.json, back_edge_25.917_ghost.json | swarm 2026-12-11 (v4ft driving), replay-checked |
| standard (training PB) | 26.267 s | standard_26.267_training_pb.json, standard_26.267_training_pb_ghost.json | mountain_v4ft training record, step 4158648 |
| standard (swarm) | 26.017 s | standard_26.017_swarm.json, standard_26.017_swarm_ghost.json | swarm 2026-12-11 (v4ft driving), driven again 3 times with identical results; it started at z -4.86 m, 0.14 m from the back-edge line |

The 26.267 s training PB stays listed as its own entry, as decided on 2026-12-12.

- **Watch a lap:** `tools/godot --path godot res://scenes/replay.tscn -- --replay=$PWD/records/back_edge_25.917.json`
- **Race a ghost:** `tools/godot --path godot res://scenes/mountain.tscn -- --ghosts=$PWD/records/back_edge_25.917_ghost.json`. A ghost only shows on laps of its own category.

## pro_v1 (`records/pro_v1/`)

Laps driven on the pro_v1 truck physics (docs/physics.md). They are kept apart from the classic
laps above and are never compared with them. The first two laps are runs/mountain_v7/best
driven on pro_v1 from the 20 fixed evaluation starts, the fastest of each category: standard
27.317 s and back edge 26.417 s. Both pass `tests/replay_check.gd -- --physics=pro_v1`, and
both seed the PB folders of mountain_p1.
