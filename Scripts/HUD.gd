extends CanvasLayer
## HUD.gd — health bars, current-mode banner, dimension-swap flash overlay, and
## the win banner. The flash turns GameManager's print cues into a real
## screen effect (red for Soldier dominance, blue for Assassin dominance).

@export var p1_bar: ProgressBar
@export var p2_bar: ProgressBar
@export var mode_label: Label
@export var winner_label: Label
@export var flash: ColorRect          # full-screen overlay, starts transparent
@export var hitmarker: Control        # Free Fire style ✕ that pops on a connect
@export var weapon_popup: Control     # Gun name pop-up banner

@export var flash_duration: float = 0.45
@export var flash_peak_alpha: float = 0.55

var _flash_t: float = 0.0
var _flash_rgb: Color = Color(1, 0, 0)
var _hit_t: float = 0.0
var _weapon_pop_t: float = 0.0
const HITMARKER_DURATION := 0.18

const RED_CUE := Color(1.0, 0.15, 0.15)
const BLUE_CUE := Color(0.2, 0.4, 1.0)

# ── N-player compact scoreboard (shown automatically when roster > 2) ──
var _scoreboard_panel: PanelContainer
var _scoreboard_vbox: VBoxContainer
var _scoreboard_rows: Dictionary = {}   # pid -> Label
var _scoreboard_pids: Array = []
var _scoreboard_t: float = 0.0

# ── Online / Local lobby link & countdown ──
var _lobby_box: HBoxContainer
var _lobby_lbl: Label
var _copy_link_btn: Button
var _copy_feedback_t: float = 0.0
var _countdown_lbl: Label
var _countdown_fight_t: float = 0.0

# ── Key-help overlay ──
var _help_panel: PanelContainer
var _help_visible: bool = false


var _rematch_modal: PanelContainer
var _rematch_title_lbl: Label

func _ready() -> void:
	GameManager.health_changed.connect(_on_health_changed)
	GameManager.mode_changed.connect(_on_mode_changed)
	GameManager.swap_incoming.connect(_on_swap_incoming)
	GameManager.game_over.connect(_on_game_over)
	GameManager.match_restarted.connect(_on_match_restarted)
	GameManager.damage_dealt.connect(_on_damage_dealt)
	GameManager.weapon_changed.connect(_on_weapon_changed)
	GameManager.scores_changed.connect(_refresh_scoreboard)
	GameManager.round_state_changed.connect(_on_round_state_changed)
	if GameManager.has_signal("countdown_changed"):
		GameManager.countdown_changed.connect(_on_countdown_changed)
	if NetworkManager and NetworkManager.has_signal("roster_changed"):
		NetworkManager.roster_changed.connect(_refresh_scoreboard)

	_on_health_changed(1, GameManager.get_health(1), GameManager.max_health)
	_on_health_changed(2, GameManager.get_health(2), GameManager.max_health)
	_on_mode_changed(GameManager.is_3d_mode)
	_refresh_scoreboard()
	_refresh_lobby_status()

	if winner_label:
		winner_label.visible = false
	if hitmarker:
		hitmarker.visible = false
	if weapon_popup:
		weapon_popup.visible = false
	if flash:
		flash.color = Color(_flash_rgb, 0.0)


func _process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_process_prof(delta)
	GameManager.prof_add("hud", __pt)


