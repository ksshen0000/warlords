class_name BattleField
extends Node3D
## The battlefield: a square heightmap (mesh + collision) coloured by the campaign terrain type,
## optional trees, sky and sun. Also answers height queries (arrows, camera, spawning).

const Art := preload("res://battle/scripts/art_mesh.gd")
const RES := 96                       # cells per side

const LOOKS := {
	# terrain: [low colour, high colour, hill amplitude (m), tree count]
	"plains": [Color("4f6b2c"), Color("72763f"), 4.0, 12],
	"meadow": [Color("4a6e2e"), Color("6a7d3e"), 3.0, 20],
	"steppe": [Color("7f7d44"), Color("9a8a55"), 2.5, 0],
	"hills": [Color("516631"), Color("7d7350"), 13.0, 25],
	"forest": [Color("3c5626"), Color("556436"), 6.0, 140],
	"taiga": [Color("566f45"), Color("8d9481"), 7.0, 110],
	"desert": [Color("c9a96a"), Color("dcc28a"), 5.0, 0],
	"dunes": [Color("cfa766"), Color("e2c48c"), 9.0, 0],
	"snow": [Color("d8dde0"), Color("f2f4f5"), 6.0, 15],
	"marsh": [Color("5d7a4a"), Color("6f8a5a"), 1.5, 25],
	"mountain": [Color("6f7a52"), Color("8e8a7a"), 18.0, 18],
}

var size := 300.0
var heights := PackedFloat32Array()
var trees: Array = []                 # [Vector3 pos, radius] for steering around them
var _tree_grid := {}                  # Vector2i cell (8 m) -> [tree]
var terrain := "plains"
static var _cloud_map: ImageTexture

# ---- siege works (setup["siege"]): a straight town wall across the field, scaling ladders leaning on its
# outer face, stone stairs down into the town. Everything is measured in "u" = depth towards the town
# (u = z * sd; the town lies at u > BACK). Heights are folded into height_at(), so soldiers stand on the
# wall walk, climb the ladders, and arrows stick in the wall face, with no extra physics.
var siege := {}                       # {} = open field; else {sd, h, ladders: [x], stairs: [x]}
const W_FRONT := 18.0                 # outer face of the wall
const W_BACK := 23.0                  # inner face (wall walk is 5 m wide)
const LADDER_LEN := 8.0               # horizontal run of a ladder (it ends on the wall walk)
const LADDER_HALF := 1.3              # half width
const STAIR_LEN := 9.0

# ---- a walkable town, castle or village (setup["town"]); see town.gd
var town := {}                        # {} = none; else {kind, radius, layout: TownLayout, roof: Color}


# ---- a fight on the water (setup["river"]): your hired boat (boat 0, side 0) with the river pirates'
# skiffs lashed along its near side (boats 1.., side 1). Only the decks can be stood on; between and around
# them is the river. Like the siege works, the decks are folded into height_at(): nobody walks off an edge
# (MAX_DROP) except you, and a man in the water swims slowly, drowns by degrees, and can climb back aboard.
var river := {}                       # {} = none; else {boats: [{cx, cz, hl, hw, taper, deck, side}], cabin: Rect2}
const WATER_STAND := -1.25            # where a man in the river "stands" (treading water, head above it)
const RIVER_BED := -3.2
const RIVER_HALF := 82.0              # open water out to here (z); the banks rise beyond

# ---- a bandit hideout (setup["hideout"]): campfires with tents round them, from the outskirts in to the
# leader's camp (the last). The bands are posted round these fires (see Battle._camp_fill).
var camp: Array = []                  # [Vector3] fire positions; [] = no camp


## Call before build(): one hired boat and `skiffs` (1..3) pirate skiffs alongside it.
func set_river(cfg: Dictionary) -> void:
	var n := clampi(int(cfg.get("skiffs", 2)), 1, 3)
	var boats: Array = [{"cx": 0.0, "cz": 3.6, "hl": 13.0, "hw": 3.0, "taper": 3.2, "deck": 1.4, "side": 0}]
	var xs: Array = [[0.0], [-6.6, 6.6], [-13.0, 0.0, 13.0]][n - 1]
	for x in xs:
		boats.append({"cx": float(x), "cz": -1.4, "hl": 6.2, "hw": 2.0, "taper": 2.0, "deck": 1.1, "side": 1})
	# the boat's cabin aft (舱): a roofed box, cover from arrows, and a wall to fight around
	river = {"boats": boats, "cabin": Rect2(6.4, 3.6 - 1.9, 3.8, 3.8)}


## Half the beam of boat b at x (its ends narrow to a bow and a stern); -1 off its length.
func _beam(b: Dictionary, x: float) -> float:
	var dx := absf(x - float(b.cx))
	var hl: float = b.hl
	if dx > hl:
		return -1.0
	var straight := hl - float(b.taper)
	if dx <= straight:
		return b.hw
	return lerpf(float(b.hw), float(b.hw) * 0.35, (dx - straight) / float(b.taper))


## Which boat's deck (x, z) is on, or -1 in the water.
func boat_at(x: float, z: float) -> int:
	var boats: Array = river.boats
	for i in boats.size():
		var w := _beam(boats[i], x)
		if w > 0.0 and absf(z - float(boats[i].cz)) <= w:
			return i
	return -1


func _river_h(x: float, z: float) -> float:
	var i := boat_at(x, z)
	if i < 0:
		return WATER_STAND
	var c: Rect2 = river.cabin
	if i == 0 and c.has_point(Vector2(x, z)):
		return float(river.boats[0].deck) + 2.3
	return river.boats[i].deck


## In the water (overboard)?
func in_water(p: Vector3) -> bool:
	return not river.is_empty() and boat_at(p.x, p.z) < 0


## How far p is from the edge of the deck it stands on (0 in the water).
func deck_edge(p: Vector3) -> float:
	var i := boat_at(p.x, p.z)
	if i < 0:
		return 0.0
	var b: Dictionary = river.boats[i]
	var w := _beam(b, p.x)
	return minf(w - absf(p.z - float(b.cz)), float(b.hl) - absf(p.x - float(b.cx)))


## Where the skiff k lies against the boat: the x span both share, and the seam's z.
func _seam(k: int) -> Array:
	var m: Dictionary = river.boats[0]
	var b: Dictionary = river.boats[k]
	var lo := maxf(float(b.cx) - float(b.hl) + float(b.taper), float(m.cx) - float(m.hl) + float(m.taper))
	var hi := minf(float(b.cx) + float(b.hl) - float(b.taper), float(m.cx) + float(m.hl) - float(m.taper))
	return [lo, hi, float(m.cz) - float(m.hw)]


func _deck_pt(x: float, z: float) -> Vector3:
	return Vector3(x, height_at(x, z), z)


## On the water: from one boat to another by way of the seam where they are lashed together.
func _river_way(from: Vector3, to: Vector3) -> Vector3:
	var bf := boat_at(from.x, from.z)
	var bt := boat_at(to.x, to.z)
	if bf < 0 or bt < 0 or bf == bt:
		return to
	var k := bt if bf == 0 else bf
	var sm := _seam(k)
	var x := clampf(lerpf(from.x, to.x, 0.3), float(sm[0]) + 0.6, float(sm[1]) - 0.6)
	var zc: float = sm[2]
	var near := 0.75 if bf == 0 else -0.75          # this side of the seam
	var pt := _deck_pt(x, zc + near)
	if Vector2(from.x - pt.x, from.z - pt.z).length() < 0.9:
		return _deck_pt(x, zc - near * 1.4)       # step across onto the other deck
	return pt


