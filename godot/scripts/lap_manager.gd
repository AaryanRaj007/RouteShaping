## Lap logic only: no UI, no keyboard, so AI training can use it headless.
## The timer runs on physics time (not wall clock), so speed-up and slow motion are exact.
## Waiting at the spawn -> the truck leaves the spawn area: timer starts -> every
## checkpoint in order -> goal area: time recorded, truck back to the spawn.
##
## Two record categories, each with its own PB: a lap is a "back edge" lap when the truck
## was in the last 2 m of the spawn area (box z <= BACK_EDGE_Z, the far side from the
## exit) at any time between arriving in the spawn area and the timer start: that run-up
## is worth about 0.35 s. Every other lap is "standard". `category` is decided when the
## timer starts and stays until the next start.
extends Node

signal started
signal checkpoint_passed(index: int)
signal finished(time: float, new_pb: bool)
signal aborted(reason: String)  ## run ended without a recorded time

const RECENT_KEPT := 10
const STANDARD := "standard"
const BACK_EDGE := "back edge"
const CATEGORIES := [STANDARD, BACK_EDGE]
const PhysicsSelect = preload("res://scripts/physics_select.gd")
const BACK_EDGE_Z := -5.0  ## m, spawn-area box frame (half length 7 m): the last 2 m

@export var truck: RigidBody3D
@export var spawn_area: Area3D
@export var goal_area: Area3D
## Must be passed in this order before the goal counts. Empty = none.
@export var checkpoints: Array[Area3D] = []
## "" = keep records in memory only (training, tests).
@export var records_path := "user://track1_records.json"
@export var time_limit := 480.0     ## s, a run longer than this is thrown away (the one place to change it)
@export var flip_seconds := 3.0     ## upside down or on its side this long: respawn
@export var fall_height := -20.0    ## m, below this the truck fell off the map
@export var map_half_size := 200.0  ## m, beyond this too

var running := false
var time := 0.0
var last_time := 0.0  ## 0 = none yet
var best_time := 0.0  ## PB of `category`; 0 = none yet
var best := {STANDARD: 0.0, BACK_EDGE: 0.0}  ## PB of each category; 0 = none yet
var category := STANDARD  ## of the lap running now, else of the last one
var recent: Array = []
var recent_categories: Array = []  ## category of each recent time
var attempts := 0
var next_checkpoint := 0

var _spawn: Transform3D
var _armed := false  # the truck has been in the spawn area since the last respawn
var _low_z := INF    # lowest box z in the spawn area since then (back edge: <= BACK_EDGE_Z)
var _flipped := 0.0


func _ready() -> void:
	_spawn = truck.global_transform
	truck.reset_to_start.connect(_on_manual_reset)
	# Records (and the ghosts next to them) are kept per physics version: classic keeps the old
	# file names, pro_v1 adds _pro_v1 (user://mountain_records_pro_v1.json). Never mixed.
	if records_path != "":
		records_path = records_path.get_basename() + PhysicsSelect.suffix() + ".json"
	load_records()


func _physics_process(dt: float) -> void:
	var pos := truck.global_position
	if running:
		time += dt
		_flipped = _flipped + dt if truck.global_basis.y.y < 0.4 else 0.0
		if next_checkpoint < checkpoints.size() and _inside(checkpoints[next_checkpoint], pos):
			next_checkpoint += 1
			checkpoint_passed.emit(next_checkpoint - 1)
		if next_checkpoint == checkpoints.size() and _inside(goal_area, pos):
			_finish()
		elif time > time_limit:
			respawn("time limit")
	else:
		_flipped = _flipped + dt if truck.global_basis.y.y < 0.4 else 0.0
		if _inside(spawn_area, pos):
			_armed = true
			_low_z = minf(_low_z, _box(spawn_area, pos).z)
		elif _armed:
			_start()
	if _flipped > flip_seconds:
		respawn("flipped")
	elif pos.y < fall_height or absf(pos.x) > map_half_size or absf(pos.z) > map_half_size:
		respawn("fell off the map")


