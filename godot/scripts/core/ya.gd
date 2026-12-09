extends Node
## Автозагрузка Ya — Яндекс Игры (Сборка 1). Работает только в веб-сборке для Яндекса: в её index.html
## подключён /sdk.js (это делает build/godot/package.sh). На ПК, телефоне, itch.io и сайте модуль спит.
## Что делает по требованиям Яндекса:
##  - YaGames.init(), затем LoadingAPI.ready() — когда главное меню на экране;
##  - язык из ysdk.environment.i18n.lang, если игрок сам его не выбирал;
##  - звук выключается, пока вкладка не в фокусе (на любой веб-площадке) и пока идёт реклама;
##  - полноэкранная реклама — только в логической паузе (после окончания партии); частоту решает Яндекс.

signal lang_detected(code: String)

var active := false          # SDK Яндекса подключён и инициализирован
var _ready_sent := false
var _want_ready := false
var _lang_sent := false
var _mute := {}               # причины тишины: "focus", "ad"
var _ad_running := false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS   # реклама ставит дерево на паузу, а модуль должен её дождаться
	if not OS.has_feature("web"):
		return
	if not bool(JavaScriptBridge.eval("typeof YaGames !== 'undefined'", true)):
		return
	JavaScriptBridge.eval("""
		window.kzYa = {sdk: null, lang: '', ad: ''};
		YaGames.init().then(function (s) {
			window.kzYa.sdk = s;
			try { window.kzYa.lang = s.environment.i18n.lang || ''; } catch (e) {}
		}).catch(function (e) { console.warn('YaGames.init', e); });
	""", true)
	active = true
	var t := Timer.new()
	t.wait_time = 0.25
	t.autostart = true
	t.timeout.connect(_poll)
	add_child(t)

## Сообщить Яндексу, что игра загружена и готова (зовёт game.gd, когда показано главное меню).
func game_ready() -> void:
	_want_ready = true
	_poll()

func _poll() -> void:
	if not active or not bool(JavaScriptBridge.eval("!!(window.kzYa && window.kzYa.sdk)", true)):
		return
	if not _lang_sent:
		_lang_sent = true
		var code := String(JavaScriptBridge.eval("window.kzYa.lang", true))
		if code != "":
			lang_detected.emit(code if code in L.LANGS else ("ru" if code in ["be", "kk", "uk", "uz"] else "en"))
	if _want_ready and not _ready_sent:
		_ready_sent = true
		JavaScriptBridge.eval("var f = window.kzYa.sdk.features; if (f && f.LoadingAPI) f.LoadingAPI.ready();", true)
	if _ad_running:
		var st := String(JavaScriptBridge.eval("window.kzYa.ad", true))
		if st == "closed" or st == "error":
			_ad_running = false
			_set_mute("ad", false)
			get_tree().paused = false

## Полноэкранная реклама в логической паузе (конец партии). Звук и игра на паузе, пока она на экране.
func ad_break() -> void:
	if not active or _ad_running or not _ready_sent:
		return
	_ad_running = true
	_set_mute("ad", true)
	get_tree().paused = true
	JavaScriptBridge.eval("""
		window.kzYa.ad = 'pending';
		window.kzYa.sdk.adv.showFullscreenAdv({callbacks: {
			onOpen: function () { window.kzYa.ad = 'open'; },
			onClose: function () { window.kzYa.ad = 'closed'; },
			onError: function () { window.kzYa.ad = 'error'; }
		}});
	""", true)
	# страховка: если SDK не ответил, через 90 с игра продолжится сама
	get_tree().create_timer(90.0, true, false, true).timeout.connect(func():
		if _ad_running:
			_ad_running = false
			_set_mute("ad", false)
			get_tree().paused = false)

func _notification(what: int) -> void:
	if not OS.has_feature("web"):
		return
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_set_mute("focus", true)
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_set_mute("focus", false)

func _set_mute(reason: String, on: bool) -> void:
	if on:
		_mute[reason] = true
	else:
		_mute.erase(reason)
	AudioServer.set_bus_mute(0, not _mute.is_empty())
