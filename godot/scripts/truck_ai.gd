## The AI driver of one truck: observations, actions, episodes, reward bookkeeping and
## the replay of each run. Created by rl_env.gd, one per truck.
##
## Actions (continuous, -1..1): [throttle (negative brakes, then reverses), steer (+ = left)].
##
## Observations, 53 values (59 with a PB), all in the truck's frame and clamped to -1..1:
##   0-2   velocity (left, up, forward) / 25 m/s
##   3     speed / 25 m/s
##   4-6   angular velocity (pitch, yaw, roll axes) / 4 rad/s
##   7-9   world up seen from the truck (0, 1, 0 = level; y < 0.4 for 3 s = flipped)
##   10-13 wheel on the ground, FL FR BL BR (0/1)
##   14-17 suspension compression / 0.4 m (+ = compressed)
##   18-21 grip of the surface under each wheel (rock 1, dirt .74, grass .65, mud .45; 0 = in the air)
##   22    gear / 3 (reverse = -1/3)
##   23    engine rpm, idle 0 .. redline 1
##   24    front wheel steering angle / max
##   25-27 direction to the flag (unit vector)
##   28    distance to the flag / 600 m
##   29-30 ground slope under the truck: terrain normal x (left) and z (forward)
##   31-32 ground grade straight ahead at 8 m and 20 m (rise / run, 1 = 45 deg; -1 past the map edge)
##   33-34 previous action (throttle, steer)
##   35    episode time used, 0..1
##   36-43 upper ray row, 8 rays, 5 deg down, -70..70 deg: hit distance / 40 m (1 = nothing)
##   44-50 lower ray row, 7 rays, 25 deg down, -45..45 deg: shows drops and walls
##   51-52 way the time field continues (scripts/route_field.gd: toward and along the fastest line), level unit vector: x (left), z (forward)
## With a PB (--pb=<dir>, scripts/pb_memory.gd; mountain_v5 on), its memory:
##   53-55 direction to where the PB was at this lap time (unit vector)
##   56    distance to it / 50 m
##   57    the PB's speed there / 25 m/s
##   58    gap: lap time - the PB's time at this spot / 5 s (+ = behind)
## Older models (53 inputs) run with no --pb, or with the PB in the reward only (v7).
##
## Record categories (lap_manager.gd, mountain_v7 on): with a start mix (--start_mix=a,b,c)
## the spawn is the training spread (share a: +-3 m, +-15 deg), the back edge of the spawn
## area (b: box z -6.5..-5 m, any x, heading -10..+30 deg) or anywhere else in the area
## (c). Each category races its own PB (--pb_standard, --pb_back_edge): the one of the
## spawn's category, switched (with no reward for the switch) if the lap really starts in
## the other category. info "category" is the lap's category.
##
## Practice starts (--practice=<share>, training only): that share of episodes starts
## mid-lap from a state of a good lap (pb_memory.gd's sample_start, plus a little noise),
## with the lap timer already at that state's lap time. Their summit time is a full-lap
## time like any other, but they are flagged "midlap" and never count as records or PBs.
##
## Episodes end at the summit, flipped 3 s, off the map, the time limit, or "stalled":
## STALL_SECONDS without getting STALL_GAIN m nearer the flag by route than ever before
## in the episode (no penalty; it only stops wasting steps on a parked truck).
## No world coordinates: everything the policy needs is relative, so it can't learn
## "at x, z do this" and has to read the ground.
extends AIController3D

signal episode_ended(info: Dictionary)

