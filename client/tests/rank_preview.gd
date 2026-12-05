extends SceneTree
## Renders lords by rank side by side to a PNG (needs a window, not --headless):
##   godot --path . -s tests/rank_preview.gd -- out.png
## emperor at court · khan at court · general at court · ruler in the field · general in the field · a trooper

var _out := "rank_preview.png"
var _frames := 0
var _agents: Array = []


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		_out = a
	var rules := BattleRules.new()
	rules.load_all()
	var root3 := Node3D.new()
	root.add_child(root3)
	var cam := Camera3D.new()
	cam.fov = 34
	root3.add_child(cam)
	cam.look_at_from_position(Vector3(0, 1.3, 12.5), Vector3(0, 1.0, 0))
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(deg_to_rad(-40), deg_to_rad(-25), 0)
	root3.add_child(sun)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color("1a2226")
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color("a0a6a8")
	e.ambient_light_energy = 0.8
	env.environment = e
	root3.add_child(env)
	var specs := [
		["zhou_cav4", "#d65a4a", {"melee": ["fists"], "armor": 0, "look": {"rank": "ruler", "court": true, "body": 0, "head": 0}}],
		["rou_cav4", "#8a6fc0", {"melee": ["fists"], "armor": 0, "look": {"rank": "ruler", "court": true, "body": 0, "head": 0}}],
		["zhou_cav4", "#d65a4a", {"extends_troop": true, "melee": ["sword"], "shield": "", "ranged": "", "look": {"rank": "lord", "body": 4, "head": 4}}],
		["zhou_cav4", "#d65a4a", {"extends_troop": true, "melee": ["sword"], "shield": "", "ranged": "", "look": {"rank": "ruler", "body": 4, "head": 4}}],
		["yan_cav4", "#4f7fd8", {"extends_troop": true, "melee": ["sword"], "shield": "", "ranged": "", "look": {"rank": "lord", "body": 4, "head": 4}}],
		["zhou_cav3", "#d65a4a", {}],
	]
	for i in specs.size():
		var s: Array = specs[i]
		var a := Agent.new()
		a.rules = rules
		a.troop = rules.troops.get(s[0], {}).duplicate()
		a.color = Color(s[1])
		var l := rules.loadout(s[0], s[2])
		a.armor = int(l.armor)
		a.head_armor = int(l.head_armor)
		a.look = l.get("look", {})
		a.melee = l.melee
		a.ranged = {}
		a.shield = l.shield
		a.horse_kind = ""
		a.mounted = false
		a.melee_idx = 0
		a.rng_seed = 3 + i
		root3.add_child(a)
		a.position = Vector3(-5.0 + i * 2.0, 0, 0)
		a.rotation.y = PI + (0.5 if i % 2 == 0 else -0.5)
		a.rig = AgentRig.new()
		a.add_child(a.rig)
		a.rig.build(a)
		_agents.append(a)
	process_frame.connect(_tick)


func _tick() -> void:
	_frames += 1
	for a in _agents:
		a.rig.show_pose(a, a.pose(), 0.0, 0.0, 1.0)
	if _frames == 8:
		root.get_texture().get_image().save_png(_out)
		quit()
