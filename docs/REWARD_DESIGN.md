# Reward design

The whole reward is in one file, `godot/scripts/rl_reward.gd`. Nothing else in the project
adds reward. The reward only exists to help learning: training and records judge the real
goal, the **summit time** from the lap timer, and nothing else.

![The reward system](../assets/diagrams/reward.svg)

## The terms

| Term | Weight | Paid |
|---|---|---|
| `progress_time` | 10 | every frame, as a potential (below) |
| `time` | -0.03 | per second of episode |
| `summit` | 10 | once, on reaching the flag upright |
| `summit_speed` | 20 | once, times (1 - summit time / 180 s) |
| `fast` | 5 | once, per second of summit time under 30 s |
| `crash` | -10 | once: on the side or roof for 3 s, fell off, left the map, or reached the flag not upright |
| `spin` | -0.05 | per second of full wheelspin while not getting closer |
| `steer_jerk` | -0.002 | per decision, times (change of steer)² |
| `pb_gap` | 1.5 | every frame, as a potential against the personal best (mountain_v5 on) |
| `pb_beat` | 30 | once, a summit faster than the personal best |

### Progress: a potential, so tricks earn nothing

$$\Phi(s) = 10\left(1 - \frac{T(s)}{T_0}\right),\qquad r^\text{progress}_t = \Phi(s_t) - \Phi(s_{t-1})$$

$T(s)$ is the predicted time to the flag from where the truck is now, and $T_0$ the same
from the spawn; $\Phi$ goes from 0 at the start to 10 at the flag, and each frame pays only
the change.

Summed over an episode, every intermediate term cancels:

$$\sum_{t=1}^{n} \big(\Phi(s_t) - \Phi(s_{t-1})\big) = \Phi(s_n) - \Phi(s_0)$$

So the progress an episode earns depends only on where it started and where it ended.
Driving in circles, doing donuts or rocking back and forth earns exactly zero. This is
potential-based reward shaping (Ng, Harada and Russell 1999, see [CITATIONS.md](CITATIONS.md)),
here with a discount of 1 inside the shaping term.

$T(s)$ comes from the **time field** (`tools/time_field.py`): a point-mass lap simulation
along the fastest line found, using the traction the real record laps reached at each
speed. On the line the field holds the simulated time left; elsewhere, the time to drive
back onto the line (1.3x the effective speed of each move). Ground the truck can't keep
driving on is filled so that nosing up a wall never pays.

### The summit and how fast

$$r^\text{summit} = 10 + 20\left(1 - \frac{t_\text{lap}}{180}\right) + 5\,\max(0,\ 30 - t_\text{lap})$$

Reaching the flag pays 10, plus more the faster it was; under 30 s each second saved is
worth 5 more.

### Time, spin, steering

$$r^\text{time} = -0.03\,\Delta t,\qquad r^\text{spin} = -0.05\,\operatorname{clamp}\!\Big(\frac{v_\text{spin}}{5\ \text{m/s}}, 0, 1\Big)\Delta t\ \ \text{(only when not getting closer)},\qquad r^\text{steer} = -0.002\,(\Delta a_\text{steer})^2$$

Every second costs a little; spinning the wheels without getting closer costs more;
jerking the steering from one side to the other costs a little each decision.

### Racing the personal best (mountain_v5 on)

$$\Phi^\text{pb}(s, t) = 1.5\cdot\operatorname{clamp}\big(t^\text{PB}(s) - t,\ -2\ \text{s},\ +2\ \text{s}\big)$$

$t^\text{PB}(s)$ is when the personal-best lap was at this spot and $t$ the lap time now;
being ahead of the PB raises the potential, falling behind lowers it, and the clamp keeps
any summit worth more than any crash. Because the lap time only grows, waiting, circling or
backing up can only lower it. A summit faster than the PB pays `pb_beat` = 30, the largest
single prize.

## Why the numbers are safe

- **Every summit beats every crash.** The slowest possible summit (180 s) earns
  $10 + 0 + 0 - 0.03\cdot180 + 10 = 14.6$ (summit plus full progress minus the time cost);
  the best crash earns at most 0, because the crash penalty (-10) is larger than the
  worst time cost (5.4). With the PB terms at their worst, this still holds; the reward test
  checks it.
- **Ending early never pays.** Crashing costs more than any time it could save.
- **Records come from the lap timer**, never from the reward.

## The exploit test

```sh
tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd
python/.venv/bin/python python/exploit_test.py
```

`rl_reward_test.gd` drives scripted drivers with the real physics and checks:
- path independence (loops, circles, see-saws net zero progress),
- that the route climb, the field's own route and a straight-up climb all reach the summit,
- that mountain_v1's dead-end ridge dash earns less than a real route,
- that no exploit earns as much as climbing,
- that every summit beats every crash, with the PB gap at its worst.

`exploit_test.py` checks the replay checker: the real record laps pass; forged category,
teleport, flying start, underground, upside-down summit and faked time all fail.

## Mistakes that shaped this design

![Why v1 got stuck](../assets/diagrams/why_v1_stuck.svg)

1. **mountain_v1: straight-line distance + height.** Progress was paid for getting closer
   to the flag in a straight line and higher (5 + 5). The policy found a dead-end ridge
   (x -88, z -12, 195 m from the flag) that paid 55 % of the way after a 22 s drive, and
   parked there for 10M steps: 0 % summits. Fix: drivable distance (`tools/route_field.py`).
2. **mountain_v2/v3: drivable distance.** Its shortest way is a steep 460 m corridor that
   the time model rates about 2 s slower than the 513 m line the truck found itself. Fix:
   the time field (mountain_v4 on).
3. **The reward clip bug.** Stable-Baselines3's `VecNormalize` divides rewards by the
   running spread of returns and clips them, by default at 10. With a return spread of 2.2,
   the summit step (about 27 raw, about 12 scaled) was cut to 10, so a 26 s summit and a 28 s
   summit looked the same, and mountain_v2 stopped improving at 26.93 s. Fix: the clip is
   now 100 (`CLIP_REWARD` in `python/train.py`), and `fast` pays 5 per second under 30 s.
   Check the scaled terminal reward against the clip whenever reward sizes change.

$$\tilde r = \operatorname{clip}\!\Big(\frac{r}{\sigma_\text{return}},\ -c,\ c\Big),\qquad c = 100\ \text{(was 10)}$$

The reward the network learns from is the raw reward divided by how much the returns
usually vary, then cut at $\pm c$; with $c = 10$ the cut hid the difference between fast
and slow summits.
