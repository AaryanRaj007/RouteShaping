## Graphics quality, the one place for it. G cycles Low / Medium / High. The chase
## camera creates this in the interactive game only, so headless runs never touch it.
extends Node

## lines: 3D picture height in pixels (0 = the window's own); the UI stays sharp.
## light: Terrain3D's lightweight shader instead of the full one (the main cost).
const LEVELS := [
	{"name": "Low", "lines": 720, "light": true, "shadows": false, "atlas": 1024, "distance": 60.0, "splits": DirectionalLight3D.SHADOW_ORTHOGONAL},
	{"name": "Medium", "lines": 1000, "light": true, "shadows": true, "atlas": 2048, "distance": 100.0, "splits": DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS},
	{"name": "High", "lines": 0, "light": false, "shadows": true, "atlas": 4096, "distance": 200.0, "splits": DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS},
]
const LIGHT_SHADER := "res://addons/terrain_3d/extras/shaders/lightweight.gdshader"

static var level := 1  # kept while the game runs, across scene reloads

var world: Node  # the scene with the sun and terrain


func _ready() -> void:
	get_window().size_changed.connect(apply)
	apply()


func cycle() -> String:
	level = (level + 1) % LEVELS.size()
	apply()
	return "Graphics: %s" % LEVELS[level].name


func apply() -> void:
	var q: Dictionary = LEVELS[level]
	var height := float(get_window().size.y)
	get_viewport().scaling_3d_scale = 1.0 if q.lines == 0 else clampf(q.lines / maxf(height, 1.0), 0.5, 1.0)
	RenderingServer.directional_shadow_atlas_set_size(q.atlas, true)
	for sun: DirectionalLight3D in world.find_children("*", "DirectionalLight3D", true, false):
		sun.shadow_enabled = q.shadows
		sun.directional_shadow_max_distance = q.distance
		sun.directional_shadow_mode = q.splits
	for terrain in world.find_children("*", "Terrain3D", true, false):
		var material = terrain.material
		material.shader_override = load(LIGHT_SHADER) if q.light else null
		material.shader_override_enabled = q.light
