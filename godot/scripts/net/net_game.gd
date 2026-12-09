extends Node
## Сетевая партия поверх Net (ENet по локалке или WebRTC по коду комнаты).
## Ведущий (id 1) — авторитет: держит лобби и ОЗ всех игроков, ботов, пары, считает бои и урон.
## У каждого игрока своя экономика (магазин, золото, уровень) — локальный Match, как в web-версии.
## Раунд: все закупаются → «В бой!» шлёт ведущему снимок поля → ведущий ставит пары и шагает бои,
## дожидаясь, пока оба участника досмотрят ход (ack) → итог раунда каждому → следующий раунд.
##
## Возврат в партию (PROTO 3):
##   клиент → ведущий  hello [имя, PROTO, токен, {live, seen}]  — токен "" при первом входе
##   ведущий → клиент  welcome [ключ, токен]                     — место в лобби; токен клиент хранит в памяти и в user://
##                     rejected [причина]                        — места нет (занял бот / партия окончена / другая версия)
##                     resume [{key, players, round, hp, streak, alive, battle, submitted, results[], timer, next, state?}]
##                     host_left []                              — ведущий сам вышел: не переподключаться
##   клиент → ведущий  keep [Match.save_state()]                 — в начале магазина и при «В бой!» (для перезапуска игры)
## Реакции: клиент → ведущий react [i]; ведущий → всем react [ключ, i] (антиспам у обоих, REACT_GAP).

const PROTO := 3   # 2: Стражи арены, легенды и награды; 3: возврат в партию (токен), реакции
const MAX_PLAYERS := 8
## 2.7.1: возврат после обрыва. Ведущий держит место отвалившегося RECONNECT_HOLD с — за него играет
## прошлое поле, на табло «нет связи»; потом место занимает бот. Клиент сам входит снова тем же способом.
const RECONNECT_HOLD := 180.0
const RESUME_FRESH := 600         # кнопка «Вернуться в партию» в меню — если токен свежее 10 минут
const RECONNECT_EVERY := 4.0      # клиент: пауза между попытками входа
const REACT_GAP := 1.5            # реакции: не чаще раза в 1,5 с
const NetReactions := preload("res://scripts/net/net_reactions.gd")
const PeerJSSignaling := preload("res://scripts/net/peerjs_signaling.gd")
const ACK_TIMEOUT := 8.0
## 2.6.1: таймер хода, его видят все. На закупку — SUBMIT_TIMEOUT с от начала раунда;
## как только кто-то нажал «В бой!», остальным остаётся не больше AFTER_FIRST с.
## Время вышло — ведущий просит опоздавших отправить поле (клиент сам расставит героев и закроет окна),
## а через FORCE_GRACE с без ответа играет их прошлым полем.
const SUBMIT_TIMEOUT := 90.0
const AFTER_FIRST := 30.0
const FORCE_GRACE := 8.0
var submit_timeout := SUBMIT_TIMEOUT
var _forced := false                # ведущий: опоздавшим уже отправлено «время вышло»
var deadline_local := 0.0           # у всех: когда кончится время хода (часы этого компьютера), 0 — таймера нет
var _last_tick := -1
## Быстрая игра: ведущий ждёт до QUICK_WAIT с или пока не соберётся QUICK_START_HUMANS людей,
## потом добирает ботов до QUICK_FILL игроков и начинает.
const QUICK_WAIT := 40.0
const QUICK_START_HUMANS := 4
const QUICK_FILL := 6

var game: Node                      # game.gd
var view := ""                      # "" | "menu" | "lobby" | "play"
var menu_kind := "online"
var my_name := ""
# ---- общее (у всех) ----
var players: Array = []             # [{id, name, hp, alive, place, bot, streak}] — от ведущего
var started := false
var round_n := 1
var opp := {}                       # {id, name, hp, streak} — соперник текущего/прошлого боя
var next_info := {}                 # соперник следующего раунда {round, id, name, hp, streak, board, ghost | monster} — от ведущего
var waiting := false                # снимок отправлен, ждём боя
var rb: RemoteBattle = null
var _pending_ack := -1
# ---- только у ведущего ----
var H := {}                         # id → {id, name, hp, streak, allin_cd, alive, place, bot, side, snap, submitted}
var _next_bot := -1
var _rng: Rng
var _battles: Array = []            # [{b, home, away, ghost_of, acks:{}, t, done}]
var _submit_deadline := 0.0
var _resolving := false
var _typed_ip := ""
var _quick_deadline := 0.0          # ведущий быстрой игры: когда начинать
var _quick_left := -1               # у всех: сколько секунд до старта (от ведущего)
var _quick_lbl: Label = null
var h_round := 1                    # номер раунда у ведущего (для боёв и урона)
var _rm: Match = null               # помощник ведущего: офферы наград ботам (только _gen_offers/_apply_offer)
var _plan: Array = []               # ведущий: пары раунда _plan_round [[home, away, призрак?]] (id ботов < 0, поэтому флаг, а не -1) — ставятся заранее,
var _plan_round := 0                #   чтобы в магазине каждый видел, с кем будет следующий бой
# ---- возврат в партию ----
# Ключ игрока в H (и id в players) — его ПЕРВЫЙ peer id, он не меняется. После возврата у игрока новый
# peer id: ведущий помнит соответствие (_peer_of: ключ → peer, _key_of: peer → ключ).
var _peer_of := {}
var _key_of := {}
var _over := false                  # ведущий: партия окончена (вернувшемуся — итоги)
var _my_key := 0                    # клиент: мой ключ у ведущего (0 — как peer id)
var _token := ""                    # клиент: токен места, выдан ведущим при входе
var _target := {}                   # клиент: куда подключались (Net.target())
var _seen := 0                      # клиент: последний раунд, итог которого применён
var _reconnecting := false
var _reconn_until := 0.0
var _reconn_next := 0.0
var _reconn_tries := 0
var _reconn_lbl: Label = null
var _host_gone := false             # ведущий сам закрыл игру — возвращаться некуда
var _game_done := false             # клиент: пришли итоги партии
var lan_port := 8777                # порт LAN-ведущего (автотесты могут задать свой)
var _late_round := 0               # клиент: раунд, бои которого шли без него (вернулся посреди боёв)
var reactions: Control = null       # кнопка и всплывашки реакций (net_reactions.gd)
var _react_t := -10.0

func setup(g: Node) -> void:
	game = g
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--submit-timeout="): submit_timeout = float(a.substr(17))   # для автотестов
	name = "NetGame"
	Net.connected.connect(_on_connected)
	Net.connection_failed.connect(_on_failed)
	Net.peer_joined.connect(_on_peer_joined)
	Net.peer_left.connect(_on_peer_left)
	Net.disconnected.connect(_on_disconnected)
	Net.room_ready.connect(func(_c): _show_lobby())
	Net.quick_switch.connect(_on_quick_switch)
	if Net.has_signal("lan_games_changed"):
		Net.lan_games_changed.connect(func(_l): if view == "menu" and menu_kind == "lan": show_menu("lan"))
	my_name = _load_name()

# =================== меню и лобби ===================
func _load_name() -> String:
	if FileAccess.file_exists("user://name.txt"):
		return FileAccess.get_file_as_string("user://name.txt").strip_edges().left(16)
	return ""

func _save_name(n: String) -> void:
	var f := FileAccess.open("user://name.txt", FileAccess.WRITE)
	if f: f.store_string(n)

func _name_row() -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	h.add_child(game._ink(L.t("Ваше имя"), 18))
	h.get_child(0).custom_minimum_size.x = 130
	var le := LineEdit.new()
	le.text = my_name
	le.placeholder_text = L.t("Как вас зовут")
	le.max_length = 16
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	le.text_changed.connect(func(t): my_name = t.strip_edges(); _save_name(my_name))
	h.add_child(le)
	return h

func _nm() -> String:
	return my_name if my_name != "" else (L.f("Игрок %d", (randi() % 90 + 10)))

