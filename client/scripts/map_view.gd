extends Control
## 3D campaign viewport and screen-space labels, selection and tooltips.
## Right drag pans, middle drag orbits, wheel zooms toward the cursor.

signal selection_changed(kind: String, id: String)
signal map_clicked(world_pos: Vector2, kind: String, id: String, shift: bool)

const World := preload("res://scripts/campaign_world.gd")
const CREAM := Color("efe6d2")
const MUTED := Color("aab4ae")
const GOLD := Color("f2c75c")
const RED := Color("e5534b")
const OUTLINE := Color(0.05, 0.06, 0.07, 0.9)
const BANDIT_COL := Color("3b2626")
const HUNTER_COL := Color("d9b44a")
const MERC_COL := Color("9b6bd6")
const SIEGE_DAYS_NOTE := "攻城器械"
const KIND_NAMES := {"town": "城", "castle": "关塞", "village": "村落", "hideout": "匪巢"}

var font: Font
var state: Dictionary = {}
var world_size := Vector2(1200, 800)
var rivers: Array = []
var roads: Array = []
var fords: Array = []        # ferry crossings over the great river
var terrain_rect: TextureRect
var world: World
var _center := Vector2.ZERO
var _yaw := 0.0
var _pitch_offset := 0.0
var _orbit := false
var zoom := 1.0
const MAX_ZOOM := 16.0       # closest zoom, in close_zoom() units
## Screen mapping only (game distances unchanged): how big the land is drawn next to the icons. At every
## "close" zoom (following your party, F, the default views) the terrain is MAP_SCALE times larger while
## settlements and parties keep their pixel size — more room around them. The whole-map view is unaffected.
const MAP_SCALE := 2.0
var fit_zoom := 1.0
var sel_kind := ""
var sel_id := ""
var hover_kind := ""
var hover_id := ""
var effects: Array = []
var speeches := {}
var status_text := ""
var hint := ""
var show_territory := true
var _follow_last := Vector2.INF
var _follow_party := ""
var follow_id := ""          # party the camera keeps centred (the player while travelling)
var player_id := "player"

var _prev := {}
var _cur := {}
var _anim := 1.0
var _anim_dur := 0.3
var _pending_target := Vector2.INF
var _marker_age := 1.0
var _march := []
var march_phase := 0.0
var _march_pos := Vector2.ZERO
var _march_moving := false
var _time := 0.0
var _drag := false
var _hits: Array = []
var _mouse := Vector2.ZERO
var settings: Node = null   # settings.gd: edge scrolling
var covered := false        # a full-screen window is over the map (main.gd): don't scroll it behind the player's back
var time_flowing := false   # set by main: legs/hooves animate only while game time passes
var _facing := {}           # Last travelled heading in the XZ plane.
var _show_names := false    # hold Alt: show every party's name (Bannerlord)
var _has_map := false
var _parked := {}           # party id -> settlement id: inside the walls / camped at the gate (hidden, listed on hover)
var _at := {}               # settlement id -> [party ids]
var vision := 0.0            # player's sight radius in world units (0 = see everything)
var my_kingdom = null        # player's kingdom id: its settlements are always known
var my_fiefs: Array = []
var boat_route: Array = []        # afloat: the rest of the way down the river ([[x, y]…], from the player)
var known_hideouts: Array = []   # hideouts your scouts have found (others are not drawn)
var _last_seen := {}             # party id -> {"pos": Vector2, "day": int}: where you last saw it
var pin_hover := ""          # "settlement:id" — screenshot/test aid: keeps that tooltip open
const PARK_R := 5.0         # world units: a stationary party this close to a settlement counts as being there
var _fitted := false


func _ready() -> void:
	font = ThemeDB.fallback_font
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	focus_mode = Control.FOCUS_CLICK
	terrain_rect = TextureRect.new()
	terrain_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	terrain_rect.stretch_mode = TextureRect.STRETCH_SCALE
	terrain_rect.show_behind_parent = true
	add_child(terrain_rect)
	terrain_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	terrain_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	resized.connect(_on_resized)


# ------------------------------------------------------------- data
func set_map(m: Dictionary) -> void:
	world_size = Vector2(float(m.width), float(m.height))
	var g: Array = m.grid
	var gw := int(g[0])
	var gh := int(g[1])
	var himg := Image.create_from_data(gw, gh, false, Image.FORMAT_R8, Marshalls.base64_to_raw(m.heights))
	var bimg := Image.create_from_data(gw, gh, false, Image.FORMAT_R8, Marshalls.base64_to_raw(m.biomes))
	if world:
		world.queue_free()
	rivers = m.rivers
	fords = m.get("fords", [])
	roads = m.roads
	_paint_rivers()
	world = World.new()
	add_child(world)
	world.build(world_size, himg, bimg, _river_vp.get_texture(), rivers, roads)
	terrain_rect.texture = world.get_texture()
	_has_map = true
	fit()


func preview_move(target: Vector2) -> void:
	_pending_target = target
	# Stop the old segment immediately while the new ground path is in flight.
	_march_moving = false
	_marker_age = 0.0
	queue_redraw()


func clear_preview() -> void:
	_pending_target = Vector2.INF


func march_order(target: Dictionary) -> Dictionary:
	if not _march.is_empty():
		target["march_phase"] = march_phase
		target["march_hour"] = state.hour
	return target


func confirm_move(party: Dictionary, plan: Array) -> void:
	state.parties[player_id] = party
	var pos := Vector2(party.pos[0], party.pos[1])
	_cur[player_id] = pos
	_prev[player_id] = pos
	set_march(plan)