## The k-th place to stand on side s's decks at the start (the boat for you, the skiffs for them).
func deck_spot(s: int, k: int) -> Vector3:
	var boats: Array = river.boats
	if s == 0:
		var m: Dictionary = boats[0]
		var zs := [1.1, 0.0, 2.1, -1.0]           # from the far rail in towards the seam
		var spots: Array = []
		for j in 19:
			var x := float(m.cx) + (ceilf(j / 2.0) * (1.0 if j % 2 == 1 else -1.0)) * 1.05
			for dz in zs:
				var p := _deck_pt(x, float(m.cz) + float(dz))
				if absf(p.y - float(m.deck)) < 0.01:
					spots.append(p)
		return spots[k % spots.size()]
	var n := boats.size() - 1
	var b: Dictionary = boats[1 + k % n]
	var j := k / n
	var col := j % 3
	var row := (j / 3) % 9
	var x2 := float(b.cx) + (ceilf(row / 2.0) * (1.0 if row % 2 == 1 else -1.0)) * 1.0
	return _deck_pt(x2, float(b.cz) + (col - 1) * 1.05)


## Somewhere on side s's own decks, nearest to p (formation slots that would lie in the river).
func onto_deck(p: Vector3, s: int) -> Vector3:
	var i := boat_at(p.x, p.z)
	if i >= 0:
		return _deck_pt(p.x, p.z)
	var best := p
	var bd := INF
	for b: Dictionary in river.boats:
		if int(b.side) != s:
			continue
		var straight := float(b.hl) - float(b.taper)
		var q := Vector3(clampf(p.x, float(b.cx) - straight, float(b.cx) + straight), 0.0,
			clampf(p.z, float(b.cz) - float(b.hw) + 0.5, float(b.cz) + float(b.hw) - 0.5))
		var d := Vector2(q.x - p.x, q.z - p.z).length()
		if d < bd:
			bd = d
			best = q
	return _deck_pt(best.x, best.z)


## Where a man flees to: over his own boat's far side into the river.
func river_flee(p: Vector3, s: int) -> Vector3:
	var q := onto_deck(p, s)
	return Vector3(q.x, q.y, q.z + (8.0 if s == 0 else -8.0))


