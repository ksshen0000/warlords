extends Control
## Warlords client: campaign map with the player's party, M&B-style time (paused unless
## travelling or holding space), menus, side panel (party / details / realms / council), chronicle.
##
## Command line (after `--`): --server=URL --seed=N --steps=N --select=kind:id --hover=settlement:id --tab=N --speed=N
##                            --zoom=x,y,z --report=last --capture=PATH --goto=x,y --menu=leave

const ApiScript := preload("res://scripts/api.gd")
const MapViewScript := preload("res://scripts/map_view.gd")
const BattleReportScript := preload("res://scripts/battle_report.gd")
const PlayerMenuScript := preload("res://scripts/player_menu.gd")
const SettingsScript := preload("res://scripts/settings.gd")
const FrontMenuScript := preload("res://scripts/front_menu.gd")
const QuestScreenScript := preload("res://scripts/quest_screen.gd")

# real seconds per game hour. Doubled for the slower levels with the map's 2x close-up scale (map_view MAP_SCALE):
# a party crosses the screen at the same pace as before; 极快 stays as fast as ever.
const SPEEDS := [["慢", 1.6], ["正常", 0.8], ["快", 0.36], ["很快", 0.12], ["极快", 0.035]]
const KIND_NAMES := {"lord": "将军部曲", "caravan": "商队", "villager": "村民", "bandit": "匪寇",
	"hunter": "游侠", "merc": "义从", "player": "你的部队", "refugee": "流民"}
const ORDER_NAMES := {"recruit": "招募", "besiege": "围攻", "defend": "驻防", "attack": "追击", "raid": "劫掠",
	"hideout": "剿匪", "patrol": "巡逻", "sell": "出售俘虏", "rest": "休整", "caravan": "组建商队",
	"wait": "待命", "retreat": "撤退", "follow": "随军"}
const MODE_NAMES := {"idle": "驻留", "move": "行军", "siege": "围城", "raid": "劫掠", "inside": "城内",
	"flee": "撤退", "chase": "追击", "follow": "随军"}
const TRAITS := {"aggression": "好战", "caution": "谨慎", "honor": "荣誉", "greed": "贪婪"}
const MINOR := ["order", "recruit", "speech", "release", "siege_end", "flee", "prisoners_sold",
	"desertion", "raid_start", "caravan_founded", "brain_error", "hideout_new", "decision_opened", "refugees"]
const REPORT_TYPES := ["battle", "conquest", "assault_failed", "hideout_cleared"]
# never shown to the player: what a lord decided and why, and the AI's own error notes
const SECRET := ["order", "brain_error"]
# news that reaches you from anywhere (a city changing hands, wars, peace, a realm falling…);
# everything else is only recorded when it happens within sight or concerns your own realm
const NEWS := ["war", "peace", "conquest", "rebellion", "kingdom_destroyed", "defection", "succession", "execution",
	"recruit_captive", "fief_granted", "unrest", "starvation", "player", "player_war", "player_defeated"]
const EVENT_COLORS := {
	"battle": "e8a25b", "conquest": "f2c75c", "rebellion": "f2c75c", "war": "ff6b5b", "peace": "8fd3a0",
	"peace_rejected": "c8a878", "capture": "c99cff", "ransom": "c99cff", "defection": "ff8fb1",
	"siege_start": "e57373", "assault_failed": "9fb4bf", "raid": "ff9a5a", "kingdom_destroyed": "ff4b4b",
	"decision_resolved": "8fc6ff", "fief_granted": "8fc6ff", "army_formed": "b6d77a", "army_disbanded": "9fb4bf",
	"merc_hired": "b48ce0", "merc_left": "9fb4bf", "hideout_cleared": "d9b44a", "unrest": "d0a070",
	"starvation": "a1887f", "speech": "d8dfe2", "order": "7d8f96",
	"player": "9ff0b0", "player_war": "ff6b5b", "player_defeated": "ff6b5b",
	"quest": "f2c75c", "quest_done": "f2c75c", "quest_failed": "ff8f8f",
}
const PANEL_BG := Color("1b252b")
const CREAM := Color("efe6d2")
const MUTED := Color("8c9a94")
const GOLD := Color("f2c75c")

var api: Node
var map: Control
var report_popup: Control
var menu_panel: PanelContainer
var dock := PanelContainer.new()
var menu_shade := ColorRect.new()
var _space_since := -1
var quest_screen: Control          # the quest log (Q)
var front: Control                 # title / new game / pause / save & load pages (front_menu.gd)
var settings: Control
var state: Dictionary = {}
var player: Dictionary = {}
var ai_info: Dictionary = {}
var goods := {}
var connected := false
var speed_idx := 1
var wait_left := 0.0
var retry_left := 0.0
var log_lines: Array = []
var report_events := {}
var _report_seq := 0
var show_minor := false
var follow := true
var hold := false          # key 1: pause even while travelling (cleared by 2/3/4, Space or a new order)
var map_seed := -1
var toast_left := 0.0

var auto_steps := 0
var capture_path := ""
var capture_at := -1.0
var pending_select := ""
var pending_report := false
var pending_zoom := ""
var pending_tab := -1
var pending_goto := ""
var pending_menu := ""

var time_label: Label
var clock_label: Label
var status_label: Label
var toast_label: Label
var feed_box: VBoxContainer
const FEED_MAX := 7
const FEED_LIFE := 8.0
# what reaches the map feed: your own affairs and the big news (the chronicle keeps everything)
const FEED_TYPES := ["war", "peace", "conquest", "rebellion", "kingdom_destroyed", "succession", "execution",
	"player", "player_war", "player_defeated", "ransom", "fief_granted", "quest_done", "quest_failed", "level",
	"companion", "loot", "defection"]
const LOG_KEEP := 300                 # lines shown in the chronicle (the newest)
var _log_shown := 0
var speed_opt: OptionButton
var tabs: TabContainer
var rest_btn: Button
var land_btn: Button
var side_panel: PanelContainer          # the information panel over the right of the map (hidden by default)
var party_text: RichTextLabel
var detail_text: RichTextLabel
var realms_text: RichTextLabel
var council_text: RichTextLabel
var log_text: RichTextLabel


func _ready() -> void:
	var font: Font = load("res://assets/fonts/DroidSansFallbackFull.ttf")
	var theme := Theme.new()
	theme.default_font = font
	theme.default_font_size = 15
	_style_controls(theme)
	ThemeDB.fallback_font = font
	get_tree().root.theme = theme
	api = ApiScript.new()
	add_child(api)
	api.response.connect(_on_response)
	api.failed.connect(_on_failed)
	_build_ui()
	_parse_args()
	api.get_map()
	api.get_state()
	# a player launching the game gets the title screen; test runs (--capture, --steps …) go straight in
	var auto := false
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--server=") and a != "--title" and not a.begins_with("--capture"):
			auto = true
	if show_title or not auto:
		front.show_title()
	match front_test:
		"new":
			front.show_new()
		"create":                            # tests: the creation step the server is at, as in a new game
			front.page = "new"
			front._busy = "正在生成天下…"
			front.visible = true
			front._build()
		"pause":
			front.show_pause.call_deferred()
		"load":
			front.show_saves(false, "title")
		"save":
			front.show_saves.call_deferred(true, "pause")


func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--server="):
			api.base_url = a.substr(9)
		elif a.begins_with("--steps="):
			auto_steps = int(a.substr(8))
		elif a.begins_with("--capture="):
			capture_path = a.substr(10)
			if capture_path.contains("@"):
				capture_at = float(capture_path.get_slice("@", 1))
				capture_path = capture_path.get_slice("@", 0)
		elif a.begins_with("--select="):
			pending_select = a.substr(9)
		elif a.begins_with("--zoom="):
			pending_zoom = a.substr(7)
		elif a.begins_with("--speed="):
			speed_idx = clamp(int(a.substr(8)), 0, SPEEDS.size() - 1)
			speed_opt.selected = speed_idx
		elif a.begins_with("--tab="):
			pending_tab = int(a.substr(6))
		elif a.begins_with("--goto="):
			pending_goto = a.substr(7)
		elif a.begins_with("--menu="):
			pending_menu = a.substr(7)
		elif a.begins_with("--hover="):
			map.pin_hover = a.substr(8)
		elif a == "--settings":
			settings.open.call_deferred()
		elif a == "--report=last":
			pending_report = true
		elif a.begins_with("--seed="):
			api.reset(int(a.substr(7)), -1)
		elif a == "--title":
			show_title = true
		elif a.begins_with("--front="):          # tests: open a front-menu page
			front_test = a.substr(8)


