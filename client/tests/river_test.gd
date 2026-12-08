extends SceneTree
## Headless check of the fight on the water (setup["river"]): men stand on the decks, the AI never walks
## into the river, a man overboard swims slowly and drowns by degrees, and can climb back up a boat's side.
##   godot --headless --path . -s tests/river_test.gd

var ok := true


func _initialize() -> void:
	call_deferred("run")


func check(c: bool, label: String) -> void:
	print(("  ✓ " if c else "  ✗ ") + label)
	ok = ok and c


func run() -> void:
	var battle := Battle.new()
	battle.embedded = true
	battle.preset_setup = {"battle_size": 40, "dismounted": true, "river": {"skiffs": 2}, "sides": [
		{"hero": {"name": "你", "player": true, "troop": "zhou_inf3", "loadout": {"melee": ["sword"], "shield": "", "horse": "horse"}},
		 "troops": {"zhou_inf2": 12, "zhou_arc2": 4}},
		{"troops": {"bandit_jiang": 14}}]}
	root.add_child(battle)
	var f: BattleField = battle.field
	var p := battle.player
	check(battle.on_river(), "江上接舷战")
	var on_deck := true
	for a: Agent in battle.agents:
		if f.in_water(a.position) or a.mounted:
			on_deck = false
	check(on_deck, "所有人都站在甲板上、没有马")
	check(battle.agents.all(func(a): return f.boat_at(a.position.x, a.position.z) == (0 if a.side == 0 else f.boat_at(a.position.x, a.position.z)) and (a.side == 0) == (f.boat_at(a.position.x, a.position.z) == 0)),
		"你的人在客船上，江贼在小船上")
	# let the AI fight a while: nobody walks off the deck by himself
	battle.set_process(false)
	p.is_player = false
	var dt := 1.0 / 60.0
	var wet := 0
	for i in 60 * 20:
		battle._physics_process(dt)
		for a: Agent in battle.agents:
			if a.alive() and a != p and f.in_water(a.position) and a.outcome == "":
				wet += 1
	check(wet == 0, "AI 不会自己走下船（%d）" % wet)
	var fought := int(battle.stats.get("melee_contact", 0))
	check(fought > 0, "两边跨船接舷打起来了（接触 %d）" % fought)
	# you, overboard: swim, swallow water, climb back
	battle.set_physics_process(false)
	p.is_player = true
	for a: Agent in battle.agents:
		if a != p and a.alive():
			a.position = f.deck_spot(a.side, 0) + Vector3(0, 0, 0)
	var m: Dictionary = f.river.boats[0]
	var edge_z := float(m.cz) + float(m.hw)
	p.state = Agent.IDLE
	p.hp = p.max_hp
	p.position = Vector3(0.0, BattleField.WATER_STAND, edge_z + 1.5)
	p.safe_pos = p.position
	check(f.in_water(p.position), "落水")
	var hp0: float = p.hp
	p.intent_move = Vector3.ZERO
	for i in 60 * 3:
		p.step(dt)
	check(p.hp < hp0, "泡在水里慢慢淹（%.0f → %.0f）" % [hp0, p.hp])
	p.intent_move = Vector3(0, 0, -1)
	p.intent_yaw = 0.0
	p.intent_run = true
	var t := 0.0
	while f.in_water(p.position) and t < 10.0 and p.alive():
		p.step(dt)
		t += dt
	check(not f.in_water(p.position) and p.position.y > 1.0, "游到船边爬了上去（%.1f 秒）" % t)
	print("RIVER_TEST_OK" if ok else "RIVER_TEST_FAILED")
	quit(0 if ok else 1)
