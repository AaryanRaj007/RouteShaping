## Monster truck on a RigidBody3D with its own wheel simulation:
## swept-cylinder (or ray) suspension with bump stops and anti-roll bars,
## slip-based tires with a friction circle and per-surface grip,
## engine torque curve + automatic gearbox + front/center/rear differentials,
## and 4-wheel steering.
## Driven by throttle / steer / brake_input: the keyboard when
## player_controlled, otherwise whoever sets them (the AI controller).
## All handling values live in tuning (scenes/truck_tuning.tres).
extends RigidBody3D

## Backspace was pressed (the lap manager throws the run away).
signal reset_to_start

const Tuning = preload("res://scripts/truck_tuning.gd")
const DebugOverlay = preload("res://scripts/debug_overlay.gd")
const ModelFix = preload("res://scripts/truck_model.gd")  # removes the dark light-beam cards (visual only)
const PhysicsSelect = preload("res://scripts/physics_select.gd")

const WHEEL_NODES := ["WheelFL", "WheelFR", "WheelBL", "WheelBR"]
const MODEL_WHEELS := ["wheel_FL", "wheel_FR", "wheel_BL", "wheel_BR"]
const MODEL_KNUCKLES := ["bone_steering_L", "bone_steering_R", "", ""]
const SURFACE_NAMES := ["dirt", "grass", "rock", "mud"]
const RPM_PER_RAD_S := 60.0 / TAU
const CYLINDER_BASIS := Basis(Vector3(0, 0, 1), PI / 2)  # cylinder axis (Y) -> wheel axle (X)
const BEARING_TORQUE := 30.0  # Nm, keeps airborne wheels from spinning forever
const AIR_DENSITY := 1.2
const CAST_HEADROOM := 0.5  # casts start this far above the top of travel: Jolt ignores hits that start inside geometry
const CAST_LOOKAHEAD := 0.6  # casts reach this far past full droop, so airborne wheels see the ground coming
const MIN_SHIFT_GAP := 0.6  # s between gear changes
const LUG_REFERENCE := 0.07  # lug depth the tread_bite values are quoted at, m
const DEMAND_RISE := 0.3  # s, how fast the gearbox believes the throttle opened
const DEMAND_FALL := 1.0  # s, and closed
const GAS_EXPONENT := 1.3  # nitrogen, between isothermal (1.0) and adiabatic (1.4)

@export var tuning: Tuning
@export var player_controlled := true

# Driver inputs.
var throttle := 0.0     ## -1..1. Negative brakes, then reverses once stopped.
var steer := 0.0        ## -1..1, positive = left
var brake_input := 0.0  ## 0..1

# Read-only state, for the HUD, debug overlay and AI observations. Index 0..3 = FL, FR, BL, BR.
var engine_rpm := 0.0
var gear := 1  ## -1 = reverse, 1..n forward
var wheel_contact := PackedByteArray([0, 0, 0, 0])
var wheel_compression := PackedFloat64Array([0, 0, 0, 0])  ## m above ride height (+ = compressed)
var wheel_load := PackedFloat64Array([0, 0, 0, 0])         ## N
var wheel_slip_ratio := PackedFloat64Array([0, 0, 0, 0])
var wheel_slip_angle := PackedFloat64Array([0, 0, 0, 0])   ## rad
var wheel_omega := PackedFloat64Array([0, 0, 0, 0])        ## rad/s
var wheel_steer := PackedFloat64Array([0, 0, 0, 0])        ## rad
var wheel_surface := PackedInt32Array([0, 0, 0, 0])
var wheel_bite_long := PackedFloat64Array([0, 0, 0, 0])    ## grip added by the tread, fraction
var wheel_bite_lat := PackedFloat64Array([0, 0, 0, 0])
var wheel_grip_used := PackedFloat64Array([0, 0, 0, 0])    ## tire force / what the tire could give, 0..1
var wheel_fx := PackedFloat64Array([0, 0, 0, 0])  ## last tire force along the wheel, N (telemetry only)
var wheel_fy := PackedFloat64Array([0, 0, 0, 0])  ## and across it, N
var surface_override := -1  ## tests only: treat all ground as this surface

## When true, profile_usec accumulates microseconds per part:
## ground casts, suspension, drivetrain, tires + diffs + drag, visuals.
var profile := false
var profile_usec := PackedInt64Array([0, 0, 0, 0, 0])

