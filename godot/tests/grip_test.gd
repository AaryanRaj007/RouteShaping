## Grip on the real mountain shape. Finds even stretches of every steepness and runs
## the truck on them, with the ground treated as each surface in turn.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/grip_test.gd
## Add  -- --log  for the per-wheel diagnosis on the painted surfaces.
extends SceneTree

const DT := 1.0 / 60.0
const NAMES := ["dirt", "grass", "rock", "mud"]

var _terrain: Node
var _world: Node
var _patches := {}  # whole degrees -> {at: Vector3, up: Vector3 (uphill, level), deg: float, rough: float}


func _initialize() -> void:
	_run()


func _h(at: Vector3) -> float:
	return _terrain.data.get_height(at)


## The straightest stretch (22 m along the fall line, level across) for each whole degree.
func _find_patches() -> void:
	for z in range(-224, 225, 4):
		for x in range(-224, 225, 4):
			var c := Vector3(x, 0, z)
			var g := Vector3(_h(c + Vector3(8, 0, 0)) - _h(c - Vector3(8, 0, 0)), 0, _h(c + Vector3(0, 0, 8)) - _h(c - Vector3(0, 0, 8)))
			if g.length() < 0.5:
				continue
			var up := g.normalized()
			var side := up.cross(Vector3.UP)
			var slope := (_h(c + up * 12.0) - _h(c - up * 8.0)) / 20.0
			var rough := 0.0
			for k in range(-8, 13, 2):
				rough = maxf(rough, absf(_h(c + up * k) - (_h(c - up * 8.0) + slope * (k + 8))))
				rough = maxf(rough, absf(_h(c + up * k + side * 2.0) - _h(c + up * k - side * 2.0)) * 0.5)
			var deg := roundi(rad_to_deg(atan(slope)))
			if rough < 0.7 and deg >= 8 and (not _patches.has(deg) or rough < _patches[deg].rough):
				c.y = _h(c)
				_patches[deg] = {"at": c, "up": up, "slope": slope, "rough": rough}


## A truck on the patch, `along` metres up from its middle, facing `heading` degrees from uphill.
func _spawn(patch: Dictionary, along: float, heading: float, surface := -1) -> RigidBody3D:
	var truck: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	truck.player_controlled = false
	truck.surface_override = surface
	var up: Vector3 = patch.up
	var normal := Vector3(-up.x * patch.slope, 1.0, -up.z * patch.slope).normalized()
	var forward := up.rotated(Vector3.UP, deg_to_rad(heading))
	forward = (forward - normal * forward.dot(normal)).normalized()
	var basis := Basis(normal.cross(forward), normal, forward)
	var at: Vector3 = patch.at + up * along
	at.y = _h(at)
	truck.transform = Transform3D(basis, at + normal * 0.95)
	_world.add_child(truck)
	return truck


func _ticks(seconds: float) -> void:
	for i in int(seconds / DT):
		await physics_frame


func _hold(truck: RigidBody3D, seconds: float) -> void:
	truck.throttle = 0.0
	truck.brake_input = 1.0
	await _ticks(seconds)


## From rest, full throttle: did it get 8 m up in 7 s?
func _climbs(patch: Dictionary, surface: int) -> bool:
	var truck := _spawn(patch, -6.0, 0.0, surface)
	await _hold(truck, 1.5)
	var from := truck.global_position
	truck.brake_input = 0.0
	truck.throttle = 1.0
	await _ticks(7.0)
	var gained: float = (truck.global_position - from).dot(patch.up)
	truck.free()
	return gained > 8.0


## Stopped across the slope for 5 s: how far it slid downhill, cm (brake held or no input).
func _creep(patch: Dictionary, surface: int, heading: float, brake: float) -> float:
	var truck := _spawn(patch, 0.0, heading, surface)
	await _hold(truck, 2.0)
	var from := truck.global_position
	truck.brake_input = brake
	await _ticks(5.0)
	var slid: float = -(truck.global_position - from).dot(patch.up) * 100.0
	truck.free()
	return slid


