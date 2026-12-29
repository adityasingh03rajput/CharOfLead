extends CanvasLayer
## CustomMapEditor.gd — Interactive 2D/3D plane builder for the CUSTOM arena.
##
## Players drag on the neon grid to draw jumpable/climbable platforms and walls
## (replacing the default Z-shaped structure). Layouts persist to
## user://custom_map.json and mirror automatically into both 2D and 3D arenas.

signal closed(saved: bool)

const ARENA_HALF := 384.0
const ARENA_SIZE := 768.0
const GRID_SNAP := 16.0          # 0.5 m snap at 32 px/m
const MIN_SIZE := Vector2(32.0, 16.0)

const PALETTE := [
	{"name": "Cyan",    "hex": "#33b3ff"},
	{"name": "Emerald", "hex": "#45d178"},
	{"name": "Gold",    "hex": "#ffcf38"},
	{"name": "Magenta", "hex": "#f24dd4"},
	{"name": "Orange",  "hex": "#ff7a2e"},
	{"name": "Red",     "hex": "#ff4033"},
]

var _planes: Array = []
var _active_color: String = "#33b3ff"
var _canvas: _EditorCanvas
var _count_lbl: Label
var _hint_lbl: Label
var _swatch_btns: Array[Button] = []


func _ready() -> void:
	layer = 150
	process_mode = Node.PROCESS_MODE_ALWAYS
	if GameManager:
		if GameManager.custom_planes.is_empty():
			GameManager.load_custom_planes()
		_planes = GameManager.custom_planes.duplicate(true)
	_build_ui()
	_refresh_status()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var kc: int = (event as InputEventKey).keycode
		if kc == KEY_ESCAPE or kc == KEY_F7:
			get_viewport().set_input_as_handled()
			_on_save_and_close()