func set_march(plan: Array) -> void:
	_march = plan
	_march_moving = false
	march_phase = 0.0
	if not plan.is_empty():
		var start: Array = plan[0]
		march_phase = start[0]
		_march_pos = Vector2(start[1], start[2])


func has_march() -> bool:
	return not _march.is_empty()


func advance_march(hours: float) -> void:
	_march_moving = false
	if _march.is_empty() or _pending_target != Vector2.INF:
		return
	march_phase = minf(1.0, march_phase + hours)
	for i in range(1, _march.size()):
		var a: Array = _march[i-1]
		var b: Array = _march[i]
		if b[0] < march_phase or b[0] <= a[0]:
			continue
		var start := Vector2(a[1], a[2])
		var segment := Vector2(b[1], b[2]) - start
		var next := start + segment * inverse_lerp(a[0], b[0], march_phase)
		_march_moving = next.distance_squared_to(_march_pos) > 0.00000001
		if _march_moving:
			_facing[player_id] = -segment.angle()
		_march_pos = next
		return


func set_state(s: Dictionary, duration: float) -> void:
	var shown := {}
	for id in _cur:
		shown[id] = party_world_pos(id)
	state = s
	if _river_vp and _painter.farms.is_empty():
		_paint_farms()
	_cur.clear()
	for id in s.parties:
		var p: Dictionary = s.parties[id]
		_cur[id] = Vector2(p.pos[0], p.pos[1])
	_prev = {}
	for id in _cur:
		_prev[id] = shown.get(id, _cur[id])
		var motion: Vector2 = _cur[id] - _prev[id]
		if motion.length() > 0.05:
			_facing[id] = -motion.angle()
	_anim = 0.0
	_anim_dur = max(0.05, duration)
	_update_parked()
	for id in _cur:
		if party_known(id):
			_last_seen[id] = {"pos": _cur[id], "day": int(s.get("day", 0))}
	for id in _last_seen.keys():
		if not s.parties.has(id):
			_last_seen.erase(id)


## Like Warband: a party that is in a town (or standing still at its gate, or resting at a
## village / hideout) is not drawn on the map; hovering the settlement lists it instead.
## The player's own party always stays visible.
func _update_parked() -> void:
	_parked.clear()
	_at.clear()
	# Bucket gate locations so each stationary party checks only nearby sites.
	var gates := {}
	for id in state.settlements:
		var bucket := Vector2i((settlement_pos(id) / PARK_R).floor())
		if not gates.has(bucket):
			gates[bucket] = []
		gates[bucket].append(id)
	for pid in state.parties:
		var p: Dictionary = state.parties[pid]
		if pid == player_id or p.kind == "player":
			continue
		var sid = p.inside
		if sid != null and not state.settlements.has(sid):
			_parked[pid] = ""            # captive / limbo: hidden, but not listed anywhere
			continue
		if sid == null:
			if p.mode in ["siege", "raid", "chase", "flee"]:
				continue
			if (_prev.get(pid, _cur[pid]) as Vector2).distance_to(_cur[pid]) > 0.05:
				continue
			var best := PARK_R
			var cell := Vector2i((_cur[pid] / PARK_R).floor())
			var nearby := []
			for y in range(-1, 2):
				for x in range(-1, 2):
					nearby.append_array(gates.get(cell + Vector2i(x,y), []))
			for s_id in nearby:
				var st: Dictionary = state.settlements[s_id]
				if st.kind == "hideout" and not st.active:
					continue
				# camping at the gate only counts for the owner's own people (a foreign army
				# loitering outside the walls stays on the map); bandits rest at their hideouts
				if st.kind == "hideout":
					if p.kind != "bandit":
						continue
				elif p.faction == null or p.faction != st.faction:
					continue
				var d: float = (_cur[pid] as Vector2).distance_to(Vector2(st.pos[0], st.pos[1]))
				if d < best:
					best = d
					sid = s_id
		if sid == null:
			continue
		_parked[pid] = sid
		if not _at.has(sid):
			_at[sid] = []
		_at[sid].append(pid)


func party_world_pos(id: String) -> Vector2:
	if id == player_id and has_march():
		return _march_pos
	var cur: Vector2 = _cur.get(id, Vector2.ZERO)
	var prev: Vector2 = _prev.get(id, cur)
	if prev.distance_to(cur) > 80.0:
		return cur
	return prev.lerp(cur, _anim)


## Fog of war (like Warband's Spotting): other parties are drawn only inside this radius.
func sees(world_pos: Vector2) -> bool:
	if vision <= 0.0 or not _cur.has(player_id):
		return true
	return party_world_pos(player_id).distance_to(world_pos) <= vision


## What your scouts can tell about a party right now: it is in sight (or inside a settlement you
## can see into), it is your own realm's (their reports reach you), or it is your own party.
func party_known(pid: String) -> bool:
	if vision <= 0.0 or pid == player_id or not state.parties.has(pid):
		return true
	var p: Dictionary = state.parties[pid]
	if my_kingdom != null and p.faction == my_kingdom:
		return true
	# where a ruler holds court is public knowledge (you have to be able to find a king to swear to him)
	if p.get("hero") != null and state.kingdoms.has(p.faction) and state.kingdoms[p.faction].ruler == p.hero:
		return true
	if _parked.has(pid):
		return _parked[pid] != "" and knows_settlement(_parked[pid])
	return sees(_cur.get(pid, Vector2.ZERO))


