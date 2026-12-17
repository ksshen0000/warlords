extends Node
## Player input + third-person camera, with Warband's controls:
##   mouse = look; the direction you move the mouse just before clicking picks the attack:
##     up = overhead, left / right = side swing, down = thrust
##   LMB hold = ready the attack (or draw the bow), release = strike / shoot
##   RMB hold = block (direction = mouse movement, like the attack; shields block every direction)
##   WASD move (on horseback: W/S speed up / slow down, A/D turn) · Alt walk · Shift zoom · wheel switch weapon
##   1 infantry 2 archers 3 cavalry 0 everyone · F1 hold F2 follow F3 charge F4 stand ground F5 retreat
##   F6 advance F7 fall back F8 closer F9 spread · Backspace overview · Tab leave / let the troops finish · Esc release mouse

var battle: Battle
var cam: Camera3D
var yaw := 0.0
var pitch := -0.18
var _orbit := Vector2.ZERO
var dist := 3.6
var first_person := false
var hold_still := false       # a conversation in the town walk: no walking, no mouse look, free cursor
var mdir := Vector2.ZERO          # recent mouse motion (decays), picks attack / block direction
var last_dir := Agent.Dir.RIGHT
var selected: Array = ["inf", "arc", "cav"]
var sens := 0.0028
var auto_block := false
const ATTACK_BUFFER := 0.18
var _queued_attack := 0.0
var _guard_dir := Agent.Dir.RIGHT
var _lmb := false
var _rmb := false
var _spectate: Agent = null
var _down_handled := false
var _moves: Array = []            # [msec, relative] of the last mouse motions: the flick before a click
const FLICK_MS := 115             # how far back the flick that picks the swing is looked for
const VERTICAL_WEIGHT := 1.7      # looking about is mostly sideways: an up / down flick counts for more


## The mouse flick just before the click (Warband): weighted toward the end of the last FLICK_MS of motion.
func _flick() -> Vector2:
	var now := Time.get_ticks_msec()
	var v := Vector2.ZERO
	_trim_moves(now)
	for m in _moves:
		var age := float(now - int(m[0])) / FLICK_MS
		v += m[1] * (1.0 - age * 0.8)
	return Vector2(v.x, v.y * VERTICAL_WEIGHT)


func setup(b: Battle) -> void:
	battle = b
	cam = Camera3D.new()
	cam.fov = 70.0
	cam.far = 900.0
	b.add_child(cam)
	cam.current = true
	auto_block = bool(b.diff.get("auto_block", false)) or bool(b.rules.sec("player").get("auto_block", false))
	if b.player:
		yaw = b.player.heading
	if DisplayServer.get_name() != "headless" and not b.auto:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_place_camera(0.0)


func _trim_moves(now: int) -> void:
	while not _moves.is_empty() and now - int(_moves[0][0]) > FLICK_MS:
		_moves.pop_front()


func _free_look() -> bool:
	return not battle.peaceful and Input.is_key_pressed(KEY_QUOTELEFT) and not _lmb and not _rmb


func _reset_buttons() -> void:
	_orbit = Vector2.ZERO
	_queued_attack = 0.0
	_lmb = false
	_rmb = false
	_moves.clear()
	mdir = Vector2.ZERO
	if battle and battle.player and battle.player.is_player:
		battle.player.stop_block()
		if battle.player.state in [Agent.READY, Agent.AIM]:
			battle.player._set_state(Agent.IDLE, 0.0)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_reset_buttons()


func _press_attack(p: Agent) -> void:
	_queued_attack = 0.0
	if p.switch_t > 0.0 or p.using_ranged:
		return
	if p.state in [Agent.RECOVER, Agent.STUN]:
		_queued_attack = ATTACK_BUFFER
		return
	if p.state not in [Agent.IDLE, Agent.BLOCK]:
		return
	p.start_attack(last_dir)
	p.tilt_target = null
	p.swing_tilt = swing_tilt_for(p)
	p.swing_yaw = swing_yaw_for(p)
	if not _lmb:
		p.release_attack()


func _drive_buttons(p: Agent, dt: float) -> void:
	if p.switch_t > 0.0 or p.using_ranged or p.state == Agent.DOWN:
		_queued_attack = 0.0
		return
	if _queued_attack > 0.0:
		if p.state == Agent.IDLE:
			_press_attack(p)
		else:
			_queued_attack = maxf(0.0, _queued_attack - dt)
	if _rmb and p.state == Agent.IDLE:
		p.start_block(_block_dir(p) if auto_block else _guard_dir)


