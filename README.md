# RouteShaping

![A monster truck at the foot of the mountain](assets/hero.jpg)

**Route-shaped rewards, personal-best memory and swarm data collection for training a PPO
agent to drive a monster truck up a procedural mountain in Godot 4.**

The AI's best lap up the mountain: **25.717 s**. The author's best by hand: 1:09.13.

> The truck in this repository is a stand-in made of boxes (see [NOTICE](NOTICE)). It has
> exactly the same wheel positions as the model the results were made with, so the physics
> and every number below are unchanged.

---

## What is this?

A 4-tonne monster truck, a mountain, and a summit flag. An AI driver gets 53 numbers
about the truck and the ground 20 times a second, and answers with two: throttle/brake
and steering. It learns only by trying, millions of times, with a score (the **reward**)
that says how it is doing.

Getting it to learn **fast** driving, not just any driving, took most of the work:

- a reward that pays for progress along the **fastest route** and can't be cheated by
  driving in circles,
- a **personal-best memory** so the AI races its own best lap like a ghost,
- a **swarm** of 100 trucks running the best driver with small variations, to find faster
  laps and record every decision for later study,
- a checker that replays every record lap and throws out anything that breaks the rules.

Everything runs on a laptop (Apple M2, 8 GB RAM, CPU only).

![The whole pipeline](assets/diagrams/pipeline.svg)

## Results

All times are summit times from the lap timer, in seconds. **The trained models (v1 to v7)
were trained and measured on the `classic` truck physics.** The `pro_v1` physics is
experimental and has no trained result yet.

### The champion

**mountain_v7** (`results/runs/mountain_v7/best/`) is slightly ahead of the previous champion
**mountain_v4ft**. Both drove the same 20 fixed starts per start category; every lap
summited, and repeating an evaluation gives identical times.

| Start category | mountain_v7 mean | mountain_v4ft mean | v7 start by start | Gap (± standard error) |
|---|---|---|---|---|
| standard | **26.999 s** (best 26.317) | 27.015 s (best 26.433) | faster on 12, slower on 6, tied on 2 | 0.016 ± 0.017 s |
| back edge | **26.423 s** (best 25.933) | 26.485 s (best 25.917) | faster on 11, slower on 7, tied on 2 | 0.062 ± 0.040 s |

The standard lead is within one standard error; the back-edge lead is about 1.5. Small,
but v7 is the better driver of the two on these starts.

![Champion check](assets/charts/champion.png)

### Every run

| Run | What changed | Physics | Steps | Final eval summits | Best eval mean | Training record |
|---|---|---|---|---|---|---|
| Human (author) | by hand | classic | | | | 69.133 s (1:09.13) |
| mountain_v1 | progress = straight-line distance + height | classic | 10.0M | **0 %**: parked on a dead-end ridge | none | none |
| mountain_v2 | progress = drivable distance | classic | 6.2M | 100 % | 27.553 s | 26.933 s |
| mountain_v3 | v2 fine-tuned, reward clip fixed | classic | 5.0M | 100 % | 27.552 s | 26.850 s |
| mountain_v4 | progress = time to the flag (time field) | classic | 9.6M | 100 % | 26.850 s | 26.417 s |
| mountain_v4ft | v4 fine-tuned | classic | 5.0M | 100 % | 26.825 s | 26.267 s |
| mountain_v5 | + personal-best memory, practice starts | classic | 5.0M | 100 % | 26.940 s | none |
| mountain_v6 | + crest variants, self-imitation | classic | 5.0M | 100 % | 27.002 s | none |
| mountain_v7 | v4ft fine-tuned over the whole start box, per-category PBs | classic | 4.0M | 100 % (both) | 26.984 s (standard) | 26.083 s standard, **25.717 s** back edge |
| mountain_p1 | from scratch on `pro_v1` physics | pro_v1 | 2.9M (stopped) | **0 %** | none | none |

"Best eval mean" is the lowest evaluation mean with 100 % summits during training: 10
jittered starts per evaluation up to v6, 20 fixed standard starts for v7. The two kinds are
not directly comparable; the champion table above is the like-for-like comparison.
"None" means the run set no new training record (v5 and v6 raced a 26.27 s PB and never
beat it). Source files: `results/runs/<run>/evals.csv` and `records*.csv`.

![Lap times per run](assets/charts/lap_times.png)

### Records (replay-checked laps)

