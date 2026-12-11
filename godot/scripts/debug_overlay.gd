## F3 debug overlay: engine, gearbox and per-wheel tire/suspension data.
## Created only when toggled on, never in headless runs, so it costs nothing in training.
extends CanvasLayer

var truck  # truck.gd

var _label := Label.new()


func _ready() -> void:
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Menlo", "Monaco", "monospace"])
	_label.add_theme_font_override("font", font)
	_label.add_theme_font_size_override("font_size", 15)
	_label.add_theme_constant_override("outline_size", 5)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.position = Vector2(16, 130)
	add_child(_label)


func _process(_delta: float) -> void:
	var t = truck
	var s := "%d FPS (%.1f ms)   physics %.1f ms\n" % [
		Engine.get_frames_per_second(), 1000.0 / maxf(Engine.get_frames_per_second(), 1.0), Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0]
	s += "RPM %5d   gear %s%s   %3d km/h\n\n" % [
		t.engine_rpm, "R" if t.gear < 0 else str(t.gear), "  (shifting)" if t.is_shifting() else "",
		roundi(t.linear_velocity.length() * 3.6)]
	s += "                  FL      FR      BL      BR\n"
	s += _row("load kN       ", t.wheel_load, 0.001)
	s += _row("compress cm   ", t.wheel_compression, 100.0)
	s += _row("slip ratio %  ", t.wheel_slip_ratio, 100.0)
	s += _row("slip angle deg", t.wheel_slip_angle, rad_to_deg(1.0))
	s += _row("steer deg     ", t.wheel_steer, rad_to_deg(1.0))
	s += _row("grip used %   ", t.wheel_grip_used, 100.0)
	s += _row("tread fwd %   ", t.wheel_bite_long, 100.0)
	s += _row("tread side %  ", t.wheel_bite_lat, 100.0)
	s += "surface       "
	for i in 4:
		s += "%8s" % (t.SURFACE_NAMES[t.wheel_surface[i]] if t.wheel_contact[i] else "air")
	_label.text = s


func _row(title: String, values, scale: float) -> String:
	var s := title
	for i in 4:
		s += "%8.1f" % (values[i] * scale)
	return s + "\n"
