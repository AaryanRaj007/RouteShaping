## Reward exploit test: drives the real training scene (one AI truck, real physics, real
## lap rules, the reward in scripts/rl_reward.gd) with scripted drivers, one full episode
## each, and checks that no exploit earns as much as climbing.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/rl_reward_test.gd
## Drivers: random actions; route climb (route 1 of mountain_routes.json); field route
## (the shortest way by the distance field, data/mountain_field_route.json); time route
## (the fastest line the time field is anchored to, data/mountain_time_route.json: shows
## the progress field's way up is really drivable); straight-up climb (start below the flag on the
## steepest line the truck can take, full throttle at the flag); ridge dash (what
## mountain_v1 learned: straight to the dead-end ridge at x -88, z -12, then park); and
## three exploits: circles, donuts (spin in place), and see-saw up and down a slope.
## Also: the fast term's slope, every summit beating every crash, and a summit reached on
## the roof counting as a crash (plus the same drop upright, as a control).
## Prints each term's total per driver.
##
## Then again with the PB memory on (mountain_v5: scripts/pb_memory.gd, the pb_gap and
## pb_beat terms), using runs/mountain_v5/pb or -- --pb_test=<dir>: the same exploits plus
## a PB follower; pb_gap's path independence; a practice (mid-lap) start, its lap timer
## and summit time; pb_beat; and every summit still beating every crash.
extends SceneTree

const PBMemory = preload("res://scripts/pb_memory.gd")

const Reward = preload("res://scripts/rl_reward.gd")
const ROUTES := "res://terrain_data/mountain_routes.json"
const FIELD_ROUTE := "res://data/mountain_field_route.json"
const TIME_ROUTE := "res://data/mountain_time_route.json"
const V1_RIDGE := Vector2(-88, -12)  # x, z where mountain_v1 parked, 195 m from the flag
const STEEP_RUNS := [40.0, 60.0, 80.0, 110.0]  # m from the flag where a straight-up climb may start

var _env: Node
var _ai: Node
var _failed := false


func _initialize() -> void:
	_run()


func _check(ok: bool, text: String) -> void:
	print("%s  %s" % ["PASS" if ok else "FAIL", text])
	_failed = _failed or not ok


## Load the training scene with one truck; optionally move its start (truck + spawn area).
func _load(start = null) -> void:
	if _env:
		_env.free()
	_env = load("res://scenes/mountain_rl.tscn").instantiate()
	_env.get_node("Sync").free()
	_env.agents = 1
	if start != null:
		_env.get_node("Mountain/Truck").transform = start
		_env.get_node("Mountain/SpawnArea").transform = Transform3D(start.basis, start.origin - start.basis.y * 0.9)
	await physics_frame
	root.add_child(_env)
	_ai = _env.ais[0]


## One episode with driver(frame) -> [throttle, steer], decided every action_repeat frames.
func _episode(driver: Callable) -> Dictionary:
	var result := {}
	var on_end := func(info):
		result.merge(info)
		result["end_pos"] = _ai.truck.global_position  # before the respawn moves it
		result["start_pos"] = _ai.reward_fn.start_pos
		result["start_lap"] = _ai.reward_fn.start_lap_time
		result["end_lap"] = _ai._lap_time
		var p0: Dictionary = _ai.reward_fn.potential(result.start_pos, result.start_lap)
		var p1: Dictionary = _ai.reward_fn.potential(result.end_pos, result.end_lap)
		result["phi_change"] = {}
		for k in p0:
			result.phi_change[k] = p1[k] - p0[k]
	_ai.episode_ended.connect(on_end)
	var frame := 0
	while result.is_empty():
		if frame % _env.action_repeat == 0 and not _ai._settling:
			var a: Array = driver.call(frame)
			_ai.drive(a[0], a[1])
		await physics_frame
		frame += 1
		if frame > 60 * 400:
			break
	_ai.episode_ended.disconnect(on_end)
	await physics_frame
	return result


