# Make it your own

Three things people usually want to change: the truck's look, the mountain, and the reward.

## 1. Use your own truck model

The repository ships a stand-in truck made of boxes and cylinders
(`godot/assets/truck/truck_model.glb`, built by `tools/make_standin_truck.py`).

![The stand-in truck](../assets/standin_truck.png)

The original model used during development is not included (see
[THIRD_PARTY.md](../THIRD_PARTY.md)). You can use any glTF/GLB model with four separate
wheels.

### What the game needs from the model

`godot/scripts/truck.gd` looks these nodes up by name, anywhere inside the model:

| Node name | Type | Used for |
|---|---|---|
| `wheel_FL`, `wheel_FR`, `wheel_BL`, `wheel_BR` | any node, the wheel's centre, with the tire as its child | **Physics**: their positions set the suspension mounts, the centre of mass and the load on each wheel. In the game the wheel is moved and spun by the script |
| `bone_steering_L`, `bone_steering_R` | any node (optional) | the front steering knuckles; turned with the front wheels |
| `skinned_mesh_details_*` (a mesh whose name starts with this) | MeshInstance3D (optional) | the axles: the script splits it into a front axle (z > 1.2 m) and a rear axle (z < -1.2 m) that follow the wheels |
| `lights_position_front_and_back_glows_*` | MeshInstance3D (optional) | only for the original model: two-triangle "light beam" cards in it are removed |

The model's frame: metres, y up, the truck's front towards **+z**, left wheels at **+x**.
The `Model` node in `godot/scenes/truck.tscn` sits 0.8 m below the body's origin.

### Keep the physics the same

The wheel positions are part of the physics. With the stand-in, they are (in the model's
frame): front (±1.337, 0.915, 1.76) m and back (±1.47, 0.915, -1.76) m. If your wheels sit
elsewhere, the truck drives differently, the trained models won't match their published
times, and you are no longer on the `classic` physics. Two ways to keep it exact:

- **Easiest:** keep the stand-in's wheel nodes. Open `truck.tscn`, add your model as a child of
  `Model`, hide the stand-in's meshes, and line your model up with the stand-in's wheels.
- **Replace the file:** export your model so that its wheel nodes land at the positions
  above, save it as `godot/assets/truck/truck_model.glb`, and run
  `tools/godot --headless --path godot --import`. Then check the physics is unchanged:

```sh
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/regression_test.gd > after.txt
```

and compare `after.txt` with the same command's output on the stand-in. They must be
identical apart from engine messages. Wheel positions that are equal only to 4 decimals are
**not** enough: Jolt is chaotic, and a 1e-7 m difference changes lap times. That's why
`make_standin_truck.py` copies the original node transforms digit for digit, in the same
parent chain.

If you change the wheel positions on purpose, also check the collision boxes in
`truck.tscn`, the tire radius and width (`wheel_radius`, `wheel_width` in
`godot/scripts/truck_tuning.gd`), and re-run `godot/tests/tire_clearance.py`, which
measures how far the body reaches into the tires at full compression and steer (it
reads the GLB and needs separate wheel meshes).

### Credit

If your model has a license that needs credit (for example CC BY), add it to
`THIRD_PARTY.md` and to the in-game credits if you publish the game.

## 2. Change the mountain

The mountain is a Terrain3D terrain in `godot/terrain_data/mountain/`, built from a seed by
`tools/gen_mountain.py` (its second half, `godot/tools/import_mountain.gd`, imports the
heights and paint and writes `godot/scenes/mountain.tscn`).

1. Change it: `python/.venv/bin/python tools/gen_mountain.py --seed 3 --force` builds a new
   mountain and **replaces** the current terrain data and `mountain.tscn` (back them up
   first), or sculpt in the Godot editor (open `godot/scenes/mountain.tscn`, select the
   Terrain3D node, use its tools, save).
2. Check that it can be driven: `python/.venv/bin/python tools/check_mountain.py`.
3. Rebuild the fields the reward and the observations use:

```sh
python/.venv/bin/python tools/route_field.py           # drivable distance, the "stalled" check
python/.venv/bin/python tools/time_field.py            # time to the flag, the progress reward
python/.venv/bin/python tools/route_field.py --physics pro_v1
python/.venv/bin/python tools/time_field.py --physics pro_v1
```

4. Run the reward test: `tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd`.
5. Train from scratch: old models and records don't carry over to a new mountain.

The crest positions used by the swarm's variety (`CRESTS` in `godot/scripts/swarm_ai.gd`)
and the practice starts are measured along the time-field line, so update them too.

## 3. Change the reward

Everything is in `godot/scripts/rl_reward.gd`, in the `W` table. Rules that kept this
project honest:

- Pay for progress only as a **potential** (the change of a score of the place), never as a
  per-frame bonus for speed or for being somewhere. Otherwise circling or rocking pays.
- Keep **every summit worth more than every crash**, and the crash penalty bigger than the
  worst time cost, so ending early never pays.
- After any change, check that the largest scaled step stays below the clip
  (`CLIP_REWARD` in `python/train.py`): largest raw step divided by the return spread
  (`status.py` and `checkpoints/*_vecnormalize.pkl` show it).
- Run `rl_reward_test.gd` and `python/exploit_test.py`, and add a scripted driver for any new
  trick you're worried about.

See [REWARD_DESIGN.md](REWARD_DESIGN.md) for every formula and the mistakes that led to it.

## 4. Change the truck's physics

Add a new switch next to `pro_v1` (see [PHYSICS.md](PHYSICS.md)): a new tuning file, every
new part behind its own `pro_*` flag, and the classic suites still bit-identical with every
flag off. Store the version in everything you record, and never compare times across
versions.
