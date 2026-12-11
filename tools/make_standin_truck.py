"""Build the stand-in truck model, godot/assets/truck/truck_model.glb, from boxes and cylinders.

    python tools/make_standin_truck.py

The original truck model is not redistributed (see THIRD_PARTY.md). This stand-in has the
node names and node transforms the game needs, so the physics is exactly the same:

- truck.gd reads the wheel positions from the nodes wheel_FL, wheel_FR, wheel_BL and
  wheel_BR. They set the suspension mounts, the centre of mass and the load per wheel.
  Their transforms below are the original model's numbers, digit for digit, in the same
  parent chain, so Godot computes bit-identical wheel positions.
- bone_steering_L / bone_steering_R: steering knuckles, turned with the front wheels.
- skinned_mesh_details_*: the axle mesh. truck.gd splits it into a front axle (z > 1.2 m)
  and a rear axle (z < -1.2 m) that follow the wheels.

Everything else (the body, tires, colours) is visual only. Geometry is written in the
model's own frame (metres, y up, +z forward) and mapped into each node's frame.
Needs only numpy. The output is deterministic.
"""
import json
import struct
from pathlib import Path

import numpy as np

OUT = Path(__file__).resolve().parents[1] / "godot/assets/truck/truck_model.glb"

# Node transforms of the original model (glTF column-major 4x4), kept exactly.
Z_UP_TO_Y_UP = [1.0, 0.0, 0.0, 0.0, 0.0, 2.220446049250313e-16, -1.0, 0.0, 0.0, 1.0, 2.220446049250313e-16, 0.0, 0.0, 0.0, 0.0, 1.0]
CM_TO_M = [0.009999999776482582, 0.0, 0.0, 0.0, 0.0, 0.0, 0.009999999776482582, 0.0, 0.0, -0.009999999776482582, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0]
E23 = 2.646977960169688e-23
IDENT = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, -E23, 0.0, 0.0, E23, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
S = 1.629206793918314e-05
C = 99.99999999999868


def mount(x, y, z, neg_zero=False):
    """Suspension mount: 100x scale, z-up, at (x, y, z) cm."""
    return [100.0, 0.0, 0.0, 0.0, -0.0 if neg_zero else 0.0, -S, -C, 0.0, 0.0, C, -S, 0.0, x, y, z, 1.0]


def offset_x(x):
    m = list(IDENT)
    m[12] = x
    return m


KNUCKLE_ROT = [1.0, 0.0, 0.0, 0.0, 0.0, -0.9999999999999889, -1.509957990978371e-07, 0.0, 0.0, 1.509957990978371e-07, -0.9999999999999889, 0.0]
AXLE_MOUNT = [100.0, 0.0, 0.0, 0.0, 0.0, -S, -C, 0.0, 0.0, C, -S, 0.0, 0.0, 0.0, 0.0, 1.0]
AXLE_SCALE = [4.064909934997559, 0.0, 0.0, 0.0, 0.0, 4.064909934997559, 0.0, 0.0, 0.0, 0.0, 4.064909934997559, 0.0, 0.0, -2.499999936844688e-05, 1.1849130392074585, 1.0]

PAINT = {  # name: (rgba, roughness, metallic)
    "body": ([0.93, 0.47, 0.12, 1.0], 0.55, 0.0),
    "cabin": ([0.85, 0.85, 0.82, 1.0], 0.6, 0.0),
    "glass": ([0.12, 0.16, 0.22, 1.0], 0.2, 0.0),
    "frame": ([0.16, 0.16, 0.17, 1.0], 0.7, 0.3),
    "tire": ([0.07, 0.07, 0.07, 1.0], 0.95, 0.0),
    "rim": ([0.72, 0.72, 0.74, 1.0], 0.35, 0.8),
    "lamp": ([1.0, 0.95, 0.75, 1.0], 0.3, 0.0),
}


# ---------- geometry in the model frame (metres, y up, +z forward) ----------

def box(center, size):
    """Flat-shaded box: 6 quads, returned as a list of (4 corners, normal)."""
    c, h = np.array(center, float), np.array(size, float) / 2
    faces = []
    for axis in range(3):
        for sign in (-1, 1):
            n = np.zeros(3)
            n[axis] = sign
            u, v = [a for a in range(3) if a != axis]
            quad = []
            for du, dv in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                p = c.copy()
                p[axis] += sign * h[axis]
                p[u] += du * h[u]
                p[v] += dv * h[v]
                quad.append(p)
            if np.dot(np.cross(quad[1] - quad[0], quad[2] - quad[0]), n) < 0:
                quad.reverse()
            faces.append((quad, n))
    return faces