var _design := PackedVector3Array()  # wheel centers at ride height, body space
var _wheel_nodes: Array[Node3D] = []
var _spin_nodes: Array[Node3D] = []
var _axles: Array[Node3D] = []  # front, rear (visual only)
var _casts: Array[Node3D] = []
var _ground_travel := PackedFloat64Array([0, 0, 0, 0])  # top of travel to ground, m (INF = nothing below)
var _vert_vel := PackedFloat64Array([0, 0, 0, 0])
var _cast_base := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
var _stops: Array[CollisionShape3D] = []
var _spin_angle := PackedFloat64Array([0, 0, 0, 0])
var _drive_torque := PackedFloat64Array([0, 0, 0, 0])
var _normal := PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
var _contact_point := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
var _contact_vel := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
var _collider_id := PackedInt64Array([0, 0, 0, 0])
var _on_terrain := PackedByteArray([0, 0, 0, 0])
var _anchored := PackedByteArray([0, 0, 0, 0])  # tire stuck to a spot (low-speed hold)
var _anchor := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
var _preload := PackedFloat64Array([0, 0, 0, 0])
var _brake_torque := PackedFloat64Array([0, 0, 0, 0])
var _grip := PackedFloat64Array([0, 0, 0, 0])
var _rolling := PackedFloat64Array([0, 0, 0, 0])
# Tread tables, index = wheel * 4 + surface.
var _bite_long := PackedFloat64Array()
var _bite_lat := PackedFloat64Array()
var _tread_rolling := PackedFloat64Array()
var _slip_scale := PackedFloat64Array()  # peak-slip multiplier
var _pac_b := 0.0
var _pac_c := 0.0
var _steer_front := 0.0
var _steer_rear := 0.0
var _shift_timer := 0.0
var _demand := 0.0  # recent throttle, 0..1: picks the shift points
var _visual := true
var _overlay: CanvasLayer
var _spawn: Transform3D
var _pending_reset = null
var _pending_motion := [Vector3.ZERO, Vector3.ZERO, 1]  # with _pending_reset: velocity, spin, gear
# pro_v1 (tuning.physics_version; every part behind its own switch, all off = classic).
var _pro_susp := false  # progressive spring or tire squish: suspension in _pro_suspension()
var _pro_spin := false  # wheel reaction or gyro torque on the chassis
var tire_squish := PackedFloat64Array([0, 0, 0, 0])  ## m past the static squish (pro tire squish)
var _shock_c := PackedFloat64Array([0, 0, 0, 0])  # shock compression (pro): geometric minus tire squish
var _omega_prev := PackedFloat64Array([0, 0, 0, 0])
var _axis_prev := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
var _axis_valid := false
var _axle_roll := PackedFloat64Array([0, 0])  # front, rear (pro solid axle)
var _fk := 0.0  # slope of the last _shock_force, N/m
var _fd := 0.0  # and per m/s
var spin_torque := Vector3.ZERO  ## pro: last wheel reaction + gyro torque on the chassis, Nm (tests)


func _ready() -> void:
	_visual = DisplayServer.get_name() != "headless"
	_spawn = global_transform
	can_sleep = false
	var model: Node3D = $Model
	for i in 4:
		var src: Node3D = model.find_child(MODEL_WHEELS[i], true, false)
		_design.append(to_local(src.global_position))
		var wheel: Node3D = get_node(WHEEL_NODES[i])
		var spin := Node3D.new()
		wheel.add_child(spin)
		_wheel_nodes.append(wheel)
		_spin_nodes.append(spin)
		if _visual:
			_move_under(src, spin, _design[i])
			if MODEL_KNUCKLES[i] != "":
				_move_under(model.find_child(MODEL_KNUCKLES[i], true, false), wheel, _design[i])
	if _visual:
		ModelFix.strip_light_beams(model)
		_split_axles(model)
	else:
		model.queue_free()  # nothing to see in headless training
	tuning = PhysicsSelect.tuning_for(tuning)  # classic or pro_v1 (--physics=)
	apply_tuning()


## Re-read every value from tuning. Call after changing tuning at runtime.
func apply_tuning() -> void:
	var t := tuning
	assert(t.torque_curve != null, "truck_tuning.tres needs a torque_curve")
	var g := t.gravity
	gravity_scale = g / float(ProjectSettings.get_setting("physics/3d/default_gravity"))
	mass = t.mass
	inertia = t.inertia
	continuous_cd = t.continuous_collision
	# Godot's default damping (0.1 /s) bleeds speed in mid-air and acts as a free brake.
	# Drag and rolling resistance are modelled below, so damping is zero.
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0
	var ground_y := _design[0].y - t.wheel_radius
	center_of_mass_mode = CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, ground_y + t.center_of_mass_height, t.center_of_mass_forward)
	# Static load per wheel, so the truck rests exactly at ride height.
	var front_frac := (t.center_of_mass_forward - _design[2].z) / (_design[0].z - _design[2].z)
	for i in 4:
		_preload[i] = t.mass * g * (front_frac if i < 2 else 1.0 - front_frac) * 0.5
		_brake_torque[i] = t.brake_torque_front if i < 2 else t.brake_torque_rear
	_grip = PackedFloat64Array([t.grip_dirt, t.grip_grass, t.grip_rock, t.grip_mud])
	for s in 4:
		_grip[s] *= t.grip_scale
	_rolling = PackedFloat64Array([t.rolling_dirt, t.rolling_grass, t.rolling_rock, t.rolling_mud])
	var soft := [t.softness_dirt, t.softness_grass, t.softness_rock, t.softness_mud]
	for table in [_bite_long, _bite_lat, _tread_rolling, _slip_scale]:
		table.resize(16)
	for i in 4:
		var front := i < 2
		var lug: float = (t.lug_depth_front if front else t.lug_depth_rear) / LUG_REFERENCE
		for s in 4:
			var k := i * 4 + s
			var depth: float = lug * soft[s]
			_bite_long[k] = (t.tread_bite_long_front if front else t.tread_bite_long_rear) * depth
			_bite_lat[k] = (t.tread_bite_lat_front if front else t.tread_bite_lat_rear) * depth
			var softer := clampf((soft[s] - t.softness_dirt) / maxf(1.0 - t.softness_dirt, 0.01), 0.0, 1.0)
			_slip_scale[k] = 1.0 + t.tread_soft_slip * softer * minf(lug, 1.0)
			_tread_rolling[k] = _rolling[s] + (t.tread_mud_rolling * lug if s == 3 else 0.0)
	# Simplified Pacejka sin(C * atan(B * s)), peak at s = 1, falls to slide_grip_ratio.
	_pac_c = 2.0 - 2.0 * asin(clampf(t.slide_grip_ratio, 0.05, 0.99)) / PI
	_pac_b = tan(PI / (2.0 * _pac_c))
	_pro_susp = t.pro_progressive_spring or t.pro_tire_squish
	_pro_spin = t.pro_wheel_reaction or t.pro_wheel_gyro
	_axis_valid = false
	tire_squish.fill(0.0)
	_axle_roll.fill(0.0)
	_build_wheel_casts()


