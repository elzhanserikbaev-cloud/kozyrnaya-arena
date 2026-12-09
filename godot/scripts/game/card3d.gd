class_name Card3D
extends Node3D
## 3D-карта на столе: лицо (запечённая текстура), рубашка, полоски ОЗ/маны/щита в бою,
## подсветка выбора (золотая подложка, без свечения), всплывающие числа, анимации.

const W := 1.4
const H := 1.96
const TILT := 0.55             # наклон к камере (рад), карта «стоит» на подставке
const BAR_W := 1.15

static var quiet_text := false   # показательный бой в меню: без всплывающих надписей
var uid: int = -1
var kind := "hero"             # hero | magic
var key := ""                  # id героя или ключ магии
var side := "p"                # p | e
var face_mi: MeshInstance3D
var back_mi: MeshInstance3D
var plate: MeshInstance3D      # подложка выделения
var glint: MeshInstance3D      # золотая окантовка: карта входит в покерную комбинацию
var body: StaticBody3D
var pivot: Node3D              # всё, что наклоняется
var bars: Node3D
var hp_fill: MeshInstance3D
var hp_lag: MeshInstance3D
var mana_fill: MeshInstance3D
var shield_fill: MeshInstance3D
var hp_label: Label3D
var _face_mat: StandardMaterial3D
var _plate_mat: StandardMaterial3D
var _dim := 1.0
var _hp_ratio := 1.0
var _move_tw: Tween
var home_pos := Vector3.INF     # место карты на столе (куда возвращаться после выпада/боя)
var _pose_tws: Array = []     # анимации позы (смерть, тряска, всплеск) — гасим при сбросе
var atk_label: Label3D
var hp_label_face: Label3D
var rank_label: Label3D
var star_label: Label3D
var name_label: Label3D
var base_scale := 1.0          # Страж крупнее остальных карт
var rare := ""                 # "" | "legend" | "boss"
var _rim: MeshInstance3D       # окантовка легенды/Стража (матовая, не светится)
var _aura: CPUParticles3D      # редкие медленные искры вокруг карты

static var _quad: QuadMesh
static var _foil_shader: Shader
static var _contact_mat: StandardMaterial3D
var _foil: MeshInstance3D       # 2.7.0: «фольга» на ★★/★★★ и легендах
var _foil_mat: ShaderMaterial
var _foil_lv := 0
var contact: MeshInstance3D     # 2.7.0: мягкая тень-подложка под картой (карта «стоит» на столе)

func _init() -> void:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(W, H)

func setup(p_kind: String, p_key: String, tex: Texture2D, p_uid: int = -1, p_side := "p") -> Card3D:
	kind = p_kind; key = p_key; uid = p_uid; side = p_side
	pivot = Node3D.new()
	add_child(pivot)
	# лицо
	face_mi = MeshInstance3D.new()
	face_mi.mesh = _quad
	_face_mat = StandardMaterial3D.new()
	_face_mat.albedo_texture = tex
	_face_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	_face_mat.alpha_scissor_threshold = 0.5
	_face_mat.roughness = 0.62
	_face_mat.metallic_specular = 0.2
	_face_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	face_mi.material_override = _face_mat
	pivot.add_child(face_mi)
	# рубашка
	back_mi = MeshInstance3D.new()
	back_mi.mesh = _quad
	back_mi.rotation.y = PI
	var bm := StandardMaterial3D.new()
	bm.albedo_texture = CardFaces.back()
	bm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	bm.roughness = 0.6
	back_mi.material_override = bm
	back_mi.position.z = -0.004
	pivot.add_child(back_mi)
	# подложка выделения (матовое золото, не светится)
	plate = MeshInstance3D.new()
	var pq := QuadMesh.new(); pq.size = Vector2(W + 0.12, H + 0.12)
	plate.mesh = pq
	_plate_mat = StandardMaterial3D.new()
	_plate_mat.albedo_color = Color("d8a640")
	_plate_mat.metallic = 0.6
	_plate_mat.roughness = 0.35
	_plate_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	plate.material_override = _plate_mat
	plate.position.z = -0.008
	plate.visible = false
	pivot.add_child(plate)
	glint = MeshInstance3D.new()
	var gq := QuadMesh.new(); gq.size = Vector2(W + 0.07, H + 0.07)
	glint.mesh = gq
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color("d99a2b")
	gm.metallic = 0.25
	gm.roughness = 0.55
	glint.material_override = gm
	glint.position.z = -0.006
	glint.visible = false
	pivot.add_child(glint)
	# коллайдер для выбора мышью
	body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new(); bs.size = Vector3(W, H, 0.06)
	cs.shape = bs
	body.add_child(cs)
	body.set_meta("card", self)
	pivot.add_child(body)
	_build_bars()
	atk_label = _stat_label(Vector2(112, 662), Color("ffe3d6"))
	hp_label_face = _stat_label(Vector2(400, 662), Color("dcffe6"))
	rank_label = _stat_label(Vector2(70, 76), Color.WHITE)
	rank_label.font_size = 64
	star_label = _stat_label(Vector2(256, 22), Color("ffd45a"))
	star_label.font_size = 92
	star_label.outline_size = 26
	name_label = _stat_label(Vector2(256, 385), Color(0.9, 0.8, 0.58))   # сливочное золото (свет сцены его осветляет) — читается на любой ленте
	name_label.font = CardFaces.f_title
	name_label.outline_modulate = CardFaces.NAME_OUT
	_shadow_only_face(pivot)
	_build_contact()
	set_tilt(true)
	return self

