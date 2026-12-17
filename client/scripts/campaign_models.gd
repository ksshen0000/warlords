extends RefCounted
## Shared campaign miniatures. Each model is a single vertex-coloured mesh.
const Art := preload("res://battle/scripts/art_mesh.gd")
const WOOD := Color("603925")
const TILE := Color("394043")
const STONE := Color("ac9677")
const PLASTER := Color("e0c598")


static func _ring(st: SurfaceTool, p: Vector3, r: float, top: float, h: float, n: int, c: Color) -> void:
	for i in n:
		var a := Vector3.RIGHT.rotated(Vector3.UP, TAU * i / n)
		var b := Vector3.RIGHT.rotated(Vector3.UP, TAU * (i+1) / n)
		var up := p + Vector3.UP * h
		Art.triangle(st, p + a*r, up + a*top, p + b*r, c)
		if top > 0:
			Art.triangle(st, p + b*r, up + a*top, up + b*top, c)
			Art.triangle(st, up, up + b*top, up + a*top, c)


static func tree(pine: bool) -> ArrayMesh:
	var st := Art.begin()
	_ring(st, Vector3.DOWN * 0.55, 0.18, 0.09, 2.2, 5, WOOD)
	if pine:
		for i in 3:
			_ring(st, Vector3.UP * (0.7 + i*0.93), 1.28-i*0.23, 0, 2.55-i*0.15, 7, Color("294839").lightened(i*0.055))
	else:
		for i in 3:
			var p := Vector3(0.68, 1.13+i*0.27, 0).rotated(Vector3.UP, i * 2.09)
			var green := Color("36572a").lightened(i * 0.048)
			_ring(st, p, 0.57, 1.15, 0.96, 6, green)
			_ring(st, p + Vector3.UP * 0.96, 1.15, 0.45, 1.17, 6, green.lightened(0.065))
	return st.commit()


static func _hall(st: SurfaceTool, p: Vector3, w: float, roof: Color) -> void:
	Art.box(st, Vector3(1.6, 1.05, 1.32)*w, p + Vector3.UP*0.46*w, PLASTER)
	for x in [-0.7, 0.0, 0.7]:
		Art.box(st, Vector3(0.11, 1.0, 1.38)*w, p + Vector3(x,0.48,0)*w, WOOD)
	Art.box(st, Vector3(2.21,0.13,1.86)*w, p + Vector3.UP*w, WOOD)
	for side in [-1, 1]:
		Art.box(st, Vector3(2.16,0.15,1.10)*w, p + Vector3(0,1.28,side*0.46)*w, roof, Basis(Vector3.RIGHT, side*0.48))
		Art.box(st, Vector3(2.32,0.10,0.19)*w, p + Vector3(0,1.09,side*0.91)*w, roof.lightened(0.12))
	Art.box(st, Vector3(2.36,0.16,0.16)*w, p + Vector3.UP*1.56*w, roof.lightened(0.19))


static func _banner(st: SurfaceTool, p: Vector3, c: Color, k: float) -> void:
	Art.box(st, Vector3(.09,3.6,.09)*k, p + Vector3.UP*1.8*k, WOOD)
	Art.box(st, Vector3(1.62,1.07,.07)*k, p + Vector3(.81,2.98,0)*k, c)
	Art.box(st, Vector3(1.65,.10,.09)*k, p + Vector3(.81,3.47,0)*k, Color("f3cd77"))
	Art.box(st, Vector3(.45,.45,.10)*k, p + Vector3(.71,2.97,0)*k, Color("ffedbd"), Basis(Vector3.BACK, PI/4))


static func _fort(st: SurfaceTool, town: bool, c: Color) -> void:
	Art.box(st, Vector3(9.8,2.7,8.2), Vector3(0,-1.22,0), STONE.darkened(.24))
	for side in [-1,1]:
		Art.box(st, Vector3(.72,2.3,8.0), Vector3(4.5*side,.96,0), STONE)
		Art.box(st, Vector3(9.3,2.3,.72), Vector3(0,.96,3.7*side), STONE)
		for i in 11:
			Art.box(st, Vector3(.45,.44,.69), Vector3((i-5)*.83,2.24,3.7*side), PLASTER)
			Art.box(st, Vector3(.69,.44,.38), Vector3(4.5*side,2.24,(i-5)*.68), PLASTER)
		for z in [-3.7,3.7]:
			var corner := Vector3(4.45*side,0,z)
			Art.box(st, Vector3(1.76,3.8,1.76), corner + Vector3.UP*.85, STONE)
			_hall(st, corner + Vector3.UP*2.75, 1.12, TILE)
		Art.box(st, Vector3(1.45,1.98,.23), Vector3(0,.96,side*4.08), Color("38271f"))
		_hall(st, Vector3(0,2.22,side*3.7), 1.34, TILE)
		for z in [-1.9,0.4,2.2]:
			_hall(st, Vector3(side*2.83,.15,z), 1.0, Color("704535") if town else TILE)
	_hall(st, Vector3(0,.16,-.7), 2.28, TILE)
	if town:
		_hall(st, Vector3(0,3.2,-.7), 1.72, Color("85412b"))
		_hall(st, Vector3(0,5.51,-.7), 1.22, TILE)
	_banner(st, Vector3(3.65,2.4,3.63), c, 1.55)