func show_menu(kind: String) -> void:
	menu_kind = kind
	view = "menu"
	var subs := {"online": L.t("Один создаёт комнату и сообщает друзьям код из 6 знаков. Можно играть и с ботами."), "lan": L.t("Все должны быть в одной сети Wi-Fi. Игры в сети находятся сами."), "quick": L.f("Найдём стол с другими игроками через интернет. Если никого нет — вы станете ведущим и подождёте до %d секунд; пустые места займут боты.", int(QUICK_WAIT))}
	var titles := {"online": L.t("Онлайн по коду"), "lan": L.t("По локальной сети"), "quick": L.t("Быстрая игра")}
	var v: VBoxContainer = game._page(titles.get(kind, ""), subs.get(kind, ""))
	var saved := _load_resume()
	if not saved.is_empty():
		var where: String = L.t("по локальной сети") if String(saved.target.get("mode", "")) == "lan" else L.t("онлайн")
		v.add_child(game._button(L.f("Вернуться в партию (%s)", where), "net_resume", null, "GoldButton"))
	v.add_child(_name_row())
	if kind == "quick":
		v.add_child(game._button(L.t("Найти игру"), "net_quick", null, "GoldButton"))
	elif kind == "online":
		var b: Button = game._button(L.t("Создать комнату"), "net_host", null, "GoldButton")
		v.add_child(b)
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 10)
		var code := LineEdit.new()
		code.placeholder_text = L.t("КОД КОМНАТЫ")
		code.max_length = 8
		code.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		code.name = "Code"
		h.add_child(code)
		var j := Button.new()
		j.text = L.t("Войти")
		j.theme_type_variation = "BlueButton"
		j.custom_minimum_size = Vector2(150, 54)
		j.pressed.connect(func(): _join_online(code.text))
		code.text_submitted.connect(func(t): _join_online(t))
		h.add_child(j)
		v.add_child(h)
	else:
		v.add_child(game._button(L.t("Создать игру в сети"), "net_host", null, "GoldButton"))
		var games: Array = Net.get_lan_games() if Net.has_method("get_lan_games") else []
		Net.start_lan_browse()
		var any := false
		for g in games:
			if g.get("own", false):
				continue
			any = true
			var gb := Button.new()
			var why := ""
			if not g.get("compatible", true):
				why = L.f(" — другая версия игры (%s)", g.get("version", "?"))
			elif not g.get("open", true):
				why = L.t(" — идёт игра")
			gb.text = L.f("Войти: %s (%d/%d)%s", [g.name, g.players, g.max, why])
			gb.theme_type_variation = "BlueButton"
			gb.disabled = not g.get("open", true) or not g.get("compatible", true)
			gb.custom_minimum_size.y = 50
			gb.pressed.connect(func(): _join_lan(g.ip, int(g.port)))
			v.add_child(gb)
		if not any:
			v.add_child(game._ink(L.t("Ищем игры в сети…"), 16, "InkLabel"))
		var h := HBoxContainer.new()
		var ip := LineEdit.new()
		ip.placeholder_text = L.t("IP ведущего, например 192.168.1.5")
		ip.text = _typed_ip  # список игр обновляется — не теряем введённый адрес
		ip.text_changed.connect(func(t): _typed_ip = t)
		ip.text_submitted.connect(func(t): _join_lan(t.strip_edges(), 8777))
		ip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(ip)
		var j := Button.new()
		j.text = L.t("Войти по IP")
		j.custom_minimum_size = Vector2(170, 50)
		j.pressed.connect(func(): _join_lan(ip.text.strip_edges(), 8777))
		h.add_child(j)
		v.add_child(h)
	v.add_child(game._back("net_back"))
	v.set_meta("title", true)
	game.hud.show_overlay(v)

func on_act(name_: String, arg: Variant) -> void:
	match name_:
		"net_host":
			_host()
		"net_quick":
			_quick()
		"net_back":
			Net.leave()
			Net.stop_lan_browse()
			view = ""
			game._show_start()
		"net_bot_add":
			_host_add_bot()
		"net_bot_remove":
			_host_remove_bot()
		"net_start":
			_host_start()
		"net_quick_go":
			_quick_start()
		"net_leave":
			_clear_resume()
			if started and Net.is_connected_ready():
				# ушёл сам: ведущий сразу отдаёт место боту, клиенты не ждут возвращения ведущего
				if Net.is_host:
					_to_all("host_left", [])
				else:
					_to_host("bye", [])
				await get_tree().create_timer(0.25).timeout   # дать сообщению уйти до закрытия соединения
			_leave_to_menu()
		"net_resume":
			_resume_from_file()
		"net_react":
			send_reaction(int(arg))
		"net_react_toggle":
			game.settings.reactions = not bool(game.settings.get("reactions", true))
			game._save_settings()
			if reactions:
				reactions.set_enabled(bool(game.settings.reactions))
			game._show_pause()
		"net_next":
			game.hud.show_overlay(null)
			next_round()

func _host() -> void:
	Net.player_name = _nm()
	if menu_kind == "online":
		game.hud.show_overlay(game._ink(L.t("Создаём комнату…"), 22))
		Net.host_online()
	else:
		Net.stop_lan_browse()
		Net.host_lan(lan_port)

func _quick() -> void:
	Net.player_name = _nm()
	game.hud.show_overlay(game._ink(L.t("Ищем стол с игроками…"), 22))
	Net.quick_match()

func _on_quick_switch() -> void:
	# одинокий ведущий пересаживается за стол, где уже есть люди
	H.clear()
	players.clear()
	_quick_deadline = 0.0
	game.hud.show_overlay(game._ink(L.t("Нашёлся стол с игроками — пересаживаемся…"), 22))

func _join_online(code: String) -> void:
	if code.strip_edges() == "":
		game.hud.toast(L.t("Введите код комнаты"), "bad"); return
	game.hud.show_overlay(game._ink(L.f("Подключаемся к комнате %s…", code.to_upper()), 22))
	Net.join_online(code)

func _join_lan(ip: String, port: int) -> void:
	if ip == "":
		game.hud.toast(L.t("Введите IP ведущего"), "bad"); return
	Net.stop_lan_browse()
	game.hud.show_overlay(game._ink(L.f("Подключаемся к %s…", ip), 22))
	Net.join_lan(ip, port)

func _on_connected() -> void:
	if Net.is_host:
		_rng = Rng.new(int(Time.get_unix_time_from_system()) & 0x7fffffff)
		H.clear()
		H[1] = _new_player(1, _nm(), false)
		if Net.quick:
			_quick_deadline = Time.get_ticks_msec() / 1000.0 + QUICK_WAIT
			_quick_left = int(QUICK_WAIT)
		_broadcast_lobby()
		_show_lobby()
	else:
		if not _reconnecting:
			_target = Net.target()
		_to_host("hello", [_nm(), PROTO, _token, {"live": started, "seen": _seen}])
		if _reconnecting:
			_reconn_text(L.t("Связь есть — восстанавливаем партию…"))
		else:
			game.hud.show_overlay(game._ink(L.t("Подключено. Ждём ведущего…"), 22))

func _on_failed(reason: String) -> void:
	if _reconnecting:
		_reconn_next = minf(_reconn_next, Time.get_ticks_msec() / 1000.0 + RECONNECT_EVERY)
		_reconn_text(L.f("Не получилось (%s). Пробуем ещё…", reason))
		return
	game.hud.toast(reason, "bad")
	show_menu(menu_kind)

func _on_disconnected() -> void:
	if _token != "" and (started or _reconnecting) and not _game_done and not _host_gone:
		_begin_reconnect(1.0)
		return
	game.hud.toast(L.t("Ведущий закрыл игру") if _host_gone else L.t("Связь с ведущим потеряна"), "bad")
	if _host_gone:
		_clear_resume()
	_leave_to_menu()

func _leave_to_menu() -> void:
	Net.leave()
	started = false
	_reconnecting = false
	view = ""
	H.clear()
	players.clear()
	if reactions:
		reactions.queue_free()
		reactions = null
	game.net_game = null
	game.in_battle = false
	queue_free()
	game._show_start()

func _show_lobby() -> void:
	if started:
		return
	view = "lobby"
	var v: VBoxContainer = game._vbox(12)
	v.add_child(game._ink(L.t("Быстрая игра") if Net.quick else L.t("Лобби"), 34, "TitleLabel"))
	_quick_lbl = null
	if Net.quick:
		_quick_lbl = game._ink("", 18)
		_update_quick_label()
		v.add_child(_quick_lbl)
	elif Net.mode == "online" and Net.room_code != "":
		var c: Label = game._ink(L.f("Код комнаты: %s", Net.room_code), 30, "TitleLabel")
		c.add_theme_color_override("font_color", Color("8a2a1a"))
		v.add_child(c)
		v.add_child(game._ink(L.t("Скажите этот код друзьям: «Онлайн по коду» → ввести код → «Войти»."), 16))
	elif Net.mode == "lan":
		v.add_child(game._ink(L.t("Друзья увидят вашу игру в разделе «По локальной сети»."), 16))
	for p in players:
		var row: Label = game._ink(L.f("%s%s%s", [p.name, L.t(" · бот") if p.bot else "", L.t(" · ведущий") if int(p.id) == 1 else ""]), 20)
		v.add_child(row)
	if Net.is_host and Net.quick:
		var qs: Button = game._button(L.t("Начать сейчас (с ботами)"), "net_quick_go", null, "GoldButton")
		v.add_child(qs)
	elif Net.is_host:
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 10)
		var a: Button = game._button(L.t("Добавить бота"), "net_bot_add")
		var r: Button = game._button(L.t("Убрать бота"), "net_bot_remove")
		a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		r.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(a); h.add_child(r)
		v.add_child(h)
		var s: Button = game._button(L.f("Начать игру (%d)", players.size()), "net_start", null, "GoldButton")
		s.disabled = players.size() < 2
		v.add_child(s)
	else:
		v.add_child(game._ink(L.t("Ждём, когда ведущий начнёт игру…"), 18))
	v.add_child(game._button(L.t("Выйти"), "net_leave"))
	game.hud.show_overlay(v)

# =================== транспорт ===================
func _to_host(method: String, args: Array) -> void:
	if Net.is_host:
		callv("_h_" + method, [1] + args)
	elif Net.is_connected_ready():
		rpc_id(1, "_rpc_host", method, args)   # связи нет — сообщение пропадает (ведущий всё восстановит при возврате)

## id — ключ игрока в H (у вернувшегося — его прежний id; сообщение уйдёт на нынешний peer id).
func _to_peer(id: int, method: String, args: Array) -> void:
	if id < 0:
		return  # бот
	var pid := int(_peer_of.get(id, id))
	if pid == 1:
		callv("_c_" + method, args)
	elif multiplayer.get_peers().has(pid):
		rpc_id(pid, "_rpc_client", method, args)

