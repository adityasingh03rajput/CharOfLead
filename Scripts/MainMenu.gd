extends CanvasLayer
## MainMenu.gd — God of War Ragnarök Style AAA Left-Aligned Launch Menu.
## Features:
##   • Fullscreen cinematic character background artwork
##   • Left-aligned vertical navigation menu list
##   • Glowing text highlights on hover and active selection
##   • Dynamic sub-options for game mode, map arena, AI difficulty, & multiplayer
##   • Bottom-right engine status & bottom-left control legends

signal play_requested

const COLORS = {
	"txt":        Color(0.95, 0.96, 1.0),
	"sub":        Color(0.65, 0.72, 0.85),
	"highlight":  Color(1.0, 0.82, 0.22),
	"accent_red": Color(1.0, 0.25, 0.2),
	"accent_blu": Color(0.2, 0.6, 1.0),
	"accent_net": Color(0.25, 0.8, 0.9),
	"btn_bg":     Color(0.06, 0.08, 0.14, 0.85),
	"btn_hover":  Color(0.12, 0.16, 0.28, 0.95),
}

var _selected_mode:       int = 0   # 0=PvP, 1=HumanRed, 2=HumanBlue, 3=HostNet, 4=JoinNet
var _selected_difficulty: int = 2   # 0=Easy, 1=Medium, 2=Hard
var _host_chosen_role:    int = 0   # 0=Random, 1=Red, 2=Blue
var _selected_map:        int = 0

var _mode_btns:        Array[Button] = []
var _diff_btns:        Array[Button] = []
var _host_role_btns:   Array[Button] = []
var _map_btns:         Array[Button] = []
var _start_btn:        Button
var _build_map_btn:    Button
var _controls_btn:     Button
var _map_editor:       CanvasLayer = null
var _controls_menu:    CanvasLayer = null

var _diff_container:   Control   # toggled for AI mode
var _host_container:   Control   # toggled for Host mode
var _join_container:   Control   # toggled for Join mode
var _local_host_container: Control
var _local_join_container: Control
var _custom_map_box:   Control   # toggled when CUSTOM map selected

var _code_edit:        LineEdit
var _status_lbl:       Label
var _host_code_lbl:    Label
var _local_port_edit:  LineEdit
var _local_bots_edit:  LineEdit
var _local_addr_edit:  LineEdit
var _lan_ip_lbl:       Label
var _join_timeout:     Timer
var _join_target:      String = ""
var _anim_time:        float = 0.0

# ── Free Fire-style Pre-Match Custom Room Lobby ──
var _nav_panel:        PanelContainer
var _room_panel:       PanelContainer
var _room_title_lbl:   Label
var _room_link_lbl:    Label
var _room_copy_btn:    Button
var _room_count_lbl:   Label
var _room_red_vbox:    VBoxContainer
var _room_blu_vbox:    VBoxContainer
var _room_start_btn:   Button
var _room_wait_lbl:    Label
var _in_room_lobby:    bool = false


func _ready() -> void:
	layer = 100
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_build_ui()
	_update_selections()
	if NetworkManager and NetworkManager.last_local_error != "":
		_set_status(NetworkManager.last_local_error, true)
		NetworkManager.last_local_error = ""


func _process(delta: float) -> void:
	_anim_time += delta


