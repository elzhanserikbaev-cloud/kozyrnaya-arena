extends Node3D
## Контроллер партии: связывает Match (правила) с 3D-столом и интерфейсом.
## Соло-игра против ИИ; сетевая игра подменяет источник соперника и боя (см. net_game.gd).

const SAVE_PATH := "user://save.json"

var table: Table3D
var hud: Hud
var m: Match
var cards := {}                 # "p:uid" / "e:uid" → Card3D
var net_game: Node = null       # NetGame, когда идёт сетевая игра
var speed := 2
var skip_battle := false
var sel_uid := -1
var drag: Dictionary = {}       # {card, from:{z,i}, start:Vector2, moved:bool}
var feed_state: Dictionary = {} # {recv, food:[uids]}
var hand_sel := -1              # выбранная карта магии (усиление в магазине / заклинание в бою)
var targeting := false
var in_battle := false
var sound_on := true
var _slot_map := {}             # slot боя → ключ карты
var _pending_toasts: Array = []
var _lp_id := 0
var _lp_pos := Vector2.ZERO
var _lp_fired := false
var fx: Fx
var _last_spell := ""

func _ready() -> void:
	table = Table3D.new()
	add_child(table)
	fx = Fx.new()
	table.add_child(fx)
	hud = Hud.new()
	add_child(hud)
	hud.act.connect(_on_act)
	table.hover_changed.connect(_on_hover)
	hud.overlay_changed.connect(_on_overlay_changed)
	hud.title_changed.connect(func(on: bool): table.set_view("menu" if on else ("battle" if in_battle else "play")))
	# Яндекс Игры: язык площадки, если игрок сам язык не выбирал
	Ya.lang_detected.connect(func(code: String):
		if String(settings.get("lang", "")) == "" and code != L.lang:
			_set_lang(code, false))
	hud.title_changed.connect(func(on: bool):
		if not on and _attract:
			_attract_stop = true
			skip_battle = true)
	Profile.unlocked.connect(_on_achievement)
	apply_theme()
	m = Match.new(-1, true)
	m.new_game("normal")
	_idle_m = m
	_sync_all(false)
	if DisplayServer.is_touchscreen_available() and not FileAccess.file_exists("user://settings.json"):
		settings.big_ui = true   # телефон/планшет: крупнее по умолчанию
	_load_settings()
	_apply_settings()
	_show_start()
	_dev_args()

## Автотест сети: процесс сам закупается (ИИ за игрока), жмёт «В бой!» и «Следующий раунд», пишет журнал.
func _nettest(role: String, ip: String, args: PackedStringArray) -> void:
	auto_fast = true
	for a in args:
		if a.begins_with("--log="): _auto_log = a.substr(6)
	var online := ip.begins_with("online")
	_on_act("net", "online" if online else "lan")
	net_game.my_name = L.t("Ведущий") if role == "host" else L.t("Клиент")
	var port := 8777    # --port=N: свой порт, чтобы параллельные прогоны тестов не мешали друг другу
	for a in args:
		if a.begins_with("--name="): net_game.my_name = a.substr(7)
		if a.begins_with("--port="): port = int(a.substr(7))
	net_game.lan_port = port
	if role == "quick":
		net_game._quick()
	elif role == "host":
		net_game._host()
		if not Net.is_active() and not online:
			_log_line(L.t("HOST_FAIL порт занят"))   # не висим до таймаута
			get_tree().quit(); return
		if online:
			await Net.connected
		if online:
			var f := FileAccess.open(_auto_log + ".code", FileAccess.WRITE)
			f.store_string(Net.room_code); f.close()
			print("nettest: room ", Net.room_code)
		print("nettest: host up, waiting for client")
		while net_game.players.size() < 2 or net_game.H.size() < 2:
			await get_tree().create_timer(0.5).timeout
		net_game._host_add_bot()
		await get_tree().create_timer(1.0).timeout
		net_game._host_start()
		print("nettest: started")
	elif online:
		var cf := ip.substr(7)
		while not FileAccess.file_exists(cf):
			await get_tree().create_timer(0.5).timeout
		net_game._join_online(FileAccess.get_file_as_string(cf).strip_edges())
	else:
		net_game._join_lan(ip, port)
	var rng := Rng.new(777 if role == "host" else 999)
	var last_round := -1
	var expect_opp := ""
	var nshot := ""
	var drop_r := 0     # 2.7.1: --nettest-drop=R — на раунде R (посреди боя) оборвать связь и через 5 с вернуться
	for a in args:
		if a.begins_with("--nshot="): nshot = a.substr(8)
		if a.begins_with("--nettest-drop="): drop_r = int(a.substr(15))
	var last_state := ""
	var menu_t := 0
	while true:
		await get_tree().create_timer(0.3).timeout
		var st := "%s r%d phase=%s ov=%s started=%s wait=%s view=%s" % [role, m.round_n, m.phase, hud.overlay.visible, net_game.started if net_game else null, net_game.waiting if net_game else null, net_game.view if net_game else null]
		if st != last_state:
			print(st); last_state = st
		if net_game == null or not is_instance_valid(net_game):
			break
		if net_game.view == "reconnect":
			continue
		menu_t = menu_t + 1 if net_game.view == "menu" else 0
		if menu_t > 200:   # 60 с в меню — подключиться не вышло, выходим, а не висим
			_log_line(L.t("NETTEST_FAIL: не подключились"))
			break
		if drop_r > 0 and net_game.started and ((m.round_n == drop_r and m.phase == "battle") or (m.round_n > drop_r and m.phase == "shop")):
			net_game.test_drop(args.has("--drop-restart"))
			drop_r = 0
			last_round = -1
			continue
		if args.has("--afk"):
			# проверка таймера: игрок ничего не нажимает — ни подарков, ни «В бой!», ни «Следующий раунд»
			if m.phase == "result" and last_round != m.round_n:
				last_round = m.round_n
				_log_line("AFK round=%d hp=%d" % [m.round_n, int(m.p.hp)])
			if nshot != "" and m.phase == "shop" and net_game.time_left() >= 0 and net_game.time_left() <= 8 and not FileAccess.file_exists(nshot):
				get_viewport().get_texture().get_image().save_png(nshot)
				_log_line("NSHOT " + nshot)
			if (hud.overlay.visible or net_game._game_done) and net_game.view == "play" and m.phase != "result" and not net_game.started:
				_log_line("GAME OVER " + JSON.stringify(net_game.players.map(func(p): return [p.name, p.hp, p.place])))
				break
			continue
		if m.phase == "shop" and net_game.started and not m.pending_reward.is_empty() and args.has("--ignore-event") and m.round_n >= 3:
			# проверка зависания: подарок не выбираем и в бой не идём — ведущий начнёт бой по таймауту
			if last_round != m.round_n:
				last_round = m.round_n
				_log_line("IGNORE_EVENT round=%d" % m.round_n)
		elif m.phase == "shop" and net_game.started and not m.pending_reward.is_empty():
			var ch := m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
			_log_line("EVENT round=%d %s" % [m.round_n, String(ch.get("offer", {}).get("title", ""))])
			hud.show_overlay(null)
			_sync_all(false)
		if m.phase == "shop" and net_game.started and not net_game.waiting and last_round != m.round_n:
			last_round = m.round_n
			Ai.take_turn(m.p, m.round_n, "normal", rng)
			_sync_all(false)
			expect_opp = String(net_game.upcoming().get("name", ""))
			_log_line("NEXT round=%d table=%s | %s" % [m.round_n, net_game.next_text(), JSON.stringify(net_game.table_rows().map(func(r): return [r.name, r.hp, r.next] + (["off"] if r.get("off", false) else [])))])
			if args.has("--react"):
				var first: bool = net_game.send_reaction(m.round_n % 8)
				var again: bool = net_game.send_reaction(1)    # сразу же — отсечёт сам клиент
				net_game._react_t = -10.0
				net_game.send_reaction(2)                      # в обход клиента — должен отсечь ведущий (REACT_SPAM)
				_log_line("REACT_SENT first=%s again=%s" % [first, again])
			if nshot != "" and m.round_n == 3:
				await get_tree().create_timer(1.5).timeout
				get_viewport().get_texture().get_image().save_png(nshot)
				_log_line("NSHOT " + nshot)
			net_game.ready_for_battle()
		elif m.phase == "result" and hud.overlay.visible and not m.pending_reward.is_empty():
			var ch := m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
			_log_line("REWARD round=%d %s legends=%s" % [m.round_n, String(ch.get("offer", {}).get("title", "")), JSON.stringify(Rules.all_units(m.p).filter(func(u): return Data.is_legend(u.id)).map(func(u): return [u.id, u.star]))])
			_sync_all(false)
			hud.show_overlay(null)
			net_game.next_round()
		elif m.phase == "result" and hud.overlay.visible:
			if not (m.extras and m.is_monster_round()):
				_log_line(("NEXT_OK %s" if expect_opp == net_game.opp_name() else L.t("NEXT_MISMATCH ждали %s, был %s")) % ([expect_opp] if expect_opp == net_game.opp_name() else [expect_opp, net_game.opp_name()]))
			_log_line("round=%d hp=%d streak=%d opp=%s opp_hp=%d players=%s" % [m.round_n, m.p.hp, m.p.streak, net_game.opp_name(), net_game.opp_hp(), JSON.stringify(net_game.players.map(func(p): return [p.name, p.hp]))])
			hud.show_overlay(null)
			net_game.next_round()
		if (hud.overlay.visible or net_game._game_done) and net_game.view == "play" and m.phase != "result" and not net_game.started:
			_log_line("GAME OVER " + JSON.stringify(net_game.players.map(func(p): return [p.name, p.hp, p.place])))
			break
	await get_tree().create_timer(1.0).timeout
	get_tree().quit()

func _log_line(t: String) -> void:
	print(t)
	if _auto_log != "":
		var f := FileAccess.open(_auto_log, FileAccess.READ_WRITE if FileAccess.file_exists(_auto_log) else FileAccess.WRITE)
		if f:
			f.seek_end(); f.store_line(t)

## Автотест обучения: проходит все шаги действиями игрока.
func _tuttest() -> void:
	_on_act("tutorial", null)
	await get_tree().create_timer(0.5).timeout
	var log := []
	log.append(tutorial.step)
	tutorial.advance()                       # приветствие → купить
	await get_tree().create_timer(0.3).timeout
	_on_act("buy", 0)
	await get_tree().create_timer(0.5).timeout
	log.append(tutorial.step)
	m.move("bench", 0, "board", 2)
	_sync_all(false)
	await get_tree().create_timer(0.5).timeout
	log.append(tutorial.step)
	tutorial.advance(); tutorial.advance()   # рука, стихии → бой
	log.append(tutorial.step)
	_fight()
	await get_tree().create_timer(0.8).timeout
	skip_battle = true
	await get_tree().create_timer(3.0).timeout
	hud.show_overlay(null)
	_next_round()
	await get_tree().create_timer(0.8).timeout
	log.append([tutorial.step if tutorial else "done", m.round_n, m.phase, tutorial._battle_round if tutorial else -9, in_battle])
	tutorial.advance()
	await get_tree().create_timer(0.3).timeout
	print("tutorial steps: ", log, " finished=", tutorial == null, " saved=", settings.tutorial_done)
	get_tree().quit()

## Автотест: раунд Стража (5-й), победа, окно награды, выбор легенды.
func _monstertest(args: PackedStringArray) -> void:
	hud.show_overlay(null)
	m = Match.new(777, true)
	m.new_game("normal")
	m.round_n = 5; m.p.level = 6; m.p.gold = 30
	m.p.board = [Rules.new_unit("reaper", 2), Rules.new_unit("blooddemon", 2), Rules.new_unit("tyrant", 2), Rules.new_unit("plaguelord", 2), Rules.new_unit("guildmaster", 2)]
	for k in cards: cards[k].queue_free()
	cards.clear()
	_sync_all(false)
	print("monster round: ", m.is_monster_round(), " ", Match.monster_info(5).title, " enemy cards: ", cards.keys().filter(func(k): return k.begins_with("e:")).size())
	var shot := ""
	for a in args:
		if a.begins_with("--mshot="): shot = a.substr(8)
	await get_tree().create_timer(1.5).timeout
	if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_pre.png"))
	_fight()
	await get_tree().create_timer(1.0).timeout
	skip_battle = true
	await get_tree().create_timer(3.0).timeout
	print("result: ", m.last_result.get("outcome"), " monster=", m.last_result.get("monster"), " pending=", m.pending_reward.map(func(o): return o.type))
	if shot != "": get_viewport().get_texture().get_image().save_png(shot)
	if not m.pending_reward.is_empty():
		var r := m.choose_reward(0)
		print("chose: ", r.get("ok"), " ", r.get("offer", {}).get("title", ""))
		hud.show_overlay(null)
		_next_round()
		await get_tree().create_timer(1.0).timeout
		print("round now ", m.round_n, " legends owned: ", Rules.all_units(m.p).filter(func(u): return Data.is_legend(u.id)).map(func(u): return u.id))
		if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_after.png"))
	get_tree().quit()

## Автотест Стража и легенды: раунд 10 (костяной дракон), на линии Ледяной дракон; ярость, приём легенды, пробуждение.
func _bosstest(args: PackedStringArray) -> void:
	hud.show_overlay(null)
	m = Match.new(4242, true)
	m.new_game("normal")
	m.round_n = 10; m.p.level = 6; m.p.gold = 30
	m.p.board = [Rules.new_unit("reaper", 2), Rules.new_unit("blooddemon", 2), Rules.new_unit("frostdragon", 1), Rules.new_unit("plaguelord", 2), Rules.new_unit("guildmaster", 2)]
	for k in cards: cards[k].queue_free()
	cards.clear()
	_sync_all(false)
	var shot := ""
	for a in args:
		if a.begins_with("--bshot="): shot = a.substr(8)
	var boss_card: Card3D = null
	for k in cards:
		if cards[k].rare == "boss": boss_card = cards[k]
	print("boss card: ", boss_card != null, " scale ", boss_card.base_scale if boss_card else 0.0, " legend rare: ", cards.values().filter(func(c): return c.rare == "legend").size())
	print("round chip: ", hud.lbl_round.text)
	await get_tree().create_timer(1.5).timeout
	if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_pre.png"))
	_ev_count.clear()
	_fight()
	var t0 := Time.get_ticks_msec()
	var shot_rage := false
	var shot_bar := false
	while in_battle or m.phase == "battle":
		await get_tree().process_frame
		if not shot_bar and hud.boss_box.visible and Time.get_ticks_msec() - t0 > 4000:
			shot_bar = true
			if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_bar.png"))
		if not shot_rage and int(_ev_count.get("enrage", 0)) > 0:
			shot_rage = true
			await get_tree().create_timer(0.5).timeout
			if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_rage.png"))
		if Time.get_ticks_msec() - t0 > 90000:
			print("TIMEOUT"); break
	await get_tree().create_timer(1.2).timeout
	print("events: ", _ev_count)
	print("result: ", m.last_result.get("outcome"), " awakened=", m.last_result.get("awakened"), " boss bar hidden=", not hud.boss_box.visible)
	print("legend star now: ", Rules.all_units(m.p).filter(func(u): return Data.is_legend(u.id)).map(func(u): return [u.id, u.star]))
	if shot != "": get_viewport().get_texture().get_image().save_png(shot)
	hud.show_overlay(null)
	_show_codex()
	await get_tree().create_timer(0.6).timeout
	if shot != "": get_viewport().get_texture().get_image().save_png(shot.replace(".png", "_codex.png"))
	get_tree().quit()

## Автотест: после боя (с «Пропустить») ни одна карта не лежит и не затемнена.
func _battletest() -> void:
	await get_tree().create_timer(1.5).timeout
	_on_act("speed", 4)
	_fight()
	await get_tree().create_timer(0.6).timeout
	skip_battle = true
	await get_tree().create_timer(4.0).timeout
	var bad := []
	for k in cards:
		var c: Card3D = cards[k]
		var standing := absf(c.pivot.rotation.x - (-PI / 2 + Card3D.TILT)) < 0.01
		if not standing or c._dim < 0.99 or c.scale.distance_to(Vector3.ONE) > 0.01:
			bad.append([k, snappedf(c.pivot.rotation.x, 0.01), c._dim])
	print("after battle: phase=", m.phase, " cards=", cards.size(), " not standing: ", bad, " overlay=", hud.overlay.visible)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--shot="):
			get_viewport().get_texture().get_image().save_png(arg.substr(7))
	get_tree().quit()

## Автотест 2.5.0: стихии в центре арены горят по союзам отряда игрока; скамья 7 мест.
func _elemtest() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(0.8).timeout
	m.p.level = 5
	m.p.board = [Rules.new_unit("vampire"), Rules.new_unit("leech"), Rules.new_unit("nun"), Rules.new_unit("spider"), Rules.new_unit("bogwitch")]
	var bench: Array = []
	for id in ["cutpurse", "sellsword", "cardsharp", "gravedigger", "crossbow", "duelist", "halberdier"]:
		bench.append(Rules.new_unit(id))
	m.p.bench = bench
	_sync_all(false)
	_refresh_hud()
	await get_tree().create_timer(1.5).timeout
	var g := {}
	for s in ["S", "H", "D", "C"]:
		g[s] = snappedf(table.element_glow(s), 0.01)
	var ok: bool = g["H"] > 0.6 and g["C"] > 0.6 and g["S"] == 0.0 and g["D"] == 0.0
	print("ELEMTEST glow=", g, " bench cards=", Rules.all_units(m.p).size() - Rules.board_count(m.p), " ", "OK" if ok else "FAIL")
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--shot="):
			get_viewport().get_texture().get_image().save_png(arg.substr(7))
	get_tree().quit()

## Автотест 2.5.1: облегчённая графика включается/выключается, кэш лиц карт не растёт бесконечно.
func _litetest() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(0.8).timeout
	var ok := true
	settings.lite = 1
	_apply_settings()
	ok = ok and is_lite() and not table.key_light.shadow_enabled and not table.env.fog_enabled
	# 2.7.0: в облегчённой графике нет рельефа, отражений, пыли и затемнения краёв
	ok = ok and not table.dust.visible and not table.vignette.visible and table.env.reflected_light_source == Environment.REFLECTION_SOURCE_DISABLED
	ok = ok and table._nmats.size() >= 3 and table._nmats.all(func(mt): return not mt.normal_enabled)
	ok = ok and get_viewport().msaa_3d == Viewport.MSAA_DISABLED and CardFaces._vp.size == Vector2i(CardFaces.TW / 2, CardFaces.TH / 2)
	# карты на столе перерисовываются в новом разрешении
	for k in cards:
		cards[k].queue_free()
	cards.clear()
	_sync_all(false)
	_refresh_hud()
	var t0 := Time.get_ticks_msec()
	while CardFaces._busy and Time.get_ticks_msec() - t0 < 10000:
		await get_tree().process_frame
	var baked_ms := Time.get_ticks_msec() - t0
	var c: Card3D = cards.values()[0]
	await get_tree().create_timer(0.5).timeout
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--lshot="):   # своё имя: общий --shot закрывает игру раньше времени
			get_viewport().get_texture().get_image().save_png(arg.substr(8))
	# кэш не растёт бесконечно
	for id in Data.HEROES:
		for st in [1, 2, 3]:
			CardFaces.face(id, st)
	var cs: int = CardFaces.cache_size()
	ok = ok and cs <= CardFaces.CACHE_MAX_LITE and baked_ms < 10000
	settings.lite = 0
	_apply_settings()
	ok = ok and not is_lite() and table.key_light.shadow_enabled and CardFaces._vp.size == Vector2i(CardFaces.TW, CardFaces.TH)
	ok = ok and table.dust.visible and table.vignette.visible and table._nmats.all(func(mt): return mt.normal_enabled)
	print("LITETEST cache=", cs, " faces baked in ", baked_ms, " ms, phone=", is_phone(), " ", "OK" if ok else "FAIL")
	get_tree().quit()

