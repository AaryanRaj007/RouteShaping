## Packs ambientCG downloads into the two textures Terrain3D wants per ground type
## (albedo + height in alpha, normal + roughness in alpha), and writes the assets
## and material resources used by scenes/track.tscn. Run once:
##   tools/godot --headless --path godot -s res://tools/make_textures.gd -- --source=<folder with the jpg maps>
extends SceneTree

const OUT := "res://assets/terrain_textures/"
## Order = texture id = surface id in truck.gd.  [name, ambientCG id, tint, roughness scale, UV scale]
const SETS := [
	["dirt", "Ground067", Color(1, 1, 1), 1.0, 0.25],
	["grass", "Grass004", Color(1, 1, 1), 3.2, 0.25],  # the map is far too glossy
	["rock", "Rock030", Color(1.25, 1.22, 1.18), 1.0, 0.15],
	["mud", "Ground048", Color(0.8, 0.76, 0.7), 0.55, 0.25],  # darker and shinier: wet
]


func _initialize() -> void:
	var source := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--source="):
			source = a.get_slice("=", 1).path_join("")
	assert(source != "", "pass -- --source=<folder>")
	var assets := Terrain3DAssets.new()
	for id in SETS.size():
		var s: Array = SETS[id]
		var base: String = source + s[1] + "_1K-JPG_"
		var albedo := _pack(base + "Color.jpg", base + "Displacement.jpg", s[2], 1.0, false)
		var normal := _pack(base + "NormalGL.jpg", base + "Roughness.jpg", Color.WHITE, s[3], true)
		var asset := Terrain3DTextureAsset.new()
		asset.name = s[0]
		asset.id = id
		asset.albedo_texture = _save(albedo, s[0] + "_albedo_height.res")
		asset.normal_texture = _save(normal, s[0] + "_normal_rough.res")
		asset.uv_scale = s[4]
		assets.set_texture(id, asset)
	print("assets ", ResourceSaver.save(assets, OUT + "assets.tres"))
	var material := Terrain3DMaterial.new()
	material.world_background = 0  # none: nothing drawn beyond the course
	material.auto_shader = false   # every pixel is painted by make_track.gd
	print("material ", ResourceSaver.save(material, OUT + "material.tres"))
	quit()


## RGB from one map (tinted), alpha from the red channel of another.
func _pack(rgb_path: String, alpha_path: String, tint: Color, alpha_scale: float, normal: bool) -> Image:
	var rgb := Image.load_from_file(rgb_path)
	var alpha := Image.load_from_file(alpha_path)
	rgb.convert(Image.FORMAT_RGBA8)
	alpha.convert(Image.FORMAT_RGBA8)
	var data := rgb.get_data()
	var extra := alpha.get_data()
	for i in range(0, data.size(), 4):
		if tint != Color.WHITE:
			data[i] = mini(int(data[i] * tint.r), 255)
			data[i + 1] = mini(int(data[i + 1] * tint.g), 255)
			data[i + 2] = mini(int(data[i + 2] * tint.b), 255)
		data[i + 3] = mini(int(extra[i] * alpha_scale), 255)
	var out := Image.create_from_data(rgb.get_width(), rgb.get_height(), false, Image.FORMAT_RGBA8, data)
	out.generate_mipmaps(normal)
	var err := out.compress(Image.COMPRESS_BPTC, Image.COMPRESS_SOURCE_GENERIC)
	assert(err == OK, "texture compression failed")
	return out


func _save(image: Image, name: String) -> Texture2D:
	var tex := ImageTexture.create_from_image(image)
	var err := ResourceSaver.save(tex, OUT + name, ResourceSaver.FLAG_COMPRESS)
	assert(err == OK)
	tex.take_over_path(OUT + name)
	return tex
