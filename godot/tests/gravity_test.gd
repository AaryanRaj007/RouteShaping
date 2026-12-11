## Headless falling-physics check: 5 m drop and 15-degree ramp launches, measured vs ideal.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/gravity_test.gd
## Options after --:
##   --gravity=12.75   override tuning gravity for this run
##   --nodrag          zero aerodynamic drag for this run
## Exit code 1 if airtime or distance differ from the ideal by more than 2%.
extends SceneTree

const DT := 1.0 / 60.0
const DROP := 5.0
const TOLERANCE := 2.0  # percent

var _worst := 0.0


func _initialize() -> void:
	_run()


func _run() -> void:
	var tr := _spawn(false, Vector3(0, 50, 0))
	await physics_frame
	await physics_frame
	var state := PhysicsServer3D.body_get_direct_state(tr.get_rid())
	var g := _gravity(tr)
	print("gravity %.3f m/s^2 (project %.2f x gravity_scale %.4f), vector %s" % [g, ProjectSettings.get_setting("physics/3d/default_gravity"), tr.gravity_scale, ProjectSettings.get_setting("physics/3d/default_gravity_vector")])
	print("damping on the truck: linear %.3f /s, angular %.3f /s (project defaults %.2f / %.2f, body mode %d/%d, 0 = combine)" % [
		state.total_linear_damp, state.total_angular_damp,
		ProjectSettings.get_setting("physics/3d/default_linear_damp"), ProjectSettings.get_setting("physics/3d/default_angular_damp"),
		tr.linear_damp_mode, tr.angular_damp_mode])
	print("drag area %.1f m^2, physics %d Hz, time scale %.1f, mass %.0f kg" % [tr.tuning.drag_area, Engine.physics_ticks_per_second, Engine.time_scale, tr.mass])
	tr.get_parent().queue_free()

	print("\n%-34s %9s %9s %7s" % ["Falling and flying", "measured", "ideal", "diff"])
	await _drop()
	for kmh in [40.0, 60.0, 80.0]:
		await _jump(kmh)
	print("RESULT: %s (worst %.1f%%, limit %.0f%%)" % ["PASS" if _worst <= TOLERANCE else "FAIL", _worst, TOLERANCE])
	quit(0 if _worst <= TOLERANCE else 1)


func _gravity(tr: RigidBody3D) -> float:
	return ProjectSettings.get_setting("physics/3d/default_gravity") * tr.gravity_scale


func _spawn(test_ground: bool, at: Vector3) -> RigidBody3D:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	if test_ground:
		var scene: Node = load("res://scenes/test_ground.tscn").instantiate()
		for n in ["Truck", "ChaseCamera", "HUD"]:
			scene.get_node(n).free()
		vp.add_child(scene)
	else:
		var floor_body := StaticBody3D.new()
		var shape := CollisionShape3D.new()
		shape.shape = WorldBoundaryShape3D.new()
		floor_body.add_child(shape)
		vp.add_child(floor_body)
	var tr: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	tr.player_controlled = false
	tr.tuning = tr.tuning.duplicate()
	var args := OS.get_cmdline_user_args()
	for a in args:
		if a.begins_with("--gravity="):
			tr.tuning.gravity = a.get_slice("=", 1).to_float()
	if "--nodrag" in args:
		tr.tuning.drag_area = 0.0
	tr.position = at
	vp.add_child(tr)
	return tr


func _row(name: String, measured: float, ideal: float, unit: String) -> void:
	var diff := 100.0 * (measured - ideal) / ideal
	_worst = maxf(_worst, absf(diff))
	print("%-34s %7.3f %s %7.3f %s %+6.1f%%" % [name, measured, unit, ideal, unit, diff])


## Peak compression, time on the bump stop and hardest hit while landing.
func _landing(tr: RigidBody3D, s: Dictionary) -> void:
	var stop_from: float = tr.tuning.max_compression - tr.tuning.bump_stop_length
	var deepest: float = Array(tr.wheel_compression).max()
	s.comp = maxf(s.get("comp", -9.0), deepest)
	if deepest > stop_from:
		s.stop = s.get("stop", 0.0) + DT
	# Hardest hit felt by the body (includes the rigid wheel stops), in real g.
	var vy: float = tr.linear_velocity.y
	s.hit = maxf(s.get("hit", 0.0), (vy - s.get("vy", vy)) / DT / 9.81)
	s.vy = vy