const PhysicsSelect = preload("res://scripts/physics_select.gd")
const Reward = preload("res://scripts/rl_reward.gd")
const RouteField = preload("res://scripts/route_field.gd")
const STALL_SECONDS := 30.0
const STALL_GAIN := 1.0  # m of route distance that counts as new progress
const RAY_LENGTH := 40.0
const RAY_ORIGIN := Vector3(0, 2.0, 2.5)  # truck frame: front of the roof
const UPRIGHT := 0.4  # a summit only counts with the truck's up axis at least this high (lap_manager's flip test)
const REPLAY_EVERY := 6  # physics frames per replay sample (10 Hz)
const PBMemory = preload("res://scripts/pb_memory.gd")
const LapManager = preload("res://scripts/lap_manager.gd")
const PB_NEAR := 50.0      # m: observation 56's scale
const PRACTICE_SIDE := 0.3  # m of sideways noise on a practice start, each way
const PRACTICE_YAW := 2.0   # deg, each way
const PRACTICE_SPEED := 0.03  # speed scaled by up to this, each way
## Crest variants (--vary=<share>, mountain_v6): that share of practice starts before a crest
## or the wall is moved and turned much more, at a different speed, so the truck tries other
## speeds, angles and lines over them.
const VARY_SIDE := 4.0           # m sideways, each way
const VARY_YAW := 8.0            # deg, each way
const VARY_SPEED := [0.75, 1.1]  # speed scale range
const BOX_HALF := 6.5  # m: truck origin inside the 14 m spawn area, as swarm_ai.gd
const BACK_EDGE_FROM := -6.5  # m box z: back-edge spawns from here to lap_manager.gd's BACK_EDGE_Z
const BACK_EDGE_YAW := [-10.0, 30.0]  # deg: back-edge spawn headings (fast laps: +13..+17)
const ELSEWHERE_YAW := 25.0  # deg each way: spawns elsewhere in the area
const PRE_LAP := 1.65  # s a normal episode spends leaving the spawn area (v4/v4ft average): a practice
                       # start's episode clock starts at its lap time + this, so observation 35 and the
                       # time limit read as on a normal lap there (v4ft steers partly by that clock)

var truck: RigidBody3D
var laps: Node          # lap_manager.gd
var terrain: Node3D     # Terrain3D
var summit: Vector3
var spawn: Transform3D  # centre of the spawn area, as placed in the scene
var spawn_jitter_m := 3.0
var spawn_jitter_deg := 15.0
var episode_seconds := 180.0
var rng := RandomNumberGenerator.new()
var practice := 0.0      ## share of episodes that start mid-lap (needs a PB)
var vary := 0.0          ## share of crest practice starts that are crest variants
var _varied := false     # this episode is a crest variant
var start_mix := PackedFloat32Array()  ## v7: shares of [training spread, back edge, elsewhere]; empty = training spread only
var practice_from := "standard"  ## category whose PB gives the practice starts
var _category := "standard"  # of the PB this episode races
var _lap_seen := false   # the lap timer has started this episode
## Evaluation (v7): >= 0 makes every Python reset start from the same spawn: the rng gets this
## seed back, and the respawn teleport is repeated FIXED_REPEATS more ticks (at rest) so no
## velocity from before the reset is left (as in swarm_ai.gd).
var fixed_seed := -1
const FIXED_REPEATS := 4
var _fixed_left := 0
var _fixed_xf = null

var reward_fn: Reward
var _action := [0.0, 0.0]
var _elapsed := 0.0
var _frames := 0
var _settling := false   # teleport asked for, not done yet
var _ending := false     # inside our own respawn call
var _route := 0.0
var _max_speed := 0.0
var _best_left := INF    # least route distance to the flag this episode
var _stalled := 0.0      # s since _best_left last improved
var _replay: Array = []
var _info := {}
var _ray_query := PhysicsRayQueryParameters3D.new()
var _pb = null           # this episode's PB (pb_memory.gd), null without one
var _midlap := false     # this episode is a practice start
var _start_lap_time := 0.0
var _lap_time := 0.0     # lap time now: the lap timer while it runs, else its last value


func setup() -> void:
	reward_fn = Reward.new(spawn.origin)
	_ray_query.collision_mask = 1  # ground only; trucks are on layer 2
	laps.finished.connect(_on_finished)
	laps.aborted.connect(_on_aborted)
	_new_episode()


func get_action_space() -> Dictionary:
	return {"drive": {"size": 2, "action_type": "continuous"}}


