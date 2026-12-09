extends SceneTree
## Одноразовый переписчик (2.9.0): в телах функций scripts/**/*.gd оборачивает строки с кириллицей:
##   "шаблон %d" % x  →  L.f("шаблон %d", x)      (переводятся и шаблон, и строковые подстановки)
##   "текст"          →  L.t("текст")
## Не трогает: комментарии, const/enum/переменные уровня класса, заголовки func (значения по умолчанию),
## print/push_error/push_warning/assert, строки уже внутри L.t/L.f/tr. Запуск: godot --headless --path . -s tools/i18n/wrap.gd

const SKIP_CALLS := ["print(", "printerr(", "push_error(", "push_warning(", "assert(", "print_debug("]
var cyr := RegEx.create_from_string("[А-Яа-яЁё]")
var total := 0

func _init() -> void:
	var files: Array = []
	_walk("res://scripts", files)
	for p: String in files:
		if p.ends_with("/l.gd"):
			continue
		var src := FileAccess.get_file_as_string(p)
		var out := _rewrite(src)
		if out != src:
			FileAccess.open(p, FileAccess.WRITE).store_string(out)
			print("изменён: ", p)
	print("обёрнуто строк: ", total)
	quit()

func _rewrite(src: String) -> String:
	var lines := src.split("\n")
	var depth := 0          # глубина скобок для многострочных const/var уровня класса
	var skipping := false
	var in_func := false
	var res: PackedStringArray = []
	for i in lines.size():
		var ln: String = lines[i]
		var s := ln.strip_edges()
		var indent := ln.length() - ln.lstrip("\t ").length()
		if skipping:
			depth += _bal(ln)
			if depth <= 0:
				skipping = false
			res.append(ln)
			continue
		if indent == 0 and s != "":
			in_func = s.begins_with("func ") or s.begins_with("static func ")
			if not in_func:
				depth = _bal(ln)
				skipping = depth > 0
			res.append(ln)
			continue
		if not in_func or s.begins_with("#") or s.begins_with("const ") or s.begins_with("enum "):
			if s.begins_with("const ") or s.begins_with("enum "):
				depth = _bal(ln)
				skipping = depth > 0
			res.append(ln)
			continue
		var bad := false
		for c in SKIP_CALLS:
			if s.contains(c):
				bad = true
		res.append(ln if bad else _wrap_line(ln))
	return "\n".join(res)

## Баланс скобок в строке (без учёта строк и комментариев).
func _bal(ln: String) -> int:
	var d := 0
	var q := false
	for i in ln.length():
		var ch := ln[i]
		if q:
			if ch == "\\": i += 1
			elif ch == "\"": q = false
			continue
		if ch == "\"": q = true
		elif ch == "#": break
		elif ch in "([{": d += 1
		elif ch in ")]}": d -= 1
	return d

func _wrap_line(ln: String) -> String:
	var out := ""
	var i := 0
	var n := ln.length()
	while i < n:
		var ch := ln[i]
		if ch == "#":
			out += ln.substr(i)
			break
		if ch == "'" :
			var j0 := _str_end(ln, i, "'")
			out += ln.substr(i, j0 - i)
			i = j0
			continue
		if ch != "\"":
			out += ch
			i += 1
			continue
		var j := _str_end(ln, i, "\"")
		var lit := ln.substr(i, j - i)
		var prev := ln.substr(0, i).strip_edges(false, true)
		var already := prev.ends_with("L.t(") or prev.ends_with("L.f(") or prev.ends_with("tr(") or prev.ends_with("&") or prev.ends_with("^")
		var has_cyr := cyr.search(lit) != null
		if already or (not has_cyr and not lit.contains("%s")):
			out += lit
			i = j
			continue
		# шаблон с % ?
		var k := j
		while k < n and ln[k] == " ": k += 1
		if k < n and ln[k] == "%" and not (k + 1 < n and ln[k + 1] == "="):
			var a := k + 1
			while a < n and ln[a] == " ": a += 1
			var e := _operand_end(ln, a)
			if e > a and e <= n and (ln[a] not in "[(" or _bal(ln.substr(a, e - a)) == 0):
				out += "L.f(%s, %s)" % [lit, ln.substr(a, e - a)]
				total += 1
				i = e
				continue
		if not has_cyr:
			out += lit
			i = j
			continue
		out += "L.t(%s)" % lit
		total += 1
		i = j
	return out

func _str_end(ln: String, i: int, q: String) -> int:
	var j := i + 1
	while j < ln.length():
		if ln[j] == "\\": j += 2; continue
		if ln[j] == q: return j + 1
		j += 1
	return ln.length()

## Конец правого операнда % : [..], (..), или цепочка имя.имя(...)[...]
func _operand_end(ln: String, a: int) -> int:
	var n := ln.length()
	var i := a
	if i < n and ln[i] == "-": i += 1
	if i < n and ln[i] in "[(":
		return _group_end(ln, i)
	var started := false
	while i < n:
		var ch := ln[i]
		if ch == "_" or ch.is_valid_identifier() or (ch >= "0" and ch <= "9") or ch == ".":
			i += 1; started = true
		elif started and ch in "([":
			i = _group_end(ln, i)
		elif ch == "\"" and not started:
			return _str_end(ln, i, "\"")
		else:
			break
	return i

func _group_end(ln: String, i: int) -> int:
	var d := 0
	var n := ln.length()
	while i < n:
		var ch := ln[i]
		if ch == "\"" or ch == "'":
			i = _str_end(ln, i, ch); continue
		if ch in "([{": d += 1
		elif ch in ")]}":
			d -= 1
			if d == 0: return i + 1
		i += 1
	return n + 1   # группа не закрылась в этой строке

func _walk(dir: String, out: Array) -> void:
	var d := DirAccess.open(dir)
	for f in d.get_files():
		if f.ends_with(".gd"): out.append(dir + "/" + f)
	for sub in d.get_directories(): _walk(dir + "/" + sub, out)