## "Last seen near X on day N" for a party that is out of sight (or "" if never seen).
func last_seen_text(pid: String) -> String:
	if not _last_seen.has(pid):
		return ""
	var ls: Dictionary = _last_seen[pid]
	var best := ""
	var bd := 1e9
	for sid in state.settlements:
		var st: Dictionary = state.settlements[sid]
		if st.kind == "hideout":
			continue
		var d: float = (ls.pos as Vector2).distance_to(Vector2(st.pos[0], st.pos[1]))
		if d < bd:
			bd = d
			best = str(st.name)
	return "最后见于第 %d 天，%s附近" % [int(ls.day), best]


## Settlements are always on the map, but their defences and who is inside are only known
## within sight — or for the player's own kingdom / fiefs.
func knows_settlement(sid: String) -> bool:
	if not state.has("settlements") or not state.settlements.has(sid):
		return false
	var st: Dictionary = state.settlements[sid]
	if my_fiefs.has(sid) or (my_kingdom != null and st.faction == my_kingdom):
		return true
	return sees(settlement_pos(sid))


func settlement_pos(id: String) -> Vector2:
	if not state.has("settlements") or not state.settlements.has(id):
		return Vector2.ZERO
	var p: Array = state.settlements[id].pos
	return Vector2(p[0], p[1])


func faction_color(fid) -> Color:
	if fid == null or not state.has("kingdoms") or not state.kingdoms.has(fid):
		return MUTED
	return Color(state.kingdoms[fid].color)


func add_effect(kind: String, world_pos: Vector2, color: Color, dur: float = 1.8) -> void:
	# a skirmish beyond sight goes unnoticed; a city changing hands is news everyone hears
	if not kind in ["conquest", "rebellion", "siege"] and not sees(world_pos):
		return
	effects.append({"kind": kind, "pos": world_pos, "color": color, "t": 0.0, "dur": dur})


func say(hero_id: String, text: String) -> void:
	speeches[hero_id] = {"text": text, "t": 0.0}


func select(kind: String, id: String) -> void:
	sel_kind = kind
	sel_id = id
	selection_changed.emit(kind, id)


func animating() -> bool:
	return _anim < 1.0


# ----------------------------------------------------------- camera
func _on_resized() -> void:
	if not _has_map or size.x <= 0 or size.y <= 0:
		return
	var rel := zoom / fit_zoom if _fitted else 1.0
	var center := _center
	fit_zoom = min(size.x / world_size.x, size.y / world_size.y)
	if not _fitted:
		fit()
	else:
		focus(center, fit_zoom * rel)


func fit() -> void:
	if size.x <= 0 or size.y <= 0:
		return
	fit_zoom = min(size.x / world_size.x, size.y / world_size.y)
	zoom = fit_zoom
	follow_id = ""
	_yaw = 0.0
	_pitch_offset = 0.0
	_fitted = true
	focus(world_size * 0.5)


func focus(world_pos: Vector2, z: float = -1.0) -> void:
	if z > 0:
		zoom = clampf(z, fit_zoom * 0.9, close_zoom(MAX_ZOOM))
	_center = world_pos.clamp(Vector2.ZERO, world_size)
	_sync_camera()


func _sync_camera() -> void:
	if not world or size.x < 1 or size.y < 1:
		return
	if world.size != Vector2i(size):
		world.size = Vector2i(size)
	var close := smoothstep(1.0, 6.0, zoom / fit_zoom)
	var pitch := deg_to_rad(clampf(89.95 - 39.0 * close + _pitch_offset, 31.0, 89.95))
	var cam := world.camera
	cam.fov = lerpf(26.0, 43.0, close)
	var distance := size.y / (2.0 * zoom * tan(deg_to_rad(cam.fov) * 0.5))
	var basis := Basis(Vector3.UP, _yaw + 0.30 * close) * Basis(Vector3.RIGHT, -pitch)
	cam.transform = Transform3D(basis, world.point(_center) + basis.z * distance)
	world.sun.directional_shadow_max_distance = distance * 2.1
	world.sun.shadow_enabled = zoom > fit_zoom * 2.0


func to_screen(w: Vector2) -> Vector2:
	var point := world.point(w)
	if world.camera.is_position_behind(point):
		return Vector2(-10000,-10000)
	return world.camera.unproject_position(point)


func to_world(p: Vector2) -> Vector2:
	return world.pick(p)


func _pan(pixels: Vector2) -> void:
	var basis := world.camera.basis
	var east := Vector2(basis.x.x, basis.x.z)
	var south := Vector2(basis.z.x, basis.z.z).normalized()
	focus(_center - (east * pixels.x + south * pixels.y / basis.y.y) / zoom)


func _anchor(point: Vector2, pixel: Vector2) -> void:
	# Solve for the pivot elevation along the cursor ray. Fixed-point
	# iteration can oscillate when the ray meets a steep mountainside.
	var cam := world.camera
	var goal := world.point(point)
	var ray := cam.project_ray_normal(pixel)
	var arm := cam.position - world.point(_center)
	var lo := 0.0
	var hi := World.MAX_HEIGHT
	var pivot := _center
	for i in 23:
		var h := (lo + hi) * 0.5
		var target := goal - arm - ray * ((goal.y - arm.y - h) / ray.y)
		pivot = Vector2(target.x, target.z).clamp(Vector2.ZERO, world_size)
		if world.height(pivot) > h:
			lo = h
		else:
			hi = h
	focus(pivot)


func _scale() -> float:
	return clamp(sqrt(zoom / max(close_zoom(1.0), 0.001)), 0.7, 2.4)


## Zoom levels are tuned for a 1200-unit-wide world; a bigger world (more km on the same screen)
## needs proportionally more zoom to show the same detail.
func close_zoom(k: float) -> float:
	return fit_zoom * k * maxf(1.0, world_size.x / 1200.0) * MAP_SCALE