func _process_prof(delta: float) -> void:
	if _flash_t > 0.0 and flash:
		_flash_t -= delta
		var a: float = clampf(_flash_t / flash_duration, 0.0, 1.0) * flash_peak_alpha
		flash.color = Color(_flash_rgb, a)

	if _hit_t > 0.0 and hitmarker:
		_hit_t -= delta
		hitmarker.modulate.a = clampf(_hit_t / HITMARKER_DURATION, 0.0, 1.0)
		if _hit_t <= 0.0:
			hitmarker.visible = false

	if _copy_feedback_t > 0.0:
		_copy_feedback_t = maxf(_copy_feedback_t - delta, 0.0)
		if _copy_feedback_t <= 0.0 and _copy_link_btn:
			_copy_link_btn.text = "Copy Link"

	if _countdown_fight_t > 0.0 and _countdown_lbl:
		_countdown_fight_t = maxf(_countdown_fight_t - delta, 0.0)
		_countdown_lbl.modulate.a = clampf(_countdown_fight_t / 0.35, 0.0, 1.0)
		if _countdown_fight_t <= 0.0:
			_countdown_lbl.visible = false

	if _weapon_pop_t > 0.0 and weapon_popup:
		_weapon_pop_t -= delta
		if _weapon_pop_t <= 0.4:
			weapon_popup.modulate.a = clampf(_weapon_pop_t / 0.4, 0.0, 1.0)
		if _weapon_pop_t <= 0.0:
			weapon_popup.visible = false

	if _scoreboard_panel != null and _scoreboard_panel.visible or (_lobby_lbl != null and _lobby_lbl.visible):
		_scoreboard_t -= delta
		if _scoreboard_t <= 0.0:
			_scoreboard_t = 0.25
			_refresh_scoreboard()
			_refresh_lobby_status()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if (event as InputEventKey).keycode == KEY_F6 and NetworkManager and NetworkManager.is_online:
			_copy_host_link()
			get_viewport().set_input_as_handled()


func _on_weapon_changed(_player_id: int, weapon_name: String) -> void:
	if weapon_popup:
		weapon_popup.visible = true
		weapon_popup.modulate.a = 1.0
		weapon_popup.pivot_offset = weapon_popup.size / 2.0
		weapon_popup.scale = Vector2(0.75, 0.75)
		
		var title_node = weapon_popup.find_child("Title", true, false)
		if title_node is Label:
			title_node.text = weapon_name
			
		var wtween = create_tween().set_parallel(true)
		wtween.tween_property(weapon_popup, "scale", Vector2.ONE, 0.22).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_BACK)
		
		_weapon_pop_t = 1.8


func _on_damage_dealt(_target_id: int, _amount: float) -> void:
	if hitmarker:
		hitmarker.visible = true
		hitmarker.modulate.a = 1.0
	_hit_t = HITMARKER_DURATION


func _on_health_changed(player_id: int, current: float, maximum: float) -> void:
	var bar: ProgressBar = p1_bar if player_id == 1 else p2_bar
	if bar:
		bar.max_value = maximum
		bar.value = current
	if _scoreboard_panel != null and _scoreboard_panel.visible:
		_refresh_scoreboard()


## Compact scoreboard: hidden in classic 1v1, automatic for roster > 2.
func _build_scoreboard() -> void:
	_scoreboard_panel = PanelContainer.new()
	_scoreboard_panel.name = "NPlayerScoreboard"
	_scoreboard_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_scoreboard_panel.offset_left = -232
	_scoreboard_panel.offset_top = 12
	_scoreboard_panel.offset_right = -12
	_scoreboard_panel.offset_bottom = 220
	_scoreboard_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.11, 0.78)
	style.border_width_left = 1; style.border_width_right = 1
	style.border_width_top = 1; style.border_width_bottom = 1
	style.border_color = Color(0.25, 0.72, 0.95, 0.65)
	style.corner_radius_top_left = 8; style.corner_radius_top_right = 8
	style.corner_radius_bottom_left = 8; style.corner_radius_bottom_right = 8
	_scoreboard_panel.add_theme_stylebox_override("panel", style)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 7)
	margin.add_theme_constant_override("margin_bottom", 7)
	_scoreboard_panel.add_child(margin)
	_scoreboard_vbox = VBoxContainer.new()
	_scoreboard_vbox.add_theme_constant_override("separation", 3)
	margin.add_child(_scoreboard_vbox)
	add_child(_scoreboard_panel)


