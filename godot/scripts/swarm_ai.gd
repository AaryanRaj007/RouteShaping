## A truck_ai.gd driver for the swarm (scenes/swarm_view.tscn): the same observations,
## model actions, lap rules and episode ends as in training. It only adds variety, chosen
## at every respawn and reported with the episode ("settings"):
##   start   position anywhere in the 14 m spawn box (back edge = longer run-up) and heading;
##           speed zero. The lap timer starts on leaving the box, as always.
##   noise   on throttle and steering: none to moderate, white or smooth (low-frequency).
##   crests  for each crest and the wall (CRESTS, m along the time route): a steering bias
##           (a sideways offset) and/or a speed target (lift off above it) on the approach.
## All of it goes through the normal action channel; the truck is never moved.
## kind: "control" (no variety: the training spawn jitter, no noise), "random", "copy"
## (swarm_view.gd hands in a fast lap's settings, changed a little).
##
## Repeatable: every episode reseeds rng with its own seed (spawn jitter and noise come
## from it) and records its phase (the physics tick of the respawn within the action
## cycle). Given the same seed, settings and phase, a lap can be driven again (verify_job).
## For that the respawn repeats the same teleport for EXTRA_RESETS more ticks: on the tick of
## a respawn truck.gd has already computed that tick's forces from the old pose, and they
## leave a tiny velocity (about 1e-5 m/s) that depends on the episode before. Repeating the
## teleport (at rest) lets it die out, so the start no longer depends on the episode before.
## The truck is still settling in the spawn box then: the lap timer is not running.
##
## Lap data: every decision (20 per second) after the respawn has settled stores one row of
## ROW float32 values (columns in python/swarm_watch.py GODOT_COLS and data/swarm/README.md):
## the truck state when the observation was taken, and the action as received, after the
## variety and as applied. Every episode sends its rows with its end, as base64 ("rows").
## Also flags possible exploits (inside the terrain, over 45 m/s).
extends "res://scripts/truck_ai.gd"

const UNDER_GROUND := 1.0  # m below the terrain surface = inside it
const TOO_FAST := 45.0     # m/s: the replay checker's limit
const CRESTS := [12.0, 65.0, 122.0, 418.0]  # as python/pb.py: three crests and the wall
const CREST_BEFORE := 45.0
const CREST_AFTER := 5.0
const DECISION_DT := 0.05  # s between actions (action_repeat 3 at 60 Hz)
const ROW := 59
const EXTRA_RESETS := 4

static var route_xz := PackedVector2Array()  # the time route, for "how far along" (crest zones)
static var route_s := PackedFloat32Array()

var index := 0
var base_seed := 0
var sync: Node              ## the Sync node (its action cycle gives the phase)
var settings := {}          ## this episode's variety
var next_settings := {}     ## set by swarm_view.gd before a respawn; empty = control
var flags: Array = []
var verify_job := {}        ## {settings, seed, phase}: drive this one episode again
var _job_state := 0         # 0 none, 1 waiting for its phase, 2 driving it, 3 done
var _forced_seed := -1
var _episode := 0
var _seed := 0
var _phase := 0
var _decision := 0          # observations sent so far (never reset)
var _rows := PackedFloat32Array()
var _pending := -1          # row waiting for its action
var _start_actual: Array = []  # [x, z, heading deg] in the spawn box once settled
var _was_settling := true
var _extra_resets := 0
var _start_xf := Transform3D()
var _near := 0
var _smooth := [0.0, 0.0]   # smooth noise state
## Actions that arrive with no stored decision: when a respawn falls on a decision tick (phase 0),
## the game sends Python the old pose (the teleport is not done yet), and the action Python
## computes from it drives the first ticks. It is stored with the lap (exact float64), and a
## verify job applies the stored one, since its own old pose is different.
var _pre := PackedFloat64Array()