## The river and the boats: water out to the horizon between the banks, your boat (a plank-decked
## river junk with a matting sail and a cabin aft) and the pirates' low skiffs lashed alongside.
func _build_river() -> void:
	var boats: Array = river.boats
	# the mast is a post to steer round, like a tree
	var m0: Dictionary = boats[0]
	var mast := Vector3(float(m0.cx) - 2.0, float(m0.deck), float(m0.cz))
	var tr := [mast, 0.35]
	trees.append(tr)
	var ck := Vector2i(floori(mast.x / 8.0), floori(mast.z / 8.0))
	if not _tree_grid.has(ck):
		_tree_grid[ck] = []
	_tree_grid[ck].append(tr)
	if DisplayServer.get_name() == "headless":
		return
	# water
	var water := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(size * 3.0, (RIVER_HALF + 30.0) * 2.0)
	pm.subdivide_width = 0
	water.mesh = pm
	var wm := ShaderMaterial.new()
	wm.shader = _water_shader()
	water.material_override = wm
	water.position = Vector3(0, -0.02, 0)
	add_child(water)
	# hulls
	var plank: StandardMaterial3D = TownLayout.tex_mat("planks", Color("9a7a55"), 1.0).duplicate()
	var plank_dark: StandardMaterial3D = TownLayout.tex_mat("planks", Color("5e4630"), 1.0).duplicate()
	plank.cull_mode = BaseMaterial3D.CULL_DISABLED
	plank_dark.cull_mode = BaseMaterial3D.CULL_DISABLED
	for i in boats.size():
		var b: Dictionary = boats[i]
		var deck_st := SurfaceTool.new()
		deck_st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var hull_st := SurfaceTool.new()
		hull_st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var y: float = b.deck
		var bottom := -0.55
		var n := 24
		var hl: float = b.hl
		var cx: float = b.cx
		var cz: float = b.cz
		for k in n:
			var x0 := cx - hl + 2.0 * hl * k / n
			var x1 := cx - hl + 2.0 * hl * (k + 1) / n
			var w0 := _beam(b, x0 + 0.001 if k == 0 else x0)
			var w1 := _beam(b, x1 - 0.001 if k == n - 1 else x1)
			# the ends sweep up a little (bow and stern), the deck stays level to walk on
			var r0 := 0.35 * pow(absf(x0 - cx) / hl, 4.0)
			var r1 := 0.35 * pow(absf(x1 - cx) / hl, 4.0)
			_tri(deck_st, Vector3(x0, y, cz - w0), Vector3(x1, y, cz - w1), Vector3(x1, y, cz + w1))
			_tri(deck_st, Vector3(x0, y, cz - w0), Vector3(x1, y, cz + w1), Vector3(x0, y, cz + w0))
			for sd in [-1.0, 1.0]:
				var a := Vector3(x0, y + 0.12 + r0, cz + sd * w0)
				var c := Vector3(x1, y + 0.12 + r1, cz + sd * w1)
				var a2 := Vector3(x0, bottom, cz + sd * w0 * 0.62)
				var c2 := Vector3(x1, bottom, cz + sd * w1 * 0.62)
				if sd > 0:
					_tri(hull_st, a, c, c2)
					_tri(hull_st, a, c2, a2)
				else:
					_tri(hull_st, a, c2, c)
					_tri(hull_st, a, a2, c2)
		# transoms at bow and stern
		for e in [-1.0, 1.0]:
			var xe: float = cx + float(e) * (hl - 0.001)
			var we := _beam(b, xe)
			var re := 0.35
			var p1 := Vector3(xe, y + 0.12 + re, cz - we)
			var p2 := Vector3(xe, y + 0.12 + re, cz + we)
			var p3 := Vector3(xe, bottom, cz + we * 0.62)
			var p4 := Vector3(xe, bottom, cz - we * 0.62)
			if e > 0:
				_tri(hull_st, p1, p2, p3)
				_tri(hull_st, p1, p3, p4)
			else:
				_tri(hull_st, p1, p3, p2)
				_tri(hull_st, p1, p4, p3)
		deck_st.generate_normals()
		hull_st.generate_normals()
		deck_st.generate_tangents()
		var dm := MeshInstance3D.new()
		dm.mesh = deck_st.commit()
		dm.material_override = plank if i == 0 else plank_dark
		add_child(dm)
		var hm := MeshInstance3D.new()
		hm.mesh = hull_st.commit()
		var hull_mat := StandardMaterial3D.new()
		hull_mat.albedo_color = Color("4a3524") if i == 0 else Color("3a2c20")
		hull_mat.roughness = 0.9
		hull_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		hm.material_override = hull_mat
		add_child(hm)
	# fittings: rails on the far sides, the cabin, the mast and sail, oars on the skiffs
	var st := Art.begin()
	var wood := Color("6b4c30")
	var dark := Color("3e2d1e")
	var b0: Dictionary = boats[0]
	var y0: float = b0.deck
	var straight0 := float(b0.hl) - float(b0.taper)
	# the boat's rail along its far (+z) side and round the stern and bow
	var xs: Array = []
	var k2 := -float(b0.hl) + 0.4
	while k2 < float(b0.hl) - 0.4:
		xs.append(k2)
		k2 += 1.2
	for x in xs:
		var w := _beam(b0, x)
		Art.box(st, Vector3(0.1, 0.55, 0.1), Vector3(x, y0 + 0.28, float(b0.cz) + w - 0.05), dark)
		if absf(x) > straight0:
			Art.box(st, Vector3(0.1, 0.55, 0.1), Vector3(x, y0 + 0.28, float(b0.cz) - w + 0.05), dark)
	Art.box(st, Vector3(2.0 * float(b0.hl) - 0.8, 0.08, 0.12), Vector3(float(b0.cx), y0 + 0.56, float(b0.cz) + float(b0.hw) - 0.05), wood)
	# the cabin: plank walls, a curved matting roof
	var c: Rect2 = river.cabin
	var cc := c.get_center()
	Art.box(st, Vector3(c.size.x, 2.0, c.size.y), Vector3(cc.x, y0 + 1.0, cc.y), Color("7a5a3a"))
	for j in 6:
		var t := float(j) / 5.0
		var zz := c.position.y + t * c.size.y
		var lift := sin(t * PI) * 0.45
		Art.box(st, Vector3(c.size.x + 0.5, 0.08, c.size.y / 5.0 + 0.08), Vector3(cc.x, y0 + 2.05 + lift, zz), Color("8a7448"))
	Art.box(st, Vector3(0.06, 1.3, 0.9), Vector3(c.position.x - 0.01, y0 + 0.75, cc.y), Color("2a1e14"))   # the cabin door
	# the stern sweep (舵) and a lantern post
	Art.box(st, Vector3(3.2, 0.12, 0.16), Vector3(float(b0.cx) + float(b0.hl) + 1.0, y0 + 0.4, float(b0.cz)), wood,
		Basis(Vector3.FORWARD, -0.35))
	# mast and the battened matting sail, furled half-way
	Art.box(st, Vector3(0.28, 10.0, 0.28), mast + Vector3(0, 5.0, 0), dark)
	for j in 7:
		var yy := mast.y + 4.2 + j * 0.75
		Art.box(st, Vector3(5.2 - j * 0.15, 0.7, 0.05), Vector3(mast.x + 0.4, yy, mast.z + 0.12), Color("b89a68").darkened(0.06 * (j % 2)))
		Art.box(st, Vector3(5.4 - j * 0.15, 0.07, 0.09), Vector3(mast.x + 0.4, yy + 0.36, mast.z + 0.15), dark)
	# rigging lines down to the rails
	for zz in [-2.6, 2.6]:
		var top := mast + Vector3(0, 9.6, 0)
		var foot := Vector3(mast.x, y0 + 0.5, float(b0.cz) + zz)
		var d := foot - top
		Art.box(st, Vector3(0.03, d.length(), 0.03), (top + foot) * 0.5, Color("2c2418"), Basis(Vector3.RIGHT, atan2(d.z, -d.y)))
	# a few bales and jars on deck: travellers' goods
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	for j in 5:
		var x := float(b0.cx) - straight0 + rng.randf_range(0.5, 4.5)
		var z := float(b0.cz) + float(b0.hw) - 0.55
		if j % 2 == 0:
			Art.box(st, Vector3(0.8, 0.55, 0.6), Vector3(x + j * 1.3, y0 + 0.28, z), Color("a68a5a"))
		else:
			Art.box(st, Vector3(0.42, 0.6, 0.42), Vector3(x + j * 1.3, y0 + 0.3, z), Color("5d4a36"))
	# the skiffs: oars out on the far side, a low rail, grappling lines to the boat
	for i in range(1, boats.size()):
		var b: Dictionary = boats[i]
		var y: float = b.deck
		var far := float(b.cz) - float(b.hw)
		for j in 5:
			var x := float(b.cx) - 3.2 + j * 1.6
			Art.box(st, Vector3(0.08, 0.08, 3.4), Vector3(x, y - 0.25, far - 1.2), wood, Basis(Vector3.RIGHT, -0.3))
			Art.box(st, Vector3(0.1, 0.35, 0.1), Vector3(x + 0.8, y + 0.18, far + 0.06), dark)
		Art.box(st, Vector3(2.0 * float(b.hl) - 4.2, 0.07, 0.1), Vector3(float(b.cx), y + 0.35, far + 0.06), wood)
		for j in 2:
			var x: float = float(b.cx) + (j * 2 - 1) * 2.5
			var a := Vector3(x, y + 0.3, float(b.cz) + float(b.hw) - 0.3)
			var e := Vector3(x + 0.3, y0 + 0.3, a.z + 1.0)
			var d := e - a
			Art.box(st, Vector3(0.04, 0.04, d.length()), (a + e) * 0.5, Color("2c2418"), Basis.looking_at(d, Vector3.UP))
	Art.add(self, st.commit())
	# reeds along the banks
	var reeds := Art.begin()
	var rr := RandomNumberGenerator.new()
	rr.seed = 913
	for j in 420:
		var x := rr.randf_range(-size * 0.75, size * 0.75)
		var zs := 1.0 if j % 2 == 0 else -1.0
		var z := zs * rr.randf_range(RIVER_HALF + 3.0, RIVER_HALF + 14.0)
		var hgt := rr.randf_range(0.8, 1.8)
		var g := maxf(terrain_at(x, z), -0.4)
		Art.box(reeds, Vector3(0.05, hgt, 0.05), Vector3(x, g + hgt * 0.5, z), Color("7d8a4a").darkened(rr.randf() * 0.3),
			Basis(Vector3.FORWARD, rr.randf_range(-0.2, 0.2)))
	Art.add(self, reeds.commit())


static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	for v: Vector3 in [a, b, c]:
		st.set_uv(Vector2(v.x, v.z) * 0.5 + Vector2(0, v.y * 0.5))
		st.add_vertex(v)


static var _wshader: Shader


static func _water_shader() -> Shader:
	if _wshader:
		return _wshader
	_wshader = Shader.new()
	_wshader.code = """
shader_type spatial;
render_mode cull_disabled;
uniform vec3 deep : source_color = vec3(0.17, 0.27, 0.25);
uniform vec3 shallow : source_color = vec3(0.33, 0.40, 0.31);
float h(vec2 p){ return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float n(vec2 p){ vec2 i = floor(p); vec2 f = fract(p); f = f*f*(3.0-2.0*f);
	return mix(mix(h(i), h(i+vec2(1,0)), f.x), mix(h(i+vec2(0,1)), h(i+vec2(1,1)), f.x), f.y); }
void fragment(){
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 p = wp.xz;
	float t = TIME;
	// the current runs along x: ripples drift downstream
	float a = n(p * 0.35 + vec2(t * 0.25, 0.0)) + 0.5 * n(p * 1.1 + vec2(t * 0.6, t * 0.1));
	float b = n(p * 0.35 + vec2(t * 0.25 + 0.7, 0.3)) + 0.5 * n(p * 1.1 + vec2(t * 0.6 + 0.4, t * 0.1));
	vec3 nw = normalize(vec3((a - b) * 0.35, 1.0, (n(p * 0.5 - vec2(0.0, t * 0.1)) - 0.5) * 0.35));
	NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	float edge = smoothstep(70.0, 90.0, abs(p.y));
	ALBEDO = mix(deep, shallow, edge * 0.7 + a * 0.08);
	ROUGHNESS = 0.32;
	METALLIC = 0.0;
	SPECULAR = 0.35;
}
"""
	return _wshader