# ====================================================================
# GOD OF WAR RAGNAROK STYLE AAA UI BUILD
# ====================================================================
func _build_ui() -> void:
	var vp: Vector2 = get_viewport().get_visible_rect().size

	# 1. Fullscreen Cinematic Background Artwork
	var bg_tex := TextureRect.new()
	bg_tex.name = "BackgroundArt"
	bg_tex.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	# Shipped background first; the old hardcoded absolute path printed
	# "ERROR: Error opening file 'd:/CharOfLead/menu_bg.png'" on every boot for
	# any project located elsewhere. Only try that legacy path if it exists.
	if ResourceLoader.exists("res://menu_bg.png"):
		bg_tex.texture = load("res://menu_bg.png")
	elif FileAccess.file_exists("d:/CharOfLead/menu_bg.png"):
		var img := Image.load_from_file("d:/CharOfLead/menu_bg.png")
		if img:
			bg_tex.texture = ImageTexture.create_from_image(img)
	add_child(bg_tex)

	# Left Side Dark Vignette (ensures 100% readable text on the left)
	var vignette := ColorRect.new()
	vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	vignette.color = Color(0.02, 0.03, 0.06, 0.45)
	vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(vignette)

	var left_gradient := TextureRect.new()
	left_gradient.set_anchors_preset(Control.PRESET_FULL_RECT)
	left_gradient.texture = _generate_left_dark_gradient()
	left_gradient.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(left_gradient)

	# 2. Top-Left Title Logo (God of War Ragnarok Style Header)
	var title_box := VBoxContainer.new()
	title_box.position = Vector2(56, 34)
	title_box.add_theme_constant_override("separation", 0)
	add_child(title_box)

	var title_lbl := Label.new()
	title_lbl.text = "DI-WALL"
	title_lbl.add_theme_font_size_override("font_size", 50)
	title_lbl.add_theme_color_override("font_color", Color(0.98, 0.98, 1.0))
	title_box.add_child(title_lbl)

	var sub_lbl := Label.new()
	sub_lbl.text = "DUAL DIMENSION PvP & MULTIPLAYER"
	sub_lbl.add_theme_font_size_override("font_size", 12)
	sub_lbl.add_theme_color_override("font_color", Color(0.4, 0.75, 1.0))
	title_box.add_child(sub_lbl)

	# 3. Left-Aligned Vertical Navigation Menu Panel (God of War Ragnarok Style)
	var nav_panel := PanelContainer.new()
	_nav_panel = nav_panel
	nav_panel.position = Vector2(56, 128)
	nav_panel.custom_minimum_size = Vector2(440, 0)

	var ps := StyleBoxFlat.new()
	ps.bg_color = Color(0.02, 0.03, 0.07, 0.88)
	ps.corner_radius_top_left     = 12
	ps.corner_radius_top_right    = 12
	ps.corner_radius_bottom_left  = 12
	ps.corner_radius_bottom_right = 12
	ps.border_width_left   = 1; ps.border_width_right  = 1
	ps.border_width_top    = 1; ps.border_width_bottom = 1
	ps.border_color = Color(0.18, 0.35, 0.65, 0.5)
	nav_panel.add_theme_stylebox_override("panel", ps)
	add_child(nav_panel)

	var nav_margin := MarginContainer.new()
	nav_margin.add_theme_constant_override("margin_left", 16)
	nav_margin.add_theme_constant_override("margin_top", 14)
	nav_margin.add_theme_constant_override("margin_right", 16)
	nav_margin.add_theme_constant_override("margin_bottom", 14)
	nav_panel.add_child(nav_margin)

	var nav_vbox := VBoxContainer.new()
	nav_vbox.custom_minimum_size = Vector2(408, 0)
	nav_vbox.add_theme_constant_override("separation", 10)
	nav_margin.add_child(nav_vbox)

	# Primary Action Button (▶ START MATCH)
	_start_btn = _make_gow_start_btn("▶  START MATCH")
	_start_btn.pressed.connect(_on_start_pressed)
	nav_vbox.add_child(_start_btn)

	# Section 1: Select Game Mode
	_add_gow_section_label(nav_vbox, "GAME MODE")
	var mode_vbox := VBoxContainer.new()
	mode_vbox.add_theme_constant_override("separation", 5)
	nav_vbox.add_child(mode_vbox)

	var mode_defs := [
		["⚔  Local PvP (2 Player)", Color(0.3, 0.8, 0.4)],
		["🔴 vs AI (Red)",           COLORS["accent_red"]],
		["🔵 vs AI (Blue)",          COLORS["accent_blu"]],
		["🌐 Host Online",           COLORS["accent_net"]],
		["🔗 Join Online",           Color(0.9, 0.5, 0.2)],
		["🏠 Host Local",            Color(0.25, 0.9, 0.75)],
		["📡 Join Local IP",         Color(0.95, 0.65, 0.2)],
	]
	var pvp_btn := _make_gow_toggle_btn(mode_defs[0][0], mode_defs[0][1], Vector2(408, 36))
	mode_vbox.add_child(pvp_btn)
	_mode_btns.append(pvp_btn)
	pvp_btn.pressed.connect(func():
		_selected_mode = 0
		_update_selections()
	)

	var mode_grid := GridContainer.new()
	mode_grid.columns = 2
	mode_grid.add_theme_constant_override("h_separation", 6)
	mode_grid.add_theme_constant_override("v_separation", 5)
	mode_vbox.add_child(mode_grid)
	for i in range(1, mode_defs.size()):
		var def = mode_defs[i]
		var btn := _make_gow_toggle_btn(def[0], def[1], Vector2(201, 34))
		mode_grid.add_child(btn)
		_mode_btns.append(btn)
		var idx := i
		btn.pressed.connect(func():
			_selected_mode = idx
			_update_selections()
		)

	# Section 2: Map Arena Selection
	_add_gow_section_label(nav_vbox, "MAP ARENA")
	var map_grid := GridContainer.new()
	map_grid.columns = 4
	map_grid.add_theme_constant_override("h_separation", 6)
	map_grid.add_theme_constant_override("v_separation", 6)
	nav_vbox.add_child(map_grid)

	var map_defs := [
		["CROSSFIRE", Color(0.25, 0.55, 0.90)],
		["CITADEL", Color(0.80, 0.45, 0.18)],
		["SWITCHBACK", Color(0.45, 0.78, 0.45)],
		["CUSTOM", Color(0.20, 0.85, 0.95)],
	]
	for i in map_defs.size():
		var def = map_defs[i]
		var btn := _make_gow_toggle_btn(def[0], def[1], Vector2(97, 34))
		btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
		btn.add_theme_font_size_override("font_size", 11)
		map_grid.add_child(btn)
		_map_btns.append(btn)
		var idx := i
		btn.pressed.connect(func():
			_selected_map = idx
			_update_selections()
		)

	_custom_map_box = VBoxContainer.new()
	_custom_map_box.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_custom_map_box)
	_build_map_btn = _make_gow_toggle_btn("🛠  BUILD CUSTOM PLANES (F7 in-game)", Color(0.20, 0.85, 0.95), Vector2(408, 34))
	_build_map_btn.pressed.connect(_open_custom_map_editor)
	_custom_map_box.add_child(_build_map_btn)

	# Section 3: Control Settings
	_controls_btn = _make_gow_toggle_btn("⚙  CONTROL SETTINGS (Keys · Mouse · F9)", Color(1.0, 0.82, 0.22), Vector2(408, 34))
	_controls_btn.pressed.connect(_open_controls_menu)
	nav_vbox.add_child(_controls_btn)

	# AI Difficulty container
	_diff_container = VBoxContainer.new()
	_diff_container.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_diff_container)
	_add_gow_section_label(_diff_container, "AI DIFFICULTY")
	var diff_hbox := HBoxContainer.new()
	diff_hbox.add_theme_constant_override("separation", 6)
	_diff_container.add_child(diff_hbox)

	var diff_defs := [["EASY", Color(0.2, 0.7, 0.3)], ["MEDIUM", Color(0.8, 0.6, 0.1)], ["HARD", Color(0.85, 0.2, 0.15)]]
	for i in diff_defs.size():
		var def = diff_defs[i]
		var btn := _make_gow_toggle_btn(def[0], def[1], Vector2(132, 34))
		btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
		diff_hbox.add_child(btn)
		_diff_btns.append(btn)
		var idx := i
		btn.pressed.connect(func():
			_selected_difficulty = idx
			_update_selections()
		)

	# Online Host container
	_host_container = VBoxContainer.new()
	_host_container.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_host_container)
	_add_gow_section_label(_host_container, "HOST ROLE & ROOM CODE")
	var role_hbox := HBoxContainer.new()
	role_hbox.add_theme_constant_override("separation", 6)
	_host_container.add_child(role_hbox)

	var role_defs := [["🎲 Random", COLORS["txt"]], ["🔴 Red", COLORS["accent_red"]], ["🔵 Blue", COLORS["accent_blu"]]]
	for i in role_defs.size():
		var def = role_defs[i]
		var btn := _make_gow_toggle_btn(def[0], def[1], Vector2(132, 34))
		btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
		role_hbox.add_child(btn)
		_host_role_btns.append(btn)
		var idx := i
		btn.pressed.connect(func():
			_host_chosen_role = idx
			_update_selections()
		)

	var room_code := NetworkManager.get_room_code() if NetworkManager else "1050"
	var code_row := HBoxContainer.new()
	code_row.add_theme_constant_override("separation", 6)
	_host_container.add_child(code_row)
	_host_code_lbl = Label.new()
	_host_code_lbl.text = "ROOM: %s  (diwall://join?room=%s)" % [room_code, room_code]
	_host_code_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_host_code_lbl.add_theme_font_size_override("font_size", 13)
	_host_code_lbl.add_theme_color_override("font_color", COLORS["highlight"])
	code_row.add_child(_host_code_lbl)
	var copy_room_btn := _make_gow_toggle_btn("Copy Link", COLORS["accent_net"], Vector2(96, 32))
	copy_room_btn.pressed.connect(func():
		var link := "diwall://join?room=%s" % room_code
		DisplayServer.clipboard_set(link)
		_set_status("Copied online link: %s" % link)
	)
	code_row.add_child(copy_room_btn)

	# Online Join container
	_join_container = VBoxContainer.new()
	_join_container.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_join_container)
	_add_gow_section_label(_join_container, "JOIN ROOM CODE OR LINK")
	_code_edit = LineEdit.new()
	_code_edit.placeholder_text = "Room Code or diwall://join?room=..."
	_code_edit.custom_minimum_size = Vector2(260, 36)
	_code_edit.add_theme_font_size_override("font_size", 14)
	if NetworkManager:
		var last_c := NetworkManager.load_last_code()
		if last_c != "": _code_edit.text = last_c
	_join_container.add_child(_code_edit)

	# Local Host container (direct ENet listen server)
	_local_host_container = VBoxContainer.new()
	_local_host_container.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_local_host_container)
	_add_gow_section_label(_local_host_container, "LOCAL HOST (DIRECT ENET)")
	var host_row := HBoxContainer.new()
	host_row.add_theme_constant_override("separation", 6)
	_local_host_container.add_child(host_row)
	var port_lbl := Label.new()
	port_lbl.text = "PORT"
	port_lbl.add_theme_font_size_override("font_size", 12)
	host_row.add_child(port_lbl)
	_local_port_edit = LineEdit.new()
	_local_port_edit.text = "7788"
	_local_port_edit.placeholder_text = "7788"
	_local_port_edit.custom_minimum_size = Vector2(86, 34)
	_local_port_edit.add_theme_font_size_override("font_size", 14)
	host_row.add_child(_local_port_edit)
	var bots_lbl := Label.new()
	bots_lbl.text = "BOTS 0-8"
	bots_lbl.add_theme_font_size_override("font_size", 12)
	host_row.add_child(bots_lbl)
	_local_bots_edit = LineEdit.new()
	_local_bots_edit.text = "0"
	_local_bots_edit.placeholder_text = "0"
	_local_bots_edit.custom_minimum_size = Vector2(60, 34)
	_local_bots_edit.add_theme_font_size_override("font_size", 14)
	host_row.add_child(_local_bots_edit)

	var lan_row := HBoxContainer.new()
	lan_row.add_theme_constant_override("separation", 6)
	_local_host_container.add_child(lan_row)
	_lan_ip_lbl = Label.new()
	_lan_ip_lbl.text = _lan_addresses_text()
	_lan_ip_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lan_ip_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lan_ip_lbl.custom_minimum_size = Vector2(220, 34)
	_lan_ip_lbl.add_theme_font_size_override("font_size", 11)
	_lan_ip_lbl.add_theme_color_override("font_color", COLORS["highlight"])
	lan_row.add_child(_lan_ip_lbl)
	_local_port_edit.text_changed.connect(func(_t: String):
		if _lan_ip_lbl:
			_lan_ip_lbl.text = _lan_addresses_text()
	)
	var copy_btn := _make_gow_toggle_btn("Copy Link", COLORS["accent_net"], Vector2(96, 34))
	copy_btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
	copy_btn.pressed.connect(_on_copy_ip_pressed)
	lan_row.add_child(copy_btn)
	var lan_hint := Label.new()
	lan_hint.text = "Same Wi-Fi/LAN only · Use 'Host Online' for internet friends"
	lan_hint.add_theme_font_size_override("font_size", 10)
	lan_hint.add_theme_color_override("font_color", COLORS["sub"])
	_local_host_container.add_child(lan_hint)

	var local_host_btn := _make_gow_toggle_btn("▶ HOST LOCAL MATCH", Color(0.25, 0.9, 0.75), Vector2(408, 36))
	local_host_btn.pressed.connect(_on_local_host_pressed)
	_local_host_container.add_child(local_host_btn)

	# Local Join container (direct ENet, bypasses matchmaker/relay)
	_local_join_container = VBoxContainer.new()
	_local_join_container.add_theme_constant_override("separation", 4)
	nav_vbox.add_child(_local_join_container)
	_add_gow_section_label(_local_join_container, "JOIN LOCAL IP (NO MATCHMAKER)")
	_local_addr_edit = LineEdit.new()
	_local_addr_edit.text = "127.0.0.1:7788"
	_local_addr_edit.placeholder_text = "IP:PORT (e.g. 127.0.0.1:7788)"
	_local_addr_edit.custom_minimum_size = Vector2(408, 36)
	_local_addr_edit.add_theme_font_size_override("font_size", 14)
	_local_join_container.add_child(_local_addr_edit)
	var local_join_btn := _make_gow_toggle_btn("▶ JOIN LOCAL IP", Color(0.95, 0.65, 0.2), Vector2(408, 36))
	local_join_btn.pressed.connect(_on_local_join_pressed)
	_local_join_container.add_child(local_join_btn)

	# Status Label
	_status_lbl = Label.new()
	_status_lbl.text = ""
	_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_lbl.custom_minimum_size = Vector2(408, 0)
	_status_lbl.add_theme_font_size_override("font_size", 13)
	_status_lbl.add_theme_color_override("font_color", COLORS["accent_net"])
	nav_vbox.add_child(_status_lbl)

	# Controls Legend Box (Left Side)
	_add_gow_controls_legend(nav_vbox)

	# 4. Bottom Right Status Info (God of War Ragnarok style)
	var status_info := Label.new()
	status_info.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	status_info.offset_left = -380
	status_info.offset_top = -36
	status_info.offset_right = -24
	status_info.offset_bottom = -12
	status_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	status_info.text = "Dual-Dimension Engine v0.2.0 (100%)"
	status_info.add_theme_font_size_override("font_size", 12)
	status_info.add_theme_color_override("font_color", Color(0.85, 0.9, 1.0, 0.75))
	add_child(status_info)


