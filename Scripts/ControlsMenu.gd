extends CanvasLayer
## ControlsMenu.gd — Interactive control settings & keybind remapper.
## Supports keyboard keys + mouse buttons, mouse sensitivity, Invert Y,
## per-category tabs, conflict highlighting, and Reset to Defaults.
## Persists to user://controls.json through GameManager.

signal closed

var _active_cat: String = "P1"
var _listening_id: String = ""
var _tab_btns: Dictionary = {}
var _list_vbox: VBoxContainer
var _status_lbl: Label
var _cam_box: Control
var _sens_slider: HSlider
var _sens_lbl: Label
var _fov_slider: HSlider
var _fov_lbl: Label
var _dist_slider: HSlider
var _dist_lbl: Label
var _off_slider: HSlider
var _off_lbl: Label
var _lift_slider: HSlider
var _lift_lbl: Label
var _invert_check: CheckButton
var _p2_chase_check: CheckButton
var _shake_check: CheckButton
var _cam2d_btns: Array[Button] = []
var _bind_btns: Dictionary = {}


func _ready() -> void:
	layer = 160
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	_refresh_tabs()
	_rebuild_list()


func _input(event: InputEvent) -> void:
	if _listening_id != "":
		if event is InputEventKey and event.pressed and not event.echo:
			var ek := event as InputEventKey
			var kc: int = int(ek.physical_keycode) if int(ek.physical_keycode) != 0 else int(ek.keycode)
			get_viewport().set_input_as_handled()
			if kc == KEY_ESCAPE or int(ek.keycode) == KEY_ESCAPE:
				_listening_id = ""
				_status_lbl.text = "Rebind cancelled."
				_rebuild_list()
				return
			GameManager.set_binding(_listening_id, "key", kc, true)
			var done_txt := GameManager.binding_to_text(_listening_id)
			_listening_id = ""
			_status_lbl.text = "Bound to [%s]." % done_txt
			_rebuild_list()
			return
		if event is InputEventMouseButton and event.pressed:
			var mb := event as InputEventMouseButton
			get_viewport().set_input_as_handled()
			GameManager.set_binding(_listening_id, "mouse", int(mb.button_index), true)
			var done_txt := GameManager.binding_to_text(_listening_id)
			_listening_id = ""
			_status_lbl.text = "Bound to [%s]." % done_txt
			_rebuild_list()
			return
		return

	if event is InputEventKey and event.pressed and not event.echo:
		var ek := event as InputEventKey
		if ek.keycode == KEY_ESCAPE or GameManager.matches_bound_event("controls_menu", event):
			get_viewport().set_input_as_handled()
			_close()


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.015, 0.025, 0.055, 0.92)
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(780, 620)
	var ps := StyleBoxFlat.new()
	ps.bg_color = Color(0.03, 0.05, 0.10, 0.98)
	ps.border_width_left = 2; ps.border_width_right = 2
	ps.border_width_top = 2; ps.border_width_bottom = 2
	ps.border_color = Color(0.22, 0.52, 0.88, 0.72)
	ps.corner_radius_top_left = 10; ps.corner_radius_top_right = 10
	ps.corner_radius_bottom_left = 10; ps.corner_radius_bottom_right = 10
	ps.content_margin_left = 22; ps.content_margin_right = 22
	ps.content_margin_top = 18; ps.content_margin_bottom = 18
	panel.add_theme_stylebox_override("panel", ps)
	center.add_child(panel)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 12)
	panel.add_child(root)

	# Header
	var hdr := HBoxContainer.new()
	root.add_child(hdr)

	var title_box := VBoxContainer.new()
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(title_box)

	var title := Label.new()
	title.text = "CONTROL SETTINGS"
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", Color(0.96, 0.97, 1.0))
	title_box.add_child(title)

	var sub := Label.new()
	sub.text = "Click any binding to assign a new key or mouse button. Changes save automatically."
	sub.add_theme_font_size_override("font_size", 12)
	sub.add_theme_color_override("font_color", Color(0.58, 0.74, 0.95))
	title_box.add_child(sub)

	# Category tabs
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 8)
	root.add_child(tabs)

	var tab_defs := [
		["P1",  "P1 Red",          Color(1.0, 0.28, 0.22)],
		["P2",  "P2 Blue",         Color(0.24, 0.62, 1.0)],
		["CAM", "Camera View",     Color(0.30, 0.88, 0.72)],
		["SYS", "System",          Color(0.75, 0.65, 1.0)],
	]
	for td in tab_defs:
		var cat: String = td[0]
		var btn := _make_style_btn(td[1], td[2], Vector2(168, 36))
		tabs.add_child(btn)
		_tab_btns[cat] = {"btn": btn, "col": td[2]}
		btn.pressed.connect(func():
			_listening_id = ""
			_active_cat = cat
			_refresh_tabs()
			_rebuild_list()
		)

	# Camera view & rig settings section (visible on CAM tab)
	_cam_box = PanelContainer.new()
	var cs := StyleBoxFlat.new()
	cs.bg_color = Color(0.05, 0.08, 0.15, 0.9)
	cs.border_width_left = 1; cs.border_width_right = 1
	cs.border_width_top = 1; cs.border_width_bottom = 1
	cs.border_color = Color(0.25, 0.75, 0.68, 0.45)
	cs.corner_radius_top_left = 6; cs.corner_radius_top_right = 6
	cs.corner_radius_bottom_left = 6; cs.corner_radius_bottom_right = 6
	cs.content_margin_left = 14; cs.content_margin_right = 14
	cs.content_margin_top = 10; cs.content_margin_bottom = 10
	_cam_box.add_theme_stylebox_override("panel", cs)
	root.add_child(_cam_box)

	var cam_vbox := VBoxContainer.new()
	cam_vbox.add_theme_constant_override("separation", 6)
	_cam_box.add_child(cam_vbox)

	var cam_hdr := Label.new()
	cam_hdr.text = "3D & 2D CAMERA VIEW SETTINGS"
	cam_hdr.add_theme_font_size_override("font_size", 11)
	cam_hdr.add_theme_color_override("font_color", Color(0.35, 0.90, 0.78))
	cam_vbox.add_child(cam_hdr)

	var s_sens := _add_cam_slider(cam_vbox, "Mouse Sensitivity", 0.0005, 0.0060, 0.0001, GameManager.mouse_sensitivity,
		func(v: float) -> String: return "%.2fx" % (v / 0.00206),
		func(v: float): GameManager.mouse_sensitivity = v)
	_sens_slider = s_sens["slider"]; _sens_lbl = s_sens["label"]

	var s_fov := _add_cam_slider(cam_vbox, "3D Field of View (FOV)", 45.0, 95.0, 1.0, GameManager.cam_base_fov,
		func(v: float) -> String: return "%d°" % int(roundf(v)),
		func(v: float): GameManager.cam_base_fov = v)
	_fov_slider = s_fov["slider"]; _fov_lbl = s_fov["label"]

	var s_dist := _add_cam_slider(cam_vbox, "3D Camera Distance", 2.0, 9.0, 0.1, GameManager.cam_base_dist,
		func(v: float) -> String: return "%.1f m" % v,
		func(v: float): GameManager.cam_base_dist = v)
	_dist_slider = s_dist["slider"]; _dist_lbl = s_dist["label"]

	var s_off := _add_cam_slider(cam_vbox, "3D Shoulder Offset", -1.5, 1.5, 0.05, GameManager.cam_shoulder_offset,
		func(v: float) -> String: return ("%.2f m R" % v) if v > 0.01 else (("L %.2f m" % absf(v)) if v < -0.01 else "Center"),
		func(v: float): GameManager.cam_shoulder_offset = v)
	_off_slider = s_off["slider"]; _off_lbl = s_off["label"]

	var s_lift := _add_cam_slider(cam_vbox, "3D Camera Height / Lift", 0.0, 1.6, 0.05, GameManager.cam_rig_lift,
		func(v: float) -> String: return "%.2f m" % v,
		func(v: float): GameManager.cam_rig_lift = v)
	_lift_slider = s_lift["slider"]; _lift_lbl = s_lift["label"]

	var toggle_row := HBoxContainer.new()
	toggle_row.add_theme_constant_override("separation", 18)
	cam_vbox.add_child(toggle_row)

	_invert_check = CheckButton.new()
	_invert_check.text = "Invert Y-Axis"
	_invert_check.button_pressed = GameManager.invert_y
	_invert_check.toggled.connect(func(on: bool):
		GameManager.invert_y = on
		GameManager.save_controls()
		GameManager.controls_changed.emit()
	)
	toggle_row.add_child(_invert_check)

	_p2_chase_check = CheckButton.new()
	_p2_chase_check.text = "P2 Auto-Chase Cam"
	_p2_chase_check.button_pressed = GameManager.cam_p2_chase
	_p2_chase_check.toggled.connect(func(on: bool):
		GameManager.cam_p2_chase = on
		GameManager.save_controls()
		GameManager.controls_changed.emit()
	)
	toggle_row.add_child(_p2_chase_check)

	_shake_check = CheckButton.new()
	_shake_check.text = "Camera Shake"
	_shake_check.button_pressed = GameManager.cam_shake_enabled
	_shake_check.toggled.connect(func(on: bool):
		GameManager.cam_shake_enabled = on
		GameManager.save_controls()
		GameManager.controls_changed.emit()
	)
	toggle_row.add_child(_shake_check)

	# 2D Camera View Preset Selector
	var c2d_row := HBoxContainer.new()
	c2d_row.add_theme_constant_override("separation", 10)
	cam_vbox.add_child(c2d_row)

	var c2d_lbl := Label.new()
	c2d_lbl.text = "2D Camera View:"
	c2d_lbl.custom_minimum_size = Vector2(160, 0)
	c2d_lbl.add_theme_font_size_override("font_size", 13)
	c2d_row.add_child(c2d_lbl)

	var c2d_names := ["Full Map Overview", "Follow / Eye View"]
	_cam2d_btns.clear()
	for i in c2d_names.size():
		var idx := i
		var b := _make_style_btn(c2d_names[i], Color(0.30, 0.88, 0.72), Vector2(175, 30))
		c2d_row.add_child(b)
		_cam2d_btns.append(b)
		b.pressed.connect(func():
			GameManager.cam_2d_preset = idx
			GameManager.save_controls()
			GameManager.controls_changed.emit()
			_sync_cam_widgets()
		)
	_sync_cam_widgets()

	# Scrollable binding list
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)

	_list_vbox = VBoxContainer.new()
	_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_vbox.add_theme_constant_override("separation", 5)
	scroll.add_child(_list_vbox)

	# Status + footer actions
	_status_lbl = Label.new()
	_status_lbl.text = "Ready."
	_status_lbl.add_theme_font_size_override("font_size", 12)
	_status_lbl.add_theme_color_override("font_color", Color(1.0, 0.85, 0.30))
	root.add_child(_status_lbl)

	var footer := HBoxContainer.new()
	footer.add_theme_constant_override("separation", 10)
	root.add_child(footer)

	var reset_tab_btn := _make_style_btn("Reset Current Tab", Color(0.85, 0.60, 0.20), Vector2(160, 38))
	reset_tab_btn.pressed.connect(func():
		_listening_id = ""
		GameManager.reset_controls(_active_cat)
		_sync_cam_widgets()
		_status_lbl.text = "Reset %s controls to default." % _active_cat
		_rebuild_list()
	)
	footer.add_child(reset_tab_btn)

	var reset_all_btn := _make_style_btn("Reset All Defaults", Color(0.90, 0.30, 0.25), Vector2(160, 38))
	reset_all_btn.pressed.connect(func():
		_listening_id = ""
		GameManager.reset_controls("")
		_sync_cam_widgets()
		_status_lbl.text = "All controls reset to default."
		_rebuild_list()
	)
	footer.add_child(reset_all_btn)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(spacer)

	var done_btn := Button.new()
	done_btn.text = "DONE (Esc / F9)"
	done_btn.custom_minimum_size = Vector2(170, 38)
	done_btn.add_theme_font_size_override("font_size", 13)
	done_btn.add_theme_color_override("font_color", Color(0.04, 0.05, 0.10))
	var ds := StyleBoxFlat.new()
	ds.bg_color = Color(1.0, 0.82, 0.22)
	ds.corner_radius_top_left = 6; ds.corner_radius_top_right = 6
	ds.corner_radius_bottom_left = 6; ds.corner_radius_bottom_right = 6
	done_btn.add_theme_stylebox_override("normal", ds)
	done_btn.add_theme_stylebox_override("hover", ds)
	done_btn.add_theme_stylebox_override("pressed", ds)
	done_btn.pressed.connect(_close)
	footer.add_child(done_btn)