def cylinder_x(center, radius, width, sides=24, angle0=0.0):
    """Cylinder along x (a wheel's axle direction), flat-shaded."""
    c = np.array(center, float)
    hw = width / 2
    ring = [(np.cos(angle0 + 2 * np.pi * k / sides), np.sin(angle0 + 2 * np.pi * k / sides)) for k in range(sides)]
    faces = []
    for k in range(sides):
        (y0, z0), (y1, z1) = ring[k], ring[(k + 1) % sides]
        quad = [c + [-hw, radius * y0, radius * z0], c + [hw, radius * y0, radius * z0],
                c + [hw, radius * y1, radius * z1], c + [-hw, radius * y1, radius * z1]]
        n = np.array([0.0, (y0 + y1) / 2, (z0 + z1) / 2])
        n /= np.linalg.norm(n)
        if np.dot(np.cross(quad[1] - quad[0], quad[2] - quad[0]), n) < 0:
            quad.reverse()
        faces.append((quad, n))
    for sign in (-1, 1):  # caps as quads fanned from the centre (two corners at the centre)
        n = np.array([sign, 0.0, 0.0])
        cc = c + [sign * hw, 0, 0]
        for k in range(sides):
            (y0, z0), (y1, z1) = ring[k], ring[(k + 1) % sides]
            tri = [cc, cc + [0, radius * y0, radius * z0], cc + [0, radius * y1, radius * z1]]
            if np.dot(np.cross(tri[1] - tri[0], tri[2] - tri[0]), n) < 0:
                tri.reverse()
            faces.append((tri, n))
    return faces


def wheel(center, side):
    """Tire with tread blocks (so the spin shows) and a rim on the outer face."""
    radius, width = 0.991, 1.11
    parts = {"tire": cylinder_x(center, radius - 0.06, width), "rim": []}
    for k in range(16):  # tread blocks
        a = 2 * np.pi * k / 16
        p = np.array(center) + [0, (radius - 0.04) * np.sin(a), (radius - 0.04) * np.cos(a)]
        for quad, n in box([0, 0, 0], [width * 0.9, 0.08, 0.22]):
            rot = np.array([[1, 0, 0], [0, np.cos(a), np.sin(a)], [0, -np.sin(a), np.cos(a)]])
            parts["tire"].append(([rot @ q + p for q in quad], rot @ n))
    parts["rim"] += cylinder_x(np.array(center) + [side * (width / 2 + 0.005), 0, 0], 0.46, 0.04, sides=12)
    parts["rim"] += box(np.array(center) + [side * (width / 2 + 0.03), 0, 0], [0.06, 0.18, 0.18])
    return parts


# The body follows the game's collision boxes (truck.tscn), moved into the model frame (+0.8 m up).
BODY = {
    "body": box([0, 2.425, -0.3], [2.5, 1.15, 5.0]),
    "cabin": box([0, 3.3, -0.55], [2.1, 0.6, 2.6]) + box([0, 3.03, -0.3], [2.3, 0.08, 4.4]),
    "glass": box([0, 3.3, 0.78], [1.9, 0.5, 0.06]) + box([1.06, 3.3, -0.55], [0.02, 0.45, 2.3])
    + box([-1.06, 3.3, -0.55], [0.02, 0.45, 2.3]),
    "frame": box([0, 1.425, -0.3], [1.9, 0.85, 4.4]) + box([0, 2.15, 2.7], [2.2, 0.6, 1.0]),
    "lamp": box([0.75, 2.3, 3.21], [0.35, 0.18, 0.02]) + box([-0.75, 2.3, 3.21], [0.35, 0.18, 0.02])
    + sum((box([x, 3.68, 0.6], [0.22, 0.14, 0.12]) for x in (-0.6, -0.2, 0.2, 0.6)), []),
}
AXLES = {"frame": box([0, 0.915, 1.76], [2.42, 0.22, 0.22]) + box([0, 0.915, -1.76], [2.42, 0.22, 0.22])
         + box([0, 0.95, 1.76], [0.5, 0.4, 0.4]) + box([0, 0.95, -1.76], [0.5, 0.4, 0.4])
         + box([0, 1.0, 0.0], [0.14, 0.14, 2.2])}
KNUCKLE_X = 1.008  # steering knuckle, inside each front wheel

WHEELS = {"FL": (1.337, 1), "FR": (-1.337, -1), "BL": (1.47, 1), "BR": (-1.47, -1)}


# ---------- glTF writing ----------

