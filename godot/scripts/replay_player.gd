## Plays back a record run saved during training (runs/<name>/replays/record_<step>.json).
##   tools/godot --path godot res://scenes/replay.tscn -- --replay=/full/path/record_123.json
## Without --replay: the newest record of any run. The lap timer runs on the replay
## as in the game (records are not touched). Loops; Space restarts.
extends Node3D

const PhysicsSelect = preload("res://scripts/physics_select.gd")

var _frames: Array = []
var _dt := 0.1
var _t := 0.0
var _truck: RigidBody3D


func _ready() -> void:
	var path := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--replay="):
			path = a.trim_prefix("--replay=")
	if path == "":
		path = _newest()
	var data = JSON.parse_string(FileAccess.get_file_as_string(path)) if path != "" else null
	var help: Label = $Mountain/HUD/Help
	if not data is Dictionary:
		help.text = "No replay found (%s). Pass -- --replay=/path/to/record.json" % path
		set_physics_process(false)
		return
	_frames = data.frames
	_dt = data.dt
	PhysicsSelect.set_version(data.get("physics", "classic"))  # the HUD shows the lap's physics (files without one: classic)
	help.text = "Replay %s (%s physics): summit in %.2f s, training step %d.   Space: restart   C: camera" % [
		path.get_file(), PhysicsSelect.version(), data.summit_time, data.step]
	print(help.text)
	$Mountain/LapManager.records_path = ""
	_truck = $Mountain/Truck
	_truck.player_controlled = false
	_truck.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	_truck.freeze = true


func _physics_process(dt: float) -> void:
	_t += dt
	var f := _t / _dt
	var i := mini(int(f), _frames.size() - 2)
	if f > _frames.size() + 30:  # 3 s on the last frame, then again
		_t = 0.0
	var a: Array = _frames[i]
	var b: Array = _frames[i + 1]
	var w := clampf(f - i, 0.0, 1.0)
	var q := Quaternion(a[3], a[4], a[5], a[6]).slerp(Quaternion(b[3], b[4], b[5], b[6]), w)
	_truck.global_transform = Transform3D(Basis(q), Vector3(a[0], a[1], a[2]).lerp(Vector3(b[0], b[1], b[2]), w))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.physical_keycode == KEY_SPACE:
		_t = 0.0


func _newest() -> String:
	var runs := ProjectSettings.globalize_path("res://").path_join("../runs").simplify_path()
	var best := ""
	var best_time := 0
	for run in DirAccess.get_directories_at(runs):
		var dir := runs.path_join(run).path_join("replays")
		for f in DirAccess.get_files_at(dir):
			var p := dir.path_join(f)
			if f.ends_with(".json") and FileAccess.get_modified_time(p) > best_time:
				best = p
				best_time = FileAccess.get_modified_time(p)
	return best