func _build_ui() -> void:
	var backdrop := ColorRect.new()
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.015, 0.025, 0.055, 0.94)
	add_child(backdrop)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 20)
	margin.add_theme_constant_override("margin_bottom", 20)
	add_child(margin)

	var root_hbox := HBoxContainer.new()
	root_hbox.add_theme_constant_override("separation", 24)
	margin.add_child(root_hbox)

	# --- Left: Interactive Arena Canvas ---
	var canvas_frame := PanelContainer.new()
	canvas_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var fs := StyleBoxFlat.new()
	fs.bg_color = Color(0.02, 0.03, 0.07, 1.0)
	fs.border_width_left = 2; fs.border_width_right = 2
	fs.border_width_top = 2; fs.border_width_bottom = 2
	fs.border_color = Color(0.18, 0.45, 0.80, 0.65)
	fs.corner_radius_top_left = 10; fs.corner_radius_top_right = 10
	fs.corner_radius_bottom_left = 10; fs.corner_radius_bottom_right = 10
	fs.content_margin_left = 12; fs.content_margin_right = 12
	fs.content_margin_top = 12; fs.content_margin_bottom = 12
	canvas_frame.add_theme_stylebox_override("panel", fs)
	root_hbox.add_child(canvas_frame)

	_canvas = _EditorCanvas.new()
	_canvas.editor = self
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.mouse_filter = Control.MOUSE_FILTER_STOP
	canvas_frame.add_child(_canvas)

	# --- Right: Controls Panel ---
	var side := PanelContainer.new()
	side.custom_minimum_size = Vector2(300, 0)
	var ss := StyleBoxFlat.new()
	ss.bg_color = Color(0.03, 0.05, 0.10, 0.96)
	ss.border_width_left = 1; ss.border_width_right = 1
	ss.border_width_top = 1; ss.border_width_bottom = 1
	ss.border_color = Color(0.20, 0.42, 0.72, 0.55)
	ss.corner_radius_top_left = 10; ss.corner_radius_top_right = 10
	ss.corner_radius_bottom_left = 10; ss.corner_radius_bottom_right = 10
	ss.content_margin_left = 18; ss.content_margin_right = 18
	ss.content_margin_top = 18; ss.content_margin_bottom = 18
	side.add_theme_stylebox_override("panel", ss)
	root_hbox.add_child(side)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 12)
	side.add_child(vbox)

	var title := Label.new()
	title.text = "CUSTOM PLANE BUILDER"
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	vbox.add_child(title)

	var sub := Label.new()
	sub.text = "Replaces the Z-shaped inner wall in both 2D and 3D."
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub.add_theme_font_size_override("font_size", 12)
	sub.add_theme_color_override("font_color", Color(0.55, 0.72, 0.95))
	vbox.add_child(sub)

	_count_lbl = Label.new()
	_count_lbl.add_theme_font_size_override("font_size", 13)
	_count_lbl.add_theme_color_override("font_color", Color(1.0, 0.85, 0.30))
	vbox.add_child(_count_lbl)

	# Color palette
	var col_hdr := Label.new()
	col_hdr.text = "PLATFORM NEON COLOR"
	col_hdr.add_theme_font_size_override("font_size", 11)
	col_hdr.add_theme_color_override("font_color", Color(0.55, 0.68, 0.88))
	vbox.add_child(col_hdr)

	var swatch_grid := GridContainer.new()
	swatch_grid.columns = 3
	swatch_grid.add_theme_constant_override("h_separation", 6)
	swatch_grid.add_theme_constant_override("v_separation", 6)
	vbox.add_child(swatch_grid)

	for entry in PALETTE:
		var hex: String = entry["hex"]
		var btn := _make_btn(entry["name"], Color(hex), 32)
		swatch_grid.add_child(btn)
		_swatch_btns.append(btn)
		btn.pressed.connect(func():
			_active_color = hex
			_refresh_swatches()
		)
	_refresh_swatches()

	# Quick tools
	var tool_hdr := Label.new()
	tool_hdr.text = "QUICK ACTIONS"
	tool_hdr.add_theme_font_size_override("font_size", 11)
	tool_hdr.add_theme_color_override("font_color", Color(0.55, 0.68, 0.88))
	vbox.add_child(tool_hdr)

	var starter_btn := _make_btn("Load Starter Platforms", Color(0.28, 0.65, 0.95), 36)
	starter_btn.pressed.connect(func():
		if GameManager:
			_planes = GameManager.get_starter_custom_planes()
		_refresh_status()
	)
	vbox.add_child(starter_btn)

	var undo_btn := _make_btn("Undo Last Platform", Color(0.85, 0.65, 0.25), 36)
	undo_btn.pressed.connect(func():
		if not _planes.is_empty():
			_planes.pop_back()
			_refresh_status()
	)
	vbox.add_child(undo_btn)

	var clear_btn := _make_btn("Clear All (Empty Arena)", Color(0.90, 0.28, 0.25), 36)
	clear_btn.pressed.connect(func():
		_planes.clear()
		_refresh_status()
	)
	vbox.add_child(clear_btn)

	# Controls guide
	_hint_lbl = Label.new()
	_hint_lbl.text = "• Left-drag inside grid: draw platform / wall\n• Right-click platform: delete it\n• Snap grid: 16 px (0.5 m)\n• Red/Blue squares = player spawns\n• Press F7 or Esc anytime to save & close"
	_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_lbl.add_theme_font_size_override("font_size", 12)
	_hint_lbl.add_theme_color_override("font_color", Color(0.75, 0.82, 0.92))
	vbox.add_child(_hint_lbl)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(spacer)

	var save_btn := Button.new()
	save_btn.text = "SAVE & USE CUSTOM MAP"
	save_btn.custom_minimum_size = Vector2(0, 44)
	save_btn.add_theme_font_size_override("font_size", 14)
	save_btn.add_theme_color_override("font_color", Color(0.04, 0.05, 0.10))
	var sn := StyleBoxFlat.new()
	sn.bg_color = Color(1.0, 0.82, 0.22)
	sn.border_width_left = 2; sn.border_width_right = 2
	sn.border_width_top = 2; sn.border_width_bottom = 2
	sn.border_color = Color(1.0, 0.95, 0.72)
	sn.corner_radius_top_left = 7; sn.corner_radius_top_right = 7
	sn.corner_radius_bottom_left = 7; sn.corner_radius_bottom_right = 7
	save_btn.add_theme_stylebox_override("normal", sn)
	save_btn.add_theme_stylebox_override("hover", sn)
	save_btn.add_theme_stylebox_override("pressed", sn)
	save_btn.pressed.connect(_on_save_and_close)
	vbox.add_child(save_btn)

	var cancel_btn := _make_btn("Cancel", Color(0.45, 0.50, 0.60), 34)
	cancel_btn.pressed.connect(func():
		closed.emit(false)
		queue_free()
	)
	vbox.add_child(cancel_btn)


