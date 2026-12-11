## Headless regression test for truck physics. Compares the old VehicleBody3D
## truck (before) with the custom truck (after) and prints a results table.
##   tools/godot --headless --path godot -s res://tests/regression_test.gd
## Add  -- --only=new  to skip the old truck.
## Exit code 1 if any check on the custom truck fails.
extends SceneTree

const TRUCKS := {"before": "res://scenes/truck_vb.tscn", "after": "res://scenes/truck.tscn"}
const DT := 1.0 / 60.0
const KMH := 1.0 / 3.6
# Tire-to-body clearance envelope of the model (tests/tire_clearance.py):
const CLEAN_COMPRESSION := 0.31  # m above ride height
const CLEAN_STEER_FRONT := 12.5  # deg
const CLEAN_STEER_REAR := 10.5   # deg
const MAX_PENETRATION := 0.05    # m of tire or body inside the ground

var _ray := PhysicsRayQueryParameters3D.new()
var _tire := CylinderShape3D.new()
var _failed := false


func _initialize() -> void:
	_tire.radius = 0.99
	_tire.height = 1.1
	_ray.collision_mask = 1
	_run_all()


func _run_all() -> void:
	var only: String = ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = "after" if a.ends_with("new") else "before"
	var columns := TRUCKS.keys().filter(func(k): return only == "" or k == only)
	var results := {}
	for col in columns:
		results[col] = await _measure(TRUCKS[col], col == "after")
		if results[col].size() < 20:  # a script error cut the measurement short
			_failed = true
	_print_table(columns, results)
	if only != "before":
		await _suspension_road(TRUCKS["after"])
	quit(1 if _failed else 0)


