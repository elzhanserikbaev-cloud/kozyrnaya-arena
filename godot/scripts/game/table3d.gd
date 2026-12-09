class_name Table3D
extends Node3D
## 3D-сцена: деревянный стол с сукном-картой арены, мягкий тёплый свет с тенями (без свечения),
## места для карт (линии врага и игрока, скамья, продажа), камера и выбор мышью.
## Координаты повторяют web-версию: Babylon (x, y, z) → Godot (x, y, -z).

signal card_pressed(card: Card3D, button: int)
signal slot_pressed(zone: String, index: int, button: int)
signal empty_pressed(button: int)
signal hover_changed(card: Card3D)

const BOARD_N := 5
const BENCH_N := 7   # = Data.BENCH_SIZE

var camera: Camera3D
var cam_target := Vector3(0, 0, 1.3)
var cam_yaw := 0.0
var cam_pitch := 0.6          # от вертикали, как beta в Babylon
var cam_dist := 10.2
var key_light: DirectionalLight3D
var fill_light: OmniLight3D
var env: Environment
var plaque_enemy: Node3D
var plaque_me: Node3D
var slots := {}                # "board:i" / "bench:i" / "sell" → MeshInstance3D
var slot_mats := {}
var hovered: Card3D
var side_px := 0.0
var top_px := 50.0
var bottom_px := 206.0

static func pos_board(i: int) -> Vector3: return Vector3((i - 2) * 1.6, 0, 1.95)
static func pos_enemy(i: int) -> Vector3: return Vector3((i - 2) * 1.6, 0, -2.1)
static func pos_bench(i: int) -> Vector3: return Vector3(-5.4 + i * 1.5, 0, 4.5)
static func pos_sell() -> Vector3: return Vector3(5.2, 0, 4.5)

func _ready() -> void:
	_build_env()
	_build_table()
	_build_slots()
	_build_divider()
	_build_elements()
	_build_dust()
	_build_vignette()
	_build_camera()

func _tex(p: String) -> Texture2D:
	return load(p) if ResourceLoader.exists(p) else null

func _build_env() -> void:
	var we := WorldEnvironment.new()
	env = Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("141a22")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("f2dcc0")
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 1.05
	env.glow_enabled = false            # без неона
	env.fog_enabled = true
	env.fog_light_color = Color("141a22")
	env.fog_density = 0.012
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.08
	env.adjustment_contrast = 1.04
	# 2.7.0: невидимое «небо» только для отражений — латунь и золото отражают тёплый свет зала, а не серую пустоту.
	# Фон остаётся сплошным цветом; отражения считаются один раз.
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color("5a4a3c")
	sky_mat.sky_horizon_color = Color("d9b98a")
	sky_mat.ground_horizon_color = Color("6a5240")
	sky_mat.ground_bottom_color = Color("1a1410")
	sky_mat.sun_angle_max = 25.0
	env.sky = Sky.new()
	env.sky.sky_material = sky_mat
	env.sky.radiance_size = Sky.RADIANCE_SIZE_128
	env.sky.process_mode = Sky.PROCESS_MODE_QUALITY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	we.environment = env
	add_child(we)
	key_light = DirectionalLight3D.new()
	key_light.rotation_degrees = Vector3(-62, -28, 0)
	key_light.light_color = Color("fff0d8")
	key_light.light_energy = 1.25
	key_light.shadow_enabled = true
	key_light.shadow_blur = 1.6
	# 2.7.0: стол небольшой — одна ортогональная карта теней вместо четырёх каскадов: дешевле и чётче
	key_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	key_light.directional_shadow_max_distance = 26.0
	key_light.shadow_opacity = 0.55
	add_child(key_light)
	fill_light = OmniLight3D.new()
	fill_light.position = Vector3(0, 5.5, 6)
	fill_light.light_color = Color("ffd9b0")
	fill_light.light_energy = 0.6
	fill_light.omni_range = 18
	add_child(fill_light)

