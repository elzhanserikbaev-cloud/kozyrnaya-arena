extends Node
## Профиль игрока (автозагрузка Profile, 2.8.0): статистика, достижения, оформление стола, история партий.
## Хранится в user://profile.json. Запуски с параметрами (автотесты) профиль не сохраняют,
## кроме --profile=<путь> (тогда пишут в этот файл).
##
## Текущая партия — cur: {mode:"solo"|"net"|"puzzle", diff, t, rounds:[…], dmg:{id:урон}, …}.
## Раунд: {r, hp, ehp, gold, level, hand, outcome, dmg_p, dmg_e, monster, opp}.

signal unlocked(id: String)

const PATH := "user://profile.json"
const HISTORY_MAX := 20

## Достижения по порядку показа. icon — ключ магии (портрет) или значок интерфейса ("ui:coin").
const ACH: Dictionary = {
	"first_win": {"n": "Первый банк", "d": "Выиграть партию против ботов.", "icon": "ui:coin"},
	"games10": {"n": "Завсегдатай", "d": "Сыграть 10 партий.", "icon": "orb"},
	"win_hard": {"n": "Тяжёлый случай", "d": "Победить «Тяжёлого» соперника.", "icon": "sword"},
	"win_shark": {"n": "Шулера не обманешь", "d": "Победить «Шулера».", "icon": "joker"},
	"comeback": {"n": "Камбэк", "d": "Выиграть партию, побывав на 15 ОЗ или ниже.", "icon": "revive"},
	"flawless": {"n": "Без царапины", "d": "Выиграть партию, сохранив 70 ОЗ и больше.", "icon": "bless"},
	"full": {"n": "Полный дом", "d": "Выйти в бой с фулл-хаусом.", "icon": "chain"},
	"sflush": {"n": "Стрит-флеш", "d": "Выйти в бой со стрит-флешем.", "icon": "meteor"},
	"royal": {"n": "Королевская кровь", "d": "Выйти в бой с роял-флешем.", "icon": "rage"},
	"three_star": {"n": "Золотая рамка", "d": "Собрать героя ★★★.", "icon": "feather"},
	"legend3": {"n": "Пробуждение", "d": "Пробудить легенду до ★★★.", "icon": "surge"},
	"slayer": {"n": "Истребитель Стражей", "d": "Победить 3 Стражей арены за одну партию.", "icon": "guillotine"},
	"streak5": {"n": "На волне", "d": "Выиграть 5 раундов подряд.", "icon": "fireball"},
	"allin_win": {"n": "Всё на кон", "d": "Выиграть раунд, пойдя ва-банк.", "icon": "pact"},
	"class_master": {"n": "Мастер класса", "d": "Выйти в бой с союзом класса 2-го уровня.", "icon": "armor"},
	"elem_master": {"n": "Сила стихии", "d": "Выйти в бой с союзом стихии 2-го уровня.", "icon": "freeze"},
	"feeder": {"n": "Ненасытный", "d": "Скормить одному герою 2 карты.", "icon": "fang"},
	"net_win": {"n": "Король стола", "d": "Занять 1-е место в сетевой игре.", "icon": "thorns"},
	"puzzler": {"n": "Головоломщик", "d": "Решить 5 головоломок.", "icon": "curse"},
	"puzzles_all": {"n": "Гроссмейстер", "d": "Решить все головоломки.", "icon": "venom"},
}

## Оформление стола: сукно (множитель цвета) и латунная вставка. need — достижение, которое его открывает.
const THEMES: Dictionary = {
	"stone": {"n": "Камень арены", "felt": Color(1, 1, 1), "inlay": Color("b89350"), "need": ""},
	"emerald": {"n": "Изумрудное сукно", "felt": Color(0.62, 0.98, 0.74), "inlay": Color("c9a45a"), "need": "first_win"},
	"crimson": {"n": "Багровый бархат", "felt": Color(1.08, 0.58, 0.56), "inlay": Color("d8b060"), "need": "win_hard"},
	"silver": {"n": "Лунное серебро", "felt": Color(0.82, 0.9, 1.12), "inlay": Color("c8d0dc"), "need": "comeback"},
	"midnight": {"n": "Полночь", "felt": Color(0.56, 0.56, 0.9), "inlay": Color("8f7ad8"), "need": "slayer"},
	"royal": {"n": "Золото королей", "felt": Color(1.15, 0.98, 0.62), "inlay": Color("ffd36a"), "need": "win_shark"},
}

var data: Dictionary = {}
var cur: Dictionary = {}
var persist := true
var path := PATH

func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	persist = args.is_empty()
	for a in args:
		if a.begins_with("--profile="):
			path = a.substr(10)
			persist = true
	load_profile()

func _blank() -> Dictionary:
	return {"v": 1, "games": 0, "wins": 0, "best_round": 0, "rounds": 0, "by_diff": {}, "hands": {}, "net_games": 0, "net_wins": 0,
		"ach": {}, "theme": "stone", "history": [], "last": {}, "puzzles": {}}

func load_profile() -> void:
	data = _blank()
	if not FileAccess.file_exists(path):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(path))
	if j is Dictionary:
		for k in data:
			if j.has(k) and typeof(j[k]) == typeof(data[k]):
				data[k] = j[k]

func save() -> void:
	if not persist:
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(data))

# ---------------- достижения ----------------

func has(id: String) -> bool:
	return (data.ach as Dictionary).has(id)

## Открыть достижение; true — если оно новое.
func unlock(id: String) -> bool:
	if not ACH.has(id) or has(id):
		return false
	data.ach[id] = int(Time.get_unix_time_from_system())
	save()
	unlocked.emit(id)
	return true

func ach_count() -> int:
	return (data.ach as Dictionary).size()

