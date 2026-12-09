class_name Hud
extends CanvasLayer
## Интерфейс поверх 3D-стола: верхняя панель, боковая панель (рука, союзы стихий, карта, журнал),
## нижняя панель (золото, кнопки, магазин), рука магии, подсказки, всплывающие сообщения, оверлеи.
## Сам ничего не решает: шлёт act(name, arg) в контроллер игры.

signal act(name: String, arg: Variant)

const SIDE_W := 300
const BOTTOM_H := 186
const TOP_H := 50

var root: Control
var top: PanelContainer
var side: PanelContainer
var bottom: PanelContainer
var lbl_round: Label
var bar_me: ProgressBar
var bar_foe: ProgressBar
var lbl_me: Label
var lbl_foe: Label
var lbl_foe_name: Label
var chips_box: HBoxContainer
var hand_chip: Label
var trait_chips: HBoxContainer
var btn_side: Button
var btn_sound: Button
# боковая панель
var hand_name: Label
var hand_bonus: Label
var hand_cards: HFlowContainer
var traits_grid: GridContainer
var classes_grid: GridContainer
var augs_section: VBoxContainer
var augs_label: Label
var info_box: VBoxContainer
var info_tex: TextureRect
var info_title: Label
var info_text: Label
var log_box: RichTextLabel
# нижняя панель
var lbl_gold: Label
var lbl_income: Label
var lbl_level: Label
var bar_xp: ProgressBar
var lbl_xp: Label
var lbl_odds: RichTextLabel
var econ_box: VBoxContainer
var timer_box: PanelContainer
var timer_lbl: Label
var shop_head: Label
var btns := {}
var shop_box: HBoxContainer
var magic_box: HBoxContainer
var shop_buttons: Array = []
var magic_buttons: Array = []
var shop_grid: GridContainer
var speed_grid: GridContainer
# рука магии
var hand_box: HBoxContainer
var hand_title: Label
var hand_buttons: Array = []
# прочее
var hint: PanelContainer
var hint_lbl: Label
var toasts: VBoxContainer
signal overlay_changed(shown: bool)
signal title_changed(on: bool)
var title_mode := false
var hand_col: VBoxContainer
var overlay_cc: CenterContainer
var title_shade: TextureRect
var overlay: Control
var overlay_panel: PanelContainer
var banner: Label
var boss_box: PanelContainer
var boss_name: Label
var boss_fill: ColorRect
var boss_lag: ColorRect
var boss_hp_lbl: Label
var _boss_w := 330.0
var step_lbl: Label
var table_box: PanelContainer      # сетевая игра: «Стол» — ОЗ всех игроков и следующий соперник (слева)
var table_list: VBoxContainer
var table_next: Label
var right_col: VBoxContainer       # правый верхний угол: полоса Стража, «Ход N», подсказка — не закрывают карты соперника
const RIGHT_W := 370

func _ready() -> void:
	layer = 5
	root = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = UiTheme.build()
	root.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	add_child(root)
	_build_top()
	_build_side()
	_build_bottom()
	_build_hand()
	_build_table()
	_build_misc()

# ---------- построение ----------
func _btn(text: String, action: String, variation := "", arg: Variant = null) -> Button:
	var b := Button.new()
	b.text = text
	if variation != "":
		b.theme_type_variation = variation
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(func():
		Sfx.play("stone")
		act.emit(action, arg))
	return b

func _label(text := "", variation := "", size := 0) -> Label:
	var l := Label.new()
	l.text = text
	if variation != "":
		l.theme_type_variation = variation
	if size > 0:
		l.add_theme_font_size_override("font_size", size)
	return l

func _build_top() -> void:
	top = PanelContainer.new()
	top.theme_type_variation = "BarPanel"
	top.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top.custom_minimum_size.y = TOP_H
	root.add_child(top)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	top.add_child(h)
	var rp := PanelContainer.new()
	rp.theme_type_variation = "ChipPanel"
	rp.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl_round = _label(L.t("Раунд 1"), "TitleLabel", 15)
	rp.add_child(lbl_round)
	h.add_child(rp)
	timer_box = PanelContainer.new()
	timer_box.theme_type_variation = "ChipPanel"
	timer_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	timer_box.tooltip_text = L.t("Время на ход в сетевой игре. Вышло — бой начнётся сам, ваши герои встанут на линию.")
	timer_box.visible = false
	timer_lbl = _label("", "TitleLabel", 17)
	timer_box.add_child(timer_lbl)
	h.add_child(timer_box)
	h.add_child(_hp_block(true))
	h.add_child(_hp_block(false))
	# покерная рука и союзы стихий — коротко, прямо в верхней полосе
	var hp := PanelContainer.new()
	hp.theme_type_variation = "ChipPanel"
	hp.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hp.tooltip_text = L.t("Ваша покерная рука: комбинация из героев на линии боя и её бонус всему отряду.")
	hand_chip = _label(L.t("Старшая карта"), "TitleLabel", 15)
	hand_chip.add_theme_color_override("font_color", UiTheme.GOLD)
	hp.add_child(hand_chip)
	h.add_child(hp)
	hp.visible = false        # 2.6.0: рука — на табличке у линии боя, вверху не дублируем
	trait_chips = HBoxContainer.new()
	trait_chips.add_theme_constant_override("separation", 4)
	h.add_child(trait_chips)
	trait_chips.visible = false   # стихии горят на арене; подробно — в «Сведениях»
	chips_box = HBoxContainer.new()
	chips_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chips_box.add_theme_constant_override("separation", 8)
	h.add_child(chips_box)
	btn_side = _btn(L.t("Сведения"), "side", "GhostButton")
	btn_side.tooltip_text = L.t("Показать или скрыть панель: рука, союзы стихий, описание карты и журнал боя.")
	h.add_child(btn_side)
	btn_sound = _btn(L.t("Звук"), "sound", "GhostButton")
	btn_sound.tooltip_text = L.t("Включить или выключить звук")
	h.add_child(btn_sound)
	btn_sound.visible = false     # 2.6.0: звук и правила — в «Меню»
	var mb := _btn(L.t("Меню"), "pause", "GhostButton")
	mb.tooltip_text = L.t("Звук, правила, настройки, выход в главное меню")
	h.add_child(mb)

func _hp_block(me: bool) -> Control:
	var v := HBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	var ic := TextureRect.new()
	ic.texture = UiTheme.icon("heart")
	ic.custom_minimum_size = Vector2(22, 22)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	var name_l := _label(L.t("Вы") if me else L.t("Соперник"), "MutedLabel", 15)
	if not me:
		name_l.clip_text = true
		name_l.custom_minimum_size.x = 96
		name_l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var bar := ProgressBar.new()
	bar.custom_minimum_size = Vector2(120, 12)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.max_value = Data.START_HP
	bar.value = Data.START_HP
	bar.show_percentage = false
	if not me:
		bar.theme_type_variation = "FoeBar"
	var val := _label("100", "TitleLabel", 18)
	v.add_child(ic); v.add_child(name_l); v.add_child(bar); v.add_child(val)
	if me:
		bar_me = bar; lbl_me = val
	else:
		bar_foe = bar; lbl_foe = val; lbl_foe_name = name_l
	return v

