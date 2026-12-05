extends SceneTree
## The 3D town walk's conversation window, to a PNG (needs a window):
##   godot --path . -s tests/walk_dialog_preview.gd -- setup.json out.png [npc]
## Talks to a passer-by (or with "npc", to the first person with business), then screenshots.

var _w: TownWalk
var _t := 0.0
var _out := "walk_dialog.png"
var _npc := false
var _done := false


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var st: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	if args.size() > 1:
		_out = args[1]
	_npc = args.size() > 2 and args[2] == "npc"
	_w = (load("res://battle/scripts/walk.gd") as Script).new()
	_w.preset_setup = st
	_w.embedded = true
	root.add_child(_w)
	process_frame.connect(_tick)


func _tick() -> void:
	_t += 1.0 / 60.0
	if _t > 1.5 and not _done:
		_done = true
		if _npc:
			for n in _w.npcs:
				if not n.spots.is_empty():
					_w._talk_to = n.agent
					var sp: Dictionary = n.spots[0]
					_w._open_panel({"type": "notice", "title": str(sp.get("npc", "")), "text": "（测试）" + str(sp.label),
						"options": [{"id": "_bye", "label": "告辞", "enabled": true}]})
					break
		else:
			_w._chatter({"chatter": true, "agent": _w.strollers[0].agent})
	if _t > 3.0:
		root.get_texture().get_image().save_png(_out)
		print("saved ", _out)
		quit()
