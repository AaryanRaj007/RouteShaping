# Citations

The ideas this project builds on. Each entry was checked against the source named after
it on 2026-12-12.

## Learning

- **PPO.** John Schulman, Filip Wolski, Prafulla Dhariwal, Alec Radford, Oleg Klimov.
  *Proximal Policy Optimization Algorithms.* arXiv:1707.06347, 2017.
  Checked: https://arxiv.org/abs/1707.06347
- **Generalised advantage estimation (GAE).** John Schulman, Philipp Moritz, Sergey Levine,
  Michael Jordan, Pieter Abbeel. *High-Dimensional Continuous Control Using Generalized
  Advantage Estimation.* arXiv:1506.02438, 2015.
  Checked: https://arxiv.org/abs/1506.02438 (the arXiv page gives no venue; its DBLP link
  points to ICLR 2016, which we could not open to confirm).
- **Stable-Baselines3.** Antonin Raffin, Ashley Hill, Adam Gleave, Anssi Kanervisto,
  Maximilian Ernestus, Noah Dormann. *Stable-Baselines3: Reliable Reinforcement Learning
  Implementations.* Journal of Machine Learning Research 22(268):1-8, 2021.
  Checked: https://jmlr.org/papers/v22/20-1364.html
- **Godot RL Agents.** Edward Beeching, Jilles Debangoye, Olivier Simonin, Christian Wolf.
  *Godot Reinforcement Learning Agents.* arXiv:2112.03636, 2021.
  Checked: https://arxiv.org/abs/2112.03636

## Reward shaping

- **Potential-based reward shaping.** Andrew Y. Ng, Daishi Harada, Stuart Russell.
  *Policy invariance under reward transformations: Theory and application to reward
  shaping.* ICML 1999.
  Checked: title and authors on the first page of the authors' copy,
  https://people.eecs.berkeley.edu/~russell/papers/icml99-shaping.pdf. The venue (ICML 1999)
  is from that file's name; the page numbers could not be checked.

## Exploration and imitating your own best runs

- **Go-Explore.** Adrien Ecoffet, Joost Huizinga, Joel Lehman, Kenneth O. Stanley, Jeff Clune.
  *First return, then explore.* Nature 590, 580-586. doi:10.1038/s41586-020-03157-9.
  Checked: Semantic Scholar record of that DOI (it lists the year as 2020). Earlier version:
  *Go-Explore: a New Approach for Hard-Exploration Problems*, arXiv:1901.10995, 2019
  (https://arxiv.org/abs/1901.10995).
  Here: the practice starts from mid-lap states of the PB lap.
- **Self-Imitation Learning.** Junhyuk Oh, Yijie Guo, Satinder Singh, Honglak Lee.
  *Self-Imitation Learning.* Proceedings of the 35th International Conference on Machine
  Learning (ICML 2018), PMLR 80:3878-3887, 2018.
  Checked: https://proceedings.mlr.press/v80/oh18b.html
  Here: `python/sil.py` (`--sil`, mountain_v6).

## Tires

- **Pacejka's tire model.** Hans B. Pacejka. *Tire and Vehicle Dynamics*, 3rd edition (with
  Igo Besselink). Butterworth-Heinemann, Oxford, 2012. ISBN 978-0-08-097016-5.
  Checked: as cited on https://en.wikipedia.org/wiki/Hans_B._Pacejka (the publisher's page
  could not be opened).
  The original "magic formula" paper is E. Bakker, L. Nyborg, H. B. Pacejka, *Tyre modelling
  for use in vehicle dynamics studies*, Society of Automotive Engineers, 1987, as listed on
  the same page; its SAE paper number could not be checked.
  Here: the simplified $F = \mu N \sin(C \arctan(B s))$ in `godot/scripts/truck.gd`
  (see [PHYSICS.md](PHYSICS.md)).

## Software

Godot Engine (https://godotengine.org), Jolt Physics (built into Godot), Terrain3D
(https://github.com/TokisanGames/Terrain3D), PyTorch, NumPy and Matplotlib: see
[THIRD_PARTY.md](../THIRD_PARTY.md).