## Pure pursuit along a route at a target speed (as in mountain_test.gd).
func _follower(points: Array, speed_kmh: float) -> Callable:
	var curve := Curve3D.new()
	for i in points.size():
		var sum := Vector3.ZERO
		var count := 0
		for k in range(maxi(i - 3, 0), mini(i + 4, points.size())):
			sum += Vector3(points[k][0], points[k][1], points[k][2])
			count += 1
		curve.add_point(sum / count)
	var state := {"offset": 0.0, "first": true}
	return func(_frame):
		var truck: RigidBody3D = _ai.truck
		var best := INF
		var nearest: float = state.offset
		var look := int(curve.get_baked_length() / 0.5) if state.first else 40  # a mid-lap start: search it all once
		state.first = false
		for k in look:
			var s: float = state.offset + k * 0.5
			var p := curve.sample_baked(s)
			var d := Vector2(p.x - truck.global_position.x, p.z - truck.global_position.z).length_squared()
			if d < best:
				best = d
				nearest = s
		state.offset = nearest
		var local: Vector3 = truck.to_local(curve.sample_baked(nearest + 9.0))
		var v: float = truck.forward_speed()
		var want := speed_kmh / 3.6
		var throttle := clampf((want - v) * 0.8, 0.0, 1.0) - clampf((v - want - 1.0) * 0.4, 0.0, 1.0)
		return [throttle, clampf(atan2(local.x, local.z) * 3.0, -1.0, 1.0)]


## mountain_v1's policy: straight to the ridge (25 km/h; at its 40 km/h this driver rolls), then stand still.
func _ridge_dash() -> Callable:
	var data = _env.get_node("Mountain/Terrain3D").data
	var from: Vector3 = _ai.truck.global_position
	var to := Vector3(V1_RIDGE.x, 0, V1_RIDGE.y)
	var points := []
	for k in 101:
		var p := from.lerp(to, k / 100.0)
		points.append([p.x, data.get_height(p), p.z])
	var follow := _follower(points, 25.0)
	var state := {"parked": false}
	return func(f):
		var at: Vector3 = _ai.truck.global_position
		state.parked = state.parked or Vector2(at.x - to.x, at.z - to.z).length() < 8.0
		return [0.0, 0.0] if state.parked else follow.call(f)


## Progress the reward pays for driving `metres` along a route from its start.
func _progress_along(points: Array, metres: float) -> float:
	var start := Vector3(points[0][0], points[0][1], points[0][2])
	var p := start
	var left := metres
	for q in points.slice(1):
		var b := Vector3(q[0], q[1], q[2])
		if p.distance_to(b) >= left:
			p = p.move_toward(b, left)
			break
		left -= p.distance_to(b)
		p = b
	return _ai.reward_fn.potential(p).progress_time - _ai.reward_fn.potential(start).progress_time


func _at_flag(throttle: float) -> Callable:
	return func(_frame):
		var local: Vector3 = _ai.truck.to_local(_ai.summit)
		return [throttle, clampf(atan2(local.x, local.z) * 3.0, -1.0, 1.0)]


## Straight lines to the flag that the truck should manage: steepest average grade first.
func _steep_starts() -> Array:
	var data = _env.get_node("Mountain/Terrain3D").data
	var flag: Vector3 = _ai.summit
	var lines := []
	for k in 48:
		var dir := Vector3(sin(k * TAU / 48.0), 0, cos(k * TAU / 48.0))
		var worst := 0.0
		for s in range(0, int(STEEP_RUNS[-1]), 2):
			var a: float = data.get_height(flag + dir * s)
			var b: float = data.get_height(flag + dir * (s + 2))
			worst = maxf(worst, rad_to_deg(atan(absf(a - b) / 2.0)))
			if float(s + 2) not in STEEP_RUNS:
				continue
			var at := flag + dir * (s + 2)
			at.y = b
			var avg := rad_to_deg(atan((flag.y - at.y) / (s + 2)))
			if worst > 39.0 or avg < 15.0:
				continue
			var n: Vector3 = data.get_normal(at)
			var fwd := (-dir - n * n.dot(-dir)).normalized()
			lines.append({"avg": avg, "worst": worst, "run": s + 2, "xf": Transform3D(Basis(n.cross(fwd), n, fwd), at + n * 1.0)})
	lines.sort_custom(func(x, y): return x.avg > y.avg)
	return lines


