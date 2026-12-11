# Contributing

Thanks for wanting to help. This is a small research project, so the rules are simple.

## Before you start

- Read [docs/SETUP.md](docs/SETUP.md) and get the tests running.
- For anything bigger than a small fix, open an issue first and describe what you want to
  change and why.

## Rules that keep the results honest

1. **Classic physics stays bit-identical.** Every published number was measured on the
   `classic` physics. A change to `godot/scripts/truck.gd` or `truck_tuning.tres` must leave
   the classic test suites with exactly the same output (see "Tests" below). New physics
   ideas go behind their own switch, like `pro_v1` (docs/PHYSICS.md).
2. **Never invent a number.** Charts come from files (`tools/make_charts.py`). Docs quote
   measured results with the file they came from.
3. **Reward changes need the exploit test.** If you change `godot/scripts/rl_reward.gd`, run
   `godot/tests/rl_reward_test.gd` and `python/exploit_test.py`, and explain in the pull
   request why no exploit earns as much as climbing.
4. **Records must pass the replay checker** (`godot/tests/replay_check.gd`).

## Tests

```sh
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/regression_test.gd
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd
python/.venv/bin/python python/exploit_test.py
```

The full list is in [docs/SETUP.md](docs/SETUP.md#5-run-the-tests).

## Style

- GDScript: typed variables, tabs, the style of the existing scripts.
- Python: standard library and the pinned packages only; no new dependency without a reason.
- Docs: plain words, short sentences, units on every number.

## Pull requests

- One topic per pull request.
- Say what you tested and paste the test output.
- Don't commit `runs/`, `data/`, models over a few MB, logs, or anything with a personal path
  in it.

By contributing you agree that your contribution is licensed under the MIT license of this
repository.
