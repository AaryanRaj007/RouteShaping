## Classic against pro_v1 truck physics, and each pro switch alone (docs/physics.md).
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/pro_physics_test.gd
## Options after --:  --only=classic,pro   variants to run (default: all)
##                    --audit              only the audit measurements (combined slip, damping)
## Exit code 1 if a gate fails on pro: NaN or jitter at rest, not deterministic, more landing g
## than classic, compression past the fender limit, a rollover on the road test, or the in-air
## spin torque not matching the wheels' change of angular momentum.
extends SceneTree

const DT := 1.0 / 60.0
const KMH := 1.0 / 3.6
const FENDER := 0.31  # m of compression before the tires touch the fenders (tests/tire_clearance.py)
const CLASSIC := "res://scenes/truck_tuning.tres"
const PRO := "res://scenes/truck_tuning_pro.tres"
const SWITCHES := ["pro_progressive_spring", "pro_wheel_reaction", "pro_wheel_gyro", "pro_tire_squish", "pro_solid_axle"]

var _failed := false
var _notes: Array[String] = []


func _initialize() -> void:
	_run_all()


func _variants() -> Dictionary:
	var v := {"classic": {"base": CLASSIC, "set": {}}, "pro": {"base": PRO, "set": {}}}
	for sw in SWITCHES:
		v[sw.trim_prefix("pro_") + " alone"] = {"base": CLASSIC, "set": {sw: true}}
	v["pro + solid axle"] = {"base": PRO, "set": {"pro_solid_axle": true}}
	return v


func _run_all() -> void:
	var only := []
	var audit := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = Array(a.get_slice("=", 1).split(","))
		audit = audit or a == "--audit"
	if audit:
		await _audit()
		quit()
		return
	var variants := _variants()
	var results := {}
	for name in variants:
		if only and name not in only:
			continue
		print("measuring %s ..." % name)
		results[name] = await _measure(variants[name])
	_print_table(results)
	_gates(results)
	for n in _notes:
		print(n)
	print("\nRESULT: %s" % ("FAIL" if _failed else "PASS"))
	quit(1 if _failed else 0)


func _tuning(variant: Dictionary) -> Resource:
	var t: Resource = load(variant.base).duplicate()
	for k in variant.set:
		t.set(k, variant.set[k])
	return t


# ---------------------------------------------------------------- measurements

