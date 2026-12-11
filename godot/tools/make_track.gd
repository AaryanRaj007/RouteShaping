## Builds the track1 course from a seed: Terrain3D heightmap + texture map in
## terrain_data/track1, the path in terrain_data/track1_path.res and scenes/track.tscn.
##   tools/godot --headless --path godot -s res://tools/make_track.gd -- --seed=1
## It refuses to touch an existing course. With --force the old course is moved to
## terrain_data/track1_backup_N first (hand edits are kept there, not in the new one).
extends SceneTree

const DATA := "res://terrain_data/track1"
const PATH_FILE := "res://terrain_data/track1_path.res"
const SCENE := "res://scenes/track.tscn"
const TEX := "res://assets/terrain_textures/"

const MAP := 512          # pixels = metres, one vertex per metre
const HALF := 256
const SHOULDER := 12.0    # m, blend from path edge to natural ground
const REACH := 26.0       # m, how far from the path centre it shapes the ground
const SPAWN_S := 8.0      # m along the path
const GOAL_POINT := 20
const CHECKPOINTS := [5, 10, 15]  # path control points
const CHECKPOINT_RADIUS := 14.0
const BANK_DEG := 11.0

## Path control points: x, z, height, half width. +x east, +z north.
const POINTS := [
	[-45, -162, 0, 5], [10, -166, 0, 5], [75, -158, 1, 4.5], [130, -132, 3, 5], [162, -85, 6, 5],
	[158, -28, 9, 4], [166, 30, 13, 4], [150, 75, 16, 4], [128, 105, 29, 4], [78, 138, 30, 4.5],
	[15, 150, 33, 4.5], [-55, 140, 31, 4], [-108, 105, 27, 4], [-92, 50, 25, 4], [-135, 8, 24, 4],
	[-160, -30, 12, 4.5], [-166, -80, 10, 5], [-135, -122, 4, 5], [-80, -125, 1, 5], [-30, -108, 0, 5],
	[15, -105, 0, 5.5], [50, -105, 0, 5.5],
]
const FIXED := [0, 1, 19, 20, 21]  # not moved by the seed (start and finish)

## Features, placed by control point index (fractions allowed).
const BUMPS := [[4.5, 40.0, 0.18, 6.0], [11.1, 40.0, 0.28, 8.0]]  # at, length, height, wavelength
const RAMPS := [[5.8, 1.1], [15.6, 1.2], [17.7, 0.9]]            # at, height
const ROCKS := [[9.0, 10.0, 0.3]]                                # from, to, roughness height
const BANKS := [[2.6, 4.2]]                                      # from, to
const MUD := [[1.6, 0.0], [12.6, 1.5], [18.3, -2.0]]             # at, metres left of centre
const MUD_RADIUS := 5.0
const MUD_DEPTH := 0.35

var _points := PackedVector3Array()  # path samples every metre, y = height
var _half := PackedFloat32Array()
var _index_s := PackedFloat32Array()  # distance along the path of each control point


func _initialize() -> void:
	_run()


func _run() -> void:
	var seed_value := 1
	var force := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--seed="):
			seed_value = int(a.get_slice("=", 1))
		force = force or a == "--force"
	if DirAccess.dir_exists_absolute(DATA) and not DirAccess.get_files_at(DATA).is_empty():
		if not force:
			printerr(DATA + " exists. Add --force to move it aside and build a new course.")
			quit(1)
			return
		var n := 1
		while DirAccess.dir_exists_absolute("%s_backup_%d" % [DATA, n]):
			n += 1
		DirAccess.rename_absolute(DATA, "%s_backup_%d" % [DATA, n])
		print("old course moved to %s_backup_%d" % [DATA, n])
	DirAccess.make_dir_recursive_absolute(DATA)
	_build_path(seed_value)
	var maps := _build_maps(seed_value)
	await process_frame
	var terrain := _terrain_node()
	root.add_child(terrain)
	await process_frame
	terrain.data.import_images([maps[0], maps[1], null], Vector3(-HALF, 0, -HALF), 0.0, 1.0)
	terrain.data.save_directory(DATA)
	var curve := Curve3D.new()
	for i in range(0, _points.size(), 4):
		curve.add_point(_points[i])
	curve.add_point(_points[_points.size() - 1])
	ResourceSaver.save(curve, PATH_FILE)
	_build_scene(maps[0])
	print("seed %d: path %.0f m, spawn to goal along it %.0f m, height %.1f..%.1f m, steepest path grade %.1f deg" % [
		seed_value, _points.size() - 1, _index_s[GOAL_POINT] - SPAWN_S, _range()[0], _range()[1], _max_grade()])
	quit()