func _build_contact() -> void:
	if _contact_mat == null:
		_contact_mat = StandardMaterial3D.new()
		_contact_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_contact_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_contact_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		_contact_mat.albedo_color = Color(0, 0, 0, 0.55)
		if ResourceLoader.exists("res://assets/fx/soft.png"):
			_contact_mat.albedo_texture = load("res://assets/fx/soft.png")
	contact = MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(W * 1.55, H * 1.35)
	contact.mesh = pm
	contact.material_override = _contact_mat
	contact.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	contact.position = Vector3(0.12, 0.011, -0.35)
	add_child(contact)

## Уровень «фольги»: 0 — нет, 2 — ★★ (серебристый отлив), 3 — ★★★ и легенды (золотистый).
func set_foil(lv: int) -> void:
	if CardFaces.lite:
		lv = 0
	if lv == _foil_lv:
		return
	_foil_lv = lv
	if lv <= 0:
		if _foil:
			_foil.visible = false
		return
	if _foil == null:
		if _foil_shader == null:
			_foil_shader = load("res://shaders/foil.gdshader")
		_foil = MeshInstance3D.new()
		_foil.mesh = _quad
		_foil_mat = ShaderMaterial.new()
		_foil_mat.shader = _foil_shader
		_foil_mat.set_shader_parameter("phase", randf())
		_foil.material_override = _foil_mat
		_foil.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_foil.position.z = 0.003
		pivot.add_child(_foil)
	_foil.visible = true
	_foil_mat.set_shader_parameter("mask", _face_mat.albedo_texture)
	_foil_mat.set_shader_parameter("tint", Color(1.0, 0.86, 0.55) if lv >= 3 else Color(0.92, 0.96, 1.0))
	_foil_mat.set_shader_parameter("strength", 0.2 if lv >= 3 else 0.13)