func _to_all(method: String, args: Array) -> void:
	for id in H:
		_to_peer(int(id), method, args)

@rpc("any_peer", "call_remote", "reliable")
func _rpc_host(method: String, args: Array) -> void:
	if not Net.is_host or not has_method("_h_" + method):
		return
	var from := multiplayer.get_remote_sender_id()
	callv("_h_" + method, [int(_key_of.get(from, from))] + args)

@rpc("authority", "call_remote", "reliable")
func _rpc_client(method: String, args: Array) -> void:
	if has_method("_c_" + method):
		callv("_c_" + method, args)

# =================== ведущий: лобби ===================
func _new_player(id: int, nm: String, bot: bool) -> Dictionary:
	return {"id": id, "name": nm, "hp": Data.START_HP, "streak": 0, "allin_cd": 0, "alive": true, "place": 0,
		"bot": bot, "side": Rules.new_side(nm) if bot else {}, "snap": {}, "submitted": false,
		# возврат в партию: токен места, связь, состояние клиента (Match.save_state) и итоги раундов
		"token": "", "off": false, "drop_t": 0.0, "late": false, "state": {}, "results": {}, "react_t": -10.0}

func _public() -> Array:
	var out: Array = []
	for id in H:
		var p: Dictionary = H[id]
		out.append({"id": p.id, "name": p.name, "hp": p.hp, "alive": p.alive, "place": p.place, "bot": p.bot, "streak": p.streak,
			"off": bool(p.get("off", false))})
	return out

func _broadcast_lobby() -> void:
	_to_all("lobby", [_public(), started, h_round])

## Вход игрока. token — место, выданное раньше (возврат после обрыва); info = {live, seen}:
## live — у клиента цела его партия (тот же процесс), seen — последний раунд, итог которого он применил.
func _h_hello(from: int, nm: String, proto: int, token: String = "", info: Dictionary = {}) -> void:
	if proto != PROTO:
		_to_peer(from, "rejected", [L.t("Версии игры не совпадают. Обновите игру")])
		return
	if token != "":
		var key := _key_by_token(token)
		if key != 0 and not H[key].bot:
			_rebind(key, from)
			_send_resume(key, info)
			return
		if started or _over:
			_to_peer(from, "rejected", [L.t("Ваше место за столом уже занял бот") if started else L.t("Партия уже закончилась")])
			return
	if started or _over:
		_to_peer(from, "rejected", [L.t("Игра уже началась")])
		return
	H[from] = _new_player(from, String(nm).left(16), false)
	H[from].token = PeerJSSignaling.random_token(20)
	_to_peer(from, "welcome", [from, H[from].token])
	_broadcast_lobby()

func _key_by_token(token: String) -> int:
	for id in H:
		if int(id) > 0 and String(H[id].get("token", "")) == token:
			return int(id)
	return 0

## Вернувшийся игрок: старый ключ — на новый peer id. Старое соединение (если ведущий ещё не заметил обрыв) рвём.
func _rebind(key: int, peer: int) -> void:
	var old := int(_peer_of.get(key, key))
	_key_of.erase(old)
	if peer == key:
		_peer_of.erase(key)
	else:
		_peer_of[key] = peer
		_key_of[peer] = key
	if old != peer and old != 1 and multiplayer.get_peers().has(old):
		multiplayer.multiplayer_peer.disconnect_peer(old)

func _on_peer_joined(_id: int) -> void:
	pass

func _on_peer_left(peer: int) -> void:
	if not Net.is_host:
		return
	var id := int(_key_of.get(peer, peer))
	if not H.has(id) or int(_peer_of.get(id, id)) != peer:
		return   # устаревшее соединение уже вернувшегося игрока
	_key_of.erase(peer)
	if not started:
		if not _over:
			H.erase(id)
			_peer_of.erase(id)
	elif not H[id].bot:
		# обрыв посреди партии: место держим RECONNECT_HOLD с, за игрока играет его прошлое поле
		var p: Dictionary = H[id]
		p.off = true
		p.late = false
		p.drop_t = Time.get_ticks_msec() / 1000.0
		for bt in _battles:
			if bt.acks.has(id):
				bt.acks[id] = true
		game._log_line("HOST_DROP %s round=%d" % [p.name, h_round])
		_check_all_submitted()
	_broadcast_lobby()

## Место так и не вернулось — его занимает бот с последним полем игрока.
func _to_bot(id: int) -> void:
	var p: Dictionary = H[id]
	p.bot = true
	p.off = false
	p.token = ""
	var side := Rules.new_side(p.name)
	side.hp = p.hp
	if not p.snap.is_empty():
		side.board = Rules.clean_board(p.snap.board)
	side.level = int(p.snap.get("level", 3))
	side.gold = 10
	p.side = side
	p.name += L.t(" (ушёл)")
	for bt in _battles:
		bt.acks[id] = true
	game._log_line("HOST_TO_BOT %s" % p.name)
	_check_all_submitted()
	_broadcast_lobby()

## Поле, которым играет отсутствующий: последнее отправленное, иначе — из сохранённого состояния клиента.
func _past_snap(p: Dictionary) -> Dictionary:
	var board: Array = []
	var lvl := 1
	var st: Dictionary = p.get("state", {})
	if st.get("p") is Dictionary:
		board = st.p.get("board", [])
		lvl = int(st.p.get("level", 1))
	return {"board": Rules.clean_board(board), "spells": [], "allin": false, "level": lvl}

## Игрок сам вышел из партии — место сразу занимает бот (без ожидания возврата).
func _h_bye(from: int) -> void:
	if started and H.has(from) and not H[from].bot and from != 1:
		_to_bot(from)

## Клиент прислал своё состояние (начало магазина / «В бой!») — пригодится, если он перезапустит игру.
func _h_keep(from: int, st: Dictionary) -> void:
	if H.has(from) and not H[from].bot:
		H[from].state = st

## Вернувшемуся — всё, чтобы продолжить: табло, раунд, его ОЗ, пропущенные итоги, фаза, соперник, таймер;
## если его партия не уцелела (перезапуск игры) — и сохранённое состояние Match.
func _send_resume(key: int, info: Dictionary) -> void:
	var p: Dictionary = H[key]
	p.off = false
	var live := bool(info.get("live", false))
	if _over:
		_to_peer(key, "game_over", [int(p.place), _public()])
		return
	var st: Dictionary = p.get("state", {})
	var from_r := int(info.get("seen", 0)) + 1 if live else int(st.get("round", 1))
	var rounds: Array = (p.results as Dictionary).keys().filter(func(r): return int(r) >= from_r)
	rounds.sort()
	var res: Array = rounds.map(func(r): return p.results[r])
	var now := Time.get_ticks_msec() / 1000.0
	var fighting := not _battles.is_empty() or _resolving
	if fighting:
		p.late = true   # к идущему бою не подключаем — ждёт итог раунда
	var d := {"key": key, "players": _public(), "round": h_round, "hp": int(p.hp), "streak": int(p.streak), "alive": bool(p.alive),
		"battle": fighting, "submitted": bool(p.submitted), "results": res,
		"timer": maxf(0.0, _submit_deadline - now) if not fighting and _submit_deadline > 0.0 else 0.0,
		"next": _next_info_for(key)}
	if not live:
		d.state = st
	game._log_line("HOST_RESUME %s round=%d live=%s results=%d battle=%s" % [p.name, h_round, live, res.size(), fighting])
	_to_peer(key, "resume", [d])
	_broadcast_lobby()

## Соперник раунда h_round для игрока (как в next_opp).
func _next_info_for(key: int) -> Dictionary:
	if _plan_round != h_round:
		return {}
	if h_round % Data.MONSTER_EVERY == 0:
		return {"round": h_round, "monster": true}
	for pr in _plan:
		var ghost: bool = bool(pr[2])
		for k in 2:
			if k == 1 and ghost:
				continue
			if int(pr[k]) == key and H.has(pr[1 - k]):
				var o: Dictionary = H[pr[1 - k]]
				return {"round": h_round, "id": o.id, "name": o.name + (L.t(" (призрак)") if ghost else ""),
					"hp": o.hp, "streak": o.streak, "board": Rules.clean_board(o.snap.get("board", [])), "allin": false}
	return {}

func _host_add_bot() -> void:
	if H.size() >= MAX_PLAYERS:
		game.hud.toast(L.f("Мест больше нет (до %d игроков)", MAX_PLAYERS), "bad"); return
	var names := [L.t("Шулер Вельт"), L.t("Мадам Ворона"), L.t("Граф Тень"), L.t("Сестра Пепла"), L.t("Барон Лёд"), L.t("Лиса Злата"), L.t("Старый Корень")]
	var id := _next_bot
	_next_bot -= 1
	H[id] = _new_player(id, names[(-id - 1) % names.size()] + L.t(" (бот)"), true)
	if not Rules.classic:
		H[id].side.gold = Match.START_GOLD_FAST     # 2.6.0: быстрый старт, как у людей
		Rules.add_xp(H[id].side, int(Data.XPNEED[1]))
	else:
		H[id].side.gold = 6
	_broadcast_lobby()

func _host_remove_bot() -> void:
	for id in H.keys():
		if H[id].bot:
			H.erase(id)
			_broadcast_lobby()
			return