# ====================================================================
# HELPERS & STYLES
# ====================================================================
func _generate_left_dark_gradient() -> GradientTexture2D:
	var tex := GradientTexture2D.new()
	var grad := Gradient.new()
	grad.set_color(0, Color(0.02, 0.03, 0.06, 0.98))
	grad.set_color(1, Color(0.02, 0.03, 0.06, 0.00))
	tex.gradient = grad
	tex.fill_from = Vector2(0.0, 0.5)
	tex.fill_to = Vector2(0.48, 0.5)
	tex.width = 512
	tex.height = 512
	return tex


func _add_gow_section_label(parent: Control, txt: String) -> void:
	var lbl := Label.new()
	lbl.text = txt
	lbl.add_theme_font_size_override("font_size", 11)
	lbl.add_theme_color_override("font_color", Color(0.5, 0.65, 0.85))
	parent.add_child(lbl)


func _make_gow_start_btn(txt: String) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.custom_minimum_size = Vector2(408, 46)
	btn.add_theme_font_size_override("font_size", 18)
	btn.add_theme_color_override("font_color", Color(0.04, 0.05, 0.1))

	var s_n := StyleBoxFlat.new()
	s_n.bg_color = Color(1.0, 0.82, 0.22)
	s_n.border_width_left = 3; s_n.border_width_right = 3
	s_n.border_width_top = 3; s_n.border_width_bottom = 3
	s_n.border_color = Color(1.0, 0.95, 0.7)
	s_n.corner_radius_top_left     = 8
	s_n.corner_radius_top_right    = 8
	s_n.corner_radius_bottom_left  = 8
	s_n.corner_radius_bottom_right = 8

	var s_h := s_n.duplicate() as StyleBoxFlat
	s_h.bg_color = Color(1.0, 0.92, 0.38)
	s_h.border_color = Color(1.0, 1.0, 0.85)

	var s_p := s_n.duplicate() as StyleBoxFlat
	s_p.bg_color = Color(0.85, 0.68, 0.15)

	btn.add_theme_stylebox_override("normal",  s_n)
	btn.add_theme_stylebox_override("hover",   s_h)
	btn.add_theme_stylebox_override("pressed", s_p)
	btn.add_theme_stylebox_override("focus",   s_h)
	return btn