func _section(title: String) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	v.add_child(_label(title.to_upper(), "HeaderLabel"))
	return v

func _build_side() -> void:
	side = PanelContainer.new()
	side.anchor_left = 1; side.anchor_right = 1; side.anchor_top = 0; side.anchor_bottom = 1
	side.offset_left = -SIDE_W - 10; side.offset_right = -10; side.offset_top = TOP_H + 10; side.offset_bottom = -BOTTOM_H - 20
	side.visible = false
	root.add_child(side)
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	side.add_child(sc)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 10)
	sc.add_child(v)
	# рука
	var hs := _section(L.t("Ваша рука"))
	hand_name = _label(L.t("Старшая карта"), "TitleLabel", 24)
	hand_bonus = _label(L.t("без бонуса"), "MutedLabel")
	hand_cards = HFlowContainer.new()
	hand_cards.add_theme_constant_override("h_separation", 4)
	hs.add_child(hand_name); hs.add_child(hand_cards); hs.add_child(hand_bonus)
	v.add_child(hs)
	v.add_child(HSeparator.new())
	# союзы
	var ts := _section(L.t("Союзы стихий"))
	traits_grid = GridContainer.new()
	traits_grid.columns = 2
	traits_grid.add_theme_constant_override("h_separation", 6)
	traits_grid.add_theme_constant_override("v_separation", 6)
	ts.add_child(traits_grid)
	v.add_child(ts)
	v.add_child(HSeparator.new())
	# 2.8.0: союзы классов и аугменты
	var cs2 := _section(L.t("Союзы классов"))
	classes_grid = GridContainer.new()
	classes_grid.columns = 2
	classes_grid.add_theme_constant_override("h_separation", 6)
	classes_grid.add_theme_constant_override("v_separation", 6)
	cs2.add_child(classes_grid)
	v.add_child(cs2)
	v.add_child(HSeparator.new())
	augs_section = _section(L.t("Аугменты"))
	augs_label = _label("", "", 14)
	augs_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	augs_label.custom_minimum_size.x = SIDE_W - 50
	augs_section.add_child(augs_label)
	v.add_child(augs_section)
	v.add_child(HSeparator.new())
	# карта
	var cs := _section(L.t("Карта"))
	info_box = VBoxContainer.new()
	var ih := HBoxContainer.new()
	info_tex = TextureRect.new()
	info_tex.custom_minimum_size = Vector2(96, 134)
	info_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	info_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	info_title = _label("", "TitleLabel", 17)
	info_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ih.add_child(info_tex); ih.add_child(info_title)
	info_text = _label(L.t("Наведите на карту, чтобы увидеть способность."), "", 15)
	info_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info_text.custom_minimum_size.x = SIDE_W - 50
	info_box.add_child(ih); info_box.add_child(info_text)
	cs.add_child(info_box)
	v.add_child(cs)
	v.add_child(HSeparator.new())
	# журнал
	var ls := _section(L.t("Журнал боя"))
	log_box = RichTextLabel.new()
	log_box.bbcode_enabled = true
	log_box.fit_content = true
	log_box.scroll_active = false
	log_box.custom_minimum_size = Vector2(SIDE_W - 50, 60)
	log_box.add_theme_font_size_override("normal_font_size", 14)
	log_box.add_theme_color_override("default_color", UiTheme.MUTED)
	ls.add_child(log_box)
	v.add_child(ls)

func _build_bottom() -> void:
	bottom = PanelContainer.new()
	bottom.anchor_left = 0; bottom.anchor_right = 1; bottom.anchor_top = 1; bottom.anchor_bottom = 1
	bottom.offset_top = -BOTTOM_H - 10; bottom.offset_bottom = -10; bottom.offset_left = 10; bottom.offset_right = -10
	root.add_child(bottom)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 16)
	bottom.add_child(h)
	# экономика
	var econ := VBoxContainer.new()
	econ.custom_minimum_size.x = 180
	econ.add_theme_constant_override("separation", 4)
	var gh := HBoxContainer.new()
	var coin := TextureRect.new()
	coin.texture = UiTheme.icon("coin")
	coin.custom_minimum_size = Vector2(28, 28)
	coin.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	coin.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	lbl_gold = _label("0", "TitleLabel", 30)
	lbl_income = _label("", "MutedLabel")
	gh.add_child(coin); gh.add_child(lbl_gold); gh.add_child(lbl_income)
	lbl_level = _label(L.t("Уровень 1 · поле до 2 карт"), "", 15)
	bar_xp = ProgressBar.new()
	bar_xp.theme_type_variation = "XpBar"
	bar_xp.custom_minimum_size = Vector2(180, 8)
	bar_xp.show_percentage = false
	lbl_xp = _label("", "MutedLabel")
	lbl_odds = RichTextLabel.new()
	lbl_odds.bbcode_enabled = true
	lbl_odds.fit_content = true
	lbl_odds.scroll_active = false
	lbl_odds.custom_minimum_size = Vector2(200, 22)
	lbl_odds.add_theme_font_size_override("normal_font_size", 13)
	lbl_odds.custom_minimum_size = Vector2(200, 22)
	econ.add_child(gh); econ.add_child(lbl_level); econ.add_child(bar_xp); econ.add_child(lbl_xp); econ.add_child(lbl_odds)
	lbl_odds.visible = false      # 2.6.0: шансы — в подсказке при наведении на уровень
	econ.mouse_filter = Control.MOUSE_FILTER_PASS
	econ_box = econ
	h.add_child(econ)
	# кнопки магазина
	shop_grid = GridContainer.new()
	shop_grid.columns = 2
	shop_grid.add_theme_constant_override("h_separation", 8)
	shop_grid.add_theme_constant_override("v_separation", 8)
	var tips := {
		"reroll": L.t("Обновить витрину: 5 новых героев и 2 карты магии. Стоит 2 золота (после поражения первое обновление бесплатно)."),
		"xp": L.t("Купить 4 опыта за 4 золота. Новый уровень — больше героев на поле и выше шанс сильных карт."),
		"lock": L.t("Сохранить витрину: в следующем раунде магазин не обновится, и эти карты можно будет купить позже."),
		"sell": L.t("Продать выбранного героя (клик по карте на столе). Можно и просто перетащить карту на монеты."),
		"allin": L.t("Ва-банк, когда вы отстаёте: победа — соперник теряет вдвое больше ОЗ, поражение — вы в 1,5 раза больше. Раз в 3 раунда."),
		"fight": L.t("Начать бой. Герои на линии сражаются сами, заклинания из руки магии можно разыграть в бою."),
	}
	for spec in [["reroll", L.t("Новые карты"), "BlueButton", 2], ["xp", L.t("Опыт +4"), "BlueButton", 4], ["lock", L.t("Сохранить витрину"), "", 0],
			["sell", L.t("Продать"), "", 0], ["allin", L.t("Ва-банк"), "RedButton", 0], ["fight", L.t("В бой!"), "GoldButton", 0]]:
		var b := _btn(spec[1], spec[0], spec[2])
		b.custom_minimum_size = Vector2(168, 40)
		b.tooltip_text = tips[spec[0]]
		if spec[3] > 0:
			_price(b, spec[3])
		btns[spec[0]] = b
		shop_grid.add_child(b)
	h.add_child(shop_grid)
	# кнопки боя (скорость)
	speed_grid = GridContainer.new()
	speed_grid.columns = 2
	speed_grid.add_theme_constant_override("h_separation", 8)
	speed_grid.add_theme_constant_override("v_separation", 8)
	for spec in [["speed", L.t("Скорость ×1"), 1], ["speed", L.t("Скорость ×2"), 2], ["speed", L.t("Скорость ×4"), 4], ["skip", L.t("Пропустить"), null]]:
		var b := _btn(spec[1], spec[0], "", spec[2])
		b.custom_minimum_size = Vector2(168, 40)
		btns[L.f("%s%s", [spec[0], str(spec[2]) if spec[2] != null else ""])] = b
		speed_grid.add_child(b)
	speed_grid.visible = false
	h.add_child(speed_grid)
	# витрина
	shop_box = HBoxContainer.new()
	shop_box.add_theme_constant_override("separation", 14)
	shop_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	shop_box.alignment = BoxContainer.ALIGNMENT_BEGIN
	var heroes := VBoxContainer.new()
	heroes.add_theme_constant_override("separation", 2)
	shop_head = _label(L.t("ГЕРОИ · клик — купить, цена справа сверху"), "HeaderLabel")
	heroes.add_child(shop_head)
	var hrow := HBoxContainer.new()
	hrow.add_theme_constant_override("separation", 8)
	for i in 5:
		var tb := _card_button("buy", i, 112)
		shop_buttons.append(tb)
		hrow.add_child(tb)
	heroes.add_child(hrow)
	shop_box.add_child(heroes)
	shop_box.add_child(VSeparator.new())
	var magic := VBoxContainer.new()
	magic.add_theme_constant_override("separation", 2)
	var mh := _label(L.t("✦ МАГИЯ · заклинания"), "HeaderLabel")
	mh.add_theme_color_override("font_color", MAGIC_COL.lightened(0.35))
	magic.add_child(mh)
	var mrow := HBoxContainer.new()
	mrow.add_theme_constant_override("separation", 10)
	for i in 2:
		var tb := _card_button("buy_magic", i, 112)
		_magic_glow(tb)
		magic_buttons.append(tb)
		mrow.add_child(tb)
	magic.add_child(mrow)
	shop_box.add_child(magic)
	h.add_child(shop_box)