func _mat(tex: Texture2D, col := Color.WHITE, rough := 0.85, metal := 0.0, normal: Texture2D = null, nscale := 1.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	if tex:
		m.albedo_texture = tex
	if normal:
		# 2.7.0: рельеф из карты нормалей — швы камня и сколы видны при боковом свете
		m.normal_enabled = true
		m.normal_texture = normal
		m.normal_scale = nscale
		_nmats.append(m)
	m.roughness = rough
	m.metallic = metal
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return m

func _build_table() -> void:
	var sx := 1.3   # стол овальный, как в web-версии
	# сукно
	var felt := MeshInstance3D.new()
	var fm := CylinderMesh.new()
	fm.top_radius = 7.1; fm.bottom_radius = 7.1; fm.height = 0.04; fm.radial_segments = 128
	felt.mesh = fm
	felt.scale = Vector3(sx, 1, 1)
	felt.position.y = -0.02
	var felt_tex := _tex("res://assets/table/felt.png")
	var feltm := _mat(felt_tex, Color.WHITE if felt_tex else Color("1f5a5a"), 0.92)
	feltm.uv1_triplanar = false
	felt.material_override = feltm
	_theme_mats.append(feltm)
	felt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(felt)
	# у цилиндра верх развёрнут не по кругу — кладём текстуру отдельным диском-плоскостью
	if felt_tex:
		var top := MeshInstance3D.new()
		var pm := PlaneMesh.new(); pm.size = Vector2(14.2, 14.2)
		top.mesh = pm
		top.scale = Vector3(sx, 1, 1)
		top.position.y = 0.002
		var tm := _mat(felt_tex, Color.WHITE, 0.88, 0.0, _tex("res://assets/table/felt_n.png"), 1.0)
		tm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		top.material_override = tm
		_theme_mats.append(tm)
		top.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(top)
	# деревянный борт
	var wood := _tex("res://assets/table/stone_rim.png")
	var wm := _mat(wood, Color.WHITE if wood else Color("4a5566"), 0.7, 0.0, _tex("res://assets/table/stone_rim_n.png"), 1.2)
	wm.uv1_scale = Vector3(8, 1, 1)
	var rim := MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = 6.97; tor.outer_radius = 7.62; tor.rings = 128; tor.ring_segments = 24
	rim.mesh = tor
	rim.scale = Vector3(sx, 1, 1)
	rim.position.y = 0.05
	rim.material_override = wm
	add_child(rim)
	# латунная вставка
	var inlay := MeshInstance3D.new()
	var t2 := TorusMesh.new(); t2.inner_radius = 6.98; t2.outer_radius = 7.08; t2.rings = 128; t2.ring_segments = 8
	inlay.mesh = t2
	inlay.scale = Vector3(sx, 1, 1)
	inlay.position.y = 0.09
	_inlay_mat = _mat(null, Color("b89350"), 0.35, 0.8)
	inlay.material_override = _inlay_mat
	add_child(inlay)
	# основание и ножка
	var base := MeshInstance3D.new()
	var bc := CylinderMesh.new(); bc.top_radius = 7.3; bc.bottom_radius = 7.1; bc.height = 0.7; bc.radial_segments = 96
	base.mesh = bc; base.scale = Vector3(sx, 1, 1); base.position.y = -0.38
	base.material_override = wm
	base.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(base)
	var ped := MeshInstance3D.new()
	var pc := CylinderMesh.new(); pc.top_radius = 2.5; pc.bottom_radius = 3.5; pc.height = 4.0
	ped.mesh = pc; ped.position.y = -2.7
	ped.material_override = _mat(null, Color("2a3038"), 0.8)
	ped.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ped)
	# пол
	var floor_mi := MeshInstance3D.new()
	var fp := PlaneMesh.new(); fp.size = Vector2(80, 80)
	floor_mi.mesh = fp
	floor_mi.position.y = -4.7
	var flt := _tex("res://assets/table/floor.png")
	var flm := _mat(flt, Color.WHITE if flt else Color("2a1d16"), 0.9, 0.0, _tex("res://assets/table/floor_n.png"), 1.0)
	flm.uv1_scale = Vector3(10, 10, 1)
	floor_mi.material_override = flm
	floor_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(floor_mi)

