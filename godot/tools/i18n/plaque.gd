extends SceneTree
## Делает assets/ui/title_plaque.png — табличку логотипа без надписи (для языков, кроме русского).
## Рамка остаётся родной; внутри букв камень заменяется зеркальной плиткой чистого камня по бокам,
## размытой до мягких облаков, с плавным переходом к краям.
const IX0 := 286
const IX1 := 912
const IY0 := 57
const IY1 := 311
const SRC_L := [244, 286]
const SRC_R := [912, 954]
func _init() -> void:
	var img: Image = Image.load_from_file("res://assets/ui/title_logo.png")
	img.convert(Image.FORMAT_RGBA8)
	var rw := IX1 - IX0
	var rh := IY1 - IY0
	var fill := Image.create(rw, rh, false, Image.FORMAT_RGBA8)
	var sw: int = SRC_L[1] - SRC_L[0]
	for x in rw:
		var k := x % (2 * sw)
		var lx: int = SRC_L[0] + (k if k < sw else 2 * sw - 1 - k)
		var rk := (rw - 1 - x) % (2 * sw)
		var rx: int = SRC_R[1] - 1 - (rk if rk < sw else 2 * sw - 1 - rk)
		var t := smoothstep(0.3, 0.7, float(x) / rw)
		for y in rh:
			var sy := clampi(IY0 + y, 78, 288)   # у краёв полосы-источника заворачивает рамка
			fill.set_pixel(x, y, img.get_pixel(lx, sy).lerp(img.get_pixel(rx, sy), t))
	var small := fill.duplicate() as Image
	small.resize(rw / 10, rh / 10, Image.INTERPOLATE_CUBIC)
	small.resize(rw, rh, Image.INTERPOLATE_CUBIC)
	var out := img.duplicate() as Image
	for x in rw:
		for y in rh:
			var ex := minf(float(x), float(rw - 1 - x)) / 26.0
			var ey := minf(float(y) * 1.5, float(rh - 1 - y) / 3.0)
			var a := clampf(minf(ex, ey), 0.0, 1.0)
			var src := img.get_pixel(IX0 + x, IY0 + y)
			out.set_pixel(IX0 + x, IY0 + y, src.lerp(small.get_pixel(x, y), a))
	# верхушки букв заходили на тень рамки: эти ряды прямые — копируем их с чистого столбца
	for y in range(40, IY0 + 2):
		var c := img.get_pixel(300, y)
		for x in range(305, 895):
			out.set_pixel(x, y, c)
	out.save_png("res://assets/ui/title_plaque.png")
	print("ok")
	quit()