func _make_gow_toggle_btn(txt: String, accent: Color, sz: Vector2 = Vector2(360, 36)) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.custom_minimum_size = sz
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.add_theme_font_size_override("font_size", 13)
	btn.add_theme_color_override("font_color", Color(0.85, 0.88, 0.95))
	btn.add_theme_stylebox_override("normal",  _gow_btn_style(COLORS["btn_bg"], accent, false))
	btn.add_theme_stylebox_override("hover",   _gow_btn_style(COLORS["btn_hover"], accent, false))
	btn.add_theme_stylebox_override("pressed", _gow_btn_style(accent.darkened(0.3), accent, true))
	btn.add_theme_stylebox_override("focus",   _gow_btn_style(COLORS["btn_hover"], accent, false))
	return btn


func _gow_btn_style(bg: Color, border: Color, selected: bool) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_width_left = 3 if selected else 1
	s.border_width_right = 1; s.border_width_top = 1; s.border_width_bottom = 1
	s.border_color = border if selected else Color(border.r, border.g, border.b, 0.3)
	s.corner_radius_top_left     = 6
	s.corner_radius_top_right    = 6
	s.corner_radius_bottom_left  = 6
	s.corner_radius_bottom_right = 6
	return s


func _add_gow_controls_legend(parent: Control) -> void:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(408, 0)
	
	var ps := StyleBoxFlat.new()
	ps.bg_color = Color(0.04, 0.06, 0.12, 0.75)
	ps.corner_radius_top_left = 6; ps.corner_radius_top_right = 6
	ps.corner_radius_bottom_left = 6; ps.corner_radius_bottom_right = 6
	ps.border_width_left = 1; ps.border_width_right = 1
	ps.border_width_top = 1; ps.border_width_bottom = 1
	ps.border_color = Color(0.2, 0.4, 0.7, 0.4)
	panel.add_theme_stylebox_override("panel", ps)
	parent.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_bottom", 8)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 3)
	margin.add_child(vbox)

	var bindings := [
		"🔴 P1: [WASD] Move · [Space/C] Rise/Sink · [F] Fly · [LMB/RMB] Fire · [1-5/Q/X/E/T] Kit",
		"🔵 P2: [KP 8/5/4/6] Move · [KP 7/9/0] Ant-Man · [KP / * -] Shield · [KP 1] Clone · [F5] Glue",
		"⚙ [H] Help · [F1/F2] Cam · [F7] Map Builder · [F8] Swap · [F9] Controls · [Ctrl+R] Restart",
	]
	for txt in bindings:
		var lbl := Label.new()
		lbl.text = txt
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.add_theme_font_size_override("font_size", 11)
		lbl.add_theme_color_override("font_color", Color(0.75, 0.82, 0.95))
		vbox.add_child(lbl)


