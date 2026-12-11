## Truck sound from the loops rendered by tools/render_engine_audio.py: engine crossfaded
## by RPM and throttle, tire noise per surface, wind, landing thud, suspension clunk and
## exhaust pops. Created by the camera and the sound lab, interactive only. M mutes, F4 info.
extends Node

const Tuning = preload("res://scripts/sound_tuning.gd")
const DIR := "res://assets/audio/generated/"
const TIRES := ["tire_dirt", "tire_grass", "tire_rock", "tire_mud"]
const TIRE_LEVEL := [1.0, 0.8, 1.0, 1.3]

var truck  # truck.gd, or null: then the inputs below are set by the caller (sound lab)
var tuning: Tuning = preload("res://scenes/sound_tuning.tres")
var muted := false

# Inputs.
var drive_rpm := 800.0  ## drivetrain RPM
var throttle_load := 0.0
var accel := 0.0        ## m/s^2, forward
var speed := 0.0        ## m/s
var slip := 0.0         ## 0 = rolling, about 1 = fully sliding
var surface := 0
var contacts := 4
var shifting := false
var idle_rpm := 800.0

# State, read by F4, the lab and the test.
var rpm := 800.0        ## heard RPM
var load_now := 0.0   ## tone: 1 = on-throttle loops, 0 = off-throttle
var hard := 0.0       ## 0 = cruising, 1 = accelerating hard
var pop_count := 0
var cost_percent := 0.0  ## script time as % of one core; mixing itself is native code

var loops: Array[Dictionary] = []  # {player, mode, rpm}
var tire_players: Array[AudioStreamPlayer] = []
var wind_player: AudioStreamPlayer
var rumble_player: AudioStreamPlayer
var _rpm_smooth := 800.0
var _last_speed := 0.0
var _thud: AudioStreamPlayer
var _clunks: Array[AudioStreamPlayer] = []
var _pops: Array[AudioStreamPlayer] = []
var _dip := 0.0
var _was_shifting := false
var _armed := false     # throttle has been open: the next lift can burble
var _burble := 0.0
var _next_pop := 0.0
var _clunk_wait := 0.0
var _air_time := 0.0
var _fall_speed := 0.0
var _last_comp := PackedFloat64Array([0, 0, 0, 0])
var _last_contact := PackedByteArray([0, 0, 0, 0])
var _info: Label


func _ready() -> void:
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DIR + "manifest.json"))
	for entry in manifest.loops:
		loops.append({"player": _player(entry.file.get_basename(), true), "mode": entry.mode, "rpm": entry.rpm})
	for n in TIRES:
		tire_players.append(_player(n, true))
	wind_player = _player("wind", true)
	rumble_player = _player("engine_off_800", true)
	_thud = _player("thud", false)
	for i in 2:
		_clunks.append(_player("clunk_%d" % (i + 1), false))
	for i in 4:
		_pops.append(_player("pop_%d" % (i + 1), false))
	# Several loops add up: a limiter on the master bus keeps the sum from clipping.
	var limited := false
	for i in AudioServer.get_bus_effect_count(0):
		limited = limited or AudioServer.get_bus_effect(0, i) is AudioEffectHardLimiter
	if not limited:
		AudioServer.add_bus_effect(0, AudioEffectHardLimiter.new())
	assert(tuning.rpm_curve != null, "sound_tuning.tres needs an rpm_curve")
	if truck != null:
		idle_rpm = truck.tuning.idle_rpm


func _player(file: String, looped: bool) -> AudioStreamPlayer:
	# ponytail: reads the .wav directly (no import step); an exported game would need load().
	var stream := AudioStreamWAV.load_from_file(DIR + file + ".wav", {"compress/mode": 0})
	var player := AudioStreamPlayer.new()
	player.volume_linear = 0.0
	if looped:
		stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
		stream.loop_end = roundi(stream.get_length() * stream.mix_rate)
		player.autoplay = true
	else:
		player.max_polyphony = 3
	player.stream = stream
	add_child(player)
	return player


## Landing and clunks, sampled at the physics rate.
func _physics_process(dt: float) -> void:
	if truck == null:
		return
	_clunk_wait -= dt
	var grounded := false
	var fastest := 0.0
	for i in 4:
		if truck.wheel_contact[i]:
			grounded = true
			if _last_contact[i]:
				fastest = maxf(fastest, absf(truck.wheel_compression[i] - _last_comp[i]) / dt)
		_last_comp[i] = truck.wheel_compression[i]
		_last_contact[i] = truck.wheel_contact[i]
	if not grounded:
		_air_time += dt
		_fall_speed = maxf(0.0, -truck.linear_velocity.y)
	else:
		if _air_time > 0.15:
			land(_fall_speed / 7.0)
		_air_time = 0.0
	if fastest > tuning.clunk_rate and _clunk_wait <= 0.0:
		clunk(0.3 + (fastest - tuning.clunk_rate) / 4.0)


