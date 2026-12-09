extends SceneTree
## Собирает все строки с кириллицей из scripts/**/*.gd в i18n/source.json: [{ru, where}].
## Запуск: godot --headless --path . -s tools/i18n/extract.gd

func _init() -> void:
	var files: Array = []
	_walk("res://scripts", files)
	var re := RegEx.new()
	re.compile("(?s)\"\"\"(.*?)\"\"\"|\"((?:[^\"\\\n]|\\.)*)\"")
	var cyr := RegEx.new()
	cyr.compile("[А-Яа-яЁё]")
	var seen := {}
	var out: Array = []
	for path: String in files:
		var src := FileAccess.get_file_as_string(path)
		for m in re.search_all(src):
			var raw: String = m.get_string(1) if m.get_string(1) != "" else m.get_string(2)
			if cyr.search(raw) == null:
				continue
			var line := src.substr(0, m.get_start()).count("\n") + 1
			var lt := _line_text(src, line)
			if lt.strip_edges().begins_with("#") or lt.contains("print(") or lt.contains("push_error") or lt.contains("push_warning"):
				continue
			var s := raw if m.get_string(1) != "" else _unescape(raw)
			if seen.has(s):
				continue
			seen[s] = true
			out.append({"ru": s, "where": "%s:%d" % [path.get_file(), line]})
	var f := FileAccess.open("res://i18n/source.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(out, "\t"))
	print("строк: ", out.size())
	quit()

func _line_text(src: String, line: int) -> String:
	var lines := src.split("\n")
	return lines[line - 1] if line - 1 < lines.size() else ""

func _unescape(s: String) -> String:
	var bs := char(92)
	return s.replace(bs + bs, char(1)).replace(bs + "n", char(10)).replace(bs + "t", char(9)).replace(bs + char(34), char(34)).replace(char(1), bs)

func _walk(dir: String, out: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		if f.ends_with(".gd"):
			out.append(dir + "/" + f)
	for sub in d.get_directories():
		_walk(dir + "/" + sub, out)
