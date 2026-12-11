## Dumps the current mountain (hand edits included) for tools/check_mountain.py:
## one height and one surface id per metre, plus start and summit positions.
extends SceneTree

const HALF := 256


func _initialize() -> void:
	_run()


func _run() -> void:
	var out := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out = a.get_slice("=", 1)
	var scene: Node = load("res://scenes/mountain.tscn").instantiate()
	var spawn: Vector3 = scene.get_node("Truck").position
	var summit: Vector3 = scene.get_node("SummitArea").position
	var terrain: Node = scene.get_node("Terrain3D")
	scene.remove_child(terrain)
	scene.free()
	await process_frame
	root.add_child(terrain)
	await process_frame
	var heights := PackedFloat32Array()
	var surface := PackedByteArray()
	heights.resize(HALF * HALF * 4)
	surface.resize(HALF * HALF * 4)
	var k := 0
	for z in range(-HALF, HALF):
		for x in range(-HALF, HALF):
			var at := Vector3(x, 0, z)
			var h: float = terrain.data.get_height(at)
			heights[k] = 0.0 if is_nan(h) else h
			var tex: Vector3 = terrain.data.get_texture_id(at)
			surface[k] = 0 if is_nan(tex.x) else clampi(int(tex.y if tex.z > 0.5 else tex.x), 0, 3)  # as truck.gd reads it
			k += 1
	FileAccess.open(out + "/height.bin", FileAccess.WRITE).store_buffer(heights.to_byte_array())
	FileAccess.open(out + "/surface.bin", FileAccess.WRITE).store_buffer(surface)
	FileAccess.open(out + "/meta.json", FileAccess.WRITE).store_string(JSON.stringify(
		{"spawn": [spawn.x, spawn.z], "summit": [summit.x, summit.z]}))
	quit()