const MAGIC_COL := Color("b06ae8")

## Карта магии: светлая фиолетовая кайма и мягкое сияние позади, чтобы её было видно на тёмной панели.
func _magic_glow(tb: TextureButton) -> void:
	var p := Panel.new()
	p.name = "glow"
	p.show_behind_parent = true
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.set_anchors_preset(Control.PRESET_FULL_RECT)
	p.offset_left = -3; p.offset_top = -3; p.offset_right = 3; p.offset_bottom = 3
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(MAGIC_COL, 0.35)
	sb.border_color = MAGIC_COL.lightened(0.25)
	sb.set_border_width_all(3)
	sb.set_corner_radius_all(9)
	sb.shadow_color = Color(MAGIC_COL, 0.55)
	sb.shadow_size = 10
	p.add_theme_stylebox_override("panel", sb)
	tb.add_child(p)
	tb.move_child(p, 0)
	var tw := p.create_tween().set_loops()
	tw.tween_property(p, "modulate:a", 0.55, 1.1).set_trans(Tween.TRANS_SINE)
	tw.tween_property(p, "modulate:a", 1.0, 1.1).set_trans(Tween.TRANS_SINE)

## Цена на кнопке: монета и число справа.
func _price(b: Button, n: int) -> void:
	var hb := HBoxContainer.new()
	hb.name = "price"
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.anchor_left = 1; hb.anchor_right = 1; hb.anchor_top = 0.5; hb.anchor_bottom = 0.5
	hb.offset_left = -46; hb.offset_right = -14; hb.offset_top = -10; hb.offset_bottom = 10
	hb.add_theme_constant_override("separation", 3)
	var ic := TextureRect.new()
	ic.texture = UiTheme.icon("coin")
	ic.custom_minimum_size = Vector2(16, 16)
	ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var l := _label(str(n), "TitleLabel", 15)
	l.name = "n"
	l.add_theme_color_override("font_color", Color("ffe9a8"))
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_color_override("font_outline_color", Color(0.03, 0.04, 0.06, 0.85))
	hb.add_child(ic); hb.add_child(l)
	b.add_child(hb)
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT

func set_price(key: String, text: String) -> void:
	var b: Button = btns[key]
	if b.has_node("price/n"):
		(b.get_node("price/n") as Label).text = text

func toggle_side() -> void:
	side.visible = not side.visible
	btn_side.text = L.t("Скрыть") if side.visible else L.t("Сведения")
	_place_right_col()

