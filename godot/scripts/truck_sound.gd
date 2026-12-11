## The old live-synthesised sound, kept behind sound_tuning.use_procedural_engine.
## Interactive game only. M mutes, F4 info.
extends Node

const Tuning = preload("res://scripts/sound_tuning.gd")
const RATE := 22050.0
const NOISE_SIZE := 32768
## Strength of the eight firings of one engine cycle: uneven, like a cross-plane V8.
const FIRING := [1.0, 0.45, 0.8, 0.3, 0.95, 0.65, 0.35, 0.75]
## Per surface (dirt, grass, rock, mud): low-pass coefficient and loudness of tire noise.
const SURFACE_TONE := [0.28, 0.15, 0.6, 0.08]
const SURFACE_GAIN := [1.0, 0.7, 0.9, 1.4]

var truck  # truck.gd
var tuning: Tuning = preload("res://scenes/sound_tuning.tres")
var muted := false

## What is being synthesised now (read by F4 and tests/sound_test.gd).
var rpm := 800.0
var load_now := 0.0
var peak := 0.0
var cost_percent := 0.0  ## of one CPU core

var _playback: AudioStreamGeneratorPlayback
var _buffer := PackedVector2Array()
var _noise := PackedFloat32Array()
var _amp := PackedFloat32Array([1, 1, 1, 1, 1, 1, 1, 1])
var _i := 0
var _cycle := 0.0
var _low := 0.0    # engine low-pass (two poles)
var _low2 := 0.0
var _dc := 0.0
var _res_low := 0.0  # exhaust resonator
var _res_band := 0.0
var _tire_low := 0.0
var _wind_low := 0.0
var _pop := 0.0
var _thud := 0.0
var _thud_phase := 0.0
var _gain := 0.0
var _tire_gain := 0.0
var _tire_gain_target := 0.0
var _surface := 0
var _wind_gain_target := 0.0
var _wind_gain := 0.0
var _air_time := 0.0
var _fall_speed := 0.0
var _last_comp := PackedFloat64Array([0, 0, 0, 0])
var _last_contact := PackedByteArray([0, 0, 0, 0])
var _info: Label


func _ready() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	_noise.resize(NOISE_SIZE)
	for i in NOISE_SIZE:
		_noise[i] = rng.randf_range(-1.0, 1.0)
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = RATE
	stream.buffer_length = tuning.buffer_seconds
	var player := AudioStreamPlayer.new()
	player.stream = stream
	add_child(player)
	player.play()
	_playback = player.get_stream_playback()


## Throttle that is actually driving the wheels (0..1); brake-pedal input is not load.
func _drive_load() -> float:
	return clampf(truck.throttle * (1.0 if truck.gear > 0 else -1.0), 0.0, 1.0)


## Landing and bump hits, sampled at the physics rate.
func _physics_process(dt: float) -> void:
	var grounded := false
	var hit := 0.0
	for i in 4:
		if truck.wheel_contact[i]:
			grounded = true
			if _last_contact[i]:
				hit = maxf(hit, ((truck.wheel_compression[i] - _last_comp[i]) / dt - 1.5) / 6.0)
		_last_comp[i] = truck.wheel_compression[i]
		_last_contact[i] = truck.wheel_contact[i]
	if not grounded:
		_air_time += dt
		_fall_speed = maxf(0.0, -truck.linear_velocity.y)
	else:
		if _air_time > 0.15:
			hit = maxf(hit, _fall_speed / 7.0)
		_air_time = 0.0
	if hit > 0.05 and hit > _thud:
		_thud = minf(hit, 1.0)
		_thud_phase = 0.0


## Move the synth's targets toward the truck's current state. dt = seconds of audio.
func update_state(dt: float) -> void:
	var target: float = truck.engine_rpm * (tuning.shift_dip if truck.is_shifting() else 1.0)
	rpm = lerpf(rpm, target, 1.0 - exp(-tuning.rpm_response * dt))
	load_now = lerpf(load_now, 0.0 if truck.is_shifting() else _drive_load(), 1.0 - exp(-15.0 * dt))
	# Lumpy at idle, even by 3000 rpm.
	var lumpy := tuning.idle_lumpiness * clampf((3000.0 - rpm) / 2000.0, 0.0, 1.0)
	for k in 8:
		_amp[k] = lerpf(0.75, FIRING[k], lumpy)
	var speed: float = truck.linear_velocity.length()
	var contacts := 0
	var slip := 0.0
	for i in 4:
		if truck.wheel_contact[i]:
			contacts += 1
			_surface = truck.wheel_surface[i]
			slip = maxf(slip, absf(truck.wheel_slip_ratio[i]) + 1.5 * absf(truck.wheel_slip_angle[i]))
	var skid := clampf(slip - 0.2, 0.0, 1.0) * clampf(speed / 3.0, 0.0, 1.0)
	_tire_gain_target = contacts * 0.25 * (minf(speed / 25.0, 1.0) * 0.6 + skid)
	_wind_gain_target = minf(speed * speed / (35.0 * 35.0), 1.0)
	if load_now < 0.05 and rpm > 1800.0 and _noise[_i] > 1.0 - 2.0 * tuning.burble_rate * dt:
		_pop = 1.0


