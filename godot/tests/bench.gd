## Headless physics cost per step, per feature:
##   tools/godot --headless --fixed-fps 60 --path godot -s res://tests/bench.gd
## Drives trucks around test_ground with full throttle and weaving steering.
## Wall time per physics step, median of 3 runs, after a discarded warm-up.
## Run-to-run noise is about +-10 us.
## Add  -- --terrain  to compare the Terrain3D worlds against test_ground instead,
## or  -- --memory=<test_ground|track|mountain> --trucks=N  for the memory of one setup.
extends SceneTree

const STEPS := 1200
const REPEATS := 3
const PARTS := ["ground casts", "suspension + anti-roll", "engine + gearbox + split", "tires + diffs + drag", "wheel visuals"]
const TRUCK := "res://scenes/truck.tscn"
const WORLDS := ["test_ground", "track", "mountain"]

var _hold := false  # memory mode: keep the world loaded after timing


func _initialize() -> void:
	_run_all()


func _run_all() -> void:
	await _bench("", {})  # warm-up
	var trucks := 1
	var memory := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--trucks="):
			trucks = int(a.get_slice("=", 1))
		elif a.begins_with("--memory="):
			memory = a.get_slice("=", 1)
	if memory != "":
		await _memory(memory, trucks)
		return
	if "--terrain" in OS.get_cmdline_user_args():
		await _compare_worlds()
		return
	var empty: float = (await _median("", {}))[0]
	var body_only: float = (await _median(TRUCK, {"_script_off": true}))[0]
	var vb: float = (await _median("res://scenes/truck_vb.tscn", {}))[0]
	var ray: Array = await _median(TRUCK, {"wheel_cast": 0, "continuous_collision": false})
	var cyl: Array = await _median(TRUCK, {"wheel_cast": 1, "continuous_collision": false})
	var full: Array = await _median(TRUCK, {})
	var ccd: Array = await _median(TRUCK, {"continuous_collision": true})

	print("\nPhysics cost per step (headless, one truck, microseconds)")
	print("%-58s %8s" % ["", "us/step"])
	print("%-58s %8.1f" % ["Empty world", empty])
	print("%-58s %8.1f" % ["+ one active Jolt body (fixed cost per world, shared)", body_only - empty])
	print("%-58s %8.1f" % ["Old VehicleBody3D truck, total", vb])
	print("%-58s %8.1f" % ["New truck (defaults: cylinder casts, no CCD), total", full[0]])
	print("  of which truck script, all features: %.1f" % (full[0] - body_only))
	for p in 5:
		print("    %-54s %8.1f" % [PARTS[p], full[1][p]])
	print("%-58s %8.1f" % ["Cylinder casts instead of rays (ground-cast difference)", cyl[1][0] - ray[1][0]])
	print("%-58s %8.1f" % ["Turning CCD on (total difference)", ccd[0] - full[0]])

	print("\nTrucks sharing one world (all features on)")
	for n in [1, 4, 8]:
		var t: float = (await _median(TRUCK, {"_count": n}))[0]
		print("  %d truck(s): %6.1f us/step total, %5.1f per truck  ->  %5d truck-steps/s per Godot process" % [n, t, t / n, int(1e6 / t * n)])
	quit()


func _compare_worlds() -> void:
	print("\n%-36s %12s %12s %12s" % ["Physics cost per step, us", "test_ground", "track", "mountain"])
	var parts := []
	for row in [["empty world", "", 1], ["1 truck", TRUCK, 1], ["8 trucks", TRUCK, 8]]:
		var cells := []
		for world in WORLDS:
			var result: Array = await _median(row[1], {"_count": row[2], "_world": world})
			cells.append(result[0])
			if row[0] == "1 truck":
				parts.append(result[1])
		print("%-36s %12.1f %12.1f %12.1f" % [row[0], cells[0], cells[1], cells[2]])
	for p in 5:
		print("  1 truck, %-25s %12.1f %12.1f %12.1f" % [PARTS[p], parts[0][p], parts[1][p], parts[2][p]])
	quit()


## Peak memory of this whole process (engine + world + trucks), one setup per run.
func _memory(world: String, count: int) -> void:
	_hold = true
	await _bench(TRUCK, {"_count": count, "_world": world})
	var out := []
	OS.execute("ps", ["-o", "rss=", "-p", str(OS.get_process_id())], out)
	print("memory %-12s %d truck(s): %4d MB resident, %4d MB of it Godot allocations" % [
		world, count, int(out[0]) / 1024, OS.get_static_memory_peak_usage() / 1048576])
	quit()


func _median(path: String, opts: Dictionary) -> Array:
	var runs := []
	for k in REPEATS:
		runs.append(await _bench(path, opts))
	runs.sort_custom(func(a, b): return a[0] < b[0])
	return runs[REPEATS / 2]


func _bench(path: String, opts: Dictionary) -> Array:
	var vp := SubViewport.new()
	vp.own_world_3d = true
	root.add_child(vp)
	var world: String = opts.get("_world", "test_ground")
	var scene: Node = load("res://scenes/%s.tscn" % world).instantiate()
	for n in ["Truck", "ChaseCamera", "HUD", "LapManager", "TrackHUD", "SummitDebug"]:
		if scene.has_node(n):
			scene.get_node(n).free()
	if world != "test_ground":
		var camera := Camera3D.new()  # Terrain3D wants one
		camera.current = true
		scene.add_child(camera)
	vp.add_child(scene)
	var course: Curve3D = null  # where trucks are spread out
	if world == "track":
		course = load("res://terrain_data/track1_path.res")
	elif world == "mountain":
		course = Curve3D.new()
		for p in JSON.parse_string(FileAccess.get_file_as_string("res://terrain_data/mountain_routes.json"))[0].points:
			course.add_point(Vector3(p[0], p[1], p[2]))
	var trucks := []
	if path != "":
		for k in opts.get("_count", 1):
			var truck: RigidBody3D = load(path).instantiate()
			truck.tuning = truck.tuning.duplicate()
			for key in opts:
				if not key.begins_with("_"):
					truck.tuning.set(key, opts[key])
			truck.player_controlled = false
			truck.position = Vector3(k * 12.0, 1.0, 0)  # side by side; trucks don't collide with each other
			if course:
				var s: float = 8.0 + k * 40.0
				var ahead := course.sample_baked(s + 3.0) - course.sample_baked(s)
				truck.transform = Transform3D(Basis(Vector3.UP, atan2(ahead.x, ahead.z)), course.sample_baked(s) + Vector3.UP * 1.2)
			vp.add_child(truck)
			if "profile" in truck:
				truck.profile = true
			if opts.get("_script_off", false):
				truck.set_physics_process(false)
			trucks.append(truck)
	for i in 60:  # settle, not timed
		await physics_frame
	for truck in trucks:
		if "profile_usec" in truck:
			truck.profile_usec.fill(0)
	var start := Time.get_ticks_usec()
	for i in STEPS:
		for truck in trucks:
			truck.throttle = 1.0
			truck.steer = sin(i / 40.0)
		await physics_frame
	var per_step := float(Time.get_ticks_usec() - start) / STEPS
	var parts := PackedFloat64Array([0, 0, 0, 0, 0])
	if trucks and "profile_usec" in trucks[0]:
		for p in 5:
			parts[p] = float(trucks[0].profile_usec[p]) / STEPS
	if not _hold:
		vp.queue_free()
		await process_frame
	return [per_step, parts]