func _add_cam_slider(parent: VBoxContainer, label_txt: String, lo: float, hi: float, step: float, val: float, fmt: Callable, setter: Callable) -> Dictionary:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	parent.add_child(row)

	var t := Label.new()
	t.text = label_txt
	t.custom_minimum_size = Vector2(180, 0)
	t.add_theme_font_size_override("font_size", 13)
	row.add_child(t)

	var sl := HSlider.new()
	sl.min_value = lo
	sl.max_value = hi
	sl.step = step
	sl.value = val
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(sl)

	var vl := Label.new()
	vl.custom_minimum_size = Vector2(82, 0)
	vl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	vl.text = str(fmt.call(val))
	row.add_child(vl)

	sl.value_changed.connect(func(v: float):
		setter.call(v)
		vl.text = str(fmt.call(v))
		GameManager.save_controls()
		GameManager.controls_changed.emit()
	)
	return {"slider": sl, "label": vl}


func _sync_cam_widgets() -> void:
	if _sens_slider: _sens_slider.set_value_no_signal(GameManager.mouse_sensitivity)
	if _sens_lbl: _sens_lbl.text = "%.2fx" % (GameManager.mouse_sensitivity / 0.00206)
	if _fov_slider: _fov_slider.set_value_no_signal(GameManager.cam_base_fov)
	if _fov_lbl: _fov_lbl.text = "%d°" % int(roundf(GameManager.cam_base_fov))
	if _dist_slider: _dist_slider.set_value_no_signal(GameManager.cam_base_dist)
	if _dist_lbl: _dist_lbl.text = "%.1f m" % GameManager.cam_base_dist
	if _off_slider: _off_slider.set_value_no_signal(GameManager.cam_shoulder_offset)
	if _off_lbl:
		var o := GameManager.cam_shoulder_offset
		_off_lbl.text = ("%.2f m R" % o) if o > 0.01 else (("L %.2f m" % absf(o)) if o < -0.01 else "Center")
	if _lift_slider: _lift_slider.set_value_no_signal(GameManager.cam_rig_lift)
	if _lift_lbl: _lift_lbl.text = "%.2f m" % GameManager.cam_rig_lift
	if _invert_check: _invert_check.set_pressed_no_signal(GameManager.invert_y)
	if _p2_chase_check: _p2_chase_check.set_pressed_no_signal(GameManager.cam_p2_chase)
	if _shake_check: _shake_check.set_pressed_no_signal(GameManager.cam_shake_enabled)
	for i in _cam2d_btns.size():
		var sel: bool = (i == GameManager.cam_2d_preset)
		var col := Color(0.30, 0.88, 0.72)
		var s := StyleBoxFlat.new()
		s.bg_color = col.darkened(0.55) if sel else Color(0.06, 0.10, 0.18, 0.95)
		s.border_width_left = 3 if sel else 1
		s.border_width_right = 1; s.border_width_top = 1; s.border_width_bottom = 1
		s.border_color = col if sel else Color(col.r, col.g, col.b, 0.45)
		s.corner_radius_top_left = 5; s.corner_radius_top_right = 5
		s.corner_radius_bottom_left = 5; s.corner_radius_bottom_right = 5
		_cam2d_btns[i].add_theme_stylebox_override("normal", s)
		_cam2d_btns[i].modulate = Color.WHITE if sel else Color(0.72, 0.78, 0.88)