| Category | Time | Who | Files |
|---|---|---|---|
| back edge | 25.717 s | mountain_v7, training | `results/runs/mountain_v7/replays/back_edge/record_649008.json` |
| back edge | 25.917 s | swarm, v4ft driving | `records/back_edge_25.917.json` (+ ghost) |
| standard | 26.017 s | swarm, v4ft driving | `records/standard_26.017_swarm.json` (+ ghost) |
| standard | 26.083 s | mountain_v7, training | `results/runs/mountain_v7/replays/standard/record_638304.json` |
| standard | 26.267 s | mountain_v4ft, training | `records/standard_26.267_training_pb.json` (+ ghost) |

### Pro physics (experimental)

The `pro_v1` truck has a progressive spring, wheel-spin reaction torque and tire squish
([docs/PHYSICS.md](docs/PHYSICS.md)). The classic-trained v7 driving it: standard 28.175 s,
back edge 27.483 s (slower on all 20 starts in both categories). mountain_p1, the first run
trained on pro_v1 from scratch, stopped at 2.9M steps without reaching the summit, so there
is no pro_v1 result yet.

![Classic vs pro physics](assets/charts/classic_vs_pro.png)

## The story

1. **v1 learned to park.** Progress was paid for getting closer to the flag in a straight
   line and climbing. A ridge 195 m from the flag paid 55 % of that after a 22 s drive and
   led nowhere. The AI found it and stayed there for 10 million steps.
   ![Why v1 got stuck](assets/diagrams/why_v1_stuck.svg)
2. **v2 paid for drivable distance** and reached 100 % summits, but stalled at 26.93 s.
   The cause was a hidden cut: the reward normaliser clipped every scaled reward at 10, so
   fast and slow summits looked the same. Raising the clip to 100 and paying 5 per second
   under 30 s fixed it.
3. **v4 paid for time, not distance.** A lap simulation found the fastest line and turned
   it into a map of "seconds left to the flag" from everywhere. v4 beat v2 on all 30 test
   starts.
4. **The prediction said 22.55 s; reality said 27.3 s.** Three crests launch the truck
   into the air for about 1.2 s each (about 2.8 s per lap), grip on the bumpy ground costs
   about 1.4 s, and the start about 0.5 s.
   ![The mountain](assets/diagrams/mountain.svg)
5. **v5 and v6 raced their own best lap** with a PB memory, practice starts mid-lap,
   crest variations and self-imitation. They held 100 % summits but never beat the PB.
6. **The swarm** ran the v4ft champion on 100 trucks with small variations. Its record,
   25.917 s, came from starting at the back-left corner of the start box: a run-up. That
   became its own **start category** ("back edge"), with separate records.
7. **v7** fine-tuned v4ft over the whole start box with a PB per category, and became the
   champion by a small margin. Its back-edge training record is 25.717 s.

## How the AI works

![The brain](assets/diagrams/brain.svg)

- **Inputs (53):** speed and spin, which way is up, each wheel's contact, compression and
  grip, gear and rpm, steering, the flag's direction and distance, the ground's slope and
  grade ahead, the last action, the episode clock, 15 ground rays, and the direction of the
  fastest route. Full table: [docs/BRAIN.md](docs/BRAIN.md).
- **Network:** a policy net and a separate value net, each two layers of 256 units.
- **Outputs:** throttle/brake and steer (plus the value estimate, used in training only).
- **Training:** PPO (Stable-Baselines3) on 3 games x 8 trucks, about 3,000 decisions per
  second.

![The training loop](assets/diagrams/training_loop.svg)

PPO improves the policy with a clipped step:

$$L^\text{CLIP}(\theta) = \mathbb{E}_t\Big[\min\big(\rho_t\hat A_t,\ \operatorname{clip}(\rho_t, 1-0.2, 1+0.2)\,\hat A_t\big)\Big],\qquad \rho_t = \frac{\pi_\theta(a_t\mid s_t)}{\pi_{\theta_\text{old}}(a_t\mid s_t)}$$

Actions that turned out better than expected ($\hat A_t > 0$) become more likely, but each
update may change their probability by at most 20 %.

## The reward system

![The reward system](assets/diagrams/reward.svg)

**Progress is a potential.** Every place has a score from the time field:

$$\Phi(s) = 10\left(1 - \frac{T(s)}{T_0}\right),\qquad r^\text{progress}_t = \Phi(s_t) - \Phi(s_{t-1})$$

$T(s)$ is the predicted time left to the flag from where the truck is, $T_0$ the same from
the start; each step pays only the change, so the score goes from 0 at the start to 10 at
the flag.

Over a whole episode the steps telescope:

$$\sum_{t=1}^{n} r^\text{progress}_t = \Phi(s_n) - \Phi(s_0)$$

Only where you started and where you ended count, so circles, donuts and rocking back and
forth earn exactly nothing.

**The summit pays for speed:**

$$r^\text{summit} = 10 + 20\left(1 - \frac{t_\text{lap}}{180\ \text{s}}\right) + 5\,\max(0,\ 30\ \text{s} - t_\text{lap})$$