func _unhandled_input(e: InputEvent) -> void:
	if battle == null or hold_still:
		return
	if battle.phase_pending:
		if e is InputEventKey and e.pressed and not e.echo:
			if e.keycode in [KEY_ENTER, KEY_KP_ENTER]:
				_reset_buttons()
				battle.continue_phase()
				if battle.player and battle.player.is_player:
					yaw = battle.player.heading
					_place_camera(0.0)
			elif e.keycode == KEY_TAB:
				battle.request_retreat()
		return
	if e is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var r: Vector2 = e.relative
		var turn := r * sens * tan(deg_to_rad(cam.fov * 0.5)) / tan(deg_to_rad(35.0))
		if _free_look():
			_orbit.x = wrapf(_orbit.x - turn.x, -PI, PI)
			_orbit.y = clampf(_orbit.y - turn.y, -1.2 - pitch, 0.9 - pitch)
			_moves.clear()
			mdir = Vector2.ZERO
			return
		yaw -= turn.x
		pitch = clampf(pitch - turn.y, -1.2, 0.9)
		mdir += r
		var now := Time.get_ticks_msec()
		_trim_moves(now)
		_moves.append([now, r])
	if e is InputEventMouseButton:
		var mb := e as InputEventMouseButton
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			if mb.pressed and not battle.over:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return
		var p := battle.player
		if battle.peaceful:
			return
		if mb.pressed and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT] and not _orbit.is_zero_approx():
			_orbit = Vector2.ZERO
			_place_camera(0.0)
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_lmb = mb.pressed
			if p and p.alive() and p.is_player:
				if mb.pressed:
					if p.using_ranged:
						p.begin_aim()
					else:
						last_dir = _attack_dir()
						_press_attack(p)
				else:
					if p.state == Agent.AIM:
						p.aim_point = _aim_point()
						p.release_shot()
					else:
						p.release_attack()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_rmb = mb.pressed
			if p and p.alive() and p.is_player:
				if mb.pressed:
					_queued_attack = 0.0
					_guard_dir = _block_dir(p)
					p.start_block(_guard_dir)
				else:
					p.stop_block()
		elif mb.pressed and mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			if p and p.alive() and p.is_player:
				_queued_attack = 0.0
				p.switch_weapon(1 if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1)
	if e is InputEventKey and e.pressed and not e.echo:
		var k := (e as InputEventKey).keycode
		match k:
			KEY_ESCAPE:
				_reset_buttons()
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			KEY_TAB:
				if battle.over:
					battle.close()
				elif battle.player == null or not battle.player.alive():
					battle.auto_finish()
				else:
					battle.request_retreat()
			KEY_1: _select(["inf"], e.shift_pressed)
			KEY_2: _select(["arc"], e.shift_pressed)
			KEY_3: _select(["cav"], e.shift_pressed)
			KEY_0: _select(["inf", "arc", "cav"] + _custom_groups())
			KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
				var g := "g%d" % (e.keycode - KEY_0)
				if e.ctrl_pressed:
					_assign(g)
				elif battle.orders[battle.player_side].has(g):
					_select([g], e.shift_pressed)
				else:
					battle.message("还没有第%d队：先选中兵种，按 Ctrl+%d 把你身边 25 米内的这些人编成第%d队" % [e.keycode - KEY_0, e.keycode - KEY_0, e.keycode - KEY_0], Color("e0b070"))
			KEY_M:
				if not battle.peaceful and not battle.over:
					var n: int = battle.order_mount(battle.player_side, selected, e.shift_pressed)
					battle.message(("上马！（%d 人去找马）" if e.shift_pressed else "下马步战！（%d 人）") % n if n > 0
						else ("没有可以上马的人" if e.shift_pressed else "选中的分队里没有骑马的人"), Color("cfd6dc"))
			KEY_H: _order("fire" if e.shift_pressed else "hold_fire")
			KEY_R:
				if _has_control():
					first_person = not first_person
					_place_camera(0.0)
			KEY_E:
				if _has_control():
					battle.player.start_kick()
			KEY_X:
				# Warband: couch the lance (at a gallop it comes down level; slow down or turn hard and it lifts)
				if _has_control():
					var p := battle.player
					if p.mounted and str(p.weapon().get("kind", "")) == "lance":
						p.couch_req = not p.couch_req
						battle.message("端平骑枪，策马冲刺！（马速够快时放平）" if p.couch_req else "收起骑枪", Color("f2c75c"))
					else:
						battle.message("骑在马上、手持骑枪才能端枪冲锋", Color("e0b070"))
			KEY_F:
				if _has_control() and battle.has_method("interact"):
					battle.interact(battle.player)       # dismount / mount a riderless horse / pick a weapon up
			KEY_SPACE:
				if _has_control():
					battle.player.start_jump()
			KEY_BACKSPACE:
				if battle.hud and battle.hud.has_method("toggle_map"):
					battle.hud.toggle_map()
			KEY_F1:
				if e.shift_pressed:
					_hold_at_aim()
				else:
					_order("hold")
			KEY_F2: _order("follow")
			KEY_F3: _order("charge")
			KEY_F4: _order("stand")
			KEY_F5: _order("retreat")
			KEY_F6: _order("advance")
			KEY_F7: _order("fallback")
			KEY_F8: _order("closer")
			KEY_F9: _order("spread")
			KEY_ENTER, KEY_KP_ENTER:
				if battle.over:
					battle.close()