func _make_btn(txt: String, accent: Color, h: int) -> Button:
	var b := Button.new()
	b.text = txt
	b.custom_minimum_size = Vector2(0, h)
	b.add_theme_font_size_override("font_size", 12)
	b.add_theme_color_override("font_color", Color(0.92, 0.95, 1.0))
	var s := StyleBoxFlat.new()
	s.bg_color = Color(0.06, 0.09, 0.16, 0.95)
	s.border_width_left = 2; s.border_width_right = 1
	s.border_width_top = 1; s.border_width_bottom = 1
	s.border_color = Color(accent.r, accent.g, accent.b, 0.65)
	s.corner_radius_top_left = 5; s.corner_radius_top_right = 5
	s.corner_radius_bottom_left = 5; s.corner_radius_bottom_right = 5
	var sh := s.duplicate() as StyleBoxFlat
	sh.bg_color = Color(0.12, 0.17, 0.28, 0.98)
	sh.border_color = accent
	b.add_theme_stylebox_override("normal", s)
	b.add_theme_stylebox_override("hover", sh)
	b.add_theme_stylebox_override("pressed", sh)
	return b


func _refresh_swatches() -> void:
	for i in _swatch_btns.size():
		var hex: String = PALETTE[i]["hex"]
		var col := Color(hex)
		var sel: bool = (hex == _active_color)
		var s := StyleBoxFlat.new()
		s.bg_color = col.darkened(0.35 if sel else 0.72)
		s.border_width_left = 3 if sel else 1
		s.border_width_right = 3 if sel else 1
		s.border_width_top = 3 if sel else 1
		s.border_width_bottom = 3 if sel else 1
		s.border_color = Color.WHITE if sel else col
		s.corner_radius_top_left = 4; s.corner_radius_top_right = 4
		s.corner_radius_bottom_left = 4; s.corner_radius_bottom_right = 4
		_swatch_btns[i].add_theme_stylebox_override("normal", s)
		_swatch_btns[i].add_theme_stylebox_override("hover", s)


func _refresh_status() -> void:
	if _count_lbl:
		_count_lbl.text = "Platforms: %d  (0 = open arena)" % _planes.size()
	if _canvas:
		_canvas.queue_redraw()


func _add_plane(rect_world: Rect2) -> void:
	var r := rect_world.abs()
	r.size.x = maxf(r.size.x, MIN_SIZE.x)
	r.size.y = maxf(r.size.y, MIN_SIZE.y)
	# Clamp strictly inside arena interior [-384, 384]
	var x0 := clampf(r.position.x, -ARENA_HALF, ARENA_HALF - MIN_SIZE.x)
	var y0 := clampf(r.position.y, -ARENA_HALF, ARENA_HALF - MIN_SIZE.y)
	var x1 := clampf(r.position.x + r.size.x, x0 + MIN_SIZE.x, ARENA_HALF)
	var y1 := clampf(r.position.y + r.size.y, y0 + MIN_SIZE.y, ARENA_HALF)
	var w := x1 - x0
	var h := y1 - y0
	_planes.append({
		"x": x0 + w * 0.5,
		"y": y0 + h * 0.5,
		"w": w,
		"h": h,
		"color": _active_color,
	})
	_refresh_status()