static func load_route() -> void:
	if not route_xz.is_empty():
		return
	var pts: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/mountain_time_route.json")).points
	var s := 0.0
	for k in pts.size():
		var p := Vector2(pts[k][0], pts[k][2])
		if k > 0:
			s += p.distance_to(route_xz[k - 1])
		route_xz.append(p)
		route_s.append(s)


func _new_episode() -> void:
	_episode += 1
	_seed = _forced_seed if _forced_seed >= 0 else hash([base_seed, index, _episode])
	_forced_seed = -1
	rng.seed = _seed
	_phase = sync.n_action_steps % sync.action_repeat if sync else 0
	super()  # the training start (spawn jitter) and all the bookkeeping
	settings = next_settings if not next_settings.is_empty() else {"kind": "control"}
	next_settings = {}
	flags = []
	_rows = PackedFloat32Array()
	_pending = -1
	_start_actual = []
	_was_settling = true
	_near = 0
	_smooth = [0.0, 0.0]
	_pre = PackedFloat64Array()
	_extra_resets = EXTRA_RESETS
	_start_xf = truck._pending_reset  # the training start (control)
	if settings.kind == "control":
		return
	var off := Vector3(settings.start[0], 0, settings.start[1])
	var at := spawn.origin + spawn.basis * off
	at.y += terrain.data.get_height(at) - terrain.data.get_height(spawn.origin)
	_start_xf = Transform3D(spawn.basis.rotated(Vector3.UP, deg_to_rad(settings.yaw)), at)
	truck.reset_to(_start_xf)


func set_action(action) -> void:
	var a: Array = action["drive"]
	if _pending < 0:  # not the answer to a stored decision (see _pre)
		var k := _pre.size()
		if _job_state == 2 and verify_job.has("pre_actions"):
			var forced: PackedFloat64Array = Marshalls.base64_to_raw(verify_job.pre_actions).to_float64_array()
			if k + 1 < forced.size():
				a = [forced[k], forced[k + 1]]
		_pre.append(a[0])
		_pre.append(a[1])
	var thr: float = a[0]
	var steer: float = a[1]
	if settings.get("kind", "control") != "control" and not _settling:
		var n: Array = settings.noise  # [throttle sd, steer sd, smooth time constant s (0 = white)]
		for k in 2:
			var g := rng.randfn(0.0, 1.0)
			if n[2] > 0.0:  # Ornstein-Uhlenbeck: same spread, slow wander
				var r: float = DECISION_DT / n[2]
				_smooth[k] += -_smooth[k] * r + sqrt(2.0 * r) * g
				g = _smooth[k]
			if k == 0:
				thr += n[0] * g
			else:
				steer += n[1] * g
		var zone := _crest_zone()
		if zone >= 0:
			var c: Array = settings.crests[zone]  # [steer bias, speed target km/h (0 = none)]
			steer += c[0]
			if c[1] > 0.0 and truck.forward_speed() * 3.6 > c[1]:
				thr = minf(thr, 0.0)
	if _pending >= 0:
		_rows[_pending] = a[0]
		_rows[_pending + 1] = a[1]
		_rows[_pending + 2] = thr
		_rows[_pending + 3] = steer
		_rows[_pending + 4] = clampf(thr, -1.0, 1.0)
		_rows[_pending + 5] = clampf(steer, -1.0, 1.0)
		_pending = -1
	super.set_action({"drive": [clampf(thr, -1.0, 1.0), clampf(steer, -1.0, 1.0)]})


