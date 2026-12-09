extends RefCounted
## Внешние сервисы (TURN, отчёты об ошибках, Nakama). ВСЁ ВЫКЛЮЧЕНО по умолчанию.
## Как включить — docs/SERVICES.md.
##
## Источники настроек (следующий перекрывает предыдущий):
##   1) DEFAULTS ниже (в сборке; всё off);
##   2) BUILT_IN — сюда вписать значения перед выпуском, если сервис нужен всем игрокам;
##   3) user://services.json — локально на одном ПК (для проверки, без пересборки).

const DEFAULTS := {
	# Свой TURN-сервер (coturn, см. server/coturn). Нужен, когда игроки за строгим NAT / мобильным интернетом.
	"turn": {
		"enabled": false,
		"urls": [],          # например ["turn:turn.example.kz:3478?transport=udp", "turn:turn.example.kz:3478?transport=tcp"]
		"username": "",
		"credential": "",
	},
	# Отчёты об ошибках в Sentry (или совместимый GlitchTip). DSN вида https://KEY@HOST/PROJECT_ID
	"crash_report": {
		"enabled": false,
		"dsn": "",
		"max_per_session": 20,   # не заваливать сервер одной и той же ошибкой
	},
	# Игровой сервер Nakama (подбор, рейтинги). Клиентская часть ещё не написана — только адрес.
	"nakama": {
		"enabled": false,
		"host": "",
		"port": 7350,
		"server_key": "defaultkey",
		"ssl": false,
	},
}

const BUILT_IN := {}

const USER_FILE := "user://services.json"

static var _cfg: Dictionary = {}


static func config() -> Dictionary:
	if _cfg.is_empty():
		_cfg = _merge(DEFAULTS.duplicate(true), BUILT_IN)
		if FileAccess.file_exists(USER_FILE):
			var parsed = JSON.parse_string(FileAccess.get_file_as_string(USER_FILE))
			if parsed is Dictionary:
				_cfg = _merge(_cfg, parsed)
	return _cfg


static func section(name: String) -> Dictionary:
	var s = config().get(name, {})
	return s if s is Dictionary else {}


static func enabled(name: String) -> bool:
	return bool(section(name).get("enabled", false))


## Список ICE-серверов для WebRTC: базовые STUN + TURN, если он включён и заполнен.
static func ice_servers(base: Array) -> Array:
	var out := base.duplicate(true)
	var t := section("turn")
	if bool(t.get("enabled", false)) and t.get("urls", []) is Array and not (t["urls"] as Array).is_empty():
		out.append({
			"urls": t["urls"],
			"username": str(t.get("username", "")),
			"credential": str(t.get("credential", "")),
		})
	return out


## Вызывается один раз при старте (Data._ready). Если отчёты выключены — ничего не делает.
static func boot(owner: Node) -> void:
	if not enabled("crash_report") or str(section("crash_report").get("dsn", "")) == "":
		return
	var cr: Node = load("res://scripts/core/crash_report.gd").new()
	cr.name = "CrashReport"
	owner.add_child.call_deferred(cr)


static func _merge(a: Dictionary, b: Dictionary) -> Dictionary:
	for k in b:
		if a.get(k) is Dictionary and b[k] is Dictionary:
			a[k] = _merge(a[k], b[k])
		else:
			a[k] = b[k]
	return a