# ----------------------------------------------------------- input
func _gui_input(event: InputEvent) -> void:
	if not _has_map:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and (mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN):
			var before := to_world(mb.position)
			var f := 1.15 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.15
			zoom = clamp(zoom * f, fit_zoom * 0.9, close_zoom(MAX_ZOOM))
			_sync_camera()
			_anchor(before, mb.position)
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_drag = mb.pressed
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_orbit = mb.pressed
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			grab_focus()
			var h := _hit(mb.position)
			var target := to_world(mb.position)
			if mb.double_click and h[0] != "":
				target = settlement_pos(h[1]) if h[0] == "settlement" else party_world_pos(h[1])
				focus(target, max(zoom, close_zoom(3.0)))
			map_clicked.emit(target, h[0], h[1], mb.shift_pressed)
			accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		_mouse = mm.position
		if _orbit:
			_yaw -= mm.relative.x * 0.007
			_pitch_offset = clampf(_pitch_offset + mm.relative.y * 0.22, -56.0, 42.0)
			_sync_camera()
		elif _drag:
			_pan(mm.relative)
			follow_id = ""
		var h := _hit(mm.position)
		hover_kind = h[0]
		hover_id = h[1]
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if h[0] != "" else Control.CURSOR_ARROW


func _hit(p: Vector2) -> Array:
	for i in range(_hits.size() - 1, -1, -1):
		var r: Rect2 = _hits[i].rect
		if r.has_point(p):
			return [_hits[i].kind, _hits[i].id]
	return ["", ""]


func _process(delta: float) -> void:
	_time += delta
	_marker_age += delta
	if _anim < 1.0:
		_anim = min(1.0, _anim + delta / _anim_dur)
	for e in effects:
		e.t += delta
	effects = effects.filter(func(e): return e.t < e.dur)
	for id in speeches.keys():
		speeches[id].t += delta
		if speeches[id].t > 6.0:
			speeches.erase(id)
	var focus_owner := get_viewport().gui_get_focus_owner()
	var typing := focus_owner is LineEdit or focus_owner is SpinBox or focus_owner is TextEdit
	_show_names = Input.is_key_pressed(KEY_ALT) and not typing
	if _has_map and not typing and not covered:
		var pan := Vector2.ZERO
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			pan.x += 1
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			pan.x -= 1
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			pan.y += 1
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			pan.y -= 1
		if settings != null and not _drag and not _orbit:
			pan += settings.edge_pan()
		if pan != Vector2.ZERO:
			_pan(pan * 600.0 * delta)
			follow_id = ""
	if _has_map and follow_id != "" and _cur.has(follow_id):
		# Follow the displacement exactly. Ease only the initial camera offset,
		# otherwise a reversal leaves the camera coasting in the old direction.
		var at := party_world_pos(follow_id)
		var offset := _center - (_follow_last if _follow_party == follow_id else at)
		focus(at + offset * exp(-delta * 5.0))
		_follow_last = at
		_follow_party = follow_id
	else:
		_follow_party = ""
	queue_redraw()


# ------------------------------------------------------------ draw
func _text(pos: Vector2, text: String, fsize: int, color: Color, center := true) -> void:
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
	var p := pos - Vector2(w * 0.5, 0) if center else pos
	draw_string_outline(font, p, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, 4, OUTLINE)
	draw_string(font, p, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, color)


func _draw() -> void:
	_hits.clear()
	if not _has_map:
		draw_rect(Rect2(Vector2.ZERO, size), Color("10171b"))
		_text(size * 0.5, status_text if status_text != "" else "正在加载地图…", 20, CREAM)
		return
	if state.is_empty():
		return
	var s := _scale()
	if show_territory:
		_draw_territory()
	_draw_fords()
	_draw_fog()
	_draw_route()
	for sid in state.settlements:
		_draw_settlement(sid, s)
	# Keep hit tests and labels ordered by depth as the camera rotates.
	var order: Array = state.parties.keys()
	var back := Vector2(world.camera.basis.z.x, world.camera.basis.z.z)
	order.sort_custom(func(x, y): return back.dot(_cur[x]) < back.dot(_cur[y]))
	for pid in order:
		_draw_party(pid, s)
	world.finish_frame()
	_draw_effects()
	_draw_speeches()
	if pin_hover != "":
		var hp := pin_hover.split(":")
		hover_kind = hp[0]
		hover_id = hp[1]
		_mouse = to_screen(settlement_pos(hp[1]))
	_draw_tooltip()
	if hint != "":
		_text(Vector2(12, size.y - 12), hint, 12, MUTED, false)
	if status_text != "":
		_text(Vector2(size.x * 0.5, 28), status_text, 16, GOLD)


func _draw_fog() -> void:
	var p := party_world_pos(player_id) if _cur.has(player_id) else Vector2.ZERO
	world.land.set_shader_parameter("sight", Vector3(p.x, p.y, vision if _cur.has(player_id) else 0.0))


func _draw_fords() -> void:
	var s := _scale()
	for f in fords:
		var p := to_screen(Vector2(f[0], f[1]))
		if not Rect2(Vector2(-30, -30), size + Vector2(60, 60)).has_point(p):
			continue
		var k := s * 1.1
		var bridge: bool = f.size() > 3 and str(f[3]) == "bridge"
		world.place("ford:" + str(f), "bridge" if bridge else "boat", Vector2(f[0],f[1]), CREAM, 1.0)
		if zoom < fit_zoom * 2.5:
			draw_circle(p, 2.8, CREAM)
		if zoom > close_zoom(1.5):
			var nm: String = str(f[2]) if f.size() > 2 and str(f[2]) != "" else ("浮桥" if bridge else "渡口")
			_text(p + Vector2(0, 15) * k, nm, int(11 * s), Color("cfe3f0"))


