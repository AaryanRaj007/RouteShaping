# Physics

The truck is a Godot `RigidBody3D` (Jolt physics) with its own wheel model in
`godot/scripts/truck.gd`: four ground casts, a suspension force per wheel, a tire force per
wheel and a drivetrain that spins the wheels. Every number below is in
`godot/scripts/truck_tuning.gd` (defaults) and `godot/scenes/truck_tuning.tres` (classic) or
`godot/scenes/truck_tuning_pro.tres` (pro_v1).

![The physics stack](../assets/diagrams/physics.svg)

## The classic truck (every published result)

**Body.** Mass 4,000 kg, centre of mass 1.2 m above the ground and 0.15 m forward of the
middle, inertia (11,000, 12,500, 5,500) kg m². Air drag:

$$F_\text{drag} = -\tfrac{1}{2}\,\rho\,C_dA\,\lvert v\rvert\,\vec v,\qquad \rho = 1.2\ \text{kg/m}^3,\ C_dA = 3.0\ \text{m}^2$$

The faster the truck goes, the harder the air pushes back, growing with the square of speed.

**Suspension (per wheel).** Ride height 0.877 m, 0.30 m of bump travel, 0.40 m of droop.

$$F_\text{susp} = F_\text{preload} + k\,x + F_\text{damper}(\dot x) + F_\text{stop}(x),\qquad k = 64\,000\ \text{N/m}$$

The spring pushes harder the more it is squeezed ($x$ is compression from ride height);
the preload holds the truck exactly at ride height when it stands still.

The dampers are digressive: 5,600 N s/m on bump; 7,200 N s/m on rebound up to 0.4 m/s and
3,600 N s/m above. In the last 0.10 m a hydraulic bump stop adds

$$F_\text{stop} = 100\,000\ \text{N}\left(\frac{d}{0.10\ \text{m}}\right)^2 + 15\,000\ \text{N s/m}\cdot\dot x$$

where $d$ is how far into the stop the wheel is: a soft cushion that gets very stiff at
the end of the travel. Anti-roll bars: 10,000 N/m front, 7,500 N/m rear,
$F = k_\text{roll}(x_\text{left} - x_\text{right})$, which resists the body leaning in turns.

**Tires.** Radius 0.99 m, width 1.1 m, 180 kg m² of spin inertia each. One combined slip
for drive and cornering (a simplified Pacejka "magic formula"):

$$s_x = \frac{\omega r - v_x}{\max(\lvert v_x\rvert, 1.5)\cdot 0.12},\qquad s_y = \frac{\arctan\!\big(v_y / \max(\lvert v_x\rvert, 1.5)\big)}{9^\circ},\qquad s = \sqrt{s_x^2 + s_y^2}$$

$s_x$ says how much the wheel spins faster or slower than the ground passes under it, and
$s_y$ how much the tire is sliding sideways, each divided by the slip where grip peaks.

$$F = \mu N \sin\!\big(C \arctan(B s)\big),\qquad F_x = F\,\frac{s_x}{s},\quad F_y = -F\,\frac{s_y}{s}$$

$$C = 2 - \frac{2}{\pi}\arcsin(0.75),\qquad B = \tan\!\Big(\frac{\pi}{2C}\Big)$$

Grip rises with slip, peaks at $s = 1$, and falls to 75 % when the tire slides; drive and
cornering share one budget, so a tire that spins can't also steer. $N$ is the wheel load and $\mu$ the
surface grip: dirt 0.739, grass 0.65, rock 1.0, mud 0.45. The tread's lugs add
bite (30 % along, 22 % across, scaled by lug depth and surface softness), which turns the
friction circle into an ellipse. Rolling resistance: dirt 0.03, grass 0.035, rock 0.015, mud 0.15.

**Drivetrain.** Engine torque from 400 N m at idle to 850 N m at 4,000-5,000 rpm, redline
7,000 rpm. Automatic box with three gears (2.48, 1.48, 1.0), reverse 2.08, final drive 23,
88 % efficiency. It shifts up at 6,500 rpm and kicks down below 3,200 rpm at full throttle
(3,500 and 1,800 rpm at part throttle). Three limited-slip differentials, 45 % of the torque
to the front, plus traction control. Wheel torque:

$$T_\text{wheel} = T_\text{engine}(\text{rpm}) \cdot g_\text{gear} \cdot 23 \cdot 0.88 \;/\; \text{(share per wheel)}$$

The engine's torque is multiplied by the gearbox and the axle and split between the wheels.

**Brakes and steering.** Brake torque 12,000 N m front, 4,500 N m rear. Front steer up to
12°, rear counter-steer up to 10° (fading out by 15 m/s), at most 60° per second.

On a flat plane this truck does 0-60 km/h in 2.8 s and tops out at 114 km/h (redline in 3rd).

## Physics versions

