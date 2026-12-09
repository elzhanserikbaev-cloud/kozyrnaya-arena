extends Node
## Запекает лица карт (рамка + портрет + надписи) в текстуры через SubViewport.
## Одна и та же текстура идёт и на 3D-карту, и в интерфейс (магазин, рука, подсказки).
## face()/magic_face() сразу возвращают текстуру-заглушку нужного размера, а затем подменяют
## её содержимое, когда запекание готово (ImageTexture.update), так что ссылки остаются верными.

const TW := 512
const TH := 716
# Области на рамке (см. отчёт ассетов / DESIGN.md)
# Раскладка каменной рамки (assets/cards/card_layout.json)
const PORTRAIT := Rect2(50, 58, 412, 298)
const CORNER_C := Vector2(66, 74)          # медальон в углу: ранг+стихия (герой) / цена (магия)
const GEM_C := Vector2(256, 350)           # октагон на ленте: цена героя
const NAME_RECT := Rect2(72, 362, 368, 46)
const TEXT_RECT := Rect2(80, 436, 352, 172)
const ATK_C := Vector2(112, 662)
const MANA_C := Vector2(256, 668)
const HP_C := Vector2(400, 662)
const MAGIC_ICON_C := Vector2(256, 207)

const ELEM := {"S": "ice", "H": "fire", "D": "light", "C": "nature"}

var _cache := {}          # ключ → ImageTexture
var _order: Array = []    # ключи кэша от давних к свежим (вытеснение старых лиц)
## Сколько лиц держать в кэше. Раньше кэш рос всю партию (~2 МБ на лицо) — на телефонах кончалась память.
## Лицо, которое ещё висит на карте или кнопке, не пропадает: его держит сама карта, из кэша уходит только ссылка.
const CACHE_MAX := 120
const CACHE_MAX_LITE := 80
## Облегчённая графика (телефоны): лица запекаются в половинном разрешении (раскладка та же, растягивается).
var lite := false
var _queue: Array = []    # [{key, build:Callable}]
var _busy := false
var _vp: SubViewport
var f_title: Font
var f_body: Font
var f_bold: Font
var f_medium: Font

## Наборы шрифтов (2.9.0): [файл, насыщенность] для заголовков/названий карт, текста, кнопок, средних надписей.
## Насыщенность 0 — шрифт не вариативный, берётся как есть.
const FONT_SETS := [
	{"title": ["Philosopher-Bold.ttf", 0], "body": ["Rubik[wght].ttf", 520], "bold": ["Rubik[wght].ttf", 700], "medium": ["Rubik[wght].ttf", 500]},
	{"title": ["YesevaOne-Regular.ttf", 0], "body": ["Nunito[wght].ttf", 600], "bold": ["Nunito[wght].ttf", 800], "medium": ["Nunito[wght].ttf", 700]},
]
var font_set := 0

func _font_set_choice() -> int:
	var n := 1   # по умолчанию Yeseva One + Nunito (2.9.0); 0 — прежние Philosopher + Rubik
	if FileAccess.file_exists("user://settings.json"):
		var d = JSON.parse_string(FileAccess.get_file_as_string("user://settings.json"))
		if d is Dictionary:
			n = int(d.get("font_set", n))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--fontset="):
			n = int(a.substr(10))
	return clampi(n, 0, FONT_SETS.size() - 1)

func _vfont(spec: Array) -> Font:
	var p := "res://assets/fonts/" + String(spec[0])
	if not ResourceLoader.exists(p):
		return _font("", int(spec[1]) >= 650, int(spec[1]))
	var base: Font = load(p)
	if int(spec[1]) <= 0:
		return base
	var fv := FontVariation.new()
	fv.base_font = base
	fv.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): int(spec[1])}
	return fv

func load_fonts() -> void:
	font_set = _font_set_choice()
	var s: Dictionary = FONT_SETS[font_set]
	f_title = _vfont(s.title)
	f_body = _vfont(s.body)
	f_bold = _vfont(s.bold)
	f_medium = _vfont(s.medium)
	apply_lang()

func _ready() -> void:
	load_fonts()
	_vp = SubViewport.new()
	_vp.size = Vector2i(TW, TH)
	_vp.transparent_bg = true
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.disable_3d = true
	add_child(_vp)

func set_lite(on: bool) -> void:
	if on == lite:
		return
	lite = on
	_vp.size = Vector2i(TW / 2, TH / 2) if on else Vector2i(TW, TH)
	_vp.size_2d_override = Vector2i(TW, TH)
	_vp.size_2d_override_stretch = true
	_cache.clear()     # новые лица — в новом разрешении; уже показанные остаются у своих карт
	_order.clear()

func cache_size() -> int:
	return _cache.size()