## 2.7.0: тень на сукно отбрасывает только лицо карты — рубашка, надписи, полоски и окантовки
## повторяли ту же тень лишними проходами (заметно на слабых видеокартах).
func _shadow_only_face(root: Node) -> void:
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		if n != face_mi:
			(n as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

## Особая карта: легенда — золотая окантовка и редкие золотые искры; Страж — крупнее, тёмная бронза и тлеющие угли.
func set_rare(kind: String) -> void:
	if kind == rare:
		return
	rare = kind
	if _rim:
		_rim.queue_free(); _rim = null
	if _aura:
		_aura.queue_free(); _aura = null
	base_scale = 1.22 if kind == "boss" else 1.0
	scale = Vector3.ONE * base_scale
	if kind == "":
		return
	_rim = MeshInstance3D.new()
	var q := QuadMesh.new(); q.size = Vector2(W + 0.16, H + 0.16)
	_rim.mesh = q
	var rm := StandardMaterial3D.new()
	rm.albedo_color = Color("c99632") if kind == "legend" else Color("5a2a22")
	rm.metallic = 0.55 if kind == "legend" else 0.35
	rm.roughness = 0.4 if kind == "legend" else 0.6
	_rim.material_override = rm
	_rim.position.z = -0.01
	_rim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pivot.add_child(_rim)
	_aura = CPUParticles3D.new()
	_aura.amount = 10 if kind == "legend" else 14
	_aura.lifetime = 2.6 if kind == "legend" else 2.0
	_aura.preprocess = 2.0
	_aura.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_aura.emission_box_extents = Vector3(W * 0.55, 0.05, 0.25)
	_aura.direction = Vector3.UP
	_aura.spread = 12.0
	_aura.gravity = Vector3.ZERO
	_aura.initial_velocity_min = 0.25
	_aura.initial_velocity_max = 0.5
	_aura.scale_amount_min = 0.5
	_aura.scale_amount_max = 1.0
	var curve := Curve.new()
	curve.add_point(Vector2(0, 0)); curve.add_point(Vector2(0.25, 1)); curve.add_point(Vector2(1, 0))
	_aura.scale_amount_curve = curve
	var pm := QuadMesh.new(); pm.size = Vector2(0.07, 0.07)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	var tex: Texture2D = load("res://assets/fx/soft.png") if ResourceLoader.exists("res://assets/fx/soft.png") else null
	if tex:
		mat.albedo_texture = tex
	pm.material = mat
	_aura.mesh = pm
	_aura.color = Color(1.0, 0.84, 0.45, 0.8) if kind == "legend" else Color(0.95, 0.42, 0.2, 0.75)
	_aura.position = Vector3(0, 0.1, 0)
	_aura.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_aura)

## Ярость Стража: лицо слегка краснеет, окантовка темнеет до угля.
func set_enraged(on: bool) -> void:
	_face_mat.albedo_color = Color(1.0, 0.8, 0.76) if on else Color.WHITE
	if _rim:
		(_rim.material_override as StandardMaterial3D).albedo_color = Color("8a2a1c") if on else (Color("c99632") if rare == "legend" else Color("5a2a22"))
	if _aura:
		_aura.amount = 28 if on else 14

## Крупные цифры АТК/ОЗ поверх медальонов (чтобы читались на столе).
func _stat_label(px: Vector2, col: Color) -> Label3D:
	var l := Label3D.new()
	l.font = CardFaces.f_bold
	l.font_size = 80
	l.pixel_size = 0.003
	l.modulate = col
	l.outline_size = 24
	l.outline_modulate = Color(0.05, 0.03, 0.02, 1)
	l.position = Vector3((px.x / 512.0 - 0.5) * W, (0.5 - px.y / 716.0) * H, 0.012)
	pivot.add_child(l)
	return l

func set_stats(atk: int, hp: int, rank := "", rank_col := Color.WHITE, star := 1, title := "") -> void:
	atk_label.text = str(atk)
	hp_label_face.text = str(hp)
	rank_label.text = rank
	rank_label.modulate = rank_col
	star_label.text = "★".repeat(star) if star > 1 else ""
	set_foil(3 if (rare == "legend" or star >= 3) else (2 if star == 2 else 0))
	star_label.modulate = Color("ffd45a") if star >= 3 else Color("eef3ff")
	# имя в стиле карт: фигурный шрифт, тёплое золото; размер — по реальной ширине текста на ленте (≈ 330 px)
	# шрифт растеризуется близко к экранному размеру (крупный pixel_size, мелкий font_size) — буквы не «мылятся»
	name_label.text = title
	var k := 2.6
	name_label.pixel_size = 0.003 * k
	var fs := 20
	while fs > 12 and name_label.font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > 330.0 / k:
		fs -= 1
	name_label.font_size = fs
	name_label.outline_size = 5