func _draw_territory() -> void:
	for st in state.settlements.values():
		if st.kind not in ["town", "castle"]:
			continue
		var center := Vector2(st.pos[0], st.pos[1])
		if _center.distance_to(center) > 70.0 + size.length() * 1.8 / zoom:
			continue
		var ring := PackedVector2Array()
		for i in 65:
			ring.append(to_screen(center + Vector2.from_angle(TAU * i / 64) * 70.0))
		if not ring.has(Vector2(-10000,-10000)):
			draw_polyline(ring, Color(faction_color(st.faction), 0.30), 1.6, true)


## One terrain mask. Red stores water, green roads, blue farmland.
const RIVER_PX := 2.0                 # mask pixels per world unit
var _river_vp: SubViewport
var _painter: RiverPainter


func _paint_farms() -> void:
	for st in state.get("settlements", {}).values():
		if st.kind == "village":
			_painter.farms.append(Vector2(st.pos[0], st.pos[1]))
	_painter.queue_redraw()
	_river_vp.render_target_update_mode = SubViewport.UPDATE_ONCE


func _paint_rivers() -> void:
	if _river_vp:
		_river_vp.queue_free()
	_river_vp = SubViewport.new()
	_river_vp.size = Vector2i(int(world_size.x * RIVER_PX), int(world_size.y * RIVER_PX))
	_river_vp.transparent_bg = true
	_river_vp.disable_3d = true
	_river_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	_painter = RiverPainter.new()
	_painter.rivers = rivers
	_painter.roads = roads
	_painter.k = RIVER_PX
	_river_vp.add_child(_painter)
	add_child(_river_vp)
	_paint_farms()


class RiverPainter extends Node2D:
	var farms := PackedVector2Array()
	var roads: Array = []
	var rivers: Array = []
	var k := 2.0

	func _draw() -> void:
		# Blue channel limits patchwork fields to the farmland around villages.
		for farm in farms:
			for j in 12:
				draw_circle(farm * k, (27.0 - j*1.6)*k, Color(0,0,1,0.14))
		for road in roads:
			var line := PackedVector2Array()
			for pt in road.points:
				line.append(Vector2(pt[0], pt[1]) * k)
			if line.size() >= 2:
				draw_polyline(line, Color.GREEN, (1.45 if road.kind == "road" else 0.82) * k, true)
		for r in rivers:
			var pts: Array = r.points
			var ws: Array = r.get("w", [])
			if pts.size() < 2 or ws.size() != pts.size():
				continue
			var prev_l := Vector2.ZERO
			var prev_r := Vector2.ZERO
			for i in pts.size():
				var p := Vector2(pts[i][0], pts[i][1]) * k
				var a := Vector2(pts[maxi(0, i - 1)][0], pts[maxi(0, i - 1)][1]) * k
				var b := Vector2(pts[mini(pts.size() - 1, i + 1)][0], pts[mini(pts.size() - 1, i + 1)][1]) * k
				var n := (b - a).normalized().orthogonal()
				var h := float(ws[i]) * 0.5 * k
				var l := p + n * h
				var rr := p - n * h
				if i > 0:
					draw_colored_polygon(PackedVector2Array([prev_l, l, rr, prev_r]), Color.RED)
				draw_circle(p, h, Color.RED)          # round joins: no notches where the line bends
				prev_l = l
				prev_r = rr


func _draw_route() -> void:
	if boat_route.size() >= 2:
		# the way by water: a dotted line along the river to the landing, an anchor at the end
		var pts := PackedVector2Array()
		pts.append(to_screen(party_world_pos(player_id)))
		for i in range(1, boat_route.size()):
			pts.append(to_screen(Vector2(boat_route[i][0], boat_route[i][1])))
		var col := Color(0.62, 0.86, 1.0, 0.95)
		for i in range(pts.size() - 1):
			if i % 2 == 0:
				draw_line(pts[i], pts[i + 1], col, 2.5, true)
		var e := pts[pts.size() - 1]
		draw_arc(e, 7, 0, TAU, 20, col, 2.0, true)
		draw_line(e + Vector2(0, -5), e + Vector2(0, 5), col, 2.0, true)
		draw_arc(e + Vector2(0, 1), 4, 0.2, PI - 0.2, 8, col, 2.0, true)
	if state.parties.has(player_id):
		var pp: Dictionary = state.parties[player_id]
		var target := _pending_target
		if target == Vector2.INF and pp.target_pos != null and pp.inside == null:
			target = Vector2(pp.target_pos[0], pp.target_pos[1])
		if target != Vector2.INF:
			_draw_destination(party_world_pos(player_id), target, GOLD, true)
	if sel_kind != "party" or not state.parties.has(sel_id) or sel_id == player_id:
		return
	var p: Dictionary = state.parties[sel_id]
	if p.target_pos == null or p.inside != null:
		return
	_draw_destination(party_world_pos(sel_id), Vector2(p.target_pos[0], p.target_pos[1]), RED if p.mode == "flee" else GOLD, false)


