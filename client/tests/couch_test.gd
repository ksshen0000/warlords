extends SceneTree
## Headless check of Warband's couched lance (X): it comes down only at a gallop and takes a moment,
## a hard turn lifts it, it skewers a man on foot, and a raised shield turns it.
##   godot --headless --path . -s tests/couch_test.gd

var ok := true


func _initialize() -> void:
	call_deferred("run")


func check(c: bool, label: String) -> void:
	print(("  ✓ " if c else "  ✗ ") + label)
	ok = ok and c


func run() -> void:
	var battle := Battle.new()
	battle.embedded = true
	battle.preset_setup = {"battle_size": 4, "sides": [
		{"hero": {"name": "你", "player": true, "troop": "zhou_cav4", "loadout": {"melee": ["lance", "sword"], "shield": "", "horse": "horse"}},
		 "troops": {}},
		{"troops": {"zhou_inf2": 2}}]}
	root.add_child(battle)
	battle.set_physics_process(false)
	battle.set_process(false)
	var p := battle.player
	var foes: Array = battle.agents.filter(func(a): return a.side == 1)
	var dt := 1.0 / 60.0
	print("  mounted=", p.mounted, " weapon=", p.weapon().get("kind"), " horse=", p.horse_kind)
	check(p.mounted and str(p.weapon().get("kind", "")) == "lance", "骑马持骑枪")
	for f in foes:
		f.position = battle.field.ground(Vector3(40, 0, 40))
	p.position = battle.field.ground(Vector3.ZERO)
	p.heading = 0.0
	p.rotation.y = 0.0
	battle.time = 10.0
	battle._rebuild_grid()
	# slow: X asked for, but the lance stays up
	p.couch_req = true
	p.speed = 2.0
	for i in 30:
		p._horse_contacts()
	check(p.couch_k == 0.0, "马速不够时骑枪不放平")
	p.speed = 8.0
	p._horse_contacts()
	check(p.couch_k > 0.0 and p.couch_k < 1.0, "放平要一点时间")
	for i in 40:
		p._horse_contacts()
	check(p.couch_k >= 1.0, "约半秒后端平")
	p.turn_rate = 2.0
	for i in 20:
		p._horse_contacts()
	check(p.couch_k < 1.0, "急转弯骑枪抬起")
	p.turn_rate = 0.0
	for i in 60:
		p._horse_contacts()
	# a man on foot in the lance's path
	var seg: Array = p.weapon_segment()
	var tip: Vector3 = seg[1]
	var f1: Agent = foes[0]
	f1.position = battle.field.ground(Vector3(tip.x, 0, tip.z) + p.forward() * 0.2)
	f1.heading = p.heading + PI
	battle._rebuild_grid()
	var hp0 := f1.hp
	for i in 8:
		p._horse_contacts()
	check(f1.hp < hp0, "端枪刺中步兵（伤害 %.0f）" % (hp0 - f1.hp))
	# the same with a raised shield: the shield takes it
	f1.position = battle.field.ground(Vector3(40, 0, 40))
	var f2: Agent = foes[1]
	f2.hp = f2.max_hp
	if f2.shield.is_empty():
		f2.shield = battle.rules.shield("round") if battle.rules.has_method("shield") else {"id": "round", "size": 0.55, "hp": 150}
		f2.shield_hp = 150.0
		f2.shield_max = 150.0
	f2.melee_idx = 0
	f2.using_ranged = false
	f2.position = battle.field.ground(Vector3(tip.x, 0, tip.z) + p.forward() * 0.2)
	f2.heading = p.heading + PI
	f2.rotation.y = f2.heading
	f2._set_state(Agent.BLOCK, 0.0)
	f2.state_t = 0.5
	p._couch_cd.clear()
	p.speed = 8.0
	battle._rebuild_grid()
	var hp1 := f2.hp
	var sh1 := f2.shield_hp
	for i in 8:
		p._horse_contacts()
	check(f2.hp == hp1 and (f2.shield_hp < sh1 or f2.shield_max == 0.0) and int(battle.stats.get("couch_shielded", 0)) >= 1,
		"举盾挡住端枪（盾损 %.0f）" % (sh1 - f2.shield_hp))
	# 顶枪: a spearman braced in the horse's path stops it on his point
	f1.position = battle.field.ground(Vector3(40, 0, 40))
	f2.position = battle.field.ground(Vector3(-40, 0, 40))
	var sp: Agent = foes[0]
	sp.hp = sp.max_hp
	sp.melee = [battle.rules.weapon("spear")]
	sp.melee_idx = 0
	sp.using_ranged = false
	sp._set_state(Agent.IDLE, 0.0)
	sp.switch_t = 0.0
	check(sp.can_brace(), "持长矛的步兵可以顶枪")
	sp.braced = true
	p.couch_req = false
	p.couch_k = 0.0
	p.position = battle.field.ground(Vector3(0, 0, 0))
	sp.position = battle.field.ground(Vector3(0, 0, -2.6))
	sp.heading = PI
	sp.rotation.y = PI
	p.speed = 7.0
	p.velocity = p.forward() * 7.0
	battle._rebuild_grid()
	var hh := p.horse_hp
	p._horse_contacts()
	check(p.horse_hp < hh and p.speed < 2.0, "战马撞上顶起的枪：马受重伤（%.0f）、被顶住" % (hh - p.horse_hp))
	check(not sp.braced, "顶完一次要重新顶枪")
	# crush-through: a great axe overhead beats a sword's guard, not a shield
	var att: Agent = foes[1]
	att.melee = [battle.rules.weapon("axe")]
	att.melee_idx = 0
	att.attack_dir = Agent.Dir.UP
	check(battle._crushes(att, sp) or not sp.shield.is_empty(), "长柄大斧上劈破防（兵器格挡）")
	print("COUCH_TEST_OK" if ok else "COUCH_TEST_FAIL")
	quit()