func _measure(variant: Dictionary) -> Dictionary:
	var r := {}
	var spawn := Transform3D(Basis(), Vector3(0, 1.0, 0))
	# Rest: ride height, jitter, NaN.
	var run := await _run(variant, "flat", spawn, 12.0, func(tr, t, s):
		if t > 6.0:
			s.jit_v = maxf(s.get("jit_v", 0.0), tr.linear_velocity.length())
			s.jit_w = maxf(s.get("jit_w", 0.0), tr.angular_velocity.length())
			s.nan = s.get("nan", false) or is_nan(tr.global_position.y)
		if absf(t - 5.0) < DT * 0.5:
			s.ride = tr.global_position.y
		return false)
	r.ride = run.ride
	r.jitter = maxf(run.jit_v, run.jit_w)
	r.nan = run.nan
	# 0-60, top speed.
	run = await _run(variant, "flat", spawn, 47.0, func(tr, t, s):
		if t > 2.0:
			tr.throttle = 1.0
		if tr.global_position.z > 950.0:
			return true
		if t > 2.0 and not s.has("t60") and tr.forward_speed() >= 60.0 * KMH:
			s.t60 = t - 2.0
		if t > 2.0 and t < 5.0:
			s.squat = maxf(s.get("squat", 0.0), _pitch(tr))
		s.top = maxf(s.get("top", 0.0), tr.forward_speed())
		return false)
	r.t60 = run.get("t60", INF)
	r.top = run.top * 3.6
	r.squat = run.squat
	# Braking 60-0 on dirt.
	run = await _run(variant, "flat", spawn, 30.0, func(tr, t, s):
		if not s.has("x0"):
			tr.throttle = 1.0
			if tr.forward_speed() >= 60.0 * KMH:
				s.x0 = tr.global_position
				tr.throttle = 0.0
				tr.brake_input = 1.0
		else:
			s.dive = maxf(s.get("dive", 0.0), -_pitch(tr))
			if tr.linear_velocity.length() < 0.2:
				s.dist = (tr.global_position - s.x0).length()
				return true
		return false)
	r.brake = run.get("dist", INF)
	r.dive = run.get("dive", 0.0)
	# Cornering roll: 40 km/h, half steer.
	run = await _run(variant, "flat", spawn, 16.0, func(tr, t, s):
		tr.throttle = clampf((40.0 * KMH - tr.forward_speed()) * 0.5, 0.0, 1.0)
		if t > 8.0:
			tr.steer = 0.5
		if t > 12.0:
			s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
			s.lat = maxf(s.get("lat", 0.0), absf(tr.forward_speed() * tr.angular_velocity.y))
		return false)
	r.roll = run.roll
	r.lat_g = run.lat / 9.81
	# Donut: full lock, full throttle from rest.
	run = await _run(variant, "flat", spawn, 14.0, func(tr, t, s):
		if t > 1.0:
			tr.throttle = 1.0
			tr.steer = 1.0
		if t > 8.0:
			s.n = s.get("n", 0) + 1
			s.yaw = s.get("yaw", 0.0) + rad_to_deg(tr.angular_velocity.y)
			s.spd = s.get("spd", 0.0) + tr.linear_velocity.length()
			s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
		s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.5
		return false)
	r.donut_yaw = run.yaw / run.n
	r.donut_speed = run.spd / run.n * 3.6
	r.donut_radius = (run.spd / run.n) / maxf(absf(deg_to_rad(run.yaw / run.n)), 1e-3)
	r.donut_roll = run.roll
	r.donut_flip = run.flip
	# Jump landings: 15 deg ramp, 2.1 m lip, flat landing.
	for kmh in [40, 60, 80]:
		run = await _jump(variant, kmh)
		r["land_g_%d" % kmh] = run.peak_g
		r["land_comp_%d" % kmh] = run.comp
		r["land_pitch_%d" % kmh] = run.pitch
		r["land_flip_%d" % kmh] = run.flip
	# Level drops at the vertical speeds of those jumps (2.9, 4.3, 5.75 m/s) and a harder 7 m/s.
	for v: float in [2.9, 4.3, 5.75, 7.0]:
		run = await _drop(variant, v)
		r["drop_g_%.2f" % v] = run.g
		r["drop_up_%.2f" % v] = run.rebound
	# Suspension road on test_ground, 30 km/h.
	r.road_comp = 0.0
	r.road_up = 0.0
	r.road_roll = 0.0
	r.road_flip = false
	for sec in 3:
		run = await _road(variant, sec + 1, 30.0)
		r.road_comp = maxf(r.road_comp, run.comp)
		r.road_up = maxf(r.road_up, run.up)
		r.road_roll = maxf(r.road_roll, run.roll)
		r.road_flip = r.road_flip or run.flip
	# In-air spin torque: braking and revving with the truck thrown at 20 m/s.
	for mode in ["brake", "throttle"]:
		run = await _air(variant, mode)
		r["air_%s" % mode] = run.pitch_rate
		r["air_%s_err" % mode] = run.err
	# Determinism: the ramp course twice in fresh worlds.
	var a := await _course(variant)
	var b := await _course(variant)
	r.determinism = a == b
	return r


