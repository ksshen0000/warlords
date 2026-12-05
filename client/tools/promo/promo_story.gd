extends Node
## Story demo footage of the campaign (for Godot's Movie Maker; see make_story.sh): runs the normal client
## against a server prepared by prep_story.py and plays a scene like a player would — a drawn mouse pointer
## glides to the real buttons and clicks them (the clicks are real input events), keys are pressed, the map
## camera is moved. --story=realm | start | town | ferry | fealty

var main: Control
var cursor: Control
var cur := Vector2(1400, 700)
var story := "start"
var _t := 0.0


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--story="):
			story = a.substr(8)
	main = load("res://main.tscn").instantiate()
	add_child(main)
	main.settings.edge_scroll = false        # the real mouse, wherever it rests, must not scroll the recording
	var layer := CanvasLayer.new()
	layer.layer = 100
	add_child(layer)
	cursor = Pointer.new()
	cursor.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(cursor)
	cursor.visible = story != "realm" and story != "ferry"
	_run.call_deferred()


func _process(dt: float) -> void:
	_t += dt
	cursor.position = cur
	if _t > 90.0:
		get_tree().quit()           # safety net


# ------------------------------------------------------------------ scenes
func _run() -> void:
	await _ready_map()
	match story:
		"realm":
			await _realm()
		"start":
			await _start()
		"town":
			await _town()
		"ferry":
			await _ferry()
		"fealty":
			await _fealty()
	get_tree().quit()


## The whole realm, then down the Yellow River and along the Yangtze to 建康 (time stands still).
func _realm() -> void:
	main.front.close()
	main.hold = true
	var m = main.map
	m.follow_id = ""
	var pts := [["王庭", 0.9], ["金城", 1.25], ["洛阳", 1.45], ["襄阳", 1.45], ["白帝城", 1.6], ["建康", 1.9]]
	m.fit()
	var z0: float = m.zoom
	var c0: Vector2 = m.world_size * 0.5
	await _secs(2.0)
	var from_c := c0
	var from_z := z0
	for p in pts:
		var to_c := _place(str(p[0]))
		var to_z: float = m.close_zoom(float(p[1]) / m.MAP_SCALE)
		var dur := 3.2
		var t := 0.0
		while t < dur:
			var k := _ease(t / dur)
			m.focus(from_c.lerp(to_c, k), exp(lerpf(log(from_z), log(to_z), k)))
			t += await _frame()
		from_c = to_c
		from_z = to_z
	await _secs(1.5)


## Title screen → new game → 江左 → 流民帅 → the camera flies to where you start.
func _start() -> void:
	main.front.show_title()
	await _secs(2.6)
	await _click_text(["新的游戏"])
	await _secs(2.2)
	await _click_text(["下一步"])
	await _wait_text(["江左"])
	await _secs(2.4)
	await _click_text(["江左"])
	await _wait_text(["流民帅"])
	await _secs(2.6)
	await _click_text(["流民帅"])
	cur = Vector2(-50, -50)
	# the realm, then down to where this story starts
	var m = main.map
	while bool(main.player.get("creating", true)):
		await _frame()
	await _frame()
	m.fit()
	var z0: float = m.zoom
	var c0: Vector2 = m.world_size * 0.5
	var t := 0.0
	while t < 5.5:
		var k := _ease(t / 4.5)
		m.focus(c0.lerp(m.party_world_pos("player"), k), exp(lerpf(log(z0), log(m.close_zoom(1.7 / m.MAP_SCALE)), k)))
		t += await _frame()


## 建康: the party screen (promote 乡勇), the lord's jobs (take 芒砀山), the quest log, the lair on the map.
func _town() -> void:
	main.map.focus(_place("建康"), main.map.close_zoom(2.2 / main.map.MAP_SCALE))
	await _secs(1.6)
	for _i in 3:                              # click again if the window didn't come up
		await _click_text(["部队 P"])
		await _wait_text(["江左乡勇"], 2.0)
		if _find(["江左乡勇"]) != null:
			break
	await _secs(1.0)
	await _click_text(["江左乡勇"])
	await _secs(1.2)
	await _click_text(["晋升", "人 为持盾甲士"], ["晋升 1 人"])
	await _secs(1.6)
	await _click_text(["完成"])
	await _secs(1.2)
	await _click_text(["打听差事"])
	await _wait_text(["芒砀山"])
	await _secs(2.8)
	await _click_text(["接下：剿灭匪巢"])
	await _secs(1.2)
	await _click_text(["差事 Q"])
	await _secs(3.4)
	await _click_text(["在地图上查看目标"])
	await _secs(3.5)


