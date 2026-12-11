## Second half of tools/gen_mountain.py (run that, not this): imports the heights
## and texture paint into terrain_data/mountain and writes scenes/mountain.tscn.
extends SceneTree

const DATA := "res://terrain_data/mountain"
const SCENE := "res://scenes/mountain.tscn"
const TEX := "res://assets/terrain_textures/"
const MAP := 512
const HALF := 256
const SUMMIT_RADIUS := 6.0
const FLAG_HEIGHT := 15.0  # keep equal to tools/check_mountain.py

var _height: Image


func _initialize() -> void:
	_run()


func _run() -> void:
	var source := ""
	var force := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--in="):
			source = a.get_slice("=", 1)
		force = force or a == "--force"
	var meta = JSON.parse_string(FileAccess.get_file_as_string(source + "/meta.json"))
	if DirAccess.dir_exists_absolute(DATA) and not DirAccess.get_files_at(DATA).is_empty():
		if not force:
			printerr(DATA + " exists. Add --force to move it aside.")
			quit(1)
			return
		var n := 1
		while DirAccess.dir_exists_absolute("%s_backup_%d" % [DATA, n]):
			n += 1
		DirAccess.rename_absolute(DATA, "%s_backup_%d" % [DATA, n])
		print("old terrain moved to %s_backup_%d" % [DATA, n])
	DirAccess.make_dir_recursive_absolute(DATA)
	_height = Image.create_from_data(MAP, MAP, false, Image.FORMAT_RF, FileAccess.get_file_as_bytes(source + "/height.bin"))
	var control := Image.create_from_data(MAP, MAP, false, Image.FORMAT_RF, FileAccess.get_file_as_bytes(source + "/control.bin"))
	await process_frame
	var terrain := _terrain_node()
	root.add_child(terrain)
	await process_frame
	terrain.data.import_images([_height, control, null], Vector3(-HALF, 0, -HALF), 0.0, 1.0)
	terrain.data.save_directory(DATA)
	_build_scene(Vector2(meta.spawn[0], meta.spawn[1]), Vector2(meta.summit[0], meta.summit[1]))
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


func _ground(at: Vector2) -> Vector3:
	return Vector3(at.x, _height.get_pixel(int(at.x) + HALF, int(at.y) + HALF).r, at.y)


func _build_scene(spawn: Vector2, summit: Vector2) -> void:
	var scene := Node3D.new()
	scene.name = "Mountain"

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
	sun.rotation_degrees = Vector3(-42, -35, 0)  # from the side, so ridges and gullies show
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 200.0
	_add(scene, sun, "Sun")
	var terrain := _terrain_node()
	_add(scene, terrain, "Terrain3D")

	var way := summit - spawn
	var facing := Basis(Vector3.UP, atan2(way.x, way.y))  # +Z towards the summit
	var spawn_at := Transform3D(facing, _ground(spawn))
	var truck: Node3D = load("res://scenes/truck.tscn").instantiate()
	truck.transform = spawn_at.translated(Vector3(0, 0.9, 0))  # ride height
	_add(scene, truck, "Truck")

	var box := BoxShape3D.new()
	box.size = Vector3(14, 8, 14)
	var spawn_area := _area(scene, "SpawnArea", box, spawn_at, 3.0)
	var cylinder := CylinderShape3D.new()
	cylinder.radius = SUMMIT_RADIUS
	cylinder.height = 8.0
	var goal := _area(scene, "SummitArea", cylinder, Transform3D(facing, _ground(summit)), 2.0)
	var pole := CylinderMesh.new()
	pole.top_radius = 0.3
	pole.bottom_radius = 0.4
	pole.height = FLAG_HEIGHT + 3.0
	_mesh(goal, "Pole", pole, Color(0.95, 0.95, 0.95), Vector3(0, pole.height * 0.5, 0))
	var flag := BoxMesh.new()
	flag.size = Vector3(7.0, 4.0, 0.15)
	_mesh(goal, "Flag", flag, Color(1.0, 0.12, 0.05), Vector3(-3.7, FLAG_HEIGHT, 0))  # faces the start

	var hud := CanvasLayer.new()
	_add(scene, hud, "HUD")
	var speed := _label("0 km/h", Vector2(16, 12), 32)
	_add(hud, speed, "Speed", scene)
	var help := _label("W/S or arrows: throttle / brake-reverse   A/D: steer   Space: brake\nR: flip upright   Backspace: back to start   C: camera   F3: wheels   F5: line to summit + slope", Vector2(16, 56), 16)
	_add(hud, help, "Help", scene)

	var camera := Camera3D.new()
	camera.set_script(load("res://scripts/chase_camera.gd"))
	camera.far = 1500.0
	camera.current = true
	camera.target = truck
	camera.speed_label = speed
	camera.transform = spawn_at.translated(Vector3(0, 6, 0) - facing.z * 13.0)
	_add(scene, camera, "ChaseCamera")

	var laps := Node.new()
	laps.set_script(load("res://scripts/lap_manager.gd"))
	laps.truck = truck
	laps.spawn_area = spawn_area
	laps.goal_area = goal
	laps.records_path = "user://mountain_records.json"
	laps.map_half_size = float(HALF)
	_add(scene, laps, "LapManager")
	var times := CanvasLayer.new()
	times.set_script(load("res://scripts/track_hud.gd"))
	times.laps = laps
	times.summit = goal
	_add(scene, times, "TrackHUD")
	var debug := Node.new()
	debug.set_script(load("res://scripts/summit_debug.gd"))
	debug.truck = truck
	debug.summit = goal
	debug.terrain = terrain
	_add(scene, debug, "SummitDebug")

	var packed := PackedScene.new()
	var err := packed.pack(scene)
	assert(err == OK)
	err = ResourceSaver.save(packed, SCENE)
	assert(err == OK)
	print("mountain scene saved: ", SCENE)
	scene.free()


func _add(parent: Node, node: Node, name: String, owner: Node = null) -> void:
	node.name = name
	parent.add_child(node)
	node.owner = owner if owner else parent


## Areas only mark places for the lap manager, which tests the truck position itself.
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


## Unshaded, so the flag keeps its colour from across the map.
func _mesh(parent: Node, name: String, mesh: Mesh, color: Color, at: Vector3) -> void:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = at
	_add(parent, mi, name, parent.owner)


func _label(text: String, at: Vector2, size: int) -> Label:
	var label := Label.new()
	label.position = at
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_constant_override("outline_size", 6)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.text = text
	return label