func _terrain_node() -> Node:
	var terrain: Node = ClassDB.instantiate("Terrain3D")
	terrain.name = "Terrain3D"
	terrain.assets = load(TEX + "assets.tres")
	terrain.material = load(TEX + "material.tres")
	terrain.collision_mode = 3  # full, in game: whole map solid, no camera needed (training)
	terrain.collision_layer = 1
	terrain.data_directory = DATA
	return terrain


# --- Path ---------------------------------------------------------------------

func _build_path(seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var ctrl: Array = []
	for i in POINTS.size():
		var jitter := 0.0 if i in FIXED else 7.0
		ctrl.append([Vector2(POINTS[i][0] + rng.randf_range(-jitter, jitter), POINTS[i][1] + rng.randf_range(-jitter, jitter)),
			float(POINTS[i][2]), float(POINTS[i][3])])
	# Catmull-Rom through the control points, then resampled every metre.
	var fine := []  # [pos2, height, half]
	var fine_index := []
	for i in ctrl.size() - 1:
		var a: Vector2 = ctrl[maxi(i - 1, 0)][0]
		var b: Vector2 = ctrl[i][0]
		var c: Vector2 = ctrl[i + 1][0]
		var d: Vector2 = ctrl[mini(i + 2, ctrl.size() - 1)][0]
		fine_index.append(fine.size())
		for k in 100:
			var t := k / 100.0
			var p := 0.5 * (2.0 * b + (c - a) * t + (2.0 * a - 5.0 * b + 4.0 * c - d) * t * t + (3.0 * b - a - 3.0 * c + d) * t * t * t)
			fine.append([p, lerpf(ctrl[i][1], ctrl[i + 1][1], t), lerpf(ctrl[i][2], ctrl[i + 1][2], t)])
	fine_index.append(fine.size())
	fine.append(ctrl[-1])
	var heights := PackedFloat32Array()
	var travelled := 0.0
	var next := 0.0
	var control := 0
	for i in fine.size():
		var step: float = 0.0 if i == 0 else fine[i][0].distance_to(fine[i - 1][0])
		travelled += step
		while control < fine_index.size() and i >= fine_index[control]:
			_index_s.append(travelled)
			control += 1
		while travelled >= next:
			_points.append(Vector3(fine[i][0].x, 0.0, fine[i][0].y))
			heights.append(fine[i][1])
			_half.append(fine[i][2])
			next += 1.0
	# Round off the grade changes.
	for i in _points.size():
		var sum := 0.0
		var count := 0
		for k in range(maxi(i - 5, 0), mini(i + 6, _points.size())):
			sum += heights[k]
			count += 1
		_points[i].y = sum / count


func _s(at: float) -> float:
	var i := int(at)
	return lerpf(_index_s[i], _index_s[mini(i + 1, _index_s.size() - 1)], at - i)


## Unit vector to the driver's left of the path at sample i (ground plan).
func _left(i: int) -> Vector2:
	var a := _points[maxi(i - 2, 0)]
	var b := _points[mini(i + 2, _points.size() - 1)]
	return Vector2(b.z - a.z, a.x - b.x).normalized()


# --- Maps ---------------------------------------------------------------------

func _build_maps(seed_value: int) -> Array:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = 0.016
	var rough := FastNoiseLite.new()
	rough.seed = seed_value + 100
	rough.frequency = 0.28
	# Natural ground: follows the path heights from far away, with a summit in the middle.
	var coarse := Image.create(65, 65, false, Image.FORMAT_RF)
	for cz in 65:
		for cx in 65:
			var p := Vector2(cx * 8 - HALF, cz * 8 - HALF)
			var sum := 0.0
			var weight := 0.0
			for i in range(0, _points.size(), 8):
				var d := p.distance_squared_to(Vector2(_points[i].x, _points[i].z)) + 100.0
				var w := 1.0 / (d * d)
				sum += w * _points[i].y
				weight += w
			coarse.set_pixel(cx, cz, Color(sum / weight, 0, 0))
	coarse.resize(MAP + 1, MAP + 1, Image.INTERPOLATE_CUBIC)

	# Nearest path sample per pixel, only close to the path.
	var near_d := PackedFloat32Array()
	var near_i := PackedInt32Array()
	near_d.resize(MAP * MAP)
	near_d.fill(1e9)
	near_i.resize(MAP * MAP)
	var r := int(REACH)
	for i in _points.size():
		var px := roundi(_points[i].x) + HALF
		var pz := roundi(_points[i].z) + HALF
		for z in range(maxi(pz - r, 0), mini(pz + r + 1, MAP)):
			for x in range(maxi(px - r, 0), mini(px + r + 1, MAP)):
				var d := Vector2(x - HALF - _points[i].x, z - HALF - _points[i].z).length()
				var k := z * MAP + x
				if d < near_d[k]:
					near_d[k] = d
					near_i[k] = i

	var mud := []
	for m in MUD:
		var i := int(_s(m[0]))
		mud.append(Vector2(_points[i].x, _points[i].z) + _left(i) * m[1])

	var height := PackedFloat32Array()
	height.resize(MAP * MAP)
	for z in MAP:
		for x in MAP:
			var k := z * MAP + x
			var p := Vector2(x - HALF, z - HALF)
			var calm := clampf((p.y + 90.0) / 40.0, 0.25, 1.0)  # start and finish side stays flat
			var h := coarse.get_pixel(x, z).r + 24.0 * exp(-p.length_squared() / 2048.0) + noise.get_noise_2d(p.x, p.y) * 5.0 * calm
			var rim := maxf(absf(p.x), absf(p.y)) - 190.0
			if rim > 0.0:
				h += minf(rim * 1.2, 14.0)
			var d := near_d[k]
			if d < REACH:
				var i := near_i[k]
				var s := float(i)
				var half := _half[i]
				var lateral := (p - Vector2(_points[i].x, _points[i].z)).dot(_left(i))
				var road := _points[i].y + _features(s, lateral, half, p, rough)
				h = lerpf(road, h, smoothstep(half, half + SHOULDER, d))
			for spot in [POINTS[0], POINTS[GOAL_POINT]]:  # flat start and finish pads
				var from := p.distance_to(Vector2(spot[0], spot[1]))
				h = lerpf(0.0, h, smoothstep(12.0, 20.0, from))
			for m in mud:
				var from: float = p.distance_to(m)
				if from < MUD_RADIUS:
					h -= MUD_DEPTH * (1.0 - smoothstep(MUD_RADIUS * 0.4, MUD_RADIUS, from))
			height[k] = h

	var control := PackedFloat32Array()
	control.resize(MAP * MAP)
	for z in MAP:
		for x in MAP:
			var k := z * MAP + x
			var p := Vector2(x - HALF, z - HALF)
			var gx := (height[k + 1 if x < MAP - 1 else k] - height[k - 1 if x > 0 else k]) * 0.5
			var gz := (height[k + MAP if z < MAP - 1 else k] - height[k - MAP if z > 0 else k]) * 0.5
			var slope := rad_to_deg(atan(Vector2(gx, gz).length()))
			var base := 1  # grass
			var over := 2  # rock on steep ground
			var blend := smoothstep(27.0, 35.0, slope)
			var d := near_d[k]
			if d < REACH:
				var i := near_i[k]
				var on_path := 1.0 - smoothstep(_half[i] - 0.5, _half[i] + 1.0, d)
				if on_path > 0.0:
					var rocky := false
					for rock in ROCKS:
						rocky = rocky or (i >= _s(rock[0]) and i <= _s(rock[1]))
					base = 2 if blend > 0.5 else 1
					over = 2 if rocky else 0
					if over == base:
						base = 1  # Terrain3D draws black where base == overlay and blend > 0
					blend = on_path
			for m in mud:
				if p.distance_to(m) < MUD_RADIUS:
					base = 3
					over = 3
					blend = 0.0  # same texture twice: any blend renders black
			var word: int = Terrain3DUtil.enc_base(base) | Terrain3DUtil.enc_overlay(over) | Terrain3DUtil.enc_blend(int(blend * 255.0))
			control[k] = Terrain3DUtil.as_float(word)
	return [Image.create_from_data(MAP, MAP, false, Image.FORMAT_RF, height.to_byte_array()),
		Image.create_from_data(MAP, MAP, false, Image.FORMAT_RF, control.to_byte_array())]


## Height added on the path: bumps, jump ramps, rocks and the banked turn.
func _features(s: float, lateral: float, half: float, p: Vector2, rough: FastNoiseLite) -> float:
	var h := 0.0
	for b in BUMPS:
		var into: float = s - _s(b[0])
		if into >= 0.0 and into <= b[1]:
			h += b[2] * 0.5 * (1.0 - cos(TAU * into / b[3]))
	for ramp in RAMPS:
		var into: float = s - _s(ramp[0])
		if into >= 0.0 and into < 10.0:
			h += ramp[1] * pow(into / 9.0, 1.5) if into <= 9.0 else ramp[1] * (10.0 - into)
	for rock in ROCKS:
		var from := _s(rock[0])
		var to := _s(rock[1])
		if s > from and s < to:
			h += rough.get_noise_2d(p.x, p.y) * rock[2] * 1.6 * minf(minf(s - from, to - s) / 6.0, 1.0)
	for bank in BANKS:
		var from := _s(bank[0])
		var to := _s(bank[1])
		if s > from and s < to:
			var i := int(s)
			var ahead := _points[mini(i + 8, _points.size() - 1)] - _points[i]
			var behind := _points[i] - _points[maxi(i - 8, 0)]
			var turn := signf(Vector2(ahead.x, ahead.z).dot(_left(i)) - Vector2(behind.x, behind.z).dot(_left(i)))  # +1 = left turn
			var fade := minf(minf(s - from, to - s) / 15.0, 1.0)
			# Outside of the turn raised: for a left turn that is the right side.
			h += -turn * clampf(lateral, -half - 2.0, half + 2.0) * tan(deg_to_rad(BANK_DEG)) * fade
	return h


func _range() -> Array:
	var lo := INF
	var hi := -INF
	for p in _points:
		lo = minf(lo, p.y)
		hi = maxf(hi, p.y)
	return [lo, hi]


func _max_grade() -> float:
	var worst := 0.0
	for i in range(5, _points.size()):
		worst = maxf(worst, absf(_points[i].y - _points[i - 5].y) / 5.0)
	return rad_to_deg(atan(worst))


# --- Scene --------------------------------------------------------------------

func _build_scene(height: Image) -> void:
	var scene := Node3D.new()
	scene.name = "Track"

	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var world := WorldEnvironment.new()
	world.environment = env
	_add(scene, world, "WorldEnvironment")
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 150.0
	_add(scene, sun, "Sun")
	_add(scene, _terrain_node(), "Terrain3D")

	var ground := func(x: float, z: float) -> float:
		return height.get_pixel(clampi(roundi(x) + HALF, 0, MAP - 1), clampi(roundi(z) + HALF, 0, MAP - 1)).r
	var spawn_i := int(SPAWN_S)
	var spawn_at := _frame(spawn_i, ground)
	var truck: Node3D = load("res://scenes/truck.tscn").instantiate()
	truck.transform = spawn_at
	truck.position.y += 0.9  # ride height
	_add(scene, truck, "Truck")

	var spawn_area := _area(scene, "SpawnArea", _box(Vector3(12, 8, 12)), spawn_at, 3.0)
	_arch(spawn_area, 12.0, "START", Color(0.2, 0.7, 0.25), 6.0)
	var goal_at := _frame(int(_index_s[GOAL_POINT]), ground)
	var goal_area := _area(scene, "GoalArea", _box(Vector3(13, 8, 5)), goal_at, 3.0)
	_arch(goal_area, 13.0, "FINISH", Color(0.85, 0.15, 0.1), 0.0)
	var checks: Array[Area3D] = []
	for n in CHECKPOINTS.size():
		var cylinder := CylinderShape3D.new()
		cylinder.radius = CHECKPOINT_RADIUS
		cylinder.height = 10.0
		var i := int(_index_s[CHECKPOINTS[n]])
		var check := _area(scene, "Checkpoint%d" % (n + 1), cylinder, _frame(i, ground), 3.0)
		_flags(check, _half[i] + 1.5)
		checks.append(check)

	var hud := CanvasLayer.new()
	_add(scene, hud, "HUD")
	var speed := Label.new()
	speed.position = Vector2(16, 12)
	speed.add_theme_font_size_override("font_size", 32)
	speed.add_theme_constant_override("outline_size", 6)
	speed.add_theme_color_override("font_outline_color", Color.BLACK)
	speed.text = "0 km/h"
	_add(hud, speed, "Speed", scene)
	var help := Label.new()
	help.position = Vector2(16, 56)
	help.add_theme_constant_override("outline_size", 5)
	help.add_theme_color_override("font_outline_color", Color.BLACK)
	help.text = "W/S or arrows: throttle / brake-reverse   A/D: steer   Space: brake\nR: flip upright   Backspace: back to start   C: camera   F3: debug overlay"
	_add(hud, help, "Help", scene)

	var camera := Camera3D.new()
	camera.set_script(load("res://scripts/chase_camera.gd"))
	camera.far = 900.0
	camera.current = true
	camera.target = truck
	camera.speed_label = speed
	camera.transform = spawn_at.translated(Vector3(0, 6, 0) - spawn_at.basis.z * 13.0)
	_add(scene, camera, "ChaseCamera")

	var laps := Node.new()
	laps.set_script(load("res://scripts/lap_manager.gd"))
	laps.truck = truck
	laps.spawn_area = spawn_area
	laps.goal_area = goal_area
	laps.checkpoints = checks
	_add(scene, laps, "LapManager")
	var times := CanvasLayer.new()
	times.set_script(load("res://scripts/track_hud.gd"))
	times.laps = laps
	_add(scene, times, "TrackHUD")

	var packed := PackedScene.new()
	var err := packed.pack(scene)
	assert(err == OK)
	print("scene ", ResourceSaver.save(packed, SCENE))
	scene.free()


## Ground-level frame at path sample i, +Z along the driving direction.
func _frame(i: int, ground: Callable) -> Transform3D:
	var d := _points[mini(i + 3, _points.size() - 1)] - _points[maxi(i - 3, 0)]
	var p := _points[i]
	return Transform3D(Basis(Vector3.UP, atan2(d.x, d.z)), Vector3(p.x, ground.call(p.x, p.z), p.z))


func _add(parent: Node, node: Node, name: String, owner: Node = null) -> void:
	node.name = name
	parent.add_child(node)
	node.owner = owner if owner else parent


func _box(size: Vector3) -> BoxShape3D:
	var box := BoxShape3D.new()
	box.size = size
	return box


## Areas are only markers for the lap manager (it tests the truck position itself).
func _area(scene: Node, name: String, shape: Shape3D, at: Transform3D, lift: float) -> Area3D:
	var area := Area3D.new()
	area.monitoring = false
	area.monitorable = false
	area.transform = at
	_add(scene, area, name)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position.y = lift
	_add(area, cs, "Shape", scene)
	return area


func _mesh(parent: Node, name: String, mesh: Mesh, color: Color, at: Vector3) -> void:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = at
	_add(parent, mi, name, parent.owner)


## Two posts and a banner with text. Visual only, no collision.
func _arch(area: Area3D, width: float, text: String, color: Color, ahead: float) -> void:
	for side in [-1.0, 1.0]:
		var post := CylinderMesh.new()
		post.top_radius = 0.3
		post.bottom_radius = 0.3
		post.height = 7.0
		_mesh(area, "Post%s" % ("L" if side > 0 else "R"), post, color, Vector3(side * width * 0.5, 3.5, ahead))
	var banner := BoxMesh.new()
	banner.size = Vector3(width + 0.6, 1.4, 0.3)
	_mesh(area, "Banner", banner, color, Vector3(0, 7.2, ahead))
	for face in [-1.0, 1.0]:
		var label := Label3D.new()
		label.text = text
		label.pixel_size = 0.02
		label.font_size = 64
		label.outline_size = 12
		label.position = Vector3(0, 7.2, ahead + face * 0.17)
		label.rotation.y = 0.0 if face > 0 else PI
		_add(area, label, "Text%s" % ("Back" if face < 0 else "Front"), area.owner)


func _flags(area: Area3D, half: float) -> void:
	for side in [-1.0, 1.0]:
		var tag := "L" if side > 0 else "R"
		var pole := CylinderMesh.new()
		pole.top_radius = 0.1
		pole.bottom_radius = 0.1
		pole.height = 4.5
		_mesh(area, "Pole" + tag, pole, Color(0.9, 0.9, 0.9), Vector3(side * half, 2.25, 0))
		var flag := BoxMesh.new()
		flag.size = Vector3(1.4, 0.9, 0.06)
		_mesh(area, "Flag" + tag, flag, Color(1.0, 0.8, 0.1), Vector3(side * half - side * 0.75, 4.0, 0))
