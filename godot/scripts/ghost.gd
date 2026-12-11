## Ghosts of the 5 fastest laps. Records every timed lap at 30 Hz (position, rotation,
## wheel spin and steer) from the timer start to the summit, keeps the KEEP fastest and
## plays them back as see-through trucks in step with the lap timer: ghost 1 (the PB)
## tinted green, the others blue. They fill in lap by lap; a lap that makes the top 5
## replaces the slowest. `gap` is how far behind (+) or ahead (-) of the PB ghost the
## truck is, `gap_next` the same for the nearest ghost ahead, for the HUD.
## H cycles: all ghosts, PB only, off.
##
## Two record categories (lap_manager.gd: "standard" and "back edge" starts): every lap
## carries its "category" (laps without one, from before, are standard), the top KEEP are
## kept per category, and a lap only races the ghosts of its own category.
##
## Saved next to the PB file (records_path, e.g. user://mountain_records.json ->
## user://mountain_records_ghosts.json) and loaded at start; the single ghost of before
## (_ghost.json) becomes the first entry. With no records_path (AI laps in mountain_rl,
## replays) they live in memory only. `--ghosts=<file>` on the command line
## ({"ghosts": [lap, ...]}, from watch.py --ghosts-from-pool) fills them from the start.
##
## View only: the copies are the bare truck model, with no collision shapes or bodies. In
## headless runs (training, tests) the node removes itself before doing anything.
extends Node3D

const ModelFix = preload("res://scripts/truck_model.gd")  # removes the dark light-beam cards (visual only)
const PhysicsSelect = preload("res://scripts/physics_select.gd")
const Truck = preload("res://scripts/truck.gd")
const MODEL := preload("res://assets/truck/truck_model.glb")
const MODEL_OFFSET := Vector3(0, -0.8, 0)  # the Model node in truck.tscn
const KEEP := 5
const HZ := 30.0
const TINT := Color(0.65, 0.8, 1.0, 0.4)     # ghosts 2-5
const PB_TINT := Color(0.6, 1.0, 0.65, 0.4)  # ghost 1, the PB
const FADE_SECONDS := 1.0
const GAP_MAX_OFF := 30.0  # m from the ghost's path: no gap shown
enum Show { ALL, PB, OFF }
const SHOW_NAMES := ["Ghosts: all", "Ghosts: PB only", "Ghosts: off"]

signal show_changed(text: String)

@export var laps: Node  ## lap_manager.gd
@export var truck: RigidBody3D
@export var force := false  ## tests only: run without a display too

var show_mode := Show.ALL
var gap := NAN       ## s behind (+) or ahead (-) of the PB ghost; NAN = no gap to show
var gap_next := NAN  ## s behind the nearest ghost ahead (not the PB); NAN = none
var next_rank := 0   ## that ghost's place, 2-5
var ghosts: Array = []  ## fastest first: {"time": s, "hz": 30, "category": ..., "frames": [[x, y, z, qx, qy, qz, qw, spin x4, steer L, steer R], ...]}

var _rec: Array = []
var _next := 0.0
var _views: Array[View] = []
var _rest: Array[Transform3D] = []  # wheels in the truck's frame


class View:
	var node: Node3D
	var wheels: Array[Node3D] = []
	var materials: Array[BaseMaterial3D] = []
	var alpha := -1.0
	var near := 0
	var tint: Color


func _ready() -> void:
	if DisplayServer.get_name() == "headless" and not force:
		set_process(false)  # queue_free waits for the frame's end
		set_physics_process(false)
		queue_free()
		return
	for i in KEEP:
		_views.append(_build(PB_TINT if i == 0 else TINT))
	laps.started.connect(_on_started)
	laps.finished.connect(_on_finished)
	laps.aborted.connect(func(_reason): _rec = [])
	_load.call_deferred()  # after the scene root has set records_path (mountain_rl, replay)


func path() -> String:
	var p: String = laps.records_path
	return "" if p == "" else p.get_basename() + "_ghosts.json"


