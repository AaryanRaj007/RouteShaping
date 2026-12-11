## Ghost (scripts/ghost.gd), headless:
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/ghost_test.gd
## 1. Training path: in headless mountain_rl the ghost removes itself, so none of it runs.
##    (Without --headless the same test checks it is there, as for watch.py.)
## 2. No collision: the 5 copies hold no bodies or shapes, and a truck drives straight through one.
## 3. A timed lap becomes a ghost, is saved next to the records file and loaded at start.
## 4. The gap: + behind, - ahead, none far off the ghost's path.
## 5. Top 5: ghost 1 (the PB) green, 2-5 blue; they fill in, a faster lap replaces the
##    slowest and re-sorts, H cycles all / PB only / off, the old single ghost file migrates.
## Training speed: python/bench_rl.py --combos 3x8 before and after (see docs/rl.md).
extends SceneTree

const RECORDS := "user://ghost_test_records.json"
const GHOST_FILE := "user://ghost_test_records_ghosts.json"
const OLD_FILE := "user://ghost_test_records_ghost.json"

var _failed := false


func _initialize() -> void:
	_run()


func _check(ok: bool, text: String) -> void:
	print("%s  %s" % ["PASS" if ok else "FAIL", text])
	_failed = _failed or not ok


func _mountain() -> Node:
	var m: Node = load("res://scenes/mountain.tscn").instantiate()
	m.get_node("Ghost").force = true
	m.get_node("LapManager").records_path = RECORDS
	m.get_node("Truck").player_controlled = false
	root.add_child(m)
	await physics_frame
	await process_frame  # the ghost loads its file deferred
	return m


