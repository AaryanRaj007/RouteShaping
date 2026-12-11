# Third-party software and assets

Everything not listed here was written for this project and is under the MIT license in
[LICENSE](LICENSE).

## Included in this repository

| Part | Where | License | Source and credit |
|---|---|---|---|
| Terrain3D 1.0.2 (GDExtension) | `godot/addons/terrain_3d/` | MIT, see `godot/addons/terrain_3d/LICENSE.txt` | https://github.com/TokisanGames/Terrain3D. Copyright (c) 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors |
| Godot RL Agents plugin | `godot/addons/godot_rl_agents/` | MIT, see `godot/addons/godot_rl_agents/LICENSE` | https://github.com/edbeeching/godot_rl_agents_plugin. Copyright (c) 2023 Edward Beeching. Two lines added to `sync.gd`, see `godot/addons/godot_rl_agents/PATCH.md` |
| Terrain textures: Ground067, Grass004, Rock030, Ground048 | `godot/assets/terrain_textures/` | CC0 1.0 (public domain) | https://ambientcg.com, see `godot/assets/terrain_textures/CREDITS.md` (some were tinted or made less glossy) |

### Terrain3D libraries left out

To keep the repository small, Terrain3D's Android, iOS and Web libraries are not included
(`libterrain.android.*.so`, `libterrain.ios.*.dylib`, `libterrain.web.*.wasm`, about 19 MB).
The Windows, Linux and macOS libraries are included, so the editor and the game run on
desktop. `terrain.gdextension` is unchanged and still lists the removed files.

To restore them: download Terrain3D 1.0.2 from
https://github.com/TokisanGames/Terrain3D/releases, and copy those files from its
`addons/terrain_3d/bin/` into `godot/addons/terrain_3d/bin/`. You only need them to export
the game to Android, iOS or the web.

## Not included: the original truck model

The game was developed with a monster truck model by **amogusstrikesback2** on Sketchfab,
licensed **CC BY 4.0** (https://creativecommons.org/licenses/by/4.0/), source:
https://sketchfab.com/models/7e4f8f59f69647c2a51466e49723a053. It is **not redistributed**
here because it depicts a real, trademarked vehicle. The repository ships a stand-in truck
made of boxes and cylinders instead (`godot/assets/truck/truck_model.glb`, built by
`tools/make_standin_truck.py`, MIT). Its wheel nodes sit exactly where the original's did, so
the physics and all results are unchanged. To use any other model, see
[docs/HOW_TO_MAKE_YOUR_OWN.md](docs/HOW_TO_MAKE_YOUR_OWN.md).

## Needed to run, not included

| Software | Version used | License | Source |
|---|---|---|---|
| Godot Engine (standard build, not .NET), with Jolt Physics built in | 4.6.3-stable | MIT | https://godotengine.org |
| Python | 3.11 | PSF License | https://www.python.org |
| godot-rl | 0.8.2 | MIT | https://github.com/edbeeching/godot_rl_agents |
| Stable-Baselines3 | 2.4.0 | MIT | https://github.com/DLR-RM/stable-baselines3 |
| PyTorch (torch) | 2.15.0 | BSD-3-Clause style (bundles parts under Apache-2.0, BSD-2-Clause, MIT and others) | https://pytorch.org |
| Gymnasium | 1.0.0 | MIT | https://github.com/Farama-Foundation/Gymnasium |
| NumPy | 1.26.4 | BSD-3-Clause | https://numpy.org |
| Matplotlib | 3.11.2 | Matplotlib License (PSF-based) | https://matplotlib.org |
| ONNX | 1.23.2 | Apache-2.0 | https://onnx.ai |
| TensorBoard | 2.22.0 | Apache-2.0 | https://www.tensorflow.org/tensorboard |

`python/requirements.txt` pins every package installed in the development environment,
including the dependencies of the packages above; each keeps its own license.

To rebuild the guide PDF (`tools/build_guide.py`) you also need **pandoc** (GPL-2.0-or-later,
https://pandoc.org), used as a tool only, and two Python packages from `requirements.txt`:
**typst** (the Typst compiler, Apache-2.0, https://typst.app) and **pypdf** (BSD-3-Clause,
https://github.com/py-pdf/pypdf). The guide PDF embeds the fonts that ship with Typst.

## Figures

The diagrams and charts in `assets/` were drawn with Matplotlib (`tools/make_diagrams.py`,
`tools/make_charts.py`). Their text is stored as outlines, rendered from the handwriting
font found on the machine that built them: the scripts try xkcd, xkcd Script, Comic Neue,
Comic Sans MS, then DejaVu Sans (which ships with Matplotlib). The published figures were
built with Comic Sans MS.