func _host_start() -> void:
	if H.size() < 2:
		game.hud.toast(L.t("Нужно хотя бы 2 игрока: позовите друга или добавьте бота"), "bad"); return
	started = true
	Net.accepting_players = false
	h_round = 1
	_plan_pairs(h_round)    # соперник 1-го раунда уходит раньше «start» — табло сразу заполнено
	_to_all("start", [])
	_broadcast_lobby()
	_start_shop_timer()

func _update_quick_label() -> void:
	if _quick_lbl == null or not is_instance_valid(_quick_lbl):
		return
	var humans := players.filter(func(p): return not p.bot).size()
	var t := L.f("Игроков за столом: %d. ", max(humans, 1))
	if _quick_left >= 0:
		t += L.f("Старт через %d с или когда соберётся %d игрока. Пустые места займут боты.", [_quick_left, QUICK_START_HUMANS])
	else:
		t += L.t("Ждём начала…")
	_quick_lbl.text = t

## Ведущий быстрой игры: добрать ботов и начать.
func _quick_start() -> void:
	if started:
		return
	_quick_deadline = 0.0
	while H.size() < QUICK_FILL:
		_host_add_bot()
	_host_start()

func _quick_tick() -> void:
	if _quick_deadline <= 0.0 or started:
		return
	var now := Time.get_ticks_msec() / 1000.0
	var humans := 0
	for id in H:
		if not H[id].bot:
			humans += 1
	var left := int(ceil(_quick_deadline - now))
	if humans >= QUICK_START_HUMANS or left <= 0:
		_quick_start()
		return
	if left != _quick_left:
		_quick_left = left
		_to_all("quick_wait", [left])

func _c_quick_wait(left: int) -> void:
	_quick_left = left
	_update_quick_label()

# =================== клиент: лобби и старт ===================
func _c_lobby(list: Array, st: bool, _rn: int) -> void:
	players = list
	if not st and view != "play":
		_show_lobby()
	if view == "play":
		game._refresh_hud()

func _c_start() -> void:
	_begin_match({})
	game.hud.add_log(L.f("Сетевая игра: %d игроков.", players.size()), "#f3cf73")
	_take_next()
	_sync_rivals()
	game._sync_all()
	_save_resume()
	_send_keep()

## Своя партия клиента: новая или (возврат после перезапуска) из состояния, сохранённого у ведущего.
func _begin_match(state: Dictionary) -> void:
	Sfx.music("game")
	started = true
	view = "play"
	game.hud.show_overlay(null)
	for k in game.cards:
		game.cards[k].queue_free()
	game.cards.clear()
	game.hud.reset_hp()
	var m := Match.new(-1, true)   # Стражи, легенды и награды — как в одиночной игре
	if state.is_empty() or not m.load_state(state):
		m.new_game("normal")
	m.p.name = _nm()
	game.m = m
	round_n = m.round_n
	game.hud.clear_log()
	opp = {}
	_ensure_reactions()

## Ведущему — копия своего состояния (на случай перезапуска игры).
func _send_keep() -> void:
	if not Net.is_host and game.m:
		_to_host("keep", [game.m.save_state()])

## Соперники для ва-банка и награды: «лидер» — самый живучий из остальных.
func _sync_rivals() -> void:
	var top := 0
	var best_streak := 0
	for p in players:
		if int(p.id) != _my_id() and p.alive:
			top = maxi(top, int(p.hp))
			best_streak = maxi(best_streak, int(p.streak))
		if int(p.id) == _my_id():
			game.m.p.hp = int(p.hp)
			game.m.p.streak = int(p.streak)
	game.m.ai.hp = top
	game.m.ai.streak = best_streak
	game.m.ai.board = Rules.clean_board(opp.get("board", []))

## Ведущий сообщил соперника раунда: в магазине он сразу виден (имя, ОЗ, его прошлое поле на столе).
func _c_next_opp(info: Dictionary) -> void:
	next_info = info
	if view == "play" and int(info.get("round", 0)) == round_n and game.m.phase == "shop" and not waiting:
		_take_next()
		_sync_rivals()
		game._sync_all()

func _take_next() -> void:
	if int(next_info.get("round", 0)) != round_n or bool(next_info.get("monster", false)):
		return
	opp = next_info.duplicate(true)
	opp.erase("round")

func _my_id() -> int:
	return _my_key if _my_key != 0 else multiplayer.get_unique_id()

## Соперник ближайшего боя {id, name} (id 0 — Страж); пусто — пока неизвестен.
## В магазине и бою — текущий opp; на экране итогов — уже следующий (next_info).
func upcoming() -> Dictionary:
	var m: Match = game.m
	if m.phase == "result" or m.phase == "over":
		if int(next_info.get("round", 0)) != round_n + 1:
			return {}
		if bool(next_info.get("monster", false)):
			return {"id": 0, "name": String(Match.monster_info(round_n + 1).name)}
		return {"id": int(next_info.id), "name": String(next_info.name)}
	if m.extras and m.is_monster_round():
		return {"id": 0, "name": String(Match.monster_info(m.round_n).name)}
	if opp.is_empty():
		return {}
	return {"id": int(opp.get("id", 0)), "name": String(opp.get("name", ""))}

## Строки табло «Стол»: все игроки, живые по ОЗ, выбывшие по месту. next — соперник ближайшего боя.
func table_rows() -> Array:
	var me := _my_id()
	var nid := int(upcoming().get("id", 0))
	var rows: Array = []
	for p in players:
		rows.append({"id": int(p.id), "name": String(p.name), "hp": int(p.hp), "alive": bool(p.alive), "place": int(p.place),
			"me": int(p.id) == me, "next": nid != 0 and int(p.id) == nid, "off": bool(p.get("off", false))})
	rows.sort_custom(func(a, b):
		if a.alive != b.alive: return a.alive
		if not a.alive: return a.place < b.place
		return a.hp > b.hp)
	return rows

## Подпись над табло: «Следующий бой: …» / «Бой: …».
func next_text() -> String:
	var u := upcoming()
	if u.is_empty():
		return ""
	return (L.t("Бой: ") if game.m.phase in ["wait", "battle"] else L.t("Следующий бой: ")) + String(u.name)

func opp_name() -> String:
	return String(opp.get("name", L.t("Соперники")))

func opp_hp() -> int:
	return int(opp.get("hp", game.m.ai.hp))

# =================== клиент: бой ===================
func ready_for_battle() -> void:
	var m: Match = game.m
	if waiting or m.phase != "shop":
		return
	if Rules.board_count(m.p) == 0 and not Rules.all_units(m.p).is_empty():
		game.hud.toast(L.t("Поставьте хотя бы одного героя на линию"), "bad"); return
	if not m.pending_reward.is_empty():
		game._show_event(); return
	if not game.feed_state.is_empty():
		game._end_feed()
	waiting = true
	m.phase = "wait"
	var spells: Array = (m.p.hand as Array).filter(func(k): return Data.MAGIC[k].k == "spell")
	_send_keep()
	_to_host("submit", [{"board": m.p.board.duplicate(true), "spells": spells, "allin": m.p.allin, "level": m.p.level, "augs": Rules.augs_of(m.p).duplicate()}])
	game.hud.set_hint(L.t("Ждём остальных игроков…"))
	game._refresh_hud()
	game.hud.set_hint(L.t("Ждём остальных игроков…"))

func _c_battle_begin(info: Dictionary) -> void:
	waiting = false
	deadline_local = 0.0
	var m: Match = game.m
	if not m.pending_reward.is_empty() and m.reward_source in ["event", "augment"]:
		# ведущий начал бой по таймауту, а подарок «Перекрёстка» не выбран — выбираем за игрока, чтобы не застрять
		var ch: Dictionary = m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
		game.hud.show_overlay(null)
		game.hud.toast(L.f("Перекрёсток: выбрано за вас — %s", String(ch.get("offer", {}).get("title", ""))), "good")
		game._sync_all(false)
	m.phase = "battle"
	opp = info.opp
	m.ai.board = Rules.clean_board(info.opp.board)
	m.ai.hp = int(info.opp.hp)
	rb = RemoteBattle.new(info.units, info.hands, info.tag)
	game.hud.add_log(L.f("Раунд %d: против %s%s", [round_n, opp.name, L.t(" (призрак)") if info.get("ghost", false) else ""]), "#f3cf73")
	if bool(info.opp.get("allin", false)):
		game.hud.show_banner(L.f("%s: ва-банк!", opp.name), Color("e06a5a"))
	_pending_ack = -1
	await game._play_battle(rb, info.tag, _next_batch)
	_send_ack()
	game.hud.set_hint(L.t("Ждём, когда закончатся остальные бои…"))

func _next_batch() -> Array:
	_send_ack()
	if rb == null:
		return []
	var evs: Array = rb.take()
	if not evs.is_empty():
		for e in evs:
			if e.get("t", "") == "step":
				_pending_ack = int(e.n)
	return evs

func _send_ack() -> void:
	if _pending_ack >= 0:
		_to_host("ack", [_pending_ack])
		_pending_ack = -1

func _c_battle_events(evs: Array, units: Array) -> void:
	if rb:
		rb.push(evs, units)

