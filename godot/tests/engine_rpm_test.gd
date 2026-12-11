## Where the engine sits: gear, drivetrain RPM and heard RPM on dirt, and what other
## gearing would do. Information only.
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/engine_rpm_test.gd
## Add  -- --gearing  for the gearbox comparison.
extends SceneTree

const TruckAudio = preload("res://scripts/truck_audio.gd")
const DT := 1.0 / 60.0
const HIGH := [3000.0, 3500.0, 4000.0]  # heard rpm thresholds
## name: [gear ratios, shift up, shift down, light-throttle up, light-throttle down]
const GEARINGS := {
	"3 gears, 6500 (old)": [[2.48, 1.48, 1.0], 6500.0, 3200.0, 6500.0, 3200.0],
	"3 gears, 3500 always": [[2.48, 1.48, 1.0], 3500.0, 2000.0, 3500.0, 2000.0],
	"5 gears, 6500": [[2.48, 1.98, 1.58, 1.26, 1.0], 6500.0, 3200.0, 6500.0, 3200.0],
	"5 gears, 5000": [[2.48, 1.98, 1.58, 1.26, 1.0], 5000.0, 3000.0, 5000.0, 3000.0],
	"5 gears, 3500": [[2.48, 1.98, 1.58, 1.26, 1.0], 3500.0, 2400.0, 3500.0, 2400.0],
	"3 gears, by throttle": [[2.48, 1.48, 1.0], 6500.0, 3200.0, 3500.0, 1800.0],
}


func _initialize() -> void:
	_run()


func _run() -> void:
	await physics_frame
	if "--gearing" in OS.get_cmdline_user_args():
		await _gearing()
	else:
		await _current()
	quit()


func _spawn(gearing: Array = []) -> Array:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = WorldBoundaryShape3D.new()
	ground.add_child(cs)
	vp.add_child(ground)
	var tr: RigidBody3D = load("res://scenes/truck.tscn").instantiate()
	tr.player_controlled = false
	if not gearing.is_empty():
		tr.tuning = tr.tuning.duplicate()
		tr.tuning.gear_ratios = PackedFloat32Array(gearing[0])
		tr.tuning.shift_up_rpm = gearing[1]
		tr.tuning.shift_down_rpm = gearing[2]
		tr.tuning.shift_up_light_rpm = gearing[3]
		tr.tuning.shift_down_light_rpm = gearing[4]
	tr.position = Vector3(0, 1, 0)
	vp.add_child(tr)
	var audio := TruckAudio.new()  # only to compute the heard rpm
	audio.truck = tr
	vp.add_child(audio)
	audio.set_process(false)
	audio.set_physics_process(false)
	return [tr, audio]


## Drive for `seconds` with throttle = pedal.call(speed). Samples every tick once
## `from.call(time, speed)` has been true.
func _drive(pair: Array, seconds: float, pedal: Callable, from: Callable) -> Array:
	var tr: RigidBody3D = pair[0]
	var audio: Node = pair[1]
	var samples := []
	var started := false
	for i in int((seconds + 2.0) / DT):
		await physics_frame
		var t := i * DT - 2.0  # 2 s to settle
		tr.throttle = pedal.call(tr.forward_speed()) if t >= 0.0 else 0.0
		audio._read_truck(DT)
		audio.step(DT)
		started = started or (t >= 0.0 and from.call(t, tr.forward_speed()))
		if started:
			samples.append({"t": t, "gear": tr.gear, "kmh": tr.forward_speed() * 3.6, "drive": tr.engine_rpm, "heard": audio.rpm})
	return samples


func _free(pair: Array) -> void:
	pair[0].get_parent().queue_free()
	await process_frame


