extends SceneTree
## godot --headless -s tests/map_projection_test.gd

func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var map := preload("res://scripts/map_view.gd").new()
	root.add_child(map)
	map.size = Vector2(960, 540)
	var cells := PackedByteArray()
	cells.resize(120 * 80)
	for i in cells.size():
		cells[i] = 115 + roundi(115.0 * smoothstep(35,70,i % 120))
	var heights := Marshalls.raw_to_base64(cells)
	for i in cells.size():
		cells[i] = [5, 7, 8, 9][i % 4]
	map.set_map({"grid": [120, 80], "width": 480, "height": 320, "heights": heights,
		"biomes": Marshalls.raw_to_base64(cells), "roads": [], "rivers": []})
	map.set_state({"parties": {}, "settlements": {"a": {"kind": "town", "pos": [240, 160],
		"faction": null, "name": "测试", "siege": null}}}, 0.1)
	var center := Vector2(240, 160)
	for level in [1.0, 2.4, 3.5, 5.0, 12.0]:
		map.focus(center, map.fit_zoom * level)
		await process_frame
		await process_frame
		assert(map.to_screen(center).is_equal_approx(map.size / 2))
		assert(map._hit(map.size / 2)[1] == "a")
		var cursor := Vector2(370, 200)
		var before := map.to_world(cursor)
		var wheel := InputEventMouseButton.new()
		wheel.position = cursor
		wheel.pressed = true
		wheel.button_index = MOUSE_BUTTON_WHEEL_UP
		map._gui_input(wheel)
		assert(map.to_screen(before).is_equal_approx(cursor))
	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_MIDDLE
	button.pressed = true
	map._gui_input(button)
	var drag := InputEventMouseMotion.new()
	drag.relative = Vector2(210, 32)
	map._gui_input(drag)
	button.pressed = false
	map._gui_input(button)
	assert(absf(map._yaw) > 1.0)
	assert(map.world.models["s:a"] is MeshInstance3D)
	assert(map.world.height(Vector2(320,160)) > map.world.height(Vector2(80,160)) + 5.0)
	for pixel in [Vector2(150,90), Vector2(455,311), Vector2(704,390)]:
		assert(map.to_screen(map.to_world(pixel)).distance_to(pixel) < 0.02)
	map.fit()
	assert(map._yaw == 0.0 and map._pitch_offset == 0.0)
	print("MAP_PROJECTION_OK")
	quit()