static func _man(st: SurfaceTool, p: Vector3, c: Color) -> void:
	_ring(st, p, .53, .4, 1.02, 7, c)
	Art.box(st, Vector3(.55,.55,.56), p + Vector3.UP*1.26, Color("d19869"))
	_ring(st, p + Vector3.UP*1.45, .48, .19, .42, 8, TILE)
	Art.box(st, Vector3(.24,.74,.24), p + Vector3.UP*2.06, c)


static func make(kind: String, c: Color, gait := 0.0) -> ArrayMesh:
	var st := Art.begin()
	match kind:
		"town", "castle":
			_fort(st, kind == "town", c)
		"village", "ruin":
			for i in 5:
				var p := Vector3(1.93,0,0).rotated(Vector3.UP, i*TAU/5)
				_hall(st, p, .87 if kind == "village" else .53, Color("935c38") if kind == "village" else TILE)
		"hideout":
			for i in 3:
				_ring(st, Vector3(1.5,0,0).rotated(Vector3.UP,i*TAU/3),1.3,0,2.5,6,Color("834733"))
		"bridge":
			for i in range(-5,6):
				Art.box(st,Vector3(1.25,.75,4.5),Vector3(1.75*i,.24,0),WOOD)
			Art.box(st,Vector3(20,.48,2.14),Vector3.UP*.79,STONE)
			for side in [-1,1]:
				Art.box(st,Vector3(20,.18,.16),Vector3(0,1.44,side),WOOD)
				for i in range(-5,6):
					Art.box(st,Vector3(.22,.7,.22),Vector3(i*1.92,1.2,side),WOOD)
		"boat":
			Art.box(st, Vector3(4.6,.74,1.7), Vector3.UP*.24, WOOD)
			for side in [-1,1]:
				Art.box(st, Vector3(1.18,.69,1.52), Vector3(side*2.62,.43,0), WOOD, Basis(Vector3.BACK,side*.35))
				Art.box(st, Vector3(4.7,.25,.15), Vector3(0,.68,side*.8), STONE)
			Art.box(st, Vector3(.12,4,.12), Vector3.UP*2, WOOD)
			Art.box(st, Vector3(2.7,2.25,.12), Vector3.UP*2.7, PLASTER)
			for i in 5:
				Art.box(st,Vector3(2.92,.075,.18),Vector3.UP*(1.65+i*.53),WOOD)
		"foot":
			for i in 3:
				var p := Vector3(i-1,.88,i%2)
				for side in [-1,1]:
					var leg := Basis(Vector3.BACK, side * gait * .52)
					Art.box(st,Vector3(.24,.91,.21),p+Vector3(0,0,side*.15)+leg*Vector3.DOWN*.45,WOOD,leg)
				_man(st,p,c)
		_:
			var coat := Color("784328")
			Art.box(st, Vector3(2.68,1.04,1.03), Vector3(0,1.83,0),coat)
			for x in [-1.01,.96]:
				for z in [-.34,.34]:
					var hip := Vector3(x,1.59,z)
					var swing := gait * signf(x*z)
					var leg := Basis(Vector3.BACK, x*.1 + swing*.46)
					Art.box(st, Vector3(.28,1.58,.28), hip + leg * Vector3.DOWN*.79, WOOD, leg)
					Art.box(st, Vector3(.37,.22,.31), hip + leg * Vector3.DOWN*1.51, TILE, leg)
			Art.box(st,Vector3(.77,1.62,.82),Vector3(1.31,2.43,0),coat,Basis(Vector3.BACK,-.48))
			Art.box(st,Vector3(1.05,.66,.74),Vector3(1.99,2.91,0),coat,Basis(Vector3.BACK,-.25))
			Art.box(st,Vector3(.37,1.76,.38),Vector3(-1.58,1.37,0),TILE,Basis(Vector3.BACK,-.32))
			Art.box(st,Vector3(1.25,.53,1.23),Vector3(0,2.13,0),c)
			if kind == "pack":
				Art.box(st,Vector3(1.48,1.1,1.62),Vector3(0,2.43,0),PLASTER)
				return st.commit()
			_man(st,Vector3(0,2.35,0),c)
			_banner(st,Vector3(-.69,2.08,0),c,1.2)
	return st.commit()