func _build_wheel_casts() -> void:
	var t := tuning
	for n in _casts:
		n.free()
	for n in _stops:
		n.free()
	_casts.clear()
	_stops.clear()
	var travel := t.max_compression + t.max_droop
	for i in 4:
		var top := _design[i] + Vector3(0, t.max_compression, 0)
		var cast: Node3D
		if t.wheel_cast == Tuning.WheelCast.CYLINDER:
			var sc := ShapeCast3D.new()
			var cyl := CylinderShape3D.new()
			cyl.radius = t.wheel_radius
			cyl.height = t.wheel_width
			sc.shape = cyl
			sc.max_results = 1
			sc.margin = 0.0
			sc.enabled = false
			sc.collision_mask = 1
			cast = sc
		else:
			var rc := RayCast3D.new()
			rc.target_position = Vector3(0, -(CAST_HEADROOM + travel + CAST_LOOKAHEAD + t.wheel_radius), 0)
			rc.enabled = false
			rc.collision_mask = 1
			cast = rc
		_cast_base[i] = top + Vector3(0, CAST_HEADROOM, 0)
		cast.position = _cast_base[i]
		add_child(cast)
		_casts.append(cast)
		# Rigid wheel stop at the top of travel: the hard limit once the bump stop is used up.
		var stop := CollisionShape3D.new()
		var stop_shape := CylinderShape3D.new()
		stop_shape.radius = t.wheel_radius
		stop_shape.height = t.wheel_width
		stop.shape = stop_shape
		if t.pro_tire_squish:  # the tire can squish this far more before the rim (pro)
			stop.transform = Transform3D(CYLINDER_BASIS, top + Vector3(0, 0.02 + t.tire_max_deflection, 0))
		else:
			stop.transform = Transform3D(CYLINDER_BASIS, top + Vector3(0, 0.02, 0))
		add_child(stop)
		_stops.append(stop)


func forward_speed() -> float:
	return linear_velocity.dot(global_basis.z)


func is_shifting() -> bool:
	return _shift_timer > 0.0


