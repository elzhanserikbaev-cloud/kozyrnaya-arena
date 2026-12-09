class_name L
extends RefCounted
## Перевод (2.9.0). Внутри игры весь текст русский: данные, сохранения, сеть и статистика не зависят от языка.
## На экран текст идёт через таблицы i18n/<язык>.json (ключ — русская строка).
## Обычные надписи Label/Button Godot переводит сам; строки из кода — через L.t(), фразы с подстановками — L.f().

## Языки игры: код → название на своём языке.
const LANGS := {"ru": "Русский", "en": "English", "zh": "中文", "ja": "日本語", "ko": "한국어"}
const ORDER := ["ru", "en", "zh", "ja", "ko"]

static var lang := "ru"
static var _loaded := {}

## Перевод одной строки (если перевода нет — возвращается как есть).
static func t(s: Variant) -> String:
	if lang == "ru":
		return String(s)
	return String(TranslationServer.translate(String(s)))

## Перевод шаблона и всех строковых подстановок: L.f("Раунд %d · %s", [n, hand_name]).
static func f(template: String, args: Variant = []) -> String:
	var a: Array = args if args is Array else [args]
	if lang == "ru":
		return template % a
	var out: Array = []
	for x in a:
		out.append(t(x) if (x is String or x is StringName) else x)
	return t(template) % out

## Включить язык: подгружает таблицу и переключает TranslationServer.
static func set_lang(code: String) -> void:
	if not LANGS.has(code):
		code = "en"
	lang = code
	if code != "ru" and not _loaded.has(code):
		var path := "res://i18n/%s.json" % code
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		var tr := Translation.new()
		tr.locale = code
		if d is Dictionary:
			for k in d:
				tr.add_message(k, String(d[k]))
		TranslationServer.add_translation(tr)
		_loaded[code] = true
	TranslationServer.set_locale(code)

## Язык системы → язык игры (новому игроку): незнакомый язык → английский, русский/СНГ → русский.
static func detect() -> String:
	var os := OS.get_locale_language()
	if os in ["ru", "uk", "be", "kk", "ky", "uz", "tg", "hy", "az", "ka", "tk"]:
		return "ru"
	if os in LANGS:
		return os
	return "en"

## Язык из user://settings.json (или по системе) — вызывается в самом начале запуска.
static func boot() -> void:
	var code := ""
	if FileAccess.file_exists("user://settings.json"):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("user://settings.json"))
		if d is Dictionary:
			code = String(d.get("lang", ""))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lang="):
			code = a.substr(7)
	set_lang(code if code != "" else detect())