## Готовый расклад середины партии (раунд 7, полные линии) — для снимков и замера скорости.
func _promo_setup() -> void:
	hud.show_overlay(null)
	_new_game("normal")
	await get_tree().create_timer(0.8).timeout
	m.round_n = 7; m.p.level = 6; m.p.gold = 27; m.p.hp = 74; m.ai.hp = 61; m.ai.level = 6
	m.p.board = [Rules.new_unit("reaper", 2), Rules.new_unit("blooddemon", 2), Rules.new_unit("guildmaster", 1), Rules.new_unit("plaguelord", 2), Rules.new_unit("tyrant", 1)]
	m.p.bench = [Rules.new_unit("vampire", 1), Rules.new_unit("nun", 1), Rules.new_unit("duelist", 2), null, null, null, null]
	m.ai.board = [Rules.new_unit("leech", 2), Rules.new_unit("spider", 2), Rules.new_unit("bogwitch", 1), Rules.new_unit("halberdier", 2), Rules.new_unit("crossbow", 2)]
	for k in cards: cards[k].queue_free()
	cards.clear()
	_sync_all(false)
	_refresh_hud()
	await get_tree().create_timer(1.0).timeout
	while CardFaces._busy: await get_tree().process_frame
	await get_tree().create_timer(1.0).timeout

## Замер скорости (окно за экраном, без вертикальной синхронизации): закупка 5 с и бой до 8 с.
## Печатает PERF <фаза> fps=… p95=…мс draws=… objs=… vram=…МБ. --perftest
func _perftest() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	settings.tutorial_done = true
	if OS.get_cmdline_user_args().has("--perflite"):
		settings.lite = 1
		_apply_settings()
	await _promo_setup()
	await get_tree().create_timer(2.0).timeout   # прогрев: шейдеры и лица карт
	print("PERF size=", get_viewport().get_visible_rect().size, " win=", DisplayServer.window_get_size())
	await _perf_phase("shop", 5.0)
	_fight()
	await get_tree().create_timer(0.3).timeout
	await _perf_phase("battle", 8.0)
	print("PERF renderer=%s lite=%s" % [RenderingServer.get_current_rendering_method(), is_lite()])
	get_tree().quit()

func _perf_phase(name_: String, secs: float) -> void:
	var times: Array = []
	var draws := 0
	var objs := 0
	var t0 := Time.get_ticks_usec()
	var last := t0
	while Time.get_ticks_usec() - t0 < int(secs * 1e6):
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		times.append((now - last) / 1000.0)
		last = now
		draws = maxi(draws, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME))
		objs = maxi(objs, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME))
	times.remove_at(0)
	var avg := 0.0
	for t in times: avg += t
	avg /= maxf(1.0, times.size())
	times.sort()
	var p95: float = times[int(times.size() * 0.95)] if times.size() > 0 else 0.0
	var vram := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0
	var census := {}
	for n in get_tree().root.find_children("*", "VisualInstance3D", true, false):
		var vi := n as VisualInstance3D
		if vi.is_visible_in_tree():
			census[vi.get_class()] = int(census.get(vi.get_class(), 0)) + 1
	print("PERF census ", census, " nodes=", get_tree().get_node_count(), " proc=%.2fms" % (Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0))
	print("PERF %s fps=%.0f avg=%.2fms p95=%.2fms draws=%d objs=%d vram=%.0fMB" % [name_, 1000.0 / maxf(0.01, avg), avg, p95, draws, objs, vram])

## Снимки для страницы на GitHub: главное меню, закупка в середине игры, разгар боя. --promoshot=папка
func _promoshot(dir: String) -> void:
	var save := func(n: String) -> void:
		get_viewport().get_texture().get_image().save_png(dir + "/" + n + ".png")
		print("PROMO " + n)
	settings.tutorial_done = true
	await get_tree().create_timer(2.0).timeout
	while CardFaces._busy: await get_tree().process_frame
	save.call("menu")
	await _promo_setup()
	save.call("shop")
	if OS.get_cmdline_user_args().has("--foilshots"):
		m.p.board[0] = Rules.new_unit("reaper", 3)
		_sync_all(false)
		for i in 8:
			await get_tree().create_timer(0.5).timeout
			save.call("foil%d" % i)
	_fight()
	var t0 := Time.get_ticks_msec()
	while in_battle and Time.get_ticks_msec() - t0 < 5200:
		await get_tree().process_frame
	save.call("battle")
	await get_tree().create_timer(1.6).timeout
	save.call("battle2")
	get_tree().quit()

## Автотест 2.6.0 (окно, за экраном): чистый интерфейс, меню, заставка рук, встряска, итоги закрываются сами,
## «Перекрёсток» на 3-м раунде не даёт начать бой, пока не выбран подарок. --vdir=папка для снимков.
func _v26test(args: PackedStringArray) -> void:
	var dir := ""
	for a in args:
		if a.begins_with("--vdir="): dir = a.substr(7)
	var fails: Array = []
	var shot := func(n: String) -> void:
		if dir != "":
			get_viewport().get_texture().get_image().save_png(dir + "/" + n + ".png")
	var chk := func(cond: bool, what: String) -> void:
		print(("  ok   " if cond else "  FAIL ") + what)
		if not cond: fails.append(what)
	settings.auto_next = true
	settings.hints = {}
	hud.show_overlay(null)
	_new_game("normal")
	await get_tree().create_timer(1.0).timeout
	chk.call(int(m.p.level) == 2 and int(m.p.gold) == 8, L.t("быстрый старт: уровень 2, 8 золота"))
	chk.call(not hud.hand_chip.is_visible_in_tree() and not hud.trait_chips.is_visible_in_tree(), L.t("вверху нет повторов руки и стихий"))
	chk.call(not hud.btn_sound.is_visible_in_tree() and not hud.lbl_odds.is_visible_in_tree(), L.t("нет кнопки «Звук» и строки шансов"))
	chk.call(hud.econ_box.tooltip_text.contains(L.t("Шансы")), L.t("шансы — в подсказке уровня"))
	# закупка как у ИИ
	Ai.take_turn(m.p, m.round_n, "normal", m.rng)
	_sync_all(false)
	while CardFaces._busy: await get_tree().process_frame
	await get_tree().create_timer(0.6).timeout
	var brief := false
	for k in CardFaces._cache: if String(k).ends_with("b"): brief = true
	chk.call(brief, L.t("карты на столе — короткие лица (крупное название способности)"))
	shot.call("1_shop")
	# меню
	_on_act("pause", null)
	await get_tree().process_frame
	chk.call(_pause_open(), L.t("«Меню» открывает паузу"))
	shot.call("2_pause")
	var snd0: bool = sound_on
	var mus0: bool = Sfx.music_on
	for i in 3:
		_on_act("sound", null)
		await get_tree().process_frame
	chk.call(_pause_open() and sound_on == snd0, L.t("звук переключается по кругу, меню остаётся открытым"))
	if Sfx.music_on != mus0: _on_act("sound", null); _on_act("sound", null); _on_act("sound", null)
	_show_settings()
	await get_tree().process_frame
	var back_ok := false
	for c in hud.overlay_panel.get_children():
		for b in c.find_children("*", "Button", true, false):
			if (b as Button).text == L.t("Готово"):
				for con in (b as Button).pressed.get_connections(): pass
				back_ok = true
	chk.call(back_ok, L.t("настройки открываются из меню"))
	_on_act("close", null)
	await get_tree().process_frame
	chk.call(not hud.overlay.visible, L.t("«Продолжить» закрывает меню"))
	# бой 1: заставка рук, встряска, итог с отсчётом
	var max_shake := 0.0
	_fight()
	await get_tree().create_timer(0.5).timeout
	shot.call("3_banner")
	chk.call(hud.banner.text.contains("⚔"), L.f("перед боем — «рука ⚔ рука»: %s", hud.banner.text))
	var t0 := Time.get_ticks_msec()
	while in_battle and Time.get_ticks_msec() - t0 < 90000:
		max_shake = maxf(max_shake, table.shake_amount())
		await get_tree().process_frame
	print("  встряска стола в бою: %.3f" % max_shake)
	await get_tree().create_timer(0.3).timeout
	var nb_text := ""
	for c in hud.overlay_panel.get_children():
		for b in c.find_children("*", "Button", true, false):
			if (b as Button).text.begins_with(L.t("Следующий раунд")): nb_text = (b as Button).text
	chk.call(nb_text.contains("("), L.f("на кнопке итогов идёт отсчёт: %s", nb_text))
	shot.call("4_result")
	var hp_after: int = int(m.p.hp)
	chk.call(int(hud._hp_prev.me) == hp_after, L.t("ОЗ в верхней полосе обновлены"))
	await get_tree().create_timer(float(AUTO_NEXT) + 1.0).timeout
	chk.call(m.round_n == 2 and m.phase == "shop" and (not hud.overlay.visible or m.reward_source == "augment"), L.t("итоги закрылись сами, раунд 2"))
	# раунд 2 — выбор аугмента (2.8.0), быстрый бой; на 3-м — Перекрёсток
	chk.call(m.reward_source == "augment" and hud.overlay.visible, L.t("раунд 2: открыт выбор аугмента"))
	shot.call("4b_augment")
	if m.reward_source == "augment":
		m.choose_reward(0); hud.show_overlay(null); _sync_all(false)
	chk.call(not Rules.augs_of(m.p).is_empty(), L.f("аугмент взят: %s", str(Rules.augs_of(m.p))))
	skip_battle = true
	_fight()
	await get_tree().process_frame
	skip_battle = true
	t0 = Time.get_ticks_msec()
	while (in_battle or m.phase != "shop" or m.round_n != 3) and Time.get_ticks_msec() - t0 < 30000:
		if hud.overlay.visible and m.phase == "result" and not m.pending_reward.is_empty():
			m.choose_reward(0); hud.show_overlay(null); _next_round()
		await get_tree().process_frame
	await get_tree().create_timer(0.5).timeout
	chk.call(m.round_n == 3 and m.reward_source == "event" and hud.overlay.visible, L.t("раунд 3: открыт «Перекрёсток»"))
	shot.call("5_event")
	hud.show_overlay(null)
	_fight()
	await get_tree().process_frame
	chk.call(not in_battle and m.phase == "shop" and hud.overlay.visible, L.t("пока подарок не выбран, бой не начинается"))
	var has_menu := false
	for c in hud.overlay_panel.get_children():
		for bb in c.find_children("*", "Button", true, false):
			if (bb as Button).text == L.t("Меню"): has_menu = true
	chk.call(has_menu, L.t("в окне «Перекрёстка» есть «Меню»"))
	_on_act("pause", null)
	await get_tree().process_frame
	chk.call(_pause_open(), L.t("меню открывается поверх «Перекрёстка»"))
	_on_act("close", null)
	await get_tree().process_frame
	await get_tree().process_frame
	chk.call(hud.overlay.visible and not _pause_open() and not m.pending_reward.is_empty(), L.t("«Продолжить» возвращает к выбору подарка"))
	var pick: Button = null
	for c in hud.overlay_panel.get_children():
		for b in c.find_children("*", "Button", true, false):
			if pick == null and (b as Button).custom_minimum_size.x >= 200: pick = b
	chk.call(pick != null, L.t("есть карточки подарков"))
	if pick:
		var gold0 := int(m.p.gold)
		pick.pressed.emit()
		pick.pressed.emit()   # двойное нажатие не должно ничего сломать
		await get_tree().process_frame
		chk.call(m.pending_reward.is_empty() and not hud.overlay.visible and m.round_n == 3 and m.phase == "shop", L.f("подарок выбран, раунд 3 продолжается в магазине (золото %d → %d)", [gold0, int(m.p.gold)]))
	chk.call(int((settings.hints as Dictionary).get("battle", 0)) <= HINT_ROUNDS, L.f("длинная подсказка боя — не больше %d раз", HINT_ROUNDS))
	print("V26TEST ", "OK" if fails.is_empty() else "FAIL " + str(fails))
	get_tree().quit()

## Автотест 2.5.0: всё продано и золота нет — «В бой!» всё равно запускает бой (поражение), игра не застревает.
func _emptyfight() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(0.8).timeout
	m.p.board = [null, null, null, null, null]
	var bench: Array = []
	bench.resize(Data.BENCH_SIZE)
	m.p.bench = bench
	m.p.gold = 0
	_sync_all(false)
	_refresh_hud()
	await get_tree().process_frame
	_on_act("speed", 4)
	_fight()
	await get_tree().create_timer(0.5).timeout
	skip_battle = true
	await get_tree().create_timer(3.0).timeout
	print("EMPTYFIGHT phase=", m.phase, " outcome=", m.last_result.get("outcome", ""), " ", "OK" if m.phase in ["result", "over"] else "FAIL")
	get_tree().quit()

## Автотест: карты магазина не съезжают при быстром наведении; правая кнопка с движением вращает арену, щелчок — жертва.
## Регрессия: увеличенная карта не должна перекрывать окно наград (баг 2.4.0).
func _zoomtest() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(1.0).timeout
	if m.p.board[0] == null:
		m.p.board[0] = Rules.new_unit("sellsword"); _sync_all(false)
		await get_tree().process_frame
	var c: Card3D = cards["p:%d" % m.p.board[0].uid]
	var ok := true
	# 1) наведение → через 0.45 с карта увеличена
	table.hovered = c; _on_hover(c)
	await get_tree().create_timer(0.7).timeout
	print("zoom shown on hover: ", hud.zoom_box.visible); ok = ok and hud.zoom_box.visible
	print("zoom below overlay: ", hud.zoom_box.get_index() < hud.overlay.get_index()); ok = ok and hud.zoom_box.get_index() < hud.overlay.get_index()
	# 2) открылось окно (итог/награда) — увеличенная карта исчезла
	hud.show_overlay(_ink(L.t("Выберите награду"), 24), false)
	await get_tree().process_frame
	print("zoom hidden by overlay: ", not hud.zoom_box.visible); ok = ok and not hud.zoom_box.visible
	hud.show_overlay(null)
	# 3) окно открылось, пока ждали задержку наведения
	table.hovered = c; _on_hover(c)
	await get_tree().create_timer(0.2).timeout
	hud.show_overlay(_ink(L.t("Выберите награду"), 24), false)
	table.hovered = c
	await get_tree().create_timer(0.6).timeout
	print("zoom stays hidden after delayed timer: ", not hud.zoom_box.visible); ok = ok and not hud.zoom_box.visible
	hud.show_overlay(null)
	# 4) карта исчезла под увеличением — увеличение прячется
	table.hovered = c; _on_hover(c)
	await get_tree().create_timer(0.7).timeout
	c.visible = false
	await get_tree().process_frame
	await get_tree().process_frame
	print("zoom hidden when card gone: ", not hud.zoom_box.visible); ok = ok and not hud.zoom_box.visible
	c.visible = true
	print("ZOOMTEST ", "OK" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)

func _uitest() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(1.0).timeout
	var before: Array = hud.shop_buttons.map(func(b): return b.global_position)
	for k in 30:
		for b in hud.shop_buttons:
			b.mouse_entered.emit()
			await get_tree().process_frame
			b.mouse_exited.emit()
	await get_tree().create_timer(0.5).timeout
	var after: Array = hud.shop_buttons.map(func(b): return b.global_position)
	print("shop drift: ", before == after, " ", before[0], " -> ", after[0])
	var yaw0 := table.cam_yaw
	var p := Vector2(800, 420)
	var ev := InputEventMouseButton.new(); ev.button_index = MOUSE_BUTTON_RIGHT; ev.pressed = true; ev.position = p
	Input.parse_input_event(ev)
	await get_tree().process_frame
	for i in 10:
		var mm := InputEventMouseMotion.new(); mm.position = p + Vector2(i * 12, 0); mm.relative = Vector2(12, 0); mm.button_mask = MOUSE_BUTTON_MASK_RIGHT
		Input.parse_input_event(mm)
		await get_tree().process_frame
	var up := InputEventMouseButton.new(); up.button_index = MOUSE_BUTTON_RIGHT; up.pressed = false; up.position = p + Vector2(120, 0)
	Input.parse_input_event(up)
	await get_tree().create_timer(0.3).timeout
	print("rotate: yaw ", yaw0, " -> ", table.cam_yaw, " feed_mode=", not feed_state.is_empty())
	var w: AudioStreamWAV = Sfx._stream("stone")
	print("stone sound: ", w.get_length(), " s, ", w.data.size(), " bytes")
	var mp: AudioStreamPlayer = Sfx._music[Sfx._music_cur]
	if mp.stream == null:
		print("music: выключена в настройках — проверка музыки пропущена")
		get_tree().quit()
		return
	var p0 := mp.get_playback_position()
	await get_tree().create_timer(1.0).timeout
	print("music: ", Sfx._music_name, " playing=", mp.playing, " pos ", snappedf(p0, 0.01), " -> ", snappedf(mp.get_playback_position(), 0.01), " len ", snappedf(mp.stream.get_length(), 0.1), " vol ", snappedf(mp.volume_db, 0.1), " loop=", (mp.stream as AudioStreamOggVorbis).loop)
	Sfx.music("game")
	await get_tree().create_timer(2.0).timeout
	var g: AudioStreamPlayer = Sfx._music[Sfx._music_cur]
	print("music after switch: ", Sfx._music_name, " playing=", g.playing, " vol ", snappedf(g.volume_db, 0.1), " other playing=", (Sfx._music[1 - Sfx._music_cur] as AudioStreamPlayer).playing)
	w.save_to_wav(OS.get_user_data_dir() + "/stone.wav")
	get_tree().quit()

## Автотест перетаскивания: настоящие события мыши через Input.
func _dragtest() -> void:
	hud.show_overlay(null)
	await get_tree().create_timer(1.0).timeout
	m.p.gold = 20
	_on_act("buy", 0)
	_on_act("buy", 1)
	await get_tree().create_timer(1.0).timeout
	print("bench before: ", m.p.bench.map(func(u): return u.id if u else null), " board: ", m.p.board.map(func(u): return u.id if u else null))
	var u = null
	for x in m.p.bench:
		if x: u = x; break
	var c: Card3D = cards["p:%d" % u.uid]
	var from := table.screen_pos(c.global_position + Vector3(0, 0.6, 0))
	var to := table.screen_pos(Table3D.pos_board(2) + Vector3(0, 0.3, 0))
	print("from ", from, " to ", to, " pick at from: ", table.pick(from))
	var ev := InputEventMouseButton.new(); ev.button_index = MOUSE_BUTTON_LEFT; ev.pressed = true; ev.position = from; ev.global_position = from
	Input.parse_input_event(ev)
	await get_tree().process_frame
	for i in 12:
		var mm := InputEventMouseMotion.new(); mm.position = from.lerp(to, (i + 1) / 12.0); mm.global_position = mm.position; mm.button_mask = MOUSE_BUTTON_MASK_LEFT
		Input.parse_input_event(mm)
		await get_tree().process_frame
	print("drag state: ", drag.keys(), " moved=", drag.get("moved"))
	var up := InputEventMouseButton.new(); up.button_index = MOUSE_BUTTON_LEFT; up.pressed = false; up.position = to; up.global_position = to
	Input.parse_input_event(up)
	await get_tree().create_timer(0.5).timeout
	print("table point at to: ", table.pick(to).table_point, " nearest: ", table.nearest_slot(table.pick(to).table_point, ["board:", "bench:", "sell"]))
	print("bench after: ", m.p.bench.map(func(u): return u.id if u else null), " board: ", m.p.board.map(func(u): return u.id if u else null))
	get_tree().quit()