func play_spell(hand_i: int, target_uid: int) -> Dictionary:
	var m: Match = game.m
	if rb == null or rb.over():
		return {"ok": false}
	var hand: Array = m.p.hand
	if hand_i < 0 or hand_i >= hand.size():
		return {"ok": false}
	var k: String = hand[hand_i]
	if Data.MAGIC[k].k != "spell":
		return {"ok": false, "reason": L.t("Усиления выдаются героям между боями")}
	if rb.spells_left(rb.my_tag) <= 0:
		return {"ok": false, "reason": L.t("За один бой можно разыграть 2 заклинания")}
	rb.used_spell(rb.my_tag)
	hand.remove_at(hand_i)
	_to_host("cast", [k, target_uid])
	return {"ok": true, "key": k}

func _c_round_result(r: Dictionary) -> void:
	waiting = false
	if game.m.round_n < int(r.get("round", round_n)):
		# вернувшийся ещё смотрел итог прошлого раунда, а ведущий досчитал следующий — догоняем молча
		game.hud.show_overlay(null)
		_advance_to(int(r.round))
		_late_round = 0
	_apply_result(r)
	_seen = int(r.get("round", round_n))
	_save_resume()
	game.in_battle = false
	game._after_battle_net(r)

## Итог раунда в своей партии: ОЗ, серия, золото и карта за голову, награды (без окна).
func _apply_result(r: Dictionary) -> void:
	var m: Match = game.m
	m.p.hp = int(r.hp)
	m.p.streak = int(r.streak)
	m.p.gold = int(m.p.gold) + int(r.get("gold", 0))
	if String(r.get("card", "")) != "" and (m.p.hand as Array).size() < Data.HAND_MAX:
		m.p.hand.append(r.card)
	if m.p.allin:
		m.p.allin_cd = round_n + 3
	if int(opp.get("id", -999)) != int(r.get("opp_id", 0)) and not bool(r.get("monster", false)):
		opp = {"id": int(r.get("opp_id", 0)), "name": String(r.get("opp_name", "")), "board": []}   # бой прошёл без нас (обрыв)
	opp.hp = int(r.get("opp_hp", opp.get("hp", 0)))
	m.phase = "result"
	if m.extras and bool(r.alive) and int(r.hp) > 0:
		if bool(r.get("monster", false)) and r.outcome == "win":
			r.awakened = Match.awaken_legends(m.p)
			for a in r.awakened:
				(r.notes as Array).append(L.f("Легенда пробудилась: %s %s", [String(a.name), "★".repeat(int(a.star))]))
			m._offer_player(m._gen_offers(m.p, true), "monster")
		elif not bool(r.get("monster", false)) and r.outcome == "win" and int(r.streak) in [3, 5]:
			(r.notes as Array).append(L.f("Серия из %d побед: выберите награду.", int(r.streak)))
			m._offer_player(m._gen_offers(m.p, false, int(r.streak)), "streak")
	if rb:
		rb.force_end()
	rb = null

## Итог раунда, который игрок пропустил целиком (был без связи): применить молча и перейти к следующему.
func _absorb_result(r: Dictionary) -> void:
	_advance_to(int(r.get("round", round_n)))
	_apply_result(r)
	_seen = round_n
	_advance_to(round_n + 1)

## Молча перейти к раунду rn (награды и «Перекрёсток» выбираются за игрока, доход начисляется).
func _advance_to(rn: int) -> void:
	var m: Match = game.m
	while m.round_n < rn:
		if not m.pending_reward.is_empty():
			m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
		round_n = m.round_n + 1
		m.round_n = round_n
		m.begin_round(false)
	round_n = m.round_n
	if not m.pending_reward.is_empty() and m.reward_source in ["event", "augment"]:
		m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))   # «Перекрёсток» пропущенного раунда

func next_round() -> void:
	var m: Match = game.m
	if m.phase != "result":
		return
	round_n += 1
	m.round_n = round_n
	m.begin_round(false)
	_take_next()
	if round_n == _late_round:
		# вернулись, когда бои этого раунда уже шли (за нас играло прошлое поле) — ждём итог
		_late_round = 0
		if not m.pending_reward.is_empty() and m.reward_source in ["event", "augment"]:
			m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
		m.phase = "wait"
		waiting = true
		_sync_rivals()
		game._sync_all()
		game.hud.set_hint(L.t("Бой этого раунда уже идёт — за вас играет прошлое поле. Ждём итог…"))
		_send_keep()
		return
	_sync_rivals()
	game._sync_all()
	game._show_event()
	if m.free_roll > 0:
		game.hud.toast(L.t("После поражения: первое обновление магазина бесплатно"), "good")
	if not m.income.is_empty():
		game.hud.toast(L.f("+%d золота за раунд", int(m.income.gold)))
	_send_keep()

func _c_game_over(place: int, list: Array) -> void:
	players = list
	started = false
	_game_done = true
	_reconnecting = false
	view = "play"
	_clear_resume()
	Profile.end_game("win" if place == 1 else "lose", place, list.size())
	var v: VBoxContainer = game._vbox(10)
	v.add_child(game._ink(L.t("Вы забрали банк!") if place == 1 else L.f("Ваше место: %d", place), 44, "TitleLabel"))
	var sorted := list.duplicate()
	sorted.sort_custom(func(a, b): return (int(a.place) if int(a.place) > 0 else 99) < (int(b.place) if int(b.place) > 0 else 99))
	for p in sorted:
		v.add_child(game._ink(L.f("%d. %s — %d ОЗ%s", [int(p.place), p.name, int(p.hp), L.t(" · бот") if p.bot else ""]), 19))
	v.add_child(game._stats_block(Profile.data.get("last", {})))
	v.add_child(game._button(L.t("В главное меню"), "net_leave", null, "GoldButton"))
	game.hud.show_overlay(v)

# =================== ведущий: раунд ===================
func _h_submit(from: int, snap: Dictionary) -> void:
	if not H.has(from) or not H[from].alive or not _battles.is_empty() or _resolving:
		return   # бои раунда уже идут (вернувшийся посреди боёв) — поле примем в следующем раунде
	var p: Dictionary = H[from]
	snap.board = Rules.clean_board(snap.get("board", []))
	var spells: Array = []
	for k in snap.get("spells", []):
		if Data.MAGIC.has(k) and Data.MAGIC[k].k == "spell" and spells.size() < Data.HAND_MAX:
			spells.append(k)
	snap.spells = spells
	snap.allin = bool(snap.get("allin", false)) and int(p.allin_cd) <= h_round
	var augs: Array = []
	for k in snap.get("augs", []):
		if Data.AUGS.has(String(k)) and not augs.has(String(k)) and augs.size() < Data.AUG_ROUNDS.size():
			augs.append(String(k))
	snap.augs = augs
	if augs.has("second_wind") and not p.get("sw_done", false):
		p.sw_done = true   # «Второе дыхание»: ОЗ в сети считает ведущий
		p.hp = int(p.hp) + 20
	p.snap = snap
	p.submitted = true
	var now := Time.get_ticks_msec() / 1000.0
	var cut := now + minf(AFTER_FIRST, submit_timeout)
	if not _forced and (_submit_deadline == 0.0 or cut < _submit_deadline):
		_set_deadline(cut)
	_check_all_submitted()

## Ведущий: новый срок хода — всем людям (секунды до конца, чтобы не зависеть от часов компьютеров).
func _set_deadline(t: float) -> void:
	_submit_deadline = t
	var left := maxf(0.0, t - Time.get_ticks_msec() / 1000.0)
	for id in H:
		if not H[id].bot and H[id].alive:
			_to_peer(int(id), "timer", [left])

func _start_shop_timer() -> void:
	_forced = false
	_set_deadline(Time.get_ticks_msec() / 1000.0 + submit_timeout)

## Клиент: срок хода от ведущего.
func _c_timer(left: float) -> void:
	deadline_local = Time.get_ticks_msec() / 1000.0 + left if left > 0.0 else 0.0
	_last_tick = -1

## Секунд до конца хода, -1 — таймера нет.
func time_left() -> int:
	if deadline_local <= 0.0 or not started:
		return -1
	return maxi(0, int(ceil(deadline_local - Time.get_ticks_msec() / 1000.0)))

## Клиент: время вышло — закрыть окна, выбрать подарки за игрока, расставить героев и отправить поле.
func _c_force_submit() -> void:
	var m: Match = game.m
	if not started or waiting or view != "play":
		return
	if m.phase == "result":
		if not m.pending_reward.is_empty():
			m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
		game.hud.show_overlay(null)
		next_round()
	if m.phase != "shop":
		return
	if not m.pending_reward.is_empty():
		m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
	game.hud.show_overlay(null)
	if not game.feed_state.is_empty():
		game._end_feed()
	game.hand_sel = -1
	game.sel_uid = -1
	if Rules.board_count(m.p) == 0 and not Rules.all_units(m.p).is_empty():
		Ai.arrange(m.p)
	game._sync_all(false)
	game.hud.toast(L.t("Время хода вышло — бой начинается"), "bad")
	ready_for_battle()

func _check_all_submitted() -> void:
	if not Net.is_host or not started or not _battles.is_empty() or _resolving:
		return
	for id in H:
		var p: Dictionary = H[id]
		if p.alive and not p.bot and not p.submitted and not p.off:   # без связи — не ждём, играет прошлое поле
			return
	_start_round_battles()