Reaching the flag earns 10, plus more the faster the lap was, plus 5 for every second
under 30 s.

**Small costs:** $-0.03$ per second, $-0.05$ per second of wheelspin while not getting
closer, $-0.002\,(\Delta\text{steer})^2$ per decision, and $-10$ for a crash. Every summit
is worth more than every crash, so ending early never pays.

**The reward clip:**

$$\tilde r = \operatorname{clip}\!\Big(\frac{r}{\sigma_\text{return}},\ -100,\ 100\Big)$$

The network sees rewards divided by their usual spread and cut at ±100; the default cut of
10 hid the difference between fast and slow summits in v2.

A test drives scripted cheats (circles, see-saws, the v1 ridge dash) with the real physics
and checks that none earns as much as climbing. Details: [docs/REWARD_DESIGN.md](docs/REWARD_DESIGN.md).

## PB memory and ghosts

![PB memory and the two start categories](assets/diagrams/pb_memory.svg)

The AI can remember its personal-best lap and race it:

$$\Phi^\text{pb}(s, t) = 1.5\cdot\operatorname{clamp}\big(t^\text{PB}(s) - t,\ -2\ \text{s},\ 2\ \text{s}\big)$$

$t^\text{PB}(s)$ is when the best lap passed this spot and $t$ is the lap time now: being
ahead of the PB raises the score, falling behind lowers it, and only the change is paid.
A summit faster than the PB pays 30, the biggest single prize.

In the game, the 5 fastest laps of each start category play back as see-through
**ghosts** (the PB in green). A lap's **start category** is fixed when its timer starts:
**back edge** if the truck waited in the last 2 m of the start box (z ≤ -5 m, a run-up
worth about 0.35 s), **standard** otherwise.

## The swarm and the raw data

![The swarm](assets/diagrams/swarm.svg)

`python/swarm_watch.py` runs the frozen champion on 100 trucks at once. Each respawn gets
its own variety: start spot and heading, action noise, a steering bias or speed cap on each
crest, or a copy of one of the fastest laps' settings. Every episode is saved with every
decision: 53 raw and normalised observations, the actions at each stage, and the truck and
wheel state, 20 rows per second. Every fast lap is replayed by the checker before it
counts. One headless run (3 games x 100 trucks) collected 2,232 episodes in 8 minutes.

![Swarm lap times](assets/charts/swarm_distribution.png)

A sample is in `results/swarm_sample/`; the format is in
[docs/DATA_FORMAT.md](docs/DATA_FORMAT.md) and
[python/swarm_data_readme.md](python/swarm_data_readme.md).

## Physics

![The physics stack](assets/diagrams/physics.svg)

A Godot `RigidBody3D` on Jolt, with its own suspension, tires and drivetrain. The tire
force uses a simplified Pacejka formula with one combined slip:

$$F = \mu N \sin\!\big(C \arctan(B s)\big),\qquad s = \sqrt{s_x^2 + s_y^2}$$

Grip grows with slip $s$ (spin along the tire $s_x$ and slide across it $s_y$, each
relative to where grip peaks), peaks at $s = 1$ and drops to 75 % when sliding; $\mu$ is
the surface grip and $N$ the load on the wheel.

The spring and damper on each wheel:

$$F_\text{susp} = F_\text{preload} + k\,x + c(\dot x)\,\dot x$$

The spring pushes back in proportion to how far the wheel is pushed up ($k$ = 64,000 N/m
on classic) and the damper in proportion to how fast it moves.

Two versions: **classic** (every result here) and **pro_v1** (experimental). Classic stays
bit-identical; every pro_v1 part is behind its own switch. Everything is in
[docs/PHYSICS.md](docs/PHYSICS.md).

## Quick start

Full instructions: [docs/SETUP.md](docs/SETUP.md). On macOS:

```sh
git clone https://github.com/AaryanRaj007/RouteShaping.git && cd RouteShaping
# Godot 4.6.3 standard: unzip Godot.app into tools/, then
ln -s Godot.app/Contents/MacOS/Godot tools/godot
python3.11 -m venv python/.venv && python/.venv/bin/pip install -r python/requirements.txt
tools/godot --headless --path godot --import

tools/godot --path godot res://scenes/mountain.tscn                          # drive it yourself
python/.venv/bin/python python/watch.py results/runs/mountain_v7/best/model.zip   # watch the champion
```

## Repo map

