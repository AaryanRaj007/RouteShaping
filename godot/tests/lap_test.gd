## Track and lap logic, headless: a simple path follower drives full laps, then the
## respawn rules and the saved records are checked.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/lap_test.gd
## Add  -- --trace  to print the drive every 5 s.
extends SceneTree

const LapManager = preload("res://scripts/lap_manager.gd")
const DT := 1.0 / 60.0
const RECORDS := "user://lap_test_records.json"

var _scene: Node
var _truck: RigidBody3D
var _laps: LapManager
var _path: Curve3D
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
	_scene = load("res://scenes/track.tscn").instantiate()
	_truck = _scene.get_node("Truck")
	_truck.player_controlled = false
	_laps = _scene.get_node("LapManager")
	_laps.records_path = RECORDS
	_events.clear()
	_laps.started.connect(func(): _events.append("start"))
	_laps.finished.connect(func(t, pb): _events.append("finish %.2f %s" % [t, pb]))
	_laps.aborted.connect(func(r): _events.append("abort " + r))
	await physics_frame  # so every load joins the world at the same point of a tick
	root.add_child(_scene)
	await _ticks(90)


func _ticks(n: int) -> void:
	for i in n:
		await physics_frame


## Pure pursuit along the path; returns false if it gets stuck or runs out of time.
func _drive_lap(speed_kmh: float, trace: bool) -> Dictionary:
	var info := {"done": false, "max_tilt": 0.0, "max_off": 0.0, "stuck_at": -1.0, "surfaces": {}, "air": 0.0}
	var offset := _path.get_closest_offset(_truck.global_position)
	var done_before := _events.size()
	var slow := 0.0
	for i in int(400.0 / DT):
		# Track progress forward only, so start and finish lanes can't confuse it.
		var best := offset
		var best_d := INF
		for k in range(0, 40):
			var s := offset + k * 0.5
			var d := _path.sample_baked(s).distance_squared_to(_truck.global_position)
			if d < best_d:
				best_d = d
				best = s
		offset = best
		var target := _path.sample_baked(offset + 11.0)
		var local := _truck.to_local(target)
		_truck.steer = clampf(atan2(local.x, local.z) * 3.0, -1.0, 1.0)
		var want := speed_kmh / 3.6
		var bend := _path.sample_baked(offset + 25.0) - _path.sample_baked(offset + 15.0)
		var now := _path.sample_baked(offset + 8.0) - _path.sample_baked(offset)
		if Vector2(bend.x, bend.z).angle_to(Vector2(now.x, now.z)) > 0.25:
			want *= 0.7
		var v: float = _truck.forward_speed()
		_truck.throttle = clampf((want - v) * 0.6, 0.0, 1.0)
		_truck.brake_input = 1.0 if v > want + 3.0 else 0.0
		await physics_frame
		var off := Vector2(_path.sample_baked(offset).x - _truck.global_position.x, _path.sample_baked(offset).z - _truck.global_position.z).length()
		var tilt := rad_to_deg(acos(clampf(_truck.global_basis.y.y, -1.0, 1.0)))
		if _laps.running:
			info.max_off = maxf(info.max_off, off)
			info.max_tilt = maxf(info.max_tilt, tilt)
			var contacts := 0
			for w in 4:
				if _truck.wheel_contact[w]:
					contacts += 1
					var name: String = _truck.SURFACE_NAMES[_truck.wheel_surface[w]]
					info.surfaces[name] = info.surfaces.get(name, 0) + 1
			if contacts == 0:
				info.air += DT
		if trace and i % 300 == 0:
			print("    t %5.1f  s %6.1f  pos %s  %3d km/h  off %4.1f  tilt %4.1f  gear %d" % [i * DT, offset, _truck.global_position.round(), v * 3.6, off, tilt, _truck.gear])
		slow = slow + DT if v < 1.0 and i > 200 else 0.0
		if slow > 6.0:
			info.stuck_at = offset
			break
		if _events.size() > done_before and _events[-1] != "start":
			info.done = str(_events[-1]).begins_with("finish")
			break
	_truck.throttle = 0.0
	_truck.brake_input = 0.0
	_truck.steer = 0.0
	return info


## First mud pixel along the path.
func _mud_spot() -> Vector2:
	var terrain: Node = _scene.get_node("Terrain3D")
	for i in int(_path.get_baked_length()):
		var p := _path.sample_baked(i)
		if int(terrain.data.get_texture_id(p).x) == 3:
			var q := _path.sample_baked(i + 4.0)
			return Vector2(q.x, q.z)
	return Vector2()


func _teleport(xf: Transform3D, ticks := 20) -> void:
	_truck.reset_to(xf)
	await _ticks(ticks)


func _at(area: Area3D) -> Transform3D:
	return Transform3D(area.global_basis, area.global_position + Vector3(0, 1.2, 0))


