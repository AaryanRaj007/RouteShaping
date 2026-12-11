## Mountain scene, headless: lap rules, then a simple path follower drives each route
## found by tools/check_mountain.py up to the summit (the physics proof of that search).
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/mountain_test.gd
## Add  -- --trace  to print the drive every 5 s.
extends SceneTree

const LapManager = preload("res://scripts/lap_manager.gd")
const DT := 1.0 / 60.0
const RECORDS := "user://mountain_test_records.json"
const ROUTES := "res://terrain_data/mountain_routes.json"

var _scene: Node
var _truck: RigidBody3D
var _laps: LapManager
var _failed := false
var _events: Array = []


func _initialize() -> void:
	_run()


func _check(ok: bool, text: String) -> void:
	print("%s  %s" % ["PASS" if ok else "FAIL", text])
	_failed = _failed or not ok


func _load() -> void:
	if _scene:
		_scene.free()
	_scene = load("res://scenes/mountain.tscn").instantiate()
	_truck = _scene.get_node("Truck")
	_truck.player_controlled = false
	_laps = _scene.get_node("LapManager")
	_laps.records_path = RECORDS
	_events.clear()
	_laps.started.connect(func(): _events.append("start"))
	_laps.finished.connect(func(t, pb): _events.append("finish %.2f %s" % [t, pb]))
	_laps.aborted.connect(func(r): _events.append("abort " + r))
	await physics_frame
	root.add_child(_scene)
	await _ticks(90)


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


func _teleport(xf: Transform3D, ticks := 20) -> void:
	_truck.reset_to(xf)
	await _ticks(ticks)


## The route as a curve, corners of the search grid rounded off.
func _curve(points: Array) -> Curve3D:
	var curve := Curve3D.new()
	for i in points.size():
		var sum := Vector3.ZERO
		var count := 0
		for k in range(maxi(i - 3, 0), mini(i + 4, points.size())):
			sum += Vector3(points[k][0], points[k][1], points[k][2])
			count += 1
		curve.add_point(sum / count)
	var end: Array = points[-1]
	curve.add_point(Vector3(end[0], end[1], end[2]))
	return curve


## Pure pursuit. Stops when the lap ends, or after 6 s without 1 m of progress.
func _drive(path: Curve3D, speed_kmh: float, trace: bool) -> Dictionary:
	var info := {"done": false, "max_tilt": 0.0, "max_off": 0.0, "stuck": Vector3.INF}
	var offset := 0.0
	var best_offset := 0.0
	var since := 0.0
	var before := _events.size()
	for i in int(400.0 / DT):
		var nearest := offset
		var best_d := INF
		for k in 40:
			var s := offset + k * 0.5
			var d := Vector2(path.sample_baked(s).x - _truck.global_position.x, path.sample_baked(s).z - _truck.global_position.z).length_squared()
			if d < best_d:
				best_d = d
				nearest = s
		offset = nearest
		var local := _truck.to_local(path.sample_baked(offset + 9.0))
		_truck.steer = clampf(atan2(local.x, local.z) * 3.0, -1.0, 1.0)
		var want := speed_kmh / 3.6
		var v: float = _truck.forward_speed()
		_truck.throttle = clampf((want - v) * 0.8, 0.0, 1.0)
		_truck.brake_input = clampf((v - want - 1.0) * 0.4, 0.0, 1.0)
		await physics_frame
		if _events.size() > before and str(_events[-1]) != "start":
			info.done = str(_events[-1]).begins_with("finish")
			break
		var on := path.sample_baked(offset)
		var off := Vector2(on.x - _truck.global_position.x, on.z - _truck.global_position.z).length()
		info.max_off = maxf(info.max_off, off)
		info.max_tilt = maxf(info.max_tilt, rad_to_deg(acos(clampf(_truck.global_basis.y.y, -1.0, 1.0))))
		if trace and i % 300 == 0:
			print("    t %5.1f  s %5.1f  pos %s  %3d km/h  off %4.1f  tilt %4.1f  on %s" % [i * DT, offset, _truck.global_position.round(), v * 3.6, off, info.max_tilt, _truck.SURFACE_NAMES[_truck.wheel_surface[0]]])
		since += DT
		if offset > best_offset + 1.0:
			best_offset = offset
			since = 0.0
		if since > 6.0:
			info.stuck = _truck.global_position
			break
	_truck.throttle = 0.0
	_truck.brake_input = 0.0
	_truck.steer = 0.0
	return info