func _physics_process(dt: float) -> void:
	if player_controlled:
		throttle = _key(KEY_W, KEY_UP) - _key(KEY_S, KEY_DOWN)
		steer = _key(KEY_A, KEY_LEFT) - _key(KEY_D, KEY_RIGHT)
		brake_input = _key(KEY_SPACE, KEY_SPACE)
	var t := tuning
	var xf := global_transform
	var b := xf.basis
	var up := b.y
	var fwd_speed := linear_velocity.dot(b.z)
	var com := xf * center_of_mass
	var r := t.wheel_radius
	var clock := Time.get_ticks_usec() if profile else 0

	# --- Steering (4-wheel: rears counter-steer at low speed).
	var rate := deg_to_rad(t.steer_rate_deg) * dt
	var speed_frac := clampf(absf(fwd_speed) / t.steer_reference_speed, 0.0, 1.0)
	_steer_front = move_toward(_steer_front, steer * deg_to_rad(t.max_steer_front_deg) * lerpf(1.0, t.high_speed_steer_factor, speed_frac), rate)
	_steer_rear = move_toward(_steer_rear, -steer * deg_to_rad(t.max_steer_rear_deg) * clampf(1.0 - absf(fwd_speed) / t.rear_steer_fade_speed, 0.0, 1.0), rate)

	# --- Find the ground under each wheel.
	var travel_len := t.max_compression + t.max_droop
	var cylinder := t.wheel_cast == Tuning.WheelCast.CYLINDER
	var b_inv := b.transposed()
	for i in 4:
		var st := _steer_front if i < 2 else _steer_rear
		wheel_steer[i] = st
		# Cast from where the wheel will be after this step (horizontal motion only),
		# so a fast wheel sees a steep bump face before it moves into it.
		var vw := linear_velocity + angular_velocity.cross(xf * _cast_base[i] - com)
		_vert_vel[i] = vw.dot(up)
		_casts[i].position = _cast_base[i] + b_inv * ((vw - up * _vert_vel[i]) * dt)
		var ground := INF
		var travel := travel_len
		var hit := false
		var n := up
		var collider: Object = null
		var point := Vector3.ZERO
		if cylinder:
			var sc := _casts[i] as ShapeCast3D
			if t.pro_solid_axle:  # the tire leans with its axle (pro)
				sc.basis = Basis(Vector3(0, 0, 1), _axle_roll[i >> 1]) * Basis(Vector3.UP, st) * CYLINDER_BASIS
			else:
				sc.basis = Basis(Vector3.UP, st) * CYLINDER_BASIS
			var cast_len := CAST_HEADROOM + travel_len + CAST_LOOKAHEAD
			sc.target_position = sc.basis.inverse() * Vector3(0, -cast_len, 0)
			sc.force_shapecast_update()
			if sc.is_colliding():
				if t.pro_tire_squish:  # the tire may squish past the top of shock travel (pro)
					ground = maxf(sc.get_closest_collision_safe_fraction() * cast_len - CAST_HEADROOM, -0.02 - t.tire_max_deflection)
				else:
					ground = maxf(sc.get_closest_collision_safe_fraction() * cast_len - CAST_HEADROOM, 0.0)
				if ground <= travel_len:
					hit = true
					travel = ground
					n = sc.get_collision_normal(0)
					point = sc.get_collision_point(0)
					collider = sc.get_collider(0)
		else:
			var rc := _casts[i] as RayCast3D
			rc.force_raycast_update()
			if rc.is_colliding():
				ground = maxf((rc.global_position - rc.get_collision_point()).dot(up) - r - CAST_HEADROOM, 0.0)
				if ground <= travel_len:
					hit = true
					travel = ground
					n = rc.get_collision_normal()
					point = rc.get_collision_point()
					collider = rc.get_collider()
		wheel_contact[i] = int(hit)
		_ground_travel[i] = ground
		wheel_compression[i] = t.max_compression - travel
		_normal[i] = n
		# Surface: bodies carry it as "surface" metadata; Terrain3D has it per texture pixel.
		if hit:
			if collider.get_instance_id() != _collider_id[i]:
				_collider_id[i] = collider.get_instance_id()
				_on_terrain[i] = int(collider.get_class() == "Terrain3D")
				wheel_surface[i] = clampi(collider.get_meta("surface", 0), 0, 3)
			if _on_terrain[i]:
				var tex: Vector3 = collider.data.get_texture_id(point)  # base, overlay, blend
				if not is_nan(tex.x):
					wheel_surface[i] = clampi(int(tex.y if tex.z > 0.5 else tex.x), 0, 3)
		if hit and surface_override >= 0:
			wheel_surface[i] = surface_override
	if profile:
		clock = _lap(0, clock)

	# --- Suspension: spring, bump/rebound damping, bump stop, anti-roll bars.
	if _pro_susp:
		_pro_suspension(dt, xf, com, up, r)
	else:
		var gas_l := maxf(t.gas_column, t.max_compression + 0.05)
		for i in 4:
			if not wheel_contact[i]:
				wheel_load[i] = 0.0
				continue
			var c := wheel_compression[i]
			var n := _normal[i]
			var p := xf * (_design[i] + Vector3(0, c, 0)) - n * r
			var v := linear_velocity + angular_velocity.cross(p - com)
			_contact_point[i] = p
			_contact_vel[i] = v
			var compress_rate := -v.dot(n) / maxf(n.dot(up), 0.3)
			# Coil at spring_rate plus the nonlinear part of a gas spring (zero force and
			# zero rate at ride height, so the feel there is unchanged).
			var f := _preload[i] + t.spring_rate * c
			f += t.gas_force * (pow(gas_l / (gas_l - c), GAS_EXPONENT) - 1.0 - GAS_EXPONENT * c / gas_l)
			if c < -t.helper_droop:  # main coil slack: only the soft helper spring pushes
				f += (t.helper_rate - t.spring_rate) * (c + t.helper_droop)
			# Digressive damping: full rate up to the blow-off speed, then a softer slope.
			var bump := compress_rate > 0.0
			var spd := absf(compress_rate)
			var knee := t.bump_blowoff_speed if bump else t.rebound_blowoff_speed
			var low := t.bump_damping if bump else t.rebound_damping
			var fd := low * spd if spd < knee else low * knee + (t.bump_damping_high if bump else t.rebound_damping_high) * (spd - knee)
			f += fd if bump else -fd
			var into_stop := c - (t.max_compression - t.bump_stop_length)
			if into_stop > 0.0:  # hydraulic bump stop: spring plus depth-scaled damping
				var x := into_stop / t.bump_stop_length
				f += t.bump_stop_force * x * x + (t.bump_stop_damping * x * compress_rate if bump else 0.0)
			f += (t.anti_roll_front if i < 2 else t.anti_roll_rear) * (c - wheel_compression[i ^ 1])
			wheel_load[i] = maxf(f, 0.0)
	if tuning.pro_solid_axle and not _pro_susp:  # pro solid axle on the classic suspension
		for k in 2:
			_axle_roll[k] = asin(clampf((wheel_compression[k * 2] - wheel_compression[k * 2 + 1]) / (_design[k * 2].x - _design[k * 2 + 1].x), -1.0, 1.0))
	if profile:
		clock = _lap(1, clock)

	# --- Engine, automatic gearbox, torque split.
	var drive := 0.0
	var braking := brake_input
	if throttle > 0.0:
		if gear < 0 and fwd_speed < -1.0:
			braking = maxf(braking, throttle)
		else:
			gear = maxi(gear, 1)
			drive = throttle
	elif throttle < 0.0:
		if gear > 0 and fwd_speed > 1.0:
			braking = maxf(braking, -throttle)
		else:
			gear = -1
			drive = -throttle
	var share := t.front_torque_share
	# On a slope the center diff locks: both axles turn together, so each takes torque
	# in proportion to the weight on it.
	var locked := t.center_lock_slope_deg < 90.0 and up.y < cos(deg_to_rad(t.center_lock_slope_deg))
	if locked:
		var total_load := wheel_load[0] + wheel_load[1] + wheel_load[2] + wheel_load[3]
		if total_load > 0.0:
			share = (wheel_load[0] + wheel_load[1]) / total_load
	var shaft := share * 0.5 * (wheel_omega[0] + wheel_omega[1]) + (1.0 - share) * 0.5 * (wheel_omega[2] + wheel_omega[3])
	# Shift on ground speed, not wheel speed, so wheelspin doesn't make it hunt.
	_shift_timer = maxf(_shift_timer - dt, -1.0)
	# Automatic: light throttle shifts early and quietly, full throttle holds each gear.
	_demand += (drive - _demand) * minf(dt / (DEMAND_RISE if drive > _demand else DEMAND_FALL), 1.0)
	var up_rpm := lerpf(t.shift_up_light_rpm, t.shift_up_rpm, _demand)
	var down_rpm := lerpf(t.shift_down_light_rpm, t.shift_down_rpm, _demand)
	if gear > 0 and _shift_timer < t.shift_time - MIN_SHIFT_GAP:
		var road_rpm := fwd_speed / r * _ratio() * RPM_PER_RAD_S
		if road_rpm > up_rpm and gear < t.gear_ratios.size():
			gear += 1
			_shift_timer = t.shift_time
		elif road_rpm < down_rpm and gear > 1:
			gear -= 1
			_shift_timer = t.shift_time
	var ratio := _ratio()
	var coupled_rpm := shaft * ratio * RPM_PER_RAD_S
	# Torque converter: the engine can rev up to stall_rpm while the wheels are slower.
	engine_rpm = clampf(maxf(coupled_rpm, lerpf(t.idle_rpm, t.stall_rpm, drive)), t.idle_rpm, t.redline_rpm)
	var engine_torque := 0.0
	if drive > 0.0 and coupled_rpm < t.redline_rpm:
		engine_torque = t.torque_curve.sample_baked(engine_rpm) * drive
	elif drive == 0.0 and coupled_rpm > t.idle_rpm:
		engine_torque = -t.engine_brake_torque * coupled_rpm / t.redline_rpm
	if _shift_timer > 0.0:
		engine_torque = 0.0
	var total := engine_torque * ratio * t.drivetrain_efficiency
	_drive_torque[0] = total * share * 0.5
	_drive_torque[1] = _drive_torque[0]
	_drive_torque[2] = total * (1.0 - share) * 0.5
	_drive_torque[3] = _drive_torque[2]
	if profile:
		clock = _lap(2, clock)

	# --- Tires: combined slip with a friction circle, then wheel spin.
	var wheel_i := t.wheel_inertia
	var peak_angle := deg_to_rad(t.peak_slip_angle_deg)
	var long_limit := 1.0 / (dt * (r * r / wheel_i + 4.0 / t.mass))  # force that zeroes slip in one step, per m/s
	var lat_limit := 0.25 * t.mass / dt
	var traction := t.traction_control and drive > 0.0
	var holding := t.hold_stiffness > 0.0 and drive == 0.0 and linear_velocity.length_squared() < t.hold_speed * t.hold_speed \
			and angular_velocity.length_squared() < 0.25
	for i in 4:
		var w := wheel_omega[i] + _drive_torque[i] * dt / wheel_i
		if traction and not wheel_contact[i]:  # a wheel in the air may not race ahead of the truck
			w = _traction_limit(w, wheel_omega[i], fwd_speed, t.tc_slip * t.peak_slip_ratio)
		var resist := BEARING_TORQUE + braking * _brake_torque[i]
		if wheel_contact[i]:
			var n := _normal[i]
			var v := _contact_vel[i]
			var load := wheel_load[i]
			var st := wheel_steer[i]
			var heading := b * Vector3(sin(st), 0.0, cos(st))
			var lon := (heading - n * n.dot(heading)).normalized()
			var lat := n.cross(lon)
			var v_lon := v.dot(lon)
			var v_lat := v.dot(lat)
			var k := i * 4 + wheel_surface[i]
			var grip := _grip[wheel_surface[i]] * load
			wheel_bite_long[i] = _bite_long[k]
			wheel_bite_lat[i] = _bite_lat[k]
			var held := false  # traction control holds this wheel at the slip limit
			if traction:
				var limit := t.tc_slip * t.peak_slip_ratio * _slip_scale[k]
				var allowed := _traction_limit(w, wheel_omega[i], v_lon, limit)
				held = allowed != w and signf(gear) * (wheel_omega[i] - _slip_speed(v_lon, limit)) <= 0.01
				w = allowed
			var ref_speed := maxf(absf(v_lon), t.low_speed_slip_speed)
			var slip_v := w * r - v_lon
			var sx := slip_v / ref_speed
			var alpha := atan(v_lat / ref_speed)
			wheel_slip_ratio[i] = sx
			wheel_slip_angle[i] = alpha
			sx /= t.peak_slip_ratio * _slip_scale[k]
			var sy := alpha / (peak_angle * _slip_scale[k])
			var s := sqrt(sx * sx + sy * sy)
			var force := n * load
			wheel_grip_used[i] = 0.0
			if holding:
				if not _anchored[i]:
					_anchored[i] = 1
					_anchor[i] = _contact_point[i]
				var off := _contact_point[i] - _anchor[i]
				var stick := -(off - n * n.dot(off)) * t.hold_stiffness - (v - n * n.dot(v)) * t.hold_damping
				var most := grip * (1.0 + _bite_long[k])
				if stick.length() > most:  # more than the tire has: it slides, the spot moves along
					stick *= most / stick.length()
					_anchor[i] = _contact_point[i] + stick / t.hold_stiffness
				force += stick
				wheel_grip_used[i] = stick.length() / maxf(most, 1.0)
				w = 0.0
			elif s > 1e-6:
				# One combined slip, with the tread making the friction circle an ellipse.
				var f := grip * sin(_pac_c * atan(_pac_b * s)) / s
				var fx := clampf(f * (1.0 + _bite_long[k]) * sx, -absf(slip_v) * long_limit, absf(slip_v) * long_limit)
				var fy := clampf(-f * (1.0 + _bite_lat[k]) * sy, -absf(v_lat) * lat_limit, absf(v_lat) * lat_limit)
				if held:
					# The wheel stays at the limit and the tire passes on the engine's push, up to its
					# grip. (The one-step clamp above would starve it: slip is tiny at low speed.)
					var push := maxf(absf(_drive_torque[i]) / r - _tread_rolling[k] * load, 0.0)
					fx = signf(gear) * minf(push, absf(f * (1.0 + _bite_long[k]) * sx))
				else:
					w -= fx * r * dt / wheel_i
				force += lon * fx + lat * fy
				wheel_fx[i] = fx
				wheel_fy[i] = fy
				wheel_grip_used[i] = Vector2(fx / (1.0 + _bite_long[k]), fy / (1.0 + _bite_lat[k])).length() / maxf(grip, 1.0)
			if not holding:
				_anchored[i] = 0
			apply_force(force, _contact_point[i] - xf.origin)
			if not held:
				resist += _tread_rolling[k] * load * r
		else:
			wheel_slip_ratio[i] = 0.0
			wheel_slip_angle[i] = 0.0
			wheel_bite_long[i] = 0.0
			wheel_bite_lat[i] = 0.0
			wheel_grip_used[i] = 0.0
			_anchored[i] = 0
			wheel_fx[i] = 0.0
			wheel_fy[i] = 0.0
		wheel_omega[i] = move_toward(w, 0.0, resist * dt / wheel_i)

	# --- Differentials: open / locked / limited-slip, as a capped equalizing impulse.
	_couple_axle(0, 1, _lock_torque(t.front_diff, total * share), wheel_i, dt)
	_couple_axle(2, 3, _lock_torque(t.rear_diff, total * (1.0 - share)), wheel_i, dt)
	var center_lock := INF if locked else _lock_torque(t.center_diff, total)
	if center_lock > 0.0:
		var dw := 0.5 * (wheel_omega[0] + wheel_omega[1] - wheel_omega[2] - wheel_omega[3])
		var j := clampf(dw * wheel_i, -center_lock * dt, center_lock * dt)  # 2I vs 2I
		for k in 4:
			wheel_omega[k] += (-j if k < 2 else j) / (2.0 * wheel_i)

	if _pro_spin:
		_wheel_spin_torque(b, wheel_i, dt)

	# --- Aerodynamic drag.
	apply_central_force(-linear_velocity * linear_velocity.length() * 0.5 * AIR_DENSITY * t.drag_area)
	if profile:
		clock = _lap(3, clock)

	_update_visuals(dt)
	if profile:
		_lap(4, clock)


