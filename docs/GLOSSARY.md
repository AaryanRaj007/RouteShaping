# Glossary

**Step.** One decision of one truck: the truck sends its 53 observations, the brain answers
with throttle and steer, and the game runs 3 physics frames (1/20 s). "10M steps" means
ten million such decisions, over all trucks together.

**Episode.** One attempt, from a respawn in the start area until the truck reaches the
summit, crashes, stalls for 30 s without getting closer, or runs out of time (180 s).

**Lap time / summit time.** The lap timer's time from leaving the start area to reaching the
summit flag upright. This is the only number that counts for records.

**Reward.** A score the game gives the brain after every step. It only helps learning; the
brain tries to collect as much as possible over an episode.

**Return.** The sum of the rewards from now to the end of the episode, with later rewards
counted a little less (the discount γ = 0.998).

**PPO (Proximal Policy Optimization).** The learning method. It collects a batch of
episodes, then nudges the brain toward the actions that did better than expected, but only
by a small, safe step each time.

**Policy.** The part of the brain that chooses actions. **Value network:** the part that
guesses how much return is still to come; PPO uses its guesses to judge actions.

**Advantage.** How much better an action turned out than the value network expected.

**Checkpoint.** A saved copy of the brain during training (every 10 minutes; the newest 5
are kept). `best/` is the copy that scored best in evaluation.

**Evaluation.** A separate test game where the brain drives without random noise from fixed
starts. Its summit rate and times decide `best/`.

**Normalisation (VecNormalize).** Rescaling each input so they all have a similar size, by
subtracting its running average and dividing by its running spread. Rewards are rescaled
too, and clipped.

**Potential-based shaping.** A way to pay for progress that can't be cheated: give each
place a score (the potential), and pay only the change in score from one step to the next.
An episode's total then depends only on where it started and ended, so circling earns
nothing.

**Time field.** A map of the predicted time left to the summit from every spot. It is the
potential for progress.

**PB (personal best).** The fastest lap so far in a start category. **PB memory:** the
brain sees where the PB lap was at this moment and is paid for gaining time on it.

**Ghost.** A see-through truck that replays a recorded lap, so you can race it.

**Start category.** Where the truck waited before the lap started. **Back edge:** in the
last 2 m of the start area (z ≤ -5 m), which gives a run-up worth about 0.35 s.
**Standard:** everywhere else. Records are kept per category.

**Swarm.** 100 trucks in one game, all driven by the frozen champion with a different
variety each (start spot, action noise, steering bias and speed caps on the crests, or a
copy of a fast lap's settings), to find faster laps and collect data.

**Replay checker.** A test (`godot/tests/replay_check.gd`) that plays a lap back and
rejects it if it breaks the lap rules (teleport, flying start, underground, upside-down
summit, faked time).

**Physics version.** `classic` (every published result) or `pro_v1` (softer springs, wheel
spin reaction, tire squish; experimental). Times are never compared across versions.

**Crest.** A hump in the climb that throws the truck into the air. Three crests cost about
2.8 s of airtime per lap.
