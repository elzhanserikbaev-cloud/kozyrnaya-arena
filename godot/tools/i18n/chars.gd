extends SceneTree
## Выписывает уникальные не-латинские символы переводов в i18n/work/chars_<язык>.txt (для подмножества шрифтов CJK).
func _init() -> void:
	for lang in ["zh", "ja", "ko"]:
		var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://i18n/%s.json" % lang))
		var seen := {}
		for k in d:
			for ch in String(d[k]):
				if ch.unicode_at(0) > 0x2E7F:
					seen[ch] = true
		# название языка в меню выбора
		for ch in "中文日本語한국어":
			seen[ch] = true
		var s := "".join(seen.keys())
		FileAccess.open("res://i18n/work/chars_%s.txt" % lang, FileAccess.WRITE).store_string(s)
		print(lang, ": ", seen.size())
	quit()