## Для проверки без участия человека: -- --demo / --demofight / --shot=путь.png / --menu
func _dev_args() -> void:
	var args := OS.get_cmdline_user_args()
	var shot := ""
	var demo := false
	var demofight := false
	var menu := false
	for a in args:
		if a.begins_with("--shot="): shot = a.substr(7)
		elif a == "--demo": demo = true
		elif a == "--demofight": demo = true; demofight = true
		elif a == "--menu": menu = true
		elif a == "--dragtest": _dragtest()
		elif a == "--uitest": _uitest()
		elif a == "--zoomtest": _zoomtest()
		elif a == "--elemtest": _elemtest()
		elif a == "--emptyfight": _emptyfight()
		elif a == "--litetest": _litetest()
		elif a == "--v26test": _v26test(args)
		elif a == "--v28test": _v28test(args)
		elif a.begins_with("--menushot="): _menushot(args, a.substr(11))
		elif a == "--attracttest": _attracttest()
		elif a == "--cyrcheck": _cyrcheck(args)
		elif a.begins_with("--coverart="): _coverart(a.substr(11))
		elif a.begins_with("--promoshot="): _promoshot(a.substr(12))
		elif a == "--perftest": _perftest()
		elif a == "--battletest": _battletest()
		elif a == "--continue": _on_act("continue", null)
		elif a == "--tutorial": _on_act("tutorial", null)
		elif a == "--tuttest": _tuttest()
		elif a == "--monstertest": _monstertest(args)
		elif a == "--bosstest": _bosstest(args)
		elif a == "--settings": _show_settings()
		elif a == "--nettest-host-online": _nettest("host", "online", args)
		elif a == "--nettest-quick": _nettest("quick", "online", args)
		elif a.begins_with("--nettest-join-online="): _nettest("join", "online:" + a.substr(22), args)
		elif a.begins_with("--nettest-host"): _nettest("host", "", args)
		elif a.begins_with("--nettest-join="): _nettest("join", a.substr(15), args)
	if demo:
		hud.show_overlay(null)
		m = Match.new(12345)
		m.new_game("normal")
		m.round_n = 6; m.p.level = 4; m.ai.level = 4; m.p.gold = 24
		m.p.board = [null, null, null, null, null]
		var ids := [["nighthunter", 2], ["blackknight", 1], ["werewolf", 1], ["crimsonwitch", 1], ["guildmaster", 1]]
		for i in ids.size():
			m.p.board[i] = Rules.new_unit(ids[i][0], ids[i][1])
		m.p.board[1].items = ["sword", "joker"]
		m.p.bench[0] = Rules.new_unit("cutpurse"); m.p.bench[1] = Rules.new_unit("vampire"); m.p.bench[3] = Rules.new_unit("sellsword", 2)
		m.p.hand = ["fireball", "bless", "feather"]
		var eids := ["sellsword", "shadowmaster", "deathlord", "necro", "plaguedoc"]
		for i in 5:
			m.ai.board[i] = Rules.new_unit(eids[i])
		_sync_all(false)
	if demo and args.has("--hover"):
		await get_tree().create_timer(1.5).timeout
		_on_hover(cards["p:%d" % m.p.board[0].uid])
	if demofight:
		await get_tree().create_timer(2.0).timeout
		_fight()
	if shot != "":
		await get_tree().create_timer(9.0 if demofight else 4.0).timeout
		var img := get_viewport().get_texture().get_image()
		img.save_png(shot)
		get_tree().quit()

# =================== отрисовка состояния ===================
func _side_units(side: Dictionary) -> Array:
	var out: Array = []
	for i in side.board.size():
		if side.board[i] != null:
			out.append({"u": side.board[i], "z": "board", "i": i})
	for i in side.bench.size():
		if side.bench[i] != null:
			out.append({"u": side.bench[i], "z": "bench", "i": i})
	return out

func _pos_for(z: String, i: int, enemy: bool) -> Vector3:
	if enemy:
		return Table3D.pos_enemy(i)
	return Table3D.pos_board(i) if z == "board" else Table3D.pos_bench(i)

## Кого показывать на линии соперника: обычно поле ИИ (или соперника в сети), в раунд Стража — отряд Стража.
func _enemy_board() -> Array:
	if m.extras and m.is_monster_round() and m.phase in ["shop", "wait", "battle", "result"]:
		return Match.monster_info(m.round_n).board
	return m.ai.board

func _enemy_name() -> String:
	if m.puzzle:
		return String(m.ai.name)
	if m.extras and m.is_monster_round():
		return String(Match.monster_info(m.round_n).title)
	return L.t("Соперник") if net_game == null else net_game.opp_name()

func _sync_cards(animate := true, spawn_from := Vector3.INF) -> void:
	var want := {}
	for e in _side_units(m.p):
		want["p:%d" % e.u.uid] = {"u": e.u, "pos": _pos_for(e.z, e.i, false), "side": "p"}
	var eb := _enemy_board()
	for i in eb.size():
		var u = eb[i]
		if u != null:
			want["e:%d" % u.uid] = {"u": u, "pos": Table3D.pos_enemy(i), "side": "e"}
	for k in cards.keys():
		if not want.has(k):
			var c: Card3D = cards[k]
			cards.erase(k)
			var tw := c.create_tween()
			tw.tween_property(c, "scale", Vector3.ONE * 0.01, 0.2)
			tw.tween_callback(c.queue_free)
	for k in want:
		var w: Dictionary = want[k]
		var u: Dictionary = w.u
		var tex := CardFaces.face(u.id, int(u.star), u.get("items", []), u.get("fed"), false, true)
		var c: Card3D = cards.get(k)
		if c == null:
			c = Card3D.new()
			table.add_child(c)
			c.setup("hero", u.id, tex, int(u.uid), w.side)
			c.set_rare(_rare_of(u))
			cards[k] = c
			if animate and spawn_from != Vector3.INF and w.side == "p":
				c.position = spawn_from
				c.arc_to(w.pos, 0.5, 1.6)
			else:
				c.position = w.pos
				if animate:
					c.scale = Vector3.ONE * 0.2
					c.create_tween().tween_property(c, "scale", Vector3.ONE * c.base_scale, 0.25).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
					if c.rare == "boss":
						Sfx.play("roar")
		else:
			c.set_face(tex)
			if c != drag.get("card"):
				if animate:
					c.move_to(w.pos, 0.3)
				else:
					c.position = w.pos
		c.set_meta("u", u)
		c.home_pos = w.pos
		var st := Rules.stats(u)
		var hd: Dictionary = Data.HEROES[u.id]
		c.set_stats(int(st.atk), int(st.hp), Rules.rank_label(int(hd.r)) + Data.SUITS[hd.s].sym, Data.SUITS[hd.s].color.lightened(0.55), int(u.star), String(hd.n))

## Пробуждение легенд: золотой столб над картой, звук, надпись.
func _show_awakened(list: Array) -> void:
	for a in list:
		var c: Card3D = cards.get("p:%d" % int(a.uid))
		if c == null:
			continue
		fx.awaken(c.global_position)
		c.pop(1.2)
		c.float_text(L.f("Пробуждение %s", "★".repeat(int(a.star))), Color("ffd66a"), true)
		Sfx.play("awaken")
		hud.toast(L.f("Легенда пробудилась: %s %s", [String(a.name), "★".repeat(int(a.star))]), "good")

func _rare_of(u: Dictionary) -> String:
	if Data.is_legend(String(u.id)):
		return "legend"
	if bool(u.get("boss", false)):
		return "boss"
	return ""

func _sync_all(animate := true, spawn_from := Vector3.INF) -> void:
	_sync_cards(animate, spawn_from)
	_refresh_hud()

func _refresh_hud() -> void:
	var p: Dictionary = m.p
	var foe_name: String = _enemy_name()
	var foe_hp: int = int(m.ai.hp) if net_game == null else net_game.opp_hp()
	if m.extras and m.is_monster_round() and net_game != null:
		foe_hp = 0
	hud.set_hp(int(p.hp), foe_hp, foe_name)
	if net_game != null and net_game.view == "play" and not net_game.players.is_empty():
		hud.set_table(net_game.table_rows(), net_game.next_text())
	else:
		hud.set_table([], "")
	hud.lbl_round.text = L.f("Раунд %d", m.round_n)
	if m.extras:
		var left: int = Data.MONSTER_EVERY - m.round_n % Data.MONSTER_EVERY
		if m.round_n % Data.MONSTER_EVERY == 0:
			hud.lbl_round.text += L.t(" · Страж!")
			hud.lbl_round.get_parent().tooltip_text = L.f("%s. Победа — награда на выбор, в том числе легенда.", Match.monster_info(m.round_n).title)
		else:
			if left <= 2:
				hud.lbl_round.text += L.f(" · Страж через %d", left)
			hud.lbl_round.get_parent().tooltip_text = L.f("Следующий Страж арены — раунд %d: %s.", [m.round_n + left, Match.monster_info(m.round_n + left).name])
	var board := Rules.board_units(p)
	var info := Rules.team_info(board, Rules.augs_of(p))
	hud.set_hand_info(info.hand, Rules.unique_units(board), info.tl)
	hud.set_class_info(info.cl, Rules.augs_of(p))
	table.set_elements(info.tl.lv)
	var need: int = Data.XPNEED[p.level] if int(p.level) < 8 else 0
	var inc_text := ""
	if not m.income.is_empty():
		inc_text = L.f("+%d проц.", int(m.income.interest)) if int(m.income.interest) > 0 else ""
	hud.set_econ(int(p.gold), inc_text, int(p.level), int(p.xp), need, Rules.cap_of(int(p.level)))
	hud.set_shop(m.shop, int(p.gold))
	hud.set_magic_shop(m.magic_shop, int(p.gold), m.round_n)
	hud.set_hand(p.hand, m.round_n, hand_sel, in_battle)
	var shop_phase := m.phase == "shop" and not in_battle
	var shop_on := shop_phase and not m.puzzle   # в головоломке магазина нет
	hud.set_buttons({
		"reroll": {"on": shop_on and (m.free_roll > 0 or int(p.gold) >= 2)},
		"xp": {"on": shop_on and int(p.gold) >= 4 and int(p.level) < 8},
		"lock": {"on": shop_on, "text": L.t("Витрина сохранена") if m.locked else L.t("Сохранить витрину")},
		"sell": {"on": shop_phase and sel_uid >= 0},
		"allin": {"on": shop_on and (m.can_allin() or bool(p.allin)), "text": L.t("Ва-банк!") if p.allin else L.t("Ва-банк")},
		"fight": {"on": shop_phase},
	})
	hud.set_price("reroll", "0" if m.free_roll > 0 else "2")
	var chips := []
	if p.allin: chips.append(L.t("Ва-банк!"))
	var bt := m.bounty_text()
	if bt != "": chips.append(bt)
	if int(p.streak) >= 2: chips.append(L.f("Побед подряд: %d", p.streak))
	elif int(p.streak) <= -2: chips.append(L.f("Поражений подряд: %d", -int(p.streak)))
	hud.set_chips(chips)
	hud.set_hint(_step_hint())
	_update_slots()
	_update_hand_view(board, info.hand)

## Какие герои составляют покерную комбинацию (uid). Копии одного героя считаются одной картой.
func _hand_members(units: Array, hand_key: String) -> Array:
	var uniq := Rules.unique_units(units)
	var out: Array = []
	if hand_key == "high" or uniq.is_empty():
		return out
	if hand_key in ["straight", "flush", "sflush", "royal"]:
		for u in uniq:
			out.append(int(u.uid))
		return out
	var cnt := {}
	for u in uniq:
		var r := int(Data.HEROES[u.id].r)
		cnt[r] = int(cnt.get(r, 0)) + 1
	for u in uniq:
		var joker: bool = (u.get("items", []) as Array).has("joker")
		if int(cnt[int(Data.HEROES[u.id].r)]) >= 2 or joker:
			out.append(int(u.uid))
	return out

## Подсветка карт комбинации, таблички рук у разделительной полосы, подсказки «→ рука» в магазине.
func _update_hand_view(board: Array, my_hand: String) -> void:
	var mine := _hand_members(board, my_hand)
	var eunits: Array = _enemy_board().filter(func(u): return u != null)
	var ehand: String = Rules.team_info(eunits).hand if not eunits.is_empty() else "high"
	var theirs := _hand_members(eunits, ehand)
	for k in cards:
		var c: Card3D = cards[k]
		var on_board := _is_on_board(k)
		c.set_in_hand(on_board and ((c.side == "p" and mine.has(c.uid)) or (c.side == "e" and theirs.has(c.uid))))
	var who: String = L.t("Страж арены") if _enemy_name().begins_with(L.t("Страж")) else _enemy_name()
	var eb: String = Data.hand_text(ehand)
	var mb: String = Data.hand_text(my_hand)
	table.set_hands(who, Data.HANDS[ehand].n if not eunits.is_empty() else "—", "" if eb == L.t("без бонуса") else eb,
		Data.HANDS[my_hand].n, "" if mb == L.t("без бонуса") else mb)
	# магазин: какая рука получится, если купить и поставить этого героя
	var badges: Array = []
	var cap := Rules.cap_of(int(m.p.level))
	var cur := Data.HAND_ORDER.find(my_hand)
	for id in m.shop:
		var txt := ""
		if id != null and board.size() < cap and not board.any(func(u): return u.id == id):
			var test := board.duplicate()
			test.append({"uid": -1, "id": id, "star": 1, "items": [], "fed": null})
			var h: String = Rules.eval_units(test)
			if Data.HAND_ORDER.find(h) > cur:
				txt = "→ " + String(Data.HANDS[h].n)
		badges.append(txt)
	hud.set_shop_badges(badges)

func _step_hint() -> String:
	if in_battle:
		if targeting: return L.t("Выберите цель для заклинания.")
		return _hint_once("battle", L.t("Бой идёт сам. Можно разыграть до 2 заклинаний из руки магии."))
	if not feed_state.is_empty():
		return L.t("Жертвоприношение: выберите карту, которую скормить. Esc или правый клик — отмена.")
	if hand_sel >= 0:
		return L.t("Выберите героя, которому отдать усиление.")
	var p: Dictionary = m.p
	if m.extras and m.is_monster_round() and m.phase == "shop":
		return L.f("%s! Победите — выберете награду, в том числе легендарного героя. Поражение отнимет вдвое меньше ОЗ.", Match.monster_info(m.round_n).title)
	if Rules.all_units(p).is_empty():
		if int(p.gold) <= 0:
			return L.t("Героев и золота нет — нажмите «В бой!». Раунд будет проигран, но придёт доход и можно будет купить героев.")
		return L.t("Купите героя в магазине внизу: клик по карте.")
	if Rules.board_count(p) == 0:
		return L.t("Перетащите героя со скамьи на линию боя.")
	if m.can_allin():
		var t := _hint_once("allin", L.t("Вы отстаёте: доступен «Ва-банк». Победа — соперник теряет вдвое больше, поражение — вы в 1,5 раза больше."))
		if t != "": return t
	for e in _side_units(p):
		if int(e.u.star) >= 2 and not m.feed_targets(int(e.u.uid)).is_empty():
			var t := _hint_once("feed", L.t("Можно принести жертву: правый клик по герою, затем карта ★★ той же стихии — герой получит 15% её силы."))
			if t != "": return t
			break
	if Rules.board_count(p) < Rules.cap_of(int(p.level)) and _side_units(p).size() > Rules.board_count(p):
		return L.t("На поле есть место: поставьте ещё героя со скамьи.")
	return ""

## Длинная подсказка показывается только в первых HINT_ROUNDS раундах, где она нужна (за всё время, хранится в настройках).
const HINT_ROUNDS := 2
var _hint_rounds := {}

func _hint_once(key: String, text: String) -> String:
	var rk := "%s@%d@%d" % [key, m.round_n, m.get_instance_id()]
	if _hint_rounds.has(rk):
		return text
	var h: Dictionary = settings.hints if settings.get("hints") is Dictionary else {}
	var seen: int = int(h.get(key, 0))
	if seen >= HINT_ROUNDS:
		return ""
	_hint_rounds[rk] = true
	h[key] = seen + 1
	settings.hints = h
	_save_settings()
	return text

func _update_slots() -> void:
	var cap := Rules.cap_of(int(m.p.level))
	for i in 5:
		var on: bool = i < cap or m.p.board[i] != null
		table.highlight_slot("board:%d" % i, 1.0 if on else 0.25)
		table.highlight_slot("eboard:%d" % i, 1.0)
	for i in Data.BENCH_SIZE:
		table.highlight_slot("bench:%d" % i, 1.0)
	table.highlight_slot("sell", 1.0 if not in_battle else 0.3)

# =================== действия интерфейса ===================
func _res(r: Dictionary) -> bool:
	if not r.get("ok", false):
		var reason: String = r.get("reason", "")
		if reason != "":
			hud.toast(reason, "bad")
		return false
	return true

func _on_act(name: String, arg: Variant) -> void:
	if _attract and name in ATTRACT_BREAK:
		await _attract_halt()
	match name:
		"buy":
			if m.phase != "shop" or in_battle: return
			var id = m.shop[arg]
			if _res(m.buy(arg)):
				Sfx.play("buy")
				var from := table.camera.project_position(hud.shop_buttons[arg].get_global_rect().get_center(), 6.0)
				_sync_all(true, from)
				if id != null:
					hud.show_info(CardFaces.face(id, 1), Data.HEROES[id].n, Data.ab_desc(id, 1))
		"buy_magic":
			if m.phase != "shop" or in_battle: return
			if _res(m.buy_magic(arg)):
				Sfx.play("buy")
				_refresh_hud()
		"reroll":
			if _res(m.reroll()):
				Sfx.play("reroll")
				_refresh_hud()
		"xp":
			var lv := int(m.p.level)
			if _res(m.buy_xp()):
				Sfx.play("level" if int(m.p.level) > lv else "buy")
				if int(m.p.level) > lv:
					hud.toast(L.f("Уровень %d: на поле до %d карт", [m.p.level, Rules.cap_of(int(m.p.level))]), "good")
				_refresh_hud()
		"lock":
			m.toggle_lock()
			hud.toast(L.t("Витрина сохранена: в следующем раунде магазин не обновится") if m.locked else L.t("Витрина обновится в следующем раунде"), "good" if m.locked else "")
			_refresh_hud()
		"sell":
			if sel_uid >= 0:
				var loc = Rules.loc_of_uid(m.p, sel_uid)
				if not loc.is_empty() and _res(m.sell(loc.zone, loc.i)):
					Sfx.play("sell")
					sel_uid = -1
					_sync_all()
		"allin":
			var was: bool = m.p.allin
			if _res(m.toggle_allin()):
				if not was and m.p.allin:
					hud.toast(L.t("Ва-банк! Победа: соперник теряет вдвое больше ОЗ. Поражение: вы теряете в 1,5 раза больше."), "good")
				_refresh_hud()
			elif not was:
				hud.toast(m.allin_reason(), "bad")
		"fight":
			if net_game:
				net_game.ready_for_battle()
			else:
				_fight()
		"speed":
			speed = arg
			fx.time_scale = speed / 2.0
			hud.set_battle_mode(true, speed)
		"skip":
			skip_battle = true
		"hand":
			_on_hand(arg)
		"hover_buy":
			var id = m.shop[arg]
			if id != null:
				hud.show_info(CardFaces.face(id, 1), L.f("%s · %s%s", [Data.HEROES[id].n, Rules.rank_label(int(Data.HEROES[id].r)), Data.SUITS[Data.HEROES[id].s].sym]), _hero_text(id, 1, null))
		"hover_buy_magic":
			var k = m.magic_shop[arg]
			if k != null:
				hud.show_info(CardFaces.magic_face(k, m.round_n), Data.MAGIC[k].n, Data.magic_desc(k, m.round_n))
		"hover_hand":
			if arg < m.p.hand.size():
				var k: String = m.p.hand[arg]
				hud.show_info(CardFaces.magic_face(k, m.round_n), Data.MAGIC[k].n, Data.magic_desc(k, m.round_n))
		"sound":
			# по кругу: звук и музыка → без музыки → без звука
			if sound_on and Sfx.music_on:
				Sfx.set_music_enabled(false)
				hud.btn_sound.text = L.t("Без музыки")
			elif sound_on:
				sound_on = false
				Sfx.enabled = false
				Sfx.set_music_enabled(false)
				hud.btn_sound.text = L.t("Без звука")
			else:
				sound_on = true
				Sfx.enabled = true
				Sfx.set_music_enabled(true)
				hud.btn_sound.text = L.t("Звук")
			_save_settings()
			if _pause_open():
				_show_pause()
		"rules":
			_show_rules()
		"codex":
			_show_codex()
		"profile":
			_show_profile()
		"set_theme":
			if Profile.set_theme(String(arg)):
				apply_theme()
			_show_profile()
		"last_stats":
			_show_stats(Profile.data.get("last", {}), "profile")
		"friends":
			_show_friends()
		"play_menu":
			_show_play_menu()
		"puzzles":
			_show_puzzles()
		"puzzle":
			hud.show_overlay(null)
			_start_puzzle(int(arg))
		"puzzle_retry":
			hud.show_overlay(null)
			_start_puzzle(_puzzle_i)
		"puzzle_next":
			hud.show_overlay(null)
			_start_puzzle(_puzzle_i + 1)
		"side":
			hud.toggle_side()
		"tutorial":
			hud.show_overlay(null)
			_start_tutorial()
		"credits":
			_show_credits()
		"settings":
			_show_settings()
		"set_lang":
			settings.lang = String(arg)
			_save_settings()
			_set_lang(String(arg))
		"set_speed":
			settings.speed = arg
			_save_settings(); _apply_settings(); _show_settings()
		"toggle_fs":
			settings.fullscreen = not settings.fullscreen
			_save_settings(); _apply_settings(); _show_settings()
		"toggle_big":
			settings.big_ui = not settings.big_ui
			_save_settings(); _apply_settings(); _show_settings()
		"toggle_lite":
			settings.lite = 0 if is_lite() else 1
			_save_settings(); _apply_settings(); _show_settings()
		"toggle_auto":
			settings.auto_next = not bool(settings.auto_next)
			_save_settings(); _show_settings()
		"menu":
			_show_start()
		"pause":
			_show_pause()
		"start":
			hud.show_overlay(null)
			_new_game(arg)
		"continue":
			hud.show_overlay(null)
			_load_game()
		"close":
			hud.show_overlay(null)
			_show_event()   # из меню во время «Перекрёстка» — обратно к выбору подарка
		"next":
			hud.show_overlay(null)
			_next_round()
		"net":
			if net_game == null:
				net_game = preload("res://scripts/net/net_game.gd").new()
				add_child(net_game)
				net_game.setup(self)
			net_game.show_menu(arg)
		_:
			if net_game and net_game.has_method("on_act"):
				net_game.on_act(name, arg)