func _refresh_tabs() -> void:
	for cat in _tab_btns.keys():
		var info: Dictionary = _tab_btns[cat]
		var btn: Button = info["btn"]
		var col: Color = info["col"]
		var sel: bool = (cat == _active_cat)
		var s := StyleBoxFlat.new()
		s.bg_color = col.darkened(0.55) if sel else Color(0.06, 0.09, 0.16, 0.9)
		s.border_width_left = 3 if sel else 1
		s.border_width_right = 1; s.border_width_top = 1; s.border_width_bottom = 1
		s.border_color = col if sel else Color(col.r, col.g, col.b, 0.35)
		s.corner_radius_top_left = 6; s.corner_radius_top_right = 6
		s.corner_radius_bottom_left = 6; s.corner_radius_bottom_right = 6
		btn.add_theme_stylebox_override("normal", s)
		btn.modulate = Color.WHITE if sel else Color(0.75, 0.80, 0.90)
	if _cam_box:
		_cam_box.visible = (_active_cat == "CAM")


func _rebuild_list() -> void:
	if _list_vbox == null:
		return
	for c in _list_vbox.get_children():
		c.queue_free()
	_bind_btns.clear()

	# Count duplicates within the same category for a gentle conflict warning.
	var usage: Dictionary = {}
	for d in GameManager.CONTROL_DEFS:
		if str(d["cat"]) != _active_cat:
			continue
		var b := GameManager.get_binding(str(d["id"]))
		var key_sig := "%s:%d" % [str(b.get("type", "key")), int(b.get("code", 0))]
		usage[key_sig] = int(usage.get(key_sig, 0)) + 1

	for d in GameManager.CONTROL_DEFS:
		if str(d["cat"]) != _active_cat:
			continue
		var cid: String = str(d["id"])
		var b := GameManager.get_binding(cid)
		var key_sig := "%s:%d" % [str(b.get("type", "key")), int(b.get("code", 0))]
		var conflict: bool = int(usage.get(key_sig, 0)) > 1

		var row := PanelContainer.new()
		var rs := StyleBoxFlat.new()
		rs.bg_color = Color(0.055, 0.08, 0.14, 0.88)
		rs.corner_radius_top_left = 5; rs.corner_radius_top_right = 5
		rs.corner_radius_bottom_left = 5; rs.corner_radius_bottom_right = 5
		rs.content_margin_left = 12; rs.content_margin_right = 12
		rs.content_margin_top = 5; rs.content_margin_bottom = 5
		row.add_theme_stylebox_override("panel", rs)
		_list_vbox.add_child(row)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 10)
		row.add_child(hbox)

		var lbl := Label.new()
		lbl.text = str(d["label"])
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.add_theme_font_size_override("font_size", 13)
		lbl.add_theme_color_override("font_color", Color(0.90, 0.93, 0.98))
		hbox.add_child(lbl)

		if conflict:
			var warn := Label.new()
			warn.text = "⚠ Duplicate"
			warn.add_theme_font_size_override("font_size", 11)
			warn.add_theme_color_override("font_color", Color(1.0, 0.72, 0.25))
			hbox.add_child(warn)

		var listening: bool = (cid == _listening_id)
		var btn_txt := "Press key / mouse..." if listening else GameManager.binding_to_text(cid)
		var btn_col := Color(1.0, 0.82, 0.22) if listening else (Color(0.95, 0.65, 0.20) if conflict else Color(0.28, 0.65, 0.95))
		var bbtn := _make_style_btn(btn_txt, btn_col, Vector2(180, 30))
		bbtn.pressed.connect(func():
			_listening_id = cid
			_status_lbl.text = "Listening for '%s'... (Esc to cancel)" % str(d["label"])
			_rebuild_list()
		)
		hbox.add_child(bbtn)
		_bind_btns[cid] = bbtn


func _make_style_btn(txt: String, accent: Color, sz: Vector2) -> Button:
	var b := Button.new()
	b.text = txt
	b.custom_minimum_size = sz
	b.add_theme_font_size_override("font_size", 12)
	b.add_theme_color_override("font_color", Color(0.94, 0.96, 1.0))
	var s := StyleBoxFlat.new()
	s.bg_color = Color(0.06, 0.10, 0.18, 0.95)
	s.border_width_left = 2; s.border_width_right = 1
	s.border_width_top = 1; s.border_width_bottom = 1
	s.border_color = Color(accent.r, accent.g, accent.b, 0.7)
	s.corner_radius_top_left = 5; s.corner_radius_top_right = 5
	s.corner_radius_bottom_left = 5; s.corner_radius_bottom_right = 5
	var sh := s.duplicate() as StyleBoxFlat
	sh.bg_color = Color(0.13, 0.19, 0.30, 0.98)
	sh.border_color = accent
	b.add_theme_stylebox_override("normal", s)
	b.add_theme_stylebox_override("hover", sh)
	b.add_theme_stylebox_override("pressed", sh)
	return b


func _close() -> void:
	_listening_id = ""
	GameManager.save_controls()
	closed.emit()
	queue_free()