func _delete_at(world_pt: Vector2) -> void:
	for i in range(_planes.size() - 1, -1, -1):
		var d: Dictionary = _planes[i]
		var r := Rect2(
			Vector2(float(d["x"]) - float(d["w"]) * 0.5, float(d["y"]) - float(d["h"]) * 0.5),
			Vector2(float(d["w"]), float(d["h"]))
		)
		if r.has_point(world_pt):
			_planes.remove_at(i)
			_refresh_status()
			return


func _on_save_and_close() -> void:
	if GameManager:
		GameManager.selected_map = GameManager.MAP_CUSTOM
		GameManager.set_custom_planes(_planes, true)
	closed.emit(true)
	queue_free()


# ----------------------------------------------------------------------------
# Internal canvas widget that handles grid drawing, drag-create, right-delete.
# ----------------------------------------------------------------------------
class _EditorCanvas extends Control:
	var editor
	var _dragging: bool = false
	var _drag_start: Vector2 = Vector2.ZERO
	var _drag_end: Vector2 = Vector2.ZERO
	var _hover_idx: int = -1

	func _arena_rect() -> Rect2:
		var side := minf(size.x, size.y) - 24.0
		side = maxf(side, 128.0)
		var origin := (size - Vector2(side, side)) * 0.5
		return Rect2(origin, Vector2(side, side))

	func _screen_to_world(sp: Vector2) -> Vector2:
		var ar := _arena_rect()
		var nx := (sp.x - ar.position.x) / ar.size.x
		var ny := (sp.y - ar.position.y) / ar.size.y
		return Vector2(nx * ARENA_SIZE - ARENA_HALF, ny * ARENA_SIZE - ARENA_HALF)

	func _world_to_screen(wp: Vector2) -> Vector2:
		var ar := _arena_rect()
		var nx := (wp.x + ARENA_HALF) / ARENA_SIZE
		var ny := (wp.y + ARENA_HALF) / ARENA_SIZE
		return ar.position + Vector2(nx * ar.size.x, ny * ar.size.y)

	func _snap(wp: Vector2) -> Vector2:
		return Vector2(
			clampf(roundf(wp.x / GRID_SNAP) * GRID_SNAP, -ARENA_HALF, ARENA_HALF),
			clampf(roundf(wp.y / GRID_SNAP) * GRID_SNAP, -ARENA_HALF, ARENA_HALF)
		)

	func _plane_rect_world(d: Dictionary) -> Rect2:
		return Rect2(
			Vector2(float(d["x"]) - float(d["w"]) * 0.5, float(d["y"]) - float(d["h"]) * 0.5),
			Vector2(float(d["w"]), float(d["h"]))
		)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var wp := _screen_to_world((event as InputEventMouseMotion).position)
			if _dragging:
				_drag_end = _snap(wp)
				queue_redraw()
			else:
				var found := -1
				for i in range(editor._planes.size() - 1, -1, -1):
					if _plane_rect_world(editor._planes[i]).has_point(wp):
						found = i
						break
				if found != _hover_idx:
					_hover_idx = found
					queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			var wp := _screen_to_world(mb.position)
			if mb.button_index == MOUSE_BUTTON_LEFT:
				if mb.pressed:
					if _arena_rect().has_point(mb.position):
						_dragging = true
						_drag_start = _snap(wp)
						_drag_end = _drag_start
						queue_redraw()
				elif _dragging:
					_dragging = false
					_drag_end = _snap(wp)
					var sz := (_drag_end - _drag_start).abs()
					if sz.x >= 8.0 or sz.y >= 8.0:
						editor._add_plane(Rect2(_drag_start, _drag_end - _drag_start))
					else:
						# Quick single click drops a standard jumpable platform centered there.
						editor._add_plane(Rect2(_snap(wp) - Vector2(80.0, 12.0), Vector2(160.0, 24.0)))
					queue_redraw()
			elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
				editor._delete_at(wp)
				_hover_idx = -1
				queue_redraw()

	func _draw() -> void:
		var ar := _arena_rect()
		draw_rect(ar, Color(0.015, 0.025, 0.06), true)

		# Sub-grid (32 px / 1 m faint) + major grid (96 px / 3 m)
		for i in range(-12, 13):
			var wv := float(i) * 32.0
			var is_major := (i % 3 == 0)
			var col := Color(0.12, 0.45, 0.85, 0.38 if is_major else 0.11)
			var vx := _world_to_screen(Vector2(wv, 0.0)).x
			var hy := _world_to_screen(Vector2(0.0, wv)).y
			draw_line(Vector2(vx, ar.position.y), Vector2(vx, ar.position.y + ar.size.y), col, 1.5 if is_major else 1.0)
			draw_line(Vector2(ar.position.x, hy), Vector2(ar.position.x + ar.size.x, hy), col, 1.5 if is_major else 1.0)

		# Outer neon walls (red N/W, blue S/E — mirrors real arena)
		var red := Color(1.0, 0.22, 0.12)
		var blu := Color(0.15, 0.48, 1.0)
		draw_line(ar.position, Vector2(ar.end.x, ar.position.y), red, 4.0)
		draw_line(ar.position, Vector2(ar.position.x, ar.end.y), red, 4.0)
		draw_line(Vector2(ar.position.x, ar.end.y), ar.end, blu, 4.0)
		draw_line(Vector2(ar.end.x, ar.position.y), ar.end, blu, 4.0)

		# Spawn pad markers (P1 bottom-left, P2 top-right)
		_draw_spawn_pad(Vector2(-256.0, 256.0), Color(1.0, 0.2, 0.15), "P1")
		_draw_spawn_pad(Vector2(256.0, -256.0), Color(0.2, 0.55, 1.0), "P2")

		# Existing custom platforms/walls
		for i in editor._planes.size():
			var d: Dictionary = editor._planes[i]
			var rw := _plane_rect_world(d)
			var p0 := _world_to_screen(rw.position)
			var p1 := _world_to_screen(rw.end)
			var sr := Rect2(p0, p1 - p0)
			var edge := Color(str(d.get("color", "#33b3ff")))
			var hovered: bool = (i == _hover_idx)
			draw_rect(sr, Color(0.10, 0.14, 0.22, 0.92) if not hovered else Color(0.32, 0.10, 0.12, 0.92), true)
			draw_rect(sr, Color(1.0, 0.35, 0.30) if hovered else edge, false, 2.5 if hovered else 2.0)

		# Live drag preview
		if _dragging:
			var r := Rect2(_drag_start, _drag_end - _drag_start).abs()
			r.size.x = maxf(r.size.x, MIN_SIZE.x)
			r.size.y = maxf(r.size.y, MIN_SIZE.y)
			var p0 := _world_to_screen(r.position)
			var p1 := _world_to_screen(r.end)
			var sr := Rect2(p0, p1 - p0)
			var edge := Color(editor._active_color)
			draw_rect(sr, Color(edge.r, edge.g, edge.b, 0.22), true)
			draw_rect(sr, edge, false, 2.0)
			draw_string(ThemeDB.fallback_font, sr.position + Vector2(6.0, -6.0),
				"%d x %d px" % [int(r.size.x), int(r.size.y)],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 12, edge)

	func _draw_spawn_pad(wp: Vector2, col: Color, tag: String) -> void:
		var p0 := _world_to_screen(wp - Vector2(44.0, 44.0))
		var p1 := _world_to_screen(wp + Vector2(44.0, 44.0))
		var sr := Rect2(p0, p1 - p0)
		draw_rect(sr, Color(col.r, col.g, col.b, 0.16), true)
		draw_rect(sr, Color(col.r, col.g, col.b, 0.7), false, 1.5)
		draw_string(ThemeDB.fallback_font, sr.position + Vector2(6.0, 16.0), tag,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, col)