func _hero_text(id: String, star: int, fed) -> String:
	var d: Dictionary = Data.HEROES[id]
	var su: Dictionary = Data.SUITS[d.s]
	var st := Rules.stats({"id": id, "star": star, "fed": fed})
	var cls: String = Data.class_of(id)
	var t := L.t("%s · стихия «%s»%s · стоимость %d\nАТК %d · ОЗ %d · мана %d\n%s: %s") % [
		"★".repeat(star), su.name, (L.f(" · класс «%s»", Data.CLASSES[cls].one)) if cls != "" else "", d.c, st.atk, st.hp, d.mm, d.ab.n, Data.ab_desc(id, star, fed)]
	if fed != null and int(fed.get("n", 0)) > 0:
		t += L.f("\nСъедено карт: %d из %d (+%d АТК, +%d ОЗ).", [fed.n, Data.FEED_MAX, fed.atk, fed.hp])
	return t

var _hover_id := 0

func _on_hover(c: Card3D) -> void:
	_hover_id += 1
	hud.hide_zoom()
	if c == null or not c.has_meta("u") or not drag.is_empty():
		return
	var u: Dictionary = c.get_meta("u")
	var my := _hover_id
	get_tree().create_timer(0.45).timeout.connect(func():
		if my == _hover_id and drag.is_empty() and is_instance_valid(c) and table.hovered == c and not hud.overlay.visible 				and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
			hud.show_zoom_hero(u, table.screen_pos(c.global_position)))
	var d: Dictionary = Data.HEROES[u.id]
	hud.show_info(CardFaces.face(u.id, int(u.star), u.get("items", []), u.get("fed")),
		L.f("%s %s · %s%s", [d.n, "★".repeat(int(u.star)), Rules.rank_label(int(d.r)), Data.SUITS[d.s].sym]), _hero_text(u.id, int(u.star), u.get("fed")))

## Окно открылось/закрылось: увеличенная карта не должна висеть поверх наград,
## а наведение начинается заново (иначе та же карта под курсором не покажется).
func _on_overlay_changed(_shown: bool) -> void:
	_hover_id += 1
	hud.hide_zoom()
	table.hovered = null

## Увеличенная карта прячется, если карта под ней исчезла (продана, слита, погибла).
func _process(_dt: float) -> void:
	if net_game != null and net_game.view == "play":
		var tl: int = net_game.time_left() if m.phase in ["shop", "wait", "result"] else -1
		hud.set_timer(tl, net_game.waiting)
		if tl >= 0 and tl <= 5 and tl != net_game._last_tick and not net_game.waiting:
			net_game._last_tick = tl
			Sfx.play("stone_soft")   # последние секунды — тихий стук
	elif hud.timer_box.visible:
		hud.set_timer(-1)
	if hud.zoom_box and hud.zoom_box.visible:
		var c := table.hovered
		if c == null or not is_instance_valid(c) or not c.is_visible_in_tree() or not c.has_meta("u") or hud.overlay.visible:
			_hover_id += 1
			hud.hide_zoom()

# =================== рука магии ===================
func _on_hand(i: int) -> void:
	if i >= m.p.hand.size():
		return
	var k: String = m.p.hand[i]
	var spell: bool = Data.MAGIC[k].k == "spell"
	if in_battle:
		if not spell:
			hud.toast(L.t("Усиления выдаются героям между боями"), "bad"); return
		if Data.MAGIC[k].t == null:
			_cast(i, -1)
		else:
			hand_sel = i; targeting = true
			_refresh_hud()
	else:
		if spell:
			hud.toast(L.t("Заклинания разыгрываются в бою"), "bad"); return
		hand_sel = -1 if hand_sel == i else i
		_refresh_hud()

func _cast(i: int, target_uid: int) -> void:
	var r: Dictionary
	if net_game:
		r = net_game.play_spell(i, target_uid)
	else:
		r = m.play_spell(i, target_uid)
	if _res(r):
		Sfx.play("cast")
		hud.toast(L.f("«%s» сработает в начале следующего хода", Data.MAGIC[r.key].n), "good")
	hand_sel = -1; targeting = false
	_refresh_hud()

# =================== мышь на столе ===================
func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventKey and ev.pressed and ev.keycode == KEY_ESCAPE:
		if not feed_state.is_empty(): _end_feed()
		elif hand_sel >= 0: hand_sel = -1; targeting = false; _refresh_hud()
		return
	# телефон: долгое нажатие = правый клик (жертвоприношение)
	if ev is InputEventScreenTouch:
		var st := ev as InputEventScreenTouch
		if st.pressed:
			_lp_pos = st.position
			_lp_id += 1
			var my_id := _lp_id
			get_tree().create_timer(0.55).timeout.connect(func():
				if my_id == _lp_id and (drag.is_empty() or not drag.moved):
					if not drag.is_empty():
						var c: Card3D = drag.card
						drag = {}
						c.set_tilt(true)
						_sync_cards(true)
					_lp_fired = true
					_right(_lp_pos))
		else:
			_lp_id += 1
		return
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed: _press(mb.position)
			elif _lp_fired: _lp_fired = false
			else: _release(mb.position)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and not mb.pressed:
			# правая кнопка: перетаскивание вращает арену, короткий щелчок — жертвоприношение
			if not table.rotated:
				_right(mb.position)
	elif ev is InputEventMouseMotion and not drag.is_empty():
		var mm := ev as InputEventMouseMotion
		if (mm.position - drag.start).length() > 6:
			drag.moved = true
		if drag.moved:
			var p: Vector3 = table.pick(mm.position).table_point
			var c: Card3D = drag.card
			c.position = Vector3(p.x, 0.15, p.z)
			var s := table.nearest_slot(p, ["board:", "bench:", "sell"])
			for n in table.slots:
				if String(n).begins_with("eboard"): continue
				table.highlight_slot(n, 1.6 if n == s else 1.0)

func _card_key(c: Card3D) -> String:
	for k in cards:
		if cards[k] == c:
			return k
	return ""

func _press(pos: Vector2) -> void:
	_hover_id += 1
	hud.hide_zoom()
	var hit := table.pick(pos)
	var c: Card3D = hit.get("card")
	# бой: выбор цели заклинания
	if in_battle:
		if targeting and c:
			var k: String = m.p.hand[hand_sel]
			var want_foe: bool = Data.MAGIC[k].t == "foe"
			if (c.side == "e") == want_foe:
				_cast(hand_sel, c.uid)
			else:
				hud.toast(L.f("Выберите %s", (L.t("врага") if want_foe else L.t("союзника"))), "bad")
		return
	if m.phase != "shop":
		return
	# жертвоприношение
	if not feed_state.is_empty():
		if c and c.side == "p" and feed_state.food.has(c.uid):
			_do_feed(c.uid)
		else:
			_end_feed()
		return
	# усиление на героя
	if hand_sel >= 0:
		if c and c.side == "p":
			var loc = Rules.loc_of_uid(m.p, c.uid)
			if not loc.is_empty() and _res(m.use_item(hand_sel, loc.zone, loc.i)):
				Sfx.play("cast"); c.pop()
				hand_sel = -1
				_sync_all()
		else:
			hand_sel = -1; _refresh_hud()
		return
	if c and c.side == "p":
		var loc = Rules.loc_of_uid(m.p, c.uid)
		if not loc.is_empty():
			drag = {"card": c, "from": loc, "start": pos, "moved": false}

func _release(pos: Vector2) -> void:
	if drag.is_empty():
		return
	var c: Card3D = drag.card
	var from: Dictionary = drag.from
	var moved: bool = drag.moved
	drag = {}
	c.set_tilt(true)
	if not moved:
		_select(c.uid)
		_sync_cards(true)
		return
	var p: Vector3 = table.pick(pos).table_point
	var s := table.nearest_slot(p, ["board:", "bench:", "sell"])
	if s == "sell":
		if _res(m.sell(from.zone, from.i)):
			Sfx.play("sell")
			if sel_uid == c.uid: sel_uid = -1
	elif s != "":
		var parts := s.split(":")
		var r := m.move(from.zone, from.i, parts[0], int(parts[1]))
		if _res(r):
			Sfx.play("place")
	_sync_all()

func _select(uid: int) -> void:
	sel_uid = -1 if sel_uid == uid else uid
	for k in cards:
		var cc: Card3D = cards[k]
		cc.set_selected(cc.side == "p" and cc.uid == sel_uid)
	_refresh_hud()

func _right(pos: Vector2) -> void:
	if in_battle or m.phase != "shop":
		return
	if not feed_state.is_empty():
		_end_feed(); return
	var c: Card3D = table.pick_card(pos)
	if c and c.side == "p":
		_start_feed(c.uid)

# =================== жертвоприношение ===================
func _start_feed(uid: int) -> void:
	var food := m.feed_targets(uid)
	if food.is_empty():
		var why := m.feed_reason(uid)
		hud.toast(why if why != "" else L.t("Нечем накормить"), "bad")
		return
	feed_state = {"recv": uid, "food": food}
	table.set_dark(true)
	hud.feeding(true)
	for k in cards:
		var c: Card3D = cards[k]
		if c.side == "p" and c.uid == uid:
			c.set_dim(1.0); c.set_selected(true, Color("b83a3a"))
		elif c.side == "p" and food.has(c.uid):
			c.set_dim(1.0); c.set_selected(true, Color("e0b04a"))
		else:
			c.set_dim(0.18); c.set_selected(false)
	for n in table.slots:
		table.highlight_slot(n, 0.1)
	_refresh_hud()

func _end_feed() -> void:
	feed_state = {}
	table.set_dark(false)
	hud.feeding(false)
	for k in cards:
		var c: Card3D = cards[k]
		c.set_dim(1.0)
		c.set_selected(c.side == "p" and c.uid == sel_uid)
	_refresh_hud()

func _do_feed(food_uid: int) -> void:
	var recv: int = feed_state.recv
	var r := m.feed(recv, food_uid)
	if not _res(r):
		return
	var fc: Card3D = cards.get("p:%d" % food_uid)
	var rc: Card3D = cards.get("p:%d" % recv)
	if fc and rc:
		cards.erase("p:%d" % food_uid)
		var tw := fc.arc_to(rc.position + Vector3(0, 0.3, 0), 0.4, 0.8)
		tw.tween_property(fc, "scale", Vector3.ONE * 0.05, 0.15)
		tw.tween_callback(fc.queue_free)
		tw.tween_callback(func(): rc.pop(1.18); rc.float_text(L.f("+%d АТК  +%d ОЗ", [r.atk, r.hp]), Color("ffd39a")))
	Sfx.play("feed")
	hud.toast(L.f("Жертва принята: +%d АТК, +%d ОЗ (%d из %d)", [r.atk, r.hp, r.n, Data.FEED_MAX]), "good")
	var more := m.feed_targets(recv)
	_end_feed()
	_sync_all()
	if not more.is_empty():
		_start_feed(recv)

# =================== бой ===================
var auto_fast := false
var _auto_log := ""

func _wait(t: float) -> void:
	if skip_battle or auto_fast:
		return
	await get_tree().create_timer(t / speed).timeout

func _fight() -> void:
	if m.phase != "shop" or in_battle:
		return
	# пустое поле: если герои есть — подсказать; если продано всё и золота нет — бой всё равно идёт (поражение),
	# иначе игрок застревал в магазине навсегда (2.5.0)
	if Rules.board_count(m.p) == 0 and not Rules.all_units(m.p).is_empty():
		hud.toast(L.t("Поставьте хотя бы одного героя на линию"), "bad")
		return
	if not m.pending_reward.is_empty():
		_show_event()
		return
	if not feed_state.is_empty():
		_end_feed()
	var b := m.start_battle()
	await _play_battle(b, "home")
	var res := m.finish_battle()
	if m.puzzle:
		_puzzle_done(res)
		return
	_after_battle(res)

## Проигрывает бой Battle на столе. my_tag — за какую сторону игрок ("home"/"away").
## step_source — Callable, возвращающий массив событий следующего хода (для сети); по умолчанию b.step().
func _play_battle(b, my_tag: String, step_source: Callable = Callable()) -> void:
	in_battle = true
	if not hud.title_mode:
		table.set_view("battle")
	skip_battle = false
	sel_uid = -1
	hand_sel = -1
	targeting = false
	_sync_cards(true)
	await get_tree().create_timer(0.35).timeout
	_slot_map.clear()
	for u in (b.units() if b else []):
		var mine: bool = u.side == my_tag
		_slot_map[int(u.slot)] = ("p:%d" if mine else "e:%d") % int(u.uid)
	for k in cards:
		var c: Card3D = cards[k]
		c.set_selected(false)
		c.show_bars(c.position.distance_to(Table3D.pos_bench(0)) > 0.1 and _is_on_board(k))
	_update_bars(b)
	hud.set_battle_mode(true, speed)
	fx.time_scale = speed / 2.0
	hud.clear_log()
	var my_hand: String = Data.HANDS[b.team_hand(my_tag)].n
	var their_hand: String = Data.HANDS[b.team_hand(Battle.other(my_tag))].n
	hud.add_log(L.f("Раунд %d: %s против %s", [m.round_n, my_hand, their_hand]), "#f3cf73")
	_boss_slot = -1
	for u in (b.units() if b else []):
		if u.side != my_tag and Data.is_boss(String(u.id)):
			_boss_slot = int(u.slot)
			hud.show_boss_bar(L.f("Страж: %s", Data.HEROES[u.id].n), int(u.hp), int(u.max_hp))
	if _boss_slot >= 0:
		var bc := _card_at_slot(_boss_slot)
		if bc and not skip_battle:
			bc.pop(1.15)
			fx.enrage(bc.global_position)
		Sfx.play("roar")
		hud.show_banner(_enemy_name(), Color("e8b86a")); await _wait(1.4)
	if m.p.allin:
		hud.show_banner(L.t("Вы идёте ва-банк!"), Color("e06a5a")); await _wait(1.2)
	if _boss_slot < 0 and b and not skip_battle:
		# 2.6.0: перед боем — чья рука против чьей
		hud.show_banner(L.f("%s  ⚔  %s", [my_hand, their_hand]), Color("f3cf73")); await _wait(1.1)
	_refresh_hud()
	while not b.over():
		var evs: Array = step_source.call() if step_source.is_valid() else b.step()
		if evs.is_empty() and step_source.is_valid():
			await get_tree().process_frame
			continue
		if not in_battle:
			break
		await _animate(evs, b, my_tag)
		_update_bars(b)
		await _wait(0.25)
	in_battle = false
	if not hud.title_mode:
		table.set_view("play")
	targeting = false
	_boss_slot = -1
	hud.hide_boss_bar()
	hud.set_battle_mode(false)
	hud.set_step("")

func _is_on_board(k: String) -> bool:
	if k.begins_with("e:"):
		return true
	var uid := int(k.split(":")[1])
	for u in m.p.board:
		if u != null and int(u.uid) == uid:
			return true
	return false

func _card_at_slot(slot: int) -> Card3D:
	return cards.get(_slot_map.get(slot, ""))

func _update_bars(b) -> void:
	for u in b.units():
		var c := _card_at_slot(int(u.slot))
		if c:
			c.set_bars(int(u.hp), int(u.max_hp), int(u.mana), int(u.mm), int(u.shield))

## Слот главаря Стража (у отряда Стража — линия 2), -1 — бой не со Стражем.
var _boss_slot := -1
var _ev_count := {}   # счётчик показанных событий боя (для автотестов)

func _boss_track(b, e: Dictionary) -> void:
	if _boss_slot < 0:
		return
	var u_ = e.get("tgt", e.get("u", -99))
	if int(u_) != _boss_slot:
		return
	# состояние боя уже на конец хода — берём ОЗ из самого события, макс. ОЗ — из снимка
	var bu = b.unit(_boss_slot)
	if bu and e.has("hp"):
		hud.set_boss_hp(int(e.hp), int(e.get("max_hp", bu.max_hp)))