func _bot_turn(p: Dictionary) -> void:
	var s: Dictionary = p.side
	s.hp = p.hp
	s.streak = p.streak
	if h_round > 1:
		var inc := Rules.income(s, 0)
		s.gold = int(s.gold) + int(inc.gold)
		Rules.add_xp(s, 2)
	if Match.is_event_round(h_round) and not Rules.classic:
		_bot_event(p)
	if Match.is_aug_round(h_round) and not Rules.classic:
		var ao: Array = Match.gen_aug_offers(s, _rng)
		if not ao.is_empty():
			Match.apply_aug(s, String(ao[Ai.choose_reward(s, ao)].key), _rng)
			p.hp = int(s.hp)
	if h_round > 1:
		Match.aug_round_start(s, h_round, _rng)
	Ai.take_turn(s, h_round, "normal", _rng)
	Ai.magic(s, h_round, "normal", _rng)
	var spells: Array = (s.hand as Array).filter(func(k): return Data.MAGIC[k].k == "spell")
	p.snap = {"board": Rules.clean_board(s.board), "spells": spells, "allin": false, "level": s.level, "augs": Rules.augs_of(s).duplicate()}
	var top := 0
	for id in H:
		if H[id] != p and H[id].alive:
			top = maxi(top, int(H[id].hp))
	if Ai.wants_allin(s, top, h_round, _rng):
		p.snap.allin = true

func _start_round_battles() -> void:
	_submit_deadline = 0.0
	_forced = false
	for id in H:
		if not H[id].bot and H[id].alive:
			_to_peer(int(id), "timer", [0.0])
	var alive: Array = []
	for id in H:
		if H[id].alive:
			if H[id].bot:
				_bot_turn(H[id])
			elif H[id].snap.is_empty():
				H[id].snap = _past_snap(H[id])   # без связи с самого начала — поле из сохранённого состояния
			alive.append(id)
	if h_round % Data.MONSTER_EVERY == 0:
		_start_monster_battles(alive)
		return
	# пары поставлены заранее (_plan_pairs); если кого-то в них уже нет — ставим заново
	var ok := _plan_round == h_round and not _plan.is_empty()
	var planned := 0
	for pr in _plan:
		for k in 2:
			if not H.has(pr[k]) or not H[pr[k]].alive: ok = false
		planned += 1 if bool(pr[2]) else 2
	if not ok or planned != alive.size():
		_plan_pairs(h_round)
	var pairs: Array = _plan
	_battles.clear()
	for pr in pairs:
		var hp_: Dictionary = H[pr[0]]
		var ap: Dictionary = H[pr[1]]
		var ghost: bool = bool(pr[2])
		var ai_home: bool = hp_.bot
		var ai_away: bool = ap.bot or ghost
		var b := Battle.new(hp_.snap.board, ap.snap.board,
			{"name": hp_.name, "ai": ai_home, "hand": hp_.snap.spells if ai_home else [], "allin": hp_.snap.allin, "augs": hp_.snap.get("augs", [])},
			{"name": ap.name, "ai": ai_away, "hand": (ap.snap.spells if ai_away else []).duplicate(), "allin": false if ghost else ap.snap.allin, "augs": ap.snap.get("augs", [])},
			_rng.next_seed(), h_round)
		var bt := {"b": b, "home": pr[0], "away": pr[1], "ghost": ghost, "acks": {}, "t": 0.0, "done": false, "step": 0}
		_battles.append(bt)
		for tag in ["home", "away"]:
			var me_id = bt[tag]
			if tag == "away" and ghost:
				continue
			var other_id = bt[Battle.other(tag)]
			var o: Dictionary = H[other_id]
			_to_peer(int(me_id), "battle_begin", [{"tag": tag, "units": b.units(), "ghost": ghost and tag == "home",
				"hands": {"home": b.team_hand("home"), "away": b.team_hand("away")},
				"opp": {"id": o.id, "name": o.name + (L.t(" (призрак)") if ghost and tag == "home" else ""), "hp": o.hp, "streak": o.streak,
					"board": o.snap.board, "allin": o.snap.allin and not ghost}}])
		_reset_acks(bt)
		for id in bt.acks:
			bt.acks[id] = true   # первый ход — сразу

## Пары раунда rn: перемешиваем живых; нечётному достаётся «призрак» — копия поля случайного соперника.
## Каждому человеку сразу уходит его соперник (имя, ОЗ, прошлое поле), чтобы он видел его ещё в магазине.
func _plan_pairs(rn: int) -> void:
	_plan = []
	_plan_round = rn
	var alive: Array = []
	for id in H:
		if H[id].alive:
			alive.append(id)
	if rn % Data.MONSTER_EVERY == 0:
		for id in alive:
			_to_peer(int(id), "next_opp", [{"round": rn, "monster": true}])
		return
	for i in range(alive.size() - 1, 0, -1):
		var j := _rng.next_int(i + 1)
		var t = alive[i]; alive[i] = alive[j]; alive[j] = t
	var i := 0
	while i + 1 < alive.size():
		_plan.append([alive[i], alive[i + 1], false])
		i += 2
	if i < alive.size() and alive.size() > 1:
		var ghost_src = alive[_rng.next_int(alive.size() - 1)]
		_plan.append([alive[i], ghost_src, true])
	for pr in _plan:
		var ghost: bool = bool(pr[2])
		for k in 2:
			if k == 1 and ghost:
				continue
			var o: Dictionary = H[pr[1 - k]]
			_to_peer(int(pr[k]), "next_opp", [{"round": rn, "id": o.id, "name": o.name + (L.t(" (призрак)") if ghost else ""),
				"hp": o.hp, "streak": o.streak, "board": Rules.clean_board(o.snap.get("board", [])), "allin": false}])

## Раунд Стража: каждый живой игрок (и бот) — против одного и того же отряда Стража. Ва-банка нет.
func _start_monster_battles(alive: Array) -> void:
	var mi: Dictionary = Match.monster_info(h_round)
	_battles.clear()
	for id in alive:
		var p: Dictionary = H[id]
		p.snap.allin = false
		var b := Battle.new(p.snap.board, (mi.board as Array).duplicate(true),
			{"name": p.name, "ai": p.bot, "hand": p.snap.spells if p.bot else [], "allin": false, "augs": p.snap.get("augs", [])},
			{"name": mi.title, "ai": false, "hand": [], "monster": true}, _rng.next_seed(), h_round)
		var bt := {"b": b, "home": id, "away": 0, "ghost": true, "monster": true, "acks": {}, "t": 0.0, "done": false, "step": 0}
		_battles.append(bt)
		if not p.bot:
			_to_peer(int(id), "battle_begin", [{"tag": "home", "units": b.units(), "ghost": false, "monster": true,
				"hands": {"home": b.team_hand("home"), "away": b.team_hand("away")},
				"opp": {"id": 0, "name": mi.title, "hp": 0, "streak": 0, "board": mi.board, "allin": false}}])
		_reset_acks(bt)
		for k in bt.acks:
			bt.acks[k] = true

## Итог боя со Стражем: победа — без потерь (награду выбирает сам игрок у себя), иначе половина урона раунда.
## Серия побед при этом не меняется — как в одиночной игре.
func _apply_monster(bt: Dictionary, res: Dictionary, results: Dictionary) -> void:
	var me: Dictionary = H[bt.home]
	var mi: Dictionary = Match.monster_info(h_round)
	var o: String = res.outcome
	var outcome := "win" if o == "home" else ("lose" if o == "away" else "draw")
	var dmg := 0 if outcome == "win" else Match.monster_damage(h_round, res)
	me.hp = maxi(0, int(me.hp) - dmg)
	var notes: Array = []
	if outcome == "win":
		notes.append(L.f("%s повержен! Выберите награду.", mi.name))
		if me.bot:
			Match.awaken_legends(me.side)
			_bot_reward(me, true)
	else:
		notes.append(L.f("%s устоял: вы теряете %d ОЗ (половину урона раунда).", [mi.name, dmg]))
	if me.bot:
		me.side.hp = me.hp
	results[me.id] = {"outcome": outcome, "dmg_p": dmg, "dmg_e": 0, "notes": notes, "gold": 0, "card": "",
		"opp_name": mi.title, "opp_id": 0, "monster": true, "monster_name": mi.name}

## «Перекрёсток» боту (2.6.0): те же три подарка, что у людей.
func _bot_event(me: Dictionary) -> void:
	if _rm == null:
		_rm = Match.new(_rng.next_seed(), true)
	var offers: Array = _rm._gen_event_offers(me.side)
	if not offers.is_empty():
		_rm._apply_offer(me.side, offers[Ai.choose_reward(me.side, offers)])

## Награда боту: те же три оффера, что у игрока; бот выбирает как ИИ одиночной игры.
func _bot_reward(me: Dictionary, from_monster: bool, streak: int = 3) -> void:
	if _rm == null:
		_rm = Match.new(_rng.next_seed(), true)
	var offers: Array = _rm._gen_offers(me.side, from_monster, streak)
	if offers.is_empty():
		return
	_rm._apply_offer(me.side, offers[Ai.choose_reward(me.side, offers)])

func _humans_in(bt: Dictionary) -> Array:
	var out: Array = []
	if _watching(H[bt.home]): out.append(bt.home)
	if not bt.ghost and _watching(H[bt.away]): out.append(bt.away)
	return out

## Человек на связи и смотрит этот бой (не отвалился и не вернулся посреди боёв).
func _watching(p: Dictionary) -> bool:
	return not p.bot and not p.get("off", false) and not p.get("late", false)

func _reset_acks(bt: Dictionary) -> void:
	bt.acks = {}
	bt.t = Time.get_ticks_msec() / 1000.0
	for id in _humans_in(bt):
		bt.acks[id] = false

