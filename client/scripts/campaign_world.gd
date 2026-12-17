extends SubViewport
## Campaign coordinates (east, south) map to X,Z. Geometry and cursor rays
## use the same triangle diagonal, including the narrow passes between peaks.
const Art := preload("res://battle/scripts/art_mesh.gd")
const Models := preload("res://scripts/campaign_models.gd")
const Terrain := preload("res://scripts/terrain.gdshader")
const MAX_HEIGHT := 48.0
var camera := Camera3D.new()
var land := ShaderMaterial.new()
var extent: Vector2
var grid: Vector2i
var cell: Vector2
var heights := PackedFloat32Array()
var models := {}
var meshes := {}
var visible_ids := {}
var sun := DirectionalLight3D.new()
var landscape := Node3D.new()


func build(dimensions: Vector2, elevation: Image, biomes: Image, mask: Texture2D, rivers: Array, roads: Array) -> void:
	own_world_3d = true
	add_child(landscape)
	extent = dimensions
	grid = elevation.get_size()
	cell = extent / Vector2(grid - Vector2i.ONE)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("355970")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("d5e3fa")
	env.ambient_light_energy = 0.51
	camera.environment = env
	camera.far = 18000.0
	camera.near = 0.5
	add_child(camera)
	camera.current = true
	sun.rotation_degrees = Vector3(-40, -52, 0)
	sun.light_color = Color("ffe4bd")
	sun.light_energy = 0.44
	sun.shadow_enabled = true
	sun.shadow_bias = 0.035
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	add_child(sun)
	land.shader = Terrain
	land.set_shader_parameter("heights", ImageTexture.create_from_image(elevation))
	land.set_shader_parameter("biomes", ImageTexture.create_from_image(biomes))
	land.set_shader_parameter("grid", Vector2(grid))
	land.set_shader_parameter("channels", mask)
	land.set_shader_parameter("turf", preload("res://assets/textures/turf/albedo.jpg"))
	land.set_shader_parameter("earth", preload("res://assets/textures/earth/albedo.jpg"))
	_build_land(elevation.get_data())
	_woods(biomes.get_data(), rivers, roads)