func _refresh_scoreboard(_arg = null) -> void:
	_refresh_lobby_status()
	var roster: Array = NetworkManager.get_roster() if NetworkManager else []
	if roster.size() <= 2:
		if _scoreboard_panel:
			_scoreboard_panel.visible = false
		return
	if _scoreboard_panel == null:
		_build_scoreboard()
	_scoreboard_panel.visible = true
	var pids: Array = []
	for e in roster:
		var pid := int(e.get("pid", 0))
		if pid > 0: pids.append(pid)
	pids.sort()
	if pids != _scoreboard_pids:
		_scoreboard_pids = pids
		for c in _scoreboard_vbox.get_children():
			c.queue_free()
		_scoreboard_rows.clear()
		var hdr := Label.new()
		hdr.name = "Header"
		hdr.add_theme_font_size_override("font_size", 12)
		hdr.add_theme_color_override("font_color", Color(0.45, 0.9, 1.0))
		_scoreboard_vbox.add_child(hdr)
		for pid in pids:
			var row := Label.new()
			row.name = "Row_%d" % pid
			row.add_theme_font_size_override("font_size", 12)
			_scoreboard_vbox.add_child(row)
			_scoreboard_rows[pid] = row
	var alive: Array = GameManager.get_alive_pids()
	var hdr_node = _scoreboard_vbox.get_node_or_null("Header")
	if hdr_node is Label:
		(hdr_node as Label).text = "MATCH  |  %d ALIVE / %d" % [alive.size(), pids.size()]
	for pid in pids:
		var row = _scoreboard_rows.get(pid)
		if not (row is Label):
			continue
		var hp: float = GameManager.get_health(pid)
		var sc: int = GameManager.get_score(pid)
		var unit := "3D" if (pid % 2) == 1 else "2D"
		var bot_tag := " [AI]" if GameManager.is_bot(pid) else ""
		(row as Label).text = "P%d %s%s   HP %3.0f   K %d" % [pid, unit, bot_tag, hp, sc]
		var col := Color(0.85, 0.15, 0.15) if (pid % 2) == 1 else Color(0.25, 0.6, 1.0)
		if hp <= 0.0: col = Color(0.45, 0.45, 0.5)
		(row as Label).add_theme_color_override("font_color", col)


## Lobby link + status bar for BOTH Online and Local hosted matches.
func _build_lobby_status() -> void:
	_lobby_box = HBoxContainer.new()
	_lobby_box.name = "LobbyStatusBox"
	_lobby_box.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_lobby_box.offset_left = -280
	_lobby_box.offset_top = 54
	_lobby_box.offset_right = 280
	_lobby_box.offset_bottom = 88
	_lobby_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_lobby_box.add_theme_constant_override("separation", 8)
	add_child(_lobby_box)

	_lobby_lbl = Label.new()
	_lobby_lbl.name = "LobbyStatus"
	_lobby_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lobby_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_lobby_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_lobby_lbl.add_theme_font_size_override("font_size", 13)
	_lbl_style_lobby(_lobby_lbl)
	_lobby_box.add_child(_lobby_lbl)

	_copy_link_btn = Button.new()
	_copy_link_btn.name = "CopyHostLinkBtn"
	_copy_link_btn.text = "Copy Link"
	_copy_link_btn.custom_minimum_size = Vector2(92, 30)
	_copy_link_btn.add_theme_font_size_override("font_size", 12)
	_copy_link_btn.pressed.connect(_copy_host_link)
	_lobby_box.add_child(_copy_link_btn)


func _copy_host_link() -> void:
	if not NetworkManager or not NetworkManager.is_online:
		return
	var link := NetworkManager.get_share_link()
	DisplayServer.clipboard_set(link)
	if _copy_link_btn:
		_copy_link_btn.text = "Copied!"
	_copy_feedback_t = 1.6


func _build_countdown_overlay() -> void:
	_countdown_lbl = Label.new()
	_countdown_lbl.name = "CountdownOverlay"
	_countdown_lbl.set_anchors_preset(Control.PRESET_CENTER)
	_countdown_lbl.offset_left = -240
	_countdown_lbl.offset_top = -90
	_countdown_lbl.offset_right = 240
	_countdown_lbl.offset_bottom = 90
	_countdown_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_countdown_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_countdown_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_countdown_lbl.add_theme_font_size_override("font_size", 74)
	_countdown_lbl.add_theme_color_override("font_color", Color(1.0, 0.85, 0.25))
	_countdown_lbl.add_theme_color_override("font_outline_color", Color(0.02, 0.04, 0.08, 0.95))
	_countdown_lbl.add_theme_constant_override("outline_size", 8)
	_countdown_lbl.visible = false
	add_child(_countdown_lbl)


