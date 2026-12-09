extends Node
## Отправка ошибок скриптов/движка в Sentry (envelope API). Создаётся только из Services.boot,
## когда в настройках crash_report.enabled = true и задан dsn. Без DSN этот файл не загружается.
## Отправляется: текст ошибки, файл:строка, стек GDScript, версия игры, ОС, модель устройства.
## Имя игрока, IP-адреса соперников и т.п. НЕ отправляются.

const Services := preload("res://scripts/core/services.gd")


class _Catcher extends Logger:
	var mutex := Mutex.new()
	var queue: Array = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
		var stack := ""
		for bt in script_backtraces:
			stack += bt.format()
		mutex.lock()
		if queue.size() < 50:
			queue.append({
				"msg": rationale if rationale != "" else code,
				"where": "%s:%d (%s)" % [file, line, function],
				"kind": ["error", "warning", "script", "shader"][clampi(error_type, 0, 3)],
				"stack": stack,
			})
		mutex.unlock()

	func _log_message(_message: String, _error: bool) -> void:
		pass

	func take() -> Array:
		mutex.lock()
		var q := queue
		queue = []
		mutex.unlock()
		return q


var _catcher: _Catcher
var _endpoint := ""
var _auth := ""
var _dsn := ""
var _sent := 0
var _max := 20
var _seen := {}          # одинаковые ошибки — один раз за сессию
var _busy := false
var _out: Array = []
var _http: HTTPRequest


func _ready() -> void:
	var s := Services.section("crash_report")
	_dsn = str(s.get("dsn", ""))
	_max = int(s.get("max_per_session", 20))
	if not _parse_dsn(_dsn):
		push_warning("crash_report: неверный DSN, отчёты выключены")
		queue_free()
		return
	_http = HTTPRequest.new()
	_http.timeout = 15
	add_child(_http)
	_http.request_completed.connect(func(_r, _c, _h, _b): _busy = false; _pump())
	_catcher = _Catcher.new()
	OS.add_logger(_catcher)


func _exit_tree() -> void:
	if _catcher:
		OS.remove_logger(_catcher)


func _process(_dt: float) -> void:
	if _catcher == null:
		return
	for e in _catcher.take():
		if e["kind"] == "warning":
			continue
		var key := str(e["where"]) + str(e["msg"])
		if _seen.has(key) or _sent >= _max:
			continue
		_seen[key] = true
		_sent += 1
		_out.append(_event(e))
	_pump()


## https://KEY@HOST/PROJECT_ID → https://HOST/api/PROJECT_ID/envelope/
func _parse_dsn(dsn: String) -> bool:
	var rx := RegEx.create_from_string("^(https?)://([^@:/]+)(?::[^@/]*)?@([^/]+)/(?:.*/)?(\\d+)$")
	var m := rx.search(dsn.strip_edges())
	if m == null:
		return false
	_endpoint = "%s://%s/api/%s/envelope/" % [m.get_string(1), m.get_string(3), m.get_string(4)]
	_auth = "Sentry sentry_version=7, sentry_client=kozyrnaya-arena/1.0, sentry_key=%s" % m.get_string(2)
	return true


func _event(e: Dictionary) -> Dictionary:
	var id := ""
	for i in 32:
		id += "0123456789abcdef"[randi() % 16]
	return {
		"event_id": id,
		"timestamp": Time.get_unix_time_from_system(),
		"platform": "other",
		"level": "error",
		"release": "kozyrnaya-arena@" + str(ProjectSettings.get_setting("application/config/version", "?")),
		"logger": "godot." + str(e["kind"]),
		"message": {"formatted": str(e["msg"])},
		"culprit": str(e["where"]),
		"extra": {"where": e["where"], "stack": e["stack"]},
		"tags": {
			"os": OS.get_name(),
			"device": OS.get_model_name(),
			"renderer": str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "")),
			"godot": Engine.get_version_info().get("string", ""),
		},
	}


func _pump() -> void:
	if _busy or _out.is_empty() or _http == null:
		return
	var ev: Dictionary = _out.pop_front()
	var body := JSON.stringify({"event_id": ev["event_id"], "dsn": _dsn}) + "\n" \
		+ JSON.stringify({"type": "event"}) + "\n" + JSON.stringify(ev) + "\n"
	var headers := PackedStringArray(["Content-Type: application/x-sentry-envelope", "X-Sentry-Auth: " + _auth])
	if _http.request(_endpoint, headers, HTTPClient.METHOD_POST, body) == OK:
		_busy = true