func _card_button(action: String, i: int, w := 120) -> TextureButton:
	var tb := TextureButton.new()
	tb.ignore_texture_size = true
	tb.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	tb.custom_minimum_size = Vector2(w, w * 1.4)
	tb.focus_mode = Control.FOCUS_NONE
	tb.pressed.connect(func():
		Sfx.play("stone_soft")
		act.emit(action, i))
	var big := w >= 100
	for spec in [["st", Vector2(0.5, 0), HORIZONTAL_ALIGNMENT_CENTER], ["tl", Vector2(0, 0), HORIZONTAL_ALIGNMENT_LEFT], ["tr", Vector2(1, 0), HORIZONTAL_ALIGNMENT_RIGHT],
			["bl", Vector2(0, 1), HORIZONTAL_ALIGNMENT_LEFT], ["br", Vector2(1, 1), HORIZONTAL_ALIGNMENT_RIGHT]]:
		var l := Label.new()
		l.name = spec[0]
		l.theme_type_variation = "TitleLabel"
		l.add_theme_font_size_override("font_size", 19 if big else 16)
		l.add_theme_constant_override("outline_size", 7)
		l.add_theme_color_override("font_outline_color", Color(0.03, 0.03, 0.05, 0.95))
		l.horizontal_alignment = spec[2]
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.anchor_left = spec[1].x; l.anchor_right = spec[1].x
		l.anchor_top = spec[1].y; l.anchor_bottom = spec[1].y
		var lw := 60.0
		l.offset_left = 4.0 if spec[1].x == 0 else (-lw - 4.0 if spec[1].x == 1 else -lw)
		l.offset_right = lw + 4.0 if spec[1].x == 0 else (-4.0 if spec[1].x == 1 else lw)
		l.offset_top = 0.0 if spec[1].y == 0 else -24.0
		l.offset_bottom = 24.0 if spec[1].y == 0 else 0.0
		tb.add_child(l)
	# имя на ленте — подписью поверх (лицо карты запекается без имени), в том же стиле, что и на столе
	var nm := Label.new()
	nm.name = "nm"
	nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	nm.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	nm.add_theme_font_override("font", CardFaces.f_title)
	nm.add_theme_color_override("font_color", CardFaces.NAME_COL)
	nm.add_theme_constant_override("outline_size", maxi(3, int(w * 0.035)))
	nm.add_theme_color_override("font_outline_color", CardFaces.NAME_OUT)
	nm.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	nm.add_theme_constant_override("shadow_offset_y", 1 if w < 200 else 2)
	nm.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nm.anchor_left = 0; nm.anchor_right = 1
	nm.anchor_top = 362.0 / 716.0; nm.anchor_bottom = 408.0 / 716.0
	nm.offset_left = 2; nm.offset_right = -2; nm.offset_top = -3; nm.offset_bottom = 3
	tb.add_child(nm)
	# наведение: лёгкое увеличение от нижнего края (масштаб, а не сдвиг — карта не «уплывает»)
	tb.resized.connect(func(): tb.pivot_offset = Vector2(tb.size.x * 0.5, tb.size.y))
	tb.mouse_entered.connect(func():
		act.emit("hover_" + action, i)
		if tb.has_meta("tw"): (tb.get_meta("tw") as Tween).kill()
		var tw := tb.create_tween()
		tw.tween_property(tb, "scale", Vector2(1.07, 1.07), 0.1)
		tb.set_meta("tw", tw))
	tb.mouse_exited.connect(func():
		act.emit("hover_none", null)
		if tb.has_meta("tw"): (tb.get_meta("tw") as Tween).kill()
		var tw := tb.create_tween()
		tw.tween_property(tb, "scale", Vector2.ONE, 0.1)
		tb.set_meta("tw", tw))
	return tb

func _build_hand() -> void:
	var v := VBoxContainer.new()
	v.position = Vector2(16, TOP_H + 10)
	root.add_child(v)
	hand_col = v
	hand_title = _label(L.t("Рука магии 0/5"), "HeaderLabel", 16)
	v.add_child(hand_title)
	hand_box = HBoxContainer.new()
	hand_box.add_theme_constant_override("separation", 6)
	v.add_child(hand_box)
	for i in Data.HAND_MAX:
		var tb := _card_button("hand", i, 80)
		_magic_glow(tb)
		hand_buttons.append(tb)
		hand_box.add_child(tb)

func _build_misc() -> void:
	right_col = VBoxContainer.new()
	right_col.anchor_left = 1; right_col.anchor_right = 1
	right_col.offset_top = TOP_H + 10
	right_col.custom_minimum_size.x = RIGHT_W
	right_col.add_theme_constant_override("separation", 6)
	right_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(right_col)
	_place_right_col()
	_build_boss_bar()
	step_lbl = _label("", "TitleLabel", 24)
	step_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	step_lbl.add_theme_constant_override("outline_size", 10)
	step_lbl.add_theme_color_override("font_outline_color", Color(0.1, 0.05, 0.03))
	step_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_col.add_child(step_lbl)
	hint = PanelContainer.new()
	hint.theme_type_variation = "TooltipPanel"
	hint.self_modulate = Color(1, 1, 1, 0.82)   # подложка полупрозрачная, текст — чёткий
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint_lbl = _label("", "", 16)
	hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_lbl.custom_minimum_size.x = RIGHT_W - 36
	hint.add_child(hint_lbl)
	right_col.add_child(hint)
	banner = _label("", "TitleLabel", 52)
	banner.set_anchors_preset(Control.PRESET_CENTER)
	banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	banner.grow_vertical = Control.GROW_DIRECTION_BOTH
	banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner.add_theme_constant_override("outline_size", 18)
	banner.add_theme_color_override("font_outline_color", Color(0.12, 0.06, 0.03))
	banner.modulate.a = 0
	banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(banner)
	toasts = VBoxContainer.new()
	toasts.anchor_left = 0.5; toasts.anchor_right = 0.5
	toasts.offset_top = TOP_H + 130
	toasts.grow_horizontal = Control.GROW_DIRECTION_BOTH
	toasts.alignment = BoxContainer.ALIGNMENT_BEGIN
	toasts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(toasts)
	overlay = Control.new()
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.visible = false
	var dim := ColorRect.new()
	dim.color = DIM_COLOR
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(dim)
	# титульный экран: тёмный градиент слева под меню, стол справа остаётся ярким
	var gt := GradientTexture2D.new()
	var gr := Gradient.new()
	gr.set_color(0, Color(0.03, 0.02, 0.04, 0.78))
	gr.set_color(1, Color(0.03, 0.02, 0.04, 0.0))
	gr.add_point(0.45, Color(0.03, 0.02, 0.04, 0.55))
	gt.gradient = gr
	gt.fill_to = Vector2(1, 0)
	gt.width = 256
	gt.height = 4
	title_shade = TextureRect.new()
	title_shade.texture = gt
	title_shade.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	title_shade.stretch_mode = TextureRect.STRETCH_SCALE
	title_shade.set_anchors_preset(Control.PRESET_FULL_RECT)
	title_shade.anchor_right = 0.75
	title_shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_shade.visible = false
	overlay.add_child(title_shade)
	var cc := CenterContainer.new()
	cc.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay_cc = cc
	overlay.add_child(cc)
	overlay_panel = PanelContainer.new()
	overlay_panel.theme_type_variation = "ParchmentPanel"
	cc.add_child(overlay_panel)
	root.add_child(overlay)

## Табло «Стол» слева под рукой магии: у кого сколько ОЗ и с кем следующий бой.
func _build_table() -> void:
	table_box = PanelContainer.new()
	table_box.theme_type_variation = "ChipPanel"
	table_box.position = Vector2(10, TOP_H + 222)
	table_box.custom_minimum_size.x = 214
	table_box.visible = false
	table_box.mouse_filter = Control.MOUSE_FILTER_PASS
	table_box.tooltip_text = L.t("Все игроки за столом и их очки здоровья. ⚔ — ваш соперник в следующем бою.")
	root.add_child(table_box)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 3)
	table_box.add_child(v)
	table_next = _label("", "TitleLabel", 15)
	table_next.add_theme_color_override("font_color", UiTheme.GOLD)
	table_next.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	table_next.custom_minimum_size.x = 196
	v.add_child(table_next)
	table_list = VBoxContainer.new()
	table_list.add_theme_constant_override("separation", 2)
	v.add_child(table_list)