## Driving across the slope at about 15 km/h with no steering: downhill drift over 15 m, cm.
func _drift(patch: Dictionary, surface: int) -> float:
	var truck := _spawn(patch, 0.0, 90.0, surface)
	await _hold(truck, 1.0)
	truck.brake_input = 0.0
	var from := truck.global_position
	var heading := truck.global_basis.z
	for i in 600:
		truck.throttle = clampf((15.0 / 3.6 - truck.forward_speed()) * 0.8, 0.0, 1.0)
		# Hold the compass heading, so only true sideways slip shows as drift.
		var f := truck.global_basis.z
		truck.steer = clampf(Vector2(f.x, f.z).angle_to(Vector2(heading.x, heading.z)) * -3.0, -1.0, 1.0)
		await physics_frame
		if Vector2(truck.global_position.x - from.x, truck.global_position.z - from.z).length() > 15.0:
			break
	var drift: float = -(truck.global_position - from).dot(patch.up) * 100.0
	truck.free()
	return drift


## Downhill from 25 km/h, full brake: distance to stop, m.
func _braking(patch: Dictionary, surface: int) -> float:
	var truck := _spawn(patch, 8.0, 180.0, surface)
	await _hold(truck, 1.0)
	truck.brake_input = 0.0
	truck.linear_velocity = truck.global_basis.z * 25.0 / 3.6
	for i in 4:
		truck.wheel_omega[i] = 25.0 / 3.6 / truck.tuning.wheel_radius
	truck.brake_input = 1.0
	var from := truck.global_position
	for i in 600:
		await physics_frame
		if truck.linear_velocity.length() < 0.3:
			break
	var d := truck.global_position.distance_to(from)
	truck.free()
	return d if d < 40.0 else INF


func _flat_0_60(surface: int) -> float:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = WorldBoundaryShape3D.new()
	ground.add_child(cs)
	vp.add_child(ground)
	var truck: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	truck.player_controlled = false
	truck.surface_override = surface
	truck.position = Vector3(0, 1, 0)
	vp.add_child(truck)
	await _ticks(1.5)
	truck.throttle = 1.0
	var t := 0.0
	while truck.forward_speed() < 60.0 / 3.6 and t < 15.0:
		await physics_frame
		t += DT
	vp.queue_free()
	await process_frame
	return t


func _log(patch: Dictionary, heading: float, label: String) -> void:
	var truck := _spawn(patch, -6.0 if heading == 0.0 else 0.0, heading)
	await _hold(truck, 1.5)
	truck.brake_input = 0.0
	var surf := {}
	var sums := []
	for w in 4:
		sums.append({"bite": 0.0, "sx": 0.0, "sx_max": 0.0, "angle": 0.0, "load": 0.0, "used": 0.0, "n": 0})
	var from := truck.global_position
	for i in 240:
		truck.throttle = 1.0 if heading == 0.0 else clampf((15.0 / 3.6 - truck.forward_speed()) * 0.8, 0.0, 1.0)
		await physics_frame
		for w in 4:
			if not truck.wheel_contact[w]:
				continue
			var s: Dictionary = sums[w]
			s.n += 1
			s.bite += truck.wheel_bite_long[w]
			s.sx += absf(truck.wheel_slip_ratio[w])
			s.sx_max = maxf(s.sx_max, absf(truck.wheel_slip_ratio[w]))
			s.angle += absf(rad_to_deg(truck.wheel_slip_angle[w]))
			s.load += truck.wheel_load[w] / 1000.0
			s.used += truck.wheel_grip_used[w]
			var name: String = NAMES[truck.wheel_surface[w]]
			surf[name] = surf.get(name, 0) + 1
	var moved: float = (truck.global_position - from).dot(truck.global_basis.z)
	var loads := 0.0
	print("%s: moved %.1f m, gear %d, ground under wheels %s" % [label, moved, truck.gear, surf])
	for w in 4:
		var s: Dictionary = sums[w]
		var n := maxf(s.n, 1)
		loads += s.load / n
		print("    %s  load %5.1f kN  slip %5.0f%% (max %4.0f%%)  angle %4.1f deg  tread +%2.0f%%  grip used %3.0f%%  contact %3.0f%%" % [
			["FL", "FR", "BL", "BR"][w], s.load / n, s.sx / n * 100.0, s.sx_max * 100.0, s.angle / n, s.bite / n * 100.0, s.used / n * 100.0, s.n / 2.4])
	var deg := rad_to_deg(atan(patch.slope))
	print("    sum of loads %.1f kN, weight x cos(slope) %.1f kN, weight x sin(slope) %.1f kN" % [
		loads, truck.mass * 9.81 * cos(deg_to_rad(deg)) / 1000.0, truck.mass * 9.81 * sin(deg_to_rad(deg)) / 1000.0])
	truck.free()