## Call before build(): lay out a town / castle / village from its seed.
func set_town(cfg: Dictionary) -> void:
	var lay := TownLayout.new()
	lay.generate(str(cfg.get("kind", "town")), int(cfg.get("seed", 1)), int(cfg.get("walls", 2)))
	town = {"kind": lay.kind, "radius": lay.radius, "layout": lay, "roof": Color(str(cfg.get("roof", "#3f444c")))}


func town_at(x: float, z: float) -> float:
	return town.layout.height(x, z)


func _build_town() -> void:
	town.layout.build_visuals(self, terrain_at, town.roof)
const STAIR_HALF := 1.6


## Call before build(): defender_side spawns behind the wall; walls = the town's wall level (1..5).
func set_siege(defender_side: int, walls: int, ladders: int) -> void:
	var n := clampi(ladders, 2, 6)
	var lx: Array = []
	for i in n:
		lx.append((i - (n - 1) * 0.5) * 22.0)
	siege = {"sd": 1.0 if defender_side == 0 else -1.0, "h": clampf(5.0 + 0.6 * walls, 5.0, 8.5),
		"ladders": lx, "stairs": [-55.0, -18.0, 18.0, 55.0]}


func build(terrain_type: String, field_size: float, seed_value: int, night: bool) -> void:
	terrain = terrain_type if LOOKS.has(terrain_type) else "plains"
	size = field_size
	var look: Array = LOOKS[terrain]
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = 0.012
	noise.fractal_octaves = 4
	heights.resize((RES + 1) * (RES + 1))
	var amp: float = look[2]
	for j in RES + 1:
		for i in RES + 1:
			var x := (float(i) / RES - 0.5) * size
			var z := (float(j) / RES - 0.5) * size
			var h := noise.get_noise_2d(x, z) * amp
			# the two armies' deployment lines are a little flatter
			var flat := clampf(1.0 - absf(absf(z) - 55.0) / 40.0, 0.0, 1.0) * 0.5
			if not town.is_empty():
				# a town or village sits on level ground; the hills rise beyond it
				var r := Vector2(x, z).length()
				flat = clampf((float(town.radius) + 25.0 - r) / 25.0, 0.0, 1.0)
				h *= 1.0 - flat
				flat = 0.0
			elif not river.is_empty():
				# the river: a muddy bed under the water, banks rising beyond RIVER_HALF
				var k := smoothstep(RIVER_HALF, RIVER_HALF + 24.0, absf(z))
				h = lerpf(RIVER_BED + h * 0.15, 1.2 + absf(h) * 0.6, k)
				flat = 0.0
			elif not siege.is_empty():
				# level ground before the wall and in the town (blend in from 40 m outside)
				var u := z * float(siege.sd)
				flat = maxf(flat, clampf((u + 40.0) / 30.0, 0.0, 1.0))
				h *= 1.0 - flat
				flat = 0.0
			heights[j * (RES + 1) + i] = h * (1.0 - flat)
	if DisplayServer.get_name() != "headless":
		_build_mesh(look, seed_value)
	_build_collision()
	if not siege.is_empty():
		_build_siege_works()
	if not town.is_empty():
		_build_town()
	if not river.is_empty():
		_build_river()
	if not camp.is_empty():
		_build_camp(seed_value)
	_build_trees(int(look[3]) if siege.is_empty() and town.is_empty() else (6 if town.get("kind", "") == "village" else 0), seed_value)
	if DisplayServer.get_name() != "headless":
		_build_env(night, seed_value)


func height_at(x: float, z: float) -> float:
	if not river.is_empty():
		return _river_h(x, z)
	var g := terrain_at(x, z)
	if siege.is_empty() and town.is_empty():
		return g
	return g + works_at(x, z)


## Siege works or a town: heights that block walking (see Agent kinematics).
func has_works() -> bool:
	return not siege.is_empty() or not town.is_empty() or not river.is_empty()


## Height of the siege works above the ground at (x, z): wall walk, ladders, stairs.
func works_at(x: float, z: float) -> float:
	if not town.is_empty():
		return town_at(x, z)
	var u := z * float(siege.sd)
	var h: float = siege.h
	if u >= W_FRONT and u <= W_BACK:
		return h
	if u < W_FRONT and u > W_FRONT - LADDER_LEN:
		for lx in siege.ladders:
			if absf(x - lx) <= LADDER_HALF:
				return h * (u - (W_FRONT - LADDER_LEN)) / LADDER_LEN
	elif u > W_BACK and u < W_BACK + STAIR_LEN:
		for sx in siege.stairs:
			if absf(x - sx) <= STAIR_HALF:
				return h * (1.0 - (u - W_BACK) / STAIR_LEN)
	return 0.0


const MERLON_STEP := 2.0
const MERLON_W := 1.3
const MERLON_H := 1.15


func _merlon_at(x: float) -> bool:
	for lx in siege.ladders:
		if absf(x - lx) < LADDER_HALF + 0.6 + MERLON_W * 0.5:
			return false
	var k := (x - (-size * 0.5 + 1.0)) / MERLON_STEP
	return absf(k - roundf(k)) * MERLON_STEP < MERLON_W * 0.5


## Does the arrow path p0 -> p1 cross a merlon on the outer edge of the wall?
func merlon_hit(p0: Vector3, p1: Vector3) -> bool:
	var sd: float = siege.sd
	var plane := W_FRONT + 0.25
	var u0 := p0.z * sd
	var u1 := p1.z * sd
	if (u0 - plane) * (u1 - plane) > 0.0 or absf(u1 - u0) < 1e-5:
		return false
	var t := (plane - u0) / (u1 - u0)
	var c := p0.lerp(p1, t)
	var h: float = siege.h
	return c.y >= h and c.y <= h + MERLON_H and _merlon_at(c.x)


## On a scaling ladder (slow going, one man at a time)?
func on_ladder(p: Vector3) -> bool:
	if siege.is_empty():
		return false
	var u := p.z * float(siege.sd)
	return u < W_FRONT and u > W_FRONT - LADDER_LEN and works_at(p.x, p.z) > 0.05


## Which level a point is on: 0 = outside the wall, 1 = up on the wall (or the upper half of a ladder or
## stair), 2 = inside the town. Without siege works everything is 0.
func level(p: Vector3) -> int:
	if siege.is_empty():
		return 0
	var u := p.z * float(siege.sd)
	if u < W_FRONT:
		if u > W_FRONT - LADDER_LEN * 0.5:
			for lx: float in siege.ladders:
				if absf(p.x - lx) <= LADDER_HALF:
					return 1
		return 0
	if u <= W_BACK:
		return 1
	if u < W_BACK + STAIR_LEN * 0.5:
		for sx: float in siege.stairs:
			if absf(p.x - sx) <= STAIR_HALF:
				return 1
	return 2


func _wpt(x: float, u: float) -> Vector3:
	var z := u * float(siege.sd)
	return Vector3(x, height_at(x, z), z)


func _nearest(xs: Array, x: float) -> float:
	var best: float = xs[0]
	for v in xs:
		if absf(v - x) < absf(best - x):
			best = v
	return best