func _run() -> void:
	var trace := "--trace" in OS.get_cmdline_user_args()
	await process_frame
	_clear()
	_path = load("res://terrain_data/track1_path.res")
	await _load()
	var spawn := _truck.global_transform

	print("--- at the spawn")
	_check(not _laps.running and _events.is_empty(), "timer not running while in the spawn area")
	_check(_truck.wheel_contact == PackedByteArray([1, 1, 1, 1]), "all wheels on the terrain")
	_check(_truck.wheel_surface == PackedInt32Array([0, 0, 0, 0]), "spawn surface is dirt")
	var rest := _truck.global_position

	print("--- surface from the terrain texture")
	for spot in [["grass", Vector2(40, -135)], ["rock", Vector2()], ["mud", Vector2()], ["dirt", Vector2()]]:
		var at: Vector2 = spot[1]
		if spot[0] == "rock":  # the rocky section of the path
			var q := _path.sample_baked(_path.get_closest_offset(Vector3(46, 31, 144)))
			at = Vector2(q.x, q.z)
		elif spot[0] == "mud":
			at = _mud_spot()
		elif spot[0] == "dirt":
			var p := _path.sample_baked(60.0)
			at = Vector2(p.x, p.z)
		var ground: float = _scene.get_node("Terrain3D").data.get_height(Vector3(at.x, 0, at.y))
		await _teleport(Transform3D(Basis(), Vector3(at.x, ground + 1.1, at.y)), 6)
		var want: int = _truck.SURFACE_NAMES.find(spot[0])
		_check(want in _truck.wheel_surface, "%s: wheels read %s, tread forward bite %.2f" % [
			spot[0], Array(_truck.wheel_surface).map(func(i): return _truck.SURFACE_NAMES[i]), _truck.wheel_bite_long[0]])
	await _load()
	_clear()
	await _load()

	print("--- full lap, scripted driver, 35 km/h")
	var lap := await _drive_lap(35.0, trace)
	print("    time %.2f s, max off path %.1f m, max tilt %.0f deg, airborne %.1f s, wheel-ticks per surface %s" % [
		_laps.last_time, lap.max_off, lap.max_tilt, lap.air, lap.surfaces])
	_check(lap.done, "lap finished%s" % ("" if lap.done else " (events %s, stuck at s=%.0f)" % [_events, lap.stuck_at]))
	if not lap.done:
		_finish_test()
		return
	_check(_events[0] == "start", "timer started on leaving the spawn area")
	_check(not _laps.running, "timer stopped at the goal")
	await _ticks(30)
	_check(_truck.global_position.distance_to(rest) < 0.3 and _truck.linear_velocity.length() < 0.2 and _truck.global_basis.y.y > 0.99,
		"truck back at the spawn, still and upright (%.2f m, %.2f m/s)" % [_truck.global_position.distance_to(rest), _truck.linear_velocity.length()])
	_check(_laps.best_time == _laps.last_time and _laps.best_time > 60.0, "PB set: %.2f s" % _laps.best_time)
	var first := _laps.best_time

	print("--- reload the scene: records come back")
	await _load()
	_check(is_equal_approx(_laps.best_time, first) and _laps.attempts == 1 and _laps.recent.size() == 1, "PB, attempts and recent times loaded from disk")

	print("--- same inputs again (determinism)")
	lap = await _drive_lap(35.0, false)
	_check(lap.done and absf(_laps.last_time - first) < 0.001, "same lap time: %.3f vs %.3f" % [_laps.last_time, first])

	print("--- a slower lap keeps the PB")
	await _ticks(60)
	lap = await _drive_lap(28.0, false)
	_check(lap.done and _laps.last_time > first and is_equal_approx(_laps.best_time, first) and _laps.recent.size() == 3,
		"last %.2f s, PB still %.2f s" % [_laps.last_time, _laps.best_time])

	print("--- rules")
	await _ticks(60)
	_events.clear()
	await _teleport(_at(_scene.get_node("Checkpoint1")), 40)
	await _teleport(_at(_scene.get_node("GoalArea")), 40)
	_check(_laps.running and _laps.next_checkpoint == 1 and _laps.last_time > 0.0, "goal does not count with checkpoints missing")
	_laps.respawn("test")
	await _ticks(60)
	var out := spawn.translated(Vector3(15, 0.5, 0))
	_events.clear()
	await _teleport(out)
	await _teleport(Transform3D(Basis(spawn.basis.z, PI), out.origin + Vector3(0, 2, 0)), 120)
	_check(_laps.running, "on its roof for 2 s: still running")
	await _ticks(120)
	_check("abort flipped" in _events and not _laps.running, "flipped more than 3 s: respawned, no time")
	await _ticks(60)
	_events.clear()
	await _teleport(out)
	await _teleport(Transform3D(spawn.basis, Vector3(0, -40, 0)), 5)
	_check("abort fell off the map" in _events, "fell off the map: respawned")
	await _ticks(60)
	_events.clear()
	_laps.time_limit = 1.0
	await _teleport(out, 90)
	_check("abort time limit" in _events, "over the time limit: respawned")
	_laps.time_limit = 300.0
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
	_check(_laps.recent.size() == 3, "none of those recorded a time")
	_finish_test()


## The records file of either physics version (lap_manager.gd adds _pro_v1 under pro).
func _clear() -> void:
	DirAccess.remove_absolute(RECORDS)
	DirAccess.remove_absolute(RECORDS.get_basename() + "_pro_v1.json")


func _finish_test() -> void:
	_clear()
	print("RESULT: %s" % ("FAIL" if _failed else "PASS"))
	quit(1 if _failed else 0)