func _process(delta: float) -> void:
	var start := Time.get_ticks_usec()
	if truck != null:
		_read_truck(delta)
	step(delta)
	cost_percent = lerpf(cost_percent, (Time.get_ticks_usec() - start) / (delta * 10000.0), 0.05)
	if _info != null:
		_info.text = "drivetrain %5d rpm   gear %s\nheard      %5d rpm   firing %d Hz   load %.2f   hard %.2f\nsound script %.2f%% of a core%s" % [
			drive_rpm, "-" if truck == null else ("R" if truck.gear < 0 else str(truck.gear)), rpm, rpm / 15.0, load_now, hard,
			cost_percent, "   MUTED" if muted else ""]


func _read_truck(dt: float) -> void:
	var forward: float = truck.forward_speed()
	accel = lerpf(accel, (forward - _last_speed) / maxf(dt, 0.001), minf(dt / 0.25, 1.0))
	_last_speed = forward
	drive_rpm = truck.engine_rpm
	# Only throttle that drives the wheels is load; brake-pedal input is not.
	throttle_load = clampf(truck.throttle * (1.0 if truck.gear > 0 else -1.0), 0.0, 1.0)
	speed = truck.linear_velocity.length()
	shifting = truck.is_shifting()
	contacts = 0
	var worst := 0.0
	for i in 4:
		if truck.wheel_contact[i]:
			contacts += 1
			surface = truck.wheel_surface[i]
			worst = maxf(worst, absf(truck.wheel_slip_ratio[i]) + 1.5 * absf(truck.wheel_slip_angle[i]))
	slip = clampf(worst - 0.2, 0.0, 1.0)


## Gear change: RPM dips for a moment.
func shift() -> void:
	_dip = tuning.shift_dip_seconds


func lift_off() -> void:
	_burble = tuning.burble_seconds
	_next_pop = 0.0


func pop(strength := 1.0) -> void:
	if not tuning.use_procedural_engine:
		pop_count += 1
		_hit(_pops.pick_random(), tuning.pops * strength, randf_range(0.85, 1.15))


func land(strength: float) -> void:
	if strength > 0.05:
		_hit(_thud, tuning.thud * clampf(strength, 0.0, 1.0), randf_range(0.92, 1.05))


func clunk(strength: float) -> void:
	_clunk_wait = 0.15
	_hit(_clunks.pick_random(), tuning.clunk * clampf(strength, 0.0, 1.0), randf_range(0.9, 1.1))


func _hit(player: AudioStreamPlayer, level: float, pitch: float) -> void:
	player.volume_linear = 0.0 if muted else tuning.master * level
	player.pitch_scale = pitch
	player.play()


