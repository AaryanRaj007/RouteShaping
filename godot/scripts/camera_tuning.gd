## Every camera value in one place. Edit scenes/camera_tuning.tres in the Inspector.
## Positions are in truck space: +X is the truck's left, +Z is forward, meters.
extends Resource

@export_group("Chase")
@export var chase_distance := 13.0
@export var chase_height := 5.5
## How fast the camera catches up over the ground, 1/s.
@export var follow_smoothing := 4.0
## How fast it follows the truck up and down, 1/s. Lower = the camera stays level while
## the truck jumps and drops, so jumps look less floaty. 4 = the old camera.
@export var vertical_smoothing := 2.0
## The camera never lags the truck's height by more than this, m.
@export var max_vertical_lag := 3.0
## Aim this many seconds of travel ahead of the truck. 0 = off.
@export var look_ahead := 0.15
## Aim this far above the truck's origin.
@export var look_height := 2.0

@export_group("Wheel cam (behind the rear left wheel, fixed to the body)")
@export var wheel_pos := Vector3(3.5, 0.1, -5.0)
@export var wheel_look := Vector3(1.4, 0.4, 0.0)

@export_group("Front quarter (ahead of the front left wheel, fixed to the body)")
@export var quarter_pos := Vector3(4.6, 0.3, 5.6)
@export var quarter_look := Vector3(1.0, 0.5, 0.8)

@export_group("Side")
@export var side_distance := 9.5
@export var side_height := 0.6

@export_group("Free orbit (right mouse drag, scroll to zoom)")
@export var orbit_distance := 12.0
@export var orbit_min := 6.0
@export var orbit_max := 40.0
@export var orbit_zoom_step := 1.12
@export var orbit_mouse_speed := 0.005

@export_group("General")
@export var fov := 75.0
## Camera stays at least this far above the ground and in front of walls, m.
@export var ground_clearance := 0.4
## Engine.time_scale while slow motion (V) is on.
@export var slow_motion := 0.3
@export var label_seconds := 2.0