## rows: [{name, hp, alive, place, me, next}] (пусто — табло скрыто).
func set_table(rows: Array, next_text: String) -> void:
	table_box.visible = not rows.is_empty()
	if rows.is_empty():
		return
	table_next.text = next_text
	table_next.visible = next_text != ""
	for c in table_list.get_children():
		c.queue_free()
	for r in rows:
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 6)
		var mark := _label("⚔" if r.next else "", "", 15)
		mark.custom_minimum_size.x = 16
		mark.add_theme_color_override("font_color", Color("e06a5a"))
		var nm := _label((L.t("Вы") if r.me else String(r.name)) + (L.t(" · нет связи") if r.get("off", false) else ""), "", 15)
		if r.get("off", false):
			nm.tooltip_text = L.t("Нет связи: место ждёт игрока до 3 минут, пока за него играет его прошлое поле.")
			nm.mouse_filter = Control.MOUSE_FILTER_PASS
			h.modulate = Color(1, 1, 1, 0.6)
		nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm.clip_text = true
		nm.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		nm.custom_minimum_size.x = 100
		var val := _label(str(r.hp) if r.alive else L.f("%d-е", int(r.place)), "TitleLabel", 15)
		val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		val.custom_minimum_size.x = 44
		if r.me:
			nm.add_theme_color_override("font_color", UiTheme.GOLD)
		elif r.next:
			nm.add_theme_color_override("font_color", Color("f0a090"))
		if not r.alive:
			h.modulate = Color(1, 1, 1, 0.45)
		var ic := TextureRect.new()
		ic.texture = UiTheme.icon("heart")
		ic.custom_minimum_size = Vector2(14, 14)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ic.visible = r.alive
		h.add_child(mark); h.add_child(nm); h.add_child(ic); h.add_child(val)
		table_list.add_child(h)

## Таймер хода (сеть): secs < 0 — спрятать; waiting — вы уже нажали «В бой!», ждём остальных.
func set_timer(secs: int, waiting := false) -> void:
	timer_box.visible = secs >= 0
	if secs < 0:
		return
	timer_lbl.text = (L.t("Ждём других: %d с") if waiting else L.t("Ход: %d с")) % secs
	timer_lbl.add_theme_color_override("font_color", Color("ff6a55") if secs <= 10 and not waiting else (UiTheme.MUTED if waiting else UiTheme.GOLD))

# ---------- обновление ----------
var _hp_prev := {"me": -1, "foe": -1}
var _foe_prev_name := ""
var _hp_tw := {}

## Новая партия или загрузка — без анимации «−N» от прошлой партии.
func reset_hp() -> void:
	_hp_prev = {"me": -1, "foe": -1}
	_foe_prev_name = ""

func set_hp(me: int, foe: int, foe_name := "Соперник") -> void:
	_hp_to(bar_me, lbl_me, me, "me", true)
	_hp_to(bar_foe, lbl_foe, foe, "foe", foe_name == _foe_prev_name)
	_foe_prev_name = foe_name
	lbl_foe_name.text = foe_name

## ОЗ уменьшились — полоса плавно убывает, над числом всплывает «−N» (2.6.0).
func _hp_to(bar: ProgressBar, lbl: Label, v: int, k: String, same: bool) -> void:
	var prev: int = int(_hp_prev[k])
	_hp_prev[k] = v
	if prev == v:
		return
	lbl.text = str(v)
	if _hp_tw.has(k) and (_hp_tw[k] as Tween).is_valid():
		(_hp_tw[k] as Tween).kill()
	if not same or prev < 0 or v > prev:
		bar.value = v
		return
	var tw := bar.create_tween()
	_hp_tw[k] = tw
	tw.tween_property(bar, "value", float(v), 0.7).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	var f := _label("−%d" % (prev - v), "TitleLabel", 22)
	f.add_theme_color_override("font_color", Color("ff7a66"))
	f.add_theme_constant_override("outline_size", 8)
	f.add_theme_color_override("font_outline_color", Color(0.12, 0.04, 0.03))
	f.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(f)
	f.global_position = lbl.global_position + Vector2(-4, 18)
	var ft := f.create_tween()
	ft.set_parallel(true)
	ft.tween_property(f, "global_position:y", f.global_position.y + 34, 1.3).set_ease(Tween.EASE_OUT)
	ft.tween_property(f, "modulate:a", 0.0, 1.3).set_delay(0.5)
	ft.chain().tween_callback(f.queue_free)
	lbl.modulate = Color(1, 0.45, 0.4)
	lbl.create_tween().tween_property(lbl, "modulate", Color.WHITE, 0.8)

func set_chips(items: Array) -> void:
	for c in chips_box.get_children():
		c.queue_free()
	for t in items:
		var p := PanelContainer.new()
		p.theme_type_variation = "ChipPanel"
		var l := _label(t, "", 15)
		p.add_child(l)
		chips_box.add_child(p)

## 2.8.0: союзы классов (Rules.class_levels) и аугменты игрока в «Сведениях».
func set_class_info(classes: Dictionary, augs: Array) -> void:
	for c in classes_grid.get_children():
		c.queue_free()
	for k in Data.CLASS_KEYS:
		var ci: Dictionary = Data.CLASSES[k]
		var n: int = int(classes.get("n", {}).get(k, 0))
		var lv: int = int(classes.get("lv", {}).get(k, 0))
		var need2: int = 3 if augs.has("mentor") else 4
		var cell := PanelContainer.new()
		cell.theme_type_variation = "ChipPanel"
		cell.custom_minimum_size = Vector2(126, 58)
		cell.modulate = Color.WHITE if lv > 0 else Color(1, 1, 1, 0.6)
		cell.tooltip_text = L.f("%s — %s.\n2 разных героя: %s\n%d: %s\nБонус получают только герои этого класса.", [ci.n, ci.about, ci.desc1, need2, ci.desc2])
		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 0)
		var t := _label(L.f("%s %d/%d", [ci.n, n, 2 if n < 2 else need2]), "TitleLabel", 15)
		t.add_theme_color_override("font_color", (ci.color as Color).lightened(0.3))
		var dsc := _label(Data.class_text(k, max(lv, 1)), "MutedLabel", 13)
		dsc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		dsc.custom_minimum_size.x = 110
		vb.add_child(t); vb.add_child(dsc)
		cell.add_child(vb)
		classes_grid.add_child(cell)
	augs_section.visible = not augs.is_empty()
	var lines: Array = []
	for a in augs:
		if Data.AUGS.has(a):
			lines.append(L.f("• %s — %s", [Data.AUGS[a].n, Data.AUGS[a].d]))
	augs_label.text = "\n".join(lines)

