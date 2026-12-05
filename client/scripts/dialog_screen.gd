extends "res://scripts/gear_screen.gd"
## The conversation screen, after Warband's: the person you speak to stands on the left (a live 3D model in
## his kingdom's colours, turning gently), his name and standing under him; on the right what has been said,
## his last words large; under it the things you can say, one per line (click, or press 1–9); with an LLM
## running, a line to type anything. Used for lords ("talk" menus) and companions ("companion" menus).
## Borrows the stage and the model helpers of the equipment screen.

signal say(hero: String, text: String)

var m: Dictionary = {}
var _name: Label
var _role: Label
var _rel: Label
var _persona: Label
var _log: RichTextLabel
var _last: RichTextLabel
var _opts: VBoxContainer
var _input_row: HBoxContainer
var _input: LineEdit
var _wait: Label
var _sig := ""
var _spin := 0.0
var _left: VBoxContainer
var _head: Label


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0.04, 0.05, 0.06, 1.0)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(dim)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 36)
	add_child(margin)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 28)
	margin.add_child(row)

	# left: the person
	var left := VBoxContainer.new()
	_left = left
	left.custom_minimum_size = Vector2(440, 0)
	left.add_theme_constant_override("separation", 6)
	row.add_child(left)
	var frame := PanelContainer.new()
	var fsb := StyleBoxFlat.new()
	fsb.bg_color = Color("141b1f")
	fsb.border_color = EDGE
	fsb.set_border_width_all(2)
	fsb.set_corner_radius_all(4)
	frame.add_theme_stylebox_override("panel", fsb)
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(frame)
	var svc := SubViewportContainer.new()
	svc.stretch = true
	svc.custom_minimum_size = Vector2(420, 520)
	svc.gui_input.connect(_on_model_input)
	frame.add_child(svc)
	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.msaa_3d = Viewport.MSAA_4X
	svc.add_child(_vp)
	_build_stage()
	_name = _label("", 30, GOLD)
	left.add_child(_name)
	_role = _label("", 17, CREAM)
	left.add_child(_role)
	_rel = _label("", 15, MUTED)
	left.add_child(_rel)
	_persona = _label("", 14, MUTED)
	_persona.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_persona.custom_minimum_size = Vector2(420, 0)
	left.add_child(_persona)

	# right: what is said, then your lines
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 12)
	row.add_child(right)
	_head = _label("", 30, GOLD)                 # an event with nobody speaking: its title heads the page
	right.add_child(_head)
	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_following = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.add_theme_color_override("default_color", Color(CREAM, 0.72))
	_log.add_theme_font_size_override("normal_font_size", 16)
	right.add_child(_log)
	_last = RichTextLabel.new()
	_last.bbcode_enabled = true
	_last.fit_content = true
	_last.scroll_active = false
	_last.add_theme_color_override("default_color", CREAM)
	_last.add_theme_font_size_override("normal_font_size", 22)
	right.add_child(_last)
	var rule := ColorRect.new()
	rule.color = Color(EDGE, 0.8)
	rule.custom_minimum_size = Vector2(0, 2)
	right.add_child(rule)
	_opts = VBoxContainer.new()
	_opts.add_theme_constant_override("separation", 2)
	right.add_child(_opts)
	_input_row = HBoxContainer.new()
	_input_row.add_theme_constant_override("separation", 8)
	right.add_child(_input_row)
	_input = LineEdit.new()
	_input.placeholder_text = "也可以随意说话（回车发送）"
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.add_theme_font_size_override("font_size", 17)
	_input.text_submitted.connect(func(_t): _send())
	_input_row.add_child(_input)
	var send := Button.new()
	send.text = "  说  "
	send.focus_mode = Control.FOCUS_NONE
	send.pressed.connect(_send)
	_input_row.add_child(send)
	_wait = _label("对方在思量……", 15, MUTED)
	_wait.visible = false
	right.add_child(_wait)
	_rules = BattleRules.new()
	_rules.load_all()


func show_menu(menu: Dictionary) -> void:
	if not is_node_ready():
		await ready
	m = menu
	visible = true
	var pt: Dictionary = m.get("portrait", {})
	_name.text = str(pt.get("name", m.get("title", "")))
	_role.text = str(pt.get("role", ""))
	_rel.text = ("对你的好感 %+d" % int(pt.rel)) if pt.get("rel") != null else ""
	_persona.text = str(pt.get("persona", ""))
	_left.visible = not pt.is_empty()
	_head.visible = pt.is_empty()
	_head.text = str(m.get("title", ""))
	if not pt.is_empty():
		_person(pt)
	_fill_talk()
	_fill_options()


func set_waiting(on: bool) -> void:
	_wait.visible = on
	_input.editable = not on


