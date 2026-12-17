extends SceneTree
## godot --headless -s tests/retarget_test.gd

func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var api := preload("res://scripts/api.gd").new()
	root.add_child(api)
	api.busy = true # simulate a time step in flight
	for i in 30:
		api.move({"kind": "point", "pos": [i, 25]})
	assert(api.move_pending() and api._queue.size() == 1)
	assert(api._queue[0][3].pos == [29, 25])
	api.save_game("1")
	api.move({"kind": "place", "id": "zhou0"})
	api.move({"kind": "party", "id": "a"})
	assert(api._queue.size() == 3 and api._queue[1][0] == "save")
	assert(api._queue[2][3].id == "a")

	var map := preload("res://scripts/map_view.gd").new()
	root.add_child(map)
	var state := {"hour": 3, "parties": {"player": {"pos":[10,10], "kind":"player"}}, "settlements": {}}
	map.set_state(state, 0.8)
	map.set_march([[0.0,10,10], [1.0,18,10]])
	map.advance_march(0.5)
	var pos := map.party_world_pos("player")
	assert(pos.is_equal_approx(Vector2(14,10)))
	map.preview_move(Vector2(2,10))
	var order := map.march_order({"kind":"point", "pos":[2,10]})
	assert(order.march_phase == 0.5 and order.march_hour == 3)
	map.advance_march(0.12)
	assert(map.party_world_pos("player") == pos)
	map.clear_preview()
	map.confirm_move({"kind":"player", "pos":[14,10], "target_pos":[2,10]}, [[0.5,14,10], [1.0,10,10]])
	map.advance_march(0.125)
	assert(map.party_world_pos("player").is_equal_approx(Vector2(13,10)))
	assert(cos(map._facing.player) < -0.99)
	map.preview_move(Vector2(13,50))
	map.clear_preview()
	map.confirm_move({"kind":"player", "pos":[13,10], "target_pos":[13,50]}, [[0.625,13,10], [0.875,13,12], [1.0,13,12]])
	map.advance_march(0.125)
	assert(map.party_world_pos("player").is_equal_approx(Vector2(13,11)))
	assert(-sin(map._facing.player) > 0.99)
	map.advance_march(0.125)
	map.advance_march(0.1)
	assert(not map._march_moving and map.party_world_pos("player") == Vector2(13,12))
	print("RETARGET_OK")
	quit()
