## Listen to the truck sound without driving: run this scene (F6).
extends Control

const TruckAudio = preload("res://scripts/truck_audio.gd")

var _audio: TruckAudio
var _levels := Label.new()


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return  # no sound outside the interactive game
	_audio = TruckAudio.new()
	add_child(_audio)
	var box := VBoxContainer.new()
	box.position = Vector2(20, 16)
	add_child(box)
	_slider(box, "drivetrain RPM", 800.0, 7000.0, 800.0, func(v): _audio.drive_rpm = v)
	_slider(box, "throttle", 0.0, 1.0, 0.0, func(v): _audio.throttle_load = v)
	_slider(box, "acceleration m/s²", 0.0, 8.0, 0.0, func(v): _audio.accel = v)
	_slider(box, "speed m/s", 0.0, 40.0, 0.0, func(v): _audio.speed = v)
	_slider(box, "tire slip", 0.0, 1.0, 0.0, func(v): _audio.slip = v)
	var surface := OptionButton.new()
	for n in ["dirt", "grass", "rock", "mud"]:
		surface.add_item(n)
	surface.item_selected.connect(func(i): _audio.surface = i)
	box.add_child(surface)
	var buttons := HBoxContainer.new()
	box.add_child(buttons)
	for b in [["Gear shift", func(): _audio.shift()], ["Lift-off pops", func(): _audio.lift_off()],
			["Single pop", func(): _audio.pop()], ["Landing", func(): _audio.land(0.9)],
			["Clunk", func(): _audio.clunk(0.9)], ["Mute", func(): _audio.muted = not _audio.muted]]:
		var button := Button.new()
		button.text = b[0]
		button.pressed.connect(b[1])
		buttons.add_child(button)
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Menlo", "Monaco", "monospace"])
	_levels.add_theme_font_override("font", font)
	_levels.add_theme_font_size_override("font_size", 14)
	box.add_child(_levels)


func _slider(box: Control, title: String, from: float, to: float, value: float, apply: Callable) -> void:
	var row := HBoxContainer.new()
	var name_label := Label.new()
	name_label.text = title
	name_label.custom_minimum_size.x = 130
	var slider := HSlider.new()
	slider.min_value = from
	slider.max_value = to
	slider.step = (to - from) / 200.0
	slider.value = value
	slider.custom_minimum_size = Vector2(420, 24)
	var shown := Label.new()
	shown.text = "%.2f" % value
	slider.value_changed.connect(func(v):
		shown.text = "%.2f" % v
		apply.call(v))
	row.add_child(name_label)
	row.add_child(slider)
	row.add_child(shown)
	box.add_child(row)


func _process(_delta: float) -> void:
	if _audio != null:
		_levels.text = "heard %d rpm, firing %d Hz, load %.2f, hard %.2f\n\n%s" % [_audio.rpm, _audio.rpm / 15.0, _audio.load_now, _audio.hard, _audio.levels()]