func set_hand_info(hand_key: String, cards: Array, traits: Dictionary) -> void:
	var bonus: String = Data.hand_text(hand_key)
	hand_chip.text = L.t(Data.HANDS[hand_key].n) + ("" if bonus == L.t("без бонуса") else " · " + bonus)
	for c in trait_chips.get_children():
		c.queue_free()
	for s in ["S", "H", "D", "C"]:
		var su: Dictionary = Data.SUITS[s]
		var n_: int = traits.n[s]
		var lv_: int = traits.lv[s]
		var chip := PanelContainer.new()
		chip.theme_type_variation = "ChipPanel"
		chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		chip.modulate = Color.WHITE if lv_ > 0 else Color(1, 1, 1, 0.5)
		chip.tooltip_text = L.f("%s: %d из %d разных героев.\n2 героя: %s\n4 героя: %s", [su.name, n_, 2 if n_ < 2 else 4, Data.trait_text(s, 1), Data.trait_text(s, 2)])
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 3)
		var em := TextureRect.new()
		em.texture = UiTheme.icon("element_" + String(su.key))
		em.custom_minimum_size = Vector2(18, 18)
		em.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		em.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		var l := _label(str(n_), "TitleLabel", 14)
		l.add_theme_color_override("font_color", su.color.lightened(0.4))
		hb.add_child(em); hb.add_child(l)
		chip.add_child(hb)
		trait_chips.add_child(chip)
	hand_name.text = Data.HANDS[hand_key].n
	hand_bonus.text = Data.hand_text(hand_key)
	for c in hand_cards.get_children():
		c.queue_free()
	for u in cards:
		var d: Dictionary = Data.HEROES[u.id]
		var p := PanelContainer.new()
		p.theme_type_variation = "ChipPanel"
		var l := _label(Rules.rank_label(int(d.r)) + Data.SUITS[d.s].sym, "TitleLabel", 17)
		l.add_theme_color_override("font_color", Data.SUITS[d.s].color.lightened(0.35))
		p.add_child(l)
		hand_cards.add_child(p)
	for c in traits_grid.get_children():
		c.queue_free()
	for s in ["S", "H", "D", "C"]:
		var su: Dictionary = Data.SUITS[s]
		var n: int = traits.n[s]
		var lv: int = traits.lv[s]
		var cell := PanelContainer.new()
		cell.theme_type_variation = "ChipPanel"
		cell.custom_minimum_size = Vector2(126, 62)
		cell.modulate = Color.WHITE if lv > 0 else Color(1, 1, 1, 0.6)
		var hb := HBoxContainer.new()
		var em := TextureRect.new()
		em.texture = UiTheme.icon("element_" + String(su.key))
		em.custom_minimum_size = Vector2(26, 26)
		em.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		em.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		em.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 0)
		var t := _label(L.f("%s %d/%d", [su.name, n, 2 if n < 2 else 4]), "TitleLabel", 15)
		t.add_theme_color_override("font_color", su.color.lightened(0.4))
		var dsc := _label(Data.trait_text(s, max(lv, 1)), "MutedLabel", 13)
		dsc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		dsc.custom_minimum_size.x = 82
		vb.add_child(t); vb.add_child(dsc)
		hb.add_child(em); hb.add_child(vb)
		cell.add_child(hb)
		traits_grid.add_child(cell)

func show_info(tex: Texture2D, title: String, text: String) -> void:
	info_tex.texture = tex
	info_title.text = title
	info_text.text = text

func add_log(text: String, col := "") -> void:
	if col != "":
		log_box.append_text(L.f("[color=%s]%s[/color]\n", [col, text]))
	else:
		log_box.append_text(text + "\n")
	var lines := log_box.get_parsed_text().split("\n")
	if lines.size() > 40:
		log_box.clear()
		log_box.append_text("\n".join(lines.slice(lines.size() - 30)))

func clear_log() -> void:
	log_box.clear()

func set_econ(gold: int, income_text: String, level: int, xp: int, xp_need: int, cap: int) -> void:
	lbl_gold.text = str(gold)
	lbl_income.text = income_text
	lbl_level.text = L.f("Уровень %d · поле до %d карт", [level, cap])
	bar_xp.max_value = maxi(1, xp_need)
	bar_xp.value = xp if xp_need > 0 else xp_need
	lbl_xp.text = (L.f("%d/%d опыта", [xp, xp_need])) if xp_need > 0 else L.t("Максимальный уровень")
	var o: Array = Data.ODDS[level]
	var cols := ["#c9bfae", "#7fc77a", "#6fa3e8", "#c07ad8", "#f0c24f"]
	var parts := []
	for i in 5:
		parts.append(L.f("[color=%s]%d%%[/color]", [cols[i], o[i]]))
	lbl_odds.text = L.t("Шансы: ") + "  ".join(parts)
	econ_box.tooltip_text = L.f("Уровень %d: на поле до %d героев.\nШансы героев в магазине по цене 1 · 2 · 3 · 4 · 5 золота:\n%d%% · %d%% · %d%% · %d%% · %d%%", [level, cap, o[0], o[1], o[2], o[3], o[4]])

func set_shop(ids: Array, gold: int) -> void:
	for i in shop_buttons.size():
		var tb: TextureButton = shop_buttons[i]
		var id = ids[i] if i < ids.size() else null
		tb.visible = true
		if id == null:
			tb.texture_normal = null
			_corner(tb, "", "", "", "", Color.WHITE)
			_set_name(tb, "")
			tb.disabled = true
			tb.modulate = Color(1, 1, 1, 0)
		else:
			tb.texture_normal = CardFaces.face(id, 1, [], null, false)
			tb.disabled = false
			var d: Dictionary = Data.HEROES[id]
			var st: Dictionary = Rules.stats({"id": id, "star": 1})
			_corner(tb, Rules.rank_label(int(d.r)) + Data.SUITS[d.s].sym, str(d.c), str(st.atk), str(st.hp), Data.SUITS[d.s].color.lightened(0.45))
			_set_name(tb, String(d.n))
			tb.modulate = Color.WHITE if gold >= int(Data.HEROES[id].c) else Color(0.55, 0.5, 0.5, 1)

## Подсказка над картой магазина: какую руку она соберёт («→ Тройка»).
func set_shop_badges(texts: Array) -> void:
	# подсказки «→ рука» над картами стоят на месте заголовка — пока они есть, заголовок прячем (не налезают)
	shop_head.modulate.a = 0.0 if texts.any(func(t): return String(t) != "") else 1.0
	for i in shop_buttons.size():
		var l: Label = shop_buttons[i].get_node("st")
		l.text = texts[i] if i < texts.size() else ""
		l.add_theme_color_override("font_color", Color("ffd86a"))
		l.add_theme_font_size_override("font_size", 14)
		l.offset_top = -20.0
		l.offset_bottom = 2.0
		l.offset_left = -70.0
		l.offset_right = 70.0

func set_magic_shop(keys: Array, gold: int, round_n: int) -> void:
	for i in magic_buttons.size():
		var tb: TextureButton = magic_buttons[i]
		var k = keys[i] if i < keys.size() else null
		if k == null:
			tb.texture_normal = null
			_corner(tb, "", "", "", "", Color.WHITE)
			_set_name(tb, "")
			tb.modulate = Color(1, 1, 1, 0)
		else:
			tb.texture_normal = CardFaces.magic_face(k, round_n, false)
			_corner(tb, str(Data.MAGIC[k].c), "", "", "", UiTheme.GOLD)
			_set_name(tb, String(Data.MAGIC[k].n))
			tb.self_modulate = Color(1.18, 1.14, 1.22)   # тёмная фиолетовая рамка — чуть светлее
			tb.modulate = Color.WHITE if gold >= int(Data.MAGIC[k].c) else Color(0.6, 0.55, 0.6, 1)

