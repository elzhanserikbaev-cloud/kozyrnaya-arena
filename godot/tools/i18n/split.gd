extends SceneTree
## Делит i18n/source.json на две половины для переводчиков: i18n/work/part_a.json, part_b.json ({ru: where}).
func _init() -> void:
	var src: Array = JSON.parse_string(FileAccess.get_file_as_string("res://i18n/source.json"))
	DirAccess.make_dir_recursive_absolute("res://i18n/work")
	var half := src.size() / 2
	for i in 2:
		var part: Array = src.slice(0, half) if i == 0 else src.slice(half)
		var f := FileAccess.open("res://i18n/work/part_%s.json" % ["a", "b"][i], FileAccess.WRITE)
		f.store_string(JSON.stringify(part, "\t"))
		print("part ", i, ": ", part.size())
	quit()