func _font(path: String, bold: bool, weight := 0) -> Font:
	if ResourceLoader.exists(path):
		return load(path)
	# запасной вариант: Rubik может лежать как вариативный шрифт
	for alt in ["res://assets/fonts/Rubik[wght].ttf", "res://assets/fonts/Rubik-VariableFont_wght.ttf"]:
		if ResourceLoader.exists(alt):
			var fv := FontVariation.new()
			fv.base_font = load(alt)
			fv.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): weight if weight > 0 else (700 if bold else 400)}
			return fv
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Georgia" if bold else "Segoe UI", "DejaVu Sans"])
	return sf

static func tex(path: String) -> Texture2D:
	return load(path) if ResourceLoader.exists(path) else null

func fed_key(fed) -> String:
	return "" if fed == null or int(fed.get("n", 0)) == 0 else "f%d_%d_%d" % [fed.n, fed.atk, fed.hp]

## Лицо героя. items — ключи магии, fed — {atk,hp,n} или null.
## named=false — без имени на ленте: его рисует поверх сама карта (3D-подпись или подпись кнопки), чтобы не было двойного текста.
## brief=true (2.6.0) — для карт на столе: вместо мелкого описания крупно только название способности
## (полное описание — в увеличенной карте при наведении).
func face(id: String, star: int, items: Array = [], fed = null, named := true, brief := false) -> Texture2D:
	var key := "h|%s|%d|%s|%s|%s%s" % [id, star, ",".join(items), fed_key(fed), "n" if named else "-", "b" if brief else ""]
	return _job(key, func(root: Control): _build_hero(root, id, star, items, fed, named, brief))

func magic_face(k: String, power_round: int = 1, named := true) -> Texture2D:
	var key := "m|%s|%d|%s" % [k, power_round if Data.MAGIC[k].k == "spell" else 0, "n" if named else "-"]
	return _job(key, func(root: Control): _build_magic(root, k, power_round, named))

## Единый стиль имени на ленте: фигурный шрифт, тёплое золото, тонкая тёмная обводка и тень.
const NAME_COL := Color("ffe6ae")
const NAME_OUT := Color("2b1709")

func _ribbon_name(root: Control, text: String) -> void:
	var r := NAME_RECT.grow_individual(-6, 2, -6, 2)
	var fs := 46
	while fs > 22 and f_title.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > r.size.x:
		fs -= 1
	var l := _label(root, text, r, f_title, fs, NAME_COL, HORIZONTAL_ALIGNMENT_CENTER, 9, NAME_OUT, false)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	l.add_theme_constant_override("shadow_offset_y", 3)

func back() -> Texture2D:
	var t := tex("res://assets/cards/back.png")
	if t: return t
	return _job("back", func(root: Control):
		var r := ColorRect.new(); r.color = Color("3b2a1a"); r.size = Vector2(TW, TH); root.add_child(r))

func _job(key: String, build: Callable) -> Texture2D:
	if _cache.has(key):
		_order.erase(key)
		_order.append(key)
		return _cache[key]
	var img := Image.create(_vp.size.x, _vp.size.y, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.18, 0.12, 0.09, 1))
	var t := ImageTexture.create_from_image(img)
	_cache[key] = t
	_order.append(key)
	var cap: int = CACHE_MAX_LITE if lite else CACHE_MAX
	while _order.size() > cap:
		_cache.erase(_order.pop_front())
	_queue.append({"tex": t, "build": build})
	if not _busy:
		_pump()
	return t

func _pump() -> void:
	_busy = true
	while not _queue.is_empty():
		var job: Dictionary = _queue.pop_front()
		for c in _vp.get_children():
			c.free()
		var root := Control.new()
		root.size = Vector2(TW, TH)
		_vp.add_child(root)
		job.build.call(root)
		_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		await RenderingServer.frame_post_draw
		var img := _vp.get_texture().get_image()
		if img:
			img.generate_mipmaps()
			(job.tex as ImageTexture).set_image(img)
	_busy = false

# ---------- сборка ----------
func _rect_tex(root: Control, t: Texture2D, r: Rect2, fallback: Color = Color(0, 0, 0, 0)) -> void:
	if t:
		var tr := TextureRect.new()
		tr.texture = t
		tr.position = r.position
		tr.size = r.size
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		root.add_child(tr)
	elif fallback.a > 0:
		var cr := ColorRect.new()
		cr.color = fallback
		cr.position = r.position
		cr.size = r.size
		root.add_child(cr)

