# Changelog

## v1.0 (first public release)

The classic-physics results.

- Champion: mountain_v7 best (standard 26.999 s, back edge 26.423 s on the 20 fixed starts
  per category), slightly ahead of mountain_v4ft (27.015 s, 26.485 s).
- Records: back edge 25.717 s (v7 training), standard 26.017 s (swarm), both replay-checked.
- Included: the Godot project with a stand-in truck, training and swarm code, the reward
  test and replay checker, the two champion models, every run's configs and evaluations,
  record replays and ghosts, a swarm data sample, diagrams, charts and the guide PDF.

**Experimental (not part of v1.0's results):** the `pro_v1` truck physics. mountain_p1, the
first run trained on it from scratch, stopped at 2.9M steps without reaching the summit, so
there is no pro_v1 result yet. The classic v7 model driving pro_v1 scores standard 28.175 s
and back edge 27.483 s.
