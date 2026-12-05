extends SceneTree
## Contact sheet of the melee swings (needs a window):
##   godot --path . -s tests/swing_sheet.gd -- out.png weapon [mounted] [tilt] [block]
## With "block" as the 5th argument: one row of the four guards (up / right / left / thrust), front and side.
## Rows: overhead / right / left / thrust; columns: wound up, then through the strike, seen from the side-front.

var _out := "swing_sheet.png"
var _frames := 0
var _agents: Array = []
var _weapon := "sword"
var _mounted := false
var _tilt := 0.0
var _block := false
var _brace := false              # "brace": everyone braced (顶枪), front and side


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0: _out = args[0]
	if args.size() > 1: _weapon = args[1]
	if args.size() > 2: _mounted = args[2] == "1"
	if args.size() > 3: _tilt = float(args[3])
	if args.size() > 4: _block = args[4] == "block"
	if args.size() > 4 and args[4] == "brace": _brace = true
	var rules := BattleRules.new()
	rules.load_all()
	var root3 := Node3D.new()
	root.add_child(root3)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 15.0
	root3.add_child(cam)
	cam.look_at_from_position(Vector3(9, 6.0 + (1.0 if _mounted else 0.0), 14), Vector3(9, 4.4, 0))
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
	var b := Battle.new()          # for rules / diff lookups in timing helpers
	b.rules = rules
	var phases := [-1.0, 0.0, 0.25, 0.5, 0.75, 1.0]
	for row in 4:
		for col in phases.size():
			var a := Agent.new()
			a.rules = rules
			a.battle = b
			a.troop = rules.troops.get("zhou_inf3", {}).duplicate()
			a.color = Color("#d65a4a")
			var l := rules.loadout("zhou_inf3", {"melee": [_weapon], "shield": "round" if (_weapon != "axe2" and not _block) or (_block and row >= 2) else ""})
			a.armor = 20
			a.look = {}
			a.melee = l.melee
			a.ranged = {}
			a.shield = l.shield
			a.mounted = _mounted
			a.horse_kind = "horse" if _mounted else ""
			a.melee_idx = 0
			root3.add_child(a)
			a.position = Vector3(col * 3.4, 9.0 - row * 3.0 - (0.6 if _mounted else 0.0), 0)
			a.rotation.y = -PI * 0.5 + 0.35
			a.rig = AgentRig.new()
			a.add_child(a.rig)
			a.rig.build(a)
			a.attack_dir = [Agent.Dir.UP, Agent.Dir.RIGHT, Agent.Dir.LEFT, Agent.Dir.DOWN][row]
			a.swing_tilt = _tilt
			a.set_meta("ph", phases[col])
			if _block:
				# rows 0-1: a weapon guard, rows 2-3 with a shield; columns: up, right, left, thrust (front, then side)
				a.set_meta("ph", -2.0)
				a.block_dir = [Agent.Dir.UP, Agent.Dir.RIGHT, Agent.Dir.LEFT, Agent.Dir.DOWN][col % 4] if col < 4 else Agent.Dir.UP
				a.rotation.y = (-PI * 0.5 + 0.35) if row % 2 == 1 else PI + 0.3
			_agents.append(a)
	process_frame.connect(_tick)


func _tick() -> void:
	_frames += 1
	for a in _agents:
		var ph: float = a.get_meta("ph")
		if _brace:
			a.state = Agent.IDLE
			a.braced = true
			a.rotation.y = PI + 0.3 if int(a.position.y) % 2 == 0 else -PI * 0.5 + 0.35
		elif ph < -1.5:
			a.state = Agent.BLOCK
			a.state_t = 1.0
		elif ph < 0.0:
			a.state = Agent.READY
			a.state_t = 10.0
		else:
			a.state = Agent.STRIKE
			a.state_len = 1.0
			a.state_t = ph
		a.rig.show_pose(a, a.pose(), 0.0, 0.0, 1.0)
	if _frames == 8:
		root.get_texture().get_image().save_png(_out)
		quit()