## Where to walk next on the way from `from` to `to` (siege works: up and down the ladders and stairs,
## never off the side of one). Same point back when the way is open.
func waypoint(from: Vector3, to: Vector3) -> Vector3:
	if not river.is_empty():
		return _river_way(from, to)
	if siege.is_empty():
		return to
	var lf := level(from)
	var lt := level(to)
	var u := from.z * float(siege.sd)
	var w := works_at(from.x, from.z)
	# on a ladder or a stair: keep straight along it to the end that leads the right way
	if u < W_FRONT and w > 0.05:
		var lx := _nearest(siege.ladders, from.x)
		return _wpt(lx, W_FRONT + 1.2) if lt != 0 else _wpt(lx, W_FRONT - LADDER_LEN - 1.5)
	if u > W_BACK and w > 0.05:
		var sx := _nearest(siege.stairs, from.x)
		return _wpt(sx, W_BACK - 1.2) if lt != 2 else _wpt(sx, W_BACK + STAIR_LEN + 1.5)
	if lf == lt:
		return to
	if lf == 0:
		var lx := _nearest(siege.ladders, lerpf(from.x, to.x, 0.3))
		if absf(from.x - lx) < LADDER_HALF * 0.6 and u > W_FRONT - LADDER_LEN - 3.0:
			return _wpt(lx, W_FRONT + 1.2)
		return _wpt(lx, W_FRONT - LADDER_LEN - 1.5)
	if lf == 2:
		var sx := _nearest(siege.stairs, lerpf(from.x, to.x, 0.3))
		if absf(from.x - sx) < STAIR_HALF * 0.6 and u < W_BACK + STAIR_LEN + 3.0:
			return _wpt(sx, W_BACK - 1.2)
		return _wpt(sx, W_BACK + STAIR_LEN + 1.5)
	# up on the wall walk: along it to the top of a ladder (going out) or a stair (going in)
	if lt == 0:
		var lx := _nearest(siege.ladders, from.x)
		if absf(from.x - lx) < LADDER_HALF * 0.6:
			return _wpt(lx, W_FRONT - LADDER_LEN - 1.5)
		return _wpt(lx, W_FRONT + 0.8)
	var sx := _nearest(siege.stairs, from.x)
	if absf(from.x - sx) < STAIR_HALF * 0.6:
		return _wpt(sx, W_BACK + STAIR_LEN + 1.5)
	return _wpt(sx, W_BACK - 0.8)


## A point on the wall walk (for the defenders' posts): x along the wall, d = 0 outer edge .. 1 inner edge.
func wall_point(x: float, d: float) -> Vector3:
	return _wpt(x, lerpf(W_FRONT + 0.7, W_BACK - 0.7, d))


## A point in the town / outside at depth u (negative = outside).
func siege_point(x: float, u: float) -> Vector3:
	return _wpt(x, u)


func terrain_at(x: float, z: float) -> float:
	var fx := clampf((x / size + 0.5) * RES, 0.0, RES - 0.001)
	var fz := clampf((z / size + 0.5) * RES, 0.0, RES - 0.001)
	var i := int(fx)
	var j := int(fz)
	var tx := fx - i
	var tz := fz - j
	var w := RES + 1
	var h00 := heights[j * w + i]
	var h10 := heights[j * w + i + 1]
	var h01 := heights[(j + 1) * w + i]
	var h11 := heights[(j + 1) * w + i + 1]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), tz)


## trees within ~8 m of p
func trees_near(p: Vector3) -> Array:
	if _tree_grid.is_empty():
		return []
	var out: Array = []
	var k := Vector2i(floori(p.x / 8.0), floori(p.z / 8.0))
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			var c = _tree_grid.get(k + Vector2i(dx, dz))
			if c != null:
				out.append_array(c)
	return out


func _build_siege_works() -> void:
	var sd: float = siege.sd
	var h: float = siege.h
	# grey brick (CC0 textures, see client/assets/textures/CREDITS.md)
	var stone := TownLayout.tex_mat("brick", Color("8a8478"), 2.2, 1.0, 1.2)
	var stone_dark := TownLayout.tex_mat("brick", Color("6e695f"), 2.2, 1.0, 1.2)
	var wood := TownLayout.tex_mat("planks", Color("8a6a48"), 1.2)
	# the wall: one long block (sunk a little into the ground)
	var wall := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(size, h + 2.0, W_BACK - W_FRONT)
	wall.mesh = bm
	wall.material_override = stone
	wall.position = Vector3(0, (h + 2.0) * 0.5 - 2.0, (W_FRONT + W_BACK) * 0.5 * sd)
	add_child(wall)
	# battlements on the outer edge (gaps where the ladders come over)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var merlon := BoxMesh.new()
	merlon.size = Vector3(MERLON_W, MERLON_H, 0.5)
	mm.mesh = merlon
	var xs: Array[float] = []
	var x := -size * 0.5 + 1.0
	while x < size * 0.5 - 1.0:
		if _merlon_at(x):
			xs.append(x)
		x += MERLON_STEP
	mm.instance_count = xs.size()
	for i in xs.size():
		mm.set_instance_transform(i, Transform3D(Basis(), Vector3(xs[i], h + MERLON_H * 0.5, (W_FRONT + 0.25) * sd)))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = stone_dark
	add_child(mmi)
	# Stone trim is inset into the face so the ladder rungs still clear it.
	var trim := BoxMesh.new()
	trim.size = Vector3(size, 0.38, 0.23)
	Art.add(self, trim, Vector3(0, h - 0.55, (W_FRONT + 0.032) * sd)).material_override = stone_dark
	Art.add(self, trim, Vector3(0, 0.58, (W_FRONT + 0.032) * sd)).material_override = stone_dark
	var tower_roof := PrismMesh.new()
	tower_roof.size = Vector3(8.5, 3.5, 8.5)
	var tower_tiles := TownLayout.roof_mat(Color("4e535a"))
	# Roofed watchtowers frame the approach on both sides.
	for tx in [-110.0, -75.0, 75.0, 110.0]:
		var t := MeshInstance3D.new()
		var tb := BoxMesh.new()
		tb.size = Vector3(7.0, h + 6.0, 7.0)
		t.mesh = tb
		t.material_override = stone_dark
		t.position = Vector3(tx, (h + 6.0) * 0.5 - 2.0, (W_FRONT - 2.5) * sd)
		add_child(t)
		var roof_center := Vector3(tx, h + 4.0 + tower_roof.size.y * 0.5, t.position.z)
		Art.add(self, tower_roof, roof_center).material_override = tower_tiles
		var details := Art.begin()
		var beams := Color("584740")
		Art.box(details, Vector3(8.35, 0.24, 8.35), Vector3(tx, h + 3.91, t.position.z), beams)
		Art.box(details, Vector3(0.17, 0.16, 8.67), roof_center + Vector3(0, 1.71, 0), beams)
		var face_z := t.position.z - sd * 3.5
		for off in [-2.2, 2.2]:
			Art.box(details, Vector3(0.60, 1.28, 0.19), Vector3(tx + off, h + 2.30, face_z), beams)
			Art.box(details, Vector3(0.33, 1.05, 0.16), Vector3(tx + off, h + 2.30, face_z - sd * 0.054), Color("282b2c"))
		var cloth := Color("815045") if absf(tx) < 100.0 else Color("566976")
		var p := Vector3(tx, h + 1.39, face_z - sd * 0.13)
		Art.box(details, Vector3(1.03, 2.32, 0.069), p, cloth)
		Art.box(details, Vector3(1.44, 0.09, 0.11), p + Vector3.UP * 1.15, beams)
		Art.box(details, Vector3(0.72, 0.072, 0.081), p - Vector3.UP * 0.90, Color("b99d6b"))
		Art.add(self, details.commit())
	# scaling ladders: two rails and rungs from the foot to the top of the wall
	var rlen := sqrt(LADDER_LEN * LADDER_LEN + h * h)
	for lx in siege.ladders:
		var foot := Vector3(lx, 0.0, (W_FRONT - LADDER_LEN) * sd)
		var top := Vector3(lx, h, W_FRONT * sd)
		var mid := (foot + top) * 0.5
		var lb := Basis.looking_at((top - foot).normalized(), Vector3.UP)
		for side in [-1.0, 1.0]:
			var rail := MeshInstance3D.new()
			var rm := BoxMesh.new()
			rm.size = Vector3(0.12, 0.12, rlen + 0.8)
			rail.mesh = rm
			rail.material_override = wood
			rail.transform = Transform3D(lb, mid + Vector3(side * LADDER_HALF, 0.1, 0))
			add_child(rail)
		var rungs := MultiMesh.new()
		rungs.transform_format = MultiMesh.TRANSFORM_3D
		var rb := BoxMesh.new()
		rb.size = Vector3(LADDER_HALF * 2.0, 0.08, 0.12)
		rungs.mesh = rb
		var nr := int(rlen / 0.45)
		rungs.instance_count = nr
		for k in nr:
			rungs.set_instance_transform(k, Transform3D(lb, foot.lerp(top, (k + 0.5) / nr) + Vector3(0, 0.1, 0)))
		var ri := MultiMeshInstance3D.new()
		ri.multimesh = rungs
		ri.material_override = wood
		add_child(ri)
	# stairs down into the town: a sloping stone ramp with steps
	var slen := sqrt(STAIR_LEN * STAIR_LEN + h * h)
	for sx in siege.stairs:
		var top := Vector3(sx, h, W_BACK * sd)
		var foot := Vector3(sx, 0.0, (W_BACK + STAIR_LEN) * sd)
		var st := MeshInstance3D.new()
		var sb := BoxMesh.new()
		sb.size = Vector3(STAIR_HALF * 2.0, 0.6, slen)
		st.mesh = sb
		st.material_override = stone
		st.transform = Transform3D(Basis.looking_at((foot - top).normalized(), Vector3.UP), (top + foot) * 0.5 - Vector3(0, 0.3, 0))
		add_child(st)
	# a few houses in the town behind (for show)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var roofs := [TownLayout.roof_mat(Color("4a4f58")), TownLayout.roof_mat(Color("615845")),
		TownLayout.roof_mat(Color("71524b"))]
	var plaster := TownLayout.tex_mat("plaster", Color("e0d6c2"), 3.0)
	for k in 26:
		var hx := rng.randf_range(-size * 0.45, size * 0.45)
		var hu := rng.randf_range(W_BACK + STAIR_LEN + 42.0, size * 0.48)
		var hw := rng.randf_range(6.0, 11.0)
		var hd := rng.randf_range(5.0, 8.0)
		var hh := rng.randf_range(3.0, 4.5)
		var base := Vector3(hx, terrain_at(hx, hu * sd), hu * sd)
		var body := MeshInstance3D.new()
		var hb := BoxMesh.new()
		hb.size = Vector3(hw, hh, hd)
		body.mesh = hb
		body.material_override = plaster
		body.position = base + Vector3(0, hh * 0.5, 0)
		add_child(body)
		var r := MeshInstance3D.new()
		var pm := PrismMesh.new()
		pm.size = Vector3(hw + 1.0, 1.8, hd + 1.0)
		r.mesh = pm
		r.material_override = roofs[k % roofs.size()]
		r.position = base + Vector3(0, hh + 0.9, 0)
		add_child(r)