## Имя крупно поверх ленты (на маленькой карте запечённое имя не читается).
func _set_name(tb: TextureButton, text: String) -> void:
	if not tb.has_node("nm"):
		return
	var l: Label = tb.get_node("nm")
	l.text = text
	var f: Font = CardFaces.f_title
	var cw := tb.custom_minimum_size.x
	var w := cw * 0.86
	var fs := int(cw * 0.135)
	while fs > int(cw * 0.085) and f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > w:
		fs -= 1
	l.add_theme_font_size_override("font_size", fs)

## Подписи на карточной кнопке: ранг (tl), цена (tr), АТК (bl), ОЗ (br).
func _corner(tb: TextureButton, tl: String, tr: String, bl: String, br: String, tl_col: Color) -> void:
	var a: Label = tb.get_node("tl"); a.text = tl; a.add_theme_color_override("font_color", tl_col)
	(tb.get_node("st") as Label).text = ""
	var b: Label = tb.get_node("tr"); b.text = tr; b.add_theme_color_override("font_color", UiTheme.GOLD)
	var c: Label = tb.get_node("bl"); c.text = bl; c.add_theme_color_override("font_color", Color("ff9b8f"))
	var d: Label = tb.get_node("br"); d.text = br; d.add_theme_color_override("font_color", Color("8ff0b0"))

var zoom: TextureButton
var zoom_box: Control
var zoom_class: Label

func _build_zoom() -> void:
	zoom_box = Control.new()
	zoom_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	zoom_box.visible = false
	root.add_child(zoom_box)
	# под оверлеем (окна итогов/наград/меню), а не поверх них
	root.move_child(zoom_box, overlay.get_index())
	zoom = _card_button("zoom", 0, 300)
	zoom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for l in zoom.get_children():
		(l as Label).add_theme_font_size_override("font_size", 30)
		(l as Label).add_theme_constant_override("outline_size", 10)
		(l as Label).offset_top *= 1.4; (l as Label).offset_bottom *= 1.4
	zoom_box.add_child(zoom)
	# 2.8.0: плашка класса под картой
	zoom_class = _label("", "TitleLabel", 18)
	zoom_class.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	zoom_class.add_theme_constant_override("outline_size", 8)
	zoom_class.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	zoom_class.position = Vector2(0, zoom.custom_minimum_size.y + 4)
	zoom_class.size = Vector2(zoom.custom_minimum_size.x, 26)
	zoom_box.add_child(zoom_class)

## Увеличенная карта героя рядом с курсором/картой (всё читается).
func show_zoom_hero(u: Dictionary, near: Vector2) -> void:
	if overlay.visible:
		return
	if zoom == null:
		_build_zoom()
	var d: Dictionary = Data.HEROES[u.id]
	var st: Dictionary = Rules.stats(u)
	zoom.texture_normal = CardFaces.face(u.id, int(u.star), u.get("items", []), u.get("fed"), false)
	_set_name(zoom, String(d.n))
	_corner(zoom, Rules.rank_label(int(d.r)) + Data.SUITS[d.s].sym, str(d.c), str(st.atk), str(st.hp), Data.SUITS[d.s].color.lightened(0.45))
	var sl: Label = zoom.get_node("st")
	sl.text = "★".repeat(int(u.star)) if int(u.star) > 1 else ""
	sl.add_theme_color_override("font_color", Color("ffd45a") if int(u.star) >= 3 else Color("eef3ff"))
	var cls: String = Data.class_of(String(u.id))
	zoom_class.text = (L.t("Класс: ") + String(Data.CLASSES[cls].one)) if cls != "" else ""
	if cls != "":
		zoom_class.add_theme_color_override("font_color", (Data.CLASSES[cls].color as Color).lightened(0.3))
	var vs := root.get_viewport_rect().size
	var sz := zoom.custom_minimum_size
	var pos := near + Vector2(110, -sz.y * 0.6)
	if pos.x + sz.x > vs.x - 20:
		pos.x = near.x - 110 - sz.x
	pos.y = clampf(pos.y, TOP_H + 8, vs.y - BOTTOM_H - sz.y - 24)
	zoom_box.position = pos
	zoom_box.visible = true

func hide_zoom() -> void:
	if zoom_box:
		zoom_box.visible = false

func set_hand(keys: Array, round_n: int, selected := -1, battle := false) -> void:
	hand_title.text = (L.t("Рука магии · заклинаний за бой") if battle else L.t("Рука магии %d/%d")) % ([] if battle else [keys.size(), Data.HAND_MAX])
	for i in hand_buttons.size():
		var tb: TextureButton = hand_buttons[i]
		if i < keys.size():
			tb.visible = true
			tb.texture_normal = CardFaces.magic_face(keys[i], round_n, false)
			_set_name(tb, String(Data.MAGIC[keys[i]].n))
			_corner(tb, "", "", "", "", Color.WHITE)
			var usable: bool = (Data.MAGIC[keys[i]].k == "spell") == battle
			tb.self_modulate = Color(1.18, 1.14, 1.22)
			(tb.get_node("glow") as Control).visible = usable
			tb.modulate = Color(1.15, 1.08, 0.9) if i == selected else (Color.WHITE if usable else Color(0.6, 0.6, 0.6, 0.85))
		else:
			tb.visible = false

func set_buttons(state: Dictionary) -> void:
	for k in state:
		if btns.has(k):
			var b: Button = btns[k]
			var s = state[k]
			if s is bool:
				b.disabled = not s
			elif s is Dictionary:
				if s.has("text"): b.text = s.text
				if s.has("on"): b.disabled = not s.on
				if s.has("visible"): b.visible = s.visible

func set_battle_mode(on: bool, speed := 2) -> void:
	shop_grid.visible = not on
	speed_grid.visible = on
	for s in [1, 2, 4]:
		var b: Button = btns["speed%d" % s]
		b.theme_type_variation = "GoldButton" if s == speed else ""

func set_hint(text: String) -> void:
	hint.visible = text != "" and not boss_box.visible
	hint_lbl.text = text

func set_step(text: String) -> void:
	step_lbl.text = text
	step_lbl.visible = text != ""

## Правая колонка прижата к краю, а при открытых «Сведениях» — к боковой панели.
func _place_right_col() -> void:
	var r := -12.0 - ((SIDE_W + 10.0) if side and side.visible else 0.0)
	right_col.offset_right = r
	right_col.offset_left = r - RIGHT_W

func toast(text: String, kind := "") -> void:
	var p := PanelContainer.new()
	p.theme_type_variation = "TooltipPanel"
	var l := _label(text, "", 16)
	if kind == "bad":
		l.add_theme_color_override("font_color", Color("ffb3a8"))
	elif kind == "good":
		l.add_theme_color_override("font_color", Color("ffe2a0"))
	p.add_child(l)
	toasts.add_child(p)
	p.modulate.a = 0
	var tw := p.create_tween()
	tw.tween_property(p, "modulate:a", 1.0, 0.15)
	tw.tween_interval(2.6)
	tw.tween_property(p, "modulate:a", 0.0, 0.4)
	tw.tween_callback(p.queue_free)
	while toasts.get_child_count() > 4:
		toasts.get_child(0).free()

