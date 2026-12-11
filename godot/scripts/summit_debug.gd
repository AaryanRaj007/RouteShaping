## F5: a faint line from the truck to the summit, and the slope of the ground under
## the truck. Off by default; creates nothing until pressed, and nothing headless.
extends Node

@export var truck: RigidBody3D
@export var summit: Area3D
@export var terrain: Node3D  # Terrain3D

var _line: MeshInstance3D
var _label: Label
var _layer: CanvasLayer


func _ready() -> void:
	set_process(false)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo or event.physical_keycode != KEY_F5:
		return
	if DisplayServer.get_name() == "headless":
		return
	if _line:
		_line.queue_free()
		_layer.queue_free()
		_line = null
		set_process(false)
		return
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(1.0, 0.9, 0.2, 0.35)
	mat.no_depth_test = true  # visible through ridges
	_line = MeshInstance3D.new()
	_line.mesh = ImmediateMesh.new()
	_line.material_override = mat
	add_child(_line)
	_layer = CanvasLayer.new()
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 20)
	_label.add_theme_constant_override("outline_size", 6)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.anchor_right = 1.0
	_label.anchor_top = 1.0
	_label.anchor_bottom = 1.0
	_label.offset_top = -80.0
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_layer.add_child(_label)
	add_child(_layer)
	set_process(true)


func _process(_delta: float) -> void:
	var from := truck.global_position + Vector3.UP * 2.5
	var mesh := _line.mesh as ImmediateMesh
	mesh.clear_surfaces()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	mesh.surface_add_vertex(from)
	mesh.surface_add_vertex(summit.global_position + Vector3.UP * 2.0)
	mesh.surface_end()
	# Ground slope over about one truck length, split along and across the truck.
	var forward := (truck.global_basis.z * Vector3(1, 0, 1)).normalized()
	var side := forward.cross(Vector3.UP)
	var up := _rise(truck.global_position, forward)
	var across := _rise(truck.global_position, side)
	_label.text = "ground slope %.0f°   (ahead %+.0f°, sideways %.0f°)" % [
		rad_to_deg(atan(Vector2(up, across).length())), rad_to_deg(atan(up)), absf(rad_to_deg(atan(across)))]


func _rise(at: Vector3, direction: Vector3) -> float:
	var data = terrain.data
	return (data.get_height(at + direction * 2.0) - data.get_height(at - direction * 2.0)) / 4.0