func _print_landing(s: Dictionary) -> void:
	print("    landing: max compression %.1f cm, %.0f ms on the bump stop, hardest hit %.1f g" % [s.get("comp", 0.0) * 100, s.get("stop", 0.0) * 1000, s.get("hit", 0.0)])


## Drop with the tires DROP m above flat ground, wheels hanging at full droop.
func _drop() -> void:
	var tr := _spawn(false, Vector3.ZERO)
	var t: Resource = tr.tuning
	# Body origin height that puts the hanging tire bottoms DROP m up (wheel centers at 0.115).
	var y0: float = DROP + t.wheel_radius + t.max_droop - 0.115
	tr.global_position = Vector3(0, y0, 0)
	var prev := y0
	var steps := 0
	var fall := 0.0
	var speed := 0.0
	var s := {"vy": 0.0}
	for i in 240:
		await physics_frame
		var y := tr.global_position.y
		if steps > 0 or y < y0 - 1e-6:
			steps += 1
		if fall == 0.0 and y <= y0 - DROP:
			fall = (steps - 1 + (prev - (y0 - DROP)) / (prev - y)) * DT
			speed = (prev - y) / DT
		if fall > 0.0:
			_landing(tr, s)
		prev = y
	var g := _gravity(tr)
	_row("Drop 5 m: fall time", fall, sqrt(2.0 * DROP / g), "s  ")
	_row("Drop 5 m: impact speed", speed, sqrt(2.0 * g * DROP), "m/s")
	_print_landing(s)
	tr.get_parent().queue_free()


## Drive up the 15-degree ramp at a held speed, then compare the flight (all wheels
## off to first wheel contact) with a projectile launched from the same state.
func _jump(kmh: float) -> void:
	var tr := _spawn(true, Vector3(0, 1.0, 0))
	var s := {}
	var takeoff := {}
	var flight := {}
	for i in 900:
		await physics_frame
		var com := tr.global_transform * tr.center_of_mass
		var contacts := Array(tr.wheel_contact).count(1)
		tr.steer = clampf(-tr.global_position.x * 0.3 - tr.global_basis.z.x * 3.0, -1.0, 1.0)
		tr.throttle = clampf((kmh / 3.6 - tr.forward_speed()) * 0.8, 0.0, 1.0) if i > 30 and takeoff.is_empty() else 0.0
		if takeoff.is_empty():
			if com.z > 45.0 and contacts == 0:
				takeoff = {"frame": i, "p": com, "v": tr.linear_velocity}
		elif flight.is_empty():
			if contacts > 0:
				flight = {"frame": i, "p": com, "v": tr.linear_velocity}
				s.vy = tr.linear_velocity.y
		else:
			_landing(tr, s)
			if i > flight.frame + 90:
				break
	if flight.is_empty():
		print("%d km/h: never took off and landed" % kmh)
		_worst = 100.0
		tr.get_parent().queue_free()
		return
	var g := _gravity(tr)
	var v: Vector3 = takeoff.v
	var d: Vector3 = flight.p - takeoff.p
	var air: float = (flight.frame - takeoff.frame) * DT
	var ideal_air := (v.y + sqrt(maxf(v.y * v.y - 2.0 * g * d.y, 0.0))) / g
	print("Ramp at %d km/h: takeoff %.1f km/h, %.1f m/s upward, lands %.1f m lower" % [kmh, Vector2(v.x, v.z).length() * 3.6, v.y, -d.y])
	_row("  airtime", air, ideal_air, "s  ")
	_row("  jump distance", Vector2(d.x, d.z).length(), Vector2(v.x, v.z).length() * ideal_air, "m  ")
	var v1: Vector3 = flight.v
	print("    horizontal speed lost in the air: %.1f km/h (ideal 0)" % ((Vector2(v.x, v.z).length() - Vector2(v1.x, v1.z).length()) * 3.6))
	_print_landing(s)
	tr.get_parent().queue_free()