func _has_control() -> bool:
	return not battle.peaceful and not battle.over and battle.player != null and battle.player.is_player and battle.player.alive()


func _custom_groups() -> Array:
	return battle.orders[battle.player_side].keys().filter(func(k): return str(k).begins_with("g"))


## Ctrl+4..9: the selected soldiers within 25 m of you become a custom group.
func _assign(g: String) -> void:
	if battle.peaceful or battle.over:
		return
	var n: int = battle.assign_group(battle.player_side, selected, g, 25.0)
	if n == 0:
		battle.message("你身边 25 米内没有选中分队的人", Color("e0b070"))
		return
	selected = [g]
	battle.message("%d 人编为%s（按 %s 选中）" % [n, Battle.group_name(g), g.substr(1)], Color("cfd6dc"))


func _select(groups: Array, add := false) -> void:
	if battle.peaceful:
		return
	if not add:
		selected = []
	for g in groups:
		if g not in selected:
			selected.append(g)
	var t: Array[String] = []
	for g in selected:
		t.append(Battle.group_name(g))
	battle.message("选中：%s（F1 驻守 F2 跟我来 F3 冲锋 F4 站住 F5 撤退 F6 前进 F7 后退 F8 靠拢 F9 散开 · H 停射只用近战 · M 下马 Shift+M 上马 · Ctrl+4~9 编队）" % "、".join(t), Color("cfd6dc"))


func _order(kind: String) -> void:
	if battle.over or battle.peaceful:
		return
	battle.command(battle.player_side, selected, kind)


func _hold_at_aim() -> void:
	if not _has_control():
		return
	var from := cam.global_position
	var dir := -cam.global_basis.z
	var edge := battle.field.size * 0.5 - 1.0
	for step in 250:
		var p := from + dir * float(step + 1)
		if absf(p.x) > edge or absf(p.z) > edge:
			break
		var ground := battle.field.height_at(p.x, p.z)
		if p.y <= ground:
			p.y = ground
			battle.command(battle.player_side, selected, "hold", p)
			return
	battle.message("把准星对准战场地面，再指定驻守点", Color("e0b070"))


## Warband: the mouse movement just before clicking chooses the swing.
func _attack_dir() -> int:
	if battle.diff.get("auto_attack", false) and battle.player:
		return _auto_attack_dir(battle.player)
	var f := _flick()
	if f.length() < 2.5:
		return last_dir
	var p := battle.player
	var dir: int
	if absf(f.x) > absf(f.y):
		dir = Agent.Dir.RIGHT if f.x > 0 else Agent.Dir.LEFT
	else:
		dir = Agent.Dir.UP if f.y < 0 else Agent.Dir.DOWN
	# a flick the weapon can't do (down with an axe = no thrust): the nearest it can
	if p and not dir in p.allowed_dirs():
		if dir == Agent.Dir.DOWN:
			dir = Agent.Dir.UP if absf(f.x) < absf(f.y) * 0.5 or not (Agent.Dir.RIGHT in p.allowed_dirs()) \
				else (Agent.Dir.RIGHT if f.x > 0 else Agent.Dir.LEFT)
		else:
			dir = p.allowed_dirs()[0]
	return dir