## 15 deg ramp at kmh: peak vertical g after the landing, max compression, pitch at landing.
func _jump(variant: Dictionary, kmh: float) -> Dictionary:
	var lip_z := 160.0
	var ramp := ConvexPolygonShape3D.new()
	var h := 8.0 * tan(deg_to_rad(15.0))
	ramp.points = PackedVector3Array([Vector3(-5, 0, lip_z - 8), Vector3(5, 0, lip_z - 8), Vector3(-5, 0, lip_z),
		Vector3(5, 0, lip_z), Vector3(-5, h, lip_z), Vector3(5, h, lip_z)])
	return await _run(variant, "flat", Transform3D(Basis(), Vector3(0, 1.0, 0)), 30.0, func(tr, t, s):
		var z: float = tr.global_position.z
		if z < lip_z:  # in the air the throttle stays where it was: the landing tests the suspension
			tr.throttle = clampf((kmh * KMH - tr.forward_speed()) * 0.6, 0.0, 1.0) if t > 1.0 else 0.0
		var contacts: int = Array(tr.wheel_contact).count(1)
		var vy: float = tr.linear_velocity.y
		if z > lip_z + 1.0 and contacts == 0:
			s.air = true
		if s.get("air", false) and contacts > 0 and not s.has("t_land"):
			s.t_land = t
			s.pitch = _pitch(tr)
		if s.has("t_land") and t - s.t_land < 1.5:
			s.peak_g = maxf(s.get("peak_g", 0.0), (vy - s.vy) / DT / 9.81 + 1.0)
			s.comp = maxf(s.get("comp", 0.0), Array(tr.wheel_compression).max())
		s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.3
		s.vy = vy
		return s.has("t_land") and t - s.t_land > 3.0, ramp)


## Dropped level from the height that gives a vertical landing speed v: peak g, rebound height (m).
func _drop(variant: Dictionary, v: float) -> Dictionary:
	var h := v * v / (2.0 * 9.81)
	var r := await _run(variant, "flat", Transform3D(Basis(), Vector3(0, 0.877 + h, 0)), 4.0, func(tr, t, s):
		var vy: float = tr.linear_velocity.y
		if t > DT:
			s.g = maxf(s.get("g", 0.0), (vy - s.vy) / DT / 9.81 + 1.0)
			if s.get("landed", false):
				s.top = maxf(s.get("top", 0.0), tr.global_position.y)
			s.landed = s.get("landed", false) or Array(tr.wheel_contact).count(1) > 0 and vy > 0.0
		s.vy = vy
		return false)
	r.rebound = r.get("top", 0.877) - 0.877
	return r


func _road(variant: Dictionary, section: int, kmh: float) -> Dictionary:
	const ROAD_X := -130.0
	var z0: float = [0.0, 20.0, 40.0][section - 1]
	return await _run(variant, "road:%d" % section, Transform3D(Basis(), Vector3(ROAD_X, 1.0, -25.0)), 40.0, func(tr, t, s):
		var v_target: float = kmh * KMH if t > 0.5 else 0.0
		tr.throttle = clampf((v_target - tr.forward_speed()) * 0.8, -1.0, 1.0)
		tr.steer = clampf((ROAD_X - tr.global_position.x) * 0.3 - tr.global_basis.z.x * 3.0, -1.0, 1.0)
		var z: float = tr.global_position.z
		s.flip = s.get("flip", false) or tr.global_basis.y.y < 0.3
		if z > z0 - 3.0 and z < z0 + 22.0:
			s.comp = maxf(s.get("comp", 0.0), Array(tr.wheel_compression).max())
			s.roll = maxf(s.get("roll", 0.0), absf(_roll(tr)))
			s.frames = s.get("frames", 0) + 1
			s.up_frames = s.get("up_frames", 0) + int(Array(tr.wheel_load).min() <= 0.0)
		s.up = 100.0 * s.get("up_frames", 0) / maxi(s.get("frames", 1), 1)
		return z > z0 + 24.0 or s.flip)


## Thrown into the air at 20 m/s, level, wheels rolling; then 0.5 s of full brake or full
## throttle. Pitch rate after it (deg/s, + = nose up) and how far the body's change of angular
## momentum is from minus the wheels' change (%; 0 = momentum conserved).
func _air(variant: Dictionary, mode: String) -> Dictionary:
	return await _run(variant, "flat", Transform3D(Basis(), Vector3(0, 60.0, 0)), 1.0, func(tr, t, s):
		if t == 0.0:
			tr.reset_to(Transform3D(Basis(), Vector3(0, 60.0, 0)), Vector3(0, 0, 20.0), Vector3.ZERO, 3)
			return false
		if t < 2.5 * DT:  # the teleport is applied in the next physics step
			return false
		if not s.has("l0"):
			s.l0 = _body_l(tr)
			s.w0 = Array(tr.wheel_omega)
		if mode == "brake":
			tr.brake_input = 1.0
		else:
			tr.throttle = 1.0
		if t >= 0.5:
			var dl: Vector3 = _body_l(tr) - s.l0
			var wheels := 0.0
			for i in 4:
				wheels += tr.tuning.wheel_inertia * (tr.wheel_omega[i] - s.w0[i])
			# The wheels' momentum is along the body x axis; the body's change must be minus it.
			var body_x: float = dl.dot(tr.global_basis.x)
			s.pitch_rate = -rad_to_deg(tr.angular_velocity.dot(tr.global_basis.x))
			s.err = 0.0 if absf(wheels) < 1.0 else 100.0 * absf(body_x + wheels) / absf(wheels)
			if not tr.tuning.pro_wheel_reaction:
				s.err = 100.0 * absf(body_x + wheels) / maxf(absf(wheels), 1.0)  # classic: nothing reacts
			return true
		return false)