func _on_round_state_changed(state: String) -> void:
	_refresh_scoreboard()
	_refresh_lobby_status()
	if _countdown_lbl == null:
		_build_countdown_overlay()
	if state == GameManager.ROUND_COUNTDOWN:
		var sec := maxi(int(ceil(GameManager.countdown_seconds)), 1)
		_countdown_lbl.text = str(sec)
		_countdown_lbl.modulate.a = 1.0
		_countdown_lbl.visible = true
		_countdown_fight_t = 0.0
	elif state == GameManager.ROUND_PLAYING:
		_countdown_lbl.text = "FIGHT!"
		_countdown_lbl.modulate.a = 1.0
		_countdown_lbl.visible = true
		_countdown_fight_t = 0.7
	else:
		_countdown_lbl.visible = false


func _on_countdown_changed(seconds_left: int) -> void:
	if _countdown_lbl == null:
		_build_countdown_overlay()
	if GameManager.round_state == GameManager.ROUND_COUNTDOWN and seconds_left > 0:
		_countdown_lbl.text = str(seconds_left)
		_countdown_lbl.modulate.a = 1.0
		_countdown_lbl.visible = true
	_refresh_lobby_status()


func _lbl_style_lobby(lbl: Label) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.11, 0.78)
	style.border_width_left = 1; style.border_width_right = 1
	style.border_width_top = 1; style.border_width_bottom = 1
	style.border_color = Color(0.25, 0.72, 0.95, 0.65)
	style.corner_radius_top_left = 8; style.corner_radius_top_right = 8
	style.corner_radius_bottom_left = 8; style.corner_radius_bottom_right = 8
	style.content_margin_left = 12; style.content_margin_right = 12
	lbl.add_theme_stylebox_override("normal", style)


func _refresh_lobby_status() -> void:
	var online := NetworkManager != null and NetworkManager.is_online
	if not online:
		if _lobby_box:
			_lobby_box.visible = false
		return
	if _lobby_box == null:
		_build_lobby_status()
	_lobby_box.visible = true
	var count := maxi(NetworkManager.get_roster().size(), 1)
	var share := NetworkManager.get_share_display()
	var state_txt := "WAITING..."
	if GameManager.round_state == GameManager.ROUND_COUNTDOWN:
		state_txt = "STARTING IN %ds..." % maxi(int(ceil(GameManager.countdown_seconds)), 1)
	elif GameManager.round_state == GameManager.ROUND_PLAYING:
		state_txt = "READY" if count >= 2 else "LIVE"
	_lobby_lbl.text = "Players: %d | %s | %s [F6]" % [count, share, state_txt]


func get_lobby_status_text() -> String:
	return str(_lobby_lbl.text) if _lobby_lbl else ""


func get_scoreboard_lines() -> Array:
	var lines: Array = []
	for pid in _scoreboard_pids:
		var row = _scoreboard_rows.get(pid)
		if row is Label:
			lines.append((row as Label).text)
	return lines


func _on_mode_changed(is_3d_mode: bool) -> void:
	refresh_mode_label(is_3d_mode)
	_do_flash(RED_CUE if is_3d_mode else BLUE_CUE)


func refresh_mode_label(is_3d_mode: bool = true) -> void:
	if GameManager:
		is_3d_mode = GameManager.is_3d_mode
	if mode_label:
		mode_label.text = "STATE A - 3D  (Iron Man ARMED)" if is_3d_mode \
			else "STATE B - 2D  (Blue ARMED — AEGIS Kit)"
		mode_label.text += "  |  " + GameManager.get_map_name()


func _on_swap_incoming(next_is_3d_mode: bool) -> void:
	_do_flash(RED_CUE if next_is_3d_mode else BLUE_CUE)


func _do_flash(rgb: Color) -> void:
	_flash_rgb = rgb
	_flash_t = flash_duration


func _on_game_over(winner_id: int) -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if winner_label:
		winner_label.visible = false # replaced by full rematch modal window
	_show_rematch_modal(winner_id)


func _on_match_restarted() -> void:
	if _rematch_modal:
		_rematch_modal.visible = false


