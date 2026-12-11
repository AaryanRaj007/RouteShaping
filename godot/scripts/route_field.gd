## The two fields of the mountain (re-run their tools after any change to the mountain):
##   distance: drivable metres to the flag (tools/route_field.py); the "stalled" episode end.
##   time: seconds to the flag, anchored to the fastest line found (tools/time_field.py);
##         the RL progress reward and the route-direction observation.
## 256 x 256 cells of 2 m, row = z, column = x, cell (r, c) at x = 2c - 256, z = 2r - 256.
extends RefCounted

## Per physics version (scripts/physics_select.gd): classic reads these, pro_v1 the _pro_v1 files
## (tools/route_field.py --physics pro_v1, tools/time_field.py --physics pro_v1).
const PhysicsSelect = preload("res://scripts/physics_select.gd")
const PATH := "res://data/mountain_route_field.bin"
const TIME_PATH := "res://data/mountain_time_field.bin"
const N := 256
const CELL := 2.0
const HALF := 256.0

static var _d := PackedFloat32Array()
static var _t := PackedFloat32Array()


static func _load(path: String) -> PackedFloat32Array:
	var a := FileAccess.get_file_as_bytes(path).to_float32_array()
	if a.size() != N * N:
		push_error("field %s missing or wrong size: run tools/route_field.py and tools/time_field.py" % path)
		assert(false)
	return a


## Smooth between cells.
static func _sample(f: PackedFloat32Array, pos: Vector3) -> float:
	var u := clampf((pos.x + HALF) / CELL, 0.0, N - 1.0)
	var v := clampf((pos.z + HALF) / CELL, 0.0, N - 1.0)
	var c := mini(int(u), N - 2)
	var r := mini(int(v), N - 2)
	var fu := u - c
	var fv := v - r
	var k := r * N + c
	return lerpf(lerpf(f[k], f[k + 1], fu), lerpf(f[k + N], f[k + N + 1], fu), fv)


## Metres to the flag by the drivable way.
static func distance(pos: Vector3) -> float:
	if _d.is_empty():
		_d = _load(PATH.get_basename() + PhysicsSelect.suffix() + ".bin")
	return _sample(_d, pos)


## Seconds to the flag: on the fastest line its predicted time left, elsewhere the time to join it.
static func time_left(pos: Vector3) -> float:
	if _t.is_empty():
		_t = _load(TIME_PATH.get_basename() + PhysicsSelect.suffix() + ".bin")
	return _sample(_t, pos)


## Unit vector (world, level) the time field's way continues from pos; zero at the flag.
static func direction(pos: Vector3) -> Vector3:
	var gx := time_left(pos + Vector3(CELL, 0, 0)) - time_left(pos - Vector3(CELL, 0, 0))
	var gz := time_left(pos + Vector3(0, 0, CELL)) - time_left(pos - Vector3(0, 0, CELL))
	var g := Vector3(-gx, 0.0, -gz)
	return g.normalized() if g.length() > 1e-4 else Vector3.ZERO