## Advance by dt seconds: smooth RPM and load, then set every loop's volume and pitch.
func step(dt: float) -> void:
	if shifting and not _was_shifting:
		shift()
	_was_shifting = shifting
	_dip -= dt
	hard = lerpf(hard, clampf(accel / tuning.hard_accel, 0.0, 1.0) * float(throttle_load > 0.05), 1.0 - exp(-5.0 * dt))
	var mapped := tuning.rpm_curve.sample(drive_rpm)
	var heard := maxf(idle_rpm + (mapped - idle_rpm) * lerpf(tuning.cruise_pitch, 1.0, hard), idle_rpm)
	# Fast up, slow down; during a gear change follow quickly to the new gear.
	var rate := tuning.rpm_rise if heard > _rpm_smooth or _dip > 0.0 else tuning.rpm_fall
	_rpm_smooth = lerpf(_rpm_smooth, heard, 1.0 - exp(-rate * dt))
	var drop := (1.0 - tuning.shift_dip) * sin(PI * clampf(_dip / tuning.shift_dip_seconds, 0.0, 1.0))
	rpm = _rpm_smooth * (1.0 - drop)
	var tone := throttle_load * lerpf(tuning.cruise_load, 1.0, hard)
	load_now = lerpf(load_now, 0.0 if _dip > 0.0 else tone, 1.0 - exp(-15.0 * dt))

	# Burble when the throttle closes at high revs (not during a gear change).
	if throttle_load > 0.5:
		_armed = true
		_burble = 0.0
	elif throttle_load < 0.1 and _armed and _dip <= 0.0 and not shifting:
		_armed = false
		if drive_rpm > tuning.pop_min_drive_rpm:
			lift_off()
	if _burble > 0.0:
		_burble -= dt
		_next_pop -= dt
		if _next_pop <= 0.0:
			pop(randf_range(0.4, 1.0))
			_next_pop = randf_range(0.5, 1.5) / tuning.pops_per_second

	var master := 0.0 if muted else tuning.master
	var engine := 0.0 if tuning.use_procedural_engine else master * tuning.engine * lerpf(tuning.idle_level, 1.0, clampf((rpm - idle_rpm) / 2000.0, 0.0, 1.0))
	var on := sin(load_now * PI * 0.5)  # equal-power crossfade, throttle on/off
	var off := cos(load_now * PI * 0.5) * tuning.off_throttle_level
	for loop in loops:
		var player: AudioStreamPlayer = loop.player
		player.volume_linear = engine * _rpm_weight(loop) * (on if loop.mode == "on" else off)
		player.pitch_scale = clampf(rpm / loop.rpm, tuning.pitch_min, tuning.pitch_max)
	# Deep layer while moving without accelerating hard.
	rumble_player.volume_linear = engine * tuning.cruise_rumble * (1.0 - hard) * clampf(speed / 8.0, 0.0, 1.0)
	rumble_player.pitch_scale = lerpf(1.0, tuning.pitch_max, clampf(speed / 30.0, 0.0, 1.0))
	var rolling := tuning.tires * contacts * 0.25 * (minf(speed / 20.0, 1.0) * 0.7 + slip * clampf(speed / 3.0, 0.0, 1.0))
	var fast := clampf(speed / 30.0, 0.0, 1.0)
	for s in 4:
		tire_players[s].volume_linear = master * rolling * TIRE_LEVEL[s] if s == surface else 0.0
		tire_players[s].pitch_scale = lerpf(tuning.tire_pitch_slow, tuning.tire_pitch_fast, fast)
	wind_player.volume_linear = master * tuning.wind * minf(speed * speed / (35.0 * 35.0), 1.0)
	wind_player.pitch_scale = lerpf(0.7, 1.0, fast)


## Equal-power crossfade between the two loops of one mode that bracket the heard RPM.
func _rpm_weight(loop: Dictionary) -> float:
	var below := 0.0
	var above := INF
	for other in loops:
		if other.mode == loop.mode:
			if other.rpm <= rpm:
				below = maxf(below, other.rpm)
			else:
				above = minf(above, other.rpm)
	if below == 0.0:
		return 1.0 if loop.rpm == above else 0.0
	if above == INF:
		return 1.0 if loop.rpm == below else 0.0
	var x := log(rpm / below) / log(above / below)
	if loop.rpm == below:
		return cos(x * PI * 0.5)
	return sin(x * PI * 0.5) if loop.rpm == above else 0.0


## Every gain and pitch right now, for the sound lab.
func levels() -> String:
	var s := ""
	for loop in loops:
		s += "engine %-3s %4d   gain %.2f   pitch %.2f\n" % [loop.mode, roundi(loop.rpm), loop.player.volume_linear, loop.player.pitch_scale]
	for i in 4:
		s += "%-15s   gain %.2f   pitch %.2f\n" % [TIRES[i], tire_players[i].volume_linear, tire_players[i].pitch_scale]
	s += "cruise rumble     gain %.2f   pitch %.2f\n" % [rumble_player.volume_linear, rumble_player.pitch_scale]
	s += "wind              gain %.2f   pitch %.2f\n" % [wind_player.volume_linear, wind_player.pitch_scale]
	s += "last thud %.2f   last clunk %.2f / %.2f   pops fired %d" % [_thud.volume_linear, _clunks[0].volume_linear, _clunks[1].volume_linear, pop_count]
	return s


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_M:
			muted = not muted
		KEY_F4:
			if _info != null:
				_info.get_parent().queue_free()
				_info = null
			else:
				var layer := CanvasLayer.new()
				_info = Label.new()
				var font := SystemFont.new()
				font.font_names = PackedStringArray(["Menlo", "Monaco", "monospace"])
				_info.add_theme_font_override("font", font)
				_info.add_theme_font_size_override("font_size", 15)
				_info.add_theme_constant_override("outline_size", 5)
				_info.add_theme_color_override("font_outline_color", Color.BLACK)
				_info.position = Vector2(16, 430 if tuning.use_procedural_engine else 350)
				layer.add_child(_info)
				add_child(layer)