func _draw_destination(origin: Vector2, target: Vector2, color: Color, mine: bool) -> void:
	var a := to_screen(origin)
	var b := to_screen(target)
	# Near the horizon a distant endpoint can project millions of pixels
	# away. Limit dash generation to the visible segment.
	var limit := size.length() * 1.5
	if not Rect2(Vector2.ZERO, size).grow(limit).has_point(a):
		return
	var offscreen := world.camera.is_position_behind(world.point(target))
	if offscreen or b.distance_to(a) > limit:
		var local := world.camera.to_local(world.point(target))
		b = size * 0.5 + Vector2(local.x, -local.y).normalized() * limit
	if b.distance_to(a) > 2.0:
		draw_dashed_line(a, b, Color(color, 0.78), 2.0, 7.0, true)
	if offscreen or not Rect2(Vector2.ZERO, size).grow(32).has_point(b):
		return
	if not mine:
		draw_circle(b, 4, color)
		return
	var pulse := 1.0 - smoothstep(0.0, 0.36, _marker_age)
	draw_set_transform(b, 0.0, Vector2(1, clampf(world.camera.basis.y.y, 0.45, 1.0)))
	draw_arc(Vector2.ZERO, 10, 0, TAU, 36, OUTLINE, 4.0, true)
	draw_arc(Vector2.ZERO, 10, 0, TAU, 36, color, 2.0, true)
	if pulse > 0:
		draw_arc(Vector2.ZERO, 11 + 14 * (1.0 - pulse), 0, TAU, 40, Color(CREAM, pulse), 2.0, true)
	draw_set_transform(Vector2.ZERO)
	draw_line(b, b + Vector2(0,-27), OUTLINE, 3, true)
	draw_colored_polygon([b+Vector2(0,-27), b+Vector2(17,-23), b+Vector2(0,-16)], color)


