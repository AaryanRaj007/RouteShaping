# Setup

Tested on macOS (Apple M2, 8 GB RAM). Linux and Windows notes are at the end. They follow
the same steps but have not been tested.

Everything lives inside the repository folder: Godot goes in `tools/`, Python packages in
`python/.venv/`. Nothing is installed system-wide.

## 1. Get the code

```sh
git clone https://github.com/AaryanRaj007/RouteShaping.git
cd RouteShaping
```

## 2. Godot 4.6.3 (standard build, not .NET)

Download **Godot 4.6.3-stable, standard** from https://godotengine.org/download/archive/
(the .NET build is not needed). Physics is Jolt, which is built into Godot 4.6.

macOS:

```sh
# after unzipping Godot_v4.6.3-stable_macos.universal.zip into tools/
ln -s Godot.app/Contents/MacOS/Godot tools/godot
tools/godot --version          # 4.6.3.stable.official...
```

The Python launcher and every command in these docs run Godot as `tools/godot`.

## 3. Python 3.11 and the packages

```sh
python3.11 -m venv python/.venv
python/.venv/bin/pip install -r python/requirements.txt
```

`requirements.txt` pins the exact versions the results were made with (godot-rl 0.8.2,
stable-baselines3 2.4.0, torch 2.15.0, gymnasium 1.0.0, numpy 1.26.4, matplotlib 3.11.2).
Training uses the CPU only. If you use [uv](https://docs.astral.sh/uv/), this works as well:
`uv venv --python 3.11 python/.venv && uv pip install --python python/.venv/bin/python -r python/requirements.txt`.

## 4. Import the project once

```sh
tools/godot --headless --path godot --import
```

This builds Godot's cache (`godot/.godot/`, not tracked). Opening the project in the editor
does the same: `tools/godot --path godot -e` (on macOS you can also open `tools/Godot.app`
and import `godot/project.godot`).

## 5. Run the tests

```sh
# truck physics (classic): each prints a table and PASS/FAIL lines
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/regression_test.gd
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/mountain_test.gd
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/lap_test.gd
# the pro_v1 physics against classic
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/pro_physics_test.gd
# reward: path independence, no exploit earns as much as climbing
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd
# start categories, ghosts
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/category_test.gd
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/ghost_test.gd
# real record laps pass the replay checker, forged ones fail
python/.venv/bin/python python/exploit_test.py
```

In `regression_test`, three lines in the left column say FAIL. That column is an old truck
version kept for comparison; the right column is the current truck and passes.

## 6. Play

```sh
tools/godot --path godot res://scenes/mountain.tscn
```

W/S or the arrow keys: throttle and brake/reverse. A/D: steer. Space: brake. R: flip upright.
Backspace: back to the start. H: ghosts. F8: switch between classic and pro_v1 physics.

## 7. Watch the champion drive

```sh
python/.venv/bin/python python/watch.py results/runs/mountain_v7/best/model.zip
```

A game window opens and the AI drives laps; Ctrl+C stops it. `--headless` runs without a
window. `--physics pro_v1` drives the same model on the pro physics.

## 8. Train

Always start with a short test:

```sh
python/.venv/bin/python python/smoke.py                                  # random and scripted episodes, reward table
python/.venv/bin/python python/train.py --name test --steps 100000      # about a minute of real training
```

A long run goes in the background and logs to `runs/<name>/`:

```sh
python/start_training.sh my_run 10000000        # same command resumes
python/.venv/bin/python python/status.py my_run
python/stop_training.sh my_run                  # saves a checkpoint, then stops
python/.venv/bin/tensorboard --logdir runs      # then open http://localhost:6006
```

Default layout: 3 Godot processes x 8 trucks, about 3,000 decisions per second on an M2, about
700 MB of RAM in total. See [RL.md](RL.md) for every option (fine-tuning, PB memory, practice
starts, start categories, pro physics).

## 9. Rebuild the figures and the guide

```sh
python/.venv/bin/python tools/make_diagrams.py          # assets/diagrams/
python/.venv/bin/python tools/make_charts.py            # assets/charts/ from results/
python/.venv/bin/python tools/build_guide.py            # docs/RouteShaping_Guide.pdf
python/.venv/bin/python tools/make_standin_truck.py     # godot/assets/truck/truck_model.glb
```

`make_charts.py extract` re-reads full training runs (`runs/`, `data/`), which are not in
the repository; without it, the charts are drawn from the extracted files in
`results/chart_data/`. `build_guide.py` needs pandoc (https://pandoc.org); its two Python packages, typst and pypdf, are in `requirements.txt`.

## Linux (not tested)

- Godot: `Godot_v4.6.3-stable_linux.x86_64`, renamed to `tools/godot` and made executable
  (`chmod +x tools/godot`).
- Python: same commands. To avoid the large CUDA build of torch, install the CPU build first:
  `python/.venv/bin/pip install torch==2.15.0 --index-url https://download.pytorch.org/whl/cpu`,
  then the requirements.
- Terrain3D's Linux x86_64 library is included. Its Linux arm64 and riscv libraries are not;
  see [THIRD_PARTY.md](../THIRD_PARTY.md).

## Windows (not tested)

- Godot: `Godot_v4.6.3-stable_win64.exe`, renamed to `tools\godot.exe`. Python's launcher
  calls `tools/godot`; Windows adds the `.exe`.
- Python: `py -3.11 -m venv python\.venv`, then `python\.venv\Scripts\pip install -r python\requirements.txt`,
  and use `python\.venv\Scripts\python` instead of `python/.venv/bin/python`.
- `start_training.sh` and `stop_training.sh` are shell scripts. Run them in WSL or Git Bash,
  or run `python/train.py` directly.

## Restoring Terrain3D's mobile and web libraries

Only needed to export to Android, iOS or the web. See
[THIRD_PARTY.md](../THIRD_PARTY.md#terrain3d-libraries-left-out).

## Your own truck model

The repository ships a stand-in truck made of boxes. To use your own model, see
[HOW_TO_MAKE_YOUR_OWN.md](HOW_TO_MAKE_YOUR_OWN.md).