func set_action(action) -> void:
	var a: Array = action["drive"]
	var steer_before: float = _action[1]
	_action = [clampf(a[0], -1.0, 1.0), clampf(a[1], -1.0, 1.0)]
	reward_fn.decision(steer_before, _action[1])
	_apply()


## Scripted drivers and tests drive through here too, so their reward is the same.
func drive(throttle: float, steer: float) -> void:
	set_action({"drive": [throttle, steer]})


func get_reward() -> float:
	return reward_fn.take()


func get_info() -> Dictionary:
	if done:
		var i := _info
		_info = {}
		return i
	return {}


func get_obs() -> Dictionary:
	var b := truck.global_basis
	var inv := b.transposed()
	var pos := truck.global_position
	var t = truck.tuning
	var o: Array[float] = []
	var v := inv * truck.linear_velocity
	o.append_array([v.x / 25.0, v.y / 25.0, v.z / 25.0, v.length() / 25.0])
	var w := inv * truck.angular_velocity
	o.append_array([w.x / 4.0, w.y / 4.0, w.z / 4.0])
	var up := inv * Vector3.UP
	o.append_array([up.x, up.y, up.z])
	for i in 4:
		o.append(float(truck.wheel_contact[i]))
	for i in 4:
		o.append(truck.wheel_compression[i] / 0.4)
	var grips := [t.grip_dirt, t.grip_grass, t.grip_rock, t.grip_mud]
	for i in 4:
		o.append(grips[truck.wheel_surface[i]] if truck.wheel_contact[i] else 0.0)
	o.append(truck.gear / 3.0)
	o.append((truck.engine_rpm - t.idle_rpm) / (t.redline_rpm - t.idle_rpm))
	o.append(truck.wheel_steer[0] / deg_to_rad(t.max_steer_front_deg))
	var to_flag := summit - pos
	var dir := inv * to_flag.normalized()
	o.append_array([dir.x, dir.y, dir.z])
	o.append(to_flag.length() / 600.0)
	var n: Vector3 = inv * terrain.data.get_normal(pos)
	o.append_array([n.x, n.z])
	var ahead := Vector3(b.z.x, 0.0, b.z.z).normalized()
	var h0: float = terrain.data.get_height(pos)
	for d in [8.0, 20.0]:
		var grade: float = (terrain.data.get_height(pos + ahead * d) - h0) / d
		o.append(-1.0 if is_nan(grade) else grade)  # NaN = past the terrain edge: a drop
	o.append_array(_action)
	o.append(_elapsed / episode_seconds)
	var space := truck.get_world_3d().direct_space_state
	var origin := truck.global_transform * RAY_ORIGIN
	_ray_query.from = origin
	for row in [[8, 5.0, 70.0], [7, 25.0, 45.0]]:
		for k in row[0]:
			var yaw := deg_to_rad(lerpf(-row[2], row[2], k / (row[0] - 1.0)))
			var pitch := deg_to_rad(row[1])
			var ray := b * Vector3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
			_ray_query.to = origin + ray * RAY_LENGTH
			var hit := space.intersect_ray(_ray_query)
			o.append(origin.distance_to(hit.position) / RAY_LENGTH if hit else 1.0)
	var way := inv * RouteField.direction(pos)
	o.append_array([way.x, way.z])
	if PBMemory.observed():
		if _pb == null:
			o.append_array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
		else:
			var rel: Vector3 = inv * (_pb.pos_at(_lap_time) - pos)
			var d := rel.length()
			var u := rel / d if d > 0.01 else Vector3.ZERO
			o.append_array([u.x, u.y, u.z, d / PB_NEAR, _pb.speed_at(_lap_time) / 25.0, (_lap_time - _pb.time_at(pos)) / 5.0])
	for i in o.size():
		o[i] = 0.0 if is_nan(o[i]) else clampf(o[i], -1.0, 1.0)  # JSON turns NaN into null
	return {"obs": o}