func _animate(evs: Array, b, my_tag: String) -> void:
	var anim := not skip_battle
	for e in evs:
		_ev_count[String(e.t)] = int(_ev_count.get(String(e.t), 0)) + 1
		if String(e.t) in ["hit", "heal", "revive", "buff"]:
			_boss_track(b, e)
		var c := _card_at_slot(int(e.get("u", -99)))
		match String(e.t):
			"step":
				hud.set_step(L.f("Ход %d", e.n))
			"spell":
				_last_spell = String(e.key)
				var mine: bool = e.side == my_tag
				hud.show_banner(Data.MAGIC[e.key].n, Color("f3cf73") if mine else Color("e88a7a"))
				hud.add_log(L.f("%s разыгрывает «%s»", [L.t("Вы") if mine else L.t("Соперник"), Data.MAGIC[e.key].n]), "#9fd0ff" if mine else "#ffb0a0")
				Sfx.play("spell_" + String(e.key))
				if anim:
					var my_center := Vector3(0, 0, 3.2) if mine else Vector3(0, 0, -3.8)
					var tg: Array = []
					if int(e.tgt) >= 0:
						var tc := _card_at_slot(int(e.tgt))
						if tc: tg.append(tc.global_position)
					else:
						var foe_side: bool = String(e.key) in ["freeze", "meteor", "venom"]
						for u in b.units():
							if (u.side == e.side) != foe_side and int(u.hp) > 0:
								var uc := _card_at_slot(int(u.slot))
								if uc: tg.append(uc.global_position)
					await fx.spell(String(e.key), tg, my_center)
			"attack":
				var t := _card_at_slot(int(e.tgt))
				if c and t and anim:
					c.lunge(t.position)
					await _wait(0.16)
			"cast":
				if c and Data.is_legend(c.key):
					c.pop(1.2)
					c.float_text(L.t(e.name), Color("ffd66a"), true)
					hud.show_banner(L.t(e.name), Color("f3cf73"))
					Sfx.play("legend")
					if anim:
						var mine_c: bool = c.side == "p"
						var foes: Array = []
						var allies: Array = []
						for u in b.units():
							if int(u.hp) <= 0:
								continue
							var uc := _card_at_slot(int(u.slot))
							if uc == null:
								continue
							if (uc.side == "p") == mine_c:
								allies.append(uc.global_position)
							else:
								foes.append(uc.global_position)
						var tcard := _card_at_slot(int(e.get("tgt", -99)))
						await fx.legend_cast(c.key, c.global_position, foes, allies, tcard.global_position if tcard else Vector3.INF)
					else:
						await _wait(0.2)
				elif c:
					c.pop(1.15)
					c.float_text(L.t(e.name), Color("ffe6a8"), false, true)
					var el := Fx.elem_of_hero(c.key)
					Sfx.play("cast")
					if anim:
						fx.cast(c.global_position, el)
						var t := _card_at_slot(int(e.tgt))
						if t and t != c and String(e.ab) in Fx.RANGED_AB:
							Sfx.play("whoosh")
							await fx.projectile(c.global_position, t.global_position, el)
						else:
							await _wait(0.3)
			"hit":
				if String(_slot_map.get(int(e.src), "")).begins_with("p:"):
					var su = b.unit(int(e.src))
					if su and not _attract: Profile.add_damage(String(su.id), int(e.amount))
				var t := _card_at_slot(int(e.tgt))
				if t:
					var src := _card_at_slot(int(e.src))
					var el: String = Fx.elem_of_hero(src.key) if src else String(Fx.SPELL_ELEM.get(_last_spell, ""))
					if anim:
						t.shake(0.06 if not e.crit else 0.12)
						fx.hit(t.global_position, el, bool(e.crit), String(e.kind))
						var mh := _max_hp(b, int(e.tgt))
						if bool(e.crit) or (mh > 1 and int(e.dmg) * 4 >= mh):
							table.shake(0.07 if bool(e.crit) else 0.05)
					var snd: String = "crit" if e.crit else ("poison" if e.kind == "poison" else "hit_" + String({"S": "ice", "H": "fire", "D": "light", "C": "nature"}.get(el, "neutral")))
					Sfx.play(snd)
					var txt := "-%d" % int(e.dmg) if int(e.dmg) > 0 else (L.t("щит") if int(e.absorbed) > 0 else "0")
					var col := Color("ffffff") if not e.crit else Color("ffcf5a")
					if e.kind == "poison": col = Color("a6e26a")
					t.float_text(txt + ("!" if e.crit else ""), col, e.crit)
					t.set_bars(int(e.hp), int(_max_hp(b, int(e.tgt))), int(e.mana), _mm(b, int(e.tgt)), int(e.shield))
					await _wait(0.12)
			"death":
				if c:
					c.die()
					Sfx.play("soul")
					if anim:
						fx.death(c.global_position, Fx.elem_of_hero(c.key))
						table.shake(0.04)
					await _wait(0.25)
			"heal":
				if c and int(e.amount) > 0:
					c.float_text("+%d" % int(e.amount), Color("7fe0a0"))
					if anim and e.kind != "regen":
						fx.heal(c.global_position); Sfx.play("heal")
			"shield":
				if c:
					c.float_text(L.f("щит +%d", int(e.amount)), Color("e8f0ff"))
					if anim:
						fx.shield(c.global_position, Color("f2dea0") if e.kind == "spell" else Color(0, 0, 0, 0)); Sfx.play("shield")
			"stun":
				if c:
					c.float_text(L.t("заморожен") if e.kind == "spell" else L.t("оглушён"), Color("bfe3ff"))
					if anim:
						fx.stun(c.global_position, e.kind == "spell"); Sfx.play("freeze" if e.kind == "spell" else "stun")
			"poison":
				if c:
					c.float_text(L.t("яд"), Color("a6e26a"))
					if anim:
						fx.poison(c.global_position); Sfx.play("poison")
			"buff":
				if c and String(e.get("stat", "atk")) == "hp":
					c.float_text(L.f("+%d ОЗ", int(e.get("amount", 0))), Color("8fe0a6"))
					if anim: fx.buff(c.global_position, true)
				elif c:
					c.float_text(L.f("%+d%% АТК", int(e.pct)), Color("ffd39a") if int(e.pct) > 0 else Color("c9b0ff"))
					if anim:
						fx.buff(c.global_position, int(e.pct) > 0); Sfx.play("buff_up" if int(e.pct) > 0 else "buff_down")
			"mana":
				if c and String(e.get("kind", "")) == "ability":
					c.float_text(L.t("мана сгорела"), Color("9fc4ff"))
			"revive":
				if c:
					c.revive(); c.show_bars(true)
					c.float_text(L.t("возродился из пепла!") if String(e.get("kind", "")) == "rebirth" else L.t("восстал"), Color("ffc070") if String(e.get("kind", "")) == "rebirth" else Color("ffe6a8"))
					if anim:
						fx.revive(c.global_position); Sfx.play("revive")
					await _wait(0.3)
			"summon":
				var key := ("p:%d" if e.side == my_tag else "e:%d") % int(e.uid)
				var lane := int(e.lane)
				var pos := Table3D.pos_board(lane) if e.side == my_tag else Table3D.pos_enemy(lane)
				var old := _card_at_slot(int(e.u))
				if old and bool(e.get("replaced", false)):
					for k in cards.keys():
						if cards[k] == old:
							cards.erase(k)
					old.queue_free()
				var su := {"uid": int(e.uid), "id": String(e.id), "star": int(e.star), "items": [], "fed": null}
				var nc := Card3D.new()
				table.add_child(nc)
				nc.setup("hero", su.id, CardFaces.face(su.id, su.star, [], null, false, true), su.uid, "p" if e.side == my_tag else "e")
				nc.position = pos
				nc.home_pos = pos
				nc.set_meta("u", su)
				var st := Rules.stats(su)
				var hd: Dictionary = Data.HEROES[su.id]
				nc.set_stats(int(st.atk), int(st.hp), Rules.rank_label(int(hd.r)) + Data.SUITS[hd.s].sym, Data.SUITS[hd.s].color.lightened(0.55), su.star, String(hd.n))
				nc.show_bars(true)
				nc.set_bars(int(e.hp), int(e.max_hp), int(e.mana), int(e.mm), 0)
				cards[key] = nc
				_slot_map[int(e.u)] = key
				nc.pop(1.2)
				nc.float_text(L.t("Росток!"), Color("9fe08a"))
				if anim: fx.revive(pos)
				Sfx.play("heal")
				await _wait(0.3)
			"enrage":
				if c:
					c.set_enraged(true)
					c.pop(1.18)
					c.float_text(L.t("ЯРОСТЬ!"), Color("ff9a6a"), true)
					hud.show_banner(L.f("%s: %s", [Data.HEROES[c.key].n, String(e.name)]), Color("ff9a6a"))
					hud.boss_enraged(L.f("%s — %s", [Data.HEROES[c.key].n, String(e.name)]))
					Sfx.play("roar")
					if anim:
						fx.enrage(c.global_position)
					await _wait(0.8)
			"cleanse":
				if c:
					c.float_text(L.t("очищен"), Color("f2e6b0"))
					if anim: fx.heal(c.global_position)
			"end":
				var won: bool = e.outcome == my_tag
				if e.outcome != "draw":
					if won:
						fx.victory(Vector3(0, 0, 1.95))
					else:
						fx.defeat(Vector3(0, 0, -2.1))
					Sfx.play("victory_sting" if won else "defeat_sting")

func _max_hp(b, slot: int) -> int:
	var u = b.unit(slot)
	return int(u.max_hp) if u else 1

func _mm(b, slot: int) -> int:
	var u = b.unit(slot)
	return int(u.mm) if u else 100

func _after_battle(res: Dictionary) -> void:
	Profile.record_round(m.p, int(m.ai.hp), res, int(res.get("round", m.round_n)), _enemy_name())
	if String(res.get("over", "")) != "":
		Profile.end_game(String(res.over))
	for k in cards:
		(cards[k] as Card3D).reset_pose()
	_sync_cards(true)
	_show_awakened(res.get("awakened", []))
	var o: String = res.outcome
	Sfx.play("win" if o == "win" else ("lose" if o == "lose" else "draw"))
	_refresh_hud()
	if res.get("over", "") != "":
		_show_game_over(res)
	else:
		_show_result(res)

## Итог раунда в сетевой игре (данные от ведущего).
func _after_battle_net(r: Dictionary) -> void:
	if String(Profile.cur.get("mode", "")) != "net":
		Profile.start_game("net")
	Profile.record_round(m.p, int(r.get("opp_hp", 0)), r, m.round_n, String(r.get("opp_name", "")))
	for k in cards:
		var c: Card3D = cards[k]
		c.reset_pose()
	var o: String = r.outcome
	Sfx.play("win" if o == "win" else ("lose" if o == "lose" else "draw"))
	_refresh_hud()
	var v := _vbox(8)
	var title: String = {"win": L.t("Победа в раунде!"), "lose": L.t("Поражение"), "draw": L.t("Ничья")}[o]
	var t := _ink(title, 38, "TitleLabel")
	t.add_theme_color_override("font_color", Color("2f7a3a") if o == "win" else (Color("9a2b22") if o == "lose" else Color("6a5338")))
	v.add_child(t)
	v.add_child(_ink(L.f("Соперник: %s. Вы потеряли %d ОЗ, он — %d ОЗ.", [r.opp_name, r.dmg_p, r.dmg_e]), 19))
	for n in r.get("notes", []):
		v.add_child(_ink(String(n), 16))
	_sync_cards(true)
	_show_awakened(r.get("awakened", []))
	var rows: Array = r.get("standings", []).duplicate()
	rows.sort_custom(func(a, b): return int(a.hp) > int(b.hp))
	for p in rows:
		v.add_child(_ink(L.f("%s%s — %d ОЗ%s", ["✝ " if not p.alive else "", p.name, int(p.hp), L.t(" · бот") if p.bot else ""]), 16))
	if not bool(r.alive):
		v.add_child(_ink(L.f("Вы выбыли. Место: %d. Можно досмотреть игру или выйти в меню.", int(r.place)), 18))
		v.add_child(_button(L.t("Выйти в меню"), "net_leave", null, "GoldButton"))
	elif not m.pending_reward.is_empty():
		v.add_child(_ink(L.t("Выберите награду") if m.reward_source == "monster" else L.t("Награда за серию побед — выберите одну"), 24, "TitleLabel"))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		for i in m.pending_reward.size():
			row.add_child(_reward_card(i, m.pending_reward[i]))
		v.add_child(row)
	else:
		var nb := _button(L.t("Следующий раунд"), "net_next", null, "GoldButton")
		v.add_child(nb)
		hud.show_overlay(v, false)
		_countdown(nb, L.t("Следующий раунд"), "net_next")
		return
	hud.show_overlay(v, false)

func _next_round() -> void:
	if net_game:
		net_game.next_round()
		return
	m.next_round()
	sel_uid = -1
	_sync_all()
	if not m.income.is_empty():
		var inc: Dictionary = m.income
		var parts := [L.t("5 за раунд")]
		if int(inc.interest) > 0: parts.append(L.f("%d процентов", inc.interest))
		if int(inc.sb) > 0: parts.append(L.f("%d за серию", inc.sb))
		hud.toast(L.f("+%d золота: %s", [inc.gold, ", ".join(parts)]))
	if m.free_roll > 0:
		hud.toast(L.t("Первое обновление магазина бесплатно") if Rules.augs_of(m.p).has("lucky") else L.t("После поражения: первое обновление магазина бесплатно"), "good")
	if m.level_up:
		hud.toast(L.f("Уровень %d: на поле до %d карт", [m.p.level, Rules.cap_of(int(m.p.level))]), "good")
	_save()
	_show_event()

# =================== партия, сохранение ===================
var settings := {"music_vol": 0.8, "sfx_vol": 0.9, "fullscreen": false, "speed": 2, "big_ui": false, "tutorial_done": false, "lite": -1, "auto_next": true, "hints": {}, "reactions": true, "menu_style": 2, "lang": ""}

## Телефон или планшет (приложение или браузер на телефоне).
static func is_phone() -> bool:
	return OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios")

## Облегчённая графика: lite = -1 — сама (на телефоне вкл.), 0 — выкл., 1 — вкл.
func is_lite() -> bool:
	var l: int = int(settings.get("lite", -1))
	return is_phone() if l < 0 else l == 1
var tutorial: Node = null

func _save_settings() -> void:
	if not OS.get_cmdline_user_args().is_empty():
		return   # автотесты и запуск с параметрами разработчика не трогают настройки игрока (подсказки, звук)
	settings.sound = sound_on
	settings.music = Sfx.music_on
	var f := FileAccess.open("user://settings.json", FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(settings))

func _apply_settings() -> void:
	if Sfx.has_method("set_volumes"):
		Sfx.set_volumes(float(settings.music_vol), float(settings.sfx_vol))
	var fs: bool = settings.fullscreen
	if DisplayServer.get_name() != "headless" and OS.get_name() in ["Windows", "macOS", "Linux", "FreeBSD"]:
		var want := DisplayServer.WINDOW_MODE_FULLSCREEN if fs else DisplayServer.WINDOW_MODE_WINDOWED
		if DisplayServer.window_get_mode() != want and not OS.get_cmdline_user_args().has("--demo"):
			DisplayServer.window_set_mode(want)
	speed = int(settings.speed)
	get_tree().root.content_scale_factor = 1.22 if settings.big_ui else 1.0
	var lite := is_lite()
	table.set_lite(lite)
	CardFaces.set_lite(lite)
	get_viewport().msaa_3d = Viewport.MSAA_DISABLED if lite else Viewport.MSAA_2X
	get_viewport().scaling_3d_scale = 0.75 if lite else 1.0
	table._frame()

func _load_settings() -> void:
	if not FileAccess.file_exists("user://settings.json"):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string("user://settings.json"))
	if j is Dictionary:
		for k in settings:
			if j.has(k):
				settings[k] = j[k]
		sound_on = bool(j.get("sound", true))
		Sfx.enabled = sound_on
		Sfx.music_on = bool(j.get("music", true)) and sound_on
		hud.btn_sound.text = L.t("Без звука") if not sound_on else (L.t("Звук") if Sfx.music_on else L.t("Без музыки"))

func _new_game(diff: String) -> void:
	hud.reset_hp()
	Sfx.music("game")
	for k in cards:
		cards[k].queue_free()
	cards.clear()
	m = Match.new(-1, true)
	m.new_game(diff)
	Profile.start_game("solo", diff)
	sel_uid = -1; hand_sel = -1
	hud.clear_log()
	_sync_all()
	_save()

func _save() -> void:
	if net_game:
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		var st: Dictionary = m.save_state()
		st["pcur"] = Profile.cur   # 2.8.0: история партии для итогов и достижений
		f.store_string(JSON.stringify(st))

func _has_save() -> Dictionary:
	if not FileAccess.file_exists(SAVE_PATH):
		return {}
	var j = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	return j if j is Dictionary and j.get("phase", "") == "shop" else {}

func _load_game() -> void:
	hud.reset_hp()
	Sfx.music("game")
	var d := _has_save()
	for k in cards:
		cards[k].queue_free()
	cards.clear()
	m = Match.new(-1, true)
	if d.is_empty() or not m.load_state(d):
		m.new_game("normal")
	var pc = d.get("pcur", {})
	if pc is Dictionary and not (pc as Dictionary).is_empty():
		Profile.cur = pc
	else:
		Profile.start_game("solo", m.diff)
	m.extras = true
	_sync_all()
	_show_event()

# =================== оверлеи ===================
func _vbox(sep := 12) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", sep)
	return v

func _ink(text: String, size := 18, variation := "InkLabel") -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = variation
	l.add_theme_font_size_override("font_size", size)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 560
	return l

func _button(text: String, action: String, arg: Variant = null, variation := "") -> Button:
	var b := Button.new()
	b.text = text
	b.theme_type_variation = variation
	b.custom_minimum_size = Vector2(0, 50)
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(func():
		Sfx.play("stone")
		_on_act(action, arg))
	return b

const RULES_TEXT := """Магазин. Каждый раунд приносит 5 золота и проценты с накоплений (1 за каждые 10, до 5). Купите героя кликом по карте внизу. Три одинаковые карты сливаются в ★★, три ★★ — в ★★★. «Новые карты» — обновить витрину за 2 золота. «Опыт +4» — поднять уровень (больше героев на поле). «Сохранить витрину» — магазин не обновится в следующем раунде. Наведите на любую кнопку — появится подсказка.

Поле — это ваша рука. До 5 героев на линиях. Пара, две пары, тройка, стрит, флеш, фулл-хаус, каре (только с Джокером) и стрит-флеш усиливают весь отряд. Комбинацию собирают только разные герои: копии одного считаются одной картой.

Стихии — союзы. 2 или 4 разных героя одной стихии: Лёд — криты, Огонь — отряд лечится каждый ход, Свет — щит на старте боя, Природа — больше ОЗ. Стихия, чей союз действует на ваш отряд, горит на эмблеме в центре арены и на борту стола (4 героя — ярче). Подробно о союзах — кнопка «Сведения» вверху.

Классы. У каждого героя есть ещё и класс: Клинки, Стражи, Чародеи или Кровь. 2 или 4 разных героя одного класса — союз класса, но бонус получают только герои этого класса: Клинки бьют сильнее, Стражи крепче, Чародеи начинают бой с маной, Кровь лечится от своих ударов. Класс героя написан под увеличенной картой.

Аугменты. В раундах 2, 7 и 12 — выбор одного из трёх особых умений отряда на всю партию: от «Краплёной колоды» (рука на ступень старше) до «Богатого покровителя» (+2 золота каждый раунд). Взятые аугменты — в «Сведениях».

Соперники. Новичок, Обычный, Тяжёлый и Шулер. Шулер получает столько же золота, сколько Тяжёлый, но считает шансы рук и докупает недостающие карты.

Головоломки. Готовый расклад без магазина: выберите и расставьте героев так, чтобы выиграть бой.

Профиль. Достижения, статистика, история партий и оформление стола, которое открывается за достижения. После каждой партии — итоги с графиками.

Быстрый старт. Партия начинается сразу с уровня 2 (3 героя на поле) и 8 золота.

Перекрёсток. В начале раундов 3, 8, 13 и далее каждые 5 — выбор одного из трёх бесплатных подарков: герой ★ из таверны (если можно — тот, что улучшит покерную руку), карта магии, +4 опыта или +4 золота.

Скамья — 7 мест: держите там копии героев, чтобы слить их в ★★ и ★★★. Витрина иногда подбрасывает героя, которого не хватает до стрита, флеша, фулл-хауса или стрит-флеша.

Магия. Усиления отдаются героям между боями (клик по карте в руке, затем по герою). Заклинания разыгрываются в бою, не больше 2 за бой.

Жертвоприношение. Правый клик по герою (на телефоне — долгое нажатие): скормите ему карту ★★ или ★★★ той же стихии — герой навсегда получит 15% её АТК и ОЗ. Не больше 2 карт на героя.

Камбэк. Ва-банк — когда вы отстаёте: победа отнимает у соперника вдвое больше, поражение — у вас в 1,5 раза больше. Раз в 3 раунда. Награда за голову: прервите серию из 3+ побед и получите золото и карту магии. За обычное поражение — не больше 18 ОЗ. После поражения первое обновление магазина бесплатно, а витрина чаще подбрасывает нужные карты (тому, кто идёт на серии побед, — не подбрасывает).

Баланс. ★★ сильнее ★ в 1,75 раза, ★★★ — в 3 раза; дорогие герои чуть сильнее своей цены. За серию из 3 и 5 побед — скромная награда: немного золота, карта магии или одна копия героя ★.

Бой идёт сам. Урон после поражения зависит от раунда и выживших врагов. У каждого 100 ОЗ: кто остался последним — забирает банк.

Стражи арены. Каждый 5-й раунд вместо соперника выходит Страж со свитой. Когда у главаря остаётся меньше половины ОЗ, он впадает в ярость: голем закрывает отряд каменной кожей, костяной дракон поднимает павших слуг, Владыка бездны распаляется и сразу бьёт. Победа — награда на выбор, поражение отнимает вдвое меньше ОЗ.

Легенды. Пять уникальных героев в золотых рамках — только в награду за Стража. На линии может стоять одна легенда. Каждая победа над Стражем, в которой легенда сражалась, пробуждает её: ★ → ★★ (×1,5) → ★★★ (×2). Все легенды и Стражи — в меню «Легенды и Стражи».

Иконки героев и магии: game-icons.net (CC BY 3.0). Шрифты: Philosopher, Rubik (OFL). Музыка написана для игры."""