func _run() -> void:
	await process_frame
	var scene: Node = load("res://scenes/mountain.tscn").instantiate()
	for n in ["Truck", "ChaseCamera", "HUD", "LapManager", "TrackHUD", "SummitDebug"]:
		scene.get_node(n).free()
	root.add_child(scene)
	_world = scene
	_terrain = scene.get_node("Terrain3D")
	await physics_frame
	_find_patches()
	var degrees := _patches.keys()
	degrees.sort()
	print("even stretches found on the mountain: %s deg" % [degrees])
	var near := func(want: int) -> Dictionary:
		var best: int = degrees[0]
		for d in degrees:
			if absi(d - want) < absi(best - want):
				best = d
		return _patches[best]

	if "--log" in OS.get_cmdline_user_args():
		for want in [10, 15, 20, 25]:
			await _log(near.call(want), 0.0, "climb %d deg, full throttle" % want)
		for want in [15, 20, 25]:
			await _log(near.call(want), 90.0, "traverse %d deg, 15 km/h" % want)
		quit()
		return

	print("\n%-44s %8s %8s %8s %8s" % ["", "dirt", "grass", "rock", "mud"])
	var rows := {"steepest climb from rest (deg)": [], "stopped across 20 deg, brake held: slid (cm)": [], "stopped across 20 deg, no input: slid (cm)": [],
		"stopped facing up 20 deg, no input (cm)": [], "driving across 20 deg: drift in 15 m (cm)": [], "braking downhill 20 deg from 25 km/h (m)": [], "0-60 km/h on flat (s)": []}
	for surface in 4:
		var steepest := 0
		var misses := 0
		for d in degrees:
			if await _climbs(_patches[d], surface):
				steepest = d
				misses = 0
			else:
				misses += 1
				if misses == 3:  # one rough patch must not end the search
					break
		var traverse: Dictionary = near.call(20)
		rows["steepest climb from rest (deg)"].append(steepest)
		rows["stopped across 20 deg, brake held: slid (cm)"].append(await _creep(traverse, surface, 90.0, 1.0))
		rows["stopped across 20 deg, no input: slid (cm)"].append(await _creep(traverse, surface, 90.0, 0.0))
		rows["stopped facing up 20 deg, no input (cm)"].append(await _creep(traverse, surface, 0.0, 0.0))
		rows["driving across 20 deg: drift in 15 m (cm)"].append(await _drift(traverse, surface))
		rows["braking downhill 20 deg from 25 km/h (m)"].append(await _braking(traverse, surface))
		rows["0-60 km/h on flat (s)"].append(await _flat_0_60(surface))
	for name in rows:
		var line := "%-44s" % name
		for v in rows[name]:
			line += " %8.2f" % v if name.begins_with("0-60") else " %8.1f" % v
		print(line)
	quit()
