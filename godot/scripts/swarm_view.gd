## Root of scenes/swarm_view.tscn: the watch-only swarm. `agents` identical trucks in one
## window, all from the normal spawn under the normal lap rules, driven by a frozen model
## from python/swarm_watch.py (no learning), seen from above. Each respawn gets a fresh
## mix of variety (swarm_ai.gd): 20 % clean control, the rest random; after the first
## minute 30 % copy the settings of one of the 5 fastest laps so far, changed a little.
## The record (fastest lap the replay checker passed, found by swarm_watch.py): its truck
## turns translucent red and its route is a red line; the old PB's route is a white line.
## Drawing only (physics, AI and lap rules are the same in every mode), --view=
##   dots  (default) every truck but the record holder is invisible: its meshes are freed
##         right after truck.gd builds them, and it is drawn as one small white dot from
##         one shared multimesh. The record holder gets a red see-through model.
##   none  as dots, without the dots      all  every truck model drawn (for comparison)
##
## Keys: wheel, pinch, + and -: zoom   drag or two-finger scroll: pan   Space: whole mountain
##       F: follow the record holder (again: back to the whole mountain)   V: dots on/off
## Command line (from swarm_watch.py): --agents=N --records=<dir> --old_pb=<replay.json>
## --graphics=low|medium --view=dots|none|all --shot=<file.png>
## Headless (python/swarm_watch.py --headless): no window, nothing drawn, physics as fast as
## the CPU goes. --verify=<jobs.json> (python/swarm_verify.py): one truck per job drives
## one recorded episode again ({settings, seed, phase}); the swarm's own choices are off.
extends Node3D

const SwarmAI = preload("res://scripts/swarm_ai.gd")
const ModelFix = preload("res://scripts/truck_model.gd")  # removes the dark light-beam cards (visual only)
const TruckModel = preload("res://assets/truck/truck_model.glb")
const LapManager = preload("res://scripts/lap_manager.gd")
const TruckScene = preload("res://scenes/truck.tscn")
const GraphicsQuality = preload("res://scripts/graphics_quality.gd")

@export var agents := 100
@export var action_repeat := 3
@export var episode_seconds := 180.0  ## as in training (observation 35 is time used / this)

const CONTROL_SHARE := 0.2
const COPY_SHARE := 0.3
const COPY_AFTER := 60.0   # s before copying starts
const COPY_FROM := 5       # copy one of this many fastest laps
const FULL_VIEW := {"focus": Vector3(75, 40, 45), "dist": 650.0}
const PITCH := deg_to_rad(62.0)
const FOLLOW_DIST := 70.0
const RED := Color(1.0, 0.12, 0.08)
const RED_TRUCK := Color(1.0, 0.15, 0.1, 0.55)

var ais: Array = []
var records_dir := ""
var _mountain: Node3D
var _terrain: Node3D
var _t0 := 0
var _laps: Array = []        # the fastest summits: [time, settings, record category]
var _summits: Array[int] = []
var _laps_done := 0
var _fails := 0
var _record := {}
var _record_mtime := 0
var _dots := MultiMeshInstance3D.new()
var _view := "dots"
var _model_xform := Transform3D()  # the model's place in truck.tscn
var _puppet: Node3D               # the record holder's red model (hidden views)
var _cam := Camera3D.new()
var _focus: Vector3 = FULL_VIEW.focus
var _dist: float = FULL_VIEW.dist
var _cam_focus: Vector3 = FULL_VIEW.focus
var _cam_dist: float = FULL_VIEW.dist
var _follow := -1
var _red_line := MeshInstance3D.new()
var _board := Label.new()
var _rng := RandomNumberGenerator.new()
var _shot := ""
var _next_shot := 0
var _next_board := 0
var _next_poll := 0
var _next_print := 0
var _rt_mark := [0, 0]       # [usec, physics frames] for the real-time factor
var _rt := 1.0
var _headless := false