func _start_tutorial() -> void:
	_new_game("easy")
	if tutorial and is_instance_valid(tutorial):
		tutorial.queue_free()
	tutorial = preload("res://scripts/game/tutorial.gd").new()
	add_child(tutorial)
	tutorial.setup(self)
	tutorial.finished.connect(func():
		settings.tutorial_done = true
		_save_settings()
		tutorial = null
		_refresh_hud())

func _slider(title: String, value: float, on_change: Callable) -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 14)
	var l := _ink(title, 18)
	l.custom_minimum_size.x = 170
	var s := HSlider.new()
	s.min_value = 0; s.max_value = 100; s.step = 1
	s.value = value * 100.0
	s.custom_minimum_size = Vector2(300, 32)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var val := _ink("%d%%" % int(value * 100), 17)
	val.custom_minimum_size.x = 60
	s.value_changed.connect(func(x):
		val.text = "%d%%" % int(x)
		on_change.call(x / 100.0))
	s.drag_ended.connect(func(_c): Sfx.play("stone_soft"); _save_settings())
	h.add_child(l); h.add_child(s); h.add_child(val)
	return h

func _show_settings() -> void:
	var v := _vbox(14)
	v.add_child(_ink(L.t("Настройки"), 34, "TitleLabel"))
	# 2.9.0: язык. Название каждого языка — на нём самом, поэтому кнопки не переводятся.
	var lr := HBoxContainer.new()
	lr.add_theme_constant_override("separation", 8)
	var ll := _ink(L.t("Язык"), 18)
	ll.custom_minimum_size.x = 170
	lr.add_child(ll)
	for code in L.ORDER:
		var lb2 := _button(L.LANGS[code], "set_lang", code, "GoldButton" if L.lang == code else "")
		lb2.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		lb2.custom_minimum_size.x = 104
		lr.add_child(lb2)
	v.add_child(lr)
	v.add_child(_slider(L.t("Музыка"), float(settings.music_vol), func(x):
		settings.music_vol = x
		_apply_settings()))
	v.add_child(_slider(L.t("Звуки"), float(settings.sfx_vol), func(x):
		settings.sfx_vol = x
		_apply_settings()))
	var sp := HBoxContainer.new()
	sp.add_theme_constant_override("separation", 10)
	var sl := _ink(L.t("Скорость боя"), 18)
	sl.custom_minimum_size.x = 170
	sp.add_child(sl)
	for s in [1, 2, 4]:
		var b := _button("×%d" % s, "set_speed", s, "GoldButton" if int(settings.speed) == s else "")
		b.custom_minimum_size.x = 90
		sp.add_child(b)
	v.add_child(sp)
	if OS.get_name() in ["Windows", "macOS", "Linux", "FreeBSD"]:
		v.add_child(_button(L.f("Полный экран: %s", (L.t("вкл.") if settings.fullscreen else L.t("выкл."))), "toggle_fs", null, "BlueButton" if settings.fullscreen else ""))
	v.add_child(_button(L.f("Крупный интерфейс (телефон, планшет): %s", (L.t("вкл.") if settings.big_ui else L.t("выкл."))), "toggle_big", null, "BlueButton" if settings.big_ui else ""))
	var lb := _button(L.f("Облегчённая графика (если игра тормозит): %s", (L.t("вкл.") if is_lite() else L.t("выкл."))), "toggle_lite", null, "BlueButton" if is_lite() else "")
	lb.tooltip_text = L.t("Без теней, тумана и сглаживания, карты в меньшем разрешении. На телефоне включена сама.")
	v.add_child(lb)
	var an := _button(L.f("Итоги раунда закрываются сами: %s", (L.t("вкл.") if bool(settings.auto_next) else L.t("выкл."))), "toggle_auto", null, "BlueButton" if bool(settings.auto_next) else "")
	an.tooltip_text = L.f("Окно «Победа/Поражение» само переходит к следующему раунду через %d секунды. Нажать «Следующий раунд» можно и раньше.", AUTO_NEXT)
	v.add_child(an)
	var in_game: bool = (net_game != null and net_game.view == "play") or (m.phase != "over" and (m.round_n > 1 or not Rules.all_units(m.p).is_empty()))
	v.add_child(_button(L.t("Авторы"), "credits", null, "GhostButton"))
	v.add_child(_button(L.t("Готово"), "pause" if in_game else "menu", null, "GoldButton"))
	v.set_meta("menu_page", true)
	hud.show_overlay(v)

## Справочник: все легенды (способности по ★) и Стражи арены (раунды, свита, ярость).
func _show_codex() -> void:
	var v := _vbox(10)
	v.add_child(_ink(L.t("Справочник: легенды, Стражи, классы, аугменты"), 30, "TitleLabel"))
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(820, 540)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := _vbox(12)
	sc.add_child(list)
	list.add_child(_ink(L.t("ЛЕГЕНДЫ — награда за победу над Стражем. На линии — одна. Пробуждаются (+★) после каждой победы над Стражем, в которой сражались."), 16, "MutedLabel"))
	for id in Data.LEGENDS:
		var d: Dictionary = Data.HEROES[id]
		var rank: String = L.t("Джокер в покерной руке") if d.has("wild") else L.f("%s%s", [Rules.rank_label(int(d.r)), Data.SUITS[d.s].sym])
		var body := L.f("%s · %s · ОЗ %d · АТК %d\n%s: %s\n★★★: %s", [rank, Data.SUITS[d.s].name, int(Rules.stats({"id": id, "star": 1}).hp), int(Rules.stats({"id": id, "star": 1}).atk), d.ab.n, Data.ab_desc(id, 1), Data.ab_desc(id, 3)])
		list.add_child(_codex_row(CardFaces.face(id, 1), String(d.n), body, Color("b8862a")))
	list.add_child(HSeparator.new())
	list.add_child(_ink(L.t("СТРАЖИ АРЕНЫ — каждый 5-й раунд. Сила растёт с каждым кругом, свита — от 2 до 4 слуг."), 16, "MutedLabel"))
	var rage := {"m_golem": L.t("Каменная кожа: весь отряд получает щит (14% ОЗ голема)."),
		"m_bonedragon": L.t("Восставшие кости: павшие слуги встают с 40% ОЗ, а если никто не пал — отряд злеет (+25% АТК)."),
		"m_abyss": L.t("Пламя ярости: +40% АТК и полная мана — «Пламя бездны» сразу следующим ходом.")}
	for ti in Data.MONSTER_THEMES.size():
		var th: Dictionary = Data.MONSTER_THEMES[ti]
		var bd: Dictionary = Data.HEROES[th.boss]
		var rounds: Array = []
		for k in 3:
			rounds.append(str((ti + 1 + k * Data.MONSTER_THEMES.size()) * Data.MONSTER_EVERY))
		var minions: Array = (th.minions as Array).map(func(x): return L.t(Data.HEROES[x].n))
		var body := L.f("Раунды %s… · свита: %s\n%s: %s\nЯрость (меньше половины ОЗ) — %s", [", ".join(rounds), ", ".join(minions), bd.ab.n, Data.ab_desc(th.boss, 1), rage.get(th.boss, "")])
		list.add_child(_codex_row(CardFaces.face(th.boss, 1), String(th.name), body, Color("7a2e22")))
	# 2.8.0: классы и аугменты
	list.add_child(HSeparator.new())
	list.add_child(_ink(L.t("КЛАССЫ — 2 или 4 разных героя одного класса на поле; бонус получают только герои этого класса."), 16, "MutedLabel"))
	for k in Data.CLASS_KEYS:
		var ci: Dictionary = Data.CLASSES[k]
		var members: Array = []
		for id in Data.BASE_HEROES:
			if Data.class_of(id) == k:
				members.append(L.t(Data.HEROES[id].n))
		var ct := _ink(L.f("%s — %s. 2 героя: %s; 4 героя: %s.\n%s", [ci.n, ci.about, ci.desc1, ci.desc2, ", ".join(members)]), 15)
		ct.custom_minimum_size.x = 780
		ct.add_theme_color_override("font_color", (ci.color as Color).lightened(0.35))
		list.add_child(ct)
	list.add_child(HSeparator.new())
	list.add_child(_ink(L.t("АУГМЕНТЫ — выбор одного из трёх в раундах 2, 7 и 12, действует до конца партии."), 16, "MutedLabel"))
	for a in Data.AUGS:
		var at := _ink(L.f("%s — %s", [Data.AUGS[a].n, Data.AUGS[a].d]), 15)
		at.custom_minimum_size.x = 780
		list.add_child(at)
	v.add_child(sc)
	v.add_child(_button(L.t("Назад"), "menu" if not in_battle and m.round_n <= 1 and m.phase == "shop" and Rules.all_units(m.p).is_empty() else "close", null, "GoldButton"))
	v.set_meta("menu_page", true)
	hud.show_overlay(v)

func _codex_row(tex: Texture2D, title: String, body: String, col: Color) -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 16)
	var tr := TextureRect.new()
	tr.texture = tex
	tr.custom_minimum_size = Vector2(112, 157)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	var vb := _vbox(4)
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var t := _ink(title, 22, "TitleLabel")
	t.add_theme_color_override("font_color", col)
	t.custom_minimum_size.x = 600
	var b := _ink(body, 15)
	b.custom_minimum_size.x = 600
	vb.add_child(t); vb.add_child(b)
	h.add_child(tr); h.add_child(vb)
	return h

func _show_rules() -> void:
	var v := _vbox(12)
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(640, 520)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var l := _ink(RULES_TEXT, 17)
	l.custom_minimum_size.x = 600
	sc.add_child(l)
	v.add_child(_ink(L.t("Правила"), 34, "TitleLabel"))
	v.add_child(sc)
	v.add_child(_button(L.t("Понятно"), "close", null, "GoldButton"))
	v.set_meta("menu_page", true)
	hud.show_overlay(v)

func _show_result(res: Dictionary) -> void:
	var v := _vbox(10)
	var o: String = res.outcome
	if bool(res.get("monster", false)):
		var mt := _ink(String(res.get("monster_name", L.t("Страж арены"))), 18, "HeaderLabel")
		v.add_child(mt)
	var title: String = {"win": L.t("Победа в раунде!"), "lose": L.t("Поражение"), "draw": L.t("Ничья")}[o]
	var t := _ink(title, 40, "TitleLabel")
	t.add_theme_color_override("font_color", Color("2f7a3a") if o == "win" else (Color("9a2b22") if o == "lose" else Color("6a5338")))
	v.add_child(t)
	v.add_child(_ink(L.f("Вы потеряли %d ОЗ · соперник потерял %d ОЗ", [res.dmg_p, res.dmg_e]), 20))
	for n in res.get("notes", []):
		v.add_child(_ink(String(n), 17))
	if bool(res.get("monster", false)) and String(res.get("ai_monster", "")) != "":
		v.add_child(_ink(L.t("Соперник против своего Стража: %s.") % {"win": L.t("победа"), "lose": L.t("поражение"), "draw": L.t("ничья")}.get(String(res.ai_monster), "—"), 16, "MutedLabel"))
	if not m.pending_reward.is_empty():
		v.add_child(_ink(L.t("Выберите награду") if m.reward_source == "monster" else L.t("Награда за серию побед — выберите одну"), 24, "TitleLabel"))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		for i in m.pending_reward.size():
			row.add_child(_reward_card(i, m.pending_reward[i]))
		v.add_child(row)
	else:
		var nb := _button(L.t("Следующий раунд"), "next", null, "GoldButton")
		v.add_child(nb)
		hud.show_overlay(v, false)
		_countdown(nb, L.t("Следующий раунд"), "next")
		return
	hud.show_overlay(v, false)

## 2.6.0: окно итогов закрывается само через AUTO_NEXT с (если не выключено в настройках). Нажать можно и раньше.
const AUTO_NEXT := 4

func _countdown(b: Button, text: String, act: String) -> void:
	if not bool(settings.get("auto_next", true)) or auto_fast:
		return
	for i in range(AUTO_NEXT, 0, -1):
		if not is_instance_valid(b) or not b.is_visible_in_tree():
			return
		b.text = L.f("%s (%d)", [text, i])
		await get_tree().create_timer(1.0).timeout
	if is_instance_valid(b) and b.is_visible_in_tree():
		_on_act(act, null)

## Меню во время партии (вместо кнопок «Звук» и «Правила» в верхней полосе).
func _show_pause() -> void:
	var v := _vbox(10)
	v.set_meta("pause", true)
	v.add_child(_ink(L.t("Меню"), 38, "TitleLabel"))
	v.add_child(_button(L.t("Продолжить"), "close", null, "GoldButton"))
	var snd := L.t("Звук: всё включено") if sound_on and Sfx.music_on else (L.t("Звук: без музыки") if sound_on else L.t("Звук: выключен"))
	v.add_child(_button(snd, "sound"))
	v.add_child(_button(L.t("Правила"), "rules"))
	v.add_child(_button(L.t("Настройки"), "settings"))
	if net_game != null and net_game.view == "play":
		v.add_child(_button(L.f("Реакции игроков: %s", (L.t("вкл.") if bool(settings.get("reactions", true)) else L.t("выкл."))), "net_react_toggle"))
	v.add_child(_button(L.t("Главное меню"), "menu"))
	hud.show_overlay(v)

func _pause_open() -> bool:
	if not hud.overlay.visible:
		return false
	for c in hud.overlay_panel.get_children():
		if not c.is_queued_for_deletion() and c.has_meta("pause"):
			return true
	return false

## «Перекрёсток» (2.6.0): в начале раундов 3, 8, 13… — выбрать один из трёх бесплатных бонусов.
## 2.8.0: то же окно — выбор аугмента в раундах 2, 7, 12.
func _show_event() -> void:
	if m.pending_reward.is_empty() or not (m.reward_source in ["event", "augment"]) or m.phase != "shop":
		return
	var aug: bool = m.reward_source == "augment"
	var v := _vbox(10)
	v.add_child(_ink(L.t("Аугмент") if aug else L.t("Перекрёсток"), 40, "TitleLabel"))
	var head := HBoxContainer.new()
	var sub := _ink((L.t("Раунд %d. Выберите особое умение отряда — оно действует до конца партии.") if aug else L.t("Раунд %d. Выберите один подарок — бесплатно.")) % m.round_n, 19)
	sub.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(sub)
	head.add_child(_button(L.t("Меню"), "pause"))
	v.add_child(head)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	for i in m.pending_reward.size():
		row.add_child(_reward_card(i, m.pending_reward[i]))
	v.add_child(row)
	hud.show_overlay(v, true)

## Картинка аугмента — портрет подходящей карты магии.
const AUG_ICON := {"marked": "joker", "vanguard": "armor", "focus": "orb", "bloodpact": "fang", "glass": "sword", "warding": "bless",
	"eagle": "feather", "elements": "chain", "mentor": "rage", "patron": "coin", "scholar": "xp", "lucky": "surge", "grimoire": "meteor", "second_wind": "heal"}

static func aug_icon(k: String) -> Texture2D:
	var ic: String = AUG_ICON.get(k, "orb")
	if ic == "coin" or ic == "xp":
		return UiTheme.icon(ic)
	var p := "res://assets/portraits/magic_%s.png" % ic
	return load(p) if ResourceLoader.exists(p) else null

func _reward_card(i: int, o: Dictionary) -> Control:
	var b := Button.new()
	b.theme_type_variation = "GoldButton" if o.type == "legend" else ""
	b.custom_minimum_size = Vector2(230, 330)
	b.focus_mode = Control.FOCUS_NONE
	var vb := VBoxContainer.new()
	vb.set_anchors_preset(Control.PRESET_FULL_RECT)
	vb.offset_left = 12; vb.offset_right = -12; vb.offset_top = 10; vb.offset_bottom = -10
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	var tex: Texture2D = null
	match String(o.type):
		"legend", "hero": tex = CardFaces.face(String(o.id), int(o.get("star", 1)))
		"magic": tex = CardFaces.magic_face(String(o["keys"][0]), m.round_n)
		"xp": tex = UiTheme.icon("xp")
		"aug": tex = aug_icon(String(o.key))
		_: tex = UiTheme.icon("coin")
	var tr := TextureRect.new()
	tr.texture = tex
	tr.custom_minimum_size = Vector2(0, 130)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := Label.new()
	t.text = String(o.title)
	t.theme_type_variation = "TitleLabel"
	t.add_theme_font_size_override("font_size", 16)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var d := Label.new()
	d.text = String(o.desc)
	d.add_theme_font_size_override("font_size", 13)
	d.max_lines_visible = 7
	d.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.tooltip_text = String(o.desc)
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(tr); vb.add_child(t); vb.add_child(d)
	b.add_child(vb)
	b.pressed.connect(func():
		if m.pending_reward.is_empty():
			return   # второе нажатие в том же кадре
		Sfx.play("stone")
		var src: String = m.reward_source
		var r := m.choose_reward(i)
		if r.get("ok", false):
			hud.toast(L.f("Награда: %s", String(o.title)), "good")
			if bool(r.get("level_up", false)):
				hud.toast(L.f("Уровень %d: на поле до %d карт", [m.p.level, Rules.cap_of(int(m.p.level))]), "good")
			_sync_all(true)
		hud.show_overlay(null)
		if (src == "event" or src == "augment") and m.phase == "shop":
			_save()
			return
		_next_round())
	return b

func _show_game_over(res: Dictionary) -> void:
	var v := _vbox(12)
	var o: String = res.over
	v.add_child(_ink({"win": L.t("Вы забрали банк!"), "lose": L.t("Игра окончена"), "draw": L.t("Ничья")}[o], 46, "TitleLabel"))
	v.add_child(_stats_block(Profile.data.get("last", {})))
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	v.add_child(_button(L.t("Новая игра"), "menu", null, "GoldButton"))
	hud.show_overlay(v)
	Ya.ad_break()   # Яндекс Игры: реклама только в логической паузе — после партии

# =================== 2.8.0: профиль, достижения, оформление ===================
func apply_theme() -> void:
	var th: Dictionary = Profile.theme()
	table.set_theme(th.felt, th.inlay)

func _on_achievement(id: String) -> void:
	var a: Dictionary = Profile.ACH[id]
	hud.toast(L.f("Достижение: %s — %s", [a.n, a.d]), "good")
	Sfx.play("awaken")
	for tid in Profile.THEMES:
		if String(Profile.THEMES[tid].need) == id:
			hud.toast(L.f("Открыто оформление стола: «%s» (Профиль)", Profile.THEMES[tid].n), "good")