func _row(title: String, samples: Array) -> void:
	var lo := {"kmh": INF, "drive": INF, "heard": INF}
	var hi := {"kmh": -INF, "drive": -INF, "heard": -INF}
	var above := [0.0, 0.0, 0.0]
	var mean := 0.0
	for s in samples:
		for k in lo:
			lo[k] = minf(lo[k], s[k])
			hi[k] = maxf(hi[k], s[k])
		mean += s.heard / samples.size()
		for j in 3:
			above[j] += DT if s.heard > HIGH[j] else 0.0
	print("%-30s %7.1f  %9s  %11s  %11s %6d  %6.1f %6.1f %6.1f" % [title, samples.size() * DT,
		"%d-%d" % [lo.kmh, hi.kmh], "%d-%d" % [lo.drive, hi.drive], "%d-%d" % [lo.heard, hi.heard], mean, above[0], above[1], above[2]])


func _current() -> void:
	print("%-30s %7s  %9s  %11s  %11s %6s  %6s %6s %6s" % ["Run (dirt, flat)", "seconds", "km/h", "drive rpm", "heard rpm", "mean", ">3000", ">3500", ">4000"])
	var pair := _spawn()
	var full := await _drive(pair, 20.0, func(_v): return 1.0, func(_t, _v): return true)
	await _free(pair)
	var gears := {}
	for s in full:
		if not gears.has(s.gear):
			gears[s.gear] = []
		gears[s.gear].append(s)
	for g in gears:
		_row("full throttle, gear %d" % g, gears[g])
	_row("full throttle, all 20 s", full)
	for kmh in [40.0, 60.0]:
		var target: float = kmh / 3.6
		var reached := func(_t, v): return v >= target - 0.3
		for kind in [["smooth", func(v): return clampf((target - v) * 0.5, 0.0, 1.0)], ["keyboard on/off", func(v): return 1.0 if v < target else 0.0]]:
			pair = _spawn()
			var samples := await _drive(pair, 25.0, kind[1], reached)
			await _free(pair)
			_row("cruise %d km/h, %s" % [kmh, kind[0]], samples.slice(120))


func _gearing() -> void:
	print("%-24s %6s %6s %6s | %s | %7s | %s" % ["Gearing", "0-60 s", "top", "60-0 m", "cruise rpm 40 / 60", ">5000", "rpm drop at each upshift (full throttle)"])
	for name in GEARINGS:
		var pair := _spawn(GEARINGS[name])
		var full := await _drive(pair, 29.0, func(_v): return 1.0, func(_t, _v): return true)  # ground ends near 1000 m
		await _free(pair)
		var t60 := -1.0
		var top := 0.0
		var high_drive := 0.0
		var drops := []
		for i in full.size():
			var s: Dictionary = full[i]
			if t60 < 0.0 and s.kmh >= 60.0:
				t60 = s.t
			top = maxf(top, s.kmh)
			if s.t < 20.0:
				high_drive += DT if s.drive > 5000.0 else 0.0
			if i > 0 and s.gear > full[i - 1].gear and i + 18 < full.size():
				drops.append("%d to %d" % [full[i - 1].drive, full[i + 18].drive])
		# 60-0: accelerate to 60 km/h, then full brake.
		pair = _spawn(GEARINGS[name])
		var tr: RigidBody3D = pair[0]
		var from := Vector3.INF
		var dist := -1.0
		for i in 3000:
			await physics_frame
			if from == Vector3.INF:
				tr.throttle = 1.0 if i >= 120 else 0.0
				if tr.forward_speed() >= 60.0 / 3.6:
					from = tr.global_position
					tr.throttle = 0.0
					tr.brake_input = 1.0
			elif tr.linear_velocity.length() < 0.2:
				dist = tr.global_position.distance_to(from)
				break
		await _free(pair)
		var cruise := ""
		for kmh in [40.0, 60.0]:  # light, steady throttle
			var target: float = kmh / 3.6
			pair = _spawn(GEARINGS[name])
			var samples := await _drive(pair, 18.0, func(v): return clampf((target - v) * 0.5, 0.0, 1.0), func(t, _v): return t > 12.0)
			await _free(pair)
			cruise += " %5d (g%d)" % [samples[-1].drive, samples[-1].gear]
		print("%-24s %6.2f %6.1f %6.1f | %s | %6.1fs | %s" % [name, t60, top, dist, cruise, high_drive, ", ".join(drops)])
