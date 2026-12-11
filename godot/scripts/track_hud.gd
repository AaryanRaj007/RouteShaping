## Lap times on screen. Reads the lap manager; the lap manager knows nothing about this.
extends CanvasLayer

const PhysicsSelect = preload("res://scripts/physics_select.gd")
const LapManager = preload("res://scripts/lap_manager.gd")
const Ghost = preload("res://scripts/ghost.gd")

@export var laps: LapManager
@export var summit: Area3D  ## optional: adds altitude and distance to it
@export var ghost: Ghost    ## optional (ghost.gd): the gap to the PB ghost (and the next one ahead) under the lap time

var _times := Label.new()
var _gap := Label.new()
var _message := Label.new()
var _message_left := 0.0


func _ready() -> void:
	# Full-width labels, aligned inside: stays put however long the text is.
	_style(_times, 24)
	_times.anchor_right = 1.0
	_times.offset_right = -16.0
	_times.offset_top = 12.0
	_times.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_style(_gap, 24)
	_gap.anchor_right = 1.0
	_gap.offset_right = -16.0
	_gap.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_style(_message, 48)
	_message.anchor_right = 1.0
	_message.offset_top = 90.0
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	laps.finished.connect(func(t, pb): _show(("NEW PB  " if pb else "Finished  ") + clock(t) + "  (%s start)" % laps.category,
		Color.GOLD if pb else Color.WHITE))
	laps.aborted.connect(func(reason): _show("No time: " + reason, Color.ORANGE_RED))
	if is_instance_valid(ghost):
		ghost.show_changed.connect(func(text): _show(text, Color.WHITE))
	laps.checkpoint_passed.connect(func(i): _show("Checkpoint %d / %d  %s" % [i + 1, laps.checkpoints.size(), clock(laps.time)], Color.WHITE))


func _process(delta: float) -> void:
	var gap: float = ghost.gap if is_instance_valid(ghost) else NAN  # the ghost frees itself in headless runs
	_gap.visible = not is_nan(gap)
	# Two record categories (lap_manager.gd): the lap counts in the one shown after "Start".
	var text := "Time %s\n%sStart: %s\nLast %s\nPB standard %s\nPB back edge %s\nAttempt %d\nPhysics %s (F8: switch)" % [
		clock(laps.time) if laps.running else "--", "\n" if _gap.visible else "", laps.pending_category(),
		clock(laps.last_time), clock(laps.best[LapManager.STANDARD]), clock(laps.best[LapManager.BACK_EDGE]), laps.attempts, PhysicsSelect.version()]
	if _gap.visible:  # on the line kept free under the lap time
		_gap.text = "%+.2f s" % gap
		if not is_nan(ghost.gap_next):  # the ghost just ahead, when it is not the PB
			_gap.text = "#%d %+.2f s   PB %+.2f s" % [ghost.next_rank, ghost.gap_next, gap]
		_gap.add_theme_color_override("font_color", Color(1, 0.3, 0.25) if gap > 0.0 else Color(0.3, 1, 0.4))
		_gap.offset_top = _times.offset_top + _times.get_line_height() + _times.get_theme_constant("line_spacing")
	if laps.checkpoints:
		text += "\nCheckpoint %d / %d" % [laps.next_checkpoint, laps.checkpoints.size()]
	if summit:
		var at: Vector3 = laps.truck.global_position
		text += "\nAltitude %+d m\nSummit %d m" % [roundi(at.y - laps.spawn_origin().y), roundi(at.distance_to(summit.global_position))]
	_times.text = text
	_message_left -= delta
	_message.visible = _message_left > 0.0


static func clock(t: float) -> String:
	return "--" if t <= 0.0 else "%d:%05.2f" % [int(t / 60.0), fmod(t, 60.0)]


## F8: the other physics version. The scene reloads (the truck takes that version's tuning,
## records and ghosts are that version's files); --physics=pro on the command line starts in pro.
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F8:
		PhysicsSelect.set_version(PhysicsSelect.CLASSIC if PhysicsSelect.version() == PhysicsSelect.PRO else PhysicsSelect.PRO)
		get_tree().reload_current_scene()


func _show(text: String, color: Color) -> void:
	_message.text = text
	_message.add_theme_color_override("font_color", color)
	_message_left = 3.0


func _style(label: Label, size: int) -> void:
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_constant_override("outline_size", 6)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	add_child(label)