# ------------------------------------------------------------------ UI
func _style(bg: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_content_margin_all(10)
	sb.set_corner_radius_all(6)
	return sb


func _style_controls(theme: Theme) -> void:
	var normal := _style(Color("202a2d"))
	normal.set_corner_radius_all(4)
	normal.set_content_margin(SIDE_LEFT, 7)
	normal.set_content_margin(SIDE_RIGHT, 7)
	normal.set_content_margin(SIDE_TOP, 3)
	normal.set_content_margin(SIDE_BOTTOM, 3)
	normal.set_border_width_all(1)
	normal.border_color = Color("3f4946")
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color("2e3a3d")
	hover.border_color = Color("827359")
	var pressed := hover.duplicate() as StyleBoxFlat
	pressed.bg_color = Color("3c3c31")
	pressed.border_color = Color("c3a46d")
	var disabled := normal.duplicate() as StyleBoxFlat
	disabled.bg_color = Color("171e20")
	disabled.border_color = Color("2d3535")
	var focus := normal.duplicate() as StyleBoxFlat
	focus.draw_center = false
	focus.border_color = GOLD
	for control in ["Button", "OptionButton"]:
		theme.set_stylebox("normal", control, normal)
		theme.set_stylebox("hover", control, hover)
		theme.set_stylebox("pressed", control, pressed)
		theme.set_stylebox("disabled", control, disabled)
		theme.set_stylebox("focus", control, focus)
		theme.set_color("font_color", control, CREAM)
		theme.set_color("font_hover_color", control, CREAM.lightened(0.16))
		theme.set_color("font_pressed_color", control, GOLD)
		theme.set_color("font_disabled_color", control, MUTED.darkened(0.24))
	# Reserve room for the dropdown arrow; OptionButton draws it over its style box.
	for state in ["normal", "hover", "pressed", "disabled"]:
		var style := theme.get_stylebox(state, "OptionButton").duplicate() as StyleBoxFlat
		style.set_content_margin(SIDE_RIGHT, 18)
		theme.set_stylebox(state, "OptionButton", style)
	var tabs_bg := _style(PANEL_BG.darkened(0.16))
	tabs_bg.set_border_width_all(1)
	tabs_bg.border_color = Color("4c5148")
	theme.set_stylebox("panel", "TabContainer", tabs_bg)
	theme.set_stylebox("tab_selected", "TabContainer", pressed)
	theme.set_stylebox("tab_hovered", "TabContainer", hover)
	theme.set_stylebox("tab_unselected", "TabContainer", normal)
	theme.set_color("font_selected_color", "TabContainer", GOLD)
	theme.set_color("font_unselected_color", "TabContainer", CREAM)


func _label(text: String, fsize: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", fsize)
	l.add_theme_color_override("font_color", color)
	return l


func _rich() -> RichTextLabel:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.add_theme_font_size_override("normal_font_size", 14)
	r.add_theme_font_size_override("bold_font_size", 15)
	r.add_theme_color_override("default_color", CREAM)
	r.meta_underlined = false
	r.meta_clicked.connect(_on_meta)
	r.size_flags_vertical = Control.SIZE_EXPAND_FILL
	return r


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color("10171b")
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var root := HBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	add_child(root)

	var map_holder := Control.new()
	map_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(map_holder)
	map = MapViewScript.new()
	map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	map.selection_changed.connect(func(_k, _i):
		if _k != "" and _k != "player" and side_panel.visible:
			tabs.current_tab = 1
		_refresh_details())
	map.map_clicked.connect(_on_map_clicked)
	map_holder.add_child(map)

	clock_label = _label("", 15, GOLD)
	clock_label.position = Vector2(14, 50)
	map_holder.add_child(clock_label)
	toast_label = _label("", 15, Color("9ff0b0"))
	toast_label.position = Vector2(14, 74)
	map_holder.add_child(toast_label)
	# Warband's message feed: the few things that matter to you scroll up in the corner and fade
	feed_box = VBoxContainer.new()
	feed_box.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	feed_box.offset_left = 14
	feed_box.offset_bottom = -60
	feed_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	feed_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	feed_box.add_theme_constant_override("separation", 2)
	map_holder.add_child(feed_box)

	menu_shade.color = Color(0.02, 0.025, 0.03, 0.44)
	menu_shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_shade.hide()
	map_holder.add_child(menu_shade)
	var menu_anchor := CenterContainer.new()
	menu_anchor.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_anchor.mouse_filter = Control.MOUSE_FILTER_IGNORE
	map_holder.add_child(menu_anchor)
	menu_panel = PlayerMenuScript.new()
	menu_panel.action.connect(func(id, data): api.act(id, data))
	menu_panel.say.connect(func(hero, text): api.talk(hero, text))
	menu_anchor.add_child(menu_panel)

	# ---- top bar over the map: date and time controls on the left, the screens on the right
	var bar := PanelContainer.new()
	bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	var bsb := StyleBoxFlat.new()
	bsb.bg_color = Color(0.06, 0.08, 0.09, 0.82)
	bsb.border_color = Color("6b5a3a")
	bsb.border_width_bottom = 1
	bsb.content_margin_left = 12
	bsb.content_margin_right = 10
	bsb.content_margin_top = 4
	bsb.content_margin_bottom = 4
	bar.add_theme_stylebox_override("panel", bsb)
	map_holder.add_child(bar)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 8)
	bar.add_child(head)
	time_label = _label("第 0 天", 18, GOLD)
	head.add_child(time_label)
	speed_opt = OptionButton.new()
	speed_opt.focus_mode = Control.FOCUS_NONE
	speed_opt.tooltip_text = "时间流速（1 暂停 · 2 正常 · 3 快进）"
	for sp in SPEEDS:
		speed_opt.add_item(sp[0])
	speed_opt.selected = speed_idx
	speed_opt.item_selected.connect(func(i): speed_idx = i)
	head.add_child(speed_opt)
	var fol := CheckBox.new()
	fol.text = "跟随"
	fol.focus_mode = Control.FOCUS_NONE
	fol.button_pressed = true
	fol.tooltip_text = "行军时镜头跟随你的部队"
	fol.toggled.connect(func(on): follow = on)
	head.add_child(fol)
	var terr := CheckBox.new()
	terr.text = "政区"
	terr.focus_mode = Control.FOCUS_NONE
	terr.button_pressed = true
	terr.tooltip_text = "在地图上显示各国的势力范围"
	terr.toggled.connect(func(on): map.show_territory = on)
	head.add_child(terr)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(spacer)
	dock.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	dock.grow_vertical = Control.GROW_DIRECTION_BEGIN
	var frame := bsb.duplicate() as StyleBoxFlat
	frame.border_width_top = 2
	frame.border_width_bottom = 0
	frame.bg_color = Color("191d1df5")
	dock.add_theme_stylebox_override("panel", frame)
	map_holder.add_child(dock)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	dock.add_child(row)
	for spec in [["扎营 T", "原地扎营等待，再按 T 收营", _toggle_camp],
			["差事 Q", "委托、期限与酬劳", _open_quests],
			["天下 N", "人物、城镇与诸国", func(): _toggle_side(1 if map.sel_kind != "" else 2)],
			["朝议 K", "查看朝议", func(): _toggle_side(3)],
			["物品 I", "装备与货物", _open_gear],
			["角色 C", "属性、技能与熟练度", _open_character],
			["部队 P", "晋升、遣散与俘虏", _open_party],
			["存档 F5", "保存游戏；读档在暂停菜单（Esc）里", _open_saves, head],
			["菜单 Esc", "暂停菜单：保存、读取、设置、返回主菜单", func(): front.show_pause(), head]]:
		var b := Button.new()
		b.text = spec[0]
		b.tooltip_text = spec[1]
		b.focus_mode = Control.FOCUS_NONE
		var cb: Callable = spec[2]
		b.pressed.connect(func(): cb.call())
		if spec.size() == 4:
			spec[3].add_child(b)
		else:
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.custom_minimum_size.y = 36
			b.add_theme_color_override("font_color", GOLD)
			row.add_child(b)

	# ---- waiting in town / camp: a button to stop (Warband's waiting screen)
	rest_btn = Button.new()
	rest_btn.text = "  结束歇息（Esc）  "
	rest_btn.focus_mode = Control.FOCUS_NONE
	rest_btn.add_theme_font_size_override("font_size", 17)
	rest_btn.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	rest_btn.offset_top = 52
	rest_btn.grow_horizontal = Control.GROW_DIRECTION_BOTH
	rest_btn.visible = false
	rest_btn.pressed.connect(func(): api.act("stop_rest"))
	map_holder.add_child(rest_btn)
	# ---- afloat: put ashore wherever you are (boats.py)
	land_btn = Button.new()
	land_btn.text = "  ⚓ 靠岸下船  "
	land_btn.tooltip_text = "让船家就近靠岸，众人下船（到了目的码头会自动上岸进城）"
	land_btn.focus_mode = Control.FOCUS_NONE
	land_btn.add_theme_font_size_override("font_size", 17)
	land_btn.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	land_btn.offset_top = 52
	land_btn.grow_horizontal = Control.GROW_DIRECTION_BOTH
	land_btn.visible = false
	land_btn.pressed.connect(func(): api.act("land"))
	map_holder.add_child(land_btn)

	# ---- the information panel: floats over the right of the map, opened on demand (N / K / L)
	side_panel = PanelContainer.new()
	side_panel.set_anchors_and_offsets_preset(Control.PRESET_RIGHT_WIDE)
	side_panel.offset_left = -480
	side_panel.offset_top = 48
	side_panel.offset_right = -8
	side_panel.offset_bottom = -58
	side_panel.add_theme_stylebox_override("panel", _style(Color(0.07, 0.09, 0.10, 0.94)))
	side_panel.visible = false
	map_holder.add_child(side_panel)
	var side := VBoxContainer.new()
	side.add_theme_constant_override("separation", 6)
	side_panel.add_child(side)
	var shead := HBoxContainer.new()
	status_label = _label("连接中…", 12, MUTED)
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	shead.add_child(status_label)
	var xb := Button.new()
	xb.text = "×"
	xb.focus_mode = Control.FOCUS_NONE
	xb.tooltip_text = "关闭（Esc）"
	xb.pressed.connect(func(): side_panel.visible = false)
	shead.add_child(xb)
	side.add_child(shead)

	tabs = TabContainer.new()
	tabs.custom_minimum_size = Vector2(0, 300)
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.size_flags_stretch_ratio = 1.3
	party_text = _rich()
	party_text.name = "部队"
	detail_text = _rich()
	detail_text.name = "详情"
	realms_text = _rich()
	realms_text.name = "诸国"
	council_text = _rich()
	council_text.name = "朝议"
	for r in [party_text, detail_text, realms_text, council_text]:
		tabs.add_child(r)
	for i in 4:
		tabs.set_tab_title(i, ["概况", "详情", "诸国 N", "朝议 K"][i])
	tabs.tab_changed.connect(func(_i): _refresh_tabs())
	side.add_child(tabs)

	var lp := PanelContainer.new()
	lp.add_theme_stylebox_override("panel", _style(PANEL_BG))
	lp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var lv := VBoxContainer.new()
	var lh := HBoxContainer.new()
	var lt := _label("编年史 L（点击跳转地图位置）", 12, MUTED)
	lt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lh.add_child(lt)
	var minor := CheckBox.new()
	minor.text = "琐事"
	minor.focus_mode = Control.FOCUS_NONE
	minor.tooltip_text = "编年史里加上你身边的琐事：招募、劫掠开始、流民、逃兵、将军的台词等（只记你看得到、听得到的）"
	minor.toggled.connect(func(on): show_minor = on; _render_log())
	lh.add_child(minor)
	lv.add_child(lh)
	log_text = _rich()
	log_text.scroll_following = true
	lv.add_child(log_text)
	lp.add_child(lv)
	side.add_child(lp)

	report_popup = BattleReportScript.new()
	add_child(report_popup)
	quest_screen = QuestScreenScript.new()
	quest_screen.host = self
	add_child(quest_screen)
	front = FrontMenuScript.new()
	front.host = self
	add_child(front)                    # under the settings window, which it opens
	settings = SettingsScript.new()
	add_child(settings)
	map.settings = settings


func _resting() -> bool:
	return player.get("resting") != null and not player.get("captive", false)


## The quest log (Q).
func _open_quests() -> void:
	if quest_screen.visible:
		quest_screen.close()
	elif session_active():
		quest_screen.open(player)


func look_at_map(pos: Vector2) -> void:
	map.follow_id = ""
	map.focus(pos, maxf(map.zoom, map.close_zoom(2.0)))


func go_to_place(id: String) -> void:
	if _menu_open() or player.get("captive", false):
		_toast("先关掉当前的菜单")
		return
	hold = false
	map.preview_move(map.settlement_pos(id))
	api.move(map.march_order({"kind": "place", "id": id}))
	if follow:
		map.follow_id = "player"


## The information panel (N / K / L): open it on a tab; the same key again closes it.
func _show_side(tab: int) -> void:
	side_panel.visible = true
	tabs.current_tab = clampi(tab, 0, tabs.get_tab_count() - 1)
	_refresh_tabs()


func _toggle_side(tab: int) -> void:
	if side_panel.visible and tabs.current_tab == tab:
		side_panel.visible = false
	else:
		_show_side(tab)


# ------------------------------------------------------------- front menu (front_menu.gd) helpers
var show_title := false
var front_test := ""


func session_active() -> bool:
	return connected and not player.is_empty() and not bool(player.get("creating", false))


func can_save() -> bool:
	return session_active() and not _menu_open()


func clock_text() -> String:
	return time_label.text if time_label else ""


func current_seed() -> int:
	return map_seed if map_seed >= 0 else 3


func load_slot(slot: String) -> void:
	status_label.text = "正在读档…"
	front.close()
	api.load_game(slot)


func new_game(seed: int, tier: int) -> void:
	status_label.text = "正在生成新世界…"
	api.reset(seed, tier)


# ------------------------------------------------------------- control
## The character sheet (C): a server menu like the equipment screen; time stops while it is open.
func _open_character() -> void:
	if _menu_open() and str(menu_panel.menu.get("type", "")) == "character":
		api.act("back")
	elif not _menu_open() or str(menu_panel.menu.get("type", "")) == "settlement":
		api.act("character")


## Save (F5): the save page of the front menu; time stops while it is open.
func _open_saves() -> void:
	if front.visible and front.page == "saves":
		front.back()
	elif not front.visible:
		front.show_saves(true, "")


func _menu_open() -> bool:
	return player.get("menu") != null


func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit


func _on_map_clicked(world_pos: Vector2, kind: String, id: String, shift: bool) -> void:
	if shift:
		map.select(kind, id)
		if kind != "":
			_show_side(1)                    # Shift-click: look the target up
		return
	if kind != "":
		map.select(kind, id)
	if _menu_open() or player.get("captive", false):
		return
	if kind == "party" and id == "player":
		_toggle_side(0)
		return
	side_panel.hide()
	hold = false
	if kind == "settlement":
		map.preview_move(map.settlement_pos(id))
		api.move(map.march_order({"kind": "place", "id": id}))
	elif kind == "party":
		map.preview_move(map.party_world_pos(id))
		api.move(map.march_order({"kind": "party", "id": id}))
	else:
		map.preview_move(world_pos)
		api.move(map.march_order({"kind": "point", "pos": [world_pos.x, world_pos.y]}))
	if follow:
		map.follow_id = "player"


## Mount & Blade style keys. Warband: time passes while you travel or hold Space;
## Bannerlord: 1 pause / 2 play / 3 fast forward, C·P·I party, N encyclopedia, K kingdom,
## L / Q log, Alt names, Esc closes the top window or opens the game menu.
func _input(event: InputEvent) -> void:
	# Handle Tab before Godot moves focus to the next button on the sheet.
	if event is InputEventKey and event.keycode == KEY_TAB and (_menu_open() or side_panel.visible or quest_screen.visible):
		_unhandled_input(event)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.keycode == KEY_SPACE and not event.pressed:
		_space_since = -1
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	var key := (event as InputEventKey).keycode
	if report_popup.visible:
		if key in [KEY_ESCAPE, KEY_ENTER, KEY_KP_ENTER]:
			report_popup.close()
			get_viewport().set_input_as_handled()
		return
	if settings.visible or _typing():
		return
	if quest_screen.visible and not front.visible:
		if key in [KEY_ESCAPE, KEY_TAB, KEY_Q]:
			quest_screen.close()
		get_viewport().set_input_as_handled()
		return
	if front.visible:
		# the front menu owns the keyboard: Esc steps back, nothing reaches the map
		if key == KEY_ESCAPE:
			front.back()
		get_viewport().set_input_as_handled()
		return
	if _menu_open() and key >= KEY_1 and key <= KEY_9:
		if not api.pending():
			menu_panel.choose(key - KEY_1)
		get_viewport().set_input_as_handled()
		return
	var handled := true
	match key:
		KEY_F5:
			_open_saves()
		KEY_ESCAPE, KEY_TAB:
			if _menu_open():
				if menu_panel.trading:
					menu_panel.choose(0)
				elif _menu_has("back") or menu_panel.menu.has("gear") or menu_panel.menu.type in ["training", "character", "party", "talk", "companion"]:
					api.act("back")
				elif _menu_has("leave"):
					api.act("leave")
				elif _menu_has("ok"):
					api.act("ok")
				elif key == KEY_ESCAPE:
					front.show_pause()
			elif side_panel.visible:
				side_panel.hide()
			elif _resting():
				api.act("stop_rest")
			elif key == KEY_TAB:
				_focus_player()
			elif map.sel_kind != "":
				map.select("", "")
			else:
				front.show_pause()
		KEY_SPACE:
			if not _menu_open() and not side_panel.visible and not _resting():
				_space_since = Time.get_ticks_msec()
				if player.get("boat") == null and not player.get("captive", false) and (player.get("moving", false) or api.move_pending()):
					hold = true
					api.move(map.march_order({"kind": "stop"}))
		KEY_1:
			hold = true
			_toast("暂停（2 继续 · 3 快进）")
		KEY_2:
			_set_speed(1)
		KEY_3:
			_set_speed(2)
		KEY_4:
			_set_speed(3)
		KEY_5:
			_set_speed(4)
		KEY_P:
			_open_party()
		KEY_C:
			_open_character()
		KEY_I:
			_open_gear()
		KEY_U:
			_open_training()
		KEY_N:
			_toggle_side(1 if map.sel_kind != "" else 2)
		KEY_K:
			_toggle_side(3)
		KEY_Q:
			_open_quests()
		KEY_L:
			_show_side(tabs.current_tab)
			log_text.scroll_to_line(max(0, log_text.get_line_count() - 1))
		KEY_T:
			_toggle_camp()
		KEY_HOME:
			map.fit()
		KEY_F:
			_focus_player()
		_:
			handled = false
	if handled:
		get_viewport().set_input_as_handled()


func _focus_player() -> void:
	if state.has("parties") and state.parties.has("player"):
		map.focus(map.party_world_pos("player"), max(map.zoom, map.close_zoom(3.0)))
		if follow:
			map.follow_id = "player"


func _toggle_camp() -> void:
	if _menu_open():
		return
	side_panel.hide()
	api.act("stop_rest" if _resting() else "camp")


## The equipment screen (I): a server menu like the others; time stops while it is open.
func _open_gear() -> void:
	if _menu_open() and menu_panel.menu.has("gear"):
		api.act("back")
	elif not _menu_open() or str(menu_panel.menu.get("type", "")) == "settlement":
		api.act("equipment")


func _open_training() -> void:
	_open_party()


## The party screen (P): Warband's 部队 window, troops / upgrades / prisoners; time stops while it is open.
func _open_party() -> void:
	if _menu_open() and str(menu_panel.menu.get("type", "")) in ["party", "training"]:
		api.act("back")
	elif not _menu_open() or menu_panel.menu.type == "settlement":
		api.act("party")


func _menu_has(id: String) -> bool:
	for o in player.get("menu", {}).get("options", []):
		if o.id == id and bool(o.enabled):
			return true
	return false


func _set_speed(i: int) -> void:
	hold = false
	speed_idx = i
	speed_opt.selected = i
	_toast("时间流速：%s" % SPEEDS[i][0])


func _focus_selection() -> void:
	if map.sel_kind == "party" and state.parties.has(map.sel_id):
		map.focus(map.party_world_pos(map.sel_id), max(map.zoom, map.close_zoom(3.0)))
	elif map.sel_kind == "settlement" and state.settlements.has(map.sel_id):
		map.focus(map.settlement_pos(map.sel_id), max(map.zoom, map.close_zoom(3.0)))


func _time_wanted() -> bool:
	if not connected or _menu_open() or side_panel.visible or report_popup.visible or settings.visible or front.visible or quest_screen.visible or map_seed < 0:
		return false
	if _resting():
		return true                       # waiting in town / at the inn / in camp: time runs on its own
	var space: bool = _space_since >= 0 and Time.get_ticks_msec() - _space_since >= 180 and Input.is_key_pressed(KEY_SPACE) and not _typing() and not api.move_pending()
	if hold and not space:
		return false
	if auto_steps > 0:
		return true
	if player.get("captive", false):
		return true
	if space:
		hold = false
	return bool(player.get("moving", false)) or space


func _process(delta: float) -> void:
	if toast_left > 0:
		toast_left -= delta
		if toast_left <= 0:
			toast_label.text = ""
	for l in feed_box.get_children():
		var left: float = float(l.get_meta("left", 0.0)) - delta
		l.set_meta("left", left)
		l.modulate.a = clampf(left / 1.5, 0.0, 1.0)
		if left <= 0.0:
			l.queue_free()
	if not connected:
		retry_left -= delta
		if retry_left <= 0.0 and not api.pending():
			retry_left = 2.0
			api.get_state()
			if map_seed < 0:
				api.get_map()
		return
	if _menu_open():
		side_panel.hide()
	dock.visible = not _menu_open() and not _resting()
	menu_shade.visible = _menu_open()
	map.covered = _menu_open() or side_panel.visible or front.visible or quest_screen.visible or settings.visible or report_popup.visible \
		or (menu_panel.gear_screen != null and menu_panel.gear_screen.visible) \
		or (menu_panel.party_screen != null and menu_panel.party_screen.visible) \
		or (menu_panel.dialog_screen != null and menu_panel.dialog_screen.visible)
	var flowing := _time_wanted()
	map.time_flowing = flowing
	if flowing:
		if map.has_march():
			var seconds := float(SPEEDS[speed_idx][1])
			map.advance_march(delta / seconds)
			wait_left = (1.0 - map.march_phase) * seconds
		else:
			wait_left -= delta
		if wait_left <= 0.0 and not api.pending():
			if api.step(1):
				wait_left = float(SPEEDS[maxi(speed_idx, 3) if _resting() else speed_idx][1])
	rest_btn.visible = _resting() and not _menu_open()
	var boat = player.get("boat")
	land_btn.visible = boat != null and not _menu_open()
	if player.get("captive", false):
		clock_label.text = "⛓ 被俘中……时间流逝"
	elif boat != null and not _menu_open():
		clock_label.text = "⏸ 船停在江上（2 继续 · 3 快进）" if hold else \
			"⛵ 行船去%s · %s" % [str(boat.get("to_name", "")), SPEEDS[speed_idx][0]]
	elif _resting():
		var r: Dictionary = player.resting
		var where := str(r.get("place", ""))
		if r.get("until") != null:
			clock_label.text = "☾ 在%s过夜……第 %d 天 %d 时动身" % [where, int(r.until) / 24, int(r.until) % 24]
		elif where != "":
			clock_label.text = "⏳ 在%s歇息……时间加速流逝" % where
		else:
			clock_label.text = "⛺ 扎营等待……时间加速流逝（T 或 Esc 结束）"
	elif _menu_open() or side_panel.visible:
		clock_label.text = "⏸ 菜单"
	elif settings.visible:
		clock_label.text = "⏸ 设置"
	elif hold:
		clock_label.text = "⏸ 已暂停（2 继续 · 3 快进 · 空格等待）"
	elif flowing:
		clock_label.text = "▶ 时间流逝 · %s · 空格停军" % SPEEDS[speed_idx][0]
	else:
		clock_label.text = "⏸ 暂停（左键行军，按住空格等待）"
	var ms: String = settings.status_text()
	if ms != "":
		clock_label.text += "　·　" + ms
	if capture_path != "" and capture_at >= 0.0 and map_seed >= 0:
		capture_at -= delta                 # --capture=PATH@SECONDS: shoot at that moment even if time is running
		if capture_at < 0.0:
			_capture()
	elif not flowing and capture_path != "" and not api.pending() and not map.animating() and map_seed >= 0:
		_capture()


func _toast(text: String) -> void:
	toast_label.text = text
	toast_left = 4.0


func _capture() -> void:
	var path := capture_path
	capture_path = ""
	if pending_report:
		pending_report = false
		var ids := report_events.keys()
		var pick = null
		for i in range(ids.size() - 1, -1, -1):
			var ev: Dictionary = report_events[ids[i]]
			if pick == null or (ev.get("player", false) and not pick.get("player", false)):
				pick = ev
		if pick != null:
			report_popup.open(pick, state)
	await get_tree().create_timer(2.0).timeout
	await get_tree().process_frame
	if DisplayServer.get_name() != "headless":
		get_viewport().get_texture().get_image().save_png(path)
		print("captured ", path)
	print("WARLORDS_OK day=%d events=%d parties=%d menu=%s gold=%s" % [int(state.day), log_lines.size(),
		state.parties.size(), str(player.get("menu") != null), str(player.get("gold"))])
	print("DISPLAY driver=%s window=%s mode=%d mouse_mode=%d" % [DisplayServer.get_name(), str(get_window().size),
		get_window().mode, Input.mouse_mode])
	get_tree().quit()


# ------------------------------------------------------------- network
func _on_failed(kind: String, message: String) -> void:
	if kind == "move" and not api.move_pending():
		map.clear_preview()
	if kind in ["reset", "reload", "move", "act", "talk", "config", "save", "load", "saves"]:
		_toast(message)
		if kind == "talk":
			menu_panel.set_waiting(false)
		return
	if kind == "map":
		map_seed = -1
	connected = false
	map.status_text = "无法连接模拟服务器，请先运行：python3 -m warlords.server" if state.is_empty() else "与服务器断开，正在重连…"
	status_label.text = message


func _on_response(kind: String, data: Dictionary) -> void:
	var t_resp := Time.get_ticks_usec()
	_on_response_inner(kind, data)
	if kind in ["step","move"] and OS.get_cmdline_user_args().has("--prof"):
		print("PROF %s: net %.1fms parse %.1fms (%d KB) apply %.1fms" % [kind, api.prof.get("net", 0), api.prof.get("parse", 0),
			int(api.prof.get("bytes", 0)) / 1024, (Time.get_ticks_usec() - t_resp) / 1000.0])


func _on_response_inner(kind: String, data: Dictionary) -> void:
	if kind in ["reset", "load"] or (kind == "move" and not api.move_pending()):
		map.clear_preview()
	if kind == "move":
		# A new journey starts immediately. Re-routing mid-stride must not
		# accelerate the simulation or restart its interpolation clock.
		if not player.get("moving", false):
			wait_left = 0.0
		if data.has("party"):
			if data.seed != map_seed or data.hour != state.get("hour") or not state.parties.has("player"):
				api.get_state()
				return
			player = data.player
			map.confirm_move(data.party, data.get("march", []))
			if not player.get("moving", false) and not api.move_pending():
				hold = false
				wait_left = 0.0
			for ev in data.get("events", []):
				_handle_event(ev)
			if side_panel.visible:
				_refresh_tabs()
			return
	if kind == "map":
		map_seed = int(data.seed)
		map.set_map(data.map)
		_apply_pending_view()
		return
	if kind == "talk":
		menu_panel.set_waiting(false)
	if kind == "saves":
		front.set_saves(data.get("saves", []), str(data.get("dir", "")))
		return
	if kind == "save":
		api.list_saves()                    # refresh the slot list
	if kind == "load":
		front.close()
	var result: Dictionary = data.get("result", {})
	if str(result.get("message", "")) != "":
		_toast(str(result.message))
	if kind == "reload":
		_toast("规则文档已重载（数值、准则、AI 档位立即生效）")
	connected = true
	map.status_text = ""
	var seed := int(data.get("seed", 0))
	if kind == "reset" or kind == "load" or (kind == "state" and state.is_empty()):
		log_lines.clear()
		log_text.clear()
		_log_shown = 0
		for l in feed_box.get_children():
			l.queue_free()
		report_events.clear()
		map.speeches.clear()
		map.effects.clear()
		report_popup.close()
		menu_panel.close()
		if seed != map_seed:
			api.get_map(kind in ["load", "reset"])
		map.follow_id = "player"
	state = data.state
	var was_creating := bool(player.get("creating", false))
	player = data.get("player", {})
	if not has_meta("saves_hook") and OS.get_cmdline_user_args().has("--open-saves"):   # tests: open the save panel
		set_meta("saves_hook", true)
		front.show_saves.call_deferred(false, "")
	# fog of war: only what the player's scouts can see is drawn (creating a character = see all)
	map.vision = 0.0 if player.is_empty() or bool(player.get("creating", false)) else float(player.get("vision", 0.0))
	map.my_kingdom = player.get("kingdom")
	map.my_fiefs = player.get("fiefs", [])
	map.known_hideouts = player.get("known_hideouts", [])
	var bt = player.get("boat")
	map.boat_route = bt.get("route", []) if bt is Dictionary else []
	if was_creating and not bool(player.get("creating", false)) and front.page == "new":
		front.close()                       # the new game has begun
	if was_creating and not bool(player.get("creating", false)) and state.has("parties"):
		# character creation just finished: fly the camera to where you start
		var pp: Dictionary = data.get("state", {}).get("parties", {}).get("player", {})
		if pp.has("pos"):
			map.focus.call_deferred(Vector2(pp.pos[0], pp.pos[1]), map.close_zoom(3.0))
	ai_info = data.get("ai", {})
	front.ai_ready()
	quest_screen.show_player(player)
	if OS.get_cmdline_user_args().has("--quests") and not has_meta("quests_hook") and session_active():
		set_meta("quests_hook", true)                       # tests: open the quest log
		quest_screen.open(player)
	front.refresh()
	goods = state.get("goods", {})
	for ev in data.get("events", []):
		_handle_event(ev)            # battle reports open from the chronicle's 〔战报〕 link, not by themselves
	map.set_state(state, float(SPEEDS[speed_idx][1]))
	if data.has("march") or kind in ["state", "reset", "load", "step", "move"] or not player.get("moving", false):
		map.set_march(data.get("march", []))
	if kind == "step" and auto_steps > 0:
		auto_steps -= 1
	if player.get("menu") != null and str(player.menu.get("type", "")) == "battle":
		menu_panel.close()
		map.follow_id = ""
		_start_battle(player.menu)
	elif player.get("menu") != null and str(player.menu.get("type", "")) == "walk":
		menu_panel.close()
		map.follow_id = ""
		_start_walk(player.menu)
	elif player.get("menu") != null and str(player.menu.get("type", "")) == "create" and front.visible:
		menu_panel.close()
		if front.wants_create():
			front.show_create(player.menu)
	elif player.get("menu") != null:
		menu_panel.open(player.menu)
		map.follow_id = ""
	else:
		menu_panel.close()
	if not bool(player.get("moving", false)) and not player.get("captive", false):
		map.follow_id = ""
	if player.get("captive", false):
		# a prisoner sees where they take him: the camera rides with the escort, or rests on the prison town
		if player.get("held_in") != null and state.settlements.has(str(player.held_in)):
			map.follow_id = ""
			if not has_meta("held_shown") or get_meta("held_shown") != str(player.held_in):
				set_meta("held_shown", str(player.held_in))
				map.focus(map.settlement_pos(str(player.held_in)), maxf(map.zoom, map.close_zoom(2.0)))
		elif player.get("captor") != null and state.parties.has(str(player.captor)):
			map.follow_id = str(player.captor)
	_apply_pending_actions()
	if ai_info.get("components", []).is_empty():
		status_label.text = "单机模式 · 规则 AI · 种子 %d" % seed
	else:
		var pend := int(ai_info.get("pending", 0))
		var llm := "%s %s" % [ai_info.llm, ai_info.get("model", "")] if ai_info.get("llm") != null else "规则 AI"
		status_label.text = "AI：%s · %s 档「%s」%s · 种子 %d" % [llm, str(ai_info.get("tier", "?")),
			str(ai_info.get("tier_name", "")), (" · %d 位将军正在思考" % pend) if pend > 0 else "", seed]
		if str(ai_info.get("error", "")) != "":
			status_label.text += "\nLLM 不可用：" + str(ai_info.error)
	_refresh_all()


# ------------------------------------------------------------- 3D battles
var _battle: Node = null


## "亲自上阵": the server opened a battle — leave the map for the 3D field (client/battle), then send
## the casualties back. Headless runs (tests) let the troops fight it out instead.
func _start_battle(m: Dictionary) -> void:
	if _battle != null:
		return
	if DisplayServer.get_name() == "headless" or OS.get_cmdline_user_args().has("--no3d"):
		api.act("autoresolve")
		return
	var script: Script = load("res://battle/scripts/battle.gd")
	_battle = script.new()
	_battle.preset_setup = m.get("setup", {}).duplicate()
	if not _battle.preset_setup.has("battle_size"):
		_battle.preset_setup["battle_size"] = settings.battle_size
	elif _battle.preset_setup.has("river"):
		# a fight on the decks: no more than the boats hold, nor more than you set
		_battle.preset_setup["battle_size"] = mini(int(_battle.preset_setup.battle_size), settings.battle_size)
	_battle.preset_setup["difficulty"] = settings.difficulty()
	_battle.embedded = true
	if OS.get_cmdline_user_args().has("--battle-auto"):
		_battle.auto = true                       # tests: the AI plays your character
	_battle.closed.connect(_on_battle_closed)
	visible = false
	process_mode = Node.PROCESS_MODE_DISABLED
	settings.external_mouse = true
	get_tree().root.add_child(_battle)


## "在城中走走": the 3D streets of a town / castle / village (battle/scripts/walk.gd). What the player
## chose there (talk to the lord, trade, recruit…) comes back as an ordinary menu option.
func _start_walk(m: Dictionary) -> void:
	if _battle != null:
		return
	if DisplayServer.get_name() == "headless" or OS.get_cmdline_user_args().has("--no3d"):
		api.act("back")
		return
	var script: Script = load("res://battle/scripts/walk.gd")
	_battle = script.new()
	_battle.preset_setup = m.get("setup", {}).duplicate()
	_battle.preset_setup["difficulty"] = settings.difficulty()
	_battle.preset_setup["_server"] = api.base_url       # conversations in the street go straight to the server
	_battle.embedded = true
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--walk-capture="):             # tests: screenshot the walk after N s, then leave it
			var parts := arg.substr(15).split("@")
			_battle._capture_path = parts[0]
			_battle._capture_at = float(parts[1]) if parts.size() > 1 else 2.0
	_battle.closed.connect(_on_walk_closed)
	visible = false
	process_mode = Node.PROCESS_MODE_DISABLED
	settings.external_mouse = true
	get_tree().root.add_child(_battle)


func _on_walk_closed(result: Dictionary) -> void:
	_battle = null
	visible = true
	process_mode = Node.PROCESS_MODE_INHERIT
	settings.external_mouse = false
	settings.apply_mouse()
	var act := str(result.get("action", "back"))
	if act == "_handoff":
		api.get_state()                       # the walk's own conversation led somewhere the map handles
		return
	if act == "trade":
		menu_panel.trade_next = true          # the market screen is the client's own: open it on return
		act = "back"
	var data := {}
	for k in ["hero", "choice"]:
		if result.has(k):
			data[k] = result[k]
	api.act(act, data)


func _on_battle_closed(result: Dictionary) -> void:
	_battle = null
	visible = true
	process_mode = Node.PROCESS_MODE_INHERIT
	settings.external_mouse = false
	settings.apply_mouse()
	api.battle(result)


func _apply_pending_actions() -> void:
	if pending_select != "":
		var parts := pending_select.split(":")
		pending_select = ""
		map.select(parts[0], parts[1])
	if pending_tab >= 0:
		_show_side(pending_tab)
		pending_tab = -1
	if pending_menu != "" and player.get("menu") != null and not api.pending():
		# --menu=origin:zhao,background:lowborn,leave  — one step per state update (tests / screenshots)
		var steps := pending_menu.split(",")
		var step: String = steps[0]
		steps.remove_at(0)
		pending_menu = ",".join(steps)
		var parts := step.split(":")
		api.act(parts[0], {"choice": parts[1]} if parts.size() > 1 else {})
	elif pending_goto != "" and player.get("menu") == null:
		var v := pending_goto.split(",")
		pending_goto = ""
		api.move(map.march_order({"kind": "point", "pos": [float(v[0]), float(v[1])]}))


func _apply_pending_view() -> void:
	if pending_zoom == "":
		return
	var v := pending_zoom.split(",")
	if v.size() == 3:
		map.focus(Vector2(float(v[0]), float(v[1])), map.close_zoom(float(v[2])))


func _handle_event(ev: Dictionary) -> void:
	var t: String = ev.type
	var pos = ev.get("pos")
	if pos != null:
		var wp := Vector2(pos[0], pos[1])
		match t:
			"battle":
				map.add_effect("battle", wp, Color("ffa040"))
			"conquest":
				map.add_effect("conquest", wp, map.faction_color(ev.new), 2.4)
			"rebellion":
				map.add_effect("rebellion", wp, map.faction_color(ev.new), 2.4)
			"capture":
				map.add_effect("capture", wp, Color("c99cff"))
			"raid", "raid_start":
				map.add_effect("raid", wp, Color("ff7a30"))
			"hideout_cleared":
				map.add_effect("battle", wp, Color("d9b44a"))
	if t == "siege_start" and ev.has("settlement"):
		map.add_effect("siege", map.settlement_pos(ev.settlement), Color("e5534b"))
	ev["_known"] = _heard_of(ev)
	if t == "speech" and ev.has("hero") and _speaker_in_sight(str(ev.hero)):
		var txt: String = ev.text
		var i := txt.find("「")
		map.say(ev.hero, txt.substr(i + 1).trim_suffix("」") if i >= 0 else txt)
	if t in FEED_TYPES and (ev.get("player", false) or t in NEWS) and ev.get("_known", true):
		_feed(ev)
	if t in REPORT_TYPES and ev.has("report"):
		_report_seq += 1
		ev["_rid"] = _report_seq
		report_events[_report_seq] = ev
		if report_events.size() > 400:
			report_events.erase(report_events.keys()[0])
	log_lines.append(ev)
	if log_lines.size() > 800:
		log_lines = log_lines.slice(log_lines.size() - 800)
	_append_log(ev)


## One line in the map feed (newest at the bottom), fading after FEED_LIFE seconds.
func _feed(ev: Dictionary) -> void:
	var l := Label.new()
	l.text = str(ev.text)
	l.add_theme_font_size_override("font_size", 14)
	l.add_theme_color_override("font_color", Color("#" + str(EVENT_COLORS.get(str(ev.type), "cfd8dc"))))
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	l.add_theme_constant_override("outline_size", 4)
	l.set_meta("left", FEED_LIFE)
	feed_box.add_child(l)
	while feed_box.get_child_count() > FEED_MAX:
		var old := feed_box.get_child(0)
		feed_box.remove_child(old)
		old.queue_free()


func _speaker_in_sight(hid: String) -> bool:
	var h = state.get("heroes", {}).get(hid)
	return h != null and h.get("party") != null and map.party_known(str(h.party))


# -------------------------------------------------------------- render
func _refresh_all() -> void:
	var hour := int(state.hour) % 24
	time_label.text = "第 %d 天 %02d时" % [int(state.day), hour]
	if side_panel.visible:
		_refresh_tabs()


func _refresh_tabs() -> void:
	match tabs.current_tab:
		0:
			party_text.text = _player_panel()
		1:
			_refresh_details()
		2:
			realms_text.text = _realms()
		3:
			council_text.text = _council()


func _esc(s) -> String:
	return str(s).replace("[", "[lb]")


func _fcol(fid) -> String:
	if fid == null or not state.kingdoms.has(fid):
		return "aab4ae"
	return Color(state.kingdoms[fid].color).to_html(false)


func _fname(fid) -> String:
	if fid == null:
		return "无"
	if str(fid) == "__player":
		return "你"
	if state.kingdoms.has(fid):
		return state.kingdoms[fid].name
	return "匪寇" if str(fid) == "__bandit" else "中立"


func _hero_link(hid) -> String:
	if str(hid) == "player":
		return "[color=#9ff0b0]你[/color]"
	if hid == null or not state.heroes.has(hid):
		return "?"
	var h: Dictionary = state.heroes[hid]
	return "[url=hero:%s][color=#%s]%s[/color][/url]" % [hid, _fcol(h.kingdom), _esc(h.name)]


func _settle_link(sid) -> String:
	if sid == null or not state.settlements.has(sid):
		return "?"
	var s: Dictionary = state.settlements[sid]
	return "[url=settlement:%s][color=#%s]%s[/color][/url]" % [sid, _fcol(s.faction), _esc(s.name)]


func _kingdom_link(kid) -> String:
	if kid == null or not state.kingdoms.has(kid):
		return _fname(kid)
	return "[url=kingdom:%s][color=#%s]%s[/color][/url]" % [kid, _fcol(kid), _esc(state.kingdoms[kid].name)]


func _troop_table(troops: Array) -> String:
	if troops.is_empty():
		return "[color=#8c9a94]无[/color]\n"
	var out := "[table=3]"
	for t in troops:
		var cls: String = {"inf": "步", "arc": "射", "cav": "骑"}.get(t.cls, "")
		out += "[cell][color=#8c9a94]%s[/color]%s%s  [/cell][cell]%d[/cell][cell]%s[/cell]" % [
			cls, "★".repeat(int(t.tier)), _esc(t.name), int(t.healthy),
			"[color=#e8b86a]+%d伤[/color]" % int(t.wounded) if int(t.wounded) > 0 else ""]
	return out + "[/table]\n"


func _target_text(order) -> String:
	if order == null:
		return "无"
	var o: Dictionary = order
	var txt: String = ORDER_NAMES.get(o.type, o.type)
	var tgt = o.get("target")
	if tgt != null:
		if state.settlements.has(tgt):
			txt += " " + _settle_link(tgt)
		elif state.parties.has(tgt):
			var q: Dictionary = state.parties[tgt]
			txt += " " + (_hero_link(q.hero) if q.hero != null else _esc(q.name))
		elif state.heroes.has(tgt):
			txt += " " + _hero_link(tgt)
	return txt                       # what a party is doing, never why (that is in the lord's head)


func _refresh_details() -> void:
	if state.is_empty():
		return
	var k: String = map.sel_kind
	var id: String = map.sel_id
	if k == "party" and id == "player":
		detail_text.text = _player_panel()
	elif k == "party" and state.parties.has(id):
		var p: Dictionary = state.parties[id]
		detail_text.text = _hero_details(p.hero) if p.hero != null else _party_details(p)
	elif k == "hero" and state.heroes.has(id):
		detail_text.text = _hero_details(id)
	elif k == "settlement" and state.settlements.has(id):
		detail_text.text = _settlement_details(id)
	elif k == "kingdom" and state.kingdoms.has(id):
		detail_text.text = _kingdom_details(id)
	else:
		detail_text.text = ("[color=#8c9a94]点击地图上的人马、城池、村落查看详情。\n\n"
			+ "图例：城墙 = 城，塔楼 = 关塞，小屋 = 村落（冒烟 = 被劫掠），红色帐篷 = 匪巢；\n"
			+ "骑马举旗 = 将军（金边 = 君主，大旗 = 大军），紫边旗 = 义从，驮马 = 商队，\n"
			+ "牵驴的农夫 = 村民，举破红布的步行者 = 匪寇，两名持矛骑手 = 游侠，\n"
			+ "一串背包袱的灰衣人 = 流民（可收编、可安置到你的封地）。\n"
			+ "城池外的红圈 = 正被围攻，金色弧线 = 攻城器械进度。[/color]")


func _hero_details(hid: String) -> String:
	var h: Dictionary = state.heroes[hid]
	var kd: Dictionary = state.kingdoms[h.kingdom]
	var out := "[b][font_size=19]%s[/font_size][/b]  %s%s\n" % [_esc(h.name), _kingdom_link(h.kingdom),
		"  [color=#f2c75c]君主[/color]" if kd.ruler == hid else ""]
	# like Warband's encyclopedia: what anyone could know. His character only once you have dealt with him;
	# never his purse, his standing with his lord, his memories or why he does what he does.
	var met: bool = hid in player.get("met", [])
	out += ("[color=#8c9a94]%s[/color]\n" % _esc(h.persona)) if met else "[color=#8c9a94]（还没打过交道，不知其为人）[/color]\n"
	out += "名望 %d · 对你好感 %+d\n" % [int(h.renown), int(player.get("relations", {}).get(hid, 0))]
	if str(h.captive_of) == "__dead":
		out += "[color=#ff8f8f]已被斩首[/color]\n"
	elif h.captive_of != null:
		out += "[color=#c99cff]被%s俘虏%s，已关押 %d 天[/color]\n" % [_fname(h.captive_of),
			("，关在" + _settle_link(h.captive_at)) if h.captive_at != null else "", int(h.captive_days)]
	elif h.party != null and state.parties.has(h.party) and not map.party_known(h.party):
		var ls: String = map.last_seen_text(h.party)
		out += "[color=#8c9a94]行踪不明（不在你的视野内）%s[/color]\n" % (("——" + ls) if ls != "" else "")
	elif h.party != null and state.parties.has(h.party):
		var p: Dictionary = state.parties[h.party]
		out += "部队：[b]%d[/b] 人（伤 %d）· 战力 %d · 日行 %d 里 · %s\n" % [int(p.size), int(p.wounded), int(p.power),
			int(p.speed), MODE_NAMES.get(p.mode, p.mode)]
		out += "任务：%s\n" % _target_text(p.order)
		if p.army != null and state.armies.has(p.army):
			var a: Dictionary = state.armies[p.army]
			var ms: Array[String] = []
			for m in a.members:
				ms.append(_hero_link(m))
			out += "军团：统帅 %s，成员 %s，军心 %d\n" % [_hero_link(a.leader), "、".join(ms), int(a.cohesion)]
		if int(p.prisoners) > 0:
			out += "押送俘虏 %d 人\n" % int(p.prisoners)
		out += _troop_table(p.troops)
	if met and str(h.last_speech) != "":
		out += "[i]「%s」[/i]\n" % _esc(h.last_speech)
	var fiefs: Array[String] = []
	for sid in state.settlements:
		var s: Dictionary = state.settlements[sid]
		if s.owner == hid and (s.kind == "town" or s.kind == "castle"):
			fiefs.append(_settle_link(sid))
	out += "封地：%s\n" % ("、".join(fiefs) if fiefs.size() else "无")
	if h.caravans.size():
		out += "商队：%d 支\n" % h.caravans.size()
	return out


func _player_panel() -> String:
	if player.is_empty() or not state.parties.has("player"):
		return "[color=#8c9a94]（没有玩家部队）[/color]"
	if bool(player.get("creating", false)):
		return "[color=#8c9a94]正在创建角色：先选出身地区，再选家世。\n\n出身决定你的文化、兵源与起点；家世决定起始的钱、部众、名望与门第。[/color]"
	var p: Dictionary = state.parties["player"]
	var status := "无主之人"
	if player.get("kingdom") != null:
		status = "%s之臣" % _kingdom_link(player.kingdom)
	elif player.get("contract") != null:
		status = "%s的义从（日薪 %d 金，至第 %d 天）" % [_kingdom_link(player.contract), int(player.contract_pay), int(player.contract_until)]
	var out := "[b][font_size=19]你的部队[/font_size][/b]  %s\n" % status
	if str(player.get("background_name", "")) != "":
		out += "[color=#8c9a94]出身 %s · %s[/color]\n" % [player.origin_name, player.background_name]
	var comp_txt: Array[String] = []
	for c in player.get("companions", []):
		comp_txt.append("%s（%d 级，士气 %d%s）" % [c.name, int(c.level), int(c.morale),
			("，养伤 %d 天" % int(c.wounded)) if int(c.wounded) > 0 else ""])
	if comp_txt.size():
		out += "同伴：%s [color=#8c9a94]（C 加点 · I 换装）[/color]\n" % "、".join(comp_txt)
	var ch = player.get("char")
	if ch != null:
		var pts: Dictionary = ch.get("points", {})
		var spare := int(pts.get("attr", 0)) + int(pts.get("skill", 0))
		out += "等级 [b]%d[/b] · 经验 %d / %d%s\n" % [int(ch.level), int(ch.xp), int(ch.next_xp),
			("  [color=#f2c75c]有 %d 个点数可分配（按 C）[/color]" % spare) if spare > 0 else ""]
	if player.get("captive", false):
		var where := ""
		if player.get("held_in") != null:
			where = "关在%s的牢里" % _settle_link(str(player.held_in))
		elif str(player.get("captor_name", "")) != "":
			where = "被%s押着走" % str(player.captor_name)
		out += "[color=#ff8f8f]你是俘虏，%s；第 %d 天 %02d 时前后有机会逃脱[/color]\n" % [where, int(int(player.captive_until) / 24), int(player.captive_until) % 24]
	out += "金币 [b]%d[/b] · 名望 %d · 部队 %d/%d 人（伤 %d）· 战力 %d · 日行 %d 里 · 视野 %d 里%s\n" % [int(player.gold), int(player.renown),
		int(p.size) + int(p.wounded), int(player.limit), int(p.wounded), int(p.power), int(p.speed),
		int(player.get("vision", 0)), "（夜）" if player.get("night", false) else ""]
	if int(player.get("dread", 0)) > 0:
		out += "[color=#ff8f8f]威名 %d[/color] [color=#8c9a94]（斩过敌将，敌将更易畏死归降，但其国人与同族记恨你）[/color]\n" % int(player.dread)
	var caps: Array[String] = []
	for c in player.get("captives", []):
		caps.append(_hero_link(c.id))
	if caps.size():
		out += "关押的将军：%s [color=#8c9a94]（进城可提审：招降 / 索赎 / 释放 / 斩首）[/color]\n" % "、".join(caps)
	var wars: Array[String] = []
	for k in player.get("wars", []):
		wars.append(_kingdom_link(k))
	if wars.size() and player.get("kingdom") == null and player.get("contract") == null:
		out += "[color=#ff6b5b]与你为敌：[/color]%s\n" % "、".join(wars)
	var fiefs: Array[String] = []
	for sid in player.get("fiefs", []):
		fiefs.append(_settle_link(sid))
	if fiefs.size():
		out += "封地：%s\n" % "、".join(fiefs)
	var vills: Array[String] = []
	for sid in player.get("villages", []):
		vills.append(_settle_link(sid))
	if vills.size():
		out += "食邑：%s（每日交租）\n" % "、".join(vills)
	if int(p.prisoners) > 0:
		out += "俘虏 %d 人（到城里卖给赎金掮客）\n" % int(p.prisoners)
	var cargo: Dictionary = player.get("cargo", {})
	var cs: Array[String] = []
	for g in cargo:
		if int(cargo[g]) > 0:
			cs.append("%s×%d" % [goods.get(g, g), int(cargo[g])])
	out += "货物（%d/%d）：%s\n" % [_sum_values(cargo), int(player.cargo_cap), "、".join(cs) if cs.size() else "无"]
	out += _troop_table(p.troops)
	var rels: Array = []
	var rd: Dictionary = player.get("relations", {})
	for hid in rd:
		rels.append([int(rd[hid]), hid])
	rels.sort_custom(func(a, b): return abs(a[0]) > abs(b[0]))
	if rels.size():
		var parts: Array[String] = []
		for r in rels.slice(0, 8):
			parts.append("%s [color=#%s]%+d[/color]" % [_hero_link(r[1]), "8fd3a0" if r[0] > 0 else "ff8f8f", r[0]])
		out += "诸将对你的看法：%s\n" % "  ".join(parts)
	var qs: Array = player.get("quests", [])
	if qs.size():
		out += "\n[color=#f2c75c]差事[/color] [color=#8c9a94]（按 Q 看详情）[/color]\n"
		for line in qs:
			out += "[color=#efe6d2]· %s[/color]\n" % _esc(line)
	var adv: Array = player.get("advice", [])
	if adv.size():
		out += "\n[color=#f2c75c]下一步[/color]\n"
		for line in adv:
			out += "[color=#cfd6dc]· %s[/color]\n" % _esc(line)
	return out


func _sum_values(d: Dictionary) -> int:
	var n := 0
	for k in d:
		n += int(d[k])
	return n


func _party_details(p: Dictionary) -> String:
	var out := "[b][font_size=18]%s[/font_size][/b]  %s" % [_esc(p.name), KIND_NAMES.get(p.kind, p.kind)]
	if p.faction != null and state.kingdoms.has(p.faction):
		out += " · " + _kingdom_link(p.faction)
	if p.kind == "merc":
		out += " · " + ("受雇于" + _kingdom_link(p.contract) if p.contract != null else "待雇")
	out += "\n%d 人（伤 %d）· 战力 %d · 日行 %d 里 · %s\n" % [int(p.size), int(p.wounded), int(p.power), int(p.speed),
		MODE_NAMES.get(p.mode, p.mode)]
	if p.owner != null:
		out += "东家：%s\n" % _hero_link(p.owner)
	if p.home != null and state.settlements.has(p.home):
		out += "据点：%s\n" % _settle_link(p.home)
	if int(p.gold) > 0:
		out += "金币：%d\n" % int(p.gold)
	if p.cargo.size():
		var cs: Array[String] = []
		for g in p.cargo:
			cs.append("%s×%d" % [goods.get(g, g), int(p.cargo[g])])
		out += "货物：%s\n" % "、".join(cs)
	if int(p.prisoners) > 0:
		out += "俘虏：%d 人\n" % int(p.prisoners)
	return out + _troop_table(p.troops)


func _settlement_details(sid: String) -> String:
	var s: Dictionary = state.settlements[sid]
	var kinds := {"town": "城", "castle": "关塞", "village": "村落", "hideout": "匪巢"}
	var out := "[b][font_size=19]%s[/font_size][/b]  %s" % [_esc(s.name), kinds.get(s.kind, s.kind)]
	var known: bool = map.knows_settlement(sid)
	if s.kind == "hideout":
		if not known:
			return out + "\n[color=#8c9a94]不在视野内，匪众多少不得而知——走近些再看。[/color]\n"
		return out + "\n匪众约 %d 人\n" % int(s.garrison_size) + _troop_table(s.garrison)
	out += " · %s\n" % _kingdom_link(s.faction)
	out += "守将：%s\n" % _hero_link(s.owner)
	if s.kind == "village":
		if known:
			out += "所属：%s · 繁荣 %d · 民兵 %d · 特产 %s（库存 %d）\n" % [_settle_link(s.bound), int(s.prosperity),
				int(s.militia), goods.get(s.produce, s.produce), int(s.stock)]
		else:
			out += "所属：%s · 特产 %s\n" % [_settle_link(s.bound), goods.get(s.produce, s.produce)]
		if s.raided:
			out += "[color=#ff9a5a]刚遭劫掠，正在恢复[/color]\n"
		return out
	if not known:
		out += "城墙 %d 级\n[color=#8c9a94]不在视野内：城防、守军与城中驻扎的部队看不清——走近些再看。[/color]\n" % int(s.walls)
		if s.siege != null:
			out += "[color=#e5534b]传闻正被%s围攻[/color]\n" % _fname(s.siege.kingdom)
		return out + _recent_battles(sid)
	out += "繁荣 %d · 民心 %d · 存粮 %d · 城墙 %d 级 · 民兵 %d\n" % [int(s.prosperity), int(s.loyalty), int(s.food),
		int(s.walls), int(s.militia)]
	if int(s.loyalty) < 30:
		out += "[color=#ff8f8f]民心低落，可能叛乱[/color]\n"
	if s.siege != null:
		out += "[color=#e5534b]正被%s围攻，攻城器械进度 %d%%[/color]\n" % [_fname(s.siege.kingdom), int(float(s.siege.progress) * 100)]
	var vs: Array[String] = []
	for v in s.villages:
		vs.append(_settle_link(v))
	if vs.size():
		out += "村庄：%s\n" % "、".join(vs)
	var here: Array[String] = []
	var camp: Array[String] = []
	for pid in map._at.get(sid, []):
		var p: Dictionary = state.parties[pid]
		var txt := (_hero_link(p.hero) if p.hero != null else _esc(p.name)) + "(%d)" % int(p.size)
		if p.inside == sid or not s.kind in ["town", "castle"]:
			here.append(txt)
		else:
			camp.append(txt)
	if here.size():
		out += "%s：%s\n" % ["城内" if s.kind in ["town", "castle"] else "此地", "  ".join(here)]
	if camp.size():
		out += "城外扎营：%s\n" % "  ".join(camp)
	out += "[color=#8c9a94]守军 %d 人：[/color]\n" % int(s.garrison_size) + _troop_table(s.garrison)
	if s.has("market"):
		out += "[color=#8c9a94]市场：[/color]\n[table=3]"
		for g in s.market:
			var m: Dictionary = s.market[g]
			out += "[cell]%s  [/cell][cell]库存 %d  [/cell][cell]%d 金[/cell]" % [goods.get(g, g), int(m.stock), int(m.price)]
		out += "[/table]\n"
	return out + _recent_battles(sid)


func _recent_battles(sid: String) -> String:
	var s: Dictionary = state.settlements[sid]
	var recent: Array[String] = []
	var ids := report_events.keys()
	for i in range(ids.size() - 1, -1, -1):
		var ev: Dictionary = report_events[ids[i]]
		if ev.get("settlement") == sid or str(ev.get("place", "")).begins_with(s.name):
			recent.append("[url=report:%d][color=#f2c75c]第%d天 %s[/color][/url]" % [int(ev._rid), int(ev.day),
				{"battle": "会战", "conquest": "攻陷", "assault_failed": "强攻失败", "hideout_cleared": "剿匪"}.get(ev.type, "")])
			if recent.size() >= 5:
				break
	return ("最近战事：%s\n" % "  ".join(recent)) if recent.size() else ""


func _kingdom_details(kid: String) -> String:
	var k: Dictionary = state.kingdoms[kid]
	var out := "[b][font_size=19][color=#%s]%s[/color][/font_size][/b]%s\n" % [_fcol(kid), _esc(k.name), "（已覆灭）" if not k.alive else ""]
	out += "君主：%s · 城池 %d · 实力 %d\n" % [_hero_link(k.ruler), int(k.fiefs), int(k.strength)]
	for e in k.wars:
		var wv: Dictionary = k.wars[e]
		out += "[color=#ff6b5b]交战[/color] %s：%d 天，战争分数 %+d，伤亡 我%d / 敌%d\n" % [_kingdom_link(e),
			int(state.day) - int(wv.since), int(wv.score), int(wv.losses[0]), int(wv.losses[1])]
	for e in k.truces:
		out += "[color=#8fd3a0]停战[/color] %s：至第 %d 天\n" % [_kingdom_link(e), int(k.truces[e])]
	for e in k.tributes:
		out += "向 %s 支付岁贡 %d 金/日（至第 %d 天）\n" % [_kingdom_link(e), int(k.tributes[e].amount), int(k.tributes[e].until)]
	for m in k.mercenaries:
		if state.parties.has(m):
			out += "雇佣：%s（%d 人）\n" % [_esc(state.parties[m].name), int(state.parties[m].size)]
	out += "[color=#8c9a94]诸将：[/color]\n"
	for hid in state.heroes:
		var h: Dictionary = state.heroes[hid]
		if h.kingdom != kid:
			continue
		var st := ""
		if str(h.captive_of) == "__dead":
			st = "[color=#ff8f8f]已死[/color]"
		elif h.captive_of != null:
			st = "[color=#c99cff]被俘[/color]"
		elif h.party != null and state.parties.has(h.party) and not map.party_known(h.party):
			st = "[color=#8c9a94]行踪不明[/color]"
		elif h.party != null and state.parties.has(h.party):
			var p: Dictionary = state.parties[h.party]
			st = "%d人 · %s" % [int(p.size), ORDER_NAMES.get(p.order.type, "") if p.order != null else MODE_NAMES.get(p.mode, "")]
		out += "  %s %s  [color=#8c9a94]影响%d 金%d[/color]\n" % [_hero_link(hid), st, int(h.influence), int(h.gold)]
	return out


func _realms() -> String:
	var out := ""
	for kid in state.kingdoms:
		var k: Dictionary = state.kingdoms[kid]
		if not k.alive:
			out += "[color=#%s]■[/color] [s]%s[/s] [color=#8c9a94]已覆灭[/color]\n\n" % [_fcol(kid), _esc(k.name)]
			continue
		var wars: Array[String] = []
		for e in k.wars:
			wars.append(_kingdom_link(e))
		out += "[color=#%s]■[/color] [b]%s[/b]  [color=#8c9a94]君主[/color] %s  [color=#8c9a94]城池 %d · 实力 %d[/color]\n" % [
			_fcol(kid), _kingdom_link(kid), _hero_link(k.ruler), int(k.fiefs), int(k.strength)]
		out += "    交战：%s\n" % ("、".join(wars) if wars.size() else "[color=#8fd3a0]和平[/color]")
		var hs: Array[String] = []
		for hid in state.heroes:
			var h: Dictionary = state.heroes[hid]
			if h.kingdom != kid:
				continue
			var tag := "死" if str(h.captive_of) == "__dead" else ("俘" if h.captive_of != null else "")
			if tag == "" and h.party != null and state.parties.has(h.party):
				tag = str(int(state.parties[h.party].size)) if map.party_known(h.party) else "?" 
			hs.append("%s[color=#8c9a94](%s)[/color]" % [_hero_link(hid), tag])
		out += "    " + "  ".join(hs) + "\n\n"
	return out


func _council() -> String:
	# only your own realm's council: what other courts debate, and why anyone votes as he does, is not yours to know
	var mine = player.get("kingdom")
	if mine == null:
		return "[color=#8c9a94]你不是任何一国的臣子，朝议的内情无从得知。各国宣战、议和、分封的结果会作为消息传到你耳中。[/color]"
	var ds: Array = state.decisions.values().filter(func(d): return d.kingdom == mine)
	if ds.is_empty():
		return "[color=#8c9a94]本国朝议暂无议题。将军们会定期建言宣战或议和，新攻下的城池会交由朝议推举分封。[/color]"
	ds.sort_custom(func(a, b): return int(a.created) > int(b.created))
	var out := ""
	var kinds := {"war": "宣战", "peace": "议和", "fief": "分封"}
	for d in ds:
		var subj := ""
		if d.kind == "fief":
			subj = _settle_link(d.subject)
		else:
			subj = _kingdom_link(d.subject)
		out += "[b]%s[/b] · %s · %s" % [_kingdom_link(d.kingdom), kinds.get(d.kind, d.kind), subj]
		if d.proposer != null:
			out += " · 提议人 %s" % _hero_link(d.proposer)
		out += "  [color=#8c9a94]第%d天[/color]\n" % int(int(d.created) / 24)
		if str(d.note) != "":
			out += "  [i]「%s」[/i]\n" % _esc(d.note)
		var labels := {}
		for o in d.options:
			labels[o.id] = str(o.label).split("（")[0]
		for hid in d.votes:
			var v: Dictionary = d.votes[hid]
			out += "  %s → %s\n" % [_hero_link(hid), _esc(labels.get(v.option, v.option))]
		if d.resolved and d.result != null:
			out += "  [color=#8fc6ff]裁决：%s[/color]%s\n" % [_esc(labels.get(d.result, d.result)), ""]
		elif not d.resolved:
			out += "  [color=#f2c75c]表决中…[/color]\n"
		out += "\n"
	return out



## Would word of this event reach the player? (fog of war for the chronicle)
func _heard_of(ev: Dictionary) -> bool:
	var t: String = ev.type
	if ev.get("player", false) or t in NEWS:
		return true
	var mine = player.get("kingdom")
	if mine != null:
		for k in ["kingdom", "by", "new", "old", "faction"]:
			if str(ev.get(k, "")) == str(mine):
				return true
		if t in ["decision_opened", "decision_resolved"]:
			return str(ev.get("kingdom", "")) == str(mine)
	if t in ["decision_opened", "decision_resolved"]:
		return false                      # other realms' court business stays behind closed doors
	var pos = ev.get("pos")
	if pos == null and ev.has("settlement") and state.get("settlements", {}).has(ev.settlement):
		return map.knows_settlement(str(ev.settlement))
	if pos == null and ev.has("hero") and state.get("heroes", {}).has(ev.hero):
		var pid = state.heroes[ev.hero].party
		return pid != null and map.party_known(str(pid))
	if pos == null:
		return true
	return map.sees(Vector2(pos[0], pos[1]))


## The chronicle is appended line by line as events arrive (re-parsing hundreds of lines every time step
## made the map stutter); it is rebuilt from scratch only when the 琐事 filter changes or it grows too long.
func _append_log(ev: Dictionary) -> void:
	var line := _log_line(ev)
	if line == "":
		return
	_log_shown += 1
	if _log_shown > LOG_KEEP + 100:
		_render_log()
		return
	log_text.append_text(line)


func _log_line(ev: Dictionary) -> String:
	var t: String = ev.type
	if t in SECRET or not ev.get("_known", true):
		return ""                       # a lord's private decisions; things beyond the reach of your scouts
	if t in MINOR and not show_minor:
		return ""
	var c: String = EVENT_COLORS.get(t, "cfd8dc")
	var text := _esc(ev.text)
	if t == "speech":
		text = "[i]%s[/i]" % text
	var pos = ev.get("pos")
	if pos == null and ev.has("settlement") and state.get("settlements", {}).has(ev.settlement):
		pos = state.settlements[ev.settlement].pos
	if pos != null:
		text = "[url=goto:%d,%d][color=#%s]%s[/color][/url]" % [int(pos[0]), int(pos[1]), c, text]
	else:
		text = "[color=#%s]%s[/color]" % [c, text]
	if ev.has("_rid") and report_events.has(ev._rid):
		text += " [url=report:%d][color=#f2c75c]〔战报〕[/color][/url]" % int(ev._rid)
	return "[color=#5f6f69]%d日%02d时[/color] %s\n" % [int(ev.day), int(ev.hour) % 24, text]


func _render_log() -> void:
	var lines: Array[String] = []
	for i in range(log_lines.size() - 1, -1, -1):
		var line := _log_line(log_lines[i])
		if line != "":
			lines.append(line)
			if lines.size() >= LOG_KEEP:
				break
	lines.reverse()
	_log_shown = lines.size()
	log_text.text = "".join(lines)


func _on_meta(meta) -> void:
	var s := str(meta)
	var i := s.find(":")
	if i < 0:
		return
	var kind := s.substr(0, i)
	var id := s.substr(i + 1)
	match kind:
		"report":
			var rid := int(id)
			if report_events.has(rid):
				report_popup.open(report_events[rid], state)
		"goto":
			var v := id.split(",")
			map.focus(Vector2(float(v[0]), float(v[1])), max(map.zoom, map.close_zoom(3.0)))
		"hero":
			if state.heroes.has(id) and state.heroes[id].party != null and state.parties.has(state.heroes[id].party) \
					and map.party_known(str(state.heroes[id].party)):
				map.select("party", str(state.heroes[id].party))
				_focus_selection()
			else:
				map.select("hero", id)
		"settlement":
			map.select("settlement", id)
			_focus_selection()
		"kingdom":
			map.select("kingdom", id)
		_:
			map.select(kind, id)