## Разделительная полоса между линиями (камень с латунной вставкой) и таблички рук по краям.
func _build_divider() -> void:
	var z := -0.08
	var stone := _mat(_tex("res://assets/table/stone_rim.png"), Color(0.78, 0.82, 0.9), 0.75, 0.0, _tex("res://assets/table/stone_rim_n.png"), 1.0)
	stone.uv1_scale = Vector3(6, 1, 1)
	var brass := _mat(null, Color("c39a52"), 0.35, 0.8)
	for side in [-1, 1]:
		# две половины полосы, в центре — эмблема стихий на сукне
		var bar := MeshInstance3D.new()
		var bm := BoxMesh.new(); bm.size = Vector3(6.2, 0.07, 0.16)
		bar.mesh = bm
		bar.position = Vector3(side * 4.55, 0.035, z)
		bar.material_override = stone
		add_child(bar)
		var inl := MeshInstance3D.new()
		var im := BoxMesh.new(); im.size = Vector3(6.0, 0.012, 0.035)
		inl.mesh = im
		inl.position = Vector3(side * 4.55, 0.075, z)
		inl.material_override = brass
		add_child(inl)
		# латунные «гвозди» на концах
		for dx in [-2.95, 2.95]:
			var stud := MeshInstance3D.new()
			var sm := CylinderMesh.new(); sm.top_radius = 0.07; sm.bottom_radius = 0.08; sm.height = 0.05
			stud.mesh = sm
			stud.position = Vector3(side * 4.55 + dx, 0.08, z)
			stud.material_override = brass
			add_child(stud)
	plaque_enemy = _plaque(Vector3(-6.55, 0.5, z - 0.55), Color("e07a6a"))
	plaque_me = _plaque(Vector3(6.55, 0.5, z + 0.45), Color("f0c45a"))