func ground(p: Vector3) -> Vector3:
	return Vector3(p.x, height_at(p.x, p.z), p.z)


## The heightmap keeps its original topology for collisions. The visible mesh shares vertices
## and uses smooth normals, plus world-scale UVs for soil, grass, sand and snow.
func _build_mesh(look: Array, seed_value: int) -> void:
	var width := RES + 1
	var count := width * width
	var cell := size / RES
	var points := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var masks := PackedColorArray()
	var indices := PackedInt32Array()
	points.resize(count)
	normals.resize(count)
	tangents.resize(count * 4)
	uvs.resize(count)
	masks.resize(count)
	indices.resize(RES * RES * 6)
	var patches := FastNoiseLite.new()
	patches.seed = 97
	patches.frequency = 0.063
	patches.fractal_octaves = 2
	var cover_amount: float = {"meadow": 0.79, "plains": 0.64, "steppe": 0.36, "hills": 0.61,
		"forest": 0.52, "taiga": 0.48, "marsh": 0.63, "mountain": 0.38}.get(terrain, 0.0)
	for j in width:
		var z := j * cell - size * 0.5
		for i in width:
			var x := i * cell - size * 0.5
			var k := j * width + i
			var dx := heights[j * width + mini(i + 1, RES)] - heights[j * width + maxi(i - 1, 0)]
			var dz := heights[mini(j + 1, RES) * width + i] - heights[maxi(j - 1, 0) * width + i]
			var tangent := Vector3(cell * 2.0, dx, 0.0).normalized()
			points[k] = Vector3(x, heights[k], z)
			normals[k] = Vector3(-dx, cell * 2.0, -dz).normalized()
			tangents[k * 4] = tangent.x
			tangents[k * 4 + 1] = tangent.y
			tangents[k * 4 + 2] = tangent.z
			tangents[k * 4 + 3] = -1.0
			uvs[k] = Vector2(x, z)
			var patch := patches.get_noise_2d(x, z)
			var grass := clampf(cover_amount + patch * 1.18 - (1.0 - normals[k].y) * 1.8, 0.0, 1.0)
			masks[k] = Color(grass, clampf(0.55 + patch * 0.6, 0.0, 1.0), 0.0)
			if i < RES and j < RES:
				var f := (j * RES + i) * 6
				indices[f] = k
				indices[f + 1] = k + 1
				indices[f + 2] = k + width
				indices[f + 3] = k + 1
				indices[f + 4] = k + width + 1
				indices[f + 5] = k + width
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = masks
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var material := _ground_material(look, cover_amount > 0.0)
	mi.material_override = material
	add_child(mi)
	_build_horizon(material, patches, cover_amount, maxf(17.0, float(look[2]) * 2.8), seed_value)