# ====================================================================
# EVENT HANDLERS & MATCH LAUNCH
# ====================================================================
func _update_selections() -> void:
	var is_ai := (_selected_mode == 1 or _selected_mode == 2)
	var is_host := (_selected_mode == 3)
	var is_join := (_selected_mode == 4)
	var is_local_host := (_selected_mode == 5)
	var is_local_join := (_selected_mode == 6)

	# Toggle sub-containers
	if _diff_container: _diff_container.visible = is_ai
	if _host_container: _host_container.visible = is_host
	if _join_container: _join_container.visible = is_join
	if _local_host_container: _local_host_container.visible = is_local_host
	if _local_join_container: _local_join_container.visible = is_local_join

	# Highlight mode buttons
	var mode_colors := [
		Color(0.3, 0.8, 0.4),
		COLORS["accent_red"],
		COLORS["accent_blu"],
		COLORS["accent_net"],
		Color(0.9, 0.5, 0.2),
		Color(0.25, 0.9, 0.75),
		Color(0.95, 0.65, 0.2)
	]
	for i in _mode_btns.size():
		var btn := _mode_btns[i]
		var sel := (i == _selected_mode)
		var accent: Color = mode_colors[i]
		btn.add_theme_stylebox_override("normal", _gow_btn_style(
			accent.darkened(0.55) if sel else COLORS["btn_bg"], accent, sel))
		btn.modulate = Color.WHITE if sel else Color(0.75, 0.78, 0.85)

	# Highlight difficulty buttons
	var diff_colors := [Color(0.20, 0.65, 0.25), Color(0.80, 0.60, 0.10), Color(0.85, 0.15, 0.12)]
	for i in _diff_btns.size():
		var btn := _diff_btns[i]
		var sel := (i == _selected_difficulty)
		var accent: Color = diff_colors[i]
		btn.add_theme_stylebox_override("normal", _gow_btn_style(
			accent.darkened(0.5) if sel else COLORS["btn_bg"], accent, sel))
		btn.modulate = Color.WHITE if sel else Color(0.65, 0.68, 0.75)

	# Highlight arena buttons
	var map_colors := [Color(0.25, 0.55, 0.90), Color(0.80, 0.45, 0.18), Color(0.45, 0.78, 0.45), Color(0.20, 0.85, 0.95)]
	for i in _map_btns.size():
		var btn := _map_btns[i]
		var sel := (i == _selected_map)
		var accent: Color = map_colors[i]
		btn.add_theme_stylebox_override("normal", _gow_btn_style(
			accent.darkened(0.5) if sel else COLORS["btn_bg"], accent, sel))
		btn.modulate = Color.WHITE if sel else Color(0.65, 0.68, 0.75)

	if _custom_map_box:
		_custom_map_box.visible = (_selected_map == GameManager.MAP_CUSTOM)
	if _build_map_btn and GameManager:
		var cnt: int = GameManager.custom_planes.size()
		_build_map_btn.text = "🛠  BUILD CUSTOM PLANES (%d saved · F7)" % cnt

	# Highlight host role buttons
	var role_colors := [COLORS["txt"], COLORS["accent_red"], COLORS["accent_blu"]]
	for i in _host_role_btns.size():
		var btn := _host_role_btns[i]
		var sel := (i == _host_chosen_role)
		var accent: Color = role_colors[i]
		btn.add_theme_stylebox_override("normal", _gow_btn_style(
			accent.darkened(0.5) if sel else COLORS["btn_bg"], accent, sel))
		btn.modulate = Color.WHITE if sel else Color(0.65, 0.68, 0.75)


func _open_custom_map_editor() -> void:
	if _map_editor and is_instance_valid(_map_editor):
		return
	var ed_script := preload("res://Scripts/CustomMapEditor.gd")
	_map_editor = ed_script.new()
	add_child(_map_editor)
	_map_editor.connect("closed", func(saved: bool):
		_map_editor = null
		if saved:
			_selected_map = GameManager.MAP_CUSTOM
		_update_selections()
	)


func _open_controls_menu() -> void:
	if _controls_menu and is_instance_valid(_controls_menu):
		return
	var cm_script := preload("res://Scripts/ControlsMenu.gd")
	_controls_menu = cm_script.new()
	add_child(_controls_menu)
	_controls_menu.connect("closed", func():
		_controls_menu = null
	)


func _on_start_pressed() -> void:
	GameManager.selected_map = _selected_map

	match _selected_mode:
		0: # Local PvP
			GameManager.ai_mode = false
			NetworkManager.is_online = false
			play_requested.emit()
		1: # vs AI (Human Red)
			GameManager.ai_mode = true
			GameManager.ai_plays_as = 2
			GameManager.ai_difficulty = _selected_difficulty
			NetworkManager.is_online = false
			play_requested.emit()
		2: # vs AI (Human Blue)
			GameManager.ai_mode = true
			GameManager.ai_plays_as = 1
			GameManager.ai_difficulty = _selected_difficulty
			NetworkManager.is_online = false
			play_requested.emit()
		3: # Host Online
			GameManager.ai_mode = false
			NetworkManager.is_online = true
			var role: int = _host_chosen_role
			if role == 0: role = 1 if (randf() < 0.5) else 2
			NetworkManager.set_local_pid(role)
			_set_status("Starting online room...")
			await NetworkManager.fetch_relay_token()
			var err := NetworkManager.start_host(role)
			if err != "":
				_set_status("Host failed: " + err, true)
				return
			_enter_room_lobby(true)
		4: # Join Online
			GameManager.ai_mode = false
			NetworkManager.is_online = true
			var raw_code := _code_edit.text.strip_edges() if _code_edit else ""
			var code := NetworkManager.parse_join_target(raw_code)
			if code == "": code = "1050"
			_set_status("Joining room '%s'..." % code)
			NetworkManager.save_last_code(code)
			await NetworkManager.fetch_relay_token()
			_hook_room_client_signals()
			var err := NetworkManager.start_client(code)
			if err != "":
				_set_status("Join failed: " + err, true)
				return
			_enter_room_lobby(false)
		5: # Host Local Match
			_on_local_host_pressed()
		6: # Join Local IP
			_on_local_join_pressed()