## Карта «стоит» с наклоном к камере (на столе) или лежит плашмя (в полёте/руке).
func set_tilt(standing: bool) -> void:
	# лицом вверх: поворот -90° по X, затем приподнимаем верх к камере
	pivot.rotation = Vector3(-PI / 2 + (TILT if standing else 0.0), 0, 0)
	pivot.position = Vector3(0, (sin(TILT) * H * 0.5 + 0.03) if standing else 0.03, 0)

func set_face(tex: Texture2D) -> void:
	_face_mat.albedo_texture = tex
	if _foil_mat:
		_foil_mat.set_shader_parameter("mask", tex)

func set_selected(on: bool, col := Color("d8a640")) -> void:
	plate.visible = on
	_plate_mat.albedo_color = col

func set_in_hand(on: bool) -> void:
	glint.visible = on

func set_dim(a: float) -> void:
	_dim = a
	var c := Color(a, a, a, 1)
	_face_mat.albedo_color = c

func show_bars(on: bool) -> void:
	bars.visible = on

# ---------- полоски боя ----------
func _bar_quad(col: Color, h: float, z: float, unshaded := true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var q := QuadMesh.new(); q.size = Vector2(BAR_W, h)
	q.center_offset = Vector3(BAR_W / 2, 0, 0)
	mi.mesh = q
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED if unshaded else BaseMaterial3D.SHADING_MODE_PER_PIXEL
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA if col.a < 1 else BaseMaterial3D.TRANSPARENCY_DISABLED
	mi.material_override = m
	mi.position = Vector3(-BAR_W / 2, 0, z)
	return mi

func _build_bars() -> void:
	bars = Node3D.new()
	bars.position = Vector3(0, H / 2 + 0.22, 0.0)
	pivot.add_child(bars)
	var bg := _bar_quad(Color(0.08, 0.05, 0.04, 0.85), 0.2, 0.0)
	bars.add_child(bg)
	hp_lag = _bar_quad(Color("f0d9a0"), 0.15, 0.002)
	bars.add_child(hp_lag)
	hp_fill = _bar_quad(Color("4cb874") if side == "p" else Color("d9485c"), 0.15, 0.004)
	bars.add_child(hp_fill)
	shield_fill = _bar_quad(Color(0.93, 0.95, 1.0, 0.85), 0.07, 0.006)
	shield_fill.position.y = 0.04
	shield_fill.scale.x = 0.0
	bars.add_child(shield_fill)
	var mbg := _bar_quad(Color(0.08, 0.05, 0.04, 0.85), 0.08, 0.0)
	mbg.position.y = -0.15
	bars.add_child(mbg)
	mana_fill = _bar_quad(Color("5c9be6"), 0.05, 0.004)
	mana_fill.position.y = -0.15
	bars.add_child(mana_fill)
	hp_label = Label3D.new()
	hp_label.font = CardFaces.f_bold
	hp_label.font_size = 64
	hp_label.pixel_size = 0.0028
	hp_label.outline_size = 14
	hp_label.outline_modulate = Color(0.08, 0.05, 0.03, 1)
	hp_label.position = Vector3(0, 0, 0.01)
	hp_label.no_depth_test = false
	bars.add_child(hp_label)
	bars.visible = false

func set_bars(hp: int, max_hp: int, mana: int, mm: int, shield: int) -> void:
	var r := clampf(float(hp) / maxf(1.0, float(max_hp)), 0.0, 1.0)
	hp_fill.scale.x = maxf(0.001, r)
	if r < _hp_ratio:
		var tw := create_tween()
		tw.tween_interval(0.25)
		tw.tween_property(hp_lag, "scale:x", maxf(0.001, r), 0.45)
	else:
		hp_lag.scale.x = maxf(0.001, r)
	_hp_ratio = r
	mana_fill.scale.x = maxf(0.001, clampf(float(mana) / maxf(1.0, float(mm)), 0.0, 1.0))
	shield_fill.scale.x = clampf(float(shield) / maxf(1.0, float(max_hp)), 0.0, 1.0)
	hp_label.text = str(max(hp, 0))

# ---------- анимации ----------
func move_to(pos: Vector3, dur := 0.35, rot_y := 0.0) -> Tween:
	if _move_tw and _move_tw.is_running():
		_move_tw.kill()
	_move_tw = create_tween().set_parallel(true).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_move_tw.tween_property(self, "position", pos, dur)
	_move_tw.tween_property(self, "rotation:y", rot_y, dur)
	return _move_tw

## Взлёт и посадка по дуге (покупка, перенос).
func arc_to(pos: Vector3, dur := 0.45, height := 1.2) -> Tween:
	var from := position
	var tw := create_tween()
	tw.tween_method(func(t: float):
		var p := from.lerp(pos, t)
		p.y += sin(t * PI) * height
		position = p, 0.0, 1.0, dur).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	return tw

func lunge(target: Vector3, dur := 0.32) -> Tween:
	var home := home_pos if home_pos != Vector3.INF else position
	var dir := (target - home)
	dir.y = 0
	var hit := home + dir.normalized() * minf(dir.length() * 0.55, 1.6) + Vector3(0, 0.25, 0)
	var tw := _track(create_tween())
	tw.tween_property(self, "position", hit, dur * 0.45).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_IN)
	tw.tween_property(self, "position", home, dur * 0.55).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	return tw