## pro_v1 suspension per wheel: progressive coil, and the tire squish in series with the shock.
## With a massless hub the tire force equals the shock force (+ anti-roll); the squish x
## that makes them equal is found by Newton steps (both sides rise with x: one root).
func _pro_suspension(dt: float, xf: Transform3D, com: Vector3, up: Vector3, r: float) -> void:
	var t := tuning
	var before := _shock_c.duplicate()  # the other wheel's shock, for the anti-roll bar
	for i in 4:
		if not wheel_contact[i]:
			wheel_load[i] = 0.0
			tire_squish[i] = -_preload[i] / t.tire_stiffness if t.pro_tire_squish else 0.0  # unloaded
			_shock_c[i] = wheel_compression[i]
			continue
		var c := wheel_compression[i]  # as if the tire were rigid
		var n := _normal[i]
		var p := xf * (_design[i] + Vector3(0, c, 0)) - n * r
		var v := linear_velocity + angular_velocity.cross(p - com)
		_contact_point[i] = p
		_contact_vel[i] = v
		var rate := -v.dot(n) / maxf(n.dot(up), 0.3)
		var roll_k := t.anti_roll_front if i < 2 else t.anti_roll_rear
		var other: float = before[i ^ 1]
		var x := 0.0
		var x0 := tire_squish[i]
		if t.pro_tire_squish:
			var lo := -_preload[i] / t.tire_stiffness
			x = clampf(x0, lo, t.tire_max_deflection)
			for it in 3:
				var vx := (x - x0) / dt
				var gap := _preload[i] + t.tire_stiffness * x + t.tire_damping * vx \
						- _shock_force(i, c - x, rate - vx) - roll_k * (c - x - other)
				var slope := t.tire_stiffness + t.tire_damping / dt + _fk + _fd / dt + roll_k
				var nx := clampf(x - gap / slope, lo, t.tire_max_deflection)
				var done := absf(nx - x) < 1e-6
				x = nx
				if done:
					break
		var vx_end := (x - x0) / dt if t.pro_tire_squish else 0.0
		tire_squish[i] = x
		_shock_c[i] = c - x
		wheel_load[i] = maxf(_shock_force(i, c - x, rate - vx_end) + roll_k * (c - x - other), 0.0)
	for i in 4:
		wheel_compression[i] = _shock_c[i]
	if t.pro_solid_axle:
		for a in 2:
			var w := _design[a * 2].x - _design[a * 2 + 1].x
			_axle_roll[a] = asin(clampf((_shock_c[a * 2] - _shock_c[a * 2 + 1]) / w, -1.0, 1.0))


