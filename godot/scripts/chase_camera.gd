## The game camera: C cycles views, V toggles slow motion. Also shows speed and, in the
## interactive game only, creates the truck's sound. Values: scenes/camera_tuning.tres.
## Chase zoom (human game and watch.py): pinch, two-finger scroll, mouse wheel, + and -;
## 0 resets. Only the distance changes (height scales with it, so the angle stays); it is
## smoothed, kept within ZOOM_MIN..ZOOM_MAX of the default and remembered in ZOOM_FILE.
extends Camera3D

const Tuning = preload("res://scripts/camera_tuning.gd")
const TruckSound = preload("res://scripts/truck_sound.gd")
const TruckAudio = preload("res://scripts/truck_audio.gd")
const GraphicsQuality = preload("res://scripts/graphics_quality.gd")

enum Mode { CHASE, WHEEL, QUARTER, SIDE, ORBIT }
const MODE_NAMES := ["Chase", "Wheel cam", "Front quarter", "Side", "Free orbit (right drag, scroll)"]
const CHASE_SCALE := 0.88  # default chase distance and height x this: the truck a bit bigger
const ZOOM_MIN := 0.75     # 25 % closer than the default
const ZOOM_MAX := 1.25     # 25 % farther
const ZOOM_STEP := 1.06    # per wheel click or key press
const ZOOM_SMOOTHING := 8.0
const ZOOM_FILE := "user://camera.cfg"

@export var target: RigidBody3D
@export var speed_label: Label
var tuning: Tuning = preload("res://scenes/camera_tuning.tres")
var mode := Mode.CHASE

var _dir := Vector3.FORWARD
var _ground_pos := Vector3.ZERO  # chase: smoothed position, height kept apart
var _y := 0.0                    # chase: smoothed target height
var _snap := true
var _orbit := Vector2(2.4, 0.35)  # yaw, pitch
var _orbit_distance := 0.0
var _ray := PhysicsRayQueryParameters3D.new()
var _label: Label
var _label_until := 0
var _graphics: GraphicsQuality
var zoom := 1.0            ## chase zoom wanted (1 = default)
var _zoom := 1.0           # smoothed
var _zoom_save_at := -1    # ms: save the zoom once it has been still a moment


func _ready() -> void:
	top_level = true
	fov = tuning.fov
	_orbit_distance = tuning.orbit_distance
	_ray.collision_mask = 1  # world only; trucks are on layer 2
	if DisplayServer.get_name() == "headless":
		set_physics_process(false)  # nothing to see: zero cost in headless runs
		set_process(false)
		return
	var cfg := ConfigFile.new()
	if cfg.load(ZOOM_FILE) == OK:
		zoom = clampf(float(cfg.get_value("chase", "zoom", 1.0)), ZOOM_MIN, ZOOM_MAX)
	_zoom = zoom
	if target == null or not target.player_controlled:
		return
	var layer := CanvasLayer.new()
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 22)
	_label.add_theme_constant_override("outline_size", 6)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	layer.add_child(_label)
	add_child(layer)
	_graphics = GraphicsQuality.new()
	_graphics.world = get_parent()
	add_child(_graphics)
	var audio := TruckAudio.new()
	audio.truck = target
	add_child(audio)
	if audio.tuning.use_procedural_engine:  # old live engine; tires, wind, thud stay new
		var old := TruckSound.new()
		old.truck = target
		old.tuning = old.tuning.duplicate()
		for part in ["tires", "wind", "thud"]:
			old.tuning.set(part, 0.0)
		add_child(old)
	_show("%s   (C: camera   G: graphics   V: slow motion   M: mute   F4: sound info)" % MODE_NAMES[mode], 6.0)


func _exit_tree() -> void:
	if _label != null:
		Engine.time_scale = 1.0


func _physics_process(delta: float) -> void:
	if target == null:
		return
	var xf := target.global_transform
	var p := xf.origin
	var f := xf.basis.z
	f.y = 0.0
	if f.length() > 0.2:  # keep last heading while flipped
		_dir = f.normalized()
	var eye := p
	var aim := p
	match mode:
		Mode.CHASE:
			_zoom = lerpf(_zoom, zoom, 1.0 - exp(-ZOOM_SMOOTHING * delta))
			var back := p - _dir * tuning.chase_distance * CHASE_SCALE * _zoom
			if _snap:
				_ground_pos = back
				_y = p.y
			_ground_pos = _ground_pos.lerp(back, 1.0 - exp(-tuning.follow_smoothing * delta))
			_y = lerpf(_y, p.y, 1.0 - exp(-tuning.vertical_smoothing * delta))
			_y = clampf(_y, p.y - tuning.max_vertical_lag, p.y + tuning.max_vertical_lag)
			eye = Vector3(_ground_pos.x, _y + tuning.chase_height * CHASE_SCALE * _zoom, _ground_pos.z)
			var v := target.linear_velocity
			aim = Vector3(p.x + v.x * tuning.look_ahead, _y + tuning.look_height, p.z + v.z * tuning.look_ahead)
		Mode.WHEEL:
			eye = xf * tuning.wheel_pos
			aim = xf * tuning.wheel_look
		Mode.QUARTER:
			eye = xf * tuning.quarter_pos
			aim = xf * tuning.quarter_look
		Mode.SIDE:
			var left := Vector3.UP.cross(_dir)
			aim = p + Vector3.UP * tuning.side_height
			eye = aim + left * tuning.side_distance
		Mode.ORBIT:
			aim = p + Vector3.UP * tuning.side_height
			eye = aim + Basis.from_euler(Vector3(-_orbit.y, _orbit.x, 0.0)) * Vector3(0, 0, _orbit_distance)
	_snap = false
	global_position = _clear(p + Vector3.UP, eye)
	look_at(aim)
	if speed_label:
		speed_label.text = "%d km/h" % roundi(target.linear_velocity.length() * 3.6)