func _draw_settlement(sid: String, s: float) -> void:
	var st: Dictionary = state.settlements[sid]
	var kind: String = st.kind
	if kind == "hideout" and (not st.active or (vision > 0.0 and not known_hideouts.has(sid))):
		return
	var p := to_screen(Vector2(st.pos[0], st.pos[1]))
	if not Rect2(Vector2(-80, -80), size + Vector2(160, 160)).has_point(p):
		return
	var c := faction_color(st.faction)
	var sel := sel_kind == "settlement" and sel_id == sid
	var hov := hover_kind == "settlement" and hover_id == sid
	var scale_factor := 1.18 if kind == "town" else 0.86
	var detail := "ruin" if kind == "village" and st.raided else kind
	world.place("s:" + sid, detail, settlement_pos(sid), c, scale_factor)
	var width := 5.6 if kind in ["castle","town"] else 3.2
	var base := world.point(settlement_pos(sid))
	var edge := world.camera.unproject_position(base + world.camera.basis.x * width * scale_factor)
	var r := maxf(6.0, edge.distance_to(p))
	if zoom < fit_zoom * 2.2:
		draw_circle(p, 5.0, OUTLINE)
		draw_circle(p, 3.5, c)
	if st.siege != null:
		var prog: float = float(st.siege.progress)
		draw_arc(p, r + 9 + 2 * sin(_time * 5.0), 0, TAU, 40, Color(RED, 0.8), 2.5, true)
		draw_arc(p, r + 14, -PI / 2, -PI / 2 + TAU * prog, 40, GOLD, 3.0, true)
	if sel or hov:
		draw_arc(p, r + 6, 0, TAU, 32, Color(GOLD, 1.0 if sel else 0.6), 2.0, true)
	var show_name := kind == "town" or kind == "castle" or sel or hov
	if kind == "village" and zoom > close_zoom(1.7):
		show_name = true
	if kind == "hideout" and zoom > close_zoom(1.4):
		show_name = true
	if show_name:
		var fs := clampi(int((13 if kind == "town" else 11) * s), 11, 20)
		var label := p + Vector2(0, r * 0.87 + fs + 4)
		var w := font.get_string_size(st.name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var rect := Rect2(label - Vector2(w*0.5+8,fs+2),Vector2(w+16,fs+8))
		draw_rect(rect,Color("201b15bd"))
		draw_line(rect.position,rect.position+Vector2(rect.size.x,0),c,2)
		_text(label, st.name, fs, CREAM if kind != "hideout" else Color("e09a8a"))
		_hits.append({"kind":"settlement", "id":sid, "rect":rect})
	var hit := Rect2(p - Vector2(r+4,r*1.55+4), Vector2(2*r+8,2.55*r+8))
	_hits.append({"kind": "settlement", "id": sid, "rect": hit})


func _party_color(p: Dictionary) -> Color:
	match p.kind:
		"bandit":
			return BANDIT_COL
		"hunter":
			return HUNTER_COL
		"merc":
			return MERC_COL if p.contract == null else faction_color(p.contract)
	return faction_color(p.faction)


func _draw_party(pid: String, s: float) -> void:
	var p: Dictionary = state.parties[pid]
	if _parked.has(pid):
		return
	if pid != player_id and not sees(party_world_pos(pid)):
		return
	# army members marching with their leader are drawn as part of the leader's column
	if p.army != null and state.armies.has(p.army) and p.hero != null and state.armies[p.army].leader != p.hero:
		var lp = state.heroes[state.armies[p.army].leader].party
		if lp != null and state.parties.has(lp) and party_world_pos(lp).distance_to(party_world_pos(pid)) < 10.0:
			return
	var w := party_world_pos(pid)
	# Keep the player's miniature visible beside the gate while stationed.
	if pid == player_id and p.inside != null and state.settlements.has(p.inside):
		w += Vector2(8.5, 5.0)
	var pos := to_screen(w)
	if not Rect2(Vector2(-60, -60), size + Vector2(120, 120)).has_point(pos):
		return
	var c := _party_color(p)
	var sel := sel_kind == "party" and sel_id == pid
	var hov := hover_kind == "party" and hover_id == pid
	var kind: String = p.kind
	var angle: float = _facing.get(pid, 0.0)
	var moving := _is_moving(pid, p)
	var ph := _time * 11.0 + float(pid.hash() % 97)
	var k := s * 1.1
	var label := ""
	var label_col := CREAM
	var boat := bool(p.get("boat", false))
	var foot := kind in ["bandit", "refugee", "villager"]
	var model := "boat" if boat else ("foot" if foot else "rider")
	var big: bool = p.army != null and state.armies.has(p.army) and state.armies[p.army].leader == p.hero
	var n := _army_size(p.army) if big else int(p.size)
	if kind == "player":
		c = GOLD
		label_col = GOLD
	elif kind == "bandit":
		c = Color("a43e26")
		label_col = Color("ffab91")
	else:
		label_col = c.lightened(0.55)
	var scale_factor := clampf(5.5 * k / zoom, 0.55, 2.8) * (1.17 if big or kind == "player" else 1.0)
	world.place("p:" + pid, model, w, c, scale_factor, angle, sin(ph) if moving else 0.0)
	var top := maxf(12.0, (3.3 if foot else 6.2) * scale_factor * zoom)
	if not boat and not foot and (n >= 30 or kind in ["hunter", "caravan"]):
		var heading := Vector2(cos(angle), -sin(angle))
		var behind := w - heading * 3.5 * scale_factor
		world.place("escort:" + pid, "pack" if kind == "caravan" else "rider", behind, c.darkened(.24), scale_factor*.72, angle, sin(ph+1.3) if moving else 0.0)
	if zoom < fit_zoom * 2.5:
		draw_circle(pos, 5, OUTLINE)
		draw_circle(pos, 3.5, c)
	if sel or hov or kind == "player":
		var ring := PackedVector2Array()
		for i in 41:
			ring.append(to_screen(w + Vector2.from_angle(TAU*i/40) * scale_factor * 2.6))
		draw_polyline(ring, Color(GOLD, 0.88), 2.0, true)
	if sel or hov or _show_names:
		var title: String = {"player":"你", "caravan":"商队", "villager":"村民", "refugee":"流民", "hunter":"游侠"}.get(kind, "")
		if kind in ["lord","merc"] and p.hero != null:
			title = state.heroes[p.hero].name
		label = "%s %s%d%s" % [title, "军团 " if big else "", n, " · 船上" if boat else ""]

	var named := label != ""
	if p.mode == "siege" and named:
		label += " 围城"
	elif p.mode == "raid":
		if named:
			label += " 劫掠"
		draw_circle(pos + Vector2(8, 2) * k, (3 + 2 * sin(_time * 9.0)) * k, Color(1.0, 0.5, 0.1, 0.8))
	elif p.mode == "flee" and kind != "player" and named:
		label += " 撤退"
	if label.strip_edges() != "":
		_text(pos + Vector2(0, -top - 5 * k), label.strip_edges(), int((13 if kind == "player" else 11) * s), label_col)
	_hits.append({"kind": "party", "id": pid, "rect": Rect2(pos + Vector2(-13, -top) * Vector2(k, 1), Vector2(26 * k, top + 6 * k))})


func _is_moving(pid: String, p: Dictionary) -> bool:
	if pid == player_id and has_march():
		return time_flowing and _march_moving
	if not time_flowing or p.mode in ["siege", "raid", "idle"]:
		return false
	return _prev.get(pid, Vector2.ZERO).distance_to(_cur.get(pid, Vector2.ZERO)) > 0.01


func _army_size(aid: String) -> int:
	var a: Dictionary = state.armies[aid]
	var n := 0
	var members: Array = [a.leader] + a.members
	for hid in members:
		var pid = state.heroes[hid].party
		if pid != null and state.parties.has(pid):
			n += int(state.parties[pid].size)
	return n


func _draw_effects() -> void:
	for e in effects:
		var p := to_screen(e.pos)
		var k: float = e.t / e.dur
		var a := 1.0 - k
		var col: Color = e.color
		match e.kind:
			"battle":
				draw_circle(p, 6 + 26 * k, Color(col, 0.3 * a))
				draw_arc(p, 8 + 30 * k, 0, TAU, 32, Color(col, a), 2.5, true)
				_text(p + Vector2(0, -24 - 10 * k), "会战", 13, Color(col, a))
			"conquest", "rebellion":
				for i in 3:
					draw_arc(p, 14 + 40 * k + i * 8, 0, TAU, 40, Color(col, a * (1.0 - i * 0.3)), 3.0, true)
				_text(p + Vector2(0, -32 - 10 * k), "易主" if e.kind == "conquest" else "起义", 15, Color(GOLD, a))
			"capture":
				_text(p + Vector2(0, -26 - 12 * k), "被俘", 13, Color(col, a))
			"siege":
				draw_arc(p, 40 - 18 * k, 0, TAU, 32, Color(RED, a), 2.0, true)
			"raid":
				draw_circle(p, 8 + 10 * k, Color(1.0, 0.45, 0.1, 0.5 * a))
			_:
				draw_arc(p, 8 + 26 * k, 0, TAU, 32, Color(col, a), 2.0, true)


func _draw_speeches() -> void:
	for hid in speeches:
		if not state.heroes.has(hid):
			continue
		var pid = state.heroes[hid].party
		if pid == null or not state.parties.has(pid) or _parked.has(pid) or not sees(party_world_pos(pid)):
			continue
		var sp: Dictionary = speeches[hid]
		var a: float = clamp(6.0 - float(sp.t), 0.0, 1.0)
		var text: String = sp.text
		var fsize := 13
		var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
		var p := to_screen(party_world_pos(pid)) + Vector2(8, -40)
		var rect := Rect2(p - Vector2(w * 0.5 + 8, 18), Vector2(w + 16, 24))
		rect.position.x = clamp(rect.position.x, 4, size.x - rect.size.x - 4)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(CREAM, 0.93 * a)
		sb.set_corner_radius_all(6)
		draw_style_box(sb, rect)
		draw_string(font, rect.position + Vector2(8, 17), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, Color(0.1, 0.1, 0.1, a))


## "  · 120 里，约 0.8 天" from the player's party (straight line; mountains and rivers make it longer)
func _distance_note(target: Vector2) -> String:
	if not _cur.has(player_id) or not state.parties.has(player_id):
		return ""
	var d := party_world_pos(player_id).distance_to(target)
	if d < 6.0:
		return ""
	var per_day := float(state.parties[player_id].get("speed", 150))
	return "  · %d 里，约 %.1f 天" % [int(d), d * 1.15 / maxf(per_day, 1.0)]


## Tooltip lines for the parties staying in / camped at a settlement (Warband-style).
func _visitor_lines(sid: String) -> Array[String]:
	var out: Array[String] = []
	var ids: Array = _at.get(sid, [])
	if ids.is_empty():
		return out
	var st: Dictionary = state.settlements[sid]
	var named: Array = []
	var counts := {}
	for pid in ids:
		var p: Dictionary = state.parties[pid]
		if p.kind in ["lord", "merc", "hunter"] or p.hero != null:
			named.append(p)
		else:
			var k: String = {"caravan": "商队", "villager": "村民", "bandit": "匪寇", "refugee": "流民"}.get(p.kind, p.kind)
			counts[k] = int(counts.get(k, 0)) + 1
	named.sort_custom(func(x, y): return int(x.size) > int(y.size))
	var walled: bool = st.kind == "town" or st.kind == "castle"
	out.append("—— %s ——" % ("城中" if walled else "此地"))
	for i in mini(named.size(), 8):
		var p: Dictionary = named[i]
		var who: String = state.heroes[p.hero].name if p.hero != null else str(p.name)
		var fac := ""
		if p.faction != null and state.kingdoms.has(p.faction):
			fac = " · " + str(state.kingdoms[p.faction].name)
		var where := "" if (not walled or p.inside != null) else " · 城外扎营"
		out.append("%s%s · %d人%s" % [who, fac, int(p.size), where])
	if named.size() > 8:
		out.append("……另有%d支部曲" % (named.size() - 8))
	if not counts.is_empty():
		var bits: Array[String] = []
		for k in counts:
			bits.append("%s×%d" % [k, counts[k]] if counts[k] > 1 else k)
		out.append(" · ".join(bits))
	return out


func _draw_tooltip() -> void:
	if hover_kind == "":
		return
	var lines: Array[String] = []
	if hover_kind == "party" and state.parties.has(hover_id):
		var p: Dictionary = state.parties[hover_id]
		var who: String = p.name
		if p.hero != null:
			who = state.heroes[p.hero].name
		lines.append(who)
		var kname: String = {"lord": "将军部曲", "caravan": "商队", "villager": "村民", "bandit": "匪寇", "hunter": "游侠", "merc": "义从", "player": "你的部队", "refugee": "流民"}.get(p.kind, p.kind)
		var fac := ""
		if p.faction != null and state.kingdoms.has(p.faction):
			fac = " · " + str(state.kingdoms[p.faction].name)
		lines.append("%s%s · %d人（伤%d）· 战力%d" % [kname, fac, int(p.size), int(p.wounded), int(p.power)])
		if p.order != null and p.order.has("label"):
			lines.append(str(p.order.label))
	elif hover_kind == "settlement" and state.settlements.has(hover_id):
		var st: Dictionary = state.settlements[hover_id]
		lines.append(st.name + _distance_note(Vector2(st.pos[0], st.pos[1])))
		var known := knows_settlement(hover_id)
		if not known:
			var fac2 := ""
			if st.faction != null and state.kingdoms.has(st.faction):
				fac2 = " · " + str(state.kingdoms[st.faction].name)
			lines.append("%s%s" % [KIND_NAMES.get(st.kind, st.kind), fac2 if st.kind != "hideout" else ""])
			if st.kind == "village" and st.raided:
				lines.append("遭劫掠（远远望见烟火）")
			lines.append("—— 不在视野内，走近些才看得清 ——")
		elif st.kind == "hideout":
			lines.append("匪巢 · 约%d人" % int(st.garrison_size))
		elif st.kind == "village":
			lines.append("村庄 · 繁荣%d%s" % [int(st.prosperity), " · 遭劫掠" if st.raided else ""])
		else:
			var fac := ""
			if st.faction != null and state.kingdoms.has(st.faction):
				fac = str(state.kingdoms[st.faction].name)
			lines.append("%s · %s · 守军%d · 民心%d" % ["城" if st.kind == "town" else "关塞", fac, int(st.garrison_size), int(st.loyalty)])
		if known:
			lines.append_array(_visitor_lines(hover_id))
	if lines.is_empty():
		return
	var w := 0.0
	for l in lines:
		w = max(w, font.get_string_size(l, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x)
	var rect := Rect2(_mouse + Vector2(16, 16), Vector2(w + 16, lines.size() * 18 + 10))
	if rect.end.x > size.x:
		rect.position.x = _mouse.x - rect.size.x - 10
	if rect.end.y > size.y:
		rect.position.y = _mouse.y - rect.size.y - 10
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.1, 0.12, 0.92)
	sb.border_color = Color(1, 1, 1, 0.15)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	draw_style_box(sb, rect)
	for i in lines.size():
		draw_string(font, rect.position + Vector2(8, 20 + i * 18), lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, GOLD if i == 0 else (MUTED if lines[i].begins_with("——") else CREAM))