func _ready() -> void:
	var args := {}
	for a in OS.get_cmdline_args() + OS.get_cmdline_user_args():
		var kv := a.lstrip("-").split("=", true, 1)
		if kv.size() == 2:
			args[kv[0]] = kv[1]
	agents = int(args.get("agents", agents))
	action_repeat = int(args.get("action_repeat", action_repeat))
	records_dir = args.get("records", "")
	_shot = args.get("shot", "")
	var env_seed := int(args.get("env_seed", 1))
	_view = args.get("view", _view)
	var jobs: Array = JSON.parse_string(FileAccess.get_file_as_string(args.verify)) if args.has("verify") else []
	if not jobs.is_empty():
		agents = jobs.size()
	_headless = DisplayServer.get_name() == "headless"
	if _headless:
		_view = "none"
	_rng.seed = env_seed
	$Sync.action_repeat = action_repeat
	if not _headless:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)  # no 60 fps cap
		Engine.max_fps = 0
		get_window().mode = Window.MODE_MAXIMIZED
		get_window().content_scale_factor = DisplayServer.screen_get_scale()

	_mountain = $Mountain
	for n in ["ChaseCamera", "TrackHUD", "HUD", "Ghost", "SummitDebug"]:  # the player's game parts
		if _mountain.has_node(n):
			_mountain.get_node(n).free()
	_terrain = _mountain.get_node("Terrain3D")
	SwarmAI.load_route()
	var first: RigidBody3D = _mountain.get_node("Truck")
	var first_laps: LapManager = _mountain.get_node("LapManager")
	var spawn := first.global_transform
	var summit: Vector3 = _mountain.get_node("SummitArea").global_position
	# The scene's own truck is not used: it is set up earlier than the others (it is ready before this
	# script runs) and does not drive bit-identically to them from the same start. Every swarm truck
	# is a fresh truck.tscn instance, built the same way, so any lap can be driven again on any truck.
	var spawn_area := first_laps.spawn_area
	var goal_area := first_laps.goal_area
	var map_half_size := first_laps.map_half_size
	first_laps.free()
	first.free()
	for i in agents:
		var truck: RigidBody3D = TruckScene.instantiate()
		truck.name = "Truck%d" % i
		_mountain.add_child(truck)
		truck.global_transform = spawn
		var laps := LapManager.new()
		laps.name = "LapManager%d" % i
		laps.truck = truck
		laps.spawn_area = spawn_area
		laps.goal_area = goal_area
		laps.map_half_size = map_half_size
		_mountain.add_child(laps)
		truck.player_controlled = false
		laps.records_path = ""
		laps.time_limit = episode_seconds
		if i == 0:
			_model_xform = truck.get_node("Model").transform
		if _headless:
			pass  # truck.gd frees the model itself
		elif _view == "all":
			for gi: GeometryInstance3D in truck.find_children("*", "GeometryInstance3D", true, false):
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		else:  # nothing to draw: free every mesh (truck.gd builds them in _ready, it needs the wheel places)
			for gi in truck.find_children("*", "GeometryInstance3D", true, false):
				gi.free()
			truck.get_node("Model").free()
			truck._axles.clear()  # visual only; its meshes are gone
		var ai := SwarmAI.new()
		ai.name = "AI%d" % i
		ai.index = i
		ai.truck = truck
		ai.laps = laps
		ai.terrain = _terrain
		ai.summit = summit
		ai.spawn = spawn
		ai.episode_seconds = episode_seconds
		ai.base_seed = env_seed
		ai.sync = $Sync
		ai.next_settings = _choose()
		if not jobs.is_empty():
			ai.verify_job = jobs[i]
			ai._job_state = 1
		add_child(ai)
		ai.setup()
		ai.episode_ended.connect(_on_episode_ended.bind(i))
		ais.append(ai)
	_t0 = Time.get_ticks_msec()
	if _headless:
		print("swarm: %d trucks, headless%s" % [agents, ", verifying %d laps" % jobs.size() if jobs else ""])
		return

	GraphicsQuality.level = 1 if args.get("graphics", "low") == "medium" else 0
	var graphics := GraphicsQuality.new()
	graphics.world = _mountain
	add_child(graphics)
	_cam.far = 3000.0
	_cam.fov = 50.0
	add_child(_cam)
	_cam.current = true
	_build_dots()
	add_child(_red_line)
	if args.has("old_pb") and FileAccess.file_exists(args.old_pb):
		var white := MeshInstance3D.new()
		white.mesh = _ribbon(JSON.parse_string(FileAccess.get_file_as_string(args.old_pb)).frames, 0.7, Color(1, 1, 1))
		add_child(white)
	_build_board()
	print("swarm: %d trucks, graphics %s, view %s" % [agents, GraphicsQuality.LEVELS[GraphicsQuality.level].name, _view])