func _plaque(pos: Vector3, accent: Color) -> Node3D:
	var n := Node3D.new()
	n.position = pos
	n.rotation.x = -0.35   # почти вертикально, лицом к камере
	add_child(n)
	var bg := MeshInstance3D.new()
	var q := QuadMesh.new(); q.size = Vector2(2.4, 1.15)
	bg.mesh = q
	var m := StandardMaterial3D.new()
	m.albedo_texture = _tex("res://assets/ui/panel_slate.png")
	m.albedo_color = Color(0.85, 0.88, 0.95, 0.96)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.roughness = 0.8
	bg.material_override = m
	n.add_child(bg)
	var t := Label3D.new()
	t.name = "who"
	t.font = CardFaces.f_bold
	t.font_size = 44
	t.pixel_size = 0.004
	t.modulate = accent
	t.outline_size = 10
	t.outline_modulate = Color(0.04, 0.05, 0.07)
	t.position = Vector3(0, 0.33, 0.01)
	n.add_child(t)
	var h := Label3D.new()
	h.name = "hand"
	h.font = CardFaces.f_bold
	h.font_size = 72
	h.pixel_size = 0.004
	h.outline_size = 14
	h.outline_modulate = Color(0.04, 0.05, 0.07)
	h.position = Vector3(0, 0.05, 0.01)
	n.add_child(h)
	var b := Label3D.new()
	b.name = "bonus"
	b.font = CardFaces.f_bold
	b.font_size = 40
	b.pixel_size = 0.004
	b.modulate = Color("e8eef7")
	b.outline_size = 10
	b.outline_modulate = Color(0.04, 0.05, 0.07)
	b.position = Vector3(0, -0.27, 0.01)
	n.add_child(b)
	for c in n.get_children():
		(c as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return n

# ---------- эмблема стихий в центре арены ----------
## Значки вырезаны из сукна (assets/table/elem_*.png) и лежат точно поверх нарисованных.
## Стихия, чей союз действует на отряд игрока, «горит»: значок светится сам, под ним мягкое пятно цвета стихии
## и маленький свет на сукно. Уровень 1 — тише, уровень 2 — ярче. Без неона: никакого GlowLayer.
## [стихия, центр значка на сукне (px из 2048), размер значка (px), текстура, размер пятна света]:
## четверти эмблемы в центре и медальоны на борту (Лёд — сверху, Огонь — справа, Природа — слева, Свет — снизу).
const ELEM_SPOTS := [
	["S", Vector2(980, 980), 72.0, "elem_ice", 1.05], ["H", Vector2(1069, 981), 72.0, "elem_fire", 1.05],
	["C", Vector2(980, 1067), 72.0, "elem_nature", 1.05], ["D", Vector2(1068, 1068), 72.0, "elem_light", 1.05],
	["S", Vector2(1023, 65), 88.0, "elem_rim_ice", 1.5], ["H", Vector2(1983, 1027), 88.0, "elem_rim_fire", 1.5],
	["C", Vector2(65, 1022), 88.0, "elem_rim_nature", 1.5], ["D", Vector2(1024, 1982), 88.0, "elem_rim_light", 1.5],
]
var elems := {}        # s → {spots:[{root, icon_mat, glow_mat, light}], lv, t, k}
## Облегчённая графика (телефоны): без теней, тумана, цветокоррекции и светильников стихий.
var lite := false

var _nmats: Array = []          # материалы с рельефом (в облегчённой графике рельеф выключается)
var vignette: CanvasLayer

func set_lite(on: bool) -> void:
	lite = on
	for m: StandardMaterial3D in _nmats:
		m.normal_enabled = not on
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED if on else Environment.REFLECTION_SOURCE_SKY
	if vignette:
		vignette.visible = not on
	if dust:
		dust.emitting = not on
		dust.visible = not on
	key_light.shadow_enabled = not on
	env.fog_enabled = not on
	env.adjustment_enabled = not on
	for s: String in elems:
		for sp: Dictionary in elems[s].spots:
			(sp.light as OmniLight3D).visible = not on

func _build_elements() -> void:
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 1, 1, 1))
	grad.set_color(1, Color(1, 1, 1, 0))
	grad.add_point(0.45, Color(1, 1, 1, 0.45))
	var gt := GradientTexture2D.new()
	gt.gradient = grad
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 128; gt.height = 128
	for sp: Array in ELEM_SPOTS:
		var s: String = sp[0]
		var px: Vector2 = sp[1]
		var ipx: float = sp[2]
		var gs: float = sp[4]
		var pos := Vector3((px.x / 2048.0 - 0.5) * 14.2 * 1.3, 0.0, (px.y / 2048.0 - 0.5) * 14.2)
		var col: Color = Data.SUITS[s].color
		var root := Node3D.new()
		root.position = pos
		root.visible = false
		add_child(root)
		var glow := MeshInstance3D.new()
		var gq := PlaneMesh.new(); gq.size = Vector2(gs, gs * 0.78)
		glow.mesh = gq
		glow.position.y = 0.008
		var gm := StandardMaterial3D.new()
		gm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		gm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		gm.albedo_texture = gt
		gm.albedo_color = Color(col.r, col.g, col.b, 0.0)
		glow.material_override = gm
		glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(glow)
		var icon := MeshInstance3D.new()
		var iq := PlaneMesh.new(); iq.size = Vector2(ipx / 2048.0 * 14.2 * 1.3, ipx / 2048.0 * 14.2)
		icon.mesh = iq
		icon.position.y = 0.012
		var im := StandardMaterial3D.new()
		im.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		im.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		im.albedo_texture = _tex("res://assets/table/%s.png" % sp[3])
		im.albedo_color = Color(1, 1, 1, 0.0)
		im.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		icon.material_override = im
		icon.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(icon)
		var li := OmniLight3D.new()
		li.light_color = col.lightened(0.2)
		li.position.y = 0.45
		li.omni_range = 1.4 * gs
		li.light_energy = 0.0
		li.shadow_enabled = false
		root.add_child(li)
		if not elems.has(s):
			elems[s] = {"spots": [], "lv": 0, "t": 0.0, "k": 0.0}
		(elems[s].spots as Array).append({"root": root, "icon_mat": im, "glow_mat": gm, "light": li})

## Уровни союзов отряда игрока {S,H,D,C → 0..2}: горят стихии с уровнем ≥ 1.
func set_elements(lv: Dictionary) -> void:
	for s: String in elems:
		elems[s].lv = int(lv.get(s, 0))