func _physics_process(dt: float) -> void:
	if needs_reset:  # Python asked for a reset
		needs_reset = false
		if fixed_seed >= 0:
			rng.seed = fixed_seed
		reward_fn.take()  # nothing from before the reset counts
		_end("reset", false)
		return
	if _fixed_left > 0 and truck._pending_reset == null:
		_fixed_left -= 1
		truck.reset_to(_fixed_xf)  # the same teleport again, at rest
	if _settling:
		if truck._pending_reset != null:
			return
		_settling = false
		if _midlap:
			laps.start_at(_start_lap_time, practice_from)
		reward_fn.reset(truck.global_position, _lap_time, _pb)
	_progress(dt)
	_elapsed += dt
	if _elapsed > episode_seconds:
		_end("time limit")
	elif _stalled > STALL_SECONDS:
		_end("stalled")


func _progress(dt: float) -> void:
	var pos := truck.global_position
	var speed := truck.linear_velocity.length()
	_route += speed * dt
	_max_speed = maxf(_max_speed, speed)
	var r: float = truck.tuning.wheel_radius
	var ground := absf(truck.forward_speed())
	var spin := 0.0
	for i in 4:
		if truck.wheel_contact[i]:
			spin = maxf(spin, absf(truck.wheel_omega[i]) * r - ground)
	if laps.running:
		_lap_time = laps.time
		if not _lap_seen:  # the lap just started: race its category's PB from here on
			_lap_seen = true
			if laps.category != _category and not PBMemory.dirs.is_empty():
				_category = laps.category
				_pb = PBMemory.current(_category)
				reward_fn.switch_pb(_pb, pos, _lap_time)
	reward_fn.frame(pos, spin, dt, _lap_time)
	var left := RouteField.distance(pos)
	if left < _best_left - STALL_GAIN:
		_best_left = left
		_stalled = 0.0
	else:
		_stalled += dt
	if _frames % REPLAY_EVERY == 0 or dt == 0.0:  # dt 0 = the episode's last frame
		var q := truck.global_basis.get_rotation_quaternion()
		_replay.append([snappedf(pos.x, 0.001), snappedf(pos.y, 0.001), snappedf(pos.z, 0.001),
			snappedf(q.x, 0.0001), snappedf(q.y, 0.0001), snappedf(q.z, 0.0001), snappedf(q.w, 0.0001)])
	_frames += 1


func _on_finished(lap_time: float, _pb: bool) -> void:
	if truck.global_basis.y.y < UPRIGHT:  # tumbled into the goal: a crash, no summit, no record
		reward_fn.crash()
		_end("flipped")
		return
	reward_fn.summit(lap_time, episode_seconds)
	_end("summit", true, lap_time)


func _on_aborted(reason: String) -> void:
	if _ending:
		return
	if reason in ["flipped", "fell off the map"]:
		reward_fn.crash()
	_end(reason)


## Close the episode (score it, tell Python) and start the next one.
func _end(reason: String, report := true, lap_time := 0.0) -> void:
	if report and not _settling:
		_progress(0.0)  # the last frame's progress, before the truck is moved
		_info = {
			"end": reason,
			"is_success": reason == "summit",
			"terms": reward_fn.terms.duplicate(),
			"return": reward_fn.total(),
			"seconds": _elapsed,
			"route_length": _route,
			"max_speed": _max_speed,
			"category": laps.category if _lap_seen else laps.pending_category(),
			"physics": PhysicsSelect.version(),
		}
		if PBMemory.enabled():
			_info["midlap"] = _midlap
			_info["varied"] = _varied
			_info["start_lap_time"] = _start_lap_time
			_info["pb_version"] = _pb.version if _pb != null else 0
		if reason == "summit":
			_info["summit_time"] = lap_time
			_info["replay"] = _replay
			_info["replay_dt"] = REPLAY_EVERY * get_physics_process_delta_time()
		done = true
		episode_ended.emit(_info)
	if laps.running or reason == "reset":
		_ending = true
		laps.respawn(reason)  # stops the lap timer; we move the truck ourselves below
		_ending = false
	_new_episode()