## The shock alone (coil, gas, helper, dampers, bump stop) at compression c and shaft speed
## rate, as classic, with the pro coil when pro_progressive_spring. Leaves its slopes in _fk, _fd.
func _shock_force(i: int, c: float, rate: float) -> float:
	var t := tuning
	var k := t.pro_spring_rate if t.pro_progressive_spring else t.spring_rate
	if t.pro_progressive_spring and c < 0.0 and t.pro_droop_rate > 0.0:
		k = t.pro_droop_rate  # extension side: its own rate (the bump side is soft and progressive)
	var gas_l := maxf(t.gas_column, t.max_compression + 0.05)
	var cg := minf(c, gas_l - 0.05)
	var f := _preload[i] + k * c
	_fk = k
	if t.pro_progressive_spring and c > 0.0:
		f += t.spring_cubic * c * c * c
		_fk += 3.0 * t.spring_cubic * c * c
	var ratio := gas_l / (gas_l - cg)
	var pw := pow(ratio, GAS_EXPONENT)
	f += t.gas_force * (pw - 1.0 - GAS_EXPONENT * cg / gas_l)
	_fk += t.gas_force * GAS_EXPONENT * (pw / (gas_l - cg) - 1.0 / gas_l)
	# The helper takes over at the same coil force as classic (the main coil goes slack there):
	# with the softer pro coil that is further down, k_classic * 0.10 / k. At a fixed 0.10 m the
	# soft coil still held 6.6 kN at the knee and the front ran out of droop on steep climbs.
	var knee_droop := t.helper_droop * t.spring_rate / k
	if c < -knee_droop:
		f += (t.helper_rate - k) * (c + knee_droop)
		_fk += t.helper_rate - k
	var bump := rate > 0.0
	var spd := absf(rate)
	var knee := t.bump_blowoff_speed if bump else t.rebound_blowoff_speed
	var low := t.bump_damping if bump else t.rebound_damping
	var high := t.bump_damping_high if bump else t.rebound_damping_high
	var fd := low * spd if spd < knee else low * knee + high * (spd - knee)
	f += fd if bump else -fd
	_fd = low if spd < knee else high
	var into_stop := c - (t.max_compression - t.bump_stop_length)
	if into_stop > 0.0:
		var x := into_stop / t.bump_stop_length
		f += t.bump_stop_force * x * x + (t.bump_stop_damping * x * rate if bump else 0.0)
		_fk += 2.0 * t.bump_stop_force * x / t.bump_stop_length + (t.bump_stop_damping * rate / t.bump_stop_length if bump else 0.0)
		_fd += t.bump_stop_damping * x if bump else 0.0
	return f


