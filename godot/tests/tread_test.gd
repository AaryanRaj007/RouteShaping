## Headless tire-tread comparison per surface.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/tread_test.gd
## "before" = no lugs and the old dirt grip 0.85, "off" = no lugs, "on" = tuning as saved.
extends SceneTree

const SURFACES := ["dirt", "grass", "rock", "mud"]
const VARIANTS := ["before", "off", "on"]
const DT := 1.0 / 60.0


func _initialize() -> void:
	_run()


func _run() -> void:
	await physics_frame
	print("%-26s %-7s %9s %9s %9s %9s" % ["", "tread", "dirt", "grass", "rock", "mud"])
	var rows := {"0-60 km/h (s)": _accel, "braking 60-0 (m)": _braking, "cornering limit (g)": _cornering, "steepest climb (deg)": _climb}
	var results := {}
	for name in rows:
		for v in VARIANTS:
			var line := "%-26s %-7s" % [name, v]
			for s in 4:
				var value: float = await rows[name].call(v, s)
				results["%s/%s/%d" % [name, v, s]] = value
				line += " %9s" % ("never" if value < 0.0 else "%.2f" % value if value < 10.0 else "%.1f" % value)
			print(line)
		print("")
	var ok := true
	for name in rows:
		for s in [0, 2]:  # hard surfaces: tread on must stay within a few percent of before
			var change: float = 100.0 * (results["%s/on/%d" % [name, s]] / results["%s/before/%d" % [name, s]] - 1.0)
			var good := absf(change) <= 5.0
			ok = ok and good
			print("%s  %s on %s: on vs before %+.1f%% (limit 5%%)" % ["PASS" if good else "FAIL", name, SURFACES[s], change])
	print("RESULT: %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)


func _spawn(variant: String, surface: int, ground_shape: Shape3D, ground_basis: Basis, at: Transform3D) -> RigidBody3D:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	var ground := StaticBody3D.new()
	ground.set_meta("surface", surface)
	ground.basis = ground_basis
	var cs := CollisionShape3D.new()
	cs.shape = ground_shape
	ground.add_child(cs)
	vp.add_child(ground)
	var tr: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	tr.player_controlled = false
	tr.tuning = tr.tuning.duplicate()
	if variant != "on":
		tr.tuning.lug_depth_front = 0.0
		tr.tuning.lug_depth_rear = 0.0
	if variant == "before":
		tr.tuning.grip_dirt = 0.85
	tr.transform = at
	vp.add_child(tr)
	return tr


func _flat(variant: String, surface: int) -> RigidBody3D:
	return _spawn(variant, surface, WorldBoundaryShape3D.new(), Basis(), Transform3D(Basis(), Vector3(0, 1, 0)))


func _done(tr: Node, value: float) -> float:
	tr.get_parent().queue_free()
	await process_frame
	return value


func _accel(variant: String, surface: int) -> float:
	var tr := _flat(variant, surface)
	for i in 1920:
		await physics_frame
		if i >= 120:
			tr.throttle = 1.0
			if tr.forward_speed() >= 60.0 / 3.6:
				return await _done(tr, (i - 120) * DT)
	return await _done(tr, -1.0)


func _braking(variant: String, surface: int) -> float:
	var tr := _flat(variant, surface)
	var from := Vector3.INF
	for i in 3000:
		await physics_frame
		if from == Vector3.INF:
			tr.throttle = 1.0 if i >= 120 else 0.0
			if tr.forward_speed() >= 60.0 / 3.6:
				from = tr.global_position
				tr.throttle = 0.0
				tr.brake_input = 1.0
		elif tr.linear_velocity.length() < 0.2:
			return await _done(tr, tr.global_position.distance_to(from))
	return await _done(tr, -1.0)


## Steady circle with speed rising: the highest sideways acceleration held for 1 s.
func _cornering(variant: String, surface: int) -> float:
	var tr := _flat(variant, surface)
	var last := Vector3.ZERO
	var window := PackedFloat64Array()
	var best := 0.0
	for i in 1800:
		await physics_frame
		var v := Vector3(tr.linear_velocity.x, 0, tr.linear_velocity.z)
		tr.throttle = clampf(((10.0 + 2.5 * i * DT) / 3.6 - tr.forward_speed()) * 0.5, 0.0, 1.0)
		tr.steer = 0.7 if i > 180 else 0.0
		if i > 240 and v.length() > 1.0:
			var accel := (v - last) / DT
			window.append(accel.cross(v.normalized()).length() / 9.81)
			if window.size() > 60:
				window.remove_at(0)
				var sum := 0.0
				for a in window:
					sum += a
				best = maxf(best, sum / window.size())
		last = v
		if tr.global_basis.y.y < 0.5:
			break
	return await _done(tr, best)


## Steepest slope (binary search) the truck drives 5 m up from a standstill.
func _climb(variant: String, surface: int) -> float:
	var lo := 0.0
	var hi := 55.0
	for n in 8:
		var mid := (lo + hi) * 0.5
		if await _climbs(variant, surface, mid):
			lo = mid
		else:
			hi = mid
	return lo


func _climbs(variant: String, surface: int, degrees: float) -> bool:
	var box := BoxShape3D.new()
	box.size = Vector3(30, 1, 300)
	var slope := Basis(Vector3.RIGHT, -deg_to_rad(degrees))  # +Z uphill
	var tr := _spawn(variant, surface, box, slope, Transform3D(slope, slope * Vector3(0, 1.45, -40)))
	var start := 0.0
	var ok := false
	for i in 600:
		await physics_frame
		var along: float = (slope.inverse() * tr.global_position).z
		if i < 90:
			tr.brake_input = 1.0
			start = along
		else:
			tr.brake_input = 0.0
			tr.throttle = 1.0
			if tr.global_basis.y.dot(slope.y) < 0.5:
				break
			if along - start > 5.0:
				ok = true
				break
	tr.get_parent().queue_free()
	await process_frame
	return ok