func _h_ack(from: int, _step: int) -> void:
	for bt in _battles:
		if bt.acks.has(from):
			bt.acks[from] = true

func _h_cast(from: int, key: String, target_uid: int) -> void:
	for bt in _battles:
		if bt.done:
			continue
		var tag := ""
		if bt.home == from: tag = "home"
		elif bt.away == from and not bt.ghost: tag = "away"
		if tag != "":
			var b: Battle = bt.b
			if (H[from].snap.spells as Array).has(key) and b.queue_spell(tag, key, target_uid):
				H[from].snap.spells.erase(key)

func _process(_dt: float) -> void:
	if _reconnecting:
		_reconnect_tick()
	if Net.is_host and Net.quick and not started:
		_quick_tick()
	if not Net.is_host or not started:
		return
	var now := Time.get_ticks_msec() / 1000.0
	for id in H.keys():
		if H[id].off and now - float(H[id].drop_t) > RECONNECT_HOLD:
			_to_bot(int(id))
	if _battles.is_empty():
		if _submit_deadline > 0.0 and now > _submit_deadline and not _forced:
			# время вышло: опоздавшие сами отправляют поле (клиент всё закроет и расставит)
			_forced = true
			_submit_deadline = now + FORCE_GRACE
			for id in H:
				var p: Dictionary = H[id]
				if p.alive and not p.bot and not p.submitted:
					_to_peer(int(id), "force_submit", [])
		elif _submit_deadline > 0.0 and now > _submit_deadline:
			# кто так и не ответил — играет прошлым полем
			for id in H:
				var p: Dictionary = H[id]
				if p.alive and not p.bot and not p.submitted:
					p.submitted = true
					if p.snap.is_empty():
						p.snap = {"board": Rules.clean_board([]), "spells": [], "allin": false, "level": 1}
			_check_all_submitted()
		return
	var all_done := true
	for bt in _battles:
		if bt.done:
			continue
		all_done = false
		var b: Battle = bt.b
		var humans := _humans_in(bt)
		if humans.is_empty():
			b.run_to_end()
			bt.done = true
			continue
		var ready := true
		for id in bt.acks:
			if not bt.acks[id]:
				ready = false
		if not ready and now - float(bt.t) < ACK_TIMEOUT:
			continue
		if b.over():
			bt.done = true
			continue
		var evs := b.step()
		var units := b.units()
		for id in humans:
			_to_peer(int(id), "battle_events", [evs, units])
		_reset_acks(bt)
		if b.over():
			# ждём, пока досмотрят последний ход
			bt.step = -1
	if all_done and not _resolving:
		_resolve_round()
	elif not _resolving:
		# последний ход досмотрен — бой закрыт
		for bt in _battles:
			if not bt.done and bt.b.over():
				var ok := true
				for id in bt.acks:
					if not bt.acks[id]: ok = false
				if ok or now - float(bt.t) > ACK_TIMEOUT:
					bt.done = true

func _resolve_round() -> void:
	_resolving = true
	var base := Rules.base_damage(h_round)
	var results := {}     # id → {outcome, dmg_p, dmg_e, notes, gold, card, opp_hp}
	for id in H:
		H[id].pre_streak = int(H[id].streak)
	for bt in _battles:
		var res: Dictionary = bt.b.result()
		if bt.get("monster", false):
			_apply_monster(bt, res, results)
			continue
		var home: Dictionary = H[bt.home]
		var away: Dictionary = H[bt.away]
		var ghost: bool = bt.ghost
		var o: String = res.outcome
		var h_all: bool = home.snap.allin
		var a_all: bool = away.snap.allin and not ghost
		var dmg_h := 0
		var dmg_a := 0
		if o == "home":
			dmg_a = Rules.round_damage(base, Rules.survivor_score(res.get("survivors_home", [])))
			if h_all: dmg_a *= 2
			if a_all: dmg_a = Data.r(float(dmg_a) * 1.5)
		elif o == "away":
			dmg_h = Rules.round_damage(base, Rules.survivor_score(res.get("survivors_away", [])))
			if a_all: dmg_h *= 2
			if h_all: dmg_h = Data.r(float(dmg_h) * 1.5)
		else:
			dmg_h = Rules.round_damage(base, 0); dmg_a = dmg_h
		_apply(home, away, "win" if o == "home" else ("lose" if o == "away" else "draw"), dmg_h, dmg_a, h_all, a_all, results, ghost)
		if not ghost:
			_apply(away, home, "win" if o == "away" else ("lose" if o == "home" else "draw"), dmg_a, dmg_h, a_all, h_all, results, false)
	# выбывшие и места
	var alive_after: Array = []
	for id in H:
		if H[id].alive and int(H[id].hp) <= 0:
			H[id].alive = false
	for id in H:
		if H[id].alive: alive_after.append(id)
	var dead_now: Array = []
	for id in H:
		if not H[id].alive and int(H[id].place) == 0:
			dead_now.append(id)
	dead_now.sort_custom(func(a, b): return int(H[a].hp) > int(H[b].hp))
	# места выбывших в этом раунде: после всех живых, лучшие ОЗ — выше
	var k := alive_after.size() + 1
	for id in dead_now:
		H[id].place = k
		k += 1
	var over := alive_after.size() <= 1
	if over and alive_after.size() == 1:
		H[alive_after[0]].place = 1
	_broadcast_lobby()
	for id in results:
		var r: Dictionary = results[id]
		var p: Dictionary = H[id]
		r.hp = p.hp
		r.streak = p.streak
		r.round = h_round
		r.alive = p.alive
		r.place = p.place
		r.standings = _public()
		r.opp_hp = int(H[r.opp_id].hp) if H.has(r.opp_id) else 0
		if not p.bot:
			p.results[h_round] = r   # отвалившийся получит пропущенные итоги при возврате
			p.results.erase(h_round - 40)
		_to_peer(int(id), "round_result", [r])
	_bot_reactions(results)
	for id in H:
		H[id].submitted = false
		H[id].late = false
		H[id].snap.allin = false
	_battles.clear()
	if over:
		for id in H:
			_to_peer(int(id), "game_over", [int(H[id].place), _public()])
		started = false
		_over = true
		Net.release_table()
	else:
		h_round += 1
		_plan_pairs(h_round)
		_start_shop_timer()
	_resolving = false

func _apply(me: Dictionary, them: Dictionary, outcome: String, dmg_me: int, dmg_them: int, my_all: bool, their_all: bool, results: Dictionary, _ghost: bool) -> void:
	var notes: Array = []
	if my_all:
		notes.append(L.t("Ва-банк сыграл: соперник теряет вдвое больше.") if outcome == "win" else (L.t("Ва-банк не сыграл: вы теряете в 1,5 раза больше.") if outcome == "lose" else L.t("Ва-банк: ничья, без последствий.")))
		me.allin_cd = h_round + 3
	if their_all:
		notes.append(L.f("%s шёл ва-банк: %s.", [them.name, L.t("он теряет в 1,5 раза больше") if outcome == "win" else (L.t("вы теряете вдвое больше") if outcome == "lose" else L.t("ничья"))]))
	var gold := 0
	var card := ""
	if outcome == "win" and int(them.get("pre_streak", 0)) >= 3:
		gold = int(them.pre_streak)
		card = Rules.roll_magic(_rng)
		notes.append(L.f("Награда за голову: +%d золота и карту «%s».", [gold, Data.MAGIC[card].n]))
		if me.bot:
			me.side.gold = int(me.side.gold) + gold
	me.hp = maxi(0, int(me.hp) - dmg_me)
	if outcome == "win":
		me.streak = int(me.streak) + 1 if int(me.streak) > 0 else 1
	elif outcome == "lose":
		me.streak = int(me.streak) - 1 if int(me.streak) < 0 else -1
	else:
		me.streak = 0
	if me.bot:
		me.side.hp = me.hp
		me.side.streak = me.streak
		if outcome == "win" and int(me.streak) in [3, 5]:
			_bot_reward(me, false, int(me.streak))
	results[me.id] = {"outcome": outcome, "dmg_p": dmg_me, "dmg_e": dmg_them, "notes": notes, "gold": gold, "card": card,
		"opp_name": them.name, "opp_id": them.id}

# =================== клиент: возврат в партию ===================
## Сохранённый токен: в памяти и в user:// — чтобы вернуться и после перезапуска игры.
func _resume_path() -> String:
	# автотесты (запуск с параметрами) не трогают файл игрока; у параллельных прогонов — свои файлы
	var args := OS.get_cmdline_user_args()
	return L.f("user://net_resume_test_%s.json", " ").join(args).md5_text().left(8) if not args.is_empty() else "user://net_resume.json"

func _save_resume() -> void:
	if Net.is_host or _token == "" or _target.is_empty():
		return
	var f := FileAccess.open(_resume_path(), FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"token": _token, "target": _target, "name": _nm(), "t": int(Time.get_unix_time_from_system())}))

func _clear_resume() -> void:
	if FileAccess.file_exists(_resume_path()):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_resume_path()))

## Свежий (< RESUME_FRESH с) токен из файла или {}.
func _load_resume() -> Dictionary:
	if not FileAccess.file_exists(_resume_path()):
		return {}
	var j = JSON.parse_string(FileAccess.get_file_as_string(_resume_path()))
	if not (j is Dictionary) or String(j.get("token", "")) == "" or not (j.get("target") is Dictionary):
		return {}
	if int(Time.get_unix_time_from_system()) - int(j.get("t", 0)) > RESUME_FRESH:
		return {}
	return j

