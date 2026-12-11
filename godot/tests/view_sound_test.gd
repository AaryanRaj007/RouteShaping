## Headless checks for the cameras and the synthesised sound.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/view_sound_test.gd
## Add  -- --wav=/some/file.wav  to save a listening sample of the engine.
extends SceneTree

const TruckSound = preload("res://scripts/truck_sound.gd")
const TruckAudio = preload("res://scripts/truck_audio.gd")

var _failed := false


func _initialize() -> void:
	_run()


func _check(ok: bool, text: String) -> void:
	_failed = _failed or not ok
	print("%s  %s" % ["PASS" if ok else "FAIL", text])


func _world(at: Vector3) -> Node:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	var scene: Node = load("res://scenes/test_ground.tscn").instantiate()
	scene.get_node("HUD").free()
	scene.get_node("ChaseCamera").speed_label = null
	var tr: RigidBody3D = scene.get_node("Truck")
	tr.player_controlled = false
	tr.position = at
	vp.add_child(scene)
	scene.get_node("ChaseCamera").set_physics_process(true)  # off in headless by default
	return scene


func _run() -> void:
	await physics_frame  # until the tree is up, _ready would run after _world() returns
	await _jump_view()
	await _camera_clipping()
	await _sound()
	await _loop_audio()
	print("RESULT: %s" % ("FAIL" if _failed else "PASS"))
	quit(1 if _failed else 0)


## Ramp jump at 60 km/h: how much the old and new chase cameras move vertically.
func _jump_view() -> void:
	var scene := _world(Vector3(0, 1, 0))
	var tr: RigidBody3D = scene.get_node("Truck")
	var cam: Camera3D = scene.get_node("ChaseCamera")
	var old := Transform3D(Basis(), Vector3(0, 6.5, -13))
	var lo := {}
	var hi := {}
	for i in 480:
		await physics_frame
		tr.throttle = clampf((60.0 / 3.6 - tr.forward_speed()) * 0.8, 0.0, 1.0) if tr.global_position.z < 52.0 else 0.0
		var p := tr.global_position
		old.origin = old.origin.lerp(p + Vector3(0, 5.5, -13), 1.0 - exp(-4.0 / 60.0))  # the old camera
		old = old.looking_at(p + Vector3.UP * 2.0)
		if p.z < 40.0 or p.z > 85.0:  # takeoff, flight, landing
			continue
		var values := {"truck height": p.y, "old camera height": old.origin.y, "new camera height": cam.global_position.y,
			"old: truck up/down on screen": _elevation(old, p), "new: truck up/down on screen": _elevation(cam.global_transform, p)}
		for k in values:
			lo[k] = minf(lo.get(k, INF), values[k])
			hi[k] = maxf(hi.get(k, -INF), values[k])
	print("Ramp jump at 60 km/h, vertical movement:")
	for k in lo:
		print("    %-32s %5.1f %s" % [k, hi[k] - lo[k], "deg" if "screen" in k else "m"])
	scene.get_parent().queue_free()


func _elevation(cam: Transform3D, p: Vector3) -> float:
	var local := cam.affine_inverse() * p
	return rad_to_deg(atan2(local.y, -local.z))


## Every view over the courses: never under ground, in a wall or inside the truck.
func _camera_clipping() -> void:
	var courses := [Vector3(0, 1, 0), Vector3(40, 1, 5), Vector3(-40, 1, 8), Vector3(15, 1, 62), Vector3(80, 1, 8), Vector3(-130, 1, -12)]
	var ray := PhysicsRayQueryParameters3D.new()
	ray.collision_mask = 1
	for m in 5:
		var min_height := INF
		var buried := 0
		var nearest := INF
		var frames := 0
		for start in courses:
			var scene := _world(start)
			var tr: RigidBody3D = scene.get_node("Truck")
			var cam: Camera3D = scene.get_node("ChaseCamera")
			cam.set_mode(m)
			for i in 360:
				await physics_frame
				tr.throttle = 0.8 if i > 60 else 0.0
				if i < 30 or tr.global_basis.y.y < 0.5:
					continue
				frames += 1
				var space := tr.get_world_3d().direct_space_state
				ray.from = cam.global_position  # ground straight below; none = under the world
				ray.to = cam.global_position + Vector3.DOWN * 60.0
				var hit := space.intersect_ray(ray)
				var h: float = -INF if hit.is_empty() else cam.global_position.y - hit.position.y
				min_height = minf(min_height, h)
				ray.from = tr.global_position + Vector3.UP  # something between truck and camera
				ray.to = cam.global_position
				buried += int(h < 0.0 or not space.intersect_ray(ray).is_empty())
				nearest = minf(nearest, _truck_distance(tr, cam.global_position))
			scene.get_parent().queue_free()
			await process_frame
		_check(buried == 0 and nearest > 0.3, "%-14s %4d frames, blocked or under ground %d, lowest %.2f m above ground, closest to truck %.2f m" % [
			["Chase", "Wheel cam", "Front quarter", "Side", "Free orbit"][m], frames, buried, min_height, nearest])


## Distance from a point to the truck's collision boxes and tires (0 = inside).
func _truck_distance(tr: RigidBody3D, point: Vector3) -> float:
	var d := INF
	for c in tr.get_children():
		if c is CollisionShape3D and c.shape is BoxShape3D:
			var local: Vector3 = c.global_transform.affine_inverse() * point
			var h: Vector3 = c.shape.size * 0.5
			d = minf(d, local.distance_to(local.clamp(-h, h)))
	for w in tr._wheel_nodes:
		var local: Vector3 = w.global_transform.affine_inverse() * point
		var radial: float = maxf(Vector2(local.y, local.z).length() - tr.tuning.wheel_radius, 0.0)
		var side: float = maxf(absf(local.x) - tr.tuning.wheel_width * 0.5, 0.0)
		d = minf(d, Vector2(radial, side).length())
	return d