func _measure(path: String, check: bool) -> Dictionary:
	var r := {}
	var spawn := Transform3D(Basis(), Vector3(0, 1.0, 0))

	# Settle, then 0-60 km/h, top speed, squat.
	var run := await _run(path, "flat", spawn, 47.0, func(tr, t, s):
		if t > 2.0:
			tr.throttle = 1.0
		if tr.global_position.z > 950.0:  # Jolt's world boundary plane ends near 1000 m
			return true
		if t > 2.0 and not s.has("t60") and tr.forward_speed() >= 60.0 * KMH:
			s.t60 = t - 2.0
		if t > 2.0 and t < 5.0:
			s.squat = maxf(s.get("squat", 0.0), _pitch(tr))
		s.top = maxf(s.get("top", 0.0), tr.forward_speed())
		if absf(t - 1.9) < DT * 0.5:
			s.ride = tr.global_position.y
		return false)
	r["Ride height, body origin (m)"] = "%.3f" % run.ride
	r["0-60 km/h (s)"] = "%.2f" % run.t60 if run.has("t60") else "never"
	r["Top speed, 950 m run (km/h)"] = "%.1f" % (run.top * 3.6)
	r["Squat on launch, nose up (deg)"] = "%.1f" % run.squat

	# Braking 60-0 with full brake, nose dive.
	run = await _run(path, "flat", spawn, 30.0, func(tr, t, s):
		if not s.has("x0"):
			tr.throttle = 1.0
			if tr.forward_speed() >= 60.0 * KMH:
				s.x0 = tr.global_position
				tr.throttle = 0.0
				tr.brake_input = 1.0
		else:
			s.dive = maxf(s.get("dive", 0.0), -_pitch(tr))
			if tr.linear_velocity.length() < 0.2 and not s.has("dist"):
				s.dist = (tr.global_position - s.x0).length()
				return true
		return false)
	r["Braking 60-0 km/h (m)"] = "%.1f" % run.dist if run.has("dist") else "did not stop"
	r["Nose dive under braking (deg)"] = "%.1f" % run.get("dive", 0.0)

	# Braking 60-0 per surface (custom truck reads the collider's "surface" metadata).
	if not path.ends_with("_vb.tscn"):
		var names := ["dirt", "grass", "rock", "mud"]
		for surf in 4:
			run = await _run(path, "flat:%d" % surf, spawn, 40.0, func(tr, t, s):
				if not s.has("x0"):
					tr.throttle = 1.0
					if tr.forward_speed() >= 60.0 * KMH:
						s.x0 = tr.global_position
						tr.throttle = 0.0
						tr.brake_input = 1.0
				elif tr.linear_velocity.length() < 0.2:
					s.dist = (tr.global_position - s.x0).length()
					return true
				return false)
			r["  braking 60-0 on %s (m)" % names[surf]] = "%.1f" % run.dist if run.has("dist") else "never reached 60"
		run = await _run(path, "test_ground", Transform3D(Basis(), Vector3(0, 1.0, -45)), 1.5, func(tr, t, s):
			s.surf = tr.wheel_surface
			return false)
		var on_mud: bool = Array(run.surf) == [3, 3, 3, 3]
		r["Surface detected on test_ground mud pit"] = _check(check, on_mud, "mud" if on_mud else str(run.surf))

	# Normal turn: hold 40 km/h, half steering, 8 s.
	run = await _run(path, "flat", spawn, 16.0, func(tr, t, s):
		tr.throttle = clampf((40.0 * KMH - tr.forward_speed()) * 0.5, 0.0, 1.0)
		if t > 8.0:
			tr.steer = 0.5
			s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
			s.lat = maxf(s.get("lat", 0.0), absf(tr.forward_speed() * tr.angular_velocity.y))
		s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.5
		return false)
	r["Normal turn 40 km/h half steer: flipped?"] = _check(check, not run.flip, "no" if not run.flip else "YES")
	r["  body roll (deg)"] = "%.1f" % run.roll
	r["  lateral accel (g)"] = "%.2f" % (run.lat / 9.8 + 0.0)
	r["  roll gradient (deg/g)"] = "%.1f" % (run.roll / maxf(run.lat / 9.8, 0.01))

	# Hard turn: full lock at 50 km/h (information only, a real truck may roll).
	run = await _run(path, "flat", spawn, 14.0, func(tr, t, s):
		tr.throttle = clampf((50.0 * KMH - tr.forward_speed()) * 0.5, 0.0, 1.0) if t < 8.0 else 0.6
		if t > 8.0:
			tr.steer = 1.0
			s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
		s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.5
		return false)
	r["Hard turn 50 km/h full lock: flipped? (info)"] = "YES" if run.flip else "no"
	r["  body roll (deg) (info)"] = "%.1f" % run.roll

	# Obstacles on test_ground: tire/body clipping, travel and steer limits.
	var courses := {
		"ramp 15 deg + landing": [Vector3(0, 1.0, 0), 1.0, 10.0],
		"bump row": [Vector3(40, 1.0, 5), 1.0, 7.0],
		"tabletop": [Vector3(-40, 1.0, 8), 1.0, 9.0],
		"rock": [Vector3(15, 1.0, 62), 0.6, 6.0],
		"steering slalom": [Vector3(-100, 1.0, -100), 0.5, 12.0],
	}
	var worst := {"tire": 0.0, "body": 0.0, "comp": 0.0, "front": 0.0, "rear": 0.0}
	var finals := []
	for name in courses:
		var c: Array = courses[name]
		run = await _run(path, "test_ground", Transform3D(Basis(), c[0]), c[2], func(tr, t, s):
			if t > 1.0:
				tr.throttle = c[1]
				if name == "steering slalom":
					tr.steer = signf(sin(t * 1.5))
			s.t = t
			if t > 0.5:  # skip the spawn drop
				_track_clipping(tr, s)
			s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.3
			return false)
		for k in worst:
			worst[k] = maxf(worst[k], run.get(k, 0.0))
		r["%s: tire in ground / body in ground (cm)" % name] = "%.1f / %.1f" % [run.get("tire", 0.0) * 100, run.get("body", 0.0) * 100]
		if run.get("tire", 0.0) > MAX_PENETRATION:
			print("[%s] %s worst tire penetration %.2f m: %s" % [path.get_file(), name, run.tire, run.tire_at])
		if run.get("body", 0.0) > MAX_PENETRATION:
			print("[%s] %s worst body penetration %.2f m: %s" % [path.get_file(), name, run.body, run.body_at])
		finals.append(run.final)
	r["Max tire penetration, all courses (cm)"] = _check(check, worst.tire <= MAX_PENETRATION, "%.1f" % (worst.tire * 100))
	r["Max body penetration, all courses (cm)"] = _check(check, worst.body <= MAX_PENETRATION, "%.1f" % (worst.body * 100))
	r["Max compression vs fender limit 31 cm (cm)"] = _check(check, worst.comp <= CLEAN_COMPRESSION, "%.1f" % (worst.comp * 100))
	r["Max front steer vs frame limit 12.5 (deg)"] = _check(check, worst.front <= CLEAN_STEER_FRONT, "%.1f" % worst.front)
	r["Max rear steer vs frame limit 10.5 (deg)"] = _check(check, worst.rear <= CLEAN_STEER_REAR, "%.1f" % worst.rear)

	# Determinism: same course twice in fresh worlds must end bit-identical.
	run = await _run(path, "test_ground", Transform3D(Basis(), Vector3(0, 1.0, 0)), 10.0, func(tr, t, s):
		if t > 1.0:
			tr.throttle = 1.0
		return false)
	r["Deterministic (ramp run repeated)"] = _check(check, run.final == finals[0], "yes" if run.final == finals[0] else "NO")
	return r