## Continue the terrain beyond the four gameplay edges, joining the exact
## heightmap samples. Only the original square has collision.
func _build_horizon(material: ShaderMaterial, patches: FastNoiseLite, cover_amount: float,
		relief: float, seed_value: int) -> void:
	var hills := FastNoiseLite.new()
	hills.seed = seed_value + 2147
	hills.frequency = 0.0055
	hills.fractal_octaves = 3
	var edge := PackedVector2Array()
	var edge_heights := PackedFloat32Array()
	var width := RES + 1
	for side in 4:
		for i in RES:
			var t := float(i) / RES - 0.5
			match side:
				0:
					edge.append(Vector2(t, -0.5))
					edge_heights.append(heights[i])
				1:
					edge.append(Vector2(0.5, t))
					edge_heights.append(heights[i * width + RES])
				2:
					edge.append(Vector2(-t, 0.5))
					edge_heights.append(heights[RES * width + RES - i])
				3:
					edge.append(Vector2(-0.5, -t))
					edge_heights.append(heights[(RES - i) * width])
	var rings := [1.0, 1.16, 1.44, 1.87, 2.47, 3.3, 4.6]
	var points := PackedVector3Array()
	var tint := PackedColorArray()
	for radial: float in rings:
		var merge := smoothstep(1.0, 2.0, radial)
		var haze := smoothstep(1.0, 1.76, radial)
		for i in edge.size():
			var p := edge[i] * (size * radial)
			var ridge := hills.get_noise_2d(p.x, p.y) * relief + relief * 0.43
			points.append(Vector3(p.x, lerpf(edge_heights[i], ridge, merge), p.y))
			var patch := patches.get_noise_2d(p.x, p.y)
			tint.append(Color(clampf(cover_amount + patch * 1.18, 0.0, 1.0),
				clampf(0.55 + patch * 0.6, 0.0, 1.0), haze))
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	for ring in rings.size() - 1:
		for i in edge.size():
			var a := ring * edge.size() + i
			var b := ring * edge.size() + ((i + 1) % edge.size())
			var c := a + edge.size()
			var d := b + edge.size()
			for k in [a, c, b, b, c, d]:
				mesh.set_uv(Vector2(points[k].x, points[k].z))
				mesh.set_color(tint[k])
				mesh.add_vertex(points[k])
	mesh.index()
	mesh.generate_normals()
	mesh.generate_tangents()
	var backdrop := MeshInstance3D.new()
	backdrop.name = "DistantGround"
	backdrop.mesh = mesh.commit()
	backdrop.material_override = material
	backdrop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(backdrop)


func _ground_material(look: Array, blend_cover: bool) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://battle/scripts/ground.gdshader")
	var soil_texture := "earth"
	var soil_tint := Color("867054")
	var far_tint := Color("75867c")
	if terrain in ["desert", "dunes"]:
		soil_texture = "sand"
		soil_tint = look[0].lerp(look[1], 0.40)
		far_tint = Color("ac9270")
	elif terrain == "snow":
		soil_texture = "snow"
		soil_tint = Color("aabecb")
		far_tint = Color("9fb5c6")
		m.set_shader_parameter("exposure", 0.39)
	elif terrain in ["forest", "marsh", "taiga"]:
		soil_tint = Color("705f46")
	var dir := "res://assets/textures/%s/" % soil_texture
	m.set_shader_parameter("soil", load(dir + "albedo.jpg"))
	m.set_shader_parameter("relief", load(dir + "normal.jpg"))
	m.set_shader_parameter("cover", load("res://assets/textures/turf/albedo.jpg"))
	m.set_shader_parameter("cover_relief", load("res://assets/textures/turf/normal.jpg"))
	m.set_shader_parameter("soil_tint", soil_tint)
	m.set_shader_parameter("cover_tint", look[0].lerp(look[1], 0.5).lightened(0.09))
	m.set_shader_parameter("far_tint", far_tint)
	m.set_shader_parameter("blend_cover", blend_cover)
	m.set_shader_parameter("village", town.get("kind", "") == "village")
	return m


func _build_collision() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var hm := HeightMapShape3D.new()
	hm.map_width = RES + 1
	hm.map_depth = RES + 1
	hm.map_data = heights
	cs.shape = hm
	var cell := size / RES
	cs.scale = Vector3(cell, 1.0, cell)
	body.add_child(cs)
	add_child(body)


## Call before build(): a hideout's campfires (the last is the leader's).
func set_camp(spots: Array) -> void:
	camp = spots


func _near_camp(x: float, z: float, r: float) -> bool:
	for c: Vector3 in camp:
		if Vector2(c.x - x, c.z - z).length() < r:
			return true
	return false