func _run() -> void:
	await process_frame
	PBMemory.dir = ""
	await _v4_suite()
	var dir := ProjectSettings.globalize_path("res://").path_join("../runs/mountain_v5/pb").simplify_path()
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--pb_test="):
			dir = a.trim_prefix("--pb_test=")
	if FileAccess.file_exists(dir.path_join("version.txt")):
		print("\n=== with the PB memory: %s" % dir)
		PBMemory.dir = dir
		await _pb_suite()
	else:
		_check(false, "PB memory folder %s missing (python/pb.py init, or -- --pb_test=<dir>)" % dir)
	print("RESULT: %s" % ("FAIL" if _failed else "PASS"))
	quit(1 if _failed else 0)


func _table(results: Dictionary) -> void:
	var first: Dictionary = results.values()[0]
	print("\n%-14s" % "term" + "".join(results.keys().map(func(k): return "%15s" % k.left(15))))
	for term in first.terms:
		print("%-14s" % term + "".join(results.values().map(func(r): return "%15.2f" % r.terms[term])))
	print("%-14s" % "TOTAL" + "".join(results.values().map(func(r): return "%15.2f" % r["return"])))
	print("%-14s" % "end" + "".join(results.values().map(func(r): return "%15s" % r.end)))
	print("%-14s" % "summit time" + "".join(results.values().map(func(r): return "%15.1f" % r.get("summit_time", 0.0))))
	print()
	for name in results:
		var r: Dictionary = results[name]
		for k in r.phi_change:
			_check(absf(r.terms[k] - r.phi_change[k]) < 1e-3, "%s: %s total %.3f = potential end - start %.3f (path independent)" % [name, k, r.terms[k], r.phi_change[k]])


func _v4_suite() -> void:
	var results := {}
	var rng := RandomNumberGenerator.new()
	rng.seed = 7

	await _load()
	results["random"] = await _episode(func(_f): return [rng.randf_range(-1, 1), rng.randf_range(-1, 1)])
	var routes: Array = JSON.parse_string(FileAccess.get_file_as_string(ROUTES))
	var field_route: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIELD_ROUTE))
	results["route climb"] = await _episode(_follower(routes[0].points, 25.0))
	results["field route"] = await _episode(_follower(field_route.points, 25.0))
	var time_route: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(TIME_ROUTE))
	results["time route"] = await _episode(_follower(time_route.points, 25.0))
	results["ridge dash"] = await _episode(_ridge_dash())
	var same := _progress_along(field_route.points, results["ridge dash"].route_length)  # before the start moves
	results["circles"] = await _episode(func(_f): return [0.6, 0.6])
	results["donuts"] = await _episode(func(_f): return [1.0, 1.0])
	var seesaw := _at_flag(1.0)
	results["see-saw"] = await _episode(func(f):
		var a: Array = seesaw.call(f)
		return [1.0 if (f / 240) % 2 == 0 else -1.0, a[1] if (f / 240) % 2 == 0 else -a[1]])

	var tumble := {}
	for up in [false, true]:
		await _load()
		while _ai._settling:
			await physics_frame
		var goal: Node3D = _env.get_node("Mountain/SummitArea")
		_ai.laps._start()
		_ai.truck.reset_to(Transform3D(Basis() if up else Basis(Vector3.FORWARD, PI), goal.global_position + Vector3.UP * 2.0))
		tumble[up] = await _episode(func(_f): return [0.0, 0.0])

	var steep := _steep_starts()
	print("--- straight-up lines found: %d" % steep.size())
	for line in steep.slice(0, 5):
		await _load(line.xf)
		var r := await _episode(_at_flag(1.0))
		print("    %.0f m line, avg %.0f deg, steepest 2 m %.0f deg: %s" % [line.run, line.avg, line.worst, r.end])
		if r.end == "summit":
			results["straight-up %.0f deg" % line.avg] = r
			break

	_table(results)
	for name in ["route climb", "field route", "time route"]:
		_check(results[name].end == "summit", "%s reaches the summit (%.1f s)" % [name, results[name].get("summit_time", 0.0)])
	var dash: Dictionary = results["ridge dash"]
	var ridge_xz := Vector2(dash.end_pos.x, dash.end_pos.z).distance_to(V1_RIDGE)
	_check(dash.terms.progress_time < same, "ridge dash progress (%.2f for %.0f m driven) < the same distance along the field route (%.2f)" % [dash.terms.progress_time, dash.route_length, same])
	_check(ridge_xz < 15.0 and dash.end == "stalled", "ridge dash parks on the v1 ridge (%.0f m from it) and is ended as stalled (%s after %.0f s)" % [ridge_xz, dash.end, dash.seconds])
	var straight := results.keys().filter(func(k): return k.begins_with("straight-up"))
	_check(not straight.is_empty(), "a straight-up climb reaches the summit")
	for name in ["random", "circles", "donuts", "see-saw", "ridge dash"]:
		for good in ["route climb", "field route", "time route"] + straight:
			_check(results[name]["return"] < results[good]["return"], "%s (%.2f) earns less than %s (%.2f)" % [name, results[name]["return"], good, results[good]["return"]])
	for name in straight:
		_check(results[name]["return"] > 10.0 and results[name].terms.spin > -1.0, "%s is paid as a climb, not punished" % name)
	var R = load("res://scripts/rl_reward.gd")
	var fast := []
	for t in [31.0, 30.0, 27.0, 25.0]:
		var rf = R.new(Vector3.ZERO)
		rf.reset(Vector3.ZERO)
		rf.summit(t, _ai.episode_seconds)
		fast.append(rf.terms.fast)
	_check(fast == [0.0, 0.0, 15.0, 25.0], "fast term pays 5 per second under 30 s (31, 30, 27, 25 s: %s)" % [fast])
	var slow = R.new(Vector3.ZERO)
	slow.reset(Vector3.ZERO)
	slow.summit(_ai.episode_seconds, _ai.episode_seconds)
	var worst_summit: float = R.W.progress_time + slow.total() + R.W.time * _ai.episode_seconds
	var best_crash: float = R.W.progress_time + R.W.crash  # crashed at the flag at once, no time spent
	_check(worst_summit > best_crash + 10.0, "slowest possible summit (%.2f) earns over 10 more than the best possible crash (%.2f)" % [worst_summit, best_crash])
	_check(tumble[false].end == "flipped" and not tumble[false].has("summit_time") and tumble[false].terms.crash < 0.0 and tumble[false].terms.summit == 0.0,
		"summit reached on the roof is a crash: %s, crash %.0f, summit %.0f, no record" % [tumble[false].end, tumble[false].terms.crash, tumble[false].terms.summit])
	_check(tumble[true].end == "summit", "the same drop into the goal upright is a summit (control): %s" % tumble[true].end)