func _run() -> void:
	var trace := "--trace" in OS.get_cmdline_user_args()
	await process_frame
	DirAccess.remove_absolute(RECORDS)
	await _load()
	var spawn := _truck.global_transform
	var rest := _truck.global_position
	var summit: Area3D = _scene.get_node("SummitArea")
	var top := Transform3D(spawn.basis, summit.global_position + Vector3(0, 1.2, 0))
	var out := spawn.translated(spawn.basis.z * 20.0 + Vector3(0, 12, 0))  # outside the start area

	_check(_scene.get_node("ChaseCamera").get_child_count() == 0, "headless: no graphics settings, sound or labels are created")
	print("--- timer")
	_check(not _laps.running and _events.is_empty(), "not running while in the spawn area")
	_check(_truck.wheel_contact == PackedByteArray([1, 1, 1, 1]), "all wheels on the ground")
	_truck.throttle = 0.6
	for i in 600:
		await physics_frame
		if _laps.running:
			break
	_truck.throttle = 0.0
	var left := _truck.global_position - rest
	_check(_laps.running and _events == ["start"], "starts when the truck leaves the spawn area (%.1f m from the start)" % left.length())
	await _ticks(60)
	await _teleport(top, 5)
	_check(not _laps.running and _laps.last_time > 0.0 and _laps.best_time == _laps.last_time, "stops at the summit, time %.2f s, PB set" % _laps.last_time)
	await _ticks(60)
	_check(_truck.global_position.distance_to(rest) < 0.3 and _truck.linear_velocity.length() < 0.2 and _truck.global_basis.y.y > 0.98,
		"back at the spawn, still and upright (%.2f m, %.2f m/s)" % [_truck.global_position.distance_to(rest), _truck.linear_velocity.length()])
	var first := _laps.best_time

	print("--- records")
	await _load()
	_check(is_equal_approx(_laps.best_time, first) and _laps.attempts == 1 and _laps.recent.size() == 1, "PB, attempts and recent times loaded from disk")
	await _teleport(out, 400)
	await _teleport(top, 5)
	_check(_laps.recent.size() == 2 and _laps.last_time > first and is_equal_approx(_laps.best_time, first), "a slower run keeps the PB")

	print("--- respawn rules")
	await _ticks(60)
	_events.clear()
	await _teleport(out)
	# Roof down on the flat summit plateau, just outside the goal circle.
	await _teleport(Transform3D(Basis(spawn.basis.z, PI), top.origin + Vector3(9, 2, 0)), 120)
	_check(_laps.running, "on its roof for 2 s: still running")
	await _ticks(180)
	_check("abort flipped" in _events and not _laps.running, "flipped more than 3 s: respawned, no time")
	await _ticks(60)
	_events.clear()
	await _teleport(out)
	await _teleport(Transform3D(spawn.basis, Vector3(0, -40, 0)), 5)
	_check("abort fell off the map" in _events, "below the minimum height: respawned")
	await _ticks(60)
	_events.clear()
	_check(_laps.time_limit == 480.0, "time limit is 8 minutes")
	_laps.time_limit = 1.0
	await _teleport(out, 90)
	_check("abort time limit" in _events, "over the time limit: respawned")
	_laps.time_limit = 480.0
	await _ticks(60)
	_events.clear()
	await _teleport(out)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_BACKSPACE
	key.pressed = true
	_truck.player_controlled = true
	_truck._unhandled_input(key)
	await _ticks(30)
	_truck.player_controlled = false
	_check("abort back to start" in _events and not _laps.running, "Backspace: back to the spawn, no time")
	_check(_laps.recent.size() == 2, "none of those recorded a time")

	var routes: Array = JSON.parse_string(FileAccess.get_file_as_string(ROUTES))
	var climbed := 0
	for r in routes.size():
		print("--- drive route %d, %.0f m" % [r + 1, routes[r].length])
		await _load()
		var info := await _drive(_curve(routes[r].points), 18.0, trace)
		if info.done:
			climbed += 1
			print("    summit reached in %.1f s, max tilt %.0f deg, max off the line %.1f m" % [_laps.last_time, info.max_tilt, info.max_off])
		else:
			print("    NOT reached: %s at %s, max tilt %.0f deg, max off the line %.1f m" % [
				_events, info.stuck.round(), info.max_tilt, info.max_off])
	_check(climbed >= 2, "%d of %d routes driven to the summit (at least 2 needed)" % [climbed, routes.size()])
	DirAccess.remove_absolute(RECORDS)
	print("RESULT: %s" % ("FAIL" if _failed else "PASS"))
	quit(1 if _failed else 0)
