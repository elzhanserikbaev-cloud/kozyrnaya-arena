extends SceneTree
## Склеивает i18n/work/<язык>_a.json + _b.json в i18n/<язык>.json и проверяет: все ли строки из source.json
## переведены, совпадают ли подстановки (%d, %s…) по числу и порядку.
func _init() -> void:
	var src: Array = JSON.parse_string(FileAccess.get_file_as_string("res://i18n/source.json"))
	var ph := RegEx.create_from_string("%[-+0-9.]*[dsfx%]")
	for lang in ["en", "zh", "ja", "ko"]:
		var all := {}
		for part in ["a", "b"]:
			var p := "res://i18n/work/%s_%s.json" % [lang, part]
			if not FileAccess.file_exists(p):
				print(lang, ": нет ", p); continue
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
			if not d is Dictionary:
				print(lang, ": битый JSON ", p); continue
			for k in d:
				all[_un(k)] = d[k]
		var missing := 0
		var badph := 0
		var out := {}
		for e in src:
			var ru: String = e.ru
			if not all.has(ru) and not all.has(_un(ru)):
				missing += 1
				if lang == "en" and not FileAccess.get_file_as_string("res://i18n/extra.json").contains(ru.left(30)): print("  нет перевода: ", ru.left(90))
				continue
			var tr := String(all[ru])
			var a := ph.search_all(ru).map(func(m): return m.get_string())
			var b := ph.search_all(tr).map(func(m): return m.get_string())
			if a != b:
				badph += 1
				print("  ", lang, " подстановки: ", ru.left(50), " → ", tr.left(50))
				continue
			out[_un(ru)] = _un(tr)
		var ex: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://i18n/extra.json"))
		for k in ex:
			if ex[k].has(lang): out[k] = ex[k][lang]
		FileAccess.open("res://i18n/%s.json" % lang, FileAccess.WRITE).store_string(JSON.stringify(out, "\t", false))
		print(lang, ": ", out.size(), " строк, нет перевода ", missing, ", сбой подстановок ", badph)
	quit()

## Экстрактор оставил в ключах экранирование из исходника (\n, \") — разворачиваем как GDScript.
func _un(s: String) -> String:
	var bs := char(92)
	return s.replace(bs + "n", char(10)).replace(bs + "t", char(9)).replace(bs + char(34), char(34))