## Difficulty "automatic attack direction": strike where the enemy in front isn't guarding.
func _auto_attack_dir(p: Agent) -> int:
	var dirs: Array = p.allowed_dirs()
	var best: Agent = null
	var bd := 4.0
	for e in battle.agents_near(p.global_position, 4.0):
		if e.side == p.side or not e.alive():
			continue
		var to: Vector3 = e.global_position - p.global_position
		var d := to.length()
		if d < bd and to.normalized().dot(p.forward()) > 0.3:
			bd = d
			best = e
	if best and best.state == Agent.BLOCK and not best.shield_up() and dirs.size() > 1:
		dirs = dirs.filter(func(x): return x != best.block_dir)
	if best and best.shield_up() and Agent.Dir.UP in dirs:
		return Agent.Dir.UP                    # overhead over the shield rim
	return dirs[randi() % dirs.size()]


## Blocking: guard the side you move the mouse to. A swing from the enemy's right comes in on
## your left, so "mouse left" guards against Dir.RIGHT.
func _block_dir(p: Agent) -> int:
	if auto_block:
		var best: Agent = null
		var bd := INF
		for e in battle.agents_near(p.global_position, 4.0):
			if e.side != p.side and e.attacking() and e.global_position.distance_to(p.global_position) < bd:
				bd = e.global_position.distance_to(p.global_position)
				best = e
		if best:
			return best.attack_dir
	var f := _flick()
	if f.length() < 2.5:
		f = Vector2(mdir.x, mdir.y * VERTICAL_WEIGHT)
		if f.length() < 3.0:
			return Agent.Dir.UP
	if absf(f.x) > absf(f.y):
		return Agent.Dir.RIGHT if f.x < 0 else Agent.Dir.LEFT
	return Agent.Dir.UP if f.y < 0 else Agent.Dir.DOWN


func current_dir() -> int:
	return _attack_dir()


func _aim_point() -> Vector3:
	var from := cam.global_position
	var dir := -cam.global_basis.z
	# the point under the crosshair: march along the view ray until it meets the ground or a soldier
	var p := from + dir * 250.0
	var start := 0.1 if first_person else 2.0
	for k in 250:
		var q := from + dir * (start + k)
		if q.y < battle.field.height_at(q.x, q.z):
			p = q
			break
		var hit: Array = battle.segment_hit(battle.player, q, q + dir, 0.15)
		if not hit.is_empty():
			p = hit[1]
			break
	return p


## called by Battle every physics frame while the player is alive and in control
func drive(p: Agent, dt: float) -> void:
	if hold_still:
		p.intent_move = Vector3.ZERO
		return
	if not battle.peaceful:
		_drive_buttons(p, dt)
	mdir = mdir * pow(0.0005, dt)
	var mv := Vector3.ZERO
	var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
	var rgt := Vector3(cos(yaw), 0, -sin(yaw))
	if Input.is_key_pressed(KEY_W):
		mv += fwd
	if Input.is_key_pressed(KEY_S):
		mv -= fwd
	if Input.is_key_pressed(KEY_D):
		mv += rgt
	if Input.is_key_pressed(KEY_A):
		mv -= rgt
	p.intent_run = not Input.is_key_pressed(KEY_SHIFT if battle.peaceful else KEY_ALT)
	if p.mounted:
		p.steer_direct = true
		p.intent_throttle = (1.0 if Input.is_key_pressed(KEY_W) else 0.0) - (1.0 if Input.is_key_pressed(KEY_S) else 0.0)
		p.intent_turn = (1.0 if Input.is_key_pressed(KEY_D) else 0.0) - (1.0 if Input.is_key_pressed(KEY_A) else 0.0)
	else:
		p.steer_direct = false
		p.intent_move = mv.normalized() if mv.length() > 0 else Vector3.ZERO
		p.intent_yaw = yaw
	p.couch_pitch = clampf((pitch + 0.18) * 0.7, -0.35, 0.22)     # the couched lance points where you look
	# 顶枪: hold B on foot with a spear / 戟 — plant it against the horsemen (you stand still meanwhile)
	p.braced = Input.is_key_pressed(KEY_B) and not battle.peaceful and p.can_brace()
	if p.state == Agent.AIM or (p.using_ranged and _lmb):
		p.aim_point = _aim_point()
	if _rmb and p.state == Agent.BLOCK and mdir.length() > 6.0:
		_guard_dir = _block_dir(p)
		p.block_dir = _guard_dir