## Кнопка-«плитка» для меню: крупный заголовок и подпись под ним.
func _tile(title: String, sub: String, action: String, arg: Variant = null, variation := "", w := 0.0, h := 74.0) -> Button:
	var b := _button("", action, arg, variation)
	b.custom_minimum_size = Vector2(w, h)
	var vb := VBoxContainer.new()
	vb.set_anchors_preset(Control.PRESET_FULL_RECT)
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_theme_constant_override("separation", 0)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := Label.new()
	t.text = title
	t.theme_type_variation = "TitleLabel"
	t.add_theme_font_size_override("font_size", 21)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UiTheme.engrave(t, variation)
	vb.add_child(t)
	if sub != "":
		var s := Label.new()
		s.text = sub
		s.add_theme_font_size_override("font_size", 14)
		UiTheme.engrave(s, variation, 0.8)
		s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		s.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		s.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.add_child(s)
	b.add_child(vb)
	return b

## Главное меню (2.8.1): три минималистичных вида (настройка «Вид главного меню»).
## 0 — стеклянная панель слева; 1 — по центру, кнопки-надписи без панели; 2 — «кино»: логотип сверху, кнопки внизу.
func _menu_style() -> int:
	return clampi(int(settings.get("menu_style", 2)), 0, 2)

func _show_start() -> void:
	Sfx.music("menu")
	var style := _menu_style()
	hud.title_style = style
	table.menu_shift = 0.23 if style == 0 else 0.0
	table.menu_vshift = 0.09 if style == 2 else 0.0
	table._frame()
	var pd: Dictionary = Profile.data
	var games: int = int(pd.games) + int(pd.net_games)
	var line := L.t("Покерные руки из героев") if games == 0 else L.f("партий %d  ·  побед %d  ·  достижений %d/%d", [games, int(pd.wins) + int(pd.net_wins), Profile.ach_count(), Profile.ACH.size()])
	var sv := _has_save()
	var solved: int = (Profile.data.puzzles as Dictionary).size()
	# пункты: [текст, действие, главный?]
	var items: Array = []
	if not sv.is_empty():
		items.append([L.f("Продолжить  ·  раунд %d", int(sv.round)) if style != 2 else L.t("Продолжить"), "continue", true])
	items.append([L.t("Играть с ботами"), "play_menu", sv.is_empty()])
	items.append([L.t("Играть"), "friends", false])
	items.append([L.t("Головоломки") + ("" if solved == 0 or style == 2 else "  ·  %d/%d" % [solved, Puzzles.count()]), "puzzles", false])
	if not bool(settings.tutorial_done):
		items.append([L.t("Обучение"), "tutorial", false])
	var v: VBoxContainer
	var fade: Array = []
	match style:
		0:
			v = _vbox(10)
			v.custom_minimum_size.x = 380
			v.add_child(_menu_logo(380, 104))
			var pl := _menu_line(line, 15)
			v.add_child(pl)
			v.add_child(_gap(14))
			for it in items:
				var b := _button(it[0], it[1], null, "GlassPrimary" if it[2] else "GlassButton")
				b.custom_minimum_size = Vector2(380, 54)
				b.alignment = HORIZONTAL_ALIGNMENT_LEFT
				v.add_child(b)
			v.add_child(_gap(8))
			v.add_child(_menu_links())
			v.add_child(_menu_line(L.t(BUILD_NAME), 12, 0.45))
		1:
			v = _vbox(4)
			v.custom_minimum_size.x = 520
			v.add_child(_menu_logo(520, 142))
			v.add_child(_menu_line(line, 16))
			v.add_child(_gap(30))
			for it in items:
				var b := _button(it[0], it[1], null, "GlassText")
				b.custom_minimum_size = Vector2(0, 52)
				if it[2]:
					b.add_theme_color_override("font_color", UiTheme.GOLD)
				v.add_child(b)
			v.add_child(_gap(26))
			v.add_child(_menu_links())
		2:
			var vs := get_viewport().get_visible_rect().size
			v = _vbox(10)
			v.custom_minimum_size = Vector2(vs.x - 80, vs.y - 70)
			v.add_child(_gap(10))
			v.add_child(_menu_logo(540, 146))
			var sp := Control.new()
			sp.size_flags_vertical = Control.SIZE_EXPAND_FILL
			v.add_child(sp)
			var row := HBoxContainer.new()
			row.alignment = BoxContainer.ALIGNMENT_CENTER
			row.add_theme_constant_override("separation", 14)
			for it in items:
				var b := _button(it[0], it[1], null, "GoldButton" if it[2] else "")
				b.custom_minimum_size = Vector2(196, 62)
				b.add_theme_font_size_override("font_size", 19)
				row.add_child(b)
			v.add_child(row)
			v.add_child(_menu_links())
			if games > 0:
				v.add_child(_menu_line(line, 13, 0.55))
			v.add_child(_menu_line(L.t(BUILD_NAME), 11, 0.32))
	v.set_meta("title", true)
	v.set_meta("start", true)
	var first := not hud.title_mode
	hud.show_overlay(v)
	Ya.game_ready()   # Яндекс Игры: меню на экране — игра загружена
	if style == 2:
		_attract_loop.call_deferred()
	if first:
		for i in v.get_child_count():
			var c := v.get_child(i) as Control
			var a := c.modulate.a
			c.modulate.a = 0.0
			var at := c.create_tween()
			at.tween_interval(0.06 * i + 0.1)
			at.tween_property(c, "modulate:a", a, 0.4)

func _menu_logo(w: float, h: float) -> Control:
	var logo := TextureRect.new()
	logo.texture = UiTheme.icon("title_logo" if L.lang == "ru" else "title_plaque")
	if logo.texture == null:
		var t := _ink(L.t("Козырная Арена"), int(h * 0.4), "TitleLabel")
		t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		return t
	logo.custom_minimum_size = Vector2(w, h)
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	if L.lang != "ru":
		# 2.9.0: на других языках — табличка без букв, название текстом золотом по камню
		var name_t := L.t("Козырная Арена")
		var cjk := L.lang in ["zh", "ja", "ko"]
		var tl := Label.new()
		tl.text = name_t if cjk else name_t.to_upper().replace(" ARENA", "
ARENA")
		tl.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		tl.set_anchors_preset(Control.PRESET_FULL_RECT)
		tl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		tl.add_theme_font_override("font", CardFaces.f_title)
		tl.add_theme_font_size_override("font_size", int(h * (0.3 if cjk else 0.25)))
		tl.add_theme_constant_override("line_spacing", int(-h * 0.06))
		tl.add_theme_color_override("font_color", Color("f4cf6e"))
		tl.add_theme_color_override("font_outline_color", Color("2a1606"))
		tl.add_theme_constant_override("outline_size", maxi(4, int(h * 0.05)))
		tl.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.6))
		tl.add_theme_constant_override("shadow_offset_y", int(h * 0.025))
		logo.add_child(tl)
	var lt := logo.create_tween().set_loops()
	lt.tween_property(logo, "modulate", Color(1.08, 1.05, 1.0), 2.6).set_trans(Tween.TRANS_SINE)
	lt.tween_property(logo, "modulate", Color.WHITE, 2.6).set_trans(Tween.TRANS_SINE)
	return logo

func _menu_line(text: String, size: int, alpha := 0.8) -> Label:
	var l := _ink(text, size, "MutedLabel")
	l.custom_minimum_size.x = 0
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.5))
	l.modulate.a = alpha
	return l

func _gap(h: float) -> Control:
	var g := Control.new()
	g.custom_minimum_size.y = h
	return g

func _menu_links() -> HBoxContainer:
	var links := HBoxContainer.new()
	links.alignment = BoxContainer.ALIGNMENT_CENTER
	links.add_theme_constant_override("separation", 2)
	for spec in [[L.t("Профиль"), "profile"], [L.t("Правила"), "rules"], [L.t("Справочник"), "codex"], [L.t("Настройки"), "settings"]]:
		var b := _button(spec[0], spec[1], null, "GlassLink")
		b.custom_minimum_size.y = 34
		b.add_theme_constant_override("outline_size", 4)
		b.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.5))
		links.add_child(b)
	return links

## Снимок главного меню для выбора вида: --menushot=путь.png [--menustyle=N]
func _menushot(args: PackedStringArray, path: String) -> void:
	var wait := 3.0
	for a in args:
		if a.begins_with("--menuwait="):
			wait = float(a.substr(11))
		if a.begins_with("--menustyle="):
			settings.menu_style = int(a.substr(12))
	await get_tree().create_timer(0.5).timeout
	_show_start()
	for a in args:
		if a.begins_with("--menupage="):
			var pg := a.substr(11)
			if pg in ["lan", "online", "quick"]:
				_on_act("net", pg)
			else:
				_on_act(pg, null)
	await get_tree().create_timer(wait).timeout
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()

## Название сборки для игрока (в меню и заголовке релиза). Технический номер — application/config/version (2.9.0):
## по нему собирается релиз, растёт versionCode Android и сверяется совместимость сетевой игры.
const BUILD_NAME := "Сборка 1"

const DIFF_ABOUT := {"easy": "редко обновляет витрину, магию берёт через раунд", "normal": "честный соперник без бонусов",
	"hard": "+2 золота за раунд, тратит деньги на поиск карт", "shark": "подглядывает в вашу расстановку, играет краплёными картами — почти непобедим"}

## Страница меню (2.8.2): заголовок, пояснение, тонкая золотая черта — единый вид всех экранов выбора режима.
func _page(title: String, sub := "") -> VBoxContainer:
	var v := _vbox(14)
	v.custom_minimum_size.x = 620
	var t := _ink(title, 34, "TitleLabel")
	t.custom_minimum_size.x = 0
	v.add_child(t)
	if sub != "":
		var s := _ink(sub, 16, "MutedLabel")
		s.custom_minimum_size.x = 0
		v.add_child(s)
	var line := ColorRect.new()
	line.color = Color(UiTheme.GOLD.r, UiTheme.GOLD.g, UiTheme.GOLD.b, 0.28)
	line.custom_minimum_size = Vector2(0, 2)
	v.add_child(line)
	return v

## Кнопка «Назад» внизу страницы — по центру, не во всю ширину.
func _back(action: String) -> Control:
	var c := CenterContainer.new()
	var b := _button(L.t("Назад"), action, null, "WoodButton")
	b.custom_minimum_size = Vector2(220, 48)
	c.add_child(b)
	return c

## «Играть против ИИ»: выбор соперника.
func _show_play_menu() -> void:
	var v := _page(L.t("Играть с ботами"), L.t("Выберите соперника. Победы над «Тяжёлым» и «Шулером» открывают новое оформление стола."))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 12)
	for d in Data.DIFF_KEYS:
		var bd: Dictionary = Profile.data.by_diff.get(d, {})
		var rec := (L.f("  ·  побед %d из %d", [int(bd.get("wins", 0)), int(bd.get("games", 0))])) if int(bd.get("games", 0)) > 0 else ""
		var t := _tile(Data.DIFFN[d], L.t(DIFF_ABOUT[d]) + rec, "start", d, "GoldButton" if d == "normal" else "", 304, 88)
		grid.add_child(t)
	v.add_child(grid)
	v.add_child(_back("menu"))
	v.set_meta("title", true)
	hud.show_overlay(v)

# ---------------- профиль ----------------

func _icon_tex(key: String) -> Texture2D:
	if key.begins_with("ui:"):
		return UiTheme.icon(key.substr(3))
	var p := "res://assets/portraits/magic_%s.png" % key
	return load(p) if ResourceLoader.exists(p) else null

func _show_profile() -> void:
	var v := _vbox(10)
	var head := HBoxContainer.new()
	var title := _ink(L.t("Профиль"), 36, "TitleLabel")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	head.add_child(_button(L.t("Назад"), "menu", null, "GoldButton"))
	v.add_child(head)
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(900, 560)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := _vbox(12)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(list)
	var pd: Dictionary = Profile.data
	var g: int = int(pd.games)
	var stats := L.t("Партий с ботами: %d · побед: %d%s · лучшая партия: %d раундов\nСетевых партий: %d · первых мест: %d") % [g, int(pd.wins),
		(" (%d%%)" % roundi(100.0 * int(pd.wins) / g)) if g > 0 else "", int(pd.best_round), int(pd.net_games), int(pd.net_wins)]
	var diffs: Array = []
	for d in Data.DIFF_KEYS:
		var bd: Dictionary = pd.by_diff.get(d, {})
		if int(bd.get("games", 0)) > 0:
			diffs.append(L.f("%s %d/%d", [Data.DIFFN[d], int(bd.wins), int(bd.games)]))
	if not diffs.is_empty():
		stats += L.t("\nПобеды по соперникам: ") + ", ".join(diffs)
	var hands: Dictionary = pd.hands
	if not hands.is_empty():
		var hk: Array = hands.keys()
		hk.sort_custom(func(a, b): return int(hands[a]) > int(hands[b]))
		stats += L.t("\nЧаще всего в бою: ") + ", ".join(hk.slice(0, 3).map(func(k): return L.f("%s ×%d", [Data.HANDS[k].n, int(hands[k])])))
	list.add_child(_ink(stats, 17))
	if not (pd.last as Dictionary).is_empty():
		list.add_child(_button(L.t("Итоги последней партии — графики"), "last_stats"))
	# достижения
	list.add_child(_ink(L.f("ДОСТИЖЕНИЯ — %d из %d", [Profile.ach_count(), Profile.ACH.size()]), 16, "HeaderLabel"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 8)
	for id in Profile.ACH:
		var a: Dictionary = Profile.ACH[id]
		var got: bool = Profile.has(id)
		var cell := PanelContainer.new()
		cell.theme_type_variation = "ChipPanel"
		cell.custom_minimum_size = Vector2(430, 60)
		cell.modulate = Color.WHITE if got else Color(1, 1, 1, 0.42)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 10)
		var ic := TextureRect.new()
		ic.texture = _icon_tex(String(a.icon))
		ic.custom_minimum_size = Vector2(44, 44)
		ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		var vb := _vbox(0)
		var t := _ink(L.t(a.n) + ("" if got else L.t("  (закрыто)")), 17, "TitleLabel")
		t.custom_minimum_size.x = 340
		var dsc := _ink(String(a.d), 14, "MutedLabel")
		dsc.custom_minimum_size.x = 340
		vb.add_child(t); vb.add_child(dsc)
		hb.add_child(ic); hb.add_child(vb)
		cell.add_child(hb)
		grid.add_child(cell)
	list.add_child(grid)
	# оформление стола
	list.add_child(_ink(L.t("ОФОРМЛЕНИЕ СТОЛА"), 16, "HeaderLabel"))
	var th := HFlowContainer.new()
	th.add_theme_constant_override("h_separation", 8)
	th.add_theme_constant_override("v_separation", 8)
	var cur_th: String = String(pd.get("theme", "stone"))
	for id in Profile.THEMES:
		var tdef: Dictionary = Profile.THEMES[id]
		var open: bool = Profile.theme_open(id)
		var sub: String = L.t("выбрано") if id == cur_th else ("" if open else L.f("откроет: «%s»", Profile.ACH[tdef.need].n))
		var b := _tile(String(tdef.n), sub, "set_theme", id, "GoldButton" if id == cur_th else ("BlueButton" if open else ""), 210, 64)
		b.disabled = not open
		var sw := ColorRect.new()
		sw.color = Color(0.45, 0.45, 0.47) * tdef.felt
		sw.custom_minimum_size = Vector2(14, 14)
		sw.position = Vector2(8, 8)
		sw.size = Vector2(14, 14)
		sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(sw)
		th.add_child(b)
	list.add_child(th)
	# история
	var hist: Array = pd.history
	if not hist.is_empty():
		list.add_child(_ink(L.t("ПОСЛЕДНИЕ ПАРТИИ"), 16, "HeaderLabel"))
		for h in hist.slice(0, 10):
			var when := Time.get_datetime_string_from_unix_time(int(h.t) + int(Time.get_time_zone_from_system().bias) * 60).replace("T", " ").substr(0, 16)
			var what: String = (L.f("Сеть, место %d из %d", [int(h.place), int(h.players)])) if h.mode == "net" else (L.f("Бот «%s»", Data.DIFFN.get(String(h.diff), "?")))
			var res: String = {"win": L.t("победа"), "lose": L.t("поражение"), "draw": L.t("ничья")}.get(String(h.result), "")
			list.add_child(_ink(L.f("%s · %s · %s · %d раундов · лучшая рука: %s", [when, what, res, int(h.rounds), Data.HANDS.get(String(h.hand), Data.HANDS.high).n]), 15))
	v.add_child(sc)
	v.set_meta("title", true)
	hud.show_overlay(v)

# ---------------- итоги партии с графиками ----------------

## Графики и цифры партии g (Profile.cur/last). back — действие кнопки «Назад» ("" — без кнопки).
func _stats_block(g: Dictionary) -> Control:
	var v := _vbox(8)
	var rounds: Array = g.get("rounds", [])
	if rounds.is_empty():
		v.add_child(_ink(L.t("Статистики пока нет — сыграйте партию."), 17))
		return v
	var hp: Array = rounds.map(func(r): return float(r.hp))
	var ehp: Array = rounds.map(func(r): return float(r.ehp))
	var gold: Array = rounds.map(func(r): return float(r.gold))
	var lvl: Array = rounds.map(func(r): return float(r.level) * 5.0)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var c1 := LineChart.new().setup(L.t("Очки здоровья по раундам"), [
		{"name": L.t("Вы"), "color": Color("5fd07a"), "values": hp},
		{"name": L.t("Соперник") if String(g.get("mode", "")) != "net" else L.t("Ваш соперник"), "color": Color("e0685a"), "values": ehp}], 100.0 if hp.max() <= 100 and ehp.max() <= 100 else -1.0)
	var c2 := LineChart.new().setup(L.t("Золото и уровень"), [
		{"name": L.t("Золото"), "color": Color("f3cf73"), "values": gold, "bars": true},
		{"name": L.t("Уровень ×5"), "color": Color("8fb8ff"), "values": lvl}])
	c1.custom_minimum_size = Vector2(450, 210)
	c2.custom_minimum_size = Vector2(450, 210)
	row.add_child(c1); row.add_child(c2)
	v.add_child(row)
	var wins := rounds.filter(func(r): return r.outcome == "win").size()
	var losses := rounds.filter(func(r): return r.outcome == "lose").size()
	var dealt := 0
	var taken := 0
	for r in rounds:
		dealt += int(r.dmg_e)
		taken += int(r.dmg_p)
	var txt := L.t("Раундов: %d · побед %d, поражений %d · лучшая серия: %d · урон соперникам: %d ОЗ, вам: %d ОЗ\nЛучшая рука: %s") % [
		rounds.size(), wins, losses, int(g.get("max_streak", 0)), dealt, taken, Data.HANDS.get(String(g.get("best_hand", "high")), Data.HANDS.high).n]
	if int(g.get("monsters", 0)) > 0:
		txt += L.f(" · Стражей повержено: %d", int(g.monsters))
	var augs: Array = g.get("augs", [])
	if not augs.is_empty():
		txt += L.t("\nАугменты: ") + ", ".join(augs.map(func(a): return String(Data.AUGS[a].n) if Data.AUGS.has(a) else String(a)))
	var dmg: Dictionary = g.get("dmg", {})
	if not dmg.is_empty():
		var ids: Array = dmg.keys()
		ids.sort_custom(func(a, b): return int(dmg[a]) > int(dmg[b]))
		txt += L.t("\nБольше всех урона: ") + ", ".join(ids.slice(0, 3).map(func(id): return L.f("%s — %d", [Data.HEROES[id].n if Data.HEROES.has(id) else id, int(dmg[id])])))
	v.add_child(_ink(txt, 16))
	return v

