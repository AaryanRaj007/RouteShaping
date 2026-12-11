"""Tire-to-body clearance of the truck model, the source of the travel and steering
limits in truck_tuning.tres (max_compression, max_steer_front_deg, max_steer_rear_deg).

Run:  python/.venv/bin/python godot/tests/tire_clearance.py

Reads the GLB, treats each tire as a cylinder (radius 0.991 m, width 1.11 m) and
reports how deep body vertices reach into the tire's rubber (between rim and tread)
when the wheel is raised by a given compression and steered by a given angle.
The axle mesh (skinned_mesh) is excluded: in the game it follows the wheels.
"""
import json
import math
import struct
from pathlib import Path

import numpy as np

GLB = Path(__file__).resolve().parents[1] / "assets/truck/truck_model.glb"
RADIUS, HALF_WIDTH, RIM = 0.991, 0.555, 0.42
WHEELS = {"front": (1.337, 0.915, 1.76), "rear": (1.47, 0.915, -1.76)}  # left side; the right mirrors it
STEERS = [0, 5, 8, 10, 12, 15, 20, 25, 30]
LIFTS = [0.0, 0.15, 0.30, 0.45]


def body_vertices() -> np.ndarray:
    data = GLB.read_bytes()
    jlen = struct.unpack("<I", data[12:16])[0]
    gltf = json.loads(data[20:20 + jlen])
    binary = data[20 + jlen + 8:]
    nodes = gltf["nodes"]
    parent = {c: i for i, n in enumerate(nodes) for c in n.get("children", [])}

    def local(n):
        return np.array(n.get("matrix", [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])).reshape(4, 4).T

    out = []
    for i, n in enumerate(nodes):
        if "mesh" not in n:
            continue
        chain, m, j = [n["name"]], local(n), i
        while j in parent:
            j = parent[j]
            chain.append(nodes[j]["name"])
            m = local(nodes[j]) @ m
        if any(c.startswith(("wheel_", "bone_steering", "skinned_mesh")) for c in chain):
            continue
        for prim in gltf["meshes"][n["mesh"]]["primitives"]:
            acc = gltf["accessors"][prim["attributes"]["POSITION"]]
            view = gltf["bufferViews"][acc["bufferView"]]
            off = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
            pts = np.frombuffer(binary[off:off + acc["count"] * 12], dtype=np.float32).reshape(-1, 3)
            out.append(pts @ m[:3, :3].T + m[:3, 3])
    return np.concatenate(out)


def depth(verts, center, steer_deg) -> float:
    """Deepest body vertex inside the tire rubber, in meters, for either steer direction."""
    worst = 0.0
    for sign in (1, -1):
        a = math.radians(steer_deg * sign)
        d = verts - np.array(center)
        lx = math.cos(a) * d[:, 0] - math.sin(a) * d[:, 2]
        lz = math.sin(a) * d[:, 0] + math.cos(a) * d[:, 2]
        rad = np.hypot(d[:, 1], lz)
        inside = (np.abs(lx) <= HALF_WIDTH) & (rad < RADIUS) & (rad > RIM)
        if inside.any():
            worst = max(worst, float(np.minimum(RADIUS - rad[inside], HALF_WIDTH - np.abs(lx[inside])).max()))
    return worst


def main():
    verts = body_vertices()
    for name, (x, y, z) in WHEELS.items():
        print(f"\n{name} tire: body intrusion into the tire, cm (rows: compression above ride height)")
        print("          " + "".join(f"{s:>6}°" for s in STEERS))
        for lift in LIFTS:
            row = "".join(f"{depth(verts, (x, y + lift, z), s) * 100:7.1f}" for s in STEERS)
            print(f"  +{lift:.2f} m{row}")


if __name__ == "__main__":
    main()
