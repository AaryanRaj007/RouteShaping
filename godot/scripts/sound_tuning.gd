## Sound mix in one place. Edit scenes/sound_tuning.tres in the Inspector, or listen
## and watch the gains in scenes/sound_lab.tscn. The character of the loops themselves
## (firing order, exhaust pipe, filters, noise) is set in tools/render_engine_audio.py.
extends Resource

## Use the old live-synthesised engine instead of the rendered loops.
@export var use_procedural_engine := false

@export_group("Mix")
## Everything.
@export_range(0.0, 1.0) var master := 0.8
## Engine loops.
@export var engine := 0.9
## Tire noise (loud with speed and slip).
@export var tires := 0.55
## Landing thud after being airborne.
@export var thud := 1.0
## Suspension clunk on fast compression or extension.
@export var clunk := 0.7
## Wind (rises with speed squared).
@export var wind := 0.35
## Exhaust pops.
@export var pops := 0.6

@export_group("Engine pitch")
## Drivetrain RPM (x) to heard RPM (y), for hard acceleration. Edit the points in the
## Inspector. Heard rpm 800..4500 matches the rendered loops.
@export var rpm_curve: Curve
## How much of the curve (above idle) is heard when not accelerating hard: lower = a
## more relaxed cruise and top speed. 1 = ignore load.
@export_range(0.0, 1.0) var cruise_pitch := 0.65
## Acceleration that counts as "hard" (full pitch and full on-throttle tone), m/s^2.
@export var hard_accel := 4.0
## On-throttle share of the tone when the throttle is held but the truck isn't
## accelerating (the rest is the darker off-throttle loops).
@export_range(0.0, 1.0) var cruise_load := 0.35
## Deep idle-loop layer under the engine while cruising.
@export var cruise_rumble := 0.5
## How fast heard RPM rises and falls, 1/s.
@export var rpm_rise := 9.0
@export var rpm_fall := 2.5
## Heard RPM multiplier at the middle of a gear change (the short drop), and its length, s.
@export var shift_dip := 0.82
@export var shift_dip_seconds := 0.25
## No loop is pitched outside this range of its own recording.
@export var pitch_min := 0.7
@export var pitch_max := 1.42

@export_group("Engine volume")
## Loudness of the off-throttle loops relative to on-throttle.
@export var off_throttle_level := 0.7
## Loudness at idle relative to high revs.
@export var idle_level := 0.75

@export_group("Lift-off burble")
## Pops start when the throttle closes above this DRIVETRAIN RPM (not the heard one).
@export var pop_min_drive_rpm := 4000.0
## How long the burble lasts, s, and how many pops per second.
@export var burble_seconds := 0.9
@export var pops_per_second := 11.0

@export_group("Suspension and tires")
## Wheel travel speed that starts a clunk, m/s.
@export var clunk_rate := 1.6
## Tire loop pitch at standstill and at 30 m/s.
@export var tire_pitch_slow := 0.75
@export var tire_pitch_fast := 1.1

@export_group("Old procedural engine only")
## How fast the old engine follows the drivetrain, 1/s.
@export var rpm_response := 8.0
## 0 = even firing, 1 = very lumpy idle.
@export_range(0.0, 1.0) var idle_lumpiness := 1.0
## Chance per second of a decel pop with the throttle closed above 1800 rpm.
@export var burble_rate := 9.0
## Audio buffered ahead, s. Raise it if you hear crackles.
@export var buffer_seconds := 0.1