func _label(root: Control, text: String, r: Rect2, font: Font, size: int, col: Color,
		align := HORIZONTAL_ALIGNMENT_CENTER, outline := 0, ocol := Color(0, 0, 0, 0.85), shrink := true, lines := 1) -> Label:
	var l := Label.new()
	l.text = text
	l.position = r.position
	l.size = r.size
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override("font", font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	if outline > 0:
		l.add_theme_constant_override("outline_size", outline)
		l.add_theme_color_override("font_outline_color", ocol)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.45))
	l.add_theme_constant_override("shadow_offset_y", 2)
	if lines > 1:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.max_lines_visible = lines
	if shrink and lines == 1:
		# ужимаем шрифт, пока текст не влезет
		var fs := size
		while fs > 14 and font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > r.size.x:
			fs -= 2
		l.add_theme_font_size_override("font_size", fs)
	root.add_child(l)
	# после добавления Label может растянуться под текст — возвращаем ширину, чтобы перенос строк работал
	l.custom_minimum_size = Vector2(r.size.x, 0)
	l.size = r.size
	l.clip_text = lines > 1
	return l

## Наибольший размер шрифта, при котором текст с переносами влезает в прямоугольник.
func _fit_size(text: String, font: Font, w: float, h: float, hi: int, lo: int) -> int:
	var fs := hi
	while fs > lo:
		var sz := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, w, fs)
		if sz.y <= h:
			break
		fs -= 1
	return fs

func _centered(root: Control, text: String, c: Vector2, font: Font, size: int, col: Color, outline := 8) -> void:
	_label(root, text, Rect2(c - Vector2(70, 40), Vector2(140, 80)), font, size, col, HORIZONTAL_ALIGNMENT_CENTER, outline)

func _build_hero(root: Control, id: String, star: int, items: Array, fed, named := true, brief := false) -> void:
	var d: Dictionary = Data.HEROES[id]
	var el: String = ELEM[d.s]
	var su: Dictionary = Data.SUITS[d.s]
	_rect_tex(root, tex("res://assets/portraits/hero_%s.png" % id), PORTRAIT, su.color.darkened(0.4))
	var frame_path := "res://assets/cards/frame_legend.png" if Data.is_legend(id) else "res://assets/cards/frame_%s_%d.png" % [el, star]
	_rect_tex(root, tex(frame_path), Rect2(0, 0, TW, TH), Color(0, 0, 0, 0))
	# угловой медальон: ранг и стихия
	# ранг, АТК и ОЗ рисуются чёткими подписями поверх карты (3D: Label3D, интерфейс: Label)
	# цена в октагоне
	_centered(root, str(d.c), GEM_C, f_bold, 40, Color("fff6dc"), 10)
	# усиления — значки справа на портрете
	for i in items.size():
		var c := Vector2(PORTRAIT.end.x - 42, PORTRAIT.position.y + 44 + i * 80)
		var disc := TextureRect.new()
		disc.texture = tex("res://assets/portraits/magic_%s.png" % items[i])
		disc.position = c - Vector2(36, 36)
		disc.size = Vector2(72, 72)
		disc.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		root.add_child(disc)
	# съеденные карты — красные метки
	if fed != null and int(fed.get("n", 0)) > 0:
		for i in Data.FEED_MAX:
			var pip := Panel.new()
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color("c8303f") if i < int(fed.n) else Color(0.95, 0.9, 0.78, 0.35)
			sb.set_corner_radius_all(13)
			sb.border_color = Color("2a160c"); sb.set_border_width_all(3)
			pip.add_theme_stylebox_override("panel", sb)
			pip.position = Vector2(PORTRAIT.position.x + 98 + i * 34, PORTRAIT.position.y + 8)
			pip.size = Vector2(26, 26)
			root.add_child(pip)
	if named:
		_ribbon_name(root, String(d.n))
	# пергамент: название способности и её действие — крупно, размер подбирается под место
	var t := TEXT_RECT
	if brief:
		var an: String = String(d.ab.n)
		var ar := Rect2(t.position + Vector2(0, 14), t.size - Vector2(0, 40))
		var al := _label(root, an, ar, f_title, _fit_size(an, f_title, ar.size.x, ar.size.y, 60, 34), Color("5a1f12"),
			HORIZONTAL_ALIGNMENT_CENTER, 0, Color(0, 0, 0, 0), false, 2)
		al.remove_theme_color_override("font_shadow_color")
		_centered(root, str(d.mm), MANA_C, f_bold, 36, Color("eef4ff"), 12)
		return
	_label(root, d.ab.n, Rect2(t.position - Vector2(0, 4), Vector2(t.size.x, 42)), f_title, 36, Color("5a1f12"), HORIZONTAL_ALIGNMENT_CENTER, 0)
	var dtext: String = Data.ab_desc(id, star, fed)
	var drect := Rect2(t.position + Vector2(0, 38), t.size - Vector2(0, 38))
	var desc := _label(root, dtext, drect, f_body, _fit_size(dtext, f_body, drect.size.x, drect.size.y, 34, 22),
		Color("24160a"), HORIZONTAL_ALIGNMENT_CENTER, 0, Color(0, 0, 0, 0), false, 5)
	desc.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	desc.remove_theme_color_override("font_shadow_color")
	_centered(root, str(d.mm), MANA_C, f_bold, 36, Color("eef4ff"), 12)

