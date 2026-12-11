## Every monster-truck handling value in one place.
## Edit scenes/truck_tuning.tres in the Inspector (double-click it in the FileSystem dock).
## Units: meters, kilograms, seconds, newtons, newton-meters, RPM.
extends Resource

enum Diff { OPEN, LOCKED, LIMITED_SLIP }
enum WheelCast { RAY, CYLINDER }

@export_group("Physics version")
## "classic": the physics every champion up to mountain_v7 was trained on (scenes/truck_tuning.tres).
## "pro_v1": scenes/truck_tuning_pro.tres, the same truck with the pro switches below on.
## Every switch off = that part exactly as classic. Changelog: docs/physics.md.
@export var physics_version := "classic"
## Pro 1: softer coil with a cubic rise, F = pro_spring_rate * x + spring_cubic * x^3 above ride
## height (the gas charge, helper spring, bump stop and dampers stay as they are).
@export var pro_progressive_spring := false
## Coil rate at ride height with pro_progressive_spring, N/m.
@export var pro_spring_rate := 40000.0
## Cubic term, N/m^3: +spring_cubic * x^3 for compression x above ride height.
@export var spring_cubic := 560000.0
## N/m on the extension side (c < 0); 0 = pro_spring_rate. The soft coil alone let the front
## droop to its limit on steep climbs and lose drive.
@export var pro_droop_rate := 64000.0  # = classic spring_rate: climbs as classic
## Pro 2: the wheels' spin is reacted by the chassis, -I_wheel * alpha about each axle:
## braking in the air pitches the nose down, revving pitches it up.
@export var pro_wheel_reaction := false
## Pro 2b: spin angular momentum: turning the body or steering a spinning wheel needs a
## torque, -I_wheel * omega * d(axle)/dt, which the chassis feels (gyroscopic roll in turns).
@export var pro_wheel_gyro := false
## Pro 3: tire vertical squish: a spring-damper in series with the shock, between ground
## and hub, F = static load + tire_stiffness * x + tire_damping * dx/dt (x from static).
@export var pro_tire_squish := false
## Low-pressure (8-12 psi) 66 in tire, N/m (static squish 5-6 cm).
@export var tire_stiffness := 180000.0
## N per m/s. 2000 was a pogo stick: hard landings bounced 0.35 m and hit harder than classic.
@export var tire_damping := 20000.0
## Squish past the static squish before the rim takes the load, m (sidewall about 0.5 m).
## 0.12 ran out on hard landings (11 g at 7 m/s); 0.20 lands at 5.4 g, classic 8.8 g.
@export var tire_max_deflection := 0.20
## Pro 6: solid axles: each axle's two tire casts tilt with the axle roll
## asin((y_left - y_right) / track) instead of staying level with the body.
@export var pro_solid_axle := false

@export_group("Body")
@export var mass := 4000.0
## Gravity on the truck, m/s^2. 9.81 is real. The one place to change it: the truck's
## gravity_scale and the suspension preload both follow it (ride height stays put).
## Anything else that needs gravity (AI observations) reads this. Not the MODDED knob.
@export var gravity := 9.81
## Center of mass height above flat ground when the truck sits at ride height.
@export var center_of_mass_height := 1.2
## Center of mass ahead (+) of the midpoint between the axles (wheelbase is 3.52 m).
@export var center_of_mass_forward := 0.15
## Rotational inertia about the truck's X (pitch), Y (yaw), Z (roll) axes, kg m^2.
@export var inertia := Vector3(11000, 12500, 5500)
## Drag coefficient x frontal area, m^2. Drag force = 0.5 * 1.2 * this * speed^2.
@export var drag_area := 3.0
## Continuous collision detection. Off: at 35 m/s the truck moves 0.6 m per step, less than
## its thinnest collider (0.85 m), and CCD costs ~16 us/step (tests/bench.gd).
@export var continuous_collision := false