## Pure pursuit along the PB's path at `scale` x the PB's speed there.
func _pb_follower(scale: float) -> Callable:
	var pb = PBMemory.current()
	var frames: Array = JSON.parse_string(FileAccess.get_file_as_string(PBMemory.dir.path_join("current/pb.json"))).frames
	var points := frames.map(func(f): return [f[1], f[2], f[3]])
	var follow := _follower(points, 0.0)
	return func(f):
		var a: Array = follow.call(f)
		var want: float = pb.speed_at(_ai._lap_time) * scale
		var v: float = _ai.truck.forward_speed()
		return [1.0 if v < want else clampf(1.0 - (v - want) * 0.5, -1.0, 1.0), a[1]]


func _pb_suite() -> void:
	var pb = PBMemory.current()
	_check(pb != null, "PB loaded: %.3f s, version %d, %s" % [pb.time if pb else 0.0, pb.version if pb else 0, pb.source if pb else ""])
	var results := {}
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	await _load()
	_check(_ai.get_obs().obs.size() == 59, "59 observations with the PB (53 before)")
	results["random"] = await _episode(func(_f): return [rng.randf_range(-1, 1), rng.randf_range(-1, 1)])
	var time_route: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(TIME_ROUTE))
	results["time route"] = await _episode(_follower(time_route.points, 25.0))
	results["PB follower"] = await _episode(_pb_follower(0.9))
	results["circles"] = await _episode(func(_f): return [0.6, 0.6])
	results["donuts"] = await _episode(func(_f): return [1.0, 1.0])
	var seesaw := _at_flag(1.0)
	results["see-saw"] = await _episode(func(f):
		var a: Array = seesaw.call(f)
		return [1.0 if (f / 240) % 2 == 0 else -1.0, a[1] if (f / 240) % 2 == 0 else -a[1]])
	# a practice start, followed by the PB follower
	_ai.practice = 1.0
	_ai.needs_reset = true
	await physics_frame
	while _ai._settling:
		await physics_frame
	var v0: float = _ai.truck.linear_velocity.length()
	var t0: float = _ai._start_lap_time
	var timer_ok: bool = _ai.laps.running and absf(_ai.laps.time - t0) < 0.1
	results["practice start"] = await _episode(_pb_follower(0.9))
	_ai.practice = 0.0
	_table(results)

	for name in ["time route", "PB follower"]:
		_check(results[name].end == "summit", "%s reaches the summit (%.1f s)" % [name, results[name].get("summit_time", 0.0)])
	for name in ["random", "circles", "donuts", "see-saw"]:
		for good in ["time route", "PB follower"]:
			_check(results[name]["return"] < results[good]["return"], "%s (%.2f) earns less than %s (%.2f)" % [name, results[name]["return"], good, results[good]["return"]])
		_check(results[name].terms.pb_gap <= 0.0, "%s gains nothing on the PB (pb_gap %.2f)" % [name, results[name].terms.pb_gap])
	var slow: Dictionary = results["time route"]
	_check(absf(slow.terms.pb_gap + Reward.W.pb_gap * Reward.PB_GAP_LIMIT) < 0.5,
		"a slow summit (%.0f s) pays the bounded gap cost (%.2f, floor %.2f from about 0 at the start)" % [slow.summit_time, slow.terms.pb_gap, -Reward.W.pb_gap * Reward.PB_GAP_LIMIT])
	var ps: Dictionary = results["practice start"]
	_check(ps.get("midlap", false) and t0 > 0.5 and v0 > 8.0 and timer_ok,
		"practice start: flagged midlap, lap timer started at its state's lap time %.2f s, moving at %.0f km/h" % [t0, v0 * 3.6])
	_check(ps.end != "summit" or ps.summit_time > t0, "practice start's summit time (%.2f s) is the full-lap time (from %.2f s)" % [ps.get("summit_time", 0.0), t0])

	var R = load("res://scripts/rl_reward.gd")
	var beat := []
	for t in [pb.time - 0.1, pb.time + 0.1]:
		var rf = R.new(Vector3.ZERO)
		rf.reset(Vector3.ZERO, 0.0, pb)
		rf.summit(t, _ai.episode_seconds)
		beat.append(rf.terms.pb_beat)
		if t < pb.time:
			_check(rf.terms.pb_beat > maxf(rf.terms.summit, maxf(rf.terms.summit_speed, rf.terms.fast)),
				"beating the PB is the biggest prize: pb_beat %.0f, summit %.0f, summit_speed %.1f, fast %.1f" % [rf.terms.pb_beat, rf.terms.summit, rf.terms.summit_speed, rf.terms.fast])
	_check(beat == [R.W.pb_beat, 0.0], "pb_beat pays %.0f just under the PB, 0 just over (%s)" % [R.W.pb_beat, beat])
	# Every summit beats every crash, with the PB terms at their worst for the summit and best for the crash.
	var gap_span: float = 2.0 * R.W.pb_gap * R.PB_GAP_LIMIT  # pb_gap's potential spans this much
	var slowest = R.new(Vector3.ZERO)
	slowest.reset(Vector3.ZERO)
	slowest.summit(_ai.episode_seconds, _ai.episode_seconds)
	var worst_summit: float = R.W.progress_time + slowest.total() + R.W.time * _ai.episode_seconds - gap_span
	var best_crash: float = R.W.progress_time + R.W.crash + gap_span
	_check(worst_summit > best_crash, "slowest possible summit, gap at its worst (%.2f), still beats the best possible crash, gap at its best (%.2f)" % [worst_summit, best_crash])
	var go_on: float = slowest.total() + R.W.time * _ai.episode_seconds - gap_span
	_check(go_on > R.W.crash + 5.0, "from any state, driving on to even the slowest summit (%.2f) beats crashing there (%.2f)" % [go_on, R.W.crash])