class Writer:
    def __init__(self):
        self.bin = bytearray()
        self.views, self.accessors, self.meshes, self.nodes = [], [], [], []
        self.materials = [{"name": k, "pbrMetallicRoughness": {"baseColorFactor": c, "roughnessFactor": r, "metallicFactor": m}}
                          for k, (c, r, m) in PAINT.items()]
        self.mat_index = {k: i for i, k in enumerate(PAINT)}

    def _add(self, arr, target, comp, typ, minmax=False):
        while len(self.bin) % 4:
            self.bin.append(0)
        data = arr.tobytes()
        self.views.append({"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data), "target": target})
        self.bin += data
        acc = {"bufferView": len(self.views) - 1, "componentType": comp, "count": len(arr), "type": typ}
        if minmax:
            acc["min"] = arr.min(0).tolist()
            acc["max"] = arr.max(0).tolist()
        self.accessors.append(acc)
        return len(self.accessors) - 1

    def mesh(self, name, parts, to_local):
        """parts: {material: faces}, faces in the model frame; to_local maps model frame -> node frame."""
        prims = []
        lin = to_local[:3, :3]
        nrm_m = np.linalg.inv(lin).T
        for mat, faces in parts.items():
            if not faces:
                continue
            pos, nor, idx = [], [], []
            for poly, n in faces:
                base = len(pos)
                ln = nrm_m @ n
                ln /= np.linalg.norm(ln)
                for p in poly:
                    pos.append((to_local @ np.append(p, 1.0))[:3])
                    nor.append(ln)
                for k in range(1, len(poly) - 1):
                    idx += [base, base + k, base + k + 1]
            pos = np.array(pos, np.float32)
            nor = np.array(nor, np.float32)
            uv = np.zeros((len(pos), 2), np.float32)
            prims.append({"attributes": {"POSITION": self._add(pos, 34962, 5126, "VEC3", True),
                                         "NORMAL": self._add(nor, 34962, 5126, "VEC3"),
                                         "TEXCOORD_0": self._add(uv, 34962, 5126, "VEC2")},
                          "indices": self._add(np.array(idx, np.uint32), 34963, 5125, "SCALAR"),
                          "material": self.mat_index[mat]})
        self.meshes.append({"name": name, "primitives": prims})
        return len(self.meshes) - 1

    def node(self, name, matrix=None, mesh=None):
        nd = {"name": name}
        if matrix is not None:
            nd["matrix"] = matrix
        if mesh is not None:
            nd["mesh"] = mesh
        self.nodes.append(nd)
        return len(self.nodes) - 1


def mat(m):
    return np.array(m, float).reshape(4, 4).T


def main():
    w = Writer()
    world = {}

    def add(name, parent, matrix=None):
        i = w.node(name, matrix)
        world[i] = (world[parent] if parent is not None else np.eye(4)) @ (mat(matrix) if matrix else np.eye(4))
        if parent is not None:
            w.nodes[parent].setdefault("children", []).append(i)
        return i

    def add_mesh(name, parent, parts):
        i = add(name, parent)
        w.nodes[i]["mesh"] = w.mesh(name, parts, np.linalg.inv(world[i]))

    root = add("truck_model", None, Z_UP_TO_Y_UP)
    scaled = add("truck_model_cm", root, CM_TO_M)
    rootnode = add("RootNode", scaled)
    add_mesh("body_mesh", rootnode, BODY)

    mounts = {"BL": mount(120.00000762939453, 91.5, -176.0), "BR": mount(-120.00000762939453, 91.5, -176.0, True),
              "FL": mount(100.80000305175781, 91.5, 176.0), "FR": mount(-100.80000305175781, 91.5, 176.0, True)}
    knuckles = {"FL": ("bone_steering_L", [-1.0079200267791748, 1.7599999904632568, -0.9150000214576721]),
                "FR": ("bone_steering_R", [1.008080005645752, 1.7599999904632568, -0.9150009751319885])}
    for k in ("BL", "BR", "FL", "FR"):  # the original's order
        x, side = WHEELS[k]
        susp = add(f"bone_wheel_{k}_suspension", rootnode, mounts[k])
        steer = add(f"bone_wheel_{k}_steer", susp, list(IDENT))
        if k in knuckles:
            name, t = knuckles[k]
            kn = add(name, steer, KNUCKLE_ROT + t + [1.0])
            add_mesh(f"{name}_mesh", kn, {"frame": box([side * KNUCKLE_X, 0.915, 1.76], [0.14, 0.42, 0.42])})
        rot = add(f"bone_wheel_{k}_rotation", steer, list(IDENT))
        wh = add(f"wheel_{k}", rot, offset_x(0.26999998092651367 * side if k[0] == "B" else 0.32899999618530273 * side))
        add_mesh(f"wheel_{k}_mesh", wh, wheel([x, 0.915, 1.76 if k[0] == "F" else -1.76], side))
    axle_mount = add("skinned_mesh", rootnode, AXLE_MOUNT)
    axle = add("skinned_mesh_details", axle_mount, AXLE_SCALE)
    add_mesh("skinned_mesh_details_axles", axle, AXLES)

    # Check: the wheel nodes sit where the game expects them (the model frame, before the Model node's offset).
    for k, (x, _) in WHEELS.items():
        i = next(n for n, nd in enumerate(w.nodes) if nd["name"] == f"wheel_{k}")
        p = world[i][:3, 3]
        assert np.allclose(p, [x, 0.915, 1.76 if k[0] == "F" else -1.76], atol=1e-4), (k, p)

    gltf = {"asset": {"version": "2.0", "generator": "RouteShaping make_standin_truck.py"},
            "scene": 0, "scenes": [{"name": "truck_model", "nodes": [root]}],
            "nodes": w.nodes, "meshes": w.meshes, "materials": w.materials,
            "accessors": w.accessors, "bufferViews": w.views, "buffers": [{"byteLength": len(w.bin)}]}
    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    w.bin += b"\0" * (-len(w.bin) % 4)
    out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(w.bin))
    out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(w.bin), 0x004E4942) + bytes(w.bin)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(out)
    print(f"wrote {OUT} ({len(out) // 1024} KB, {len(w.nodes)} nodes, {len(w.meshes)} meshes)")


if __name__ == "__main__":
    main()