func _build_land(raw: PackedByteArray) -> void:
	heights.resize(raw.size())
	for i in raw.size():
		var h := maxf(raw[i] - 100.0, 0.0)
		heights[i] = h * 0.075 + maxf(h - 35.0, 0.0) * 0.095
	# Server height bands have abrupt edges at biome boundaries.
	for pass_index in 5:
		var prev := heights.duplicate()
		for z in range(1, grid.y - 1):
			for x in range(1, grid.x - 1):
				var i := z * grid.x + x
				heights[i] = (prev[i] * 2.0 + prev[i-1] + prev[i+1] + prev[i-grid.x] + prev[i+grid.x]) / 6.0
	# Break the tableland into connected ridges without moving the passes.
	var ridges := FastNoiseLite.new()
	ridges.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	ridges.frequency = 0.108
	ridges.fractal_octaves = 3
	for i in heights.size():
		var n := ridges.get_noise_2d(i % grid.x, i / grid.x)
		var h := heights[i]
		var relief := smoothstep(1.7, 14.0, h)
		heights[i] = maxf(0.0, h + minf(1.0,h)*n*0.76 + relief*(6.0 - absf(n)*17.0 + n*4.0))
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uv := PackedVector2Array()
	var indices := PackedInt32Array()
	var w := grid.x
	for z in grid.y:
		for x in w:
			var i := z * w + x
			vertices.append(Vector3(x * cell.x, heights[i], z * cell.y))
			uv.append(Vector2(x, z) / Vector2(grid - Vector2i.ONE))
			var dx := heights[i-1 if x > 0 else i] - heights[i+1 if x+1 < w else i]
			var dz := heights[i-w if z > 0 else i] - heights[i+w if z+1 < grid.y else i]
			normals.append(Vector3(dx / cell.x, 2, dz / cell.y).normalized())
			if x + 1 < w and z + 1 < grid.y:
				indices.append_array(PackedInt32Array([i, i+1, i+w, i+w, i+1, i+w+1]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, land)
	Art.add(landscape, mesh)


func height(p: Vector2) -> float:
	if p.x < 0 or p.y < 0 or p.x > extent.x or p.y > extent.y:
		return 0.0
	var q := p / cell
	var tile := Vector2i(q).min(grid - Vector2i(2, 2))
	var f := q - Vector2(tile)
	var w := grid.x
	var i := tile.y * w + tile.x
	if f.x + f.y <= 1.0:
		return heights[i] * (1.0 - f.x - f.y) + heights[i+1] * f.x + heights[i+w] * f.y
	return heights[i+w+1] * (f.x + f.y - 1.0) + heights[i+w] * (1.0 - f.x) + heights[i+1] * (1.0 - f.y)


func point(p: Vector2) -> Vector3:
	return Vector3(p.x, height(p), p.y)


func pick(pixel: Vector2) -> Vector2:
	var eye := camera.global_position
	var ray := camera.project_ray_normal(pixel)
	# Walk toward the ground from above the tallest ridge, taking the first crossing.
	var start := maxf(0.0, (eye.y - MAX_HEIGHT) / -ray.y)
	var end := eye.y / -ray.y
	var t := start
	while t < end:
		var v := eye + ray * t
		if v.y <= height(Vector2(v.x, v.z)):
			break
		t = minf(end, t + 1.0)
	var low := maxf(start, t - 1.0)
	for i in 18:
		var mid := (low + t) * 0.5
		var v := eye + ray * mid
		if v.y > height(Vector2(v.x, v.z)):
			low = mid
		else:
			t = mid
	var hit := eye + ray * t
	return Vector2(hit.x, hit.z)


# Reserve river channels and road beds before scattering trees. Sampling
# the polylines here avoids a blocking GPU readback of the mask viewport.
func _clearings(lines: Array) -> Dictionary:
	var occupied := {}
	for line in lines:
		var widths: Array = line.get("w", [])
		for i in range(1, line.points.size()):
			var a := Vector2(line.points[i-1][0], line.points[i-1][1])
			var b := Vector2(line.points[i][0], line.points[i][1])
			var radius := 1.4 if widths.size() <= i else 1.4 + float(widths[i]) * 0.5
			var span := ceili(radius / 2.0)
			var steps := maxi(1, ceili(a.distance_to(b)/1.5))
			for j in steps+1:
				var at := Vector2i(a.lerp(b, float(j)/steps)/2.0)
				for z in range(-span,span+1):
					for x in range(-span,span+1):
						if x*x + z*z <= span*span:
							occupied[at+Vector2i(x,z)] = true
	return occupied


func _woods(biomes: PackedByteArray, rivers: Array, roads: Array) -> void:
	var occupied := _clearings(rivers + roads)
	var rng := RandomNumberGenerator.new()
	rng.seed = 783
	var groves := {}
	for i in biomes.size():
		var b := biomes[i]
		if b not in [5,9] and not (b == 6 and rng.randf() < 0.21) and not (b in [3,4] and rng.randf() < 0.045):
			continue
		var tile := Vector2i(i % grid.x, i / grid.x)
		var key := Vector3i(tile.x / 28, tile.y / 28, int(b in [6,9]))
		if not groves.has(key):
			groves[key] = []
		for j in (2 if b == 5 else 1):
			var p := (Vector2(tile) + Vector2(rng.randf()-0.5, rng.randf()-0.5)) * cell
			if occupied.has(Vector2i(p/2.0)):
				continue
			var basis := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.65, 1.26))
			groves[key].append(Transform3D(basis, point(p)))
	var trees := [Models.tree(false), Models.tree(true)]
	for key in groves:
		if groves[key].is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = trees[key.z]
		mm.instance_count = groves[key].size()
		for i in mm.instance_count:
			mm.set_instance_transform(i, groves[key][i])
			mm.set_instance_color(i, Color.WHITE.lerp(Color("a8ac83"), rng.randf()))
		var node := MultiMeshInstance3D.new()
		node.multimesh = mm
		add_child(node)


func place(id: String, kind: String, p: Vector2, color: Color, scale_factor: float, angle := 0.0, stride := 0.0) -> void:
	# Quantise the gait for a small shared mesh library across all parties.
	var frame := roundi(stride * 4.0) if kind in ["rider","pack","foot"] else 0
	var key := kind + color.to_html() + str(frame)
	if not meshes.has(key):
		meshes[key] = Models.make(kind, color, frame / 4.0)
	if not models.has(id):
		models[id] = Art.add(landscape, meshes[key])
	var instance: MeshInstance3D = models[id]
	if instance.mesh != meshes[key]:
		instance.mesh = meshes[key]
	visible_ids[id] = true
	var basis := Basis(Vector3.UP, angle) * Basis(Vector3.BACK, stride * 0.055)
	instance.transform = Transform3D(basis.scaled(Vector3.ONE * scale_factor), point(p) + Vector3.UP * absf(stride) * 0.13 * scale_factor)


func finish_frame() -> void:
	for id in models.keys():
		if not visible_ids.has(id):
			models[id].queue_free()
			models.erase(id)
	visible_ids.clear()