# ── Local-hosted ENet UI ───────────────────────────────────────────────────────
func _lan_addresses_text() -> String:
	var addrs := NetworkManager.get_private_lan_addresses() if NetworkManager else []
	var port_str := _local_port_edit.text.strip_edges() if _local_port_edit else "7788"
	if port_str == "": port_str = "7788"
	var primary := str(addrs[0]) if not addrs.is_empty() else "127.0.0.1"
	return "Invite: diwall://join?host=%s:%s" % [primary, port_str]


func _set_status(msg: String, is_error: bool = false) -> void:
	if not _status_lbl:
		return
	_status_lbl.text = msg
	_status_lbl.add_theme_color_override("font_color",
		Color(1.0, 0.4, 0.35) if is_error else COLORS["accent_net"])


func _on_copy_ip_pressed() -> void:
	var addrs := NetworkManager.get_private_lan_addresses() if NetworkManager else []
	var port_str := _local_port_edit.text.strip_edges() if _local_port_edit else "7788"
	var host_ip := str(addrs[0]) if not addrs.is_empty() else "127.0.0.1"
	var link := "diwall://join?host=%s:%s" % [host_ip, port_str]
	DisplayServer.clipboard_set(link)
	_set_status("Copied %s to clipboard." % link)


func _parse_local_target(raw: String) -> Dictionary:
	var txt := NetworkManager.parse_join_target(raw) if NetworkManager else raw.strip_edges()
	if txt == "":
		txt = "127.0.0.1:7788"
	var host := txt
	var port := 7788
	if txt.contains(":"):
		var parts := txt.rsplit(":", true, 1)
		host = parts[0].strip_edges()
		port = int(parts[1].strip_edges())
	if host == "":
		host = "127.0.0.1"
	if port < 1 or port > 65535:
		return {"error": "Invalid port in '%s' (use IP:PORT, 1-65535)." % txt}
	return {"host": host, "port": port, "error": ""}


func _on_local_host_pressed() -> void:
	GameManager.selected_map = _selected_map
	GameManager.ai_mode = false
	var port_str := _local_port_edit.text.strip_edges() if _local_port_edit else "7788"
	var port := int(port_str)
	if port < 1 or port > 65535:
		_set_status("Invalid port '%s' (use 1-65535)." % port_str, true)
		return
	var bots := clampi(int(_local_bots_edit.text.strip_edges()), 0, 8) if _local_bots_edit else 0
	_set_status("Starting local ENet server on port %d..." % port)
	NetworkManager.is_online = true
	NetworkManager.set_local_pid(1)
	var err := NetworkManager.start_server("enet", 0, port, "", true)
	if err != "" or NetworkManager.server_port != port:
		if err == "":
			NetworkManager.stop()
			err = "Port %d is busy (server could not bind)." % port
		_set_status("Local host failed: " + err, true)
		return
	NetworkManager.set_local_bots(bots)
	_set_status("Hosting port %d | %s | Players: %d" % [port, _lan_addresses_text(), NetworkManager.get_roster().size()])
	_enter_room_lobby(true)


func _on_local_join_pressed() -> void:
	GameManager.selected_map = _selected_map
	GameManager.ai_mode = false
	var raw := _local_addr_edit.text if _local_addr_edit else "127.0.0.1:7788"
	var parsed := _parse_local_target(raw)
	if str(parsed.get("error", "")) != "":
		_set_status(str(parsed["error"]), true)
		return
	var host := str(parsed["host"])
	var port := int(parsed["port"])
	_join_target = "%s:%d" % [host, port]
	_set_status("Connecting to %s..." % _join_target)
	_hook_room_client_signals()
	NetworkManager.last_local_error = ""
	var err := NetworkManager.connect_client("enet", host, port)
	if err != "":
		_set_status("Cannot connect to %s — %s" % [_join_target, err], true)
		return
	if is_instance_valid(_join_timeout):
		_join_timeout.stop()
	_join_timeout = Timer.new()
	_join_timeout.one_shot = true
	_join_timeout.wait_time = 5.0
	_join_timeout.timeout.connect(_on_local_join_timeout)
	add_child(_join_timeout)
	_join_timeout.start()
	_enter_room_lobby(false)


func _on_local_connection_failed() -> void:
	if is_instance_valid(_join_timeout):
		_join_timeout.stop()
	if _in_room_lobby:
		_leave_room_lobby()
	var msg := "Host %s unreachable or closed the room." % _join_target if _join_target != "" else "Connection failed or host closed the room."
	NetworkManager.last_local_error = msg
	_set_status(msg, true)


func _on_local_connected() -> void:
	if is_instance_valid(_join_timeout):
		_join_timeout.stop()
	if _selected_mode == 6:
		_set_status("Connected to %s." % _join_target)
	if _in_room_lobby:
		_refresh_room_lobby()


# ====================================================================
# FREE FIRE-STYLE CUSTOM ROOM LOBBY
# ====================================================================
func _hook_room_client_signals() -> void:
	if not NetworkManager:
		return
	if not NetworkManager.connection_failed.is_connected(_on_local_connection_failed):
		NetworkManager.connection_failed.connect(_on_local_connection_failed)
	if not NetworkManager.connected.is_connected(_on_local_connected):
		NetworkManager.connected.connect(_on_local_connected)
	if not NetworkManager.peer_disconnected.is_connected(_on_room_host_disconnected):
		NetworkManager.peer_disconnected.connect(_on_room_host_disconnected)
	if not NetworkManager.match_start_received.is_connected(_on_room_match_start_received):
		NetworkManager.match_start_received.connect(_on_room_match_start_received)
	if not NetworkManager.is_registered_netbus_handler("start_match"):
		NetworkManager.register_handler("start_match", func(_t: String, _p: Dictionary, _s: int, _e: Dictionary):
			_on_room_match_start_received()
		)