## Кнопка «Вернуться в партию» (в том числе после перезапуска игры).
func _resume_from_file() -> void:
	var s := _load_resume()
	if s.is_empty():
		game.hud.toast(L.t("Партия, в которую можно вернуться, не найдена"), "bad")
		show_menu(menu_kind)
		return
	_token = String(s.token)
	_target = s.target
	if my_name == "":
		my_name = String(s.get("name", ""))
	Net.player_name = _nm()
	Net.stop_lan_browse()
	_begin_reconnect(0.0, L.t("Возвращаемся в партию…"))

## Связь потеряна посреди партии: показываем окно и сами входим снова тем же способом.
func _begin_reconnect(delay: float, title := "Связь потеряна — переподключаемся…") -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if not _reconnecting:
		_reconn_until = now + RECONNECT_HOLD
		_reconn_tries = 0
	_reconnecting = true
	view = "reconnect"
	waiting = false
	deadline_local = 0.0
	_reconn_next = now + delay
	if rb:
		rb.force_end()   # бой досчитает ведущий, итог придёт при возврате
	game.in_battle = false
	var v: VBoxContainer = game._vbox(12)
	v.add_child(game._ink(title, 30, "TitleLabel"))
	_reconn_lbl = game._ink(L.f("Ваше место за столом ждёт до %d минут: пока вас нет, за вас играет ваше прошлое поле.", int(RECONNECT_HOLD / 60)), 17)
	v.add_child(_reconn_lbl)
	v.add_child(game._button(L.t("Выйти в меню"), "net_leave"))
	game.hud.show_overlay(v)
	game._log_line("RECONNECT_BEGIN round=%d" % round_n)

func _reconn_text(t: String) -> void:
	if _reconn_lbl and is_instance_valid(_reconn_lbl):
		_reconn_lbl.text = t

func _reconnect_tick() -> void:
	if Net.is_active():
		return   # подключаемся или уже ждём ответа ведущего
	var now := Time.get_ticks_msec() / 1000.0
	if now > _reconn_until:
		_reconnecting = false
		game.hud.toast(L.t("Вернуться в партию не удалось: ведущий недоступен"), "bad")
		_clear_resume()
		_leave_to_menu()
		return
	if now < _reconn_next:
		return
	_reconn_tries += 1
	_reconn_next = now + RECONNECT_EVERY
	_reconn_text(L.t("Попытка %d… (осталось %d с)%s") % [_reconn_tries, int(_reconn_until - now),
		L.t("\nЕсли ведущий вышел из игры, вернуться не получится.") if _reconn_tries >= 3 else ""])
	Net.player_name = _nm()
	Net.rejoin(_target)

## Ведущий выдал место при входе в лобби.
func _c_welcome(key: int, token: String) -> void:
	_my_key = key
	_token = token

## Ведущий не пустил (место занял бот, партия кончилась, другая версия).
func _c_rejected(reason: String) -> void:
	_reconnecting = false
	_clear_resume()
	game.hud.toast(reason, "bad")
	if started or view == "reconnect":
		_leave_to_menu()
	else:
		Net.leave()
		show_menu(menu_kind)

func _c_host_left() -> void:
	_host_gone = true

## Возврат принят: восстановить партию и догнать её (пропущенные итоги, фаза, соперник, таймер).
func _c_resume(d: Dictionary) -> void:
	_my_key = int(d.key)
	players = d.players
	var live := started and game.m != null
	if not live:
		_begin_match(d.get("state", {}))   # перезапуск игры: своя партия — из копии у ведущего
		_seen = game.m.round_n - 1
	_reconnecting = false
	view = "play"
	_ensure_reactions()
	game.hud.show_overlay(null)
	var m: Match = game.m
	if rb:
		rb.force_end()
		rb = null
	game.in_battle = false
	if m.phase == "battle":
		m.phase = "wait"
	var res: Array = d.get("results", [])
	for i in res.size() - 1:
		_absorb_result(res[i])
	next_info = d.get("next", {})
	_c_timer(float(d.get("timer", 0.0)))
	# бои раунда идут без нас: после окна итогов — не магазин, а ожидание итога (см. next_round)
	_late_round = int(d.round) if bool(d.battle) else 0
	if not res.is_empty():
		var last: Dictionary = res.back()
		_advance_to(int(last.round))
		_c_round_result(last)
	else:
		if m.phase == "result" and m.round_n == int(d.round) - 1:
			pass   # итог прошлого раунда на экране — «Следующий раунд» продолжит как обычно
		elif m.phase != "result":
			_advance_to(int(d.round))
			if bool(d.submitted) or bool(d.battle):
				waiting = true
				m.phase = "wait"
				game.hud.set_hint(L.t("Идёт бой — ждём итог раунда…"))
			else:
				waiting = false
				m.phase = "shop"
				_take_next()
				_send_keep()
	# проверка до _sync_rivals (та берёт ОЗ из табло): своя партия сама пришла к тем же ОЗ и серии, что у ведущего
	var ok := int(m.p.hp) == int(d.hp) and int(m.p.streak) == int(d.streak) and (round_n == int(d.round) or round_n == int(d.round) - 1)
	_sync_rivals()
	game._sync_all(false)
	game._refresh_hud()
	_save_resume()
	game._log_line("%s live=%s round=%d host_round=%d phase=%s hp=%d/%d gold=%d units=%d missed=%d" % ["RECONNECT_OK" if ok else "RECONNECT_BAD",
		live, round_n, int(d.round), m.phase, int(m.p.hp), int(d.hp), int(m.p.gold), Rules.all_units(m.p).size(), res.size()])
	game.hud.toast(L.t("Вы снова за столом"), "good")

## Автотест: оборвать связь (как выдернутый кабель) и через 5 с войти снова.
## restart — заодно «забыть» партию, как после перезапуска игры: вход по токену из файла, состояние — от ведущего.
func test_drop(restart: bool) -> void:
	game._log_line("DROP round=%d phase=%s restart=%s" % [round_n, game.m.phase, restart])
	Net.leave()
	if restart:
		started = false
		players = []
		_my_key = 0
		_token = ""
		_target = {}
		_seen = 0
		game.m = Match.new(-1, true)
		game.m.new_game("normal")
		var s := _load_resume()
		_token = String(s.get("token", ""))
		_target = s.get("target", {})
		game._log_line("DROP_FILE token=%s target=%s" % [_token != "", JSON.stringify(_target)])
	_begin_reconnect(5.0)

# =================== реакции за столом ===================
## Короткие фразы, а не эмодзи: в шрифтах игры (Rubik, Philosopher) эмодзи нет, а системной подстановки
## нет в браузере и на телефоне.
const REACTIONS := ["GG", "Ха-ха!", "Ого!", "Браво!", "Огонь!", "Удачи!", "Эх…", "Ну держись!"]

func _ensure_reactions() -> void:
	if reactions == null or not is_instance_valid(reactions):
		reactions = NetReactions.new()
		reactions.setup(game.hud, REACTIONS, func(i): send_reaction(i), self)
		game.hud.root.add_child(reactions)
		game.hud.root.move_child(reactions, game.hud.table_box.get_index() + 1)   # под окнами, над столом
	reactions.set_enabled(bool(game.settings.get("reactions", true)))

## Своя реакция: ведущему, он разошлёт всем. Не чаще раза в REACT_GAP с.
func send_reaction(i: int) -> bool:
	var now := Time.get_ticks_msec() / 1000.0
	if i < 0 or i >= REACTIONS.size() or now - _react_t < REACT_GAP or not started:
		return false
	_react_t = now
	_to_host("react", [i])
	return true

func _h_react(from: int, i: int) -> void:
	if not H.has(from) or i < 0 or i >= REACTIONS.size():
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(H[from].react_t) < REACT_GAP - 0.1:
		game._log_line("REACT_SPAM %s" % H[from].name)
		return
	H[from].react_t = now
	game._log_line("REACT %s %s" % [H[from].name, REACTIONS[i]])
	_to_all("react", [from, i])

func _c_react(who: int, i: int) -> void:
	if i < 0 or i >= REACTIONS.size():
		return
	var nm := ""
	for p in players:
		if int(p.id) == who:
			nm = String(p.name)
	game._log_line("REACT_IN %s %s" % [nm, REACTIONS[i]])
	if not bool(game.settings.get("reactions", true)) or view != "play":
		return
	if reactions:
		reactions.bubble(who, L.t("Вы") if who == _my_id() else nm, String(REACTIONS[i]))

## Боты изредка реагируют на крупную победу или поражение.
func _bot_reactions(results: Dictionary) -> void:
	for id in results:
		var p: Dictionary = H[id]
		var r: Dictionary = results[id]
		if not p.bot:
			continue
		var big_win: bool = r.outcome == "win" and int(r.dmg_e) >= 8
		var big_loss: bool = r.outcome == "lose" and int(r.dmg_p) >= 8
		if not (big_win or big_loss) or randf() > 0.3:
			continue
		var pool: Array = [0, 1, 4, 7] if big_win else [2, 3, 6]
		var pick: int = pool[randi() % pool.size()]
		var who := int(id)
		get_tree().create_timer(randf_range(0.6, 2.2)).timeout.connect(func():
			if is_instance_valid(self) and started and H.has(who):
				_h_react(who, pick))