## 1.0 — стихия горит (для тестов).
func element_glow(s: String) -> float:
	return float(elems[s].k) if elems.has(s) else 0.0

## 2.7.0: редкие тёплые пылинки в свете над ареной (выключены в облегчённой графике).
var dust: CPUParticles3D

func _build_dust() -> void:
	dust = CPUParticles3D.new()
	dust.amount = 40
	dust.lifetime = 14.0
	dust.preprocess = 14.0
	dust.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	dust.emission_box_extents = Vector3(8.5, 1.4, 5.5)
	dust.position = Vector3(0, 1.8, 0.6)
	dust.direction = Vector3(0.3, 0.2, 0.1)
	dust.spread = 180.0
	dust.gravity = Vector3(0, -0.01, 0)
	dust.initial_velocity_min = 0.04
	dust.initial_velocity_max = 0.12
	dust.scale_amount_min = 0.5
	dust.scale_amount_max = 1.0
	var curve := Curve.new()
	curve.add_point(Vector2(0, 0)); curve.add_point(Vector2(0.3, 1)); curve.add_point(Vector2(0.7, 1)); curve.add_point(Vector2(1, 0))
	dust.scale_amount_curve = curve
	var q := QuadMesh.new(); q.size = Vector2(0.05, 0.05)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = _tex("res://assets/fx/soft.png")
	q.material = m
	dust.mesh = q
	dust.color = Color(1.0, 0.9, 0.7, 0.35)
	dust.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(dust)

## 2.7.0: лёгкое затемнение по краям кадра — взгляд собирается на арене. Под интерфейсом, мышь не ловит.
func _build_vignette() -> void:
	var cl := CanvasLayer.new()
	cl.layer = 1
	vignette = cl
	add_child(cl)
	var g := Gradient.new()
	g.set_color(0, Color(0, 0, 0, 0))
	g.set_color(1, Color(0, 0, 0, 0.5))
	g.add_point(0.62, Color(0, 0, 0, 0))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.08, 0.5)
	gt.width = 256; gt.height = 256
	var tr := TextureRect.new()
	tr.texture = gt
	tr.set_anchors_preset(Control.PRESET_FULL_RECT)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cl.add_child(tr)

## Встряска стола от сильного удара (2.6.0): камера чуть дрожит и успокаивается.
var _shake := 0.0
var _cam_off := Vector2.ZERO

func shake(a: float) -> void:
	_shake = maxf(_shake, a)

func shake_amount() -> float:
	return _shake

func _process(delta: float) -> void:
	if view == "menu":
		_update_menu_cam(delta)
	if camera and _shake > 0.0 and view != "menu":
		_shake = move_toward(_shake, 0.0, delta * 0.4)
		if _shake <= 0.0:
			camera.h_offset = _cam_off.x
			camera.v_offset = _cam_off.y
		else:
			camera.h_offset = _cam_off.x + randf_range(-1.0, 1.0) * _shake
			camera.v_offset = _cam_off.y + randf_range(-1.0, 1.0) * _shake
	for s: String in elems:
		var e: Dictionary = elems[s]
		var lv: int = e.lv
		var target: float = 0.0 if lv <= 0 else (0.7 if lv == 1 else 1.0)
		e.k = move_toward(float(e.k), target, delta * 2.5)
		e.t = float(e.t) + delta
		var k: float = e.k
		var pulse: float = 0.85 + 0.15 * sin(float(e.t) * (2.4 if lv >= 2 else 1.6))
		var col: Color = Data.SUITS[s].color
		for sp: Dictionary in e.spots:
			sp.root.visible = k > 0.001
			if k <= 0.001:
				continue
			(sp.icon_mat as StandardMaterial3D).albedo_color = Color(1.15, 1.15, 1.15, k)
			(sp.glow_mat as StandardMaterial3D).albedo_color = Color(col.r, col.g, col.b, 0.85 * k * pulse)
			(sp.light as OmniLight3D).light_energy = 1.8 * k * pulse

