## Every truck handling value in one place. Edit scenes/truck_tuning.tres in the
## Inspector (double-click it in the FileSystem dock) to tweak.
extends Resource

@export_group("Body")
@export var mass := 4000.0                    ## kg
@export var center_of_mass_up := 0.0          ## m, offset from the body origin, which sits 0.8 m above the ground line.
                                              ## Keep near 0: tire forces act around the origin, so roll_influence only works there.
@export var center_of_mass_forward := 0.0     ## m, + = toward the front

@export_group("Engine and brakes")
@export var engine_force_per_wheel := 6000.0  ## N on every driven wheel
@export var reverse_force_per_wheel := 3000.0
@export var brake_force := 120.0              ## Godot brake units (impulse per step per wheel)
@export var max_speed := 30.0                 ## m/s forward, engine cuts out above this
@export var max_reverse_speed := 8.0          ## m/s
@export var four_wheel_drive := true

@export_group("Steering")
@export var max_steer_deg := 32.0
@export var high_speed_steer_factor := 0.45   ## steering limit at max_speed, as a fraction of max_steer_deg
@export var steer_speed := 2.5                ## rad/s the wheels turn toward the target angle

@export_group("Suspension (per wheel)")
@export var wheel_radius := 0.99              ## matches the GLB tires
@export var suspension_rest_length := 0.75    ## m
@export var suspension_travel := 0.65         ## m of compression allowed
@export var suspension_stiffness := 16.0      ## per kg of truck mass; static sag = 9.8 / (4 * stiffness)
@export var suspension_max_force := 200000.0  ## N
@export var damping_compression := 1.4        ## ~0.7 of critical at stiffness 16
@export var damping_relaxation := 1.8

@export_group("Tires")
@export var tire_grip := 2.2                  ## VehicleWheel3D.wheel_friction_slip
@export var roll_influence := 0.3             ## 1 = realistic rollover, lower = more stable