@export_group("Suspension (per wheel)")
## Coilover + nitrogen shock. At ride height: same 64000 N/m rate and 5600/7200
## damping as before. The gas, helper, blow-off and bump stop act on big hits and deep droop.
## Spring rate at ride height, N/m. Was 16 x 4000 kg = 64000 in the VehicleBody3D version.
@export var spring_rate := 64000.0
## Nitrogen charge: extra force that grows like a gas spring (p V^1.3 = const) as the
## shock compresses. Adds no rate at ride height, +7% at 5 cm, +17% at 10 cm,
## 2.3x the rate at full bump (30 cm). 0 = off.
@export var gas_force := 9800.0
## Effective gas column length, m. Shorter = more progressive. Must be > max_compression.
@export var gas_column := 0.6
## Droop beyond which the main coil goes slack and the soft helper spring keeps
## pushing the wheel down, so it stays on the ground over holes. m below ride height.
@export var helper_droop := 0.10
## Coil rate past helper_droop, N/m. Set equal to spring_rate to disable the helper.
@export var helper_rate := 16000.0
## Low-speed damping while compressing (bump), N per m/s. Was 1.4 x 4000.
@export var bump_damping := 5600.0
## Shaft speed where the bump valve blows off, m/s. Above it damping drops to bump_damping_high.
@export var bump_blowoff_speed := 0.4
## Damping above the blow-off speed (bump), N per m/s. Equal to bump_damping = no
## blow-off on compression: with 2800 landings hit about twice as hard (gravity_test.gd).
@export var bump_damping_high := 5600.0
## Low-speed damping while extending (rebound), N per m/s. Was 1.8 x 4000.
@export var rebound_damping := 7200.0
## Shaft speed where the rebound valve blows off, m/s.
@export var rebound_blowoff_speed := 0.4
## Damping above the blow-off speed (rebound), N per m/s.
@export var rebound_damping_high := 3600.0
## Max upward wheel travel from ride height. Above ~0.31 m the tires hit the fenders.
## A rigid wheel stop sits 2 cm above this.
@export var max_compression := 0.30
## Max downward wheel travel from ride height (wheels hang this far when airborne).
## Was 0.25. The model's links and shocks are fixed to the body, so more droop only
## shows as a bigger gap under the frame; 0.40 still looks right, 0.55 shows a gap.
@export var max_droop := 0.40
## Last part of compression where the hydraulic bump stop works, m.
@export var bump_stop_length := 0.10
## Bump stop spring force at full compression, N (grows with the square of depth).
@export var bump_stop_force := 100000.0
## Bump stop hydraulic damping at full compression, N per m/s (grows with depth,
## compression only, so it soaks up hard landings instead of bouncing them back).
@export var bump_stop_damping := 15000.0
## Anti-roll bar stiffness, N per m of left/right travel difference.
## Was 20000/15000; halved so one wheel on a bump doesn't lift the other one.
@export var anti_roll_front := 10000.0
@export var anti_roll_rear := 7500.0
## How the wheel finds the ground. CYLINDER sweeps the whole tire (no clipping
## into ramp edges or bumps); RAY is one ray down the middle (cheaper).
@export var wheel_cast: WheelCast = WheelCast.CYLINDER

@export_group("Tires")
@export var wheel_radius := 0.99
@export var wheel_width := 1.1
## Spin inertia of one wheel + tire, kg m^2.
@export var wheel_inertia := 180.0
## Longitudinal slip ratio where grip peaks (0.12 = tire turning 12% faster/slower than the ground).
@export var peak_slip_ratio := 0.12
## Slip angle where cornering grip peaks, degrees.
@export var peak_slip_angle_deg := 9.0
## Grip when fully sliding, as a fraction of peak grip (the falloff after the peak).
@export var slide_grip_ratio := 0.75
## Below this speed (m/s) slip is computed against this speed, so the truck parks without jitter.
@export var low_speed_slip_speed := 1.5
## Multiplies every surface's grip. Quick way to make the truck grippier or looser.
@export var grip_scale := 1.0

@export_group("Surfaces")
## Peak friction coefficient per surface. Surface comes from a collider's
## "surface" metadata (0 dirt, 1 grass, 2 rock, 3 mud); untagged = dirt.
## Dirt is the base for a tire without lugs: 0.739 x tread (1 + 0.30 x 0.5) = 0.85, the
## value dirt had before treads, so driving on it is unchanged.
@export var grip_dirt := 0.739
@export var grip_grass := 0.65
@export var grip_rock := 1.0
@export var grip_mud := 0.45
## Rolling resistance coefficient per surface (force = this x wheel load).
@export var rolling_dirt := 0.03
@export var rolling_grass := 0.035
@export var rolling_rock := 0.015
@export var rolling_mud := 0.15