## Подписи рук на табличках: who — чья рука, hand — название, bonus — бонус.
func set_hands(enemy_who: String, enemy_hand: String, enemy_bonus: String, my_hand: String, my_bonus: String) -> void:
	for pr in [[plaque_enemy, enemy_who, enemy_hand, enemy_bonus], [plaque_me, L.t("ВЫ"), my_hand, my_bonus]]:
		var p: Node3D = pr[0]
		(p.get_node("who") as Label3D).text = String(pr[1]).to_upper()
		var hl: Label3D = p.get_node("hand")
		hl.text = pr[2]
		hl.font_size = clampi(int(560.0 / maxf(1.0, 0.62 * String(pr[2]).length())), 40, 72)
		(p.get_node("bonus") as Label3D).text = pr[3]

func _build_slots() -> void:
	var st := _tex("res://assets/ui/slot.png")
	var sb := _tex("res://assets/ui/slot_bench.png")
	for i in BOARD_N:
		_slot("board:%d" % i, pos_board(i), st, Color(1, 0.93, 0.78, 0.55))
		_slot("eboard:%d" % i, pos_enemy(i), st, Color(1, 0.8, 0.8, 0.28))
	for i in BENCH_N:
		_slot("bench:%d" % i, pos_bench(i), sb if sb else st, Color(1, 0.93, 0.78, 0.4))
	var sell := _tex("res://assets/ui/sell.png")
	_slot("sell", pos_sell(), sell if sell else st, Color(1, 0.75, 0.7, 0.45))

func _slot(name_: String, p: Vector3, tex: Texture2D, col: Color) -> void:
	var mi := MeshInstance3D.new()
	var q := PlaneMesh.new(); q.size = Vector2(Card3D.W + 0.08, Card3D.H + 0.08)
	mi.mesh = q
	mi.position = p + Vector3(0, 0.006, 0)
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	if tex:
		m.albedo_texture = tex
	else:
		m.albedo_color = Color(col.r, col.g, col.b, col.a * 0.35)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.roughness = 0.9
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new(); bs.size = Vector3(Card3D.W + 0.1, 0.05, Card3D.H + 0.1)
	cs.shape = bs
	body.add_child(cs)
	body.set_meta("slot", name_)
	mi.add_child(body)
	add_child(mi)
	slots[name_] = mi
	slot_mats[name_] = {"mat": m, "base": m.albedo_color}

## Подсветка мест: alpha 0..1 (1 = обычная видимость, >1 — выделено).
func highlight_slot(name_: String, level: float) -> void:
	if not slot_mats.has(name_):
		return
	var s: Dictionary = slot_mats[name_]
	var c: Color = s.base
	if level > 1.0:
		s.mat.albedo_color = Color(1.0, 0.86, 0.5, minf(1.0, c.a * 1.8))
	else:
		s.mat.albedo_color = Color(c.r, c.g, c.b, c.a * level)

## Камеры (2.8.0, аддон Phantom Camera): настоящая камера одна, ею управляет PhantomCameraHost.
## Виртуальные камеры: «игра» (вращение и приближение мышью), «бой» (чуть ближе к арене),
## «меню» (медленный облёт стола за главным меню). Переход между ними — плавный.
var pcam_play: PhantomCamera3D
var pcam_battle: PhantomCamera3D
var pcam_menu: PhantomCamera3D
var view := "play"
var _menu_t := 0.0
const PRI := {"play": 10, "battle": 20, "menu": 30}
const MENU_DIST := 19.0
var menu_shift := 0.23        # доля экрана, на которую стол в меню сдвинут вправо (0 — по центру)
var menu_vshift := 0.0       # доля экрана, на которую стол в меню опущен вниз

func _new_pcam(n: String, dur: float) -> PhantomCamera3D:
	var p := PhantomCamera3D.new()
	p.name = n
	p.tween_on_load = false
	var tw := PhantomCameraTween.new()
	tw.duration = dur
	tw.transition = PhantomCameraTween.TransitionType.SINE
	tw.ease = PhantomCameraTween.EaseType.EASE_IN_OUT
	p.tween_resource = tw
	var cr := Camera3DResource.new()
	cr.fov = 40.0
	cr.near = 0.1
	cr.far = 200.0
	p.camera_3d_resource = cr

	add_child(p)
	return p