func _new_episode() -> void:
	_category = practice_from
	_pb = PBMemory.current(_category)
	_midlap = _pb != null and practice > 0.0 and rng.randf() < practice
	_varied = false
	_lap_seen = false
	_start_lap_time = 0.0
	var at: Vector3
	if _midlap:
		var st: Dictionary = _pb.sample_start(rng)
		_varied = vary > 0.0 and st.crest and rng.randf() < vary  # no draw without --vary: v5 starts unchanged
		var side := VARY_SIDE if _varied else PRACTICE_SIDE
		var turn := VARY_YAW if _varied else PRACTICE_YAW
		var yaw := Basis(Vector3.UP, deg_to_rad(rng.randf_range(-turn, turn)))
		var basis: Basis = yaw * Basis(st.quat)
		at = st.pos + basis.x * rng.randf_range(-side, side)
		var scale := 1.0 + rng.randf_range(-PRACTICE_SPEED, PRACTICE_SPEED)
		if _varied:
			at.y += terrain.data.get_height(at) - terrain.data.get_height(st.pos)  # same height above the ground
			scale = rng.randf_range(VARY_SPEED[0], VARY_SPEED[1])
		truck.reset_to(Transform3D(basis, at), yaw * st.lin * scale, st.ang, st.gear)
		_start_lap_time = st.t
	else:
		var off := Vector3(rng.randf_range(-spawn_jitter_m, spawn_jitter_m), 0, rng.randf_range(-spawn_jitter_m, spawn_jitter_m))
		var basis := spawn.basis.rotated(Vector3.UP, deg_to_rad(rng.randf_range(-spawn_jitter_deg, spawn_jitter_deg)))
		if not start_mix.is_empty():  # v7 (no draws without a start mix: older runs start unchanged)
			var r := rng.randf() * (start_mix[0] + start_mix[1] + start_mix[2])
			if r >= start_mix[0] and r < start_mix[0] + start_mix[1]:  # back edge
				off = Vector3(rng.randf_range(-BOX_HALF, BOX_HALF), 0, rng.randf_range(BACK_EDGE_FROM, LapManager.BACK_EDGE_Z))
				basis = spawn.basis.rotated(Vector3.UP, deg_to_rad(rng.randf_range(BACK_EDGE_YAW[0], BACK_EDGE_YAW[1])))
			elif r >= start_mix[0]:  # elsewhere: the rest of the area, outside the training spread
				off = Vector3(rng.randf_range(-BOX_HALF, BOX_HALF), 0, rng.randf_range(LapManager.BACK_EDGE_Z, BOX_HALF))
				while absf(off.x) <= spawn_jitter_m and absf(off.z) <= spawn_jitter_m:
					off = Vector3(rng.randf_range(-BOX_HALF, BOX_HALF), 0, rng.randf_range(LapManager.BACK_EDGE_Z, BOX_HALF))
				basis = spawn.basis.rotated(Vector3.UP, deg_to_rad(rng.randf_range(-ELSEWHERE_YAW, ELSEWHERE_YAW)))
			_category = LapManager.BACK_EDGE if off.z <= LapManager.BACK_EDGE_Z else LapManager.STANDARD
			_pb = PBMemory.current(_category)
		at = spawn.origin + spawn.basis * off
		at.y += terrain.data.get_height(at) - terrain.data.get_height(spawn.origin)
		truck.reset_to(Transform3D(basis, at))
	_lap_time = _start_lap_time
	_action = [0.0, 0.0]
	_apply()
	if fixed_seed >= 0 and not _midlap:
		_fixed_left = FIXED_REPEATS
		_fixed_xf = truck._pending_reset
	_settling = true
	_elapsed = 0.0
	_frames = 0
	_route = 0.0
	_max_speed = 0.0
	_best_left = INF
	_stalled = 0.0
	_replay = []
	if _midlap:
		_elapsed = _start_lap_time + PRE_LAP
	reward_fn.reset(at, _lap_time, _pb)


func _apply() -> void:
	truck.throttle = _action[0]
	truck.steer = _action[1]
	truck.brake_input = 0.0