## Suspension test road on test_ground (x = -130): each section alone, at 15 and 30 km/h.
## Information only; it does not change the exit code.
func _suspension_road(path: String) -> void:
	const ROAD_X := -130.0
	var sections := [["1: 0.15 m every 3.52 m", 0.0], ["2: 0.30 m every 5 m", 20.0], ["3: 0.45 m every 4 m", 40.0]]
	print("\nSuspension test road (custom truck). Fender limit: 31 cm compression. Limits marked with !")
	print("%-24s %6s %9s %-27s %9s %8s %9s %9s" % ["Section", "km/h", "tire cm", "max compression FL/FR/BL/BR cm", "roll deg", "flipped", "min load", "wheel up"])
	for sec in 3:
		var z0: float = sections[sec][1]
		for kmh in [15.0, 30.0]:
			var run := await _run(path, "road:%d" % (sec + 1), Transform3D(Basis(), Vector3(ROAD_X, 1.0, -25.0)), 40.0, func(tr, t, s):
				var v_target: float = kmh * KMH if t > 0.5 else 0.0
				tr.throttle = clampf((v_target - tr.forward_speed()) * 0.8, -1.0, 1.0)
				tr.steer = clampf((ROAD_X - tr.global_position.x) * 0.3 - tr.global_basis.z.x * 3.0, -1.0, 1.0)
				var z: float = tr.global_position.z
				s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.3
				if z > z0 - 3.0 and z < z0 + 22.0:
					s.t = t
					_track_clipping(tr, s)
					if not s.has("comps"):
						s.comps = [0.0, 0.0, 0.0, 0.0]
					for i in 4:
						s.comps[i] = maxf(s.comps[i], tr.wheel_compression[i])
					s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
					var low: float = Array(tr.wheel_load).min()
					s.minload = minf(s.get("minload", INF), low)
					s.frames = s.get("frames", 0) + 1
					s.up_frames = s.get("up_frames", 0) + int(low <= 0.0)
				return z > z0 + 24.0 or s.flip)
			var comps: Array = run.get("comps", [0, 0, 0, 0])
			var comp_txt := ""
			for c in comps:
				comp_txt += "%5.1f%s " % [c * 100, "!" if c > CLEAN_COMPRESSION else " "]
			var tire: float = run.get("tire", 0.0)
			print("%-24s %6d %8.1f%s %-27s %9.1f %8s %8.1fkN %8.0f%%" % [sections[sec][0], kmh, tire * 100, "!" if tire > MAX_PENETRATION else " ",
				comp_txt, run.get("roll", 0.0), "YES!" if run.flip else "no", run.get("minload", 0.0) / 1000.0,
				100.0 * run.get("up_frames", 0) / maxi(run.get("frames", 1), 1)])
			if tire > MAX_PENETRATION:
				print("    worst tire penetration: %s" % run.tire_at)


## Spawn a truck in a fresh physics world and step it. drive(truck, time, state) -> bool done.
func _run(path: String, world: String, spawn: Transform3D, seconds: float, drive: Callable) -> Dictionary:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	if world.begins_with("flat"):
		var ground := StaticBody3D.new()
		if ":" in world:
			ground.set_meta("surface", int(world.get_slice(":", 1)))
		var cs := CollisionShape3D.new()
		cs.shape = WorldBoundaryShape3D.new()
		ground.add_child(cs)
		vp.add_child(ground)
	else:
		var scene: Node = load("res://scenes/test_ground.tscn").instantiate()
		for n in ["Truck", "ChaseCamera", "HUD"]:
			scene.get_node(n).free()
		if world.begins_with("road:"):  # keep only this suspension-road section's bumps
			for bump in scene.get_node("SuspensionRoad").get_children():
				if not bump.name.begins_with("S" + world.get_slice(":", 1)):
					bump.free()
		vp.add_child(scene)
	var truck: RigidBody3D = load(path).instantiate()
	truck.player_controlled = false
	truck.transform = spawn
	# What-if overrides (custom truck): -- --gravity=12.75
	if "tuning" in truck and truck.get("tuning").get("gravity") != null:
		truck.tuning = truck.tuning.duplicate()
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--gravity="):
				truck.tuning.gravity = a.get_slice("=", 1).to_float()
	vp.add_child(truck)
	var s := {}
	var steps := int(seconds / DT)
	for i in steps:
		await physics_frame
		if drive.call(truck, i * DT, s):
			break
	s.final = "%s %s" % [var_to_str(truck.global_transform), var_to_str(truck.linear_velocity)]
	vp.queue_free()
	await process_frame
	return s