func _build_camera() -> void:
	camera = Camera3D.new()
	camera.fov = 40.0
	camera.near = 0.1
	camera.far = 200
	add_child(camera)
	var host := PhantomCameraHost.new()
	camera.add_child(host)
	pcam_play = _new_pcam("PCamPlay", 0.9)
	pcam_battle = _new_pcam("PCamBattle", 1.1)
	pcam_menu = _new_pcam("PCamMenu", 1.6)
	pcam_menu.camera_3d_resource.fov = 36.0
	pcam_play.priority = PRI.play
	_update_camera()
	get_viewport().size_changed.connect(_frame)
	_frame()

## Вид: "play" — магазин, "battle" — бой, "menu" — главное меню.
func set_view(v: String) -> void:
	if v == view or not PRI.has(v):
		return
	view = v
	_set_pri(pcam_battle, PRI.battle if v == "battle" else 0)
	_set_pri(pcam_menu, PRI.menu if v == "menu" else 0)
	for p: Node3D in [plaque_enemy, plaque_me]:
		if p:
			p.visible = v != "menu"
	if v == "menu":
		_menu_t = 0.0
		_update_menu_cam(0.0)

func _set_pri(p: PhantomCamera3D, v: int) -> void:
	if p.priority != v:
		p.priority = v

func _update_menu_cam(delta: float) -> void:
	_menu_t += delta
	# неспешно качается вокруг стола (полный размах ±35° за ~70 с), чуть поднимается и опускается
	var yaw := 0.6 * sin(_menu_t * TAU / 70.0) + 0.35
	var pitch := 0.88 + 0.06 * sin(_menu_t * TAU / 47.0)
	var dist := MENU_DIST
	var tgt := Vector3(0, 0, 0.6)
	var pos := tgt + Vector3(sin(yaw) * sin(pitch), cos(pitch), cos(yaw) * sin(pitch)) * dist
	pcam_menu.global_transform = Transform3D(Basis.looking_at(tgt - pos, Vector3.UP), pos)

func _frame() -> void:
	var vs := get_viewport().get_visible_rect().size
	var a := vs.x / maxf(1.0, vs.y)
	# интерфейс закрывает правую колонку и низ: сдвигаем кадр, чтобы стол оказался в свободной части
	var free_w := vs.x - side_px
	var free_h := vs.y - top_px - bottom_px
	var fa := free_w / maxf(1.0, free_h)
	cam_dist = 15.2 * pow(maxf(1.0, 1.9 / fa), 0.8) * clampf(900.0 / maxf(1.0, vs.y), 0.85, 1.25) ** 0.0
	_update_camera()
	# смещение проекции: центр свободной области относительно центра экрана, в долях
	var cx := (free_w * 0.5) / vs.x - 0.5
	var cy := (top_px + free_h * 0.5) / vs.y - 0.5
	var half_h := tan(deg_to_rad(camera.fov * 0.5)) * cam_dist
	_cam_off = Vector2(-cx * 2.0 * half_h * a, cy * 2.0 * half_h)
	for p: PhantomCamera3D in [pcam_play, pcam_battle]:
		p.camera_3d_resource.h_offset = _cam_off.x
		p.camera_3d_resource.v_offset = _cam_off.y
	# меню стоит слева — стол смещаем вправо
	var mh := tan(deg_to_rad(pcam_menu.camera_3d_resource.fov * 0.5)) * MENU_DIST
	pcam_menu.camera_3d_resource.h_offset = -menu_shift * 2.0 * mh * a
	pcam_menu.camera_3d_resource.v_offset = menu_vshift * 2.0 * mh
	if view != "menu":
		camera.h_offset = _cam_off.x
		camera.v_offset = _cam_off.y