func _track(tw: Tween) -> Tween:
	_pose_tws = _pose_tws.filter(func(t): return is_instance_valid(t) and t.is_running())
	_pose_tws.append(tw)
	return tw

## Вернуть карту в обычное положение: стоит, не затемнена, без полосок, обычного размера.
func reset_pose() -> void:
	for t in _pose_tws:
		if is_instance_valid(t):
			t.kill()
	_pose_tws.clear()
	scale = Vector3.ONE * base_scale
	if home_pos != Vector3.INF:
		position = home_pos
	set_tilt(true)
	set_dim(1.0)
	show_bars(false)
	if rare != "":
		set_enraged(false)

func shake(strength := 0.08) -> void:
	var home := pivot.position
	var tw := _track(create_tween())
	for i in 4:
		tw.tween_property(pivot, "position", home + Vector3(randf_range(-strength, strength), 0, randf_range(-strength, strength) * 0.5), 0.04)
	tw.tween_property(pivot, "position", home, 0.05)

func pop(scale_to := 1.12) -> void:
	var tw := _track(create_tween())
	tw.tween_property(self, "scale", Vector3.ONE * scale_to * base_scale, 0.12).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_property(self, "scale", Vector3.ONE * base_scale, 0.18)

func die() -> Tween:
	var tw := _track(create_tween().set_parallel(true))
	tw.tween_property(pivot, "rotation:x", -PI / 2, 0.35).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_property(pivot, "position:y", 0.02, 0.35)
	tw.tween_method(set_dim, _dim, 0.35, 0.4)
	bars.visible = false
	return tw

func revive() -> void:
	for t in _pose_tws:
		if is_instance_valid(t):
			t.kill()
	set_tilt(true)
	set_dim(1.0)
	pop(1.15)

## Всплывающее число/текст над картой.
## label — название способности: шрифт поуже, надписи соседних героев встают на разную высоту, чтобы не слипаться.
static var _label_alt := 0
func float_text(text: String, col: Color, big := false, label := false) -> void:
	if quiet_text:
		return
	var l := Label3D.new()
	l.text = text
	l.font = CardFaces.f_bold if label else CardFaces.f_title
	l.font_size = 120 if big else (66 if label else 84)
	l.pixel_size = 0.003
	l.modulate = col
	l.outline_size = 22
	l.outline_modulate = Color(0.1, 0.05, 0.03, 1)
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.render_priority = 10
	l.outline_render_priority = 9
	l.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	l.position = position + Vector3(randf_range(-0.25, 0.25), 1.9, 0.2)
	if label:
		_label_alt = (_label_alt + 1) % 3
		l.position = position + Vector3(0, 1.75 + 0.32 * _label_alt, 0.2)
		l.width = 360.0
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	get_parent().add_child(l)
	var tw := l.create_tween().set_parallel(true)
	tw.tween_property(l, "position:y", l.position.y + 0.9, 0.9).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(l, "modulate:a", 0.0, 0.45).set_delay(0.5)
	tw.chain().tween_callback(l.queue_free)
