## The whole RL reward: every term, its weight, and how it is computed. Nothing else
## in the project adds reward. Each term's episode total is sent to Python at the end of
## every episode (info "terms") and logged to TensorBoard as terms/<name>.
##
## Progress is potential-based shaping with gamma = 1: each frame pays
## phi(now) - phi(before), so an episode's progress total is exactly
## phi(end) - phi(start) whatever the route. Loops, circles, bouncing and up/down
## oscillation all net zero progress (tests/rl_reward_test.gd checks this).
## phi is the TIME to the flag (scripts/route_field.gd, made by tools/time_field.py):
## on the fastest line found its predicted time left, elsewhere the time to join it.
## mountain_v1 used straight-line distance + height and parked on a dead-end ridge that
## paid 55% of the way; mountain_v2/v3 used drivable distance, whose shortest way is a
## steeper corridor about 2 s slower than the line the truck found for itself.
## Training and records judge only the real goal, the summit time; these terms are
## only there to help learning.
##
## With a PB (mountain_v5 on, scripts/pb_memory.gd) two more terms race it:
##   pb_gap: potential W * clamp(PB time at this spot - lap time, -PB_GAP_LIMIT, +PB_GAP_LIMIT).
##     Each frame pays its change, so a section driven faster than the PB pays W per
##     second gained, slower costs the same, and the episode total depends only on the
##     start and end (spot, lap time). The lap time only grows, so waiting, circling or
##     backing up only ever lowers it. The clamp bounds it, so that from any state the
##     slowest summit still beats crashing there (tests/rl_reward_test.gd).
##   pb_beat: a summit faster than the PB, upright: the biggest single prize.
## Practice starts (mid-lap) run the lap time from the start state's, so the summit time
## means the full-lap time in every episode.
extends RefCounted

const RouteField = preload("res://scripts/route_field.gd")
const PB_GAP_LIMIT := 2.0  # s ahead or behind the PB that pb_gap still counts

const W := {
	"progress_time": 10.0,  # whole time to the flag from the spawn, shaping
	"time": -0.03,         # per second of episode
	"summit": 10.0,        # reaching the flag
	"summit_speed": 20.0,  # extra, times (1 - summit time / episode length): faster pays more
	"fast": 5.0,           # extra, per second of summit time under FAST_FROM: shaving time pays much more
	"crash": -10.0,        # flipped 3 s, fell off or left the map. More than the worst time cost (5.4), so ending early never pays
	"spin": -0.05,         # per second of full wheelspin (5 m/s past ground speed) while not progressing
	"steer_jerk": -0.002,  # per decision, times (change of steer action)^2 (max 4)
	"pb_gap": 1.5,         # per second gained on the PB, section by section (potential, clamped)
	"pb_beat": 30.0,       # summit faster than the PB
}
const FAST_FROM := 30.0  # s; mountain_v2 plateaued at 27 s with almost nothing paid per second saved
const SPIN_FULL := 5.0  # m/s of wheel surface speed past ground speed that counts as full spin

var terms := {}       # episode totals, by term
var start_pos: Vector3
var start_lap_time := 0.0
var _pending := 0.0   # reward not yet handed to the agent
var _phi := {}        # potential parts at the last frame
var _t0: float        # time to the flag from the spawn, s
var pb = null         # pb_memory.gd of this episode; null = no pb terms


func _init(spawn: Vector3) -> void:
	_t0 = RouteField.time_left(spawn)


## Start a new episode at this position. Reward not yet taken stays: it belongs to
## the step that ended the last episode.
## lap_time: the lap time there (0 before the timer starts; a practice start's own).
func reset(pos: Vector3, lap_time := 0.0, episode_pb = null) -> void:
	terms.clear()
	for k in W:
		terms[k] = 0.0
	start_pos = pos
	start_lap_time = lap_time
	pb = episode_pb
	_phi = potential(pos, lap_time)


## Potential parts at pos and lap time. progress_time: 0 at the spawn, W at the flag.
func potential(pos: Vector3, lap_time := 0.0) -> Dictionary:
	var phi := {"progress_time": W.progress_time * (1.0 - RouteField.time_left(pos) / _t0)}
	if pb != null:
		phi["pb_gap"] = W.pb_gap * clampf(pb.time_at(pos) - lap_time, -PB_GAP_LIMIT, PB_GAP_LIMIT)
	return phi


## Race another PB from here (v7: the lap started in the other record category). Pays
## nothing: the potential is measured again against the new PB at this spot and time.
func switch_pb(episode_pb, pos: Vector3, lap_time: float) -> void:
	pb = episode_pb
	_phi = potential(pos, lap_time)


## Every physics frame. spin = wheel surface speed past ground speed, m/s.
## Returns the progress paid this frame (> 0 = closer / higher).
func frame(pos: Vector3, spin: float, dt: float, lap_time := 0.0) -> float:
	var phi := potential(pos, lap_time)
	for k in phi:
		_add(k, phi[k] - _phi[k])
	var gained: float = phi.progress_time - _phi.progress_time
	_phi = phi
	_add("time", W.time * dt)
	if gained <= 0.0:
		_add("spin", W.spin * clampf(spin / SPIN_FULL, 0.0, 1.0) * dt)
	return gained


## Every decision (action repeat steps).
func decision(steer_before: float, steer_now: float) -> void:
	_add("steer_jerk", W.steer_jerk * (steer_now - steer_before) ** 2)


func summit(lap_time: float, episode_seconds: float) -> void:
	_add("summit", W.summit)
	_add("summit_speed", W.summit_speed * clampf(1.0 - lap_time / episode_seconds, 0.0, 1.0))
	_add("fast", W.fast * maxf(0.0, FAST_FROM - lap_time))
	if pb != null and lap_time < pb.time:
		_add("pb_beat", W.pb_beat)


func crash() -> void:
	_add("crash", W.crash)


## Reward earned since the last call.
func take() -> float:
	var r := _pending
	_pending = 0.0
	return r


func total() -> float:
	var sum := 0.0
	for k in terms:
		sum += terms[k]
	return sum


func _add(term: String, value: float) -> void:
	terms[term] += value
	_pending += value