The truck (`godot/scripts/truck.gd`) has two physics versions. Every record, ghost, replay,
swarm data file, PB folder and training config stores which one it was driven with. Files
that name none are **classic**. Records and ghosts are kept per version and per start
category, never mixed.

| Version | Tuning file | Used by |
|---|---|---|
| `classic` | `godot/scenes/truck_tuning.tres` | every champion up to mountain_v7, all old records and data |
| `pro_v1` | `godot/scenes/truck_tuning_pro.tres` | mountain_p1 onwards |

`godot/scripts/physics_select.gd` picks the version once per game, from `--physics=classic|pro`
(or `pro_v1`) after `--` on the Godot command line. Every truck loads its tuning there. With
every pro switch off, the code runs the classic path unchanged: the classic test suites give
bit-identical output to the build before pro_v1 (regression, gravity, grip, tread, mountain,
lap and engine tests).

## Switching

| Where | How |
|---|---|
| Human game | `tools/godot --path godot res://scenes/mountain.tscn -- --physics=pro`; in the game, **F8** switches and reloads the scene. The HUD shows `Physics classic` or `Physics pro_v1`. |
| Records and ghosts (game) | `user://mountain_records.json` (classic), `user://mountain_records_pro_v1.json` (pro); the ghosts sit next to each. A ghost of the other version is not shown. |
| Watch an AI | `python/.venv/bin/python python/watch.py runs/mountain_p1/best/model.zip` (reads `physics` from the run's config.json), or add `--physics classic` / `--physics pro_v1` |
| Training | `python/train.py ... --physics pro_v1` (stored in config.json; resumes keep it) |
| Replays | `replay.tscn` reads `physics` from the file and shows it |
| Swarm | `python/swarm_watch.py --physics pro_v1` (data goes to `data/swarm2_pro_v1/` by default); `swarm_verify.py` re-drives each lap under its own version |
| Replay checker | `tests/replay_check.gd -- --physics=pro_v1`: a lap passes only under its own version |
| PB folders | `pb.py init --replay` keeps the lap's version; `pb.py update` checks every lap under the folder's version; the game refuses a PB folder of the other version |
| Route and time fields | `godot/data/mountain_route_field.bin` and `mountain_time_field.bin` (classic); `*_pro_v1.bin` (pro): `tools/route_field.py --physics pro_v1`, `tools/time_field.py --physics pro_v1` |
| Tests | most suites take `-- --physics=pro`; `tests/pro_physics_test.gd` compares classic, pro and each switch alone |
| Exploit test | `python/exploit_test.py --physics pro_v1` (laps in `records/pro_v1/`) |

## pro_v1: what changed and why

Each part has its own switch in the tuning (`pro_*`), so it can be turned on alone.

### 1. Progressive spring (`pro_progressive_spring`): on

$$F = \begin{cases} F_\text{preload} + k\,x + k_\text{prog}\,x^3 & x > 0\ \text{(bump side)} \\ F_\text{preload} + k_\text{droop}\,x & x < 0\ \text{(extension side)} \end{cases}$$

$$k = 40\,000\ \text{N/m (classic 64\,000)},\quad k_\text{prog} = 560\,000\ \text{N/m}^3,\quad k_\text{droop} = 64\,000\ \text{N/m}$$

Soft for small bumps, then the cubic term makes the spring stiffen sharply near the end of
its travel; pulling the wheel down keeps the classic rate.

The gas spring, the helper spring, the digressive dampers and the hydraulic bump stop (last
0.10 m: 100 000 N x (depth/0.10)^2 + 15 000 N s/m) are unchanged. Ride height is unchanged
(0.877 m). The preload still holds the truck at ride height.

At ride height the coil is 37 % softer, so small bumps move the wheel and not the body. At
full compression (0.30 m) the cubic term adds 15 100 N to the linear 12 000 N, and the rate
there is 191 000 N/m: it climbs sharply in the last part of the travel, before the bump stop.

The extension side keeps the classic rate. With the soft rate on both sides, the front
drooped to its 0.40 m limit on steep climbs: the front wheels lost contact, and the steepest
climb from rest fell from 39 to 34 degrees on dirt. The helper spring takes over where the
main coil goes slack, at the same coil force as classic (knee at 0.10 m x 64 000 / k).

### 2. Wheel spin reaction (`pro_wheel_reaction`, `pro_wheel_gyro`): on

The chassis takes the reaction of the spinning wheels: tau = -dL/dt, with L = I*omega*axle for
each wheel (I = 180 kg m^2, which is 0.5*m*r^2 for a 367 kg tire with r = 0.99 m).

$$\vec\tau_\text{reaction} = -I\,\dot\omega\,\hat a,\qquad \vec\tau_\text{gyro} = -I\,\omega\,\frac{d\hat a}{dt}$$

Speeding up or braking a heavy wheel twists the body the other way, and turning a spinning
wheel's axle $\hat a$ (the body yawing, the wheels steering) pushes back like a gyroscope.

The drive force at the contact patch already gives the -Fx*r part; classic lacked -I*alpha.
In the air, braking now pitches the nose down (-75 deg/s after 0.5 s of full brake on spinning
wheels) and throttle pitches it up (+9 deg/s after 0.5 s). Body plus wheels keep their total angular
momentum (0.0 % error in the test). The gyro part is the textbook gyroscopic couple: in a fast
turn it loads the outer wheels (about 7 kN m at 100 km/h and 15 deg/s of yaw), which is why
the full-lock donut is much tighter on pro.

### 3. Tire vertical squish (`pro_tire_squish`): on

$$F_\text{tire} = k_\text{tire}\,x_\text{tire} + c_\text{tire}\,\dot x_\text{tire},\qquad k_\text{tire} = 180\,000\ \text{N/m},\ c_\text{tire} = 20\,000\ \text{N s/m},\ x_\text{tire} \le 0.20\ \text{m}$$

The tire itself is a stiff, well-damped spring between the ground and the hub, so it takes
the first part of every hit.

A massless spring-damper in series between the ground and the hub (a low-pressure tire,
about 10 psi). Each tick a 3-step Newton solve finds the tire deflection where the tire force
equals the shock force plus the anti-roll force. The force slopes are analytic, so the solve
is stable at 60 Hz with any number of trucks. With c_tire 2 000 the tire bounced like a pogo
stick (11 g at 7 m/s, 0.35 m rebound); 20 000 damps it.

### 4. Combined slip: unchanged (already in classic)

Classic already shares one grip budget between drive and cornering: the smooth slip-vector
form s = sqrt(sx^2 + sy^2), F = F(s) (simplified Pacejka sin(C*atan(B*s))), Fx = F*sx/s,
Fy = F*sy/s, with the tread's friction ellipse on top. Surface grip, tread bite and traction
control are untouched.

### 5. Anti-roll bars and rear counter-steer: unchanged

Front 10 000 N/m and rear 7 500 N/m, F = k_roll*(x_left - x_right). Retuning was not
needed: no rollover in any test, and the climb and traverse limits match classic.

### 6. Solid axle kinematics (`pro_solid_axle`): off

The axle tilts with the two wheels (theta = asin((c_left - c_right)/W)) and the wheel
cylinders follow it. On the road test it made things worse: wheels unloaded 55 % of the
frames against 44 % without it, and more roll (6.7 against 6.0 deg; alone on classic 10.2 deg
and 0.300 m compression, near the 0.31 m fender). It stays in the code behind its switch, off.

## Damping and ride frequency (per wheel, sprung mass front 1085 kg, rear 915 kg)

$$f = \frac{1}{2\pi}\sqrt{\frac{k}{m}},\qquad \zeta = \frac{c}{2\sqrt{k\,m}}$$

$f$ is how many times a second the body would bob on its springs; $\zeta$ is how quickly the
dampers stop the bobbing (1 would stop it without overshoot).

| | classic front | classic rear | pro_v1 front | pro_v1 rear |
|---|---|---|---|---|
| ride frequency, coil (Hz) | 1.22 | 1.33 | 0.97 (bump side) | 1.05 (bump side) |
| with the tire in series (Hz) | - | - | 0.87 | 0.95 |
| zeta bump (5 600 N s/m) | 0.34 | 0.37 | 0.42 | 0.46 |
| zeta rebound (7 200 N s/m) | 0.43 | 0.47 | 0.55 | 0.60 |
| zeta rebound above blow-off (3 600 N s/m) | 0.22 | 0.24 | 0.28 | 0.30 |

On the extension side pro_v1 keeps the classic rate, so its rebound numbers there are the
classic ones.

## Changelog

### pro_v1 (2026-12-12)

- Added: physics versions, the selector (`--physics`, F8 in the game, HUD line), and the
  version stored in records, ghosts, replays, swarm data, PB folders and training configs.
- Added: the progressive spring (soft bump side with a cubic rise, classic extension
  side), the wheel spin reaction and gyro torque, and tire squish (`truck_tuning_pro.tres`).
- Added, off: solid axle kinematics.
- Unchanged: combined slip, anti-roll bars, rear counter-steer, engine, gearbox, tires,
  surfaces, lap rules, rewards.
- Fields: `mountain_route_field_pro_v1.bin` is the same as classic, because the climb limits
  are the same. `mountain_time_field_pro_v1.bin` scales the classic traction envelope by
  2.82/2.87 (0-60 km/h) and braking by 18.8/19.8 (60-0 m), until pro records exist to
  calibrate it.
- Why: softer landings and a more physical chassis. The truck now reacts to throttle and
  brake in the air, the tires absorb hits before the shocks do, and the landing g is lower
  at every speed tested.

### classic

Every version before 2026-12-12. Unchanged and still the default.