func _show_rematch_modal(winner_id: int) -> void:
	if not _rematch_modal:
		_rematch_modal = PanelContainer.new()
		_rematch_modal.name = "RematchModal"
		_rematch_modal.set_anchors_preset(Control.PRESET_CENTER)
		_rematch_modal.custom_minimum_size = Vector2(440, 260)
		_rematch_modal.position = Vector2(-220, -130)

		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.08, 0.08, 0.14, 0.95)
		style.border_width_left = 2; style.border_width_right = 2
		style.border_width_top = 2; style.border_width_bottom = 2
		style.border_color = Color(0.2, 0.7, 0.9, 0.8)
		style.corner_radius_top_left = 12; style.corner_radius_top_right = 12
		style.corner_radius_bottom_left = 12; style.corner_radius_bottom_right = 12
		_rematch_modal.add_theme_stylebox_override("panel", style)

		var margin := MarginContainer.new()
		margin.name = "MarginContainer"
		margin.add_theme_constant_override("margin_left", 24)
		margin.add_theme_constant_override("margin_top", 20)
		margin.add_theme_constant_override("margin_right", 24)
		margin.add_theme_constant_override("margin_bottom", 20)
		_rematch_modal.add_child(margin)

		var vbox := VBoxContainer.new()
		vbox.name = "VBox"
		vbox.add_theme_constant_override("separation", 16)
		vbox.alignment = BoxContainer.ALIGNMENT_CENTER
		margin.add_child(vbox)

		_rematch_title_lbl = Label.new()
		_rematch_title_lbl.name = "Title"
		_rematch_title_lbl.add_theme_font_size_override("font_size", 24)
		_rematch_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vbox.add_child(_rematch_title_lbl)

		var sub := Label.new()
		sub.text = "MATCH FINISHED"
		sub.add_theme_font_size_override("font_size", 12)
		sub.add_theme_color_override("font_color", Color(0.6, 0.6, 0.75))
		sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		vbox.add_child(sub)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 16)
		hbox.alignment = BoxContainer.ALIGNMENT_CENTER
		vbox.add_child(hbox)

		var rematch_btn := Button.new()
		rematch_btn.text = "▶  REMATCH"
		rematch_btn.custom_minimum_size = Vector2(160, 48)
		rematch_btn.add_theme_font_size_override("font_size", 16)
		rematch_btn.pressed.connect(func():
			_rematch_modal.visible = false
			if GameManager:
				GameManager.request_rematch()
		)
		hbox.add_child(rematch_btn)

		var menu_btn := Button.new()
		menu_btn.text = "🏠  MAIN MENU"
		menu_btn.custom_minimum_size = Vector2(160, 48)
		menu_btn.add_theme_font_size_override("font_size", 16)
		menu_btn.pressed.connect(func():
			_rematch_modal.visible = false
			var nm = get_node_or_null("/root/NetworkManager")
			if nm: nm.stop()
			get_tree().reload_current_scene()
		)
		hbox.add_child(menu_btn)

		add_child(_rematch_modal)

	if _rematch_title_lbl:
		if winner_id == 1:
			_rematch_title_lbl.text = "🔴 IRON MAN WINS!"
			_rematch_title_lbl.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2))
		else:
			_rematch_title_lbl.text = "🔵 BLUE IRON MAN WINS!" if (GameManager and GameManager.is_3d_mode) else "🔵 BLUE ASSASSIN WINS!"
			_rematch_title_lbl.add_theme_color_override("font_color", Color(0.25, 0.6, 1.0))

	_rematch_modal.visible = true


func _unhandled_input(event: InputEvent) -> void:
	# AEGIS manual: H toggles the controls help (Shift + ? still works). M mutes game sound.
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_H or (event.keycode == KEY_SLASH and event.shift_pressed):
			toggle_help()
		elif event.keycode == KEY_M:
			AudioServer.set_bus_mute(0, not AudioServer.is_bus_mute(0))


func toggle_help() -> void:
	_help_visible = not _help_visible
	if _help_panel:
		_help_panel.visible = _help_visible


func set_help_panel(panel: PanelContainer) -> void:
	_help_panel = panel