# ---------------- оформление ----------------

func theme_open(id: String) -> bool:
	if not THEMES.has(id):
		return false
	var need: String = THEMES[id].need
	return need == "" or has(need)

func theme() -> Dictionary:
	var id: String = String(data.get("theme", "stone"))
	if not theme_open(id):
		id = "stone"
	return THEMES[id]

func set_theme(id: String) -> bool:
	if not theme_open(id):
		return false
	data.theme = id
	save()
	return true

# ---------------- партия ----------------

func start_game(mode: String, diff: String = "") -> void:
	cur = {"mode": mode, "diff": diff, "t": int(Time.get_unix_time_from_system()), "rounds": [], "dmg": {}, "min_hp": 100,
		"max_streak": 0, "best_hand": "high", "monsters": 0, "augs": []}

func add_damage(id: String, amount: int) -> void:
	if cur.is_empty() or amount <= 0:
		return
	cur.dmg[id] = int(cur.dmg.get(id, 0)) + amount

## Итог раунда. side — сторона игрока (Match.p), board_hand — рука его отряда в бою, res — итог раунда (Match.finish_battle или от ведущего).
func record_round(side: Dictionary, ehp: int, res: Dictionary, round_n: int, opp_name: String = "") -> void:
	if cur.is_empty():
		start_game("solo")
	var board: Array = Rules.board_units(side)
	var augs: Array = Rules.augs_of(side)
	var ti: Dictionary = Rules.team_info(board, augs)
	var hand: String = String(ti.hand)
	cur.rounds.append({"r": round_n, "hp": int(side.hp), "ehp": ehp, "gold": int(side.gold), "level": int(side.level), "hand": hand,
		"outcome": String(res.get("outcome", "draw")), "dmg_p": int(res.get("dmg_p", 0)), "dmg_e": int(res.get("dmg_e", 0)),
		"monster": bool(res.get("monster", false)), "opp": opp_name})
	cur.min_hp = mini(int(cur.min_hp), int(side.hp))
	cur.max_streak = maxi(int(cur.max_streak), int(side.streak))
	cur.augs = augs.duplicate()
	if Data.HAND_ORDER.find(hand) > Data.HAND_ORDER.find(String(cur.best_hand)):
		cur.best_hand = hand
	if not board.is_empty():
		data.hands[hand] = int(data.hands.get(hand, 0)) + 1
	if cur.mode == "puzzle":
		return   # в головоломках расклад готовый — достижения за руки не даём
	# достижения раунда
	if hand == "full": unlock("full")
	if hand == "sflush": unlock("sflush")
	if hand == "royal": unlock("royal")
	for s in ti.tl.lv:
		if int(ti.tl.lv[s]) >= 2: unlock("elem_master")
	for c in ti.cl.lv:
		if int(ti.cl.lv[c]) >= 2: unlock("class_master")
	for u in Rules.all_units(side):
		if int(u.star) >= 3:
			unlock("legend3" if Data.is_legend(String(u.id)) else "three_star")
		if int(Rules.fed_of(u).get("n", 0)) >= 2:
			unlock("feeder")
	if int(side.streak) >= 5: unlock("streak5")
	if String(res.get("outcome", "")) == "win":
		if bool(side.get("allin", false)): unlock("allin_win")
		if bool(res.get("monster", false)):
			cur.monsters = int(cur.monsters) + 1
			if int(cur.monsters) >= 3: unlock("slayer")

## Конец партии: result "win"|"lose"|"draw", place — место в сетевой игре (0 — соло).
func end_game(result: String, place: int = 0, players: int = 2) -> void:
	if cur.is_empty():
		return
	cur.result = result
	cur.place = place
	cur.players = players
	var rounds: int = (cur.rounds as Array).size()
	if cur.mode == "solo":
		data.games = int(data.games) + 1
		if result == "win":
			data.wins = int(data.wins) + 1
		var bd: Dictionary = data.by_diff.get(cur.diff, {"games": 0, "wins": 0})
		bd.games = int(bd.games) + 1
		if result == "win":
			bd.wins = int(bd.wins) + 1
		data.by_diff[cur.diff] = bd
	elif cur.mode == "net":
		data.net_games = int(data.net_games) + 1
		if place == 1:
			data.net_wins = int(data.net_wins) + 1
	data.rounds = int(data.rounds) + rounds
	data.best_round = maxi(int(data.best_round), rounds)
	data.last = cur.duplicate(true)
	(data.history as Array).push_front({"t": cur.t, "mode": cur.mode, "diff": cur.diff, "result": result, "rounds": rounds, "place": place,
		"players": players, "hp": int(cur.rounds[-1].hp) if rounds > 0 else 0, "hand": cur.best_hand})
	if (data.history as Array).size() > HISTORY_MAX:
		data.history = (data.history as Array).slice(0, HISTORY_MAX)
	if int(data.games) + int(data.net_games) >= 10: unlock("games10")
	if cur.mode == "solo" and result == "win":
		unlock("first_win")
		if cur.diff == "hard": unlock("win_hard")
		if cur.diff == "shark": unlock("win_shark")
		if int(cur.min_hp) <= 15: unlock("comeback")
		if rounds > 0 and int(cur.rounds[-1].hp) >= 70: unlock("flawless")
	if cur.mode == "net" and place == 1:
		unlock("net_win")
	cur = {}
	save()

# ---------------- головоломки ----------------

func puzzle_solved(id: String) -> bool:
	return (data.puzzles as Dictionary).has(id)

func solve_puzzle(id: String, total: int) -> void:
	data.puzzles[id] = true
	save()
	if (data.puzzles as Dictionary).size() >= 5: unlock("puzzler")
	if (data.puzzles as Dictionary).size() >= total: unlock("puzzles_all")