func _build_room_lobby() -> void:
	_room_panel = PanelContainer.new()
	_room_panel.name = "CustomRoomLobby"
	_room_panel.set_anchors_preset(Control.PRESET_CENTER)
	_room_panel.offset_left = -410
	_room_panel.offset_top = -270
	_room_panel.offset_right = 410
	_room_panel.offset_bottom = 270

	var ps := StyleBoxFlat.new()
	ps.bg_color = Color(0.03, 0.05, 0.10, 0.94)
	ps.border_width_left = 2; ps.border_width_right = 2
	ps.border_width_top = 2; ps.border_width_bottom = 2
	ps.border_color = Color(1.0, 0.78, 0.22, 0.75)
	ps.corner_radius_top_left = 14; ps.corner_radius_top_right = 14
	ps.corner_radius_bottom_left = 14; ps.corner_radius_bottom_right = 14
	_room_panel.add_theme_stylebox_override("panel", ps)
	add_child(_room_panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 22)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_right", 22)
	margin.add_theme_constant_override("margin_bottom", 18)
	_room_panel.add_child(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 14)
	margin.add_child(root)

	# Header Row: Title + Player Count
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 12)
	root.add_child(hdr)

	_room_title_lbl = Label.new()
	_room_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_title_lbl.add_theme_font_size_override("font_size", 22)
	_room_title_lbl.add_theme_color_override("font_color", COLORS["highlight"])
	hdr.add_child(_room_title_lbl)

	_room_count_lbl = Label.new()
	_room_count_lbl.add_theme_font_size_override("font_size", 15)
	_room_count_lbl.add_theme_color_override("font_color", COLORS["accent_net"])
	hdr.add_child(_room_count_lbl)

	# Invite Link Bar
	var link_panel := PanelContainer.new()
	var lps := StyleBoxFlat.new()
	lps.bg_color = Color(0.06, 0.09, 0.16, 0.9)
	lps.border_width_left = 1; lps.border_width_right = 1
	lps.border_width_top = 1; lps.border_width_bottom = 1
	lps.border_color = Color(0.25, 0.72, 0.95, 0.45)
	lps.corner_radius_top_left = 8; lps.corner_radius_top_right = 8
	lps.corner_radius_bottom_left = 8; lps.corner_radius_bottom_right = 8
	link_panel.add_theme_stylebox_override("panel", lps)
	root.add_child(link_panel)

	var lm := MarginContainer.new()
	lm.add_theme_constant_override("margin_left", 12)
	lm.add_theme_constant_override("margin_top", 8)
	lm.add_theme_constant_override("margin_right", 12)
	lm.add_theme_constant_override("margin_bottom", 8)
	link_panel.add_child(lm)

	var link_row := HBoxContainer.new()
	link_row.add_theme_constant_override("separation", 10)
	lm.add_child(link_row)

	_room_link_lbl = Label.new()
	_room_link_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_link_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_room_link_lbl.add_theme_font_size_override("font_size", 13)
	_room_link_lbl.add_theme_color_override("font_color", COLORS["txt"])
	link_row.add_child(_room_link_lbl)

	_room_copy_btn = _make_gow_toggle_btn("📋 COPY INVITE LINK", COLORS["accent_net"], Vector2(156, 34))
	_room_copy_btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_room_copy_btn.pressed.connect(func():
		if NetworkManager:
			DisplayServer.clipboard_set(NetworkManager.get_share_link())
			_room_copy_btn.text = "✓ COPIED!"
			get_tree().create_timer(1.5).timeout.connect(func():
				if is_instance_valid(_room_copy_btn):
					_room_copy_btn.text = "📋 COPY INVITE LINK"
			)
	)
	link_row.add_child(_room_copy_btn)

	# 2-Team Roster Columns (Free Fire VS Room Style)
	var teams_row := HBoxContainer.new()
	teams_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	teams_row.add_theme_constant_override("separation", 14)
	root.add_child(teams_row)

	var red_col := VBoxContainer.new()
	red_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	red_col.add_theme_constant_override("separation", 8)
	teams_row.add_child(red_col)
	var red_hdr := Label.new()
	red_hdr.text = "🔴 TEAM RED (SOLDIER)"
	red_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	red_hdr.add_theme_font_size_override("font_size", 14)
	red_hdr.add_theme_color_override("font_color", COLORS["accent_red"])
	red_col.add_child(red_hdr)
	var red_scroll := ScrollContainer.new()
	red_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	red_col.add_child(red_scroll)
	_room_red_vbox = VBoxContainer.new()
	_room_red_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_red_vbox.add_theme_constant_override("separation", 6)
	red_scroll.add_child(_room_red_vbox)

	var vs_lbl := Label.new()
	vs_lbl.text = "VS"
	vs_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	vs_lbl.add_theme_font_size_override("font_size", 24)
	vs_lbl.add_theme_color_override("font_color", COLORS["highlight"])
	teams_row.add_child(vs_lbl)

	var blu_col := VBoxContainer.new()
	blu_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	blu_col.add_theme_constant_override("separation", 8)
	teams_row.add_child(blu_col)
	var blu_hdr := Label.new()
	blu_hdr.text = "🔵 TEAM BLUE (ASSASSIN)"
	blu_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	blu_hdr.add_theme_font_size_override("font_size", 14)
	blu_hdr.add_theme_color_override("font_color", COLORS["accent_blu"])
	blu_col.add_child(blu_hdr)
	var blu_scroll := ScrollContainer.new()
	blu_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	blu_col.add_child(blu_scroll)
	_room_blu_vbox = VBoxContainer.new()
	_room_blu_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_blu_vbox.add_theme_constant_override("separation", 6)
	blu_scroll.add_child(_room_blu_vbox)

	# Bottom Footer: Leave + Start Match
	var footer := HBoxContainer.new()
	footer.add_theme_constant_override("separation", 12)
	root.add_child(footer)

	var leave_btn := _make_gow_toggle_btn("✕ LEAVE ROOM", COLORS["accent_red"], Vector2(150, 44))
	leave_btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
	leave_btn.pressed.connect(_leave_room_lobby)
	footer.add_child(leave_btn)

	_room_wait_lbl = Label.new()
	_room_wait_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_room_wait_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_room_wait_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_room_wait_lbl.add_theme_font_size_override("font_size", 14)
	_room_wait_lbl.add_theme_color_override("font_color", COLORS["sub"])
	footer.add_child(_room_wait_lbl)

	_room_start_btn = _make_gow_start_btn("▶  START MATCH")
	_room_start_btn.custom_minimum_size = Vector2(230, 44)
	_room_start_btn.pressed.connect(_on_room_start_pressed)
	footer.add_child(_room_start_btn)