## Tents round each fire (obstacles like trees), the fire itself, and a few logs to sit on.
func _build_camp(seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value + 313
	var show := DisplayServer.get_name() != "headless"
	var body := StaticBody3D.new()
	body.collision_layer = 1
	add_child(body)
	var canvas := StandardMaterial3D.new()
	canvas.albedo_color = Color("7d6c50")
	canvas.roughness = 0.95
	canvas.cull_mode = BaseMaterial3D.CULL_DISABLED
	var hide_mat := StandardMaterial3D.new()
	hide_mat.albedo_color = Color("5a4632")
	hide_mat.roughness = 0.95
	hide_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color("4a3524")
	var ember := StandardMaterial3D.new()
	ember.albedo_color = Color("ff8a2a")
	ember.emission_enabled = true
	ember.emission = Color("ff7a1a")
	ember.emission_energy_multiplier = 3.0
	for ci in camp.size():
		var c: Vector3 = ground(camp[ci])
		var lead := ci == camp.size() - 1
		var tents := 4 if lead else rng.randi_range(2, 3)
		var a0 := rng.randf_range(0.0, TAU)
		for k in tents:
			var ang := a0 + TAU * k / tents + rng.randf_range(-0.3, 0.3)
			var big := lead and k == 0
			var r := (8.5 if big else 6.5) + rng.randf_range(0.0, 1.0)
			var p := ground(c + Vector3(cos(ang), 0, sin(ang)) * r)
			var L := 4.2 if big else 3.0
			var W := 3.4 if big else 2.4
			var H := 2.6 if big else 1.8
			var yaw := -ang + PI * 0.5             # ridge runs round the fire, the door faces it
			for e in [-0.35, 0.35]:
				var tr := [p + Vector3(cos(ang + PI * 0.5), 0, sin(ang + PI * 0.5)) * L * e, W * 0.55]
				trees.append(tr)
				var ck := Vector2i(floori(tr[0].x / 8.0), floori(tr[0].z / 8.0))
				if not _tree_grid.has(ck):
					_tree_grid[ck] = []
				_tree_grid[ck].append(tr)
			var cs := CollisionShape3D.new()
			var bx := BoxShape3D.new()
			bx.size = Vector3(L, H * 0.8, W * 0.7)
			cs.shape = bx
			cs.position = p + Vector3(0, H * 0.4, 0)
			cs.rotation.y = yaw
			body.add_child(cs)
			if show:
				var st := SurfaceTool.new()
				st.begin(Mesh.PRIMITIVE_TRIANGLES)
				var hl := L * 0.5
				var hw := W * 0.5
				var r0 := Vector3(-hl, H, 0)
				var r1 := Vector3(hl, H, 0)
				for sd in [-1.0, 1.0]:
					var b0 := Vector3(-hl, 0, hw * sd)
					var b1 := Vector3(hl, 0, hw * sd)
					_tri(st, r0, b0, b1)
					_tri(st, r0, b1, r1)
				_tri(st, Vector3(hl, 0, -hw), Vector3(hl, 0, hw), r1)       # the back is closed; the door is open
				st.generate_normals()
				var mi := MeshInstance3D.new()
				mi.mesh = st.commit()
				mi.material_override = hide_mat if rng.randf() < 0.4 else canvas
				mi.position = p - Vector3(0, 0.05, 0)
				mi.rotation.y = yaw
				add_child(mi)
				var pole := MeshInstance3D.new()
				var pm := CylinderMesh.new()
				pm.top_radius = 0.04
				pm.bottom_radius = 0.05
				pm.height = H + 0.4
				pole.mesh = pm
				pole.material_override = wood
				pole.position = p + Vector3(0, (H + 0.4) * 0.5, 0)
				add_child(pole)
		if not show:
			continue
		# the fire: a ring of stones, crossed logs, embers and a flickering light
		for k in 8:
			var sa := TAU * k / 8.0
			var stone := MeshInstance3D.new()
			var sm := SphereMesh.new()
			sm.radius = 0.16
			sm.height = 0.2
			stone.mesh = sm
			var gm := StandardMaterial3D.new()
			gm.albedo_color = Color("6a665e")
			stone.material_override = gm
			stone.position = c + Vector3(cos(sa) * 0.75, 0.06, sin(sa) * 0.75)
			add_child(stone)
		for k in 3:
			var lg := MeshInstance3D.new()
			var lm := CylinderMesh.new()
			lm.top_radius = 0.07
			lm.bottom_radius = 0.08
			lm.height = 1.0
			lg.mesh = lm
			lg.material_override = wood
			lg.position = c + Vector3(0, 0.12, 0)
			lg.rotation = Vector3(PI * 0.5, TAU * k / 3.0, 0)
			add_child(lg)
		var glow := MeshInstance3D.new()
		var gsm := SphereMesh.new()
		gsm.radius = 0.32
		gsm.height = 0.36
		glow.mesh = gsm
		glow.material_override = ember
		glow.position = c + Vector3(0, 0.1, 0)
		add_child(glow)
		var light := OmniLight3D.new()
		light.light_color = Color("ff9a4a")
		light.light_energy = 2.2
		light.omni_range = 11.0
		light.position = c + Vector3(0, 1.0, 0)
		add_child(light)
		# logs to sit on round the fire
		for k in 2:
			var sa := a0 + PI * (0.25 + k)
			var seat := MeshInstance3D.new()
			var cm := CylinderMesh.new()
			cm.top_radius = 0.18
			cm.bottom_radius = 0.2
			cm.height = 1.8
			seat.mesh = cm
			seat.material_override = wood
			seat.position = ground(c + Vector3(cos(sa), 0, sin(sa)) * 2.0) + Vector3(0, 0.16, 0)
			seat.rotation = Vector3(0, -sa, PI * 0.5)
			add_child(seat)


func _build_trees(n: int, seed_value: int) -> void:
	if n <= 0:
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value + 99
	var placed: Array[Transform3D] = []
	var tries := 0
	while placed.size() < n and tries < n * 20:
		tries += 1
		var x := rng.randf_range(-size * 0.47, size * 0.47)
		var z := rng.randf_range(-size * 0.47, size * 0.47)
		# keep the deployment lines open
		if absf(absf(z) - 55.0) < 14.0 and absf(x) < 45.0 and river.is_empty():
			continue
		if not river.is_empty() and terrain_at(x, z) < 0.9:
			continue                      # no trees in the river
		if _near_camp(x, z, 10.0):
			continue                      # the camps are clearings
		var y := terrain_at(x, z) if not river.is_empty() else height_at(x, z)
		var s := rng.randf_range(0.8, 1.3)
		placed.append(Transform3D(Basis().scaled(Vector3(s, s, s)), Vector3(x, y, z)))
	var body := StaticBody3D.new()
	body.collision_layer = 1
	add_child(body)
	for t in placed:
		var s := t.basis.get_scale().x
		var cs := CollisionShape3D.new()
		var cyl := CylinderShape3D.new()
		cyl.radius = 0.35 * s
		cyl.height = 4.0
		cs.shape = cyl
		cs.position = t.origin + Vector3(0, 2.0, 0)
		body.add_child(cs)
		var tr := [t.origin, 0.6 * s]
		trees.append(tr)
		var ck := Vector2i(floori(t.origin.x / 8.0), floori(t.origin.z / 8.0))
		if not _tree_grid.has(ck):
			_tree_grid[ck] = []
		_tree_grid[ck].append(tr)
	if DisplayServer.get_name() != "headless" and not placed.is_empty():
		var conifer := terrain in ["taiga", "snow", "mountain"]
		var art := preload("res://battle/scripts/tree_art.gd")
		add_child(art.build(placed, conifer, terrain == "snow"))
		if terrain != "snow":
			var tufts: Array[Transform3D] = []
			var decor := RandomNumberGenerator.new()
			decor.seed = seed_value + 884
			for t in placed:
				for i in 19:
					var angle := decor.randf_range(0.0, TAU)
					var origin := t.origin + Vector3(cos(angle), 0, sin(angle)) * decor.randf_range(1.4, 6.0)
					var scale := decor.randf_range(0.62, 1.36)
					var at := ground(origin) if river.is_empty() else Vector3(origin.x, terrain_at(origin.x, origin.z), origin.z)
					if not river.is_empty() and at.y < 0.3:
						continue
					tufts.append(Transform3D(Basis(Vector3.UP, angle).scaled(Vector3.ONE * scale), at))
			add_child(art.understory(tufts))


func _build_env(night: bool, seed_value: int) -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	var sky := Sky.new()
	var sm := ShaderMaterial.new()
	sm.shader = preload("res://battle/scripts/field_sky.gdshader")
	if _cloud_map == null:
		var noise := FastNoiseLite.new()
		noise.frequency = 0.031
		noise.fractal_octaves = 4
		var cloud_image := noise.get_seamless_image(256, 256)
		cloud_image.generate_mipmaps()
		_cloud_map = ImageTexture.create_from_image(cloud_image)
	sm.set_shader_parameter("cloud_map", _cloud_map)
	sm.set_shader_parameter("cloud_shift", Vector2(fposmod(seed_value * 0.031, 1.0), fposmod(seed_value * 0.047, 1.0)))
	sm.set_shader_parameter("night", night)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sm.set_shader_parameter("light_dir", sun.transform.basis.z)
	if night:
		sm.set_shader_parameter("zenith", Color("0a152d"))
		sm.set_shader_parameter("horizon", Color("2e4262"))
		sm.set_shader_parameter("lower_air", Color("131b29"))
		sm.set_shader_parameter("cloud_top", Color("46516b"))
		sm.set_shader_parameter("cloud_base", Color("1e283c"))
		sm.set_shader_parameter("cloud_threshold", 0.56)
	else:
		var dry := terrain in ["desert", "dunes", "steppe"]
		sm.set_shader_parameter("zenith", Color("3873ae"))
		sm.set_shader_parameter("horizon", Color("d3d2be") if dry else Color("aec5d4"))
		sm.set_shader_parameter("lower_air", Color("c2c7c4"))
		sm.set_shader_parameter("cloud_top", Color("e7e8e0"))
		sm.set_shader_parameter("cloud_base", Color("9baab6"))
		sm.set_shader_parameter("cloud_threshold", 0.62 if dry else (0.42 if terrain in ["snow", "marsh"] else 0.48))
	sky.sky_material = sm
	e.background_mode = Environment.BG_SKY
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color("8796a8") if not night else Color("2a3550")
	e.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	e.ambient_light_energy = 0.45 if night else 0.52
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	e.tonemap_exposure = 1.0
	e.fog_enabled = true
	e.fog_light_color = Color("aab8c4") if not night else Color("1a2232")
	e.fog_density = 0.0032 if not night else 0.012
	e.fog_sky_affect = 0.16 if not night else 0.31
	env.environment = e
	add_child(env)
	sun.light_energy = 0.25 if night else 0.91
	sun.light_color = Color("9fb4ff") if night else Color("fff1d6")
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 120.0
	add_child(sun)
