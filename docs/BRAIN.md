# The brain

The driver is a PPO policy from Stable-Baselines3 (`python/train.py`, `new_model()`).
Godot RL Agents connects it to the game: every 3 physics frames (20 times a second) each
truck sends 53 numbers, and the policy answers with 2.

![The brain](../assets/diagrams/brain.svg)

## The network

| Part | Size |
|---|---|
| Inputs | 53 observations, normalised by `VecNormalize` |
| Policy network | 53 → 256 → 256 → 2 (tanh activations, Stable-Baselines3's default) |
| Value network | 53 → 256 → 256 → 1 (separate weights) |
| Action noise | a learned standard deviation per output, starting at exp(-0.5) ≈ 0.61 |
| Outputs | throttle/brake and steer, each clipped to -1..1 |

The policy outputs the mean of a Gaussian for each action; training samples around it,
and evaluation, `watch.py` and the swarm use the mean itself (deterministic).

## Normalisation

$$\tilde o_i = \operatorname{clip}\!\left(\frac{o_i - \mu_i}{\sqrt{\sigma_i^2 + 10^{-8}}},\ -10,\ 10\right)$$

Each input is shifted and scaled by the running mean and variance seen in training, so all
53 inputs have about the same size for the network.

The statistics are saved next to every model as `<model>_vecnormalize.pkl`; `watch.py`
loads them. Rewards are scaled by the running spread of returns and clipped at ±100 (see
[REWARD_DESIGN.md](REWARD_DESIGN.md#mistakes-that-shaped-this-design)).

## The 53 inputs

All in the truck's own frame unless noted; every value is clamped to -1..1 in the game
(`godot/scripts/truck_ai.gd`).

| Index | What |
|---|---|
| 0-3 | Velocity x, y, z and its length, each divided by 25 m/s |
| 4-6 | Angular velocity divided by 4 rad/s |
| 7-9 | The world's up direction (which way is up, seen from the truck) |
| 10-13 | Wheel on the ground (FL, FR, BL, BR) |
| 14-17 | Wheel compression divided by 0.4 m |
| 18-21 | Grip of the surface under each wheel (0 in the air) |
| 22 | Gear / 3 |
| 23 | Engine rpm, from idle (0) to redline (1) |
| 24 | Front steer angle divided by its maximum |
| 25-27 | Direction to the flag |
| 28 | Distance to the flag divided by 600 m |
| 29-30 | Ground normal x, z |
| 31-32 | Ground grade 8 m and 20 m ahead (-1 means past an edge) |
| 33-34 | The previous action as applied (throttle, steer) |
| 35 | Episode time divided by 180 s |
| 36-43 | 8 ground rays, 5° down, spread ±70°: hit distance / ray length (1 = no hit) |
| 44-50 | 7 ground rays, 25° down, spread ±45° |
| 51-52 | Direction of the fastest route from the time field (x, z) |

mountain_v5 and v6 added 6 more (53-58) for the personal-best memory: the direction to
where the PB lap was at this lap time (x, y, z), that distance / 50 m, the PB's speed there
/ 25 m/s, and the time gap to the PB / 5 s. The champions (v4ft, v7) use the 53 above.

## Training settings

| Setting | Value |
|---|---|
| Trucks | 3 Godot processes x 8 trucks = 24 |
| Steps per update | 512 per truck (12,288 decisions) |
| Minibatch, epochs | 2,048, 10 |
| Discount γ | 0.998 (looks about 500 decisions = 25 s ahead) |
| GAE λ | 0.95 |
| Clip range | 0.2 |
| Target KL | 0.03 (an update stops early if the policy moves too far) |
| Learning rate | 3e-4 falling linearly to 3e-5 (fine-tunes: 1e-4 to 1e-5) |
| Entropy coefficient | 0.005 to 0.01 (0.001 let the action spread collapse to 0.08 in mountain_v1) |

PPO's objective, for reference:

$$L^\text{CLIP}(\theta) = \mathbb{E}_t\Big[\min\big(\rho_t(\theta)\hat A_t,\ \operatorname{clip}(\rho_t(\theta), 1-\epsilon, 1+\epsilon)\hat A_t\big)\Big],\qquad \rho_t = \frac{\pi_\theta(a_t\mid s_t)}{\pi_{\theta_\text{old}}(a_t\mid s_t)}$$

Make the actions that turned out better than expected more likely, but never change the
policy by more than a small step per update.

$$\hat A_t = \sum_{l\ge 0} \delta_{t+l}\,(\gamma\lambda)^{l},\qquad \delta_t = r_t + \gamma V(s_{t+1}) - V(s_t)$$

The advantage says how much better an action did than the value network expected, mixing
short- and long-term evidence (generalised advantage estimation).

## Evaluation and the best/ gate

Every 100,000 steps a separate game drives deterministic episodes. From mountain_v7 on,
it uses the same 20 fixed starts per start category every time (bit-identical repeats).
`best/` is saved only when both categories summit 100 %, and the mean of the two category
means is the lowest so far (v7 also required the standard mean to be at most 27.015 s, the v4ft score).

![The training loop](../assets/diagrams/training_loop.svg)