func _build(tint: Color) -> View:
	var v := View.new()
	v.tint = tint
	v.node = Node3D.new()
	v.node.top_level = true
	v.node.visible = false
	add_child(v.node)
	var model: Node3D = MODEL.instantiate()
	ModelFix.strip_light_beams(model)  # before the tint materials, which follow the mesh's surfaces
	model.position = MODEL_OFFSET
	v.node.add_child(model)
	var rest_now := _rest.is_empty()
	for name in Truck.MODEL_WHEELS:
		var w: Node3D = model.find_child(name, true, false)
		v.wheels.append(w)
		if rest_now:
			_rest.append(v.node.global_transform.affine_inverse() * w.global_transform)
	for mi: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for s in mi.mesh.get_surface_count():
			var src := mi.get_active_material(s)
			var m: BaseMaterial3D = src.duplicate() if src is BaseMaterial3D else StandardMaterial3D.new()
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
			m.albedo_color = Color(m.albedo_color.r * tint.r, m.albedo_color.g * tint.g, m.albedo_color.b * tint.b, tint.a)
			mi.set_surface_override_material(s, m)
			v.materials.append(m)
	return v


## The copy that shows ghost i (0 = the PB).
func view(i: int) -> Node3D:
	return _views[i].node


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_H:
		show_mode = ((show_mode + 1) % Show.size()) as Show
		show_changed.emit(SHOW_NAMES[show_mode])


func _on_started() -> void:
	_rec = []
	_next = 0.0
	for v in _views:
		v.near = 0


func _physics_process(_dt: float) -> void:
	if not laps.running:
		return
	while laps.time >= _next - 1e-6:
		_rec.append(_sample())
		_next += 1.0 / HZ


func _sample() -> Array:
	var p := truck.global_position
	var q := truck.global_basis.get_rotation_quaternion()
	var f := [p.x, p.y, p.z, q.x, q.y, q.z, q.w]
	for i in 4:
		f.append(truck._spin_angle[i])
	f.append_array([truck.wheel_steer[0], truck.wheel_steer[1]])
	for i in f.size():
		f[i] = snappedf(f[i], 0.0001)
	return f


func _on_finished(t: float, _new_pb: bool) -> void:
	if _rec.size() >= 2 and add({"time": t, "hz": HZ, "category": laps.category, "physics": PhysicsSelect.version(), "frames": _rec}):
		_save()
	_rec = []


## Put a lap in its category's top KEEP if it is fast enough (that category's slowest drops out). True if it went in.
func add(lap: Dictionary) -> bool:
	if PhysicsSelect.normalize(lap.get("physics", "classic")) != PhysicsSelect.version():
		push_warning("a %s ghost in a %s game: not shown (physics versions are never mixed)" % [
			PhysicsSelect.normalize(lap.get("physics", "classic")), PhysicsSelect.version()])
		return false
	var cat := category_of(lap)
	var same := of_category(cat)
	if same.size() >= KEEP and lap.time >= same[-1].time:
		return false
	if same.size() >= KEEP:
		ghosts.erase(same[-1])
	ghosts.append(lap)
	ghosts.sort_custom(func(a, b): return a.time < b.time)
	return true


static func category_of(lap: Dictionary) -> String:
	return lap.get("category", "standard")


## The ghosts of one category, fastest first (the first is that category's PB ghost).
func of_category(cat: String) -> Array:
	return ghosts.filter(func(g): return category_of(g) == cat)


func _save() -> void:
	if path() == "":
		return
	var file := FileAccess.open(path(), FileAccess.WRITE)
	if file == null:
		push_error("cannot write %s" % path())
		return
	file.store_string(JSON.stringify({"ghosts": ghosts}))


static func _valid(lap) -> bool:
	return lap is Dictionary and lap.get("frames") is Array and lap.frames.size() >= 2 and lap.frames[0].size() == 13


func _read(file: String) -> Array:
	var data = JSON.parse_string(FileAccess.get_file_as_string(file))
	var list: Array = data.get("ghosts", [data]) if data is Dictionary else []  # a single lap: the old format
	var good := list.filter(_valid)
	if good.size() < list.size() or list.is_empty():
		push_warning("%s: %d of %d ghost laps unreadable, ignored" % [file, list.size() - good.size(), list.size()])
	return good