func _show_stats(g: Dictionary, back := "menu") -> void:
	var v := _vbox(10)
	v.add_child(_ink(L.t("Итоги партии"), 34, "TitleLabel"))
	v.add_child(_stats_block(g))
	v.add_child(_button(L.t("Назад"), back, null, "GoldButton"))
	v.set_meta("menu_page", true)
	hud.show_overlay(v)

# ---------------- головоломки ----------------
var _puzzle_i := 0

func _show_puzzles() -> void:
	var v := _vbox(10)
	v.add_child(_ink(L.t("Головоломки"), 36, "TitleLabel"))
	v.add_child(_ink(L.t("Готовый расклад: выберите героев, расставьте по линиям, наденьте усиления и выиграйте бой. Магазина нет. Бой каждый раз идёт одинаково — ищите правильную расстановку."), 16, "MutedLabel"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 10)
	for i in Puzzles.count():
		var p: Dictionary = Puzzles.get_p(i)
		var done: bool = Profile.puzzle_solved(str(i))
		grid.add_child(_tile(L.f("%d. %s", [i + 1, p.n]), L.t("решено ✓") if done else L.f("поле: %d героя", Puzzles.cap(p)) if Puzzles.cap(p) < 5 else L.t("поле: 5 героев"), "puzzle", i, "GoldButton" if done else "", 330, 66))
	v.add_child(grid)
	v.add_child(_button(L.t("Назад"), "menu"))
	v.set_meta("title", true)
	hud.show_overlay(v)

func _start_puzzle(i: int) -> void:
	if i >= Puzzles.count():
		_show_puzzles()
		return
	_puzzle_i = i
	var p: Dictionary = Puzzles.get_p(i)
	hud.reset_hp()
	Sfx.music("game")
	for k in cards:
		cards[k].queue_free()
	cards.clear()
	Rules.next_uid_value = 1
	m = Match.new(int(p.seed), false)
	m.new_game("normal")
	m.puzzle = true
	m.puzzle_seed = int(p.seed)
	m.round_n = int(p.round)
	m.p.level = int(p.level)
	m.p.xp = 0
	m.p.gold = 0
	m.p.board = [null, null, null, null, null]
	var bench: Array = []
	bench.resize(Data.BENCH_SIZE)
	for j in (p.units as Array).size():
		bench[j] = Rules.new_unit(String(p.units[j][0]), int(p.units[j][1]))
	m.p.bench = bench
	m.p.hand = (p.items as Array).duplicate()
	if p.has("augs"):
		m.p.augs = (p.augs as Array).duplicate()
	m.ai.board = Puzzles.enemy_board(p)
	m.ai.name = L.t("Страж арены") if p.has("monster") else L.f("Головоломка %d", (i + 1))
	m.ai.monster = p.has("monster")
	m.shop = [null, null, null, null, null]
	m.magic_shop = [null, null]
	m.free_roll = 0
	sel_uid = -1; hand_sel = -1
	hud.clear_log()
	_sync_all()
	hud.toast(L.f("Головоломка: %s", p.n), "good")
	var v := _vbox(10)
	v.add_child(_ink(L.f("%d. %s", [i + 1, p.n]), 34, "TitleLabel"))
	v.add_child(_ink(String(p.d), 18))
	v.add_child(_ink(L.f("Поставьте до %d героев со скамьи на линии%s и нажмите «В бой!». Наведите на карту врага, чтобы узнать её способность.", [Puzzles.cap(p), (L.t(", наденьте усиление из руки (клик по карте магии, затем по герою)") if not (p.items as Array).is_empty() else "")]), 16, "MutedLabel"))
	v.add_child(_button(L.t("Начать"), "close", null, "GoldButton"))
	hud.show_overlay(v)

func _puzzle_done(res: Dictionary) -> void:
	for k in cards:
		(cards[k] as Card3D).reset_pose()
	var win: bool = String(res.get("outcome", "")) == "win"
	Sfx.play("win" if win else "lose")
	if win:
		Profile.solve_puzzle(str(_puzzle_i), Puzzles.count())
	var v := _vbox(10)
	var t := _ink(L.t("Решено!") if win else (L.t("Ничья — почти!") if String(res.outcome) == "draw" else L.t("Не вышло")), 42, "TitleLabel")
	t.add_theme_color_override("font_color", Color("2f7a3a") if win else Color("9a2b22"))
	v.add_child(t)
	v.add_child(_ink(L.f("Головоломка %d из %d решена. Решено всего: %d.", [_puzzle_i + 1, Puzzles.count(), (Profile.data.puzzles as Dictionary).size()]) if win
		else L.t("Попробуйте других героев или другие линии: бой всегда идёт одинаково, значит, всё решает расстановка."), 18))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.add_child(_button(L.t("Ещё раз"), "puzzle_retry", null, "" if win else "GoldButton"))
	if _puzzle_i + 1 < Puzzles.count():
		row.add_child(_button(L.t("Следующая"), "puzzle_next", null, "GoldButton" if win else ""))
	row.add_child(_button(L.t("Все головоломки"), "puzzles"))
	row.add_child(_button(L.t("Главное меню"), "menu"))
	v.add_child(row)
	hud.show_overlay(v)

## «Играть»: три способа сетевой игры.
func _show_friends() -> void:
	var v := _page(L.t("Играть"), L.t("С друзьями или с людьми через интернет. До 8 игроков за столом, пустые места занимают боты. Каждый раунд — бой с одним из соперников; последний выживший забирает банк."))
	v.add_child(_tile(L.t("Быстрая игра"), L.t("подбор соперников через интернет — без кода"), "net", "quick", "GoldButton", 620, 80))
	v.add_child(_tile(L.t("Онлайн по коду"), L.t("создайте стол и пришлите другу 6 букв"), "net", "online", "", 620, 80))
	if Net.has_method("lan_supported") and Net.lan_supported():
		v.add_child(_tile(L.t("По локальной сети"), L.t("все в одной Wi-Fi сети"), "net", "lan", "", 620, 80))
	v.add_child(_back("menu"))
	v.set_meta("title", true)
	hud.show_overlay(v)

## Автотест 2.8.0 (окно за экраном): меню, «Играть», профиль, головоломка (решение перебором), итоги с графиками.
func _v28test(args: PackedStringArray) -> void:
	var dir := ""
	for a in args:
		if a.begins_with("--vdir="): dir = a.substr(7)
	var fails: Array = []
	var chk := func(c: bool, msg: String):
		print(("  ok " if c else "  FAIL ") + msg)
		if not c: fails.append(msg)
	var shot := func(n: String):
		await get_tree().create_timer(0.6).timeout
		if dir != "":
			get_viewport().get_texture().get_image().save_png("%s/%s.png" % [dir, n])
	await get_tree().create_timer(1.0).timeout
	_show_start()
	await shot.call("m1_start")
	chk.call(hud.overlay.visible, L.t("главное меню открыто"))
	_on_act("play_menu", null)
	await shot.call("m2_play")
	_on_act("friends", null)
	await shot.call("m3_friends")
	# профиль: фиктивная партия для графиков
	Profile.start_game("solo", "shark")
	for r in 9:
		Profile.cur.rounds.append({"r": r + 1, "hp": 100 - r * 6, "ehp": 100 - r * 9, "gold": 4 + r * 3 % 11, "level": 2 + r / 2, "hand": "pair",
			"outcome": "win" if r % 3 else "lose", "dmg_p": 6, "dmg_e": 9, "monster": false, "opp": ""})
	Profile.cur.dmg = {"reaper": 1520, "countess": 980, "cutpurse": 300}
	Profile.cur.augs = ["glass", "marked"]
	Profile.end_game("win")
	chk.call(Profile.has("first_win") and Profile.has("win_shark"), L.t("достижения за победу над Шулером открыты"))
	chk.call(Profile.theme_open("royal"), L.t("оформление «Золото королей» открыто"))
	_on_act("set_theme", "royal")
	_on_act("profile", null)
	await shot.call("m4_profile")
	_on_act("last_stats", null)
	await shot.call("m5_stats")
	# головоломка 1: ставим найденное перебором решение и играем бой
	_on_act("puzzles", null)
	await shot.call("m6_puzzles")
	var sol: Dictionary = Puzzles.solve(Puzzles.get_p(0), 600)
	chk.call(not (sol.example as Array).is_empty(), L.t("у головоломки 1 есть решение"))
	_on_act("puzzle", 0)
	await get_tree().process_frame
	hud.show_overlay(null)
	for lane in 5:
		var e = sol.example[lane]
		if e == null: continue
		for bi in (m.p.bench as Array).size():
			var u = m.p.bench[bi]
			if u != null and String(u.id) == String(e.id):
				m.move("bench", bi, "board", lane)
				break
	_sync_all()
	await shot.call("m7_puzzle")
	skip_battle = true
	await _fight()
	await get_tree().create_timer(0.5).timeout
	chk.call(Profile.puzzle_solved("0"), L.t("головоломка 1 решена"))
	await shot.call("m8_solved")
	print("V28TEST ", "OK" if fails.is_empty() else "FAIL " + str(fails))
	get_tree().quit()

# =================== показательный бой за главным меню (2.8.1) ===================
## В виде «кино» на столе стоят две случайные пятёрки героев и сражаются по кругу, без звуков боя
## и без записи в профиль. Нажатие «Играть», «Продолжить» и т. п. сначала дожидается остановки боя.
signal attract_finished
const ATTRACT_BREAK := ["start", "continue", "tutorial", "puzzle", "net"]
var _attract := false
var _attract_stop := false
var _idle_m: Match            # заглушка-партия при запуске: её можно заменить показательной

func _attract_ok() -> bool:
	if not hud.title_mode or _menu_style() != 2 or (net_game != null and (net_game.started or net_game.view == "play")):
		return false
	var args := OS.get_cmdline_user_args()
	if not args.is_empty() and not args.has("--attract"):
		return false   # автотесты: стол не трогаем
	return m == _idle_m or m.phase == "over" or m.has_meta("attract")

func _attract_loop() -> void:
	if _attract or not _attract_ok():
		return
	_attract = true
	_attract_stop = false
	Sfx.quiet = true
	Card3D.quiet_text = true
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	while not _attract_stop and hud.title_mode:
		_attract_setup(rng)
		await get_tree().create_timer(2.2).timeout
		if _attract_stop or not hud.title_mode:
			break
		var b = m.start_battle()
		await _play_battle(b, "home")
		if _attract_stop or not hud.title_mode:
			break
		await get_tree().create_timer(2.5).timeout
	Sfx.quiet = false
	Card3D.quiet_text = false
	skip_battle = false
	_attract = false
	# остановили ради другого экрана меню — убрать показательные карты со стола (новая партия поставит свои)
	if m.has_meta("attract"):
		m = _idle_m
		_sync_all(false)
	attract_finished.emit()

func _attract_halt() -> void:
	_attract_stop = true
	skip_battle = true
	if _attract:
		await attract_finished

func _attract_setup(rng: RandomNumberGenerator) -> void:
	var pool: Array = []
	for id in Data.HEROES:
		if not String(id).begins_with("m_") and Data.class_of(id) != "":
			pool.append(id)
	var dm := Match.new(rng.randi())
	dm.new_game("normal")
	dm.set_meta("attract", true)
	dm.round_n = 9
	dm.p.level = 5
	dm.ai.level = 5
	for side in [dm.p, dm.ai]:
		var ids := pool.duplicate()
		for i in 5:
			var id: String = ids.pop_at(rng.randi_range(0, ids.size() - 1))
			side.board[i] = Rules.new_unit(id, 2 if rng.randf() < 0.35 else 1)
		for i in side.bench.size():
			side.bench[i] = null
	dm.p.hand = []
	m = dm
	_sync_all(true)

## Автотест: показательный бой за меню останавливается, когда игрок начинает партию (нужен --attract).
func _attracttest() -> void:
	settings.menu_style = 2
	_show_start()
	await get_tree().create_timer(6.0).timeout
	var running := _attract and in_battle
	var dmg0: int = (Profile.cur.get("dmg", {}) as Dictionary).size() if Profile.cur.has("dmg") else 0
	_on_act("start", "normal")
	await get_tree().create_timer(3.0).timeout
	var ok := running and not _attract and not in_battle and not hud.title_mode and m.phase == "shop" \
		and not m.has_meta("attract") and not Sfx.quiet and not Card3D.quiet_text and table.view == "play" \
		and Rules.board_count(m.p) == 0 and m.round_n == 1
	print("ATTRACTTEST running=", running, " attract=", _attract, " in_battle=", in_battle, " title=", hud.title_mode,
		" phase=", m.phase, " round=", m.round_n, " view=", table.view, " dmg0=", dmg0, " ", "OK" if ok else "FAIL")
	get_tree().quit()

## 2.9.0: смена языка на лету — таблица перевода, запасные шрифты иероглифов, лица карт и экран настроек.
func _set_lang(code: String, show_settings := true) -> void:
	L.set_lang(code)
	CardFaces.apply_lang()
	if is_instance_valid(table) and table.has_method("refresh_faces"):
		table.refresh_faces()
	_sync_all(false)
	if show_settings:
		_show_settings()
	elif hud.overlay.visible and hud.title_mode:
		_show_start()

## 2.9.0, тест перевода: обходит экраны и печатает надписи, где на экране осталась кириллица.
## Запуск: -- --lang=en --cyrcheck [--demo]  → строки «CYR: …», в конце «CYRCHECK n».
func _cyrcheck(args: PackedStringArray) -> void:
	var found := {}
	await get_tree().create_timer(0.8).timeout
	for a in args:
		if a.begins_with("--switch="):
			_on_act("settings", null)
			await get_tree().process_frame
			_on_act("set_lang", a.substr(9))
			await get_tree().create_timer(0.3).timeout
	var pages: Array = [["menu", null], ["play_menu", null], ["friends", null], ["net", "lan"], ["net", "online"], ["settings", null], ["codex", null], ["rules", null], ["profile", null], ["puzzles", null], ["stats", null]]
	if "--demo" in args:
		pages = [["close", null]]
	for pg in pages:
		if pg[0] == "net" and net_game:
			net_game.queue_free()
		_on_act(pg[0], pg[1])
		await get_tree().create_timer(0.5).timeout
		_cyr_walk(get_tree().root, found, String(pg[0]))
	if "--demo" in args:
		# подсказки к картам магазина, скамьи и поля
		for c in get_tree().get_nodes_in_group("cards"):
			if c.has_method("tip_text"):
				_cyr_add(String(c.tip_text()), "tip", found)
	for k in found:
		print("CYR: [", found[k], "] ", String(k).replace("\n", " ⏎ ").left(140))
	print("CYRCHECK ", found.size())
	get_tree().quit()

func _cyr_add(s: String, where: String, found: Dictionary) -> void:
	var re := RegEx.create_from_string("[А-Яа-яЁё]")
	if s != "" and re.search(s) != null and not s in L.LANGS.values():
		found[s] = where

func _cyr_walk(n: Node, found: Dictionary, where: String) -> void:
	if n is CanvasItem and not (n as CanvasItem).is_visible_in_tree() and not n.get_parent() is SubViewport:
		return
	if n is Label or n is Button or n is RichTextLabel or n is Label3D:
		var t: String = n.get("text")
		_cyr_add(String(n.atr(t)) if n.can_auto_translate() else t, where, found)
	if n is Control and (n as Control).tooltip_text != "":
		_cyr_add(String(n.atr((n as Control).tooltip_text)), where + "/tip", found)
	for c in n.get_children():
		_cyr_walk(c, found, where)

## Сборка 1: «Авторы» — чужие материалы и их лицензии (CC BY требует указывать авторов иконок в игре).
## Адреса — просто текст, без ссылок (на Яндекс Играх ссылки на внешние сайты запрещены).
func _show_credits() -> void:
	var v := _vbox(10)
	v.add_child(_ink(L.t("Авторы"), 34, "TitleLabel"))
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(760, 480)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var list := _vbox(12)
	sc.add_child(list)
	var lines := [
		L.t("Графика, музыка и звуки созданы для игры."),
		L.f("Иконки героев и магии — game-icons.net, лицензия CC BY 3.0 (creativecommons.org/licenses/by/3.0). Авторы: %s. Иконки перекрашены и дорисованы.", "Carl Olsen, Caro Asercion, Cathelineau, DarkZaitzev, Delapouite, Lorc, Sbed, Skoll, Willdabeast"),
		L.f("Шрифты — %s, лицензия SIL Open Font License 1.1.", "Yeseva One (Jovanny Lemonad), Nunito (Vernon Adams), Noto Sans SC / JP / KR (Google, Adobe), Philosopher (Alexei Vanyashin), Rubik (Hubert & Fischer)"),
		L.t("Камера — Phantom Camera (Marcus Skov), лицензия MIT."),
		L.t("Движок — Godot Engine, лицензия MIT:"),
	]
	for s in lines:
		var l := _ink(s, 16)
		l.custom_minimum_size.x = 720
		list.add_child(l)
	var lic := _ink(Engine.get_license_text(), 12, "MutedLabel")
	lic.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	lic.custom_minimum_size.x = 720
	list.add_child(lic)
	v.add_child(sc)
	v.add_child(_button(L.t("Назад"), "settings", null, "GoldButton"))
	v.set_meta("menu_page", true)
	hud.show_overlay(v)

## Сборка 1: обложки для площадок (не скриншот: веер карт на камне + логотип). -- --coverart=папка [--lang=xx]
## Размеры: Яндекс — обложка 800×470 и большая 1560×520, значок 512; itch.io — обложка 630×500.
func _coverart(dir: String) -> void:
	hud.visible = false
	var ids := ["frostdragon", "vampire", "phoenix", "blackknight", "archangel", "crimsonwitch", "shadowmaster"]
	for id in ids:
		CardFaces.face(id, 3)
	await get_tree().create_timer(0.5).timeout
	while CardFaces._busy:
		await get_tree().process_frame
	await get_tree().create_timer(0.3).timeout
	for sz in [Vector2i(800, 470), Vector2i(1560, 520), Vector2i(630, 500)]:
		var vp := SubViewport.new()
		vp.size = sz
		vp.transparent_bg = false
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		add_child(vp)
		var root := Control.new()
		root.size = Vector2(sz)
		vp.add_child(root)
		var bg := TextureRect.new()
		bg.texture = UiTheme.icon("bg_wall")
		bg.size = Vector2(sz)
		bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		bg.modulate = Color(0.55, 0.58, 0.68)
		root.add_child(bg)
		# виньетка снизу и по краям
		var shade := ColorRect.new()
		shade.size = Vector2(sz)
		shade.color = Color(0.02, 0.02, 0.05, 0.35)
		root.add_child(shade)
		var h := float(sz.y)
		var wide := float(sz.x) / h > 2.2
		var n := 7 if wide else 5
		var ch := h * (0.62 if wide else 0.5)
		var cw := ch * 0.714
		var cx := float(sz.x) * 0.5
		var base_y := h * (0.98 if wide else 0.97)
		var spread := cw * (0.78 if wide else 0.62)
		for i in n:
			var k := float(i) - float(n - 1) / 2.0
			var c := TextureRect.new()
			c.texture = CardFaces.face(ids[(i + (0 if n == 7 else 1)) % ids.size()], 3)
			c.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			c.size = Vector2(cw, ch)
			c.pivot_offset = Vector2(cw / 2, ch)
			c.position = Vector2(cx + k * spread - cw / 2, base_y - ch + absf(k) * h * 0.035)
			c.rotation = deg_to_rad(k * 7.0)
			root.add_child(c)
		var lg := _menu_logo(h * 1.15 * (1.5 if wide else 1.0) , h * (0.42 if wide else 0.4))
		lg.position = Vector2((float(sz.x) - lg.custom_minimum_size.x) / 2, h * 0.03)
		lg.size = lg.custom_minimum_size
		root.add_child(lg)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		vp.get_texture().get_image().save_png("%s/cover_%dx%d_%s.png" % [dir, sz.x, sz.y, L.lang])
		vp.queue_free()
	print("COVERART OK")
	get_tree().quit()
