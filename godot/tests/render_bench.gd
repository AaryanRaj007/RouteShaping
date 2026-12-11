## Frame time of the interactive game, in a real window (briefly kept on top, since
## macOS does not draw hidden windows). Vsync off, so the numbers are not capped at 60;
## add --vsync to see what the player gets (frames late = slower than 20 ms).
##   tools/godot --path godot --audio-driver Dummy --resolution 2560x1600 -s res://tests/render_bench.gd
## Options after --:  --scene=mountain   --level=0|1|2 (graphics quality)   --shots (save pictures)
##   --toggles (switch one thing off at a time)
## The truck stands at the start, half way up route 1 and at the summit.
extends SceneTree

const WARMUP := 90
const FRAMES := 150

var _scene: Node
var _truck: RigidBody3D
var _rid: RID


func _initialize() -> void:
	_run()


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _measure(label: String) -> Dictionary:
	await _frames(WARMUP)
	var sum := {"gpu": 0.0, "cpu": 0.0, "physics": 0.0}
	var times := PackedFloat32Array()
	var last := Time.get_ticks_usec()
	for i in FRAMES:
		await process_frame
		var now := Time.get_ticks_usec()
		times.append((now - last) / 1000.0)
		last = now
		sum.gpu += RenderingServer.viewport_get_measured_render_time_gpu(_rid)
		sum.cpu += RenderingServer.viewport_get_measured_render_time_cpu(_rid) + RenderingServer.get_frame_setup_time_cpu()
		sum.physics += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	var total := 0.0
	for t in times:
		total += t
	var frame := total / FRAMES
	var late := 0
	for t in times:
		late += 1 if t > 20.0 else 0
	times.sort()
	var r := {"late": late, "fps": 1000.0 / frame, "frame": frame, "low": 1000.0 / times[int(FRAMES * 0.95)], "gpu": sum.gpu / FRAMES, "cpu": sum.cpu / FRAMES, "physics": sum.physics / FRAMES,
		"tris": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME), "draws": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"vmem": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0}
	print("%-34s %5.1f fps  late %3d/%d  (95%%: %4.0f)  frame %5.1f ms  gpu %5.1f  cpu-render %4.1f  physics %4.1f  %5.2f Mtri  %4d draws  %4d MB video" % [
		label, r.fps, r.late, FRAMES, r.low, r.frame, r.gpu, r.cpu, r.physics, r.tris / 1e6, r.draws, r.vmem])
	return r


func _run() -> void:
	var scene_name := "mountain"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scene="):
			scene_name = a.get_slice("=", 1)
	var toggles := "--toggles" in OS.get_cmdline_user_args()
	var shots := ""
	var graphics = load("res://scripts/graphics_quality.gd")
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--level="):
			graphics.level = int(a.get_slice("=", 1))
		elif a.begins_with("--shots="):
			shots = a.get_slice("=", 1)
	await process_frame
	var vsync := "--vsync" in OS.get_cmdline_user_args()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vsync else DisplayServer.VSYNC_DISABLED)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, true)
	_scene = load("res://scenes/%s.tscn" % scene_name).instantiate()
	if _scene.has_node("LapManager"):
		_scene.get_node("LapManager").records_path = ""
		_scene.get_node("LapManager").set_physics_process(false)
	root.add_child(_scene)
	_truck = _scene.get_node("Truck")
	_rid = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_rid, true)
	await _frames(30)
	print("window %s, renderer %s" % [DisplayServer.window_get_size(), ProjectSettings.get_setting_with_override("rendering/renderer/rendering_method")])
	var spots := {"start": _truck.global_transform}
	if scene_name == "mountain":
		var points: Array = JSON.parse_string(FileAccess.get_file_as_string("res://terrain_data/mountain_routes.json"))[0].points
		for spot in [["half way", points.size() / 2], ["summit", points.size() - 1]]:
			var p: Array = points[spot[1]]
			var q: Array = points[spot[1] - 8]
			spots[spot[0]] = Transform3D(Basis(Vector3.UP, atan2(p[0] - q[0], p[2] - q[2])), Vector3(p[0], p[1] + 1.2, p[2]))
	for spot in spots:
		_truck.reset_to(spots[spot])
		await _measure("%s, %s" % [graphics.LEVELS[graphics.level].name, spot])
		if shots != "":
			RenderingServer.force_draw(false)
			root.get_texture().get_image().save_png("%s_%s_%d.png" % [shots, spot.replace(" ", "_"), graphics.level])
	# Driving off from the start: moving camera, spinning wheels, shadows moving.
	_truck.reset_to(spots["start"])
	await _frames(20)
	_truck.player_controlled = false
	_truck.throttle = 0.7
	await _measure("%s, driving" % graphics.LEVELS[graphics.level].name)
	_truck.throttle = 0.0
	if toggles:
		_truck.reset_to(spots[spots.keys()[mini(1, spots.size() - 1)]])
		var sun: DirectionalLight3D = _scene.get_node("Sun")
		var terrain: Node = _scene.get_node("Terrain3D") if _scene.has_node("Terrain3D") else null
		var off := [
			["shadows off", func(): sun.shadow_enabled = false, func(): sun.shadow_enabled = true],
			["truck hidden", func(): _truck.visible = false, func(): _truck.visible = true],
			["resolution scale 0.5", func(): root.scaling_3d_scale = 0.5, func(): root.scaling_3d_scale = 1.0],
		]
		if terrain:
			off.append(["terrain hidden", func(): terrain.visible = false, func(): terrain.visible = true])
		if terrain:
			off.append(["512 px textures", _textures.bind(terrain, 512), _textures.bind(terrain, 1024)])
			off.append(["mesh_size 32", func(): terrain.mesh_size = 32, func(): terrain.mesh_size = 48])
		for t in off:
			t[1].call()
			await _measure("  half way, " + t[0])
			t[2].call()
	quit()


## Swap the terrain textures for smaller copies (and back), in memory only.
func _textures(terrain: Node, size: int) -> void:
	for asset in terrain.assets.texture_list:
		for kind in ["albedo_texture", "normal_texture"]:
			var image: Image = load("res://assets/terrain_textures/%s_%s.res" % [asset.name, "albedo_height" if kind == "albedo_texture" else "normal_rough"]).get_image()
			if size != image.get_width():
				image.decompress()
				image.clear_mipmaps()
				image.resize(size, size, Image.INTERPOLATE_LANCZOS)
				image.generate_mipmaps()
				image.compress(Image.COMPRESS_BPTC, Image.COMPRESS_SOURCE_GENERIC)
			asset.set(kind, ImageTexture.create_from_image(image))