func _load() -> void:
	for a in OS.get_cmdline_args() + OS.get_cmdline_user_args():  # godot_rl passes its args before "--"
		if a.begins_with("--ghosts="):  # view only: laps from elsewhere, never saved
			for lap in _read(a.trim_prefix("--ghosts=")):
				add(lap)
			return
	if path() == "":
		return
	var old := path().replace("_ghosts.json", "_ghost.json")
	if FileAccess.file_exists(path()):
		for lap in _read(path()):
			add(lap)
	elif FileAccess.file_exists(old):  # migrate the single PB ghost of before
		for lap in _read(old):
			add(lap)
		_save()


func _process(_delta: float) -> void:
	gap = NAN
	gap_next = NAN
	next_rank = 0
	var t: float = laps.time
	var shown := of_category(laps.category)
	for i in KEEP:
		var v := _views[i]
		var on: bool = i < shown.size() and laps.running and (show_mode == Show.ALL or (show_mode == Show.PB and i == 0))
		if not on:
			v.node.visible = false
			continue
		var frames: Array = shown[i].frames
		var hz: float = shown[i].hz
		var x := t * hz
		var k := mini(int(x), frames.size() - 2)
		_pose(v, frames[k], frames[k + 1], clampf(x - k, 0.0, 1.0))
		var fade := clampf(1.0 - (t - (frames.size() - 1) / hz) / FADE_SECONDS, 0.0, 1.0)  # after the summit
		_set_alpha(v, v.tint.a * fade)
		v.node.visible = fade > 0.0
		var g := gap_at(truck.global_position, t, i)
		if i == 0:
			gap = g
		elif g > 0.0 and (is_nan(gap_next) or g < gap_next):
			gap_next = g
			next_rank = i + 1


func _pose(v: View, a: Array, b: Array, w: float) -> void:
	var q := Quaternion(a[3], a[4], a[5], a[6]).slerp(Quaternion(b[3], b[4], b[5], b[6]), w)
	var xf := Transform3D(Basis(q), Vector3(a[0], a[1], a[2]).lerp(Vector3(b[0], b[1], b[2]), w))
	v.node.global_transform = xf
	for k in 4:
		var spin := lerp_angle(a[7 + k], b[7 + k], w)
		var steer: float = lerpf(a[11 + k % 2], b[11 + k % 2], w) if k < 2 else 0.0
		var r := _rest[k]
		v.wheels[k].global_transform = xf * Transform3D(Basis(Vector3.UP, steer) * Basis(Vector3.RIGHT, spin), r.origin) * Transform3D(r.basis, Vector3.ZERO)


func _set_alpha(v: View, a: float) -> void:
	if is_equal_approx(a, v.alpha):
		return
	v.alpha = a
	for m in v.materials:
		m.albedo_color.a = a


## Lap time at pos minus ghost i's time at the nearest point of its path (+ = behind).
## Searches forward from the last match, so a path that crosses itself can't jump back.
func gap_at(pos: Vector3, t: float, i := 0) -> float:
	var v := _views[i]
	var lap: Dictionary = of_category(laps.category)[i]
	var frames: Array = lap.frames
	var n := frames.size()
	var best := INF
	var k := v.near
	for j in range(maxi(v.near - 15, 0), mini(v.near + 90, n)):
		var f: Array = frames[j]
		var d := pos.distance_squared_to(Vector3(f[0], f[1], f[2]))
		if d < best:
			best = d
			k = j
	v.near = k
	if best > GAP_MAX_OFF * GAP_MAX_OFF:
		return NAN
	# between frame k and its better neighbour
	var p := Vector3(frames[k][0], frames[k][1], frames[k][2])
	var u := 0.0
	for j in [k - 1, k + 1]:
		if j < 0 or j >= n:
			continue
		var q := Vector3(frames[j][0], frames[j][1], frames[j][2])
		var seg := q - p
		var s := clampf((pos - p).dot(seg) / maxf(seg.length_squared(), 1e-6), 0.0, 1.0)
		if s > 0.0:
			u = s * (j - k)
	return t - (k + u) / float(lap.hz)