func _body_l(tr: RigidBody3D) -> Vector3:
	var b: Basis = tr.global_basis
	var local: Vector3 = b.transposed() * tr.angular_velocity
	return b * Vector3(local.x * tr.inertia.x, local.y * tr.inertia.y, local.z * tr.inertia.z)


func _course(variant: Dictionary) -> String:
	var run := await _run(variant, "test_ground", Transform3D(Basis(), Vector3(0, 1.0, 0)), 10.0, func(tr, t, s):
		if t > 1.0:
			tr.throttle = 1.0
			tr.steer = signf(sin(t * 1.5)) * 0.5
		return false)
	return run.final


# ---------------------------------------------------------------- audit

func _audit() -> void:
	var t: Resource = load(CLASSIC)
	print("\nAUDIT (classic)")
	var tr0: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	tr0.player_controlled = false
	root.add_child(tr0)
	await physics_frame
	for i in [0, 2]:
		var m: float = tr0._preload[i] / t.gravity
		var crit := 2.0 * sqrt(t.spring_rate * m)
		print("%s wheel: %.0f kg sprung per wheel, ride %.2f Hz, zeta bump %.2f (above blow-off %.2f), rebound %.2f (above blow-off %.2f)" % [
			"front" if i == 0 else "rear", m, sqrt(t.spring_rate / m) / TAU, t.bump_damping / crit, t.bump_damping_high / crit,
			t.rebound_damping / crit, t.rebound_damping_high / crit])
		var tp: Resource = load(PRO)
		var tire: float = tp.tire_stiffness
		var k_eff: float = tp.pro_spring_rate * tire / (tp.pro_spring_rate + tire)
		var crit_p := 2.0 * sqrt(tp.pro_spring_rate * m)
		print("   pro: coil %.2f Hz, with the tire in series %.2f Hz; zeta bump %.2f, rebound %.2f (coil only)" % [
			sqrt(tp.pro_spring_rate / m) / TAU, sqrt(k_eff / m) / TAU, tp.bump_damping / crit_p, tp.rebound_damping / crit_p])
	tr0.queue_free()
	# Combined slip: steady circle on full lock at a held speed, then full throttle.
	print("Combined slip on dirt, full lock: steady circle (A), then the first 0.1-0.6 s of full throttle (B)")
	for kmh in [30.0, 45.0, 60.0, 75.0]:
		var run := await _run({"base": CLASSIC, "set": {}}, "flat", Transform3D(Basis(), Vector3(0, 1.0, 0)), 14.0, func(tr, t, s):
			tr.steer = 1.0 if t > 1.0 else 0.0
			if t < 12.0:
				tr.throttle = clampf((kmh * KMH - tr.forward_speed()) * 0.5, 0.0, 1.0) if t > 4.0 else clampf((kmh * KMH - tr.forward_speed()), 0.0, 1.0)
				if t > 11.0:
					_add_tire(tr, s, "a")
			else:
				tr.throttle = 1.0
				if t > 12.1 and t < 12.6:
					_add_tire(tr, s, "b")
			return false)
		var a_ratio: float = run.a_fy / run.a_load
		var b_ratio: float = run.b_fy / run.b_load
		print("  %2.0f km/h  A: lateral/load %.3f, slip angle %4.1f deg, slip ratio %.3f   B: lateral/load %.3f, slip angle %4.1f deg, slip ratio %.3f, drive/load %.3f   lateral kept %3.0f %%" % [
			kmh, a_ratio, run.a_alpha / run.a_n, run.a_sx / run.a_n, b_ratio, run.b_alpha / run.b_n, run.b_sx / run.b_n,
			run.b_fx / run.b_load, 100.0 * b_ratio / a_ratio])
	var pac_c := 2.0 - 2.0 * asin(t.slide_grip_ratio) / PI
	var pac_b := tan(PI / (2.0 * pac_c))
	var s2 := sqrt(2.0)
	print("  tire model at the cornering peak with traction control holding the peak slip ratio: %.0f %% of the lateral grip left" % [
		100.0 * sin(pac_c * atan(pac_b * s2)) / s2])


