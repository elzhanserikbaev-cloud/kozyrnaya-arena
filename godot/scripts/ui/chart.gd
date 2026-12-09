class_name LineChart
extends Control
## Простой график для итогов партии (2.8.0): линии и/или столбики по раундам.
## series: [{name, color, values:Array[float], bars?:bool}]. Ось X — раунды 1..N.

var series: Array = []
var title := ""
var y_min := 0.0
var y_max := -1.0         ## -1 — по данным
var font: Font
var font_size := 14

func _init() -> void:
	custom_minimum_size = Vector2(520, 220)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func setup(t: String, s: Array, ymax := -1.0) -> LineChart:
	title = t
	series = s
	y_max = ymax
	queue_redraw()
	return self

func _ready() -> void:
	font = get_theme_default_font()

func _draw() -> void:
	if font == null:
		font = get_theme_default_font()
	var sz := size
	var pad_l := 44.0
	var pad_r := 14.0
	var pad_t := 30.0
	var pad_b := 26.0
	draw_rect(Rect2(Vector2.ZERO, sz), Color(0, 0, 0, 0.28), true)
	draw_string(font, Vector2(10, 20), title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size + 1, Color("f3cf73"))
	var n := 0
	var hi := 1.0
	for s in series:
		n = maxi(n, (s.values as Array).size())
		for v in s.values:
			hi = maxf(hi, float(v))
	if y_max > 0:
		hi = y_max
	if n == 0:
		return
	var w := sz.x - pad_l - pad_r
	var h := sz.y - pad_t - pad_b
	var ox := pad_l
	var oy := pad_t + h
	# сетка: 4 горизонтальные линии
	for i in 5:
		var yv := y_min + (hi - y_min) * float(i) / 4.0
		var y := oy - h * float(i) / 4.0
		draw_line(Vector2(ox, y), Vector2(ox + w, y), Color(1, 1, 1, 0.08), 1.0)
		draw_string(font, Vector2(4, y + 5), str(int(round(yv))), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size - 2, Color(1, 1, 1, 0.55))
	var step_x := w / float(maxi(1, n - 1)) if n > 1 else w
	var bar_w := minf(26.0, w / float(n) * 0.6)
	# подписи раундов (не больше ~12)
	var every := maxi(1, ceili(float(n) / 12.0))
	for i in n:
		if i % every == 0 or i == n - 1:
			var x := ox + (step_x * i if n > 1 else w * 0.5)
			draw_string(font, Vector2(x - 6, oy + 18), str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size - 2, Color(1, 1, 1, 0.55))
	# легенда справа сверху
	var lx := sz.x - pad_r
	for si in range(series.size() - 1, -1, -1):
		var s: Dictionary = series[si]
		var tw := font.get_string_size(String(s.name), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size - 1).x
		lx -= tw
		draw_string(font, Vector2(lx, 20), String(s.name), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size - 1, s.color)
		lx -= 18
		draw_rect(Rect2(lx, 10, 12, 12), s.color, true)
		lx -= 14
	for s in series:
		var vals: Array = s.values
		var col: Color = s.color
		if bool(s.get("bars", false)):
			for i in vals.size():
				var x := ox + (step_x * i if n > 1 else w * 0.5)
				var bh := h * clampf((float(vals[i]) - y_min) / maxf(0.001, hi - y_min), 0.0, 1.0)
				draw_rect(Rect2(x - bar_w / 2.0, oy - bh, bar_w, bh), Color(col, 0.55), true)
			continue
		var pts := PackedVector2Array()
		for i in vals.size():
			var x := ox + (step_x * i if n > 1 else w * 0.5)
			var y := oy - h * clampf((float(vals[i]) - y_min) / maxf(0.001, hi - y_min), 0.0, 1.0)
			pts.append(Vector2(x, y))
		if pts.size() >= 2:
			draw_polyline(pts, col, 3.0, true)
		for p in pts:
			draw_circle(p, 4.0, col)
