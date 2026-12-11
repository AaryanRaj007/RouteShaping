## Record categories (lap_manager.gd, track_hud.gd, ghost.gd): two real laps moved along
## kinematically through scenes/mountain.tscn, as replay_check.gd does.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/category_test.gd -- --back=<replay.json> --standard=<replay.json>
## back: a back-edge lap (the 25.917 s swarm record); standard: a standard one (v4ft's 26.267 s).
extends SceneTree

const RECORDS := "user://category_test_records.json"
const GHOSTS := "user://category_test_records_ghosts.json"
const LapManager = preload("res://scripts/lap_manager.gd")

var _fails := 0


func _initialize() -> void:
	_run()


func _check(ok: bool, what: String) -> void:
	print("%s  %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		_fails += 1


func _run() -> void:
	await process_frame
	var args := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else ""
	for f in [RECORDS, GHOSTS]:
		if FileAccess.file_exists(f):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(f))
	var back = JSON.parse_string(FileAccess.get_file_as_string(args.back))
	var standard = JSON.parse_string(FileAccess.get_file_as_string(args.standard))

	var m := await _scene()
	var laps: LapManager = m.get_node("LapManager")
	var ghost = m.get_node("Ghost")
	var hud = m.get_node("TrackHUD")
	_check(laps.pending_category() == LapManager.STANDARD, "waiting at the spawn: standard")

	var t := await _drive(m, back, func(): _check(laps.pending_category() == LapManager.BACK_EDGE, "at the back edge, before the timer: the HUD's category is back edge"))
	_check(laps.category == LapManager.BACK_EDGE and absf(t - back.summit_time) < 0.15, "back-edge lap: category %s, %.3f s" % [laps.category, t])
	_check(is_equal_approx(laps.best[LapManager.BACK_EDGE], t) and laps.best[LapManager.STANDARD] == 0.0, "its PB is the back-edge PB only")
	await process_frame
	var text: String = hud._times.text
	_check(text.contains("PB back edge 0:%05.2f" % t) and text.contains("PB standard --"), "HUD shows both PBs")

	var t2 := await _drive(m, standard, Callable())
	_check(laps.category == LapManager.STANDARD and absf(t2 - standard.summit_time) < 0.15, "standard lap: category %s, %.3f s" % [laps.category, t2])
	_check(is_equal_approx(laps.best[LapManager.STANDARD], t2) and is_equal_approx(laps.best[LapManager.BACK_EDGE], t), "each category keeps its own PB")
	_check(ghost.of_category(LapManager.BACK_EDGE).size() == 1 and ghost.of_category(LapManager.STANDARD).size() == 1, "one ghost per category")
	_check(laps.recent_categories == [LapManager.STANDARD, LapManager.BACK_EDGE], "recent laps carry their category")

	# The standard lap races the standard ghost only: the ghost shown is the standard lap.
	(m.get_node("Truck") as RigidBody3D).global_position = laps.spawn_origin() + Vector3(0, 1, 0)  # out of the summit area
	await physics_frame
	laps.start_at(10.0, LapManager.STANDARD)
	await process_frame  # emitted before the nodes' _process: one more for the ghost to draw
	await process_frame
	var g: Array = ghost.of_category(LapManager.STANDARD)[0].frames[300]
	_check(ghost.view(0).visible and ghost.view(0).global_position.distance_to(Vector3(g[0], g[1], g[2])) < 0.5, "a standard lap shows the standard ghost")
	laps.start_at(10.0, LapManager.BACK_EDGE)
	await process_frame
	await process_frame
	var gb: Array = ghost.of_category(LapManager.BACK_EDGE)[0].frames[300]
	_check(ghost.view(0).global_position.distance_to(Vector3(gb[0], gb[1], gb[2])) < 0.5 and not ghost.view(1).visible, "a back-edge lap shows the back-edge ghost only")
	m.free()

	var m2 := await _scene()  # reload from disk
	var laps2: LapManager = m2.get_node("LapManager")
	_check(is_equal_approx(laps2.best[LapManager.BACK_EDGE], t) and is_equal_approx(laps2.best[LapManager.STANDARD], t2), "both PBs loaded from disk")
	await process_frame
	await process_frame
	_check(m2.get_node("Ghost").ghosts.size() == 2, "both ghosts loaded from disk")
	m2.free()
	# A records file from before the categories: its PB is the standard PB.
	var old := FileAccess.open(RECORDS, FileAccess.WRITE)
	old.store_string(JSON.stringify({"best": 30.5, "recent": [30.5, 31.0], "attempts": 4}))
	old.close()
	var m3 := await _scene()
	var laps3: LapManager = m3.get_node("LapManager")
	_check(laps3.best[LapManager.STANDARD] == 30.5 and laps3.best[LapManager.BACK_EDGE] == 0.0 and laps3.recent_categories == [LapManager.STANDARD, LapManager.STANDARD], "old records file: all standard")
	m3.free()
	print("RESULT: %s" % ("PASS" if _fails == 0 else "FAIL (%d)" % _fails))
	quit(1 if _fails else 0)


func _scene() -> Node:
	var m: Node = load("res://scenes/mountain.tscn").instantiate()
	m.get_node("Ghost").force = true
	m.get_node("LapManager").records_path = RECORDS
	root.add_child(m)
	var truck: RigidBody3D = m.get_node("Truck")
	truck.player_controlled = false
	truck.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	truck.freeze = true
	await physics_frame
	return m


## Moves the truck along a replay until the summit; on_start runs once before the timer starts.
func _drive(m: Node, data: Dictionary, before_start: Callable) -> float:
	var laps: LapManager = m.get_node("LapManager")
	var truck: RigidBody3D = m.get_node("Truck")
	var frames: Array = data.frames
	var dt: float = data.dt
	var done := [-1.0]
	var on_finish := func(t, _pb): done[0] = t
	laps.finished.connect(on_finish)
	var asked := false
	for s in int(ceil((frames.size() - 1) * dt * 60.0)) + 2:
		var f := s / 60.0 / dt
		var i := mini(int(f), frames.size() - 2)
		var a: Array = frames[i]
		var b: Array = frames[i + 1]
		var w := clampf(f - i, 0.0, 1.0)
		var q := Quaternion(a[3], a[4], a[5], a[6]).slerp(Quaternion(b[3], b[4], b[5], b[6]), w)
		truck.global_transform = Transform3D(Basis(q), Vector3(a[0], a[1], a[2]).lerp(Vector3(b[0], b[1], b[2]), w))
		await physics_frame
		if not asked and before_start.is_valid() and s == 10:
			asked = true
			before_start.call()
		if done[0] >= 0.0:
			break
	laps.finished.disconnect(on_finish)
	for k in 3:
		await physics_frame
	return done[0]