func _track_clipping(tr: RigidBody3D, s: Dictionary) -> void:
	var space := tr.get_world_3d().direct_space_state
	_ray.exclude = [tr.get_rid()]
	var vb := tr is VehicleBody3D
	for i in 4:
		var w: Node3D = tr.wheels[i] if vb else tr._wheel_nodes[i]
		var d := _tire_depth(space, w.global_transform.orthonormalized())
		if d > s.get("tire", 0.0):
			s.tire = d
			s.tire_at = "t=%.2f wheel %d at %s, compression %.2f, velocity %s" % [s.get("t", 0.0), i, w.global_position.snapped(Vector3.ONE * 0.01), comp_vb(w) if vb else tr.wheel_compression[i], tr.linear_velocity.snapped(Vector3.ONE * 0.1)]
		var comp: float = comp_vb(w) if vb else tr.wheel_compression[i]
		s.comp = maxf(s.get("comp", 0.0), comp)
		var steer_deg := rad_to_deg(absf(w.steering if vb else tr.wheel_steer[i]))
		var key := "front" if i < 2 else "rear"
		s[key] = maxf(s.get(key, 0.0), steer_deg)
	for c in tr.get_children():
		if c is CollisionShape3D and c.owner == tr and c.shape is BoxShape3D:
			var bd := _box_depth(space, c.global_transform, c.shape.size * 0.5)
			if bd > s.get("body", 0.0):
				s.body = bd
				s.body_at = "t=%.2f %s at %s, velocity %s" % [s.get("t", 0.0), c.name, c.global_position.snapped(Vector3.ONE * 0.01), tr.linear_velocity.snapped(Vector3.ONE * 0.1)]


func comp_vb(w) -> float:
	return w.position.y - 0.115


## How far the ground reaches inside the tire: rays from the wheel center out to
## the tread, around the circumference, at three points across the width.
func _tire_depth(space: PhysicsDirectSpaceState3D, xf: Transform3D) -> float:
	var d := 0.0
	for side in [-0.45, 0.0, 0.45]:
		var from: Vector3 = xf.origin + xf.basis.x * (_tire.height * side)
		for k in 16:
			var a := TAU * k / 16.0
			var to: Vector3 = from + (xf.basis.y * cos(a) + xf.basis.z * sin(a)) * _tire.radius
			d = maxf(d, _intrusion(space, from, to))
	return d


## How far the ground reaches inside a body box, measured normal to each face:
## rays from the box center to a 3x3 grid on every face.
func _box_depth(space: PhysicsDirectSpaceState3D, xf: Transform3D, h: Vector3) -> float:
	var d := 0.0
	for axis in 3:
		for sgn in [-1.0, 1.0]:
			for u in [-0.9, 0.0, 0.9]:
				for v in [-0.9, 0.0, 0.9]:
					var p := Vector3.ZERO
					p[axis] = sgn * h[axis]
					p[(axis + 1) % 3] = u * h[(axis + 1) % 3]
					p[(axis + 2) % 3] = v * h[(axis + 2) % 3]
					var to := xf * p
					d = maxf(d, _intrusion(space, xf.origin, to) * h[axis] / p.length())
	return d


func _intrusion(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> float:
	_ray.from = from
	_ray.to = to
	var hit := space.intersect_ray(_ray)
	return 0.0 if hit.is_empty() else to.distance_to(hit.position)


func _pitch(tr: Node3D) -> float:
	return rad_to_deg(asin(clampf(tr.global_basis.z.y, -1, 1)))


func _roll(tr: Node3D) -> float:
	return rad_to_deg(asin(clampf(tr.global_basis.x.y, -1, 1)))


func _check(enforce: bool, ok: bool, text: String) -> String:
	if enforce and not ok:
		_failed = true
	return text + ("  PASS" if ok else "  FAIL")


func _print_table(columns: Array, results: Dictionary) -> void:
	var w := 50
	var line := "%-*s" % [w, "Metric"]
	for c in columns:
		line += "%-22s" % ("VehicleBody3D (before)" if c == "before" else "Custom truck (after)")
	print("\n" + line + "\n" + "-".repeat(line.length()))
	for key in results[columns[-1]]:  # the custom truck has every row
		line = "%-*s" % [w, key]
		for c in columns:
			line += "%-22s" % results[c].get(key, "")
		print(line)
	print("\nRESULT: %s" % ("FAIL" if _failed else "PASS"))
