## Visual fixes to each loaded copy of the truck model. The GLB file itself is never changed.
## Used by truck.gd (the player, AI and replay truck), ghost.gd (ghost copies) and
## swarm_view.gd (the red record truck). Visual only: no physics reads these meshes.
extends RefCounted

const BEAM_MESH := "lights_position_front_and_back_glows_*"
const BEAM_CARDS := 36  # 2 headlight beams + 4 roof light-bar beams, 6 crossed cards each
const CARD_TRIANGLES := 2  # each card is one flat quad; every real lamp piece has 22 or more

static var _clean: Mesh = null  # built once, shared by every copy


## Removes the light-beam cards from the front-and-back light mesh. They were meant as
## see-through glow, but they import as opaque, so they showed as dark slabs sticking out
## of the headlights and stacked on the roof. The lamp lenses in the same mesh stay.
static func strip_light_beams(model: Node) -> void:
	var mi := model.find_child(BEAM_MESH, true, false) as MeshInstance3D
	if mi == null:  # the stand-in model has no light-beam cards
		return
	if _clean == null:
		_clean = _without_cards(mi.mesh)
	mi.mesh = _clean


## The mesh minus its separate pieces of CARD_TRIANGLES triangles.
static func _without_cards(mesh: Mesh) -> Mesh:
	var out := ArrayMesh.new()
	var removed := 0
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		# Pieces: triangles joined by shared vertices (vertices at the same spot count as shared).
		var parent := PackedInt32Array()
		parent.resize(v.size())
		var at := {}
		for i in v.size():
			parent[i] = i
			var k := v[i].snappedf(0.0005)
			if at.has(k):
				_join(parent, i, at[k])
			else:
				at[k] = i
		for t in range(0, idx.size(), 3):
			_join(parent, idx[t], idx[t + 1])
			_join(parent, idx[t], idx[t + 2])
		var count := {}
		for t in range(0, idx.size(), 3):
			var r := _root(parent, idx[t])
			count[r] = count.get(r, 0) + 1
		var keep := PackedInt32Array()
		for t in range(0, idx.size(), 3):
			if count[_root(parent, idx[t])] > CARD_TRIANGLES:
				keep.append_array([idx[t], idx[t + 1], idx[t + 2]])
		for r in count:
			removed += 1 if count[r] <= CARD_TRIANGLES else 0
		arrays[Mesh.ARRAY_INDEX] = keep
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		out.surface_set_material(s, mesh.surface_get_material(s))
	if removed != BEAM_CARDS:
		push_warning("truck_model.gd: removed %d beam cards, expected %d (a different model?)" % [removed, BEAM_CARDS])
	return out


static func _root(p: PackedInt32Array, i: int) -> int:
	while p[i] != i:
		p[i] = p[p[i]]
		i = p[i]
	return i


static func _join(p: PackedInt32Array, a: int, b: int) -> void:
	p[_root(p, a)] = _root(p, b)