| Path | What |
|---|---|
| `godot/` | The Godot project: scenes, scripts (truck, AI, reward, laps, ghosts, swarm), tests, terrain |
| `godot/scripts/truck.gd` | The truck physics |
| `godot/scripts/rl_reward.gd` | The whole reward |
| `godot/scripts/truck_ai.gd` | Observations, actions, episodes |
| `python/` | Training (`train.py`), watching (`watch.py`), the swarm, PB tools, tests |
| `tools/` | Mountain generator, route and time fields, figure and guide builders, the stand-in truck |
| `results/` | Published results: run configs, evaluations, records, the two champion models, a swarm data sample |
| `records/` | The checked record laps and ghosts |
| `docs/` | Setup, reward design, brain, data format, physics, troubleshooting, glossary, citations, the training log (RL.md) and the PDF guide |
| `assets/` | Diagrams, charts, images |

## Reproduce the results

```sh
# the champion table: each model on the 20 fixed starts per category (classic)
python/.venv/bin/python python/eval_fixed_starts.py results/runs/mountain_v7/best/model.zip
python/.venv/bin/python python/eval_fixed_starts.py results/runs/mountain_v4ft/best/model.zip
# the record laps pass the replay checker
python/.venv/bin/python python/exploit_test.py
# the reward cannot be cheated
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd
# every chart from the published files
python/.venv/bin/python tools/make_charts.py
# train v7 again from v4ft (4M steps, a few hours on an M2): one PB folder per category, then the run
python/.venv/bin/python python/pb.py init --replay $PWD/records/standard_26.267_training_pb.json --category standard --dir $PWD/runs/my_v7/pb_standard
python/.venv/bin/python python/pb.py init --replay $PWD/records/back_edge_25.917.json --category "back edge" --dir $PWD/runs/my_v7/pb_back_edge
python/start_training.sh my_v7 4000000 --init results/runs/mountain_v4ft/best/model.zip --lr 1e-4 1e-5 \
    --ent-coef 0.005 --patience 30 --pb-standard $PWD/runs/my_v7/pb_standard --pb-back-edge $PWD/runs/my_v7/pb_back_edge \
    --pb-reward-only --start-mix 0.45,0.40,0.15 --practice 0.2 --practice-from back_edge --standard-bar 27.015
```

The exact settings of every run are in `results/runs/<run>/config.json`; the full training
log with every command is [docs/RL.md](docs/RL.md). Training is deterministic per seed for
a given machine, but not across machines: a new run will not repeat the published times to
the millisecond.

## Honest limits

**What is shown:**
- The champion comparison uses identical starts and identical repeats; both models summit
  40 of 40.
- Every record lap passes a replay checker that rejects teleports, flying starts, going
  underground, upside-down summits and faked times.
- The reward test shows that the cheats we thought of earn less than climbing.
- The classic physics did not change during the project's later work: the test suites
  give bit-identical output, also with the stand-in truck.

**What is not:**
- **v7's lead over v4ft is small** (0.016 s standard, within one standard error; 0.062 s back
  edge). Different starts could rank them differently.
- **Evaluations before v7** used 10 random starts, so their means are noisy (about 0.15 s)
  and not comparable with v7's.
- **One mountain, one truck.** Nothing here shows the method generalises to other terrain.
- **The time field is optimistic** (22.55 s predicted, 25.7 s best real lap): it ignores
  airtime over crests.
- **Pro physics has no trained result.** mountain_p1 never reached the summit before it
  stopped.
- **The swarm's back-edge record mostly comes from the start position**, not from better
  driving.
- **Replays are bit-exact only while the truck stays on its wheels.** When the body touches
  the ground, Jolt's result depends on the body's slot in the world.
- The original truck model is not included; the stand-in reproduces its physics, not its
  look.

## Guide

[docs/RouteShaping_Guide.pdf](docs/RouteShaping_Guide.pdf) is the whole story in one PDF:
setup, reward, brain, swarm, physics, results and troubleshooting.

## Credits

- [Godot Engine](https://godotengine.org) and Jolt Physics
- [Terrain3D](https://github.com/TokisanGames/Terrain3D) by Cory Petkovsek, Roope Palmroos
  and contributors
- [Godot RL Agents](https://github.com/edbeeching/godot_rl_agents) by Edward Beeching and
  contributors
- [Stable-Baselines3](https://github.com/DLR-RM/stable-baselines3), PyTorch, NumPy, Matplotlib
- Terrain textures from [ambientCG](https://ambientcg.com) (CC0)
- The ideas: PPO, GAE, potential-based reward shaping, Go-Explore, self-imitation learning
  and Pacejka's tire model; see [docs/CITATIONS.md](docs/CITATIONS.md)

Full list with licenses: [THIRD_PARTY.md](THIRD_PARTY.md).

## License

MIT, see [LICENSE](LICENSE). Third-party parts keep their own licenses
([THIRD_PARTY.md](THIRD_PARTY.md)).