func _fill_talk() -> void:
	var who := _name.text
	var chat: Array = m.get("chat", [])
	var past := ""
	var last := ""
	if chat.is_empty():
		# a companion's story / a lord before anything is said: the menu text is what he tells you
		last = _esc(str(m.get("text", ""))).replace("\n", "\n")
	else:
		for i in chat.size():
			var line: Array = chat[i]
			var mine := str(line[0]) == "player"
			var t := ("[color=#8fc6ff]你：[/color]%s" if mine else "[color=#f2c75c]" + _esc(who) + "：[/color]%s") % _esc(str(line[1]))
			if i == chat.size() - 1 and not mine:
				last = "「%s」" % _esc(str(line[1]))
			else:
				past += t + "\n"
		if last == "":
			last = "[color=#8c9a94]……[/color]"
	# the scene first (where, who, how he stands with you), faint; then what has been said
	var head := ""
	if not chat.is_empty():
		head = "[color=#8c9a94]%s[/color]\n\n" % _esc(str(m.get("text", "")))
	_log.text = head + past
	_last.text = last


func _fill_options() -> void:
	for c in _opts.get_children():
		c.queue_free()
	var n := 0
	for o in m.get("options", []):
		n += 1
		var b := Button.new()
		b.flat = true
		b.focus_mode = Control.FOCUS_NONE
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.text = "%d. %s" % [n, str(o.label)]
		b.add_theme_font_size_override("font_size", 18)
		b.add_theme_color_override("font_color", CREAM)
		b.add_theme_color_override("font_hover_color", GOLD)
		b.add_theme_color_override("font_disabled_color", Color(MUTED, 0.6))
		b.disabled = not bool(o.get("enabled", true))
		if str(o.get("hint", "")) != "":
			b.tooltip_text = str(o.hint)
			if b.disabled:
				b.text += "　（%s）" % str(o.hint)
		var data := {}
		for k in o:
			if not (k in ["id", "label", "enabled", "hint"]):
				data[k] = o[k]
		var id := str(o.id)
		b.pressed.connect(func(): request.emit(id, data))
		_opts.add_child(b)
	var free: bool = m.get("free_text", false) and str(m.get("type", "")) == "talk"
	_input_row.visible = free
	if free and not _wait.visible:
		_input.grab_focus.call_deferred()


func _send() -> void:
	var t := _input.text.strip_edges()
	if t == "" or str(m.get("type", "")) != "talk":
		return
	_input.text = ""
	set_waiting(true)
	say.emit(str(m.hero), t)


func _unhandled_key_input(e: InputEvent) -> void:
	# 1–9 pick a line, as in Warband's dialogue
	if not visible or not (e is InputEventKey) or not e.pressed or e.echo or _input.has_focus():
		return
	var k := (e as InputEventKey).keycode
	if k >= KEY_1 and k <= KEY_9:
		var i := k - KEY_1
		if i < _opts.get_child_count():
			var b := _opts.get_child(i) as Button
			if not b.disabled:
				b.pressed.emit()
				get_viewport().set_input_as_handled()


## The person standing there: his troop's figure and gear, in his colours, on foot, framed from the knees up.
func _person(pt: Dictionary) -> void:
	var sig := JSON.stringify(pt.get("troop", "")) + str(pt.get("color", "")) + JSON.stringify(pt.get("loadout", {}))
	if sig == _sig:
		return
	_sig = sig
	if _agent:
		_agent.queue_free()
		_agent = null
	var tid := str(pt.get("troop", "zhou_t1"))
	var a := Agent.new()
	a.rules = _rules
	a.troop = _rules.troops.get(tid, {"id": tid, "name": tid, "culture": "", "tier": 3, "cls": "inf"}).duplicate()
	a.color = Color(str(pt.get("color", "#7a6a52")))
	var lo = pt.get("loadout")
	var l := _rules.loadout(tid, lo if lo is Dictionary else {})
	a.armor = int(l.armor)
	a.head_armor = int(l.head_armor)
	a.look = l.get("look", {})
	a.melee = l.melee
	a.ranged = {}
	a.shield = l.shield
	a.horse_kind = ""
	a.mounted = false
	a.using_ranged = false
	a.melee_idx = 0
	a.rng_seed = hash(str(pt.get("name", ""))) & 0xffff
	_model_root.add_child(a)
	a.rig = AgentRig.new()
	a.add_child(a.rig)
	a.rig.build(a)
	_agent = a
	_yaw = PI + 0.6                          # weapon side to the camera: the shield would hide him
	var cam := _vp.get_child(0) as Camera3D
	cam.fov = 30
	cam.look_at_from_position(Vector3(0, 1.4, 5.6), Vector3(0, 1.0, 0))


func _process(dt: float) -> void:
	if not visible or _agent == null:
		return
	if not _drag_yaw:
		_spin += dt
		_yaw = PI + 0.6 + sin(_spin * 0.4) * 0.15           # he shifts a little as he talks
	_agent.rotation.y = _yaw
	_agent.rig.show_pose(_agent, _agent.pose(), 0.0, 0.0, dt)


func _esc(s: String) -> String:
	return s.replace("[", "[lb]")