## Keep the camera out of the ground and in front of walls.
func _clear(focus: Vector3, eye: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	var margin := tuning.ground_clearance
	# Ground between the truck's height and the eye (not roofs or overhangs above both).
	_ray.from = Vector3(eye.x, maxf(eye.y, focus.y), eye.z)
	_ray.to = eye + Vector3.DOWN * margin
	var hit := space.intersect_ray(_ray)
	if not hit.is_empty():
		eye.y = maxf(eye.y, hit.position.y + margin)
	# Line of sight to the truck: pull in front of whatever is in the way.
	_ray.from = focus
	_ray.to = eye
	hit = space.intersect_ray(_ray)
	if not hit.is_empty():
		eye = (hit.position as Vector3).move_toward(focus, margin)
		if eye.distance_to(focus) < 4.5:  # that close is inside the truck: look from above
			eye = focus + Vector3.UP * 4.0
	return eye


func set_mode(m: int) -> void:
	mode = m as Mode
	_snap = true
	_show(MODE_NAMES[mode], tuning.label_seconds)


func _show(text: String, seconds: float) -> void:
	if _label == null:
		return
	_label.text = text
	_label.position = Vector2(16, get_viewport().get_visible_rect().size.y - 44)
	_label.show()
	_label_until = Time.get_ticks_msec() + int(seconds * 1000)  # real time, not slowed


func _process(_delta: float) -> void:
	if _label != null and Time.get_ticks_msec() > _label_until:
		_label.hide()
	if _zoom_save_at > 0 and Time.get_ticks_msec() > _zoom_save_at:
		_zoom_save_at = -1
		var cfg := ConfigFile.new()
		cfg.load(ZOOM_FILE)
		cfg.set_value("chase", "zoom", zoom)
		cfg.save(ZOOM_FILE)


## Chase zoom: factor > 1 moves the camera out. 0 resets.
func set_zoom(z: float) -> void:
	zoom = clampf(z, ZOOM_MIN, ZOOM_MAX)
	_zoom_save_at = Time.get_ticks_msec() + 1000
	_show("Zoom %d %%" % roundi(100.0 / zoom), tuning.label_seconds)


func _chase_zoom(event: InputEvent) -> bool:
	if mode != Mode.CHASE:
		return false
	if event is InputEventMagnifyGesture:  # trackpad pinch: spread fingers to zoom in
		set_zoom(zoom / event.factor)
	elif event is InputEventPanGesture:  # trackpad two-finger scroll
		set_zoom(zoom * pow(ZOOM_STEP, event.delta.y))
	elif event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		set_zoom(zoom / ZOOM_STEP if event.button_index == MOUSE_BUTTON_WHEEL_UP else zoom * ZOOM_STEP)
	elif event is InputEventKey and event.pressed and event.physical_keycode in [KEY_EQUAL, KEY_KP_ADD]:
		set_zoom(zoom / ZOOM_STEP)
	elif event is InputEventKey and event.pressed and event.physical_keycode in [KEY_MINUS, KEY_KP_SUBTRACT]:
		set_zoom(zoom * ZOOM_STEP)
	elif event is InputEventKey and event.pressed and not event.echo and event.physical_keycode in [KEY_0, KEY_KP_0]:
		set_zoom(1.0)
	else:
		return false
	return true


func _unhandled_input(event: InputEvent) -> void:
	if DisplayServer.get_name() == "headless" or _chase_zoom(event):  # zoom: also when the AI drives (watch.py)
		return
	if _label == null:  # headless or AI driven: no other controls, never touches time_scale
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_C:
				set_mode((mode + 1) % Mode.size())
			KEY_G:
				_show(_graphics.cycle(), tuning.label_seconds)
			KEY_V:
				Engine.time_scale = 1.0 if Engine.time_scale < 1.0 else tuning.slow_motion
				_show("Slow motion %.1fx" % Engine.time_scale if Engine.time_scale < 1.0 else "Full speed", tuning.label_seconds)
	elif mode == Mode.ORBIT and event is InputEventPanGesture:  # Mac trackpad two-finger scroll
		_orbit_distance = clampf(_orbit_distance * pow(tuning.orbit_zoom_step, event.delta.y), tuning.orbit_min, tuning.orbit_max)
	elif mode == Mode.ORBIT and event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
		_orbit.x -= event.relative.x * tuning.orbit_mouse_speed
		_orbit.y = clampf(_orbit.y + event.relative.y * tuning.orbit_mouse_speed, -0.05, 1.4)
	elif mode == Mode.ORBIT and event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_orbit_distance = maxf(_orbit_distance / tuning.orbit_zoom_step, tuning.orbit_min)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_orbit_distance = minf(_orbit_distance * tuning.orbit_zoom_step, tuning.orbit_max)