func _add_tire(tr, s: Dictionary, k: String) -> void:
	for i in 4:
		if tr.wheel_contact[i]:
			s[k + "_fy"] = s.get(k + "_fy", 0.0) + absf(tr.wheel_fy[i])
			s[k + "_fx"] = s.get(k + "_fx", 0.0) + absf(tr.wheel_fx[i])
			s[k + "_load"] = s.get(k + "_load", 0.0) + tr.wheel_load[i]
			s[k + "_alpha"] = s.get(k + "_alpha", 0.0) + absf(rad_to_deg(tr.wheel_slip_angle[i])) / 4.0
			s[k + "_sx"] = s.get(k + "_sx", 0.0) + absf(tr.wheel_slip_ratio[i]) / 4.0
	s[k + "_n"] = s.get(k + "_n", 0) + 1


# ---------------------------------------------------------------- plumbing

func _run(variant: Dictionary, world: String, spawn: Transform3D, seconds: float, drive: Callable, extra: Shape3D = null) -> Dictionary:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	if world.begins_with("flat"):
		var ground := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		cs.shape = WorldBoundaryShape3D.new()
		ground.add_child(cs)
		if extra:
			var cs2 := CollisionShape3D.new()
			cs2.shape = extra
			ground.add_child(cs2)
		vp.add_child(ground)
	else:
		var scene: Node = load("res://scenes/test_ground.tscn").instantiate()
		for n in ["Truck", "ChaseCamera", "HUD"]:
			scene.get_node(n).free()
		if world.begins_with("road:"):
			for bump in scene.get_node("SuspensionRoad").get_children():
				if not bump.name.begins_with("S" + world.get_slice(":", 1)):
					bump.free()
		vp.add_child(scene)
	var truck: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	truck.player_controlled = false
	truck.transform = spawn
	truck.tuning = _tuning(variant)
	vp.add_child(truck)
	var s := {}
	for i in int(seconds / DT):
		if drive.call(truck, i * DT, s):
			break
		await physics_frame
	s.final = "%s %s %s" % [var_to_str(truck.global_transform), var_to_str(truck.linear_velocity), var_to_str(truck.angular_velocity)]
	vp.queue_free()
	await process_frame
	return s


func _pitch(tr: Node3D) -> float:
	return rad_to_deg(asin(clampf(tr.global_basis.z.y, -1, 1)))


func _roll(tr: Node3D) -> float:
	return rad_to_deg(asin(clampf(tr.global_basis.x.y, -1, 1)))