# --- variety
func _choose() -> Dictionary:
	var r := _rng.randf()
	if r < CONTROL_SHARE:
		return {"kind": "control"}
	if r < CONTROL_SHARE + COPY_SHARE and _copying():
		var cat: String = ["standard", "back edge"][_rng.randi() % 2]  # each record category gets half the copies
		var pool := _laps.filter(func(l): return l[2] == cat)
		if pool.is_empty():
			pool = _laps
		return _mutate(pool[_rng.randi() % mini(COPY_FROM, pool.size())])
	var s := {"kind": "random",
		"start": [snappedf(_rng.randf_range(-SwarmAI.BOX_HALF, SwarmAI.BOX_HALF), 0.01), snappedf(_rng.randf_range(-SwarmAI.BOX_HALF, SwarmAI.BOX_HALF), 0.01)],
		"yaw": snappedf(_rng.randf_range(-20.0, 20.0), 0.1),
		"noise": [0.0, 0.0, 0.0], "crests": []}
	if _rng.randf() < 0.75:
		s.noise = [snappedf(_rng.randf_range(0.0, 0.25), 0.001), snappedf(_rng.randf_range(0.0, 0.15), 0.001),
			snappedf(_rng.randf_range(0.3, 2.0), 0.01) if _rng.randf() < 0.5 else 0.0]
	for k in SwarmAI.CRESTS.size():
		var c := [0.0, 0.0]
		if _rng.randf() < 0.5:
			c[0] = snappedf(_rng.randf_range(-0.12, 0.12), 0.001)
		if _rng.randf() < 0.35:
			c[1] = snappedf(_rng.randf_range(55.0, 95.0), 0.1)
		s.crests.append(c)
	return s


## A fast lap's settings, changed a little.
func _mutate(lap: Array) -> Dictionary:
	var p: Dictionary = lap[1]
	if p.kind == "control":
		p = {"start": [0.0, 0.0], "yaw": 0.0, "noise": [0.0, 0.0, 0.0], "crests": [[0.0, 0.0], [0.0, 0.0], [0.0, 0.0], [0.0, 0.0]]}
	var s := {"kind": "copy", "parent": snappedf(lap[0], 0.001),
		"start": [snappedf(clampf(p.start[0] + _rng.randf_range(-0.5, 0.5), -SwarmAI.BOX_HALF, SwarmAI.BOX_HALF), 0.01),
			snappedf(clampf(p.start[1] + _rng.randf_range(-0.5, 0.5), -SwarmAI.BOX_HALF, SwarmAI.BOX_HALF), 0.01)],
		"yaw": snappedf(clampf(p.yaw + _rng.randf_range(-2.0, 2.0), -20.0, 20.0), 0.1),
		"noise": [snappedf(p.noise[0] * _rng.randf_range(0.8, 1.2), 0.001), snappedf(p.noise[1] * _rng.randf_range(0.8, 1.2), 0.001), p.noise[2]],
		"crests": []}
	for c in p.crests:
		s.crests.append([snappedf(c[0] + (_rng.randf_range(-0.02, 0.02) if c[0] != 0.0 else 0.0), 0.001),
			snappedf(c[1] + (_rng.randf_range(-3.0, 3.0) if c[1] > 0.0 else 0.0), 0.1)])
	return s


func _on_episode_ended(info: Dictionary, i: int) -> void:
	if info.end == "summit":
		_laps_done += 1
		_summits.append(Time.get_ticks_msec())
		_laps.append([info.summit_time, ais[i].settings, info.get("category", "standard")])
		_laps.sort_custom(func(a, b): return a[0] < b[0])
		_laps.resize(mini(_laps.size(), 100))
	else:
		_fails += 1
	ais[i].next_settings = _choose()  # read by the respawn that follows this signal


## Copying starts after a minute of game time (not wall time: the same seed gives the same laps).
func _copying() -> bool:
	return Engine.get_physics_frames() >= COPY_AFTER * 60 and _laps.size() >= 3