## Полоса здоровья Стража над столом (только в бою со Стражем).
func _build_boss_bar() -> void:
	boss_box = PanelContainer.new()
	boss_box.theme_type_variation = "TooltipPanel"
	boss_box.self_modulate = Color(1, 1, 1, 0.9)
	boss_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	boss_box.visible = false
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	var head := HBoxContainer.new()
	boss_name = _label("", "TitleLabel", 17)
	boss_name.add_theme_color_override("font_color", Color("f0b48a"))
	boss_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	boss_name.clip_text = true
	boss_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	boss_hp_lbl = _label("", "TitleLabel", 15)
	head.add_child(boss_name); head.add_child(boss_hp_lbl)
	var track := ColorRect.new()
	track.color = Color(0.08, 0.05, 0.04, 0.9)
	track.custom_minimum_size = Vector2(_boss_w, 14)
	boss_lag = ColorRect.new()
	boss_lag.color = Color("d8b070")
	boss_lag.size = Vector2(_boss_w, 14)
	boss_fill = ColorRect.new()
	boss_fill.color = Color("a8382a")
	boss_fill.size = Vector2(_boss_w, 14)
	track.add_child(boss_lag); track.add_child(boss_fill)
	v.add_child(head); v.add_child(track)
	boss_box.add_child(v)
	right_col.add_child(boss_box)

func show_boss_bar(title: String, hp: int, max_hp: int) -> void:
	boss_box.visible = true
	hint.visible = false
	boss_name.text = title
	boss_fill.color = Color("a8382a")
	set_boss_hp(hp, max_hp, false)

func set_boss_hp(hp: int, max_hp: int, animate := true) -> void:
	var r := clampf(float(hp) / maxf(1.0, float(max_hp)), 0.0, 1.0)
	boss_fill.size.x = _boss_w * r
	boss_hp_lbl.text = "%d / %d" % [maxi(0, hp), max_hp]
	if animate:
		boss_lag.create_tween().tween_property(boss_lag, "size:x", _boss_w * r, 0.5).set_delay(0.15)
	else:
		boss_lag.size.x = _boss_w * r

func boss_enraged(text: String) -> void:
	boss_name.text = text
	boss_fill.color = Color("d2552e")

func hide_boss_bar() -> void:
	boss_box.visible = false
	hint.visible = hint_lbl.text != ""

func show_banner(text: String, col := Color("f3cf73")) -> void:
	banner.text = text
	banner.add_theme_color_override("font_color", col)
	banner.pivot_offset = banner.size / 2
	var tw := banner.create_tween()
	banner.scale = Vector2(0.7, 0.7)
	tw.set_parallel(true)
	tw.tween_property(banner, "modulate:a", 1.0, 0.18)
	tw.tween_property(banner, "scale", Vector2.ONE, 0.25).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.chain().tween_interval(0.9)
	tw.chain().tween_property(banner, "modulate:a", 0.0, 0.3)

## Оверлей с произвольным содержимым (Control). null — скрыть.
func show_overlay(content: Control, dim := true) -> void:
	hide_zoom()
	for c in overlay_panel.get_children():
		c.queue_free()
	overlay.visible = content != null
	var t := content != null and (content.has_meta("title") or (title_mode and content.has_meta("menu_page")))
	(overlay.get_child(0) as ColorRect).visible = dim and not t
	set_title(t)
	if t:
		_title_layout(content)
	else:
		overlay_panel.theme_type_variation = "ParchmentPanel"
	if t and content and title_style != 2:
		_glassify(content)
	if content:
		overlay_panel.add_child(content)
	overlay_changed.emit(overlay.visible)

## Титульный экран (2.8.0): интерфейс партии спрятан, меню слева, справа камера облетает стол.
var _title_vis := {}
var _title_tw: Tween

func set_title(on: bool) -> void:
	if on == title_mode:
		return
	title_mode = on
	if _title_tw and _title_tw.is_valid():
		_title_tw.kill()
	var nodes: Array = [top, side, bottom, hand_col, right_col, table_box, banner]
	if on:
		_title_vis.clear()
		for n: Control in nodes:
			_title_vis[n] = [n.visible, n.modulate.a]
			n.visible = false

	else:
		_title_tw = create_tween().set_parallel(true)
		for n: Control in nodes:
			var st: Array = _title_vis.get(n, [true, 1.0])
			n.visible = bool(st[0])
			n.modulate.a = 0.0
			_title_tw.tween_property(n, "modulate:a", float(st[1]), 0.45).set_delay(0.3)
	if not on:
		overlay_cc.anchor_right = 1.0
		overlay_cc.offset_left = 0.0
		title_shade.visible = false
		(overlay.get_child(0) as ColorRect).color = DIM_COLOR
	var tx := 0.76 if on else 0.5
	toasts.anchor_left = tx; toasts.anchor_right = tx
	toasts.offset_top = 80.0 if on else TOP_H + 130.0
	title_changed.emit(on)

func feeding(on: bool) -> void:
	for n in [top, side, bottom, hand_box]:
		n.modulate = Color(0.45, 0.42, 0.42) if on else Color.WHITE

## Титульный экран: кнопки страниц меню переводятся в лёгкий «стеклянный» стиль.
const _GLASS_MAP := {"": "GlassButton", "BlueButton": "GlassButton", "WoodButton": "GlassButton", "RedButton": "GlassButton", "GoldButton": "GlassPrimary"}

func _glassify(n: Node) -> void:
	if n is Button:
		var b := n as Button
		var v := String(b.theme_type_variation)
		if _GLASS_MAP.has(v):
			b.theme_type_variation = _GLASS_MAP[v]
	for c in n.get_children():
		_glassify(c)

## Вид титульного меню: 0 — стеклянная панель слева, 1 — по центру без панели, 2 — «кино» (логотип сверху, кнопки внизу).
var title_style := 0
const DIM_COLOR := Color(0.04, 0.03, 0.05, 0.62)

func _title_layout(content: Control) -> void:
	var start := content.has_meta("start")
	var dim := overlay.get_child(0) as ColorRect
	if title_style == 0:
		overlay_cc.anchor_right = 0.5
		overlay_cc.offset_left = 30.0
		title_shade.visible = true
		dim.visible = false
		overlay_panel.theme_type_variation = "GlassPanel"
		return
	overlay_cc.anchor_right = 1.0
	overlay_cc.offset_left = 0.0
	title_shade.visible = false
	dim.visible = true
	dim.color = Color(0.02, 0.02, 0.04, 0.5 if (title_style == 1 or not start) else 0.18)
	overlay_panel.theme_type_variation = "BarePanel" if start else ("ParchmentPanel" if title_style == 2 else "GlassPanel")