func _run() -> void:
	await process_frame
	for f in [RECORDS, GHOST_FILE, OLD_FILE]:
		if FileAccess.file_exists(f):
			DirAccess.remove_absolute(f)

	# 1. training path
	var rl: Node = load("res://scenes/mountain_rl.tscn").instantiate()
	rl.get_node("Sync").free()
	rl.agents = 1
	root.add_child(rl)
	for i in 3:
		await physics_frame
	if DisplayServer.get_name() == "headless":
		_check(not rl.has_node("Mountain/Ghost"), "headless mountain_rl: the ghost removed itself")
		_check(not rl.get_node("Mountain/TrackHUD")._gap.visible, "headless mountain_rl: HUD runs without it, no gap shown")
	else:  # run without --headless: the watch.py case
		_check(rl.has_node("Mountain/Ghost"), "windowed mountain_rl (watch.py): the ghost is there")
	rl.free()

	# 2. no collision
	var m: Node = await _mountain()
	var ghost: Node3D = m.get_node("Ghost")
	var truck: RigidBody3D = m.get_node("Truck")
	var laps: Node = m.get_node("LapManager")
	var solid := ghost.find_children("*", "CollisionObject3D", true, false) + ghost.find_children("*", "CollisionShape3D", true, false)
	var meshes := ghost.find_children("*", "MeshInstance3D", true, false)
	_check(solid.is_empty() and meshes.size() > 0, "5 ghost copies: %d meshes, %d collision bodies or shapes" % [meshes.size(), solid.size()])
	var copies := range(5).map(func(i): return ghost.view(i).find_children("*", "MeshInstance3D", true, false).size())
	_check(copies.min() > 0 and copies.min() == copies.max(), "each of the 5 copies is a whole truck model: %s meshes" % [copies])

	var fwd := Vector3(truck.global_basis.z.x, 0, truck.global_basis.z.z).normalized()
	var terrain: Node = m.get_node("Terrain3D")
	var lift: float = truck.global_position.y - terrain.data.get_height(truck.global_position)
	var at: Vector3 = truck.global_position + fwd * 20.0
	at.y = terrain.data.get_height(at) + lift
	var q := truck.global_basis.get_rotation_quaternion()
	var parked := []
	for i in 600:
		parked.append([at.x, at.y, at.z, q.x, q.y, q.z, q.w, 0, 0, 0, 0, 0, 0])
	ghost.ghosts = [{"time": 999.0, "hz": 30.0, "frames": parked}]  # a ghost standing 20 m ahead
	var start_pos := [Vector3.INF]  # lambdas capture locals by value: hold it in an array
	laps.started.connect(func(): start_pos[0] = truck.global_position)
	truck.throttle = 1.0
	var closest := INF
	var seen := false
	var worst_drop := 0.0
	var v_before := 0.0
	var passed := false
	for i in 60 * 8:
		await physics_frame
		var v: float = truck.forward_speed()
		if laps.running:
			worst_drop = maxf(worst_drop, v_before - v)
			var d := truck.global_position.distance_to(ghost.view(0).global_position)
			if d < closest:
				closest = d
				seen = ghost.view(0).visible
			passed = passed or (truck.global_position - at).dot(fwd) > 10.0
		v_before = v
		if passed and laps.time > 3.0:
			break
	_check(closest < 1.5 and seen, "truck drove through the visible ghost (closest %.2f m)" % closest)
	_check(passed and worst_drop < 1.5, "and on past it without a bump (worst speed drop %.2f m/s in one step)" % worst_drop)

	# 3. record, save, load
	_check(laps.running, "lap timer running")
	var frames_before: int = ghost._rec.size()
	laps._finish()  # end the lap here as if at the summit
	var t: float = laps.last_time
	_check(ghost.ghosts.size() == 2 and ghost.ghosts[0].time == t and ghost.ghosts[0].frames.size() == frames_before, "the faster lap (%.2f s) became ghost 1, the parked one ghost 2" % t)
	_check(absi(frames_before - (int(t * 30.0) + 1)) <= 1, "recorded at 30 Hz from the timer start: %d frames for %.2f s" % [frames_before, t])
	var f0: Array = ghost.ghosts[0].frames[0]
	_check(Vector3(f0[0], f0[1], f0[2]).distance_to(start_pos[0]) < 0.01, "first frame is where the timer started")
	_check(FileAccess.file_exists(GHOST_FILE), "saved next to the records: " + GHOST_FILE)
	m.free()
	m = await _mountain()
	ghost = m.get_node("Ghost")
	laps = m.get_node("LapManager")
	_check(ghost.ghosts.size() == 2 and is_equal_approx(float(ghost.ghosts[0].time), t) and ghost.ghosts[0].frames.size() == frames_before, "loaded at start (2 ghosts)")

	# 4. gap
	var k := 60
	var f: Array = ghost.ghosts[0].frames[k]
	var p := Vector3(f[0], f[1], f[2])
	ghost._views[0].near = 0
	var behind: float = ghost.gap_at(p, k / 30.0 + 0.35)
	ghost._views[0].near = 0
	var ahead: float = ghost.gap_at(p, k / 30.0 - 0.20)
	ghost._views[0].near = 0
	var off: float = ghost.gap_at(p + Vector3(50, 0, 0), k / 30.0)
	_check(absf(behind - 0.35) < 0.01 and absf(ahead + 0.20) < 0.01 and is_nan(off), "gap %+.2f s behind, %+.2f s ahead, none 50 m off the path" % [behind, ahead])

	# 5. top 5
	var tints := range(5).map(func(i): return ghost._views[i].materials[0].albedo_color)
	_check(tints[0].g > tints[0].b and range(1, 5).all(func(i): return tints[i].b > tints[i].g), "ghost 1 green %s, ghosts 2-5 blue %s" % [tints[0], tints[1]])
	var base: Array = ghost.ghosts[0].frames
	var lap_of := func(time: float, shift: float) -> Dictionary:  # a lap along the saved one, moved sideways
		var fr: Array = base.map(func(x): var y: Array = x.duplicate(); y[0] += shift; return y)
		return {"time": time, "hz": 30.0, "frames": fr}
	ghost.ghosts = []
	laps.start_at(1.0)
	var counts := []
	for lt in [30.0, 28.0, 32.0, 27.0, 29.0]:
		ghost.add(lap_of.call(lt, lt - 28.0))
		await process_frame
		counts.append(range(5).filter(func(i): return ghost.view(i).visible).size())
	_check(counts == [1, 2, 3, 4, 5], "ghosts fill in one per lap: visible %s" % [counts])
	var kept := func(): return ghost.ghosts.map(func(g): return g.time)
	_check(kept.call() == [27.0, 28.0, 29.0, 30.0, 32.0], "sorted fastest first: %s" % [kept.call()])
	_check(not ghost.add(lap_of.call(33.0, 0.0)) and kept.call() == [27.0, 28.0, 29.0, 30.0, 32.0], "a lap slower than all 5 stays out")
	_check(ghost.add(lap_of.call(26.0, -2.0)) and kept.call() == [26.0, 27.0, 28.0, 29.0, 30.0], "a new PB (26 s) goes in first, the slowest (32 s) drops out: %s" % [kept.call()])
	await process_frame
	var x0: float = ghost.view(0).global_position.x
	var want: float = ghost.ghosts[0].frames[mini(roundi(laps.time * 30.0), base.size() - 1)][0]  # the 26 s lap is 1 m left of the 27 s one
	_check(absf(x0 - want) < 0.4 and ghost._views[0].tint == ghost.PB_TINT, "the green copy shows the new PB lap (x %.2f, expected %.2f)" % [x0, want])
	var shown := []
	for press in 3:
		var key := InputEventKey.new()
		key.pressed = true
		key.physical_keycode = KEY_H
		ghost._unhandled_input(key)
		await process_frame
		shown.append(range(5).filter(func(i): return ghost.view(i).visible).size())
	_check(shown == [1, 0, 5], "H: PB only, off, all again (visible %s)" % [shown])
	m.free()

	# migration: only the old single ghost file there
	DirAccess.remove_absolute(GHOST_FILE)
	var old_lap := {"time": 41.5, "hz": 30.0, "frames": parked.slice(0, 10)}
	FileAccess.open(OLD_FILE, FileAccess.WRITE).store_string(JSON.stringify(old_lap))
	m = await _mountain()
	ghost = m.get_node("Ghost")
	_check(ghost.ghosts.size() == 1 and is_equal_approx(float(ghost.ghosts[0].time), 41.5) and FileAccess.file_exists(GHOST_FILE),
		"the old single ghost became ghost 1 and was saved in the new file")
	m.free()

	for file in [RECORDS, GHOST_FILE, OLD_FILE]:
		DirAccess.remove_absolute(file)
	print("RESULT: ", "FAIL" if _failed else "PASS")
	quit(1 if _failed else 0)