func _sound() -> void:
	var scene := _world(Vector3(0, 1, 0))
	var tr: RigidBody3D = scene.get_node("Truck")
	var cam: Camera3D = scene.get_node("ChaseCamera")
	_check(cam.get_child_count() == 0 and Engine.time_scale == 1.0, "headless: the camera creates no sound or UI, time scale untouched")
	for i in 90:
		await physics_frame
	var sound := TruckSound.new()
	sound.truck = tr
	cam.add_child(sound)
	sound.set_process(false)  # render here instead
	var samples := PackedFloat32Array()
	var usec := 0
	var idle_end := 0
	var max_step := 0.0
	var last := 0.0
	for i in 600:  # 2.5 s idle, 5 s flat out through the gears, 2.5 s lifted off
		tr.throttle = 1.0 if i >= 150 and i < 450 else 0.0
		await physics_frame
		var t := Time.get_ticks_usec()
		sound.update_state(1.0 / 60.0)
		var out: PackedVector2Array = sound.render(int(22050 / 60.0))
		usec += Time.get_ticks_usec() - t
		for v in out:
			samples.append(v.x)
			max_step = maxf(max_step, absf(v.x - last))
			last = v.x
		if i == 149:
			idle_end = samples.size()
			print("    idle: drivetrain %d rpm, sound %d rpm" % [tr.engine_rpm, sound.rpm])
			_check(tr.engine_rpm >= 700.0 and tr.engine_rpm <= 900.0 and absf(sound.rpm - tr.engine_rpm) < 20.0, "idle between 700 and 900 rpm and matching the drivetrain")
	_check(sound.peak < 1.0, "peak sample %.2f (below 1.0 = no clipping)" % sound.peak)
	_check(max_step < 0.5, "largest sample-to-sample jump %.2f (clicks would be near 1)" % max_step)
	# The lumpy idle repeats once per engine cycle (two revolutions).
	var a := idle_end - 22050
	var best := 0
	var best_value := -INF
	for lag in range(1500, 6000):
		var sum := 0.0
		for k in range(a, a + 8000, 4):
			sum += samples[k] * samples[k + lag]
		if sum > best_value:
			best_value = sum
			best = lag
	var cycle_rpm := 120.0 * 22050.0 / best
	_check(absf(cycle_rpm - 800.0) < 40.0, "idle waveform repeats at %.0f rpm" % cycle_rpm)
	print("    synthesis cost %.1f ms per second of audio = %.1f%% of one core" % [usec / 10000.0, usec / 100000.0])
	for a_arg in OS.get_cmdline_user_args():
		if a_arg.begins_with("--wav="):
			var wav := AudioStreamWAV.new()
			wav.format = AudioStreamWAV.FORMAT_16_BITS
			wav.mix_rate = 22050
			var bytes := PackedByteArray()
			bytes.resize(samples.size() * 2)
			for k in samples.size():
				bytes.encode_s16(k * 2, int(samples[k] * 32000.0))
			wav.data = bytes
			wav.save_to_wav(a_arg.get_slice("=", 1))
	scene.get_parent().queue_free()


## The loop-based sound that the game uses, fed by a real truck.
func _loop_audio() -> void:
	var lab: Node = load("res://scenes/sound_lab.tscn").instantiate()
	root.add_child(lab)
	await physics_frame
	_check(lab.get_child_count() == 0, "headless: the sound lab creates no audio")
	lab.queue_free()
	var scene := _world(Vector3(0, 1, 0))
	var tr: RigidBody3D = scene.get_node("Truck")
	for i in 90:
		await physics_frame
	var audio := TruckAudio.new()
	audio.truck = tr
	scene.add_child(audio)
	audio.set_process(false)  # stepped here instead
	var top_rpm := 0.0
	var loudest := 0.0
	var pitch_error := 0.0
	var stretch := 1.0
	for i in 600:  # 2.5 s idle, 5 s flat out, 2.5 s lifted off
		tr.throttle = 1.0 if i >= 150 and i < 450 else 0.0
		await physics_frame
		audio._read_truck(1.0 / 60.0)
		audio.step(1.0 / 60.0)
		top_rpm = maxf(top_rpm, audio.rpm)
		for loop in audio.loops:
			loudest = maxf(loudest, loop.player.volume_linear)
			if loop.player.volume_linear > 0.05:
				pitch_error = maxf(pitch_error, absf(loop.player.pitch_scale * loop.rpm / audio.rpm - 1.0))
				stretch = maxf(stretch, maxf(loop.player.pitch_scale, 1.0 / loop.player.pitch_scale))
		if i == 149:
			var main := ""
			var best := 0.0
			for loop in audio.loops:
				if loop.player.volume_linear > best:
					best = loop.player.volume_linear
					main = "%s %d" % [loop.mode, roundi(loop.rpm)]
			_check(absf(audio.rpm - 800.0) < 20.0 and main == "off 800", "loops at idle: heard %d rpm, main loop '%s'" % [audio.rpm, main])
	_check(top_rpm > 2500.0 and top_rpm <= 4500.0, "heard rpm reaches %d flat out (range 800 to 4500)" % top_rpm)
	_check(pitch_error < 0.01, "audible loops follow the heard rpm (worst %.2f%%)" % (pitch_error * 100))
	_check(stretch <= 1.43, "no audible loop is stretched more than %.2fx" % stretch)
	_check(audio.pop_count >= 3, "lift-off fired %d exhaust pops" % audio.pop_count)
	_check(loudest <= 1.0, "loudest loop gain %.2f" % loudest)
	scene.get_parent().queue_free()