## Where runs start and end up: the truck's position when the scene loaded.
func spawn_origin() -> Vector3:
	return _spawn.origin


## Throw the current run away and put the truck back at the spawn.
func respawn(reason: String) -> void:
	_stop()
	truck.reset_to(_spawn)
	aborted.emit(reason)


func load_records() -> void:
	if records_path == "" or not FileAccess.file_exists(records_path):
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(records_path))
	if not data is Dictionary:
		# Keep the unreadable file instead of overwriting someone's records.
		DirAccess.rename_absolute(records_path, records_path + ".bad")
		push_warning("unreadable records, moved to %s.bad" % records_path)
		return
	best[STANDARD] = data.get("best", 0.0)  # files from before the categories: all standard
	best[BACK_EDGE] = data.get("best_back_edge", 0.0)
	best_time = best[category]
	recent = data.get("recent", [])
	recent_categories = data.get("recent_categories", [])
	recent_categories.resize(recent.size())
	for i in recent_categories.size():
		if recent_categories[i] == null:
			recent_categories[i] = STANDARD
	attempts = int(data.get("attempts", 0))
	last_time = recent[0] if recent else 0.0


func _save_records() -> void:
	if records_path == "":
		return
	var file := FileAccess.open(records_path, FileAccess.WRITE)
	if file == null:
		push_error("cannot write %s" % records_path)
		return
	file.store_string(JSON.stringify({"best": best[STANDARD], "best_back_edge": best[BACK_EDGE], "recent": recent,
		"recent_categories": recent_categories, "attempts": attempts}, "", true, true))  # full precision


## The category a lap would get if the timer started now (while waiting), else the lap's own.
func pending_category() -> String:
	if running:
		return category
	return BACK_EDGE if _low_z <= BACK_EDGE_Z else STANDARD


func _start() -> void:
	category = pending_category()
	best_time = best[category]
	running = true
	_armed = false
	_low_z = INF
	time = 0.0
	next_checkpoint = 0
	attempts += 1
	_save_records()
	started.emit()


## Training only (practice starts, mountain_v5): run the timer from lap time t, as if the
## lap had started t seconds ago. Not a lap attempt: nothing is counted or saved. Its
## time can't become the PB either: the AI's trainer ignores these laps for records.
func start_at(t: float, lap_category := STANDARD) -> void:
	category = lap_category
	best_time = best[category]
	running = true
	_armed = false
	time = t
	next_checkpoint = 0
	_flipped = 0.0


func _finish() -> void:
	var t := time
	var new_pb: bool = best[category] == 0.0 or t < best[category]
	last_time = t
	if new_pb:
		best[category] = t
	best_time = best[category]
	recent.push_front(t)
	recent.resize(mini(recent.size(), RECENT_KEPT))
	recent_categories.push_front(category)
	recent_categories.resize(recent.size())
	_save_records()
	_stop()
	truck.reset_to(_spawn)
	finished.emit(t, new_pb)


func _stop() -> void:
	running = false
	_armed = false  # wait until the truck is really back in the spawn area
	_low_z = INF
	_flipped = 0.0
	next_checkpoint = 0


func _on_manual_reset() -> void:
	if running:
		aborted.emit("back to start")
	_stop()


## Truck origin inside the area's first shape: box (full 3D) or cylinder (ground plan only).
func _inside(area: Area3D, pos: Vector3) -> bool:
	var cs: CollisionShape3D = area.get_child(0)
	var p := _box(area, pos)
	if cs.shape is BoxShape3D:
		var half: Vector3 = cs.shape.size * 0.5
		return absf(p.x) <= half.x and absf(p.y) <= half.y and absf(p.z) <= half.z
	return Vector2(p.x, p.z).length() <= cs.shape.radius


## pos in the frame of the area's first shape (spawn area: x across, z toward the exit).
func _box(area: Area3D, pos: Vector3) -> Vector3:
	var cs: CollisionShape3D = area.get_child(0)
	return cs.global_transform.affine_inverse() * pos