func _update_camera() -> void:
	var off := Vector3(sin(cam_yaw) * sin(cam_pitch), cos(cam_pitch), cos(cam_yaw) * sin(cam_pitch)) * cam_dist
	var t := Transform3D(Basis.looking_at(-off, Vector3.UP), cam_target + off)
	pcam_play.global_transform = t
	# бой: на 12% ближе и чуть ниже — арена крупнее, но стол целиком в кадре
	var bp := clampf(cam_pitch - 0.06, 0.25, 1.1)
	var boff := Vector3(sin(cam_yaw) * sin(bp), cos(bp), cos(cam_yaw) * sin(bp)) * cam_dist * 0.88
	var btgt := cam_target + Vector3(0, 0, -0.25)
	pcam_battle.global_transform = Transform3D(Basis.looking_at(-boff, Vector3.UP), btgt + boff)
	if view == "play" and not camera.is_inside_tree():
		camera.transform = t
	elif view == "play":
		camera.global_transform = t

# ---------- ввод ----------
var _rot_drag := false
var rotated := false            # с последнего нажатия правой кнопки камеру повернули

func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			cam_dist = clampf(cam_dist * 0.94, 8.0, 20.0); _update_camera()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			cam_dist = clampf(cam_dist * 1.06, 8.0, 20.0); _update_camera()
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_rot_drag = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			rotated = false
	elif ev is InputEventMouseMotion:
		var mm := ev as InputEventMouseMotion
		var right_held := (mm.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0
		if right_held and mm.relative.length() > 0.0:
			rotated = rotated or mm.relative.length() > 2.0
		if _rot_drag or right_held:
			cam_yaw = clampf(cam_yaw - mm.relative.x * 0.005, -0.7, 0.7)
			cam_pitch = clampf(cam_pitch - mm.relative.y * 0.004, 0.25, 1.1)
			_update_camera()
		else:
			var c := pick_card(mm.position)
			if c != hovered:
				hovered = c
				hover_changed.emit(c)

## Луч из точки экрана: возвращает {card} или {slot} или {} и точку на столе.
func pick(screen: Vector2) -> Dictionary:
	var from := camera.project_ray_origin(screen)
	var dir := camera.project_ray_normal(screen)
	var q := PhysicsRayQueryParameters3D.create(from, from + dir * 200.0)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	var res := {}
	if hit:
		var col: Object = hit.collider
		if col.has_meta("card"):
			res.card = col.get_meta("card")
		elif col.has_meta("slot"):
			res.slot = col.get_meta("slot")
		res.point = hit.position
	var t := -from.y / dir.y if absf(dir.y) > 0.0001 else 0.0
	res.table_point = from + dir * t
	return res

func pick_card(screen: Vector2) -> Card3D:
	var r := pick(screen)
	return r.get("card")

## Ближайшее место к точке на столе (для перетаскивания).
func nearest_slot(p: Vector3, prefixes: Array) -> String:
	var best := ""
	var bd := 1.2
	for n in slots:
		var ok := false
		for pre in prefixes:
			if String(n).begins_with(pre):
				ok = true
		if not ok:
			continue
		var d := Vector2(p.x - slots[n].position.x, p.z - slots[n].position.z).length()
		if d < bd:
			bd = d; best = n
	return best

## Затемнение сцены (режим жертвоприношения).
func set_dark(on: bool) -> void:
	var tw := create_tween().set_parallel(true)
	tw.tween_property(key_light, "light_energy", 0.45 if on else 1.25, 0.3)
	tw.tween_property(fill_light, "light_energy", 0.2 if on else 0.6, 0.3)
	tw.tween_property(env, "ambient_light_energy", 0.22 if on else 0.55, 0.3)

func screen_pos(p: Vector3) -> Vector2:
	return camera.unproject_position(p)

# ---------------- 2.8.0: оформление стола (Profile.THEMES) ----------------
var _theme_mats: Array = []
var _inlay_mat: StandardMaterial3D

## felt — множитель цвета сукна (камень арены серый, поэтому оттенок ложится чисто), inlay — цвет вставки по борту.
func set_theme(felt: Color, inlay: Color) -> void:
	for mt in _theme_mats:
		(mt as StandardMaterial3D).albedo_color = felt
	if _inlay_mat:
		_inlay_mat.albedo_color = inlay
