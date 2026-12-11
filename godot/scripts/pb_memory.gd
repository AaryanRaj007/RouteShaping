## The PB the AI trains against (mountain_v5 on), from the files python/pb.py writes:
## where the PB was at each lap time, PB time at any spot (a field anchored to its path),
## and the practice start states. Off unless the game is started with --pb=<dir>.
## One copy is shared by all trucks of a game and reloaded when <dir>/version.txt changes;
## each truck keeps the copy its episode started with, so a new PB never changes the
## reward of an episode already running.
## From mountain_v7: one PB per record category (lap_manager.gd), --pb_standard=<dir> and
## --pb_back_edge=<dir>, and --pb_reward_only=1 keeps the PB out of the observations
## (53 inputs, as v4ft): it only drives the pb_gap and pb_beat reward terms.
extends RefCounted

const PhysicsSelect = preload("res://scripts/physics_select.gd")
const N := 256
const CELL := 2.0
const HALF := 256.0
const RELOAD_MS := 5000  # how often a game looks for a new version
const PB_SHARE := 0.5    # practice starts from the PB lap itself; the rest from the other pool laps

static var dir := ""     ## "" = no PB: the observations and reward of mountain_v4
static var dirs := {}    ## v7: category -> dir (lap_manager.gd's STANDARD, BACK_EDGE)
static var observe := true  ## false (v7): the PB is in the reward only, not in the observations
static var _cache := {}  # dir -> [PB, version, last checked msec]

var version := 0
var time := 0.0          ## the PB's lap time, s
var source := ""
var _frames: Array = []  # [t, x, y, z, speed] at 10 Hz from the lap start
var _field := PackedFloat32Array()  # seconds to the flag along the PB
var _laps: Array = []    # practice laps: Array of states [t, x, y, z, qx, qy, qz, qw, vx, vy, vz, wx, wy, wz, gear, weight]
var _cum: Array = []     # per lap: cumulative weights


static func enabled() -> bool:
	return dir != "" or not dirs.is_empty()


## The PB observations (53-58) are on.
static func observed() -> bool:
	return enabled() and observe


## The newest PB of a category (checked every RELOAD_MS), or null without one. With a
## single --pb dir (v5, v6) every category gets that PB.
static func current(category := "standard"):
	var d: String = dirs.get(category, dir)
	if d == "":
		return null
	var c: Array = _cache.get(d, [null, -1, -RELOAD_MS])
	var now := Time.get_ticks_msec()
	if c[0] == null or now - c[2] >= RELOAD_MS:
		c[2] = now
		var v := int(FileAccess.get_file_as_string(d.path_join("version.txt")))
		if v <= 0 and c[0] == null:
			push_error("no PB memory in %s (python/pb.py init; give an absolute path)" % d)
		if v != c[1] and v > 0:
			var m = load_from(d.path_join("current"))
			if m != null and m.version == v:  # files of one version only
				c[0] = m
				c[1] = v
		_cache[d] = c
	return c[0]


static func load_from(path: String):
	var pb = new()
	var data = JSON.parse_string(FileAccess.get_file_as_string(path.path_join("pb.json")))
	var starts = JSON.parse_string(FileAccess.get_file_as_string(path.path_join("starts.json")))
	pb._field = FileAccess.get_file_as_bytes(path.path_join("field.bin")).to_float32_array()
	if not data is Dictionary or not starts is Dictionary or pb._field.size() != N * N or starts.version != data.version:
		push_warning("PB files in %s unreadable or mid-update; keeping the last PB" % path)
		return null
	if PhysicsSelect.normalize(data.get("physics", "classic")) != PhysicsSelect.version():
		push_error("PB in %s is a %s lap, this game runs %s physics: not used (never mixed)" % [
			path, PhysicsSelect.normalize(data.get("physics", "classic")), PhysicsSelect.version()])
		return null
	pb.version = int(data.version)
	pb.time = data.time
	pb.source = data.source
	pb._frames = data.frames
	for lap in starts.laps:
		var cum := PackedFloat32Array()
		var sum := 0.0
		for s in lap.states:
			sum += s[15]
			cum.append(sum)
		if sum > 0.0:
			pb._laps.append(lap.states)
			pb._cum.append(cum)
	return pb


## Where the PB was at lap time t (clamped to its lap).
func pos_at(t: float) -> Vector3:
	var f := _frame_pair(t)
	return Vector3(f[0][1], f[0][2], f[0][3]).lerp(Vector3(f[1][1], f[1][2], f[1][3]), f[2])


## The PB's speed at lap time t, m/s.
func speed_at(t: float) -> float:
	var f := _frame_pair(t)
	return lerpf(f[0][4], f[1][4], f[2])


func _frame_pair(t: float) -> Array:
	var n := _frames.size()
	var i := clampi(int((t - _frames[0][0]) * 10.0), 0, n - 2)
	while i < n - 2 and _frames[i + 1][0] <= t:
		i += 1
	while i > 0 and _frames[i][0] > t:
		i -= 1
	var a: Array = _frames[i]
	var b: Array = _frames[i + 1]
	return [a, b, clampf((t - a[0]) / maxf(b[0] - a[0], 1e-6), 0.0, 1.0)]


## The PB's lap time at pos: on its path when it got there, elsewhere when it would by joining it.
func time_at(pos: Vector3) -> float:
	var u := clampf((pos.x + HALF) / CELL, 0.0, N - 1.0)
	var v := clampf((pos.z + HALF) / CELL, 0.0, N - 1.0)
	var c := mini(int(u), N - 2)
	var r := mini(int(v), N - 2)
	var fu := u - c
	var fv := v - r
	var k := r * N + c
	return time - lerpf(lerpf(_field[k], _field[k + 1], fu), lerpf(_field[k + N], _field[k + N + 1], fu), fv)


## A practice start: the PB lap PB_SHARE of the time, else another pool lap; a state
## along it by weight (more around the crests and the wall).
## -> {t, pos, quat, lin, ang, gear, lap}
func sample_start(rng: RandomNumberGenerator) -> Dictionary:
	var lap := 0
	if _laps.size() > 1 and rng.randf() >= PB_SHARE:
		lap = rng.randi_range(1, _laps.size() - 1)
	var cum: PackedFloat32Array = _cum[lap]
	var k := mini(cum.bsearch(rng.randf() * cum[cum.size() - 1]), cum.size() - 1)
	var s: Array = _laps[lap][k]
	return {"t": s[0], "pos": Vector3(s[1], s[2], s[3]), "quat": Quaternion(s[4], s[5], s[6], s[7]),
		"lin": Vector3(s[8], s[9], s[10]), "ang": Vector3(s[11], s[12], s[13]), "gear": int(s[14]), "lap": lap,
		"crest": s[15] > 1.0}  # weighted up: before a crest or the wall