func _build_magic(root: Control, k: String, power_round: int, named := true) -> void:
	var m: Dictionary = Data.MAGIC[k]
	var item: bool = m.k == "item"
	_rect_tex(root, tex("res://assets/portraits/magic_%s.png" % k), Rect2(MAGIC_ICON_C - Vector2(150, 150), Vector2(300, 300)), Color("3a2a4a"))
	_rect_tex(root, tex("res://assets/cards/frame_%s.png" % ("item" if item else "spell")), Rect2(0, 0, TW, TH))
	_label(root, str(m.c), Rect2(CORNER_C - Vector2(40, 30), Vector2(80, 60)), f_title, 40, Color("fff1c9"), HORIZONTAL_ALIGNMENT_CENTER, 8, Color(0.06, 0.04, 0.03, 0.95))
	if named:
		_ribbon_name(root, String(m.n))
	var t := TEXT_RECT
	_label(root, L.t("Усиление") if item else L.t("Заклинание"), Rect2(t.position - Vector2(0, 4), Vector2(t.size.x, 36)), f_title, 30, Color("2f5a66") if item else Color("6a2a8a"), HORIZONTAL_ALIGNMENT_CENTER, 0)
	var dtext: String = Data.magic_desc(k, power_round)
	var drect := Rect2(t.position + Vector2(0, 34), t.size - Vector2(0, 34))
	var desc := _label(root, dtext, drect, f_body, _fit_size(dtext, f_body, drect.size.x, drect.size.y, 34, 22),
		Color("24160a"), HORIZONTAL_ALIGNMENT_CENTER, 0, Color(0, 0, 0, 0), false, 5)
	desc.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	desc.remove_theme_color_override("font_shadow_color")

## 2.9.0: иероглифы. Основные шрифты — только латиница и кириллица; китайский, японский и корейский
## берутся из подмножеств Noto Sans (лишь символы переводов) и, на всякий случай, из системных шрифтов.
## Порядок важен: у одного иероглифа разное начертание в Китае и Японии — первым идёт шрифт текущего языка.
const CJK := {"zh": ["NotoSansSC-subset1.woff2", "NotoSansSC-subset2.woff2"], "ja": ["NotoSansJP-subset.woff2"], "ko": ["NotoSansKR-subset.woff2"]}
const CJK_SYSTEM := {"zh": ["Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC", "Source Han Sans SC"],
	"ja": ["Yu Gothic", "Meiryo", "Hiragino Sans", "Noto Sans CJK JP"],
	"ko": ["Malgun Gothic", "Apple SD Gothic Neo", "Noto Sans CJK KR"]}
var _cjk_cache := {}

func _cjk_fallbacks(weight: int) -> Array[Font]:
	var order: Array = [L.lang] if CJK.has(L.lang) else []
	for k in ["zh", "ja", "ko"]:
		if not k in order:
			order.append(k)
	var out: Array[Font] = []
	var wtag := TextServerManager.get_primary_interface().name_to_tag("wght")
	for k in order:
		for fn: String in CJK[k]:
			var key := "%s@%d" % [fn, weight]
			if not _cjk_cache.has(key):
				var p := "res://assets/fonts/" + fn
				if not ResourceLoader.exists(p):
					continue
				var fv := FontVariation.new()
				fv.base_font = load(p)
				fv.variation_opentype = {wtag: clampi(weight, 500, 800)}
				_cjk_cache[key] = fv
			out.append(_cjk_cache[key])
		if OS.has_feature("web") or "--nosysfont" in OS.get_cmdline_user_args():
			continue   # в браузере системных шрифтов нет; --nosysfont — проверка, что хватает своих
		var sf := SystemFont.new()
		sf.font_names = PackedStringArray(CJK_SYSTEM[k])
		sf.font_weight = clampi(weight, 400, 800)
		out.append(sf)
	return out

## Запасные шрифты под текущий язык + сброс готовых лиц карт (на них текст уже нарисован).
func apply_lang() -> void:
	for pair in [[f_title, 800], [f_body, 500], [f_bold, 800], [f_medium, 600]]:
		var fnt: Font = pair[0]
		if fnt:
			fnt.fallbacks = _cjk_fallbacks(int(pair[1]))
	_cache.clear()
	_order.clear()