func _process(dt: float) -> void:
	if battle == null:
		return
	var p := battle.player
	if p and p.alive() and p.is_player and p.state == Agent.READY:
		p.swing_tilt = swing_tilt_for(p)        # aim the swing while winding up; it is fixed once it flies
		p.swing_yaw = swing_yaw_for(p)
	_place_camera(dt)


## Warband: a swing goes where you look. The camera's pitch (relative to its resting angle) pitches the
## swing; from the saddle it starts a little low, so a plain side swing reaches a man on foot.
## Which way the camera looks, off the body's nose (+ = right): the swing is pitched that way.
func swing_yaw_for(p: Agent) -> float:
	var look := Vector3(-sin(yaw), 0.0, -cos(yaw))
	var l := p.global_transform.basis.inverse() * look
	return clampf(atan2(l.x, -l.z), -1.7, 1.7)


func swing_tilt_for(p: Agent) -> float:
	var t := (pitch + 0.18) * 1.4 + (-0.3 if p.mounted else 0.0)
	return clampf(t, Agent.TILT_MIN, Agent.TILT_MAX)


func _place_camera(dt: float) -> void:
	var p := battle.player
	var focus: Agent = p
	if p == null or not p.alive() or not p.is_player:
		if _spectate == null or not _spectate.alive():
			_spectate = null
			for a in battle.agents:
				if a.side == battle.player_side and a.active():
					_spectate = a
					break
			if _spectate == null:
				for a in battle.agents:
					if a.active():
						_spectate = a
						break
		focus = _spectate if _spectate else p
		if p and not p.alive() and not _down_handled:
			_down_handled = true
	if focus == null:
		return
	var eyes := first_person and p == focus and p.is_player and p.alive() and not battle.over
	if p and p.rig:
		p.rig.visible = not eyes
	if focus != p or not p.is_player:
		# spectating / AI-controlled: swing the camera round behind the soldier we follow
		yaw = lerp_angle(yaw, focus.heading, clampf(dt * 1.5, 0.0, 1.0))
	var d := dist + (1.6 if focus.mounted else 0.0)
	var pivot := focus.global_position + Vector3(0, 1.6 + (Agent.RIDER_LIFT if focus.mounted else 0.0), 0)
	var zoomed := not battle.peaceful and Input.is_key_pressed(KEY_SHIFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	cam.fov = lerpf(cam.fov, 37.0 if zoomed else 70.0, 1.0 - exp(-18.0 * dt))
	if not _free_look():
		_orbit *= exp(-24.0 * dt)
	var az := yaw + _orbit.x
	var el := clampf(pitch + _orbit.y, -1.2, 0.9)
	var look := Vector3(-sin(az) * cos(el), sin(el), -cos(az) * cos(el))
	var side := Vector3(cos(az), 0, -sin(az)) * 0.45
	var want := pivot - look * d + side
	if eyes:
		want = pivot + Vector3(0, 0.04, 0)
	var g := battle.field.height_at(want.x, want.z) + 0.4
	if want.y < g:
		want.y = g
	cam.global_position = want if eyes or dt == 0.0 else cam.global_position.lerp(want, 1.0 - exp(-26.0 * dt))
	cam.look_at(cam.global_position + look, Vector3.UP)
	if shake > 0.001:
		# Apply recoil after following the target, without feeding it into the next frame.
		var pulse := shake * sin(_impact_age * 65.0)
		cam.rotate_object_local(Vector3.RIGHT, pulse * 0.024)
		cam.rotate_object_local(Vector3.FORWARD, pulse * 0.016)
		_impact_age += dt
		shake *= exp(-16.0 * dt)
	if battle.has_method("adjust_camera"):
		battle.adjust_camera(cam, dt)          # the town walk: keep the camera inside rooms, frame a conversation


var _impact_age := 0.0
var shake := 0.0


func jolt(amount: float) -> void:
	_impact_age = 0.0
	shake = clampf(maxf(shake, amount), 0.0, 1.0)