# --- frame
func _process(delta: float) -> void:
	if _headless:
		var now := Time.get_ticks_msec()
		if now > _next_print:
			_next_print = now + 10000
			print("swarm: %.2f x real time, %d trucks, %d summits, %d other ends" % [_speed(), ais.size(), _laps_done, _fails])
		return
	if _dots.visible and _dots.multimesh != null:  # one buffer write for all dots (none yet while _ready maximizes the window)
		var buf := _dots.multimesh.buffer
		for i in ais.size():
			var p: Vector3 = ais[i].truck.global_position
			buf[i * 16 + 3] = p.x
			buf[i * 16 + 7] = p.y + 1.5
			buf[i * 16 + 11] = p.z
		_dots.multimesh.buffer = buf
	_update_camera(delta)
	var now := Time.get_ticks_msec()
	if now > _next_poll:
		_next_poll = now + 2000
		_poll_record()
	if now > _next_board:
		_next_board = now + 500
		var us := Time.get_ticks_usec()
		var frames := Engine.get_physics_frames()
		if _rt_mark[0] > 0:
			_rt = (frames - _rt_mark[1]) / 60.0 / ((us - _rt_mark[0]) / 1e6)
		_rt_mark = [us, frames]
		_update_board()
	if _shot != "" and now > _next_shot:
		_next_shot = now + 60000
		if now - _t0 > 20000:
			_save_shot()
	if now > _next_print:
		_next_print = now + 10000
		print("swarm: %d fps, real time x%.2f, %d trucks, %d summits, %d other ends, %d summits in the last minute; ms per physics tick %.1f, per frame %.1f" % [
			Engine.get_frames_per_second(), _rt, ais.size(), _laps_done, _fails, _last_minute(),
			Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000, Performance.get_monitor(Performance.TIME_PROCESS) * 1000])


func _last_minute() -> int:
	var now := Time.get_ticks_msec()
	while not _summits.is_empty() and now - _summits[0] > 60000:
		_summits.pop_front()
	return _summits.size()


## One small screen-sized square per truck, all in one multimesh (one draw call).
func _build_dots() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var quad := QuadMesh.new()
	quad.size = Vector2(0.006, 0.006)  # with fixed_size: a share of the screen height
	mm.mesh = quad
	mm.instance_count = ais.size()
	for i in ais.size():
		mm.set_instance_transform(i, Transform3D())
		mm.set_instance_color(i, Color(1, 1, 1))
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.fixed_size = true
	_dots.material_override = m
	_dots.multimesh = mm
	_dots.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_dots.visible = _view == "dots"
	add_child(_dots)


# --- camera
func _update_camera(delta: float) -> void:
	if _follow >= 0:
		_focus = ais[_follow].truck.global_position
	var k := 1.0 - exp(-6.0 * delta)
	_cam_focus = _cam_focus.lerp(_focus, k)
	_cam_dist = lerpf(_cam_dist, _dist, k)
	_cam.global_position = _cam_focus + Vector3(0, sin(PITCH), cos(PITCH)) * _cam_dist
	_cam.look_at(_cam_focus, Vector3.UP)


func _zoom(f: float) -> void:
	_dist = clampf(_dist * f, 12.0, 1200.0)


func _pan(screen: Vector2) -> void:
	_follow = -1
	var s := _dist * 0.0012
	_focus += Vector3(-screen.x * s, 0, -screen.y * s / sin(PITCH))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMagnifyGesture:
		_zoom(1.0 / event.factor)
	elif event is InputEventPanGesture:
		_pan(-event.delta * 12.0)
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
		_zoom(0.9)
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_zoom(1.1)
	elif event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		_pan(event.relative)
	elif event is InputEventKey and event.pressed:
		var key: Key = event.physical_keycode
		if key in [KEY_EQUAL, KEY_KP_ADD]:
			_zoom(0.9)
		elif key in [KEY_MINUS, KEY_KP_SUBTRACT]:
			_zoom(1.1)
		elif event.echo:
			return
		elif key == KEY_V:
			_dots.visible = not _dots.visible
		elif key == KEY_SPACE or (key == KEY_F and _follow >= 0):
			_follow = -1
			_focus = FULL_VIEW.focus
			_dist = FULL_VIEW.dist
		elif key == KEY_F and _record.has("truck"):
			_follow = _record.truck
			_dist = minf(_dist, FOLLOW_DIST)


