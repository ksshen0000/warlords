extends SceneTree
## godot --headless -s tests/combat_input_test.gd

func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var b := Battle.new()
	b.embedded = true
	b.preset_setup = {"battle_size": 4, "sides": [
		{"hero": {"player": true, "name": "你", "troop": "zhou_inf3",
			"loadout": {"melee": ["sword"]}}, "troops": {}},
		{"troops": {"zhou_inf2": 2}}]}
	root.add_child(b)
	var p := b.player
	var ctrl := b.ctrl
	p._set_state(Agent.RECOVER, 0.1)
	ctrl._press_attack(p)
	ctrl._drive_buttons(p, 0.1)
	assert(p.state == Agent.RECOVER)
	p._set_state(Agent.IDLE, 0)
	ctrl._drive_buttons(p, 0.016)
	assert(p.state == Agent.READY and p.release_pending)
	p._set_state(Agent.STRIKE, p.strike_time())
	p.state_t = p.state_len * 0.42
	p.hit_done = true
	var impact := p.pose()
	p._set_state(Agent.RECOVER, p.recover_time())
	p.state_t = 0.03
	assert(p.pose().weapon.is_equal_approx(impact.weapon))
	ctrl._press_attack(p)
	ctrl._drive_buttons(p, 0.21)
	p._set_state(Agent.IDLE, 0)
	ctrl._drive_buttons(p, 0.016)
	assert(p.state == Agent.IDLE)
	ctrl._rmb = true
	ctrl._drive_buttons(p, 0.016)
	assert(p.state == Agent.BLOCK)
	ctrl._reset_buttons()
	assert(p.state == Agent.IDLE)
	p.using_ranged = true
	p._set_state(Agent.AIM, 0)
	p.start_block(Agent.Dir.UP)
	assert(p.state == Agent.IDLE)
	p.using_ranged = false
	var now := Time.get_ticks_msec()
	ctrl._moves = [[now - 200, Vector2.UP * 100], [now - 95, Vector2.LEFT * 12], [now, Vector2.RIGHT * 10]]
	assert(ctrl._flick().x > 0 and ctrl._moves.size() == 2)
	var old_yaw: float = ctrl.yaw
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var key := InputEventKey.new()
	key.keycode = KEY_QUOTELEFT
	key.pressed = true
	Input.parse_input_event(key)
	Input.flush_buffered_events()
	assert(ctrl._free_look())
	ctrl._orbit = Vector2(0.8, 0.1)
	ctrl._place_camera(0.016)
	assert(ctrl.yaw == old_yaw and ctrl._orbit.x > 0.79)
	key = key.duplicate()
	key.pressed = false
	Input.parse_input_event(key)
	Input.flush_buffered_events()
	ctrl._place_camera(0.1)
	assert(ctrl._orbit.length() < 0.1)
	print("COMBAT_INPUT_OK")
	quit()
