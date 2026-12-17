shader_type spatial;
render_mode diffuse_lambert, specular_disabled;
uniform sampler2D heights : filter_linear, repeat_disable;
uniform sampler2D biomes : filter_nearest, repeat_disable;
uniform sampler2D channels : filter_linear, repeat_disable;
uniform sampler2D turf : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D earth : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 grid;
uniform vec3 sight = vec3(0.0);
varying vec3 ground;
varying float slope;

void vertex() {
	ground = VERTEX;
	slope = 1.0 - NORMAL.y;
}

vec3 zone(float code) {
	int b = int(code * 255.0 + 0.5);
	if (b == 2) return vec3(.77,.68,.46);
	if (b == 3) return vec3(.52,.55,.29);
	if (b == 4) return vec3(.38,.51,.265);
	if (b == 5 || b == 9) return vec3(.28,.43,.24);
	if (b == 6) return vec3(.39,.45,.24);
	if (b == 7) return vec3(.51,.49,.42);
	if (b == 8) return vec3(.88,.90,.91);
	if (b == 10 || b == 11) return vec3(.83,.68,.44);
	if (b == 12) return vec3(.59,.55,.32);
	if (b == 13) return vec3(.31,.43,.29);
	return vec3(.72,.66,.46);
}

void fragment() {
	vec2 p = ground.xz;
	vec2 uv = (UV * (grid - 1.0) + 0.5) / grid;
	float h = texture(heights, uv).r * 255.0;
	vec3 detail = texture(turf, p / 19.0).rgb;
	float grit = texture(earth, p / 8.0).r;
	float patch = texture(earth, p / 111.0).r;
	vec2 cell = uv * grid - 0.5 + (detail.rg - 0.45) * 0.9;
	vec2 base = (floor(cell) + 0.5) / grid;
	vec2 f = smoothstep(vec2(0.0), vec2(1.0), fract(cell));
	vec2 d = 1.0 / grid;
	vec3 soil = mix(mix(zone(texture(biomes, base).r), zone(texture(biomes, base + vec2(d.x,0)).r), f.x),
		mix(zone(texture(biomes, base + vec2(0,d.y)).r), zone(texture(biomes, base + d).r), f.x), f.y);
	float rock = smoothstep(.07,.36,slope + (grit-.48)*.24);
	soil = mix(soil, vec3(.38,.37,.34), rock);
	soil *= mix(vec3(.72,.76,.74),vec3(.98,.94,.91),patch);
	soil *= .82 + .29 * texture(turf, p/87.).g;
	soil *= .42 + .48 * detail.g + .57 * patch + .31 * grit;
	// Cultivated strips follow the lowlands, with narrow grassy breaks.
	vec2 plot = mat2(vec2(.92,.39),vec2(-.39,.92)) * p / vec2(9.,5.);
	plot += (patch-.5)*.36 + vec2(sin(p.y*.037),cos(p.x*.025))*.38;
	vec2 edge = min(fract(plot), 1.-fract(plot));
	float field = fract(sin(dot(floor(plot),vec2(37.7,73.9))) * 4521.5);
	float meadow = texture(channels, UV).b * (1.-smoothstep(1.9,3.9,ground.y)) * smoothstep(.35,.67,patch);
	float furrow = .018 * sin(plot.x * 63.) * (1.-smoothstep(.02,.11,fwidth(plot.x)));
	soil = mix(soil, soil * mix(vec3(.78,.84,.73),vec3(1.16,1.01,.81),field) + furrow, meadow*smoothstep(.0,.044,min(edge.x,edge.y)));
	soil = mix(soil, vec3(.91,.92,.89), smoothstep(21.,26.,ground.y + 9.*(grit-.5) - slope*12.));
	vec2 river_uv = UV + (detail.rg-.46)*.13/grid;
	vec2 tap = 0.95 / vec2(textureSize(channels,0));
	vec2 ink = texture(channels, river_uv).rg * .32;
	ink += .17 * (texture(channels,river_uv+tap).rg + texture(channels,river_uv-tap).rg
		+ texture(channels,river_uv+vec2(tap.x,-tap.y)).rg + texture(channels,river_uv+vec2(-tap.x,tap.y)).rg);
	soil = mix(soil, vec3(.29,.37,.20), smoothstep(.01,.4,ink.r)*.7);
	soil = mix(soil, vec3(.60,.43,.26) * (.74 + .5*grit), ink.g * .84);
	float coast = smoothstep(88.,105.,h);
	float water = max(1.0 - coast, smoothstep(.28,.65,ink.r));
	float glint = texture(earth, p * vec2(.045,.22) + TIME * vec2(.018,.025)).g;
	vec3 sea = mix(vec3(.17,.33,.42), vec3(.26,.48,.51), smoothstep(47.,99.,h));
	sea = mix(sea, vec3(.115,.32,.395),smoothstep(.58,1.,ink.r));
	sea *= .76 + .54 * glint;
	sea += vec3(.21,.19,.10) * (1.-smoothstep(.45,.88,ink.r)) * ink.r;
	vec3 col = mix(soil, sea, water);
	if (sight.z > 0.0) {
		float fog = smoothstep(sight.z*.92, sight.z, distance(p, sight.xy));
		col = mix(col, col * vec3(.63,.70,.77), fog);
	}
	float haze = smoothstep(.45,1.18, 1.0 - SCREEN_UV.y);
	col = mix(col, vec3(.52,.61,.67), haze*.25);
	ALBEDO = OUTPUT_IS_SRGB ? col : pow(col,vec3(2.2));
	ROUGHNESS = .94;
}