# --- record (written by swarm_watch.py once the replay checker passes a lap)
func _poll_record() -> void:
	if records_dir == "":
		return
	var path := records_dir.path_join("current_record.json")
	if not FileAccess.file_exists(path) or FileAccess.get_modified_time(path) == _record_mtime:
		return
	_record_mtime = FileAccess.get_modified_time(path)
	var rec = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not rec is Dictionary or not FileAccess.file_exists(str(rec.get("replay", ""))):
		_record_mtime = 0  # half written: try again
		return
	if _record.has("truck"):
		_paint(_record.truck, false)
	_record = rec
	_record.truck = int(rec.truck)
	_paint(_record.truck, true)
	_red_line.mesh = _ribbon(JSON.parse_string(FileAccess.get_file_as_string(rec.replay)).frames, 1.4, RED)


## The record truck: translucent red, red dot; or back to normal. In the hidden views its
## model is made only now (and freed when the record moves on).
func _paint(i: int, red: bool) -> void:
	_dots.multimesh.set_instance_color(i, RED if red else Color(1, 1, 1))
	var truck: Node3D = ais[i].truck
	if _view != "all":
		if not red:
			if _puppet:
				_puppet.free()
				_puppet = null
			return
		_puppet = TruckModel.instantiate()
		ModelFix.strip_light_beams(_puppet)
		_puppet.transform = _model_xform
		truck.add_child(_puppet)
		truck = _puppet
	for mi: MeshInstance3D in truck.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null:
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for s in mi.mesh.get_surface_count():
			if not red:
				mi.set_surface_override_material(s, null)
				continue
			var src := mi.get_active_material(s)
			var m: BaseMaterial3D = src.duplicate() if src is BaseMaterial3D else StandardMaterial3D.new()
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
			m.albedo_color = RED_TRUCK
			m.emission_enabled = true
			m.emission = Color(0.7, 0.0, 0.0)
			mi.set_surface_override_material(s, m)


## A lap's route as a thin ribbon just above the ground.
func _ribbon(frames: Array, width: float, color: Color) -> ImmediateMesh:
	var pts: Array[Vector3] = []
	for k in frames.size() - 1:
		var a := Vector3(frames[k][0], 0, frames[k][2])
		var b := Vector3(frames[k + 1][0], 0, frames[k + 1][2])
		var n := maxi(1, ceili(a.distance_to(b)))
		for j in n:
			var p := a.lerp(b, float(j) / n)
			var h: float = _terrain.data.get_height(p)
			if not is_nan(h):
				pts.append(Vector3(p.x, h + 1.5, p.z))
	var mesh := ImmediateMesh.new()
	if pts.size() < 2:
		return mesh
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for k in pts.size():
		var d := pts[mini(k + 1, pts.size() - 1)] - pts[maxi(k - 1, 0)]
		var side := Vector3(-d.z, 0, d.x).normalized() * width * 0.5
		mesh.surface_add_vertex(pts[k] - side)
		mesh.surface_add_vertex(pts[k] + side)
	mesh.surface_end()
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, m)
	return mesh


# --- board
func _build_board() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.45)
	bg.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", bg)
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_KEEP_SIZE, 12)
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	layer.add_child(panel)
	_board.add_theme_font_size_override("font_size", 13)
	panel.add_child(_board)


func _update_board() -> void:
	var recs: Dictionary = _record.get("records", {})
	var best := "Record back edge  %s\nRecord standard  %s   (red: the faster)" % [
		"%.2f s" % recs["back edge"] if recs.has("back edge") else "--", "%.2f s" % recs["standard"] if recs.has("standard") else "--"]
	var copying := "copying the fastest laps' settings: ON (30 %)" if _copying() else "copying fastest settings: off (after 1 min)"
	_board.text = "%s\n(training PB 26.27 s, standard: white line)\nlaps done %d   failed %d\nsummits in the last minute %d\n%d trucks   %d fps   real time x%.2f\n%s\nwheel/pinch/+-: zoom  drag: pan\nSpace: whole mountain  F: follow record  V: dots" % [
		best, _laps_done, _fails, _last_minute(), ais.size(), Engine.get_frames_per_second(), _rt, copying]


## A window behind others is not drawn: force two draws, read the second.
func _save_shot() -> void:
	RenderingServer.force_draw(false)
	await get_tree().process_frame
	RenderingServer.force_draw(false)
	await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(_shot)


## Game seconds per wall second since the last call.
func _speed() -> float:
	var us := Time.get_ticks_usec()
	var frames := Engine.get_physics_frames()
	var r := 0.0
	if _rt_mark[0] > 0:
		r = (frames - _rt_mark[1]) / 60.0 / ((us - _rt_mark[0]) / 1e6)
	_rt_mark = [us, frames]
	return r