func get_obs() -> Dictionary:
	var d := super()
	if not _settling:
		var t := truck.global_transform
		var q := t.basis.get_rotation_quaternion()
		var v: Vector3 = truck.linear_velocity
		var w: Vector3 = truck.angular_velocity
		var c: PackedByteArray = truck.wheel_contact
		var air := 1.0 if c[0] + c[1] + c[2] + c[3] == 0 else 0.0
		_rows.append_array(PackedFloat32Array([_decision, laps.time if laps.running else 0.0, 1.0 if laps.running else 0.0,
			t.origin.x, t.origin.y, t.origin.z, q.x, q.y, q.z, q.w, v.x, v.y, v.z, w.x, w.y, w.z,
			v.length(), truck.forward_speed(), truck.gear, truck.engine_rpm, air]))
		for i in 4:
			_rows.append(c[i])
		for arr in [truck.wheel_load, truck.wheel_slip_ratio, truck.wheel_slip_angle]:
			for i in 4:
				_rows.append(arr[i])
		for i in 4:
			_rows.append(truck.wheel_surface[i] if c[i] else -1)
		for arr in [truck.wheel_omega, truck.wheel_compression, truck.wheel_grip_used]:
			for i in 4:
				_rows.append(arr[i])
		_rows.append_array(PackedFloat32Array([NAN, NAN, NAN, NAN, NAN, NAN]))
		_pending = _rows.size() - 6
	_decision += 1
	return d


func get_info() -> Dictionary:
	var i := super()
	if not i.is_empty():
		i["decision_now"] = _decision - 1  # the observation sent with this info
	return i


## Which crest approach the truck is on (index into CRESTS), or -1.
func _crest_zone() -> int:
	var p := Vector2(truck.global_position.x, truck.global_position.z)
	var best := INF
	for j in range(maxi(_near - 5, 0), mini(_near + 40, route_xz.size())):
		var d := p.distance_squared_to(route_xz[j])
		if d < best:
			best = d
			_near = j
	if best > 40.0 * 40.0:
		return -1
	var along: float = route_s[_near]
	for k in CRESTS.size():
		if along >= CRESTS[k] - CREST_BEFORE and along <= CRESTS[k] + CREST_AFTER:
			return k
	return -1


func _physics_process(dt: float) -> void:
	if _job_state == 1 and _decision > 2 and not _settling and sync.n_action_steps % sync.action_repeat == int(verify_job.phase):
		_job_state = 2  # respawn now, at the recorded phase, with the recorded seed and settings
		next_settings = verify_job.settings
		_forced_seed = int(verify_job.seed)
		_end("reset", false)
	if _extra_resets > 0 and truck._pending_reset == null:
		_extra_resets -= 1
		truck.reset_to(_start_xf)  # the same teleport again, at rest
	super(dt)
	if _settling:
		return
	if _was_settling:  # where the truck really starts (control trucks: the training jitter)
		_was_settling = false
		var l := spawn.affine_inverse() * truck.global_transform
		_start_actual = [l.origin.x, l.origin.z, rad_to_deg(atan2(l.basis.z.x, l.basis.z.z))]
	var pos := truck.global_position
	var h: float = terrain.data.get_height(pos)
	if not is_nan(h) and pos.y < h - UNDER_GROUND and not "inside the terrain" in flags:
		flags.append("inside the terrain")
	if truck.linear_velocity.length() > TOO_FAST and not "faster than 45 m/s" in flags:
		flags.append("faster than 45 m/s")


func _end(reason: String, report := true, lap_time := 0.0) -> void:
	var s := settings
	var f := flags.duplicate()
	var rows := _rows
	var rep: Array = _replay
	var st := _start_actual
	var ep := [_episode, _seed, _phase]
	var pre := _pre
	var job := _job_state == 2 and report
	super(reason, report, lap_time)
	if report and _info.has("end"):  # what Python gets for the episode that just ended
		_info["truck"] = index
		_info["settings"] = s
		_info["flags"] = f
		_info["start"] = st
		_info["episode_index"] = ep[0]
		_info["seed"] = ep[1]
		_info["phase"] = ep[2]
		_info["rows"] = Marshalls.raw_to_base64(rows.to_byte_array())
		_info["pre_actions"] = Marshalls.raw_to_base64(pre.to_byte_array())
		if not f.is_empty() and reason != "summit":
			_info["replay"] = rep  # for the exploit report
		if job:
			_info["job"] = true
			_job_state = 3