const ROWS := [
	["ride", "Ride height, body origin (m)", "%.3f"],
	["jitter", "At rest: max speed or spin after 6 s (m/s, rad/s)", "%.4f"],
	["t60", "0-60 km/h (s)", "%.2f"],
	["top", "Top speed, 950 m (km/h)", "%.1f"],
	["squat", "Squat on launch, nose up (deg)", "%.1f"],
	["brake", "Braking 60-0 on dirt (m)", "%.1f"],
	["dive", "Nose dive under braking (deg)", "%.1f"],
	["roll", "Cornering 40 km/h half steer: roll (deg)", "%.2f"],
	["lat_g", "  lateral accel (g)", "%.3f"],
	["land_g_40", "Jump landing 40 km/h: peak g", "%.2f"],
	["land_g_60", "Jump landing 60 km/h: peak g", "%.2f"],
	["land_g_80", "Jump landing 80 km/h: peak g", "%.2f"],
	["land_comp_80", "  80 km/h: max compression (m, fender 0.31)", "%.3f"],
	["drop_g_2.90", "Level drop 2.9 m/s (40 km/h jump): peak g", "%.2f"],
	["drop_g_4.30", "Level drop 4.3 m/s (60 km/h jump): peak g", "%.2f"],
	["drop_g_5.75", "Level drop 5.75 m/s (80 km/h jump): peak g", "%.2f"],
	["drop_g_7.00", "Level drop 7 m/s: peak g", "%.2f"],
	["drop_up_5.75", "  5.75 m/s: rebound height (m)", "%.2f"],
	["land_pitch_80", "  80 km/h: pitch at touchdown (deg)", "%.1f"],
	["road_comp", "Road test 30 km/h: max compression (m)", "%.3f"],
	["road_up", "  worst section: frames with a wheel unloaded (%)", "%.0f"],
	["road_roll", "  max roll (deg)", "%.1f"],
	["donut_yaw", "Donut (full lock+throttle): yaw rate (deg/s)", "%.1f"],
	["donut_radius", "  radius (m)", "%.1f"],
	["donut_speed", "  speed (km/h)", "%.1f"],
	["donut_roll", "  max roll (deg)", "%.1f"],
	["air_brake", "In the air, 0.5 s full brake: pitch rate (deg/s, + nose up)", "%.1f"],
	["air_throttle", "In the air, 0.5 s full throttle: pitch rate (deg/s)", "%.1f"],
	["air_brake_err", "  body + wheels angular momentum error, brake (%)", "%.1f"],
	["determinism", "Deterministic (course repeated, bit-identical)", "%s"],
]


func _print_table(results: Dictionary) -> void:
	var names := results.keys()
	var line := "%-58s" % "Metric"
	for n in names:
		line += "%16s" % n.left(15)
	print("\n" + line + "\n" + "-".repeat(line.length()))
	for row in ROWS:
		line = "%-58s" % row[1]
		for n in names:
			var v = results[n].get(row[0])
			line += "%16s" % ((row[2] % v) if v != null and not (v is float and is_inf(v)) else "-")
		print(line)
	for n in names:
		var flips := []
		for k in ["road_flip", "donut_flip", "land_flip_40", "land_flip_60", "land_flip_80"]:
			if results[n].get(k, false):
				flips.append(k)
		if flips:
			print("%s rolled over: %s" % [n, flips])


func _gates(results: Dictionary) -> void:
	if not results.has("pro"):
		return
	var p: Dictionary = results.pro
	var c: Dictionary = results.get("classic", {})
	var checks := {
		"pro: no NaN": not p.nan,
		"pro: no jitter at rest (< 0.01)": p.jitter < 0.01,
		"pro: deterministic": p.determinism,
		"pro: road compression within the fender limit": p.road_comp <= FENDER,
		"pro: no rollover on the road test or the jumps": not (p.road_flip or p.land_flip_40 or p.land_flip_60 or p.land_flip_80),
		"pro: in-air momentum conserved (< 5 %)": p.air_brake_err < 5.0,
		"pro: braking in the air pitches the nose down": p.air_brake < 0.0,
	}
	if c:
		for v in ["2.90", "4.30", "5.75", "7.00"]:
			checks["pro: level drop %s m/s: peak g no higher than classic (+3 %%)" % v] = p["drop_g_" + v] <= c["drop_g_" + v] * 1.03
		var mp: float = (p.land_g_40 + p.land_g_60 + p.land_g_80) / 3.0
		var mc: float = (c.land_g_40 + c.land_g_60 + c.land_g_80) / 3.0
		checks["pro: ramp jumps 40/60/80: mean peak g no higher than classic (+3 %)"] = mp <= mc * 1.03
		checks["pro: jumps: compression within the fender limit"] = p.land_comp_80 <= FENDER
	print("\nGates")
	for k in checks:
		print("  %-66s %s" % [k, "PASS" if checks[k] else "FAIL"])
		_failed = _failed or not checks[k]