func _enter_room_lobby(as_host: bool) -> void:
	if _room_panel == null:
		_build_room_lobby()
	_in_room_lobby = true
	if _nav_panel:
		_nav_panel.visible = false
	_room_panel.visible = true
	if NetworkManager and not NetworkManager.roster_changed.is_connected(_on_room_roster_changed):
		NetworkManager.roster_changed.connect(_on_room_roster_changed)
	if _room_start_btn:
		_room_start_btn.visible = as_host
	_refresh_room_lobby()


func _leave_room_lobby() -> void:
	_in_room_lobby = false
	if is_instance_valid(_join_timeout):
		_join_timeout.stop()
	if NetworkManager:
		NetworkManager.stop()
	if _room_panel:
		_room_panel.visible = false
	if _nav_panel:
		_nav_panel.visible = true


func _on_room_roster_changed(_roster: Array) -> void:
	if _in_room_lobby:
		_refresh_room_lobby()


func _on_room_host_disconnected() -> void:
	if _in_room_lobby and not NetworkManager.is_host:
		_leave_room_lobby()
		_set_status("Host closed the room.", true)


func _on_room_match_start_received() -> void:
	if _in_room_lobby:
		_in_room_lobby = false
		if _room_panel:
			_room_panel.visible = false
		play_requested.emit()


func _on_room_start_pressed() -> void:
	if not NetworkManager or not NetworkManager.is_host:
		return
	_in_room_lobby = false
	if _room_panel:
		_room_panel.visible = false
	NetworkManager.broadcast_start_match()
	play_requested.emit()


func _make_room_slot_card(title: String, badge: String, accent: Color, filled: bool) -> PanelContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(0, 48)
	var s := StyleBoxFlat.new()
	s.bg_color = accent.darkened(0.68) if filled else Color(0.05, 0.07, 0.12, 0.55)
	s.border_width_left = 3 if filled else 1
	s.border_width_right = 1; s.border_width_top = 1; s.border_width_bottom = 1
	s.border_color = accent if filled else Color(accent.r, accent.g, accent.b, 0.25)
	s.corner_radius_top_left = 8; s.corner_radius_top_right = 8
	s.corner_radius_bottom_left = 8; s.corner_radius_bottom_right = 8
	card.add_theme_stylebox_override("panel", s)

	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", 12)
	m.add_theme_constant_override("margin_right", 12)
	card.add_child(m)

	var row := HBoxContainer.new()
	m.add_child(row)
	var t := Label.new()
	t.text = title
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	t.add_theme_font_size_override("font_size", 13)
	t.add_theme_color_override("font_color", COLORS["txt"] if filled else COLORS["sub"])
	row.add_child(t)

	var b := Label.new()
	b.text = badge
	b.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	b.add_theme_font_size_override("font_size", 12)
	b.add_theme_color_override("font_color", Color(0.35, 0.95, 0.5) if filled else COLORS["sub"])
	row.add_child(b)
	return card


func _refresh_room_lobby() -> void:
	if not _room_panel or not NetworkManager:
		return
	var mode_tag := "LOCAL ENET ROOM" if NetworkManager.is_enet() else "ONLINE ROOM"
	var map_name := GameManager.get_map_name() if GameManager else "CROSSFIRE"
	_room_title_lbl.text = "CUSTOM ROOM  ·  %s  ·  %s" % [mode_tag, map_name]
	_room_link_lbl.text = "INVITE LINK:  %s" % NetworkManager.get_share_link()

	var roster := NetworkManager.get_roster()
	var my_pid: int = int(NetworkManager.get_local_pid())
	_room_count_lbl.text = "PLAYERS: %d" % roster.size()

	for c in _room_red_vbox.get_children():
		c.queue_free()
	for c in _room_blu_vbox.get_children():
		c.queue_free()

	var red_count := 0
	var blu_count := 0
	for entry in roster:
		var pid := int(entry.get("pid", 0))
		var is_bot := bool(entry.get("bot", false))
		var is_me := (pid == my_pid and not is_bot)
		var role_name := "IRON MAN" if (pid % 2 == 1) else "ANT-MAN / BLUE"
		var tags: Array[String] = []
		if pid == 1 and NetworkManager.is_host and is_me:
			tags.append("HOST")
		if is_me:
			tags.append("YOU")
		if is_bot:
			tags.append("BOT")
		var suffix := " (" + ", ".join(tags) + ")" if not tags.is_empty() else ""
		var label_txt := "P%d · %s%s" % [pid, role_name, suffix]
		var card := _make_room_slot_card(label_txt, "● READY", COLORS["accent_red"] if (pid % 2 == 1) else COLORS["accent_blu"], true)
		if pid % 2 == 1:
			_room_red_vbox.add_child(card)
			red_count += 1
		else:
			_room_blu_vbox.add_child(card)
			blu_count += 1

	if red_count == 0:
		_room_red_vbox.add_child(_make_room_slot_card("Waiting for Red player...", "EMPTY", COLORS["accent_red"], false))
	if blu_count == 0:
		_room_blu_vbox.add_child(_make_room_slot_card("Waiting for Blue opponent...", "EMPTY", COLORS["accent_blu"], false))

	if NetworkManager.is_host:
		if roster.size() >= 2:
			_room_wait_lbl.text = "Opponent joined! Ready to start."
			_room_start_btn.text = "▶  START MATCH"
		else:
			_room_wait_lbl.text = "Share the invite link so your friend can join."
			_room_start_btn.text = "▶  START (SOLO / WAIT)"
	else:
		_room_wait_lbl.text = "⏳ Connected! Waiting for host to start..." if not roster.is_empty() else "⏳ Connecting to room..."


func _on_local_join_timeout() -> void:
	if NetworkManager.is_online and not NetworkManager.is_host and NetworkManager.get_roster().size() < 2:
		var msg := "Host %s did not respond (check IP, port, and firewall)." % _join_target
		NetworkManager.last_local_error = msg
		_set_status(msg, true)
		NetworkManager.stop()