## Out of 建康 and north: to the ferry, wait for the boats, across the Yangtze.
func _ferry() -> void:
	var m = main.map
	main.front.close()
	m.focus(m.party_world_pos("player"), m.close_zoom(2.6 / m.MAP_SCALE))
	main.api.move({"kind": "place", "id": _place_id("芒砀山")})
	main.follow = true
	await _secs(1.2)
	var t := 0.0
	while t < 16.0:
		# the march to the ferry, the wait and the crossing at a normal pace; then on north, faster
		main.speed_idx = 1 if t < 11.0 else 2
		m.follow_id = "player"
		m.focus(m.party_world_pos("player"), m.close_zoom(lerpf(2.6, 2.0, _ease((t - 11.0) / 4.0)) / m.MAP_SCALE))
		main.hold = false
		if main.player.get("menu") != null:
			main.api.act("leave")         # passing a village on the way
		t += await _frame()


## Back in 建康: the job is in the quest log as done; then to 卫晞, and swear fealty.
func _fealty() -> void:
	main.map.focus(_place("建康"), main.map.close_zoom(2.2 / main.map.MAP_SCALE))
	await _secs(1.4)
	await _click_text(["差事 Q"])
	await _secs(2.8)
	await _click_text(["关闭"])
	await _secs(1.0)
	await _click_text(["拜见卫晞"])
	await _wait_text(["称臣"])
	await _secs(3.0)
	await _click_text(["称臣"])
	await _secs(4.0)


# ------------------------------------------------------------------ helpers
func _ready_map() -> void:
	while main.map_seed < 0 or not main.map.state.has("parties") or main.api.pending():
		await _frame()
	await _secs(0.6)


func _frame() -> float:
	await get_tree().process_frame
	return get_process_delta_time()


func _secs(s: float) -> void:
	var t := 0.0
	while t < s:
		t += await _frame()


func _ease(x: float) -> float:
	x = clampf(x, 0.0, 1.0)
	return x * x * (3.0 - 2.0 * x)


func _place(name: String) -> Vector2:
	var id := _place_id(name)
	return main.map.settlement_pos(id) if id != "" else main.map.world_size * 0.5


func _place_id(name: String) -> String:
	for sid in main.map.state.get("settlements", {}):
		if str(main.map.state.settlements[sid].name) == name:
			return sid
	return ""


## The first visible, enabled button whose text has all of `has` and none of `not_has`.
func _find(has: Array, not_has: Array = []) -> Button:
	var stack: Array = [get_tree().root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is Button and (n as Button).is_visible_in_tree() and not (n as Button).disabled:
			var txt := (n as Button).text
			for c in n.get_children():
				if c is Container:
					for l in c.find_children("*", "Label", true, false):
						txt += (l as Label).text
			var ok := true
			for h in has:
				ok = ok and txt.contains(h)
			for h in not_has:
				ok = ok and not txt.contains(h)
			if ok:
				return n
		for c in n.get_children():
			stack.push_back(c)
	return null


func _wait_text(has: Array, limit := 8.0) -> void:
	var t := 0.0
	while _find(has) == null and t < limit:
		t += await _frame()


## Glide the pointer to the button and click it (a real press and release at that spot).
func _click_text(has: Array, not_has: Array = []) -> void:
	await _wait_text(has)
	var b := _find(has, not_has)
	if b == null:
		push_warning("promo_story: no button %s" % [has])
		return
	var to := b.get_global_rect().get_center()
	var from := cur
	var dur := clampf(from.distance_to(to) / 1400.0, 0.35, 0.9)
	var t := 0.0
	while t < dur:
		var p := from.lerp(to, _ease(t / dur))
		var mm := InputEventMouseMotion.new()
		mm.position = p
		mm.global_position = p
		mm.relative = p - cur
		Input.parse_input_event(mm)
		cur = p
		t += await _frame()
	cur = to
	await _secs(0.18)
	for pressed in [true, false]:
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = pressed
		ev.position = to
		ev.global_position = to
		Input.parse_input_event(ev)
		cursor.pressed = pressed
		await _secs(0.08)


class Pointer extends Control:
	var pressed := false

	func _draw() -> void:
		var s := 1.5
		var pts := PackedVector2Array([Vector2(0, 0), Vector2(0, 17), Vector2(4.5, 13), Vector2(7.5, 20),
			Vector2(10, 19), Vector2(7, 12), Vector2(12.5, 12)])
		for i in pts.size():
			pts[i] *= s
		var ring := pts.duplicate()
		ring.append(pts[0])
		draw_colored_polygon(pts, Color(0.95, 0.92, 0.85) if not pressed else Color("f2c75c"))
		draw_polyline(ring, Color(0.05, 0.05, 0.05), 2.0, true)

	func _process(_dt: float) -> void:
		queue_redraw()
