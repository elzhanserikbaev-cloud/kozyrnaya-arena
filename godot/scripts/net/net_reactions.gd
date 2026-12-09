extends Control
## Реакции за столом в сетевой игре (2.7.1): кнопка «Реакции» под табло «Стол», панель из 8 фраз
## и всплывашки у имени игрока на табло (2,6 с). Логику (антиспам, рассылку) держит net_game.gd.

const SHOW_TIME := 2.6

var hud: Hud
var net: Node                       # net_game.gd: table_rows() — порядок строк табло
var phrases: Array = []
var on_pick: Callable
var enabled := true
var btn: Button
var panel: PanelContainer
var _bubbles := {}                  # ключ игрока → PanelContainer

func setup(h: Hud, list: Array, pick: Callable, net_game: Node = null) -> void:
	hud = h
	phrases = list
	on_pick = pick
	net = net_game

func _ready() -> void:
	name = "NetReactions"
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	btn = Button.new()
	btn.text = L.t("Реакции")
	btn.focus_mode = Control.FOCUS_NONE
	btn.custom_minimum_size = Vector2(120, 34)
	btn.add_theme_font_size_override("font_size", 15)
	btn.tooltip_text = L.t("Короткая реакция для всех за столом (не чаще раза в 1,5 с). Выключить — в меню.")
	btn.pressed.connect(func(): panel.visible = not panel.visible)
	add_child(btn)
	panel = PanelContainer.new()
	panel.theme_type_variation = "ChipPanel"
	panel.visible = false
	add_child(panel)
	var g := GridContainer.new()
	g.columns = 2
	g.add_theme_constant_override("h_separation", 6)
	g.add_theme_constant_override("v_separation", 6)
	panel.add_child(g)
	for i in phrases.size():
		var b := Button.new()
		b.text = String(phrases[i])
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(112, 34)
		b.add_theme_font_size_override("font_size", 15)
		var idx := i
		b.pressed.connect(func():
			panel.visible = false
			Sfx.play("stone_soft")
			if on_pick.is_valid():
				on_pick.call(idx))
		g.add_child(b)

func set_enabled(on: bool) -> void:
	enabled = on
	if not on:
		panel.visible = false
		for k in _bubbles.keys():
			if is_instance_valid(_bubbles[k]):
				_bubbles[k].queue_free()
		_bubbles.clear()

func _process(_dt: float) -> void:
	var tb: Control = hud.table_box if hud else null
	var show := enabled and tb != null and tb.visible
	btn.visible = show
	if not show:
		panel.visible = false
		return
	btn.position = tb.position + Vector2(0, tb.size.y + 6)
	panel.position = btn.position + Vector2(btn.size.x + 6, -panel.size.y + btn.size.y)
	if panel.position.y < 0:
		panel.position.y = 0

## Всплывашка «Имя: фраза» у строки игрока на табло (если табло не видно — сверху по центру).
func bubble(key: int, who: String, text: String) -> void:
	if not enabled:
		return
	if _bubbles.has(key) and is_instance_valid(_bubbles[key]):
		_bubbles[key].queue_free()
	var b := PanelContainer.new()
	b.theme_type_variation = "ChipPanel"
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var l := Label.new()
	l.text = L.f("%s: %s", [who, text])
	l.add_theme_font_size_override("font_size", 16)
	l.add_theme_color_override("font_color", Color("ffe9a8"))
	b.add_child(l)
	add_child(b)
	_bubbles[key] = b
	b.position = _anchor_for(key)
	b.pivot_offset = Vector2(0, 14)
	b.scale = Vector2(0.6, 0.6)
	var tw := b.create_tween()
	tw.tween_property(b, "scale", Vector2.ONE, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_interval(SHOW_TIME)
	tw.tween_property(b, "modulate:a", 0.0, 0.4)
	tw.tween_callback(func():
		if _bubbles.get(key) == b:
			_bubbles.erase(key)
		b.queue_free())

func _anchor_for(key: int) -> Vector2:
	var tb: Control = hud.table_box if hud else null
	if tb and tb.visible and net and net.has_method("table_rows"):
		var rows: Array = net.table_rows()
		var live: Array = hud.table_list.get_children().filter(func(c): return not c.is_queued_for_deletion())
		for i in rows.size():
			if int(rows[i].get("id", 0)) == key and i < live.size():
				var row: Control = live[i]
				return Vector2(tb.position.x + tb.size.x + 8, row.global_position.y - get_global_rect().position.y - 4)
	return Vector2(get_viewport_rect().size.x * 0.5 - 80, 120)
