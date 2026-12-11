## Checks recorded laps (replay JSON: summit_time, dt, frames of x y z qx qy qz qw) in the
## real mountain scene under the normal lap rules. The truck is moved along the replay
## kinematically, as replay.tscn does, and the lap manager times it.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/replay_check.gd -- --list=<paths.json> --out=<result.json>
## A lap passes when:
##   - the lap timer starts on leaving the spawn area and stops in the summit area,
##     with no respawn (flip, off the map, time limit) on the way;
##   - its time matches the recorded summit_time within TIME_TOLERANCE;
##   - the truck is upright at the summit (up axis y >= 0.4, as truck_ai.gd counts it);
##   - nothing impossible: no step faster than MAX_SPEED and never below the ground;
##   - a standing start: the truck was at rest (under REST_SPEED) inside the spawn area at
##     some point before the timer started, so no lap starts with a flying entry.
## Each lap's record category ("standard" or "back edge", lap_manager.gd) comes from where it
## really waited in the spawn area; a replay that names a "category" must match it.
## The replays hold no inputs, so this checks the path and the timing, not the driving.
## Physics version (scripts/physics_select.gd): a lap counts only under its own; the replay's
## "physics" (none: classic) must be the one this checker runs with (-- --physics=pro_v1).
extends SceneTree

const PhysicsSelect = preload("res://scripts/physics_select.gd")

const TIME_TOLERANCE := 0.15  # s: 10 Hz frames, interpolated
const MAX_SPEED := 45.0       # m/s between frames (the truck tops out at 32 on the flat)
const BELOW_GROUND := -0.3    # m, truck origin to terrain (it rides about 0.9 m above)
const UPRIGHT := 0.4
const REST_SPEED := 0.5       # m/s: "at rest" in the spawn area before the start


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	var args := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else ""
	var paths = JSON.parse_string(FileAccess.get_file_as_string(args.get("list", "")))
	if not paths is Array:
		printerr("cannot read the list %s (give absolute paths)" % args.get("list", ""))
		quit(1)
		return
	var results := []
	for p in paths:
		var r := await _check(p)
		results.append(r)
		print("%s  %-70s %s" % ["PASS" if r.ok else "FAIL", p.get_file(), ", ".join(r.reasons)])
	var out := FileAccess.open(args.out, FileAccess.WRITE)
	out.store_string(JSON.stringify(results, " "))
	out.close()
	quit()


func _check(path: String) -> Dictionary:
	var r := {"path": path, "ok": false, "reasons": []}
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary or not data.get("frames") is Array or data.frames.size() < 2:
		r.reasons.append("unreadable")
		return r
	var frames: Array = data.frames
	var dt: float = data.dt
	var m: Node = load("res://scenes/mountain.tscn").instantiate()
	var truck: RigidBody3D = m.get_node("Truck")
	var laps: Node = m.get_node("LapManager")
	var terrain: Node = m.get_node("Terrain3D")
	truck.player_controlled = false
	laps.records_path = ""
	root.add_child(m)
	truck.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	truck.freeze = true
	var ev := {"start": -1.0, "time": -1.0, "aborted": "", "up": 0.0, "category": ""}
	laps.started.connect(func():
		ev.start = 1.0
		ev.category = laps.category)
	laps.finished.connect(func(t, _pb):
		ev.time = t
		ev.up = truck.global_basis.y.y)
	laps.aborted.connect(func(reason): ev.aborted = reason)
	await physics_frame
	var max_v := 0.0
	var low := INF
	var prev := Vector3(frames[0][0], frames[0][1], frames[0][2])
	for k in range(1, frames.size()):
		var p := Vector3(frames[k][0], frames[k][1], frames[k][2])
		max_v = maxf(max_v, p.distance_to(prev) / dt)
		prev = p
		var h: float = terrain.data.get_height(p)
		if not is_nan(h):
			low = minf(low, p.y - h)
	var steps := int(ceil((frames.size() - 1) * dt * 60.0)) + 2
	var rested := false  # at rest in the spawn area before the timer starts?
	var was_in := false
	for k in range(1, frames.size()):
		var a := Vector3(frames[k - 1][0], frames[k - 1][1], frames[k - 1][2])
		var b := Vector3(frames[k][0], frames[k][1], frames[k][2])
		if laps._inside(laps.spawn_area, b):
			was_in = true
			rested = rested or a.distance_to(b) / dt < REST_SPEED
		elif was_in:
			break  # left the spawn area: the timer started here
	for s in steps:
		var f := s / 60.0 / dt
		var i := mini(int(f), frames.size() - 2)
		var a: Array = frames[i]
		var b: Array = frames[i + 1]
		var w := clampf(f - i, 0.0, 1.0)
		var q := Quaternion(a[3], a[4], a[5], a[6]).slerp(Quaternion(b[3], b[4], b[5], b[6]), w)
		truck.global_transform = Transform3D(Basis(q), Vector3(a[0], a[1], a[2]).lerp(Vector3(b[0], b[1], b[2]), w))
		await physics_frame
		if ev.time >= 0.0 or ev.aborted != "":
			break
	m.free()
	r.recorded = data.get("summit_time", -1.0)
	r.lap_time = ev.time
	r.upright = ev.up
	r.max_speed_kmh = max_v * 3.6
	r.min_clearance = low
	r.category = ev.category
	r.standing_start = rested
	if ev.start < 0.0:
		r.reasons.append("timer never started")
	if ev.aborted != "":
		r.reasons.append("respawned: " + ev.aborted)
	if ev.time < 0.0:
		r.reasons.append("never reached the summit")
	elif absf(ev.time - r.recorded) > TIME_TOLERANCE:
		r.reasons.append("time %.2f s, recorded %.2f s" % [ev.time, r.recorded])
	if ev.time >= 0.0 and ev.up < UPRIGHT:
		r.reasons.append("not upright at the summit (up %.2f)" % ev.up)
	if max_v > MAX_SPEED:
		r.reasons.append("jump of %.0f km/h between frames" % (max_v * 3.6))
	if low < BELOW_GROUND:
		r.reasons.append("%.2f m below the ground" % low)
	if ev.start >= 0.0 and not rested:
		r.reasons.append("no standing start: never at rest in the spawn area before the timer started")
	r.physics = PhysicsSelect.normalize(data.get("physics", "classic"))
	if r.physics != PhysicsSelect.version():
		r.reasons.append("physics %s, checked under %s" % [r.physics, PhysicsSelect.version()])
	var claimed: String = data.get("category", "")
	if claimed != "" and ev.category != "" and claimed != ev.category:
		r.reasons.append("category %s, the replay says %s" % [ev.category, claimed])
	r.ok = r.reasons.is_empty()
	return r