## pro_v1: the chassis takes the reaction of the wheels' spin, -dL/dt with L = I_wheel * omega
## along each axle: -I * alpha (pro_wheel_reaction) and -I * omega * d(axle)/dt as the body
## turns or a wheel steers (pro_wheel_gyro). Body + wheels keep their total angular momentum.
func _wheel_spin_torque(b: Basis, wheel_i: float, dt: float) -> void:
	var t := tuning
	var tau := Vector3.ZERO
	for i in 4:
		var st := wheel_steer[i]
		var axis := b * Vector3(cos(st), 0.0, -sin(st))
		if _axis_valid:
			if t.pro_wheel_reaction:
				tau -= axis * (wheel_i * (wheel_omega[i] - _omega_prev[i]) / dt)
			if t.pro_wheel_gyro:
				tau -= (axis - _axis_prev[i]) * (wheel_i * _omega_prev[i] / dt)
		_axis_prev[i] = axis
		_omega_prev[i] = wheel_omega[i]
	_axis_valid = true
	spin_torque = tau
	apply_torque(tau)


## Traction control: the engine may not spin a wheel faster than `slip` past the ground
## speed. A wheel already faster (after a jump) is left alone, the engine just adds nothing.
func _traction_limit(w: float, before: float, ground_speed: float, slip: float) -> float:
	var allowed := _slip_speed(ground_speed, slip)
	return minf(w, maxf(before, allowed)) if gear > 0 else maxf(w, minf(before, allowed))


## Wheel speed (rad/s) at which a driven wheel slips by `slip` on ground moving past.
func _slip_speed(ground_speed: float, slip: float) -> float:
	return (ground_speed + signf(gear) * slip * maxf(absf(ground_speed), tuning.low_speed_slip_speed)) / tuning.wheel_radius


func _ratio() -> float:
	var t := tuning
	return (t.gear_ratios[gear - 1] if gear > 0 else -t.reverse_ratio) * t.final_drive


func _lock_torque(mode: int, input_torque: float) -> float:
	match mode:
		Tuning.Diff.OPEN:
			return 0.0
		Tuning.Diff.LOCKED:
			return INF
	return tuning.lsd_preload + tuning.lsd_bias * absf(input_torque)


## Move two wheels' spin speeds toward each other, transferring at most max_torque.
func _couple_axle(a: int, c: int, max_torque: float, wheel_i: float, dt: float) -> void:
	if max_torque <= 0.0:
		return
	var j := clampf((wheel_omega[a] - wheel_omega[c]) * wheel_i * 0.5, -max_torque * dt, max_torque * dt)
	wheel_omega[a] -= j / wheel_i
	wheel_omega[c] += j / wheel_i


