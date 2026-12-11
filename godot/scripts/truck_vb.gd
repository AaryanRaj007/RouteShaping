## OLD VehicleBody3D truck, kept only for before/after comparison (tests/regression_test.gd, tests/bench.gd).
## Monster truck on VehicleBody3D. Driven by throttle/steer/brake_input,
## which come from the keyboard when player_controlled, else from the AI.
extends VehicleBody3D

const TruckTuning = preload("res://scripts/truck_vb_tuning.gd")
const GRAVITY := 9.8
# VehicleWheel3D node -> GLB nodes that should move with it.
const WHEEL_PARTS := {
	"WheelFL": ["wheel_FL", "bone_steering_L"],
	"WheelFR": ["wheel_FR", "bone_steering_R"],
	"WheelBL": ["wheel_BL"],
	"WheelBR": ["wheel_BR"],
}

@export var tuning: TruckTuning
@export var player_controlled := true

var throttle := 0.0     ## -1..1 (negative = brake, then reverse)
var steer := 0.0        ## -1..1 (positive = left)
var brake_input := 0.0  ## 0..1

@onready var wheels: Array[VehicleWheel3D] = [$WheelFL, $WheelFR, $WheelBL, $WheelBR]
var _wheel_center_y := 0.0
var _spawn: Transform3D
var _pending_reset = null


func _ready() -> void:
	_spawn = global_transform
	_attach_wheel_meshes()
	apply_tuning()


## Move the GLB's wheel meshes under the VehicleWheel3D nodes so they spin,
## steer and follow the suspension. Wheel x/z come from the model itself.
func _attach_wheel_meshes() -> void:
	for w in wheels:
		var names: Array = WHEEL_PARTS[w.name]
		var wheel_src: Node3D = $Model.find_child(names[0], true, false)
		var center := to_local(wheel_src.global_position)
		w.position = center
		_wheel_center_y = center.y
		for n in names:
			var part: Node3D = $Model.find_child(n, true, false)
			var rel := Transform3D(global_basis.inverse() * part.global_basis, to_local(part.global_position) - center)
			part.reparent(w, false)
			part.transform = rel


func apply_tuning() -> void:
	var t := tuning
	mass = t.mass
	center_of_mass_mode = CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, t.center_of_mass_up, t.center_of_mass_forward)
	# Raise hardpoints so the wheels settle where the model has them.
	var hardpoint_y := _wheel_center_y + t.suspension_rest_length - GRAVITY / (4.0 * t.suspension_stiffness)
	for w in wheels:
		var front := w.name.begins_with("WheelF")
		w.position.y = hardpoint_y
		# VehicleWheel3D reads its hardpoint only on entering the tree.
		remove_child(w)
		add_child(w)
		w.use_as_steering = front
		w.use_as_traction = t.four_wheel_drive or not front
		w.wheel_radius = t.wheel_radius
		w.wheel_rest_length = t.suspension_rest_length
		w.suspension_travel = t.suspension_travel
		w.suspension_stiffness = t.suspension_stiffness
		w.suspension_max_force = t.suspension_max_force
		w.damping_compression = t.damping_compression
		w.damping_relaxation = t.damping_relaxation
		w.wheel_friction_slip = t.tire_grip
		w.wheel_roll_influence = t.roll_influence


func forward_speed() -> float:
	return linear_velocity.dot(global_basis.z)


func _physics_process(delta: float) -> void:
	if player_controlled:
		throttle = _key(KEY_W, KEY_UP) - _key(KEY_S, KEY_DOWN)
		steer = _key(KEY_A, KEY_LEFT) - _key(KEY_D, KEY_RIGHT)
		brake_input = _key(KEY_SPACE, KEY_SPACE)

	var t := tuning
	var fwd := forward_speed()
	var drive := 0.0
	var brk := brake_input * t.brake_force
	if throttle > 0.0:
		if fwd < -1.0:
			brk = maxf(brk, throttle * t.brake_force)
		elif fwd < t.max_speed:
			drive = throttle * t.engine_force_per_wheel
	elif throttle < 0.0:
		if fwd > 1.0:
			brk = maxf(brk, -throttle * t.brake_force)
		elif fwd > -t.max_reverse_speed:
			drive = throttle * t.reverse_force_per_wheel
	engine_force = drive
	brake = brk

	var speed_frac := clampf(absf(fwd) / t.max_speed, 0.0, 1.0)
	var limit := deg_to_rad(t.max_steer_deg) * lerpf(1.0, t.high_speed_steer_factor, speed_frac)
	steering = move_toward(steering, clampf(steer, -1.0, 1.0) * limit, t.steer_speed * delta)


func _key(a: Key, b: Key) -> float:
	return 1.0 if Input.is_physical_key_pressed(a) or Input.is_physical_key_pressed(b) else 0.0


func _unhandled_input(event: InputEvent) -> void:
	if not player_controlled or not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.physical_keycode == KEY_R:  # flip upright where you are
		var f := global_basis.z
		reset_to(Transform3D(Basis(Vector3.UP, atan2(f.x, f.z)), global_position + Vector3.UP * 2.0))
	elif event.physical_keycode == KEY_BACKSPACE:  # back to start
		reset_to(_spawn)


## Teleport safely (applied inside the physics step).
func reset_to(xf: Transform3D) -> void:
	_pending_reset = xf


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _pending_reset != null:
		state.transform = _pending_reset
		state.linear_velocity = Vector3.ZERO
		state.angular_velocity = Vector3.ZERO
		_pending_reset = null
