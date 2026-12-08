extends SceneTree
## Headless check of a bandit hideout (setup["hideout"]), as in Warband: the bands sit at their fires through
## the camp and only come when they see you; only a few are on the field at a time, more come out of the
## tents as they fall, the leader and his men last; if you fall, the raid has failed.
##   godot --headless --path . -s tests/hideout_test.gd

var ok := true


func _initialize() -> void:
	call_deferred("run")


func check(c: bool, label: String) -> void:
	print(("  ✓ " if c else "  ✗ ") + label)
	ok = ok and c


func _setup() -> Dictionary:
	return {"battle_size": 100, "dismounted": true, "hideout": "h1", "terrain": "forest", "seed": 11, "sides": [
		{"hero": {"name": "你", "player": true, "troop": "zhou_inf3", "loadout": {"melee": ["sword"], "shield": "round", "armor": 30}},
		 "troops": {"zhou_inf3": 8, "zhou_arc3": 3}},
		{"troops": {"bandit_shan": 16, "bandit_liukou": 6, "bandit_boss": 3}}]}


func _live(b: Battle, s: int) -> int:
	var n := 0
	for a: Agent in b.agents:
		if a.side == s and a.active():
			n += 1
	return n


func run() -> void:
	var b := Battle.new()
	b.embedded = true
	b.preset_setup = _setup()
	root.add_child(b)
	b.set_process(false)
	var p := b.player
	p.is_player = false
	var cap := int(b.rules.num("hideout", "live", 9))
	check(b.field.camp.size() >= 3, "营地里有 %d 处篝火" % b.field.camp.size())
	var live0 := _live(b, 1)
	check(live0 >= 4 and live0 <= cap and not b.reserves[1].is_empty(),
		"一开始只出来 %d 个贼人，其余 %d 个在帐篷里" % [live0, b.reserves[1].size()])
	var posted := b.agents.filter(func(a): return a.side == 1 and a.has_meta("post"))
	check(posted.size() == live0, "贼人都守在篝火边")
	# your men wait at the edge: the bandits stay by their fires
	for div in b.orders[0]:
		b.orders[0][div].type = "hold"
	var start := {}
	for a in posted:
		start[a] = a.position
	var dt := 1.0 / 60.0
	for i in 60 * 6:
		b._physics_process(dt)
	var moved := 0
	for a in posted:
		if a.position.distance_to(start[a]) > 2.0:
			moved += 1
	check(moved == 0, "没被发现时贼人不离开篝火（走动 %d 人）" % moved)
	# go in
	for div in b.orders[0]:
		b.orders[0][div].type = "charge"
	var peak := 0
	var t := 0.0
	while not b.over and t < 240.0:
		b._physics_process(dt)
		t += dt
		peak = maxi(peak, _live(b, 1))
	check(peak <= cap + 1, "场上贼人最多 %d 个（上限 %d）" % [peak, cap])
	check(int(b.stats.get("camp_bands", 0)) >= 3, "一拨一拨被惊动（%d 拨）" % int(b.stats.get("camp_bands", 0)))
	check(b.spawned_total[1] == 25 or b.over, "帐篷里的贼人陆续出来了（%d/25）" % b.spawned_total[1])
	var last_boss := -1
	var first_boss := -1
	var k := 0
	for a: Agent in b.agents:
		if a.side == 1:
			if a.troop.id == "bandit_boss":
				last_boss = k
				if first_boss < 0:
					first_boss = k
			k += 1
	check(first_boss >= k - 6 or first_boss < 0 and b.reserves[1].has("bandit_boss"), "匪首亲随在最后一处大营")
	print("    %.0f 秒，结果：%s" % [t, ("胜方 %d" % b.result.winner) if b.over else "未分胜负"])
	b.queue_free()
	await process_frame
	# you fall: the raid has failed even with your men still standing
	var b2 := Battle.new()
	b2.embedded = true
	b2.preset_setup = _setup()
	root.add_child(b2)
	b2.set_process(false)
	b2.player.take_hit(9999.0, null, false, true)
	for i in 10:
		b2._physics_process(dt)
	check(b2.over and int(b2.result.winner) == 1, "你倒下了，突袭失败")
	print("HIDEOUT_TEST_OK" if ok else "HIDEOUT_TEST_FAILED")
	quit(0 if ok else 1)