## Synthesise n stereo frames from the current state.
func render(n: int) -> PackedVector2Array:
	_buffer.resize(n)
	var rev := clampf((rpm - 800.0) / 6200.0, 0.0, 1.0)
	var cycle_inc := rpm / 120.0 / RATE  # one engine cycle = 2 revolutions = 8 firings
	var bright := clampf(0.08 + 0.3 * load_now + 0.2 * rev, 0.02, 0.9)
	var rough := 0.1 + 0.35 * load_now
	var engine_gain := tuning.engine * (0.55 + 0.45 * load_now) * (0.7 + 0.5 * rev)
	var tone: float = SURFACE_TONE[_surface]
	var tire_scale: float = tuning.tires * SURFACE_GAIN[_surface]
	var gain_target := 0.0 if muted else tuning.master
	var res_f := 2.0 * sin(PI * (75.0 + 60.0 * rev) / RATE)
	for s in n:
		_i = (_i + 1) & (NOISE_SIZE - 1)
		var noise := _noise[_i]
		_cycle += cycle_inc
		if _cycle >= 1.0:
			_cycle -= 1.0
		var x := _cycle * 8.0
		var k := int(x)
		var frac := x - k
		var d := 1.0 - frac
		# Exhaust pulse: quick rise (not a step, which would click), slower fall.
		var pulse := _amp[k] * minf(frac * 10.0, 1.0) * d * d * d * (1.0 + rough * noise) + _pop * noise * 0.7
		_pop *= 0.995
		_low += bright * (pulse - _low)
		_low2 += 0.6 * (_low - _low2)
		var wave := _low2 - _dc
		_dc += 0.004 * wave
		_res_low += res_f * _res_band
		_res_band += res_f * (wave - _res_low - 0.35 * _res_band)
		var out := (wave * 1.6 + _res_band * 0.7) * engine_gain

		_tire_gain += 0.002 * (_tire_gain_target - _tire_gain)
		_tire_low += tone * (noise - _tire_low)
		out += _tire_low * _tire_gain * tire_scale
		_wind_gain += 0.002 * (_wind_gain_target - _wind_gain)
		_wind_low += 0.05 * (_noise[(_i * 7 + 311) & (NOISE_SIZE - 1)] - _wind_low)
		out += _wind_low * _wind_gain * tuning.wind * 3.0
		if _thud > 0.001:
			_thud_phase += TAU * 48.0 / RATE
			out += (sin(_thud_phase) + _tire_low * 0.6) * _thud * tuning.thud
			_thud *= 0.9993

		_gain += 0.002 * (gain_target - _gain)  # no click on mute
		out *= _gain
		out /= 1.0 + absf(out)  # soft limiter: can never clip
		peak = maxf(peak, absf(out))
		_buffer[s] = Vector2(out, out)
	return _buffer


func _process(_delta: float) -> void:
	var n := _playback.get_frames_available()
	if n > 0:
		var start := Time.get_ticks_usec()
		var seconds := n / RATE
		update_state(seconds)
		_playback.push_buffer(render(n))
		cost_percent = lerpf(cost_percent, (Time.get_ticks_usec() - start) / (seconds * 10000.0), 0.05)
	if _info != null:
		_info.text = "drivetrain %5d rpm   gear %s\nsound      %5d rpm   firing %d Hz   load %.2f\nsound CPU  %.1f%% of a core   peak %.2f   dropouts %d%s" % [
			truck.engine_rpm, "R" if truck.gear < 0 else str(truck.gear), rpm, rpm / 15.0, load_now,
			cost_percent, peak, _playback.get_skips(), "   MUTED" if muted else ""]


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
				_info.position = Vector2(16, 350)
				layer.add_child(_info)
				add_child(layer)