func _lap(part: int, since: int) -> int:
	var now := Time.get_ticks_usec()
	profile_usec[part] += now - since
	return now


func _update_visuals(dt: float) -> void:
	var t := tuning
	for i in 4:
		# Place the wheel where the ground will be after this step's vertical body motion,
		# so it neither sinks in on landing nor floats.
		var c := clampf(t.max_compression - (_ground_travel[i] + _vert_vel[i] * dt), -t.max_droop, t.max_compression)
		if t.pro_tire_squish:  # the hub sits lower by the tire squish (pro)
			c = clampf(t.max_compression - (_ground_travel[i] + _vert_vel[i] * dt) - tire_squish[i], -t.max_droop, t.max_compression)
		_wheel_nodes[i].position = _design[i] + Vector3(0, c, 0)
		_wheel_nodes[i].basis = Basis(Vector3.UP, wheel_steer[i])
		_spin_angle[i] = fmod(_spin_angle[i] + wheel_omega[i] * dt, TAU)
		_spin_nodes[i].basis = Basis(Vector3.RIGHT, _spin_angle[i])
	if _axles.size() == 2:
		_place_axle(_axles[0], 0, 1)
		_place_axle(_axles[1], 2, 3)


## Solid axle follows its two wheels (height and roll).
func _place_axle(axle: Node3D, left: int, right: int) -> void:
	var pl := _design[left] + Vector3(0, wheel_compression[left], 0)
	var pr := _design[right] + Vector3(0, wheel_compression[right], 0)
	var rot := Basis(Vector3(0, 0, 1), atan2(pl.y - pr.y, pl.x - pr.x))
	axle.transform = Transform3D(rot, (pl + pr) * 0.5 - rot * ((_design[left] + _design[right]) * 0.5))


func _move_under(part: Node3D, new_parent: Node3D, center: Vector3) -> void:
	var rel := Transform3D(global_basis.inverse() * part.global_basis, to_local(part.global_position) - center)
	part.reparent(new_parent, false)
	part.transform = rel


## The model's axles are one static mesh with the frame. Split its triangles
## into front axle / rear axle / rest so the axles can follow the wheels.
func _split_axles(model: Node3D) -> void:
	var mi := model.find_child("skinned_mesh_details_*", true, false) as MeshInstance3D
	if mi == null:
		push_warning("Axle mesh not found; axles stay fixed to the body.")
		return
	var rel := global_transform.affine_inverse() * mi.global_transform
	var meshes := [ArrayMesh.new(), ArrayMesh.new(), ArrayMesh.new()]  # rest, front, rear
	for s in mi.mesh.get_surface_count():
		var arrays := mi.mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var parts := [[], [], []]
		for k in range(0, idx.size(), 3):
			var z := (rel * ((verts[idx[k]] + verts[idx[k + 1]] + verts[idx[k + 2]]) / 3.0)).z
			parts[1 if z > 1.2 else (2 if z < -1.2 else 0)].append_array([idx[k], idx[k + 1], idx[k + 2]])
		for g in 3:
			if parts[g].is_empty():
				continue
			var a := arrays.duplicate()
			a[Mesh.ARRAY_INDEX] = PackedInt32Array(parts[g])
			meshes[g].add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
			meshes[g].surface_set_material(meshes[g].get_surface_count() - 1, mi.get_active_material(s))
	mi.mesh = meshes[0]
	for g in [1, 2]:
		var axle := Node3D.new()
		axle.name = "AxleFront" if g == 1 else "AxleRear"
		add_child(axle)
		var part := MeshInstance3D.new()
		part.mesh = meshes[g]
		part.transform = rel
		axle.add_child(part)
		_axles.append(axle)


func _key(a: Key, b: Key) -> float:
	return 1.0 if Input.is_physical_key_pressed(a) or Input.is_physical_key_pressed(b) else 0.0


func _unhandled_input(event: InputEvent) -> void:
	if not player_controlled or not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_R:  # flip upright where you are
			var f := global_basis.z
			reset_to(Transform3D(Basis(Vector3.UP, atan2(f.x, f.z)), global_position + Vector3.UP * 2.0))
		KEY_BACKSPACE:  # back to start
			reset_to(_spawn)
			reset_to_start.emit()
		KEY_F3:  # debug overlay
			if _overlay:
				_overlay.queue_free()
				_overlay = null
			elif _visual:
				_overlay = DebugOverlay.new()
				_overlay.truck = self
				add_child(_overlay)


## Teleport safely (applied inside the physics step). By default at rest in 1st; the
## training's practice starts pass a moving state (wheels rolling, gear, full throttle).
func reset_to(xf: Transform3D, lin := Vector3.ZERO, ang := Vector3.ZERO, start_gear := 1) -> void:
	_pending_reset = xf
	_pending_motion = [lin, ang, start_gear]


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _pending_reset != null:
		state.transform = _pending_reset
		state.linear_velocity = _pending_motion[0]
		state.angular_velocity = _pending_motion[1]
		_pending_reset = null
		var roll: float = _pending_motion[0].dot(state.transform.basis.z) / tuning.wheel_radius
		wheel_omega.fill(roll)
		gear = _pending_motion[2]
		_shift_timer = 0.0
		_demand = 1.0 if _pending_motion[2] > 1 else 0.0
		_steer_front = 0.0
		_steer_rear = 0.0
		_anchored.fill(0)
		_axis_valid = false  # pro: no spin torque from the teleport
		tire_squish.fill(0.0)