@export_group("Tread (lugs)")
## Effective grip = surface grip x (1 + bite x softness x lug_depth / 0.07),
## forward and sideways separately (friction ellipse). lug_depth 0 = no tread.
@export var lug_depth_front := 0.07
@export var lug_depth_rear := 0.07
## Extra drive/brake grip in full-softness ground (mud).
@export var tread_bite_long_front := 0.30
@export var tread_bite_long_rear := 0.30
## Extra sideways grip in full-softness ground.
@export var tread_bite_lat_front := 0.22
@export var tread_bite_lat_rear := 0.22
## How far lugs sink into each surface, 1 = mud. Below 0: hard ground, lugs squirm.
@export var softness_dirt := 0.5
@export var softness_grass := 0.6
@export var softness_rock := -0.1
@export var softness_mud := 1.0
## Ground softer than dirt peaks at more slip (lugs shear it): +this fraction in mud.
@export var tread_soft_slip := 0.6
## Added rolling resistance in mud from the lugs digging in.
@export var tread_mud_rolling := 0.02

@export_group("Engine")
## Engine torque (Nm, y) vs RPM (x). Edit the curve in the Inspector.
@export var torque_curve: Curve
## Idle speed. 800 so the idle sound (which follows this) is a lumpy V8 idle.
@export var idle_rpm := 800.0
@export var redline_rpm := 7000.0
## Torque converter: with the truck held still, full throttle revs the engine to this.
@export var stall_rpm := 2800.0
## Engine braking torque at redline with throttle off, Nm (scales down with RPM).
@export var engine_brake_torque := 150.0
## Fraction of engine torque that reaches the wheels.
@export var drivetrain_efficiency := 0.88

@export_group("Gearbox")
## Forward gear ratios, first to top. Wheel torque = engine torque x gear x final drive x efficiency.
@export var gear_ratios := PackedFloat32Array([2.48, 1.48, 1.0])
@export var reverse_ratio := 2.08
@export var final_drive := 23.0
## Automatic shifting: up above this RPM, down below shift_down_rpm.
@export var shift_up_rpm := 6500.0
@export var shift_down_rpm := 3200.0
## Shift points at light throttle (full throttle uses the two above; in between blends).
## Cruising upshifts early, flooring it holds gears and kicks down as before.
@export var shift_up_light_rpm := 3500.0
@export var shift_down_light_rpm := 1800.0
## No drive torque for this long during a shift, s.
@export var shift_time := 0.25

@export_group("Differentials (4x4)")
@export var front_diff: Diff = Diff.LIMITED_SLIP
@export var center_diff: Diff = Diff.LIMITED_SLIP
@export var rear_diff: Diff = Diff.LIMITED_SLIP
## Share of drive torque the center diff sends to the front axle.
@export var front_torque_share := 0.45
## Limited-slip: locking torque always available, Nm.
@export var lsd_preload := 800.0
## Limited-slip: extra locking torque per Nm of torque going into the diff.
@export var lsd_bias := 0.5

@export_group("Traction and hold")
## Cuts a wheel's engine torque when it would spin past tc_slip x its peak-grip slip.
## Off: full throttle in 1st spins the wheels at several times road speed, which loses
## drive grip and almost all sideways grip.
@export var traction_control := true
@export var tc_slip := 1.0
## Center diff locks while the truck is pitched or rolled more than this, degrees:
## torque then follows the weight on each axle. 90 = never.
@export var center_lock_slope_deg := 10.0
## Static friction: with no throttle and moving slower than this (m/s), each tire sticks
## to its spot on the ground, up to the grip it has. Stops creeping and sliding on slopes.
@export var hold_speed := 0.35
## Spring and damper of a stuck tire, N/m and N per m/s per wheel. Stiffness 0 = off.
@export var hold_stiffness := 350000.0
@export var hold_damping := 38000.0

@export_group("Brakes")
## Max brake torque per wheel, Nm.
@export var brake_torque_front := 12000.0
@export var brake_torque_rear := 4500.0

@export_group("Steering (4-wheel)")
## Front wheel max angle. Above ~12 deg the front tires clip into the frame (4 cm at 20 deg).
@export var max_steer_front_deg := 12.0
## Rear wheels steer opposite the fronts at low speed (tighter turns).
@export var max_steer_rear_deg := 10.0
## Rear steering fades to zero at this speed, m/s.
@export var rear_steer_fade_speed := 15.0
## Front steering limit at steer_reference_speed, as a fraction of max.
@export var high_speed_steer_factor := 0.5
@export var steer_reference_speed := 30.0
## How fast the wheels turn toward the target angle, deg/s.
@export var steer_rate_deg := 60.0

