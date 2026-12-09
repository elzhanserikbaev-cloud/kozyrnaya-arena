class_name Puzzles
extends RefCounted
## Головоломки (2.8.0): готовый расклад — выберите героев, расставьте по линиям, наденьте усиления и выиграйте бой.
## Магазина нет, золота нет. Бой детерминирован (seed головоломки), поэтому у каждой есть проверенное решение:
## tests/test_extras.gd test_puzzles перебирает расстановки и проверяет, что решение есть, а «в лоб» (первые карты
## на первые линии) — проигрыш.
##
## Формат: {n, d, level, round, seed, units:[[id, star]], items:[ключ усиления], enemy:[5 × [id, star, items?] | null], augs?, monster?}

const LIST: Array = [
	{"n": "Пара решает", "d": "На поле помещаются 3 героя. Соберите покерную руку — даже пара даёт +6% АТК, а два героя одного класса усиливают друг друга.",
		"level": 2, "round": 3, "seed": 1101,
		"units": [["gargoyle", 1], ["cutpurse", 1], ["leech", 1], ["crossbow", 1], ["duelist", 1]], "items": [],
		"enemy": [null, ["halberdier", 1], ["vampire", 1], ["bogwitch", 1], null]},
	{"n": "Танк в центр", "d": "Враги бьют по соседним линиям. Кто примет удар на себя, а кого лучше спрятать с краю?",
		"level": 3, "round": 5, "seed": 2202,
		"units": [["gargoyle", 1], ["nun", 2], ["crossbow", 2], ["poisoner", 1], ["cardsharp", 1]], "items": ["armor"],
		"enemy": [null, ["duelist", 2], ["guildmaster", 1], ["gravedigger", 2], null]},
	{"n": "Стрит из ничего", "d": "Пять героев подряд по рангам — стрит: +12% АТК, +8% ОЗ и 30% маны на старте. Найдите пять рангов подряд.",
		"level": 4, "round": 6, "seed": 3303,
		"units": [["cardsharp", 1], ["gravedigger", 1], ["vampire", 1], ["nighthunter", 1], ["executioner", 1], ["shadowmaster", 1], ["plaguedoc", 1]], "items": [],
		"enemy": [["leech", 1], ["inquisitor", 1], ["blackknight", 1], ["poisoner", 1], ["cultist", 1]]},
	{"n": "Ледяной флеш", "d": "Пять разных героев одной стихии — флеш, а заодно и союз Льда 2-го уровня (+30% к шансу крита).",
		"level": 4, "round": 7, "seed": 4404,
		"units": [["cutpurse", 1], ["cardsharp", 1], ["duelist", 1], ["nighthunter", 1], ["poisoner", 1], ["werewolf", 1], ["blackknight", 1]], "items": [],
		"enemy": [["spider", 1], ["bloodpriest", 1], ["vampire", 1], ["halberdier", 1], ["necro", 1]]},
	{"n": "Джокер в рукаве", "d": "У вас пара и тройка рангов почти собрана. Джокер превращает героя в любую нужную карту.",
		"level": 4, "round": 8, "seed": 5505,
		"units": [["vampire", 1], ["halberdier", 1], ["bogwitch", 1], ["nighthunter", 1], ["cutpurse", 1], ["sellsword", 1]], "items": ["joker"],
		"enemy": [null, ["werewolf", 1], ["mercqueen", 1], ["shadowmaster", 1], ["crimsonwitch", 1]]},
	{"n": "Мастер клинков", "d": "Четыре разных Клинка — союз класса 2-го уровня: +25% АТК каждому клинку. Кто из них лишний?",
		"level": 4, "round": 8, "seed": 6606,
		"units": [["gargoyle", 1], ["countess", 1], ["cutpurse", 2], ["crossbow", 2], ["nighthunter", 1], ["executioner", 1], ["guildkiller", 1]], "items": ["sword"],
		"enemy": [null, ["blackknight", 1], ["cardinal", 2], ["countess", 1], ["gargoyle", 2]]},
	{"n": "Вязкая оборона", "d": "Каменный голем со свитой. Голем оглушает всех — долгий бой выиграет тот, кто переживёт землетрясения.",
		"level": 3, "round": 5, "seed": 7707, "monster": 5,
		"units": [["halberdier", 1], ["vampire", 2], ["nun", 1], ["sellsword", 2], ["crossbow", 1], ["cultist", 1]], "items": ["fang"], "enemy": []},
	{"n": "Авангард", "d": "Аугмент «Авангард» усиливает героя в центральной линии (+35% ОЗ, +20% АТК). Кому доверить центр?",
		"level": 4, "round": 9, "seed": 8808, "augs": ["vanguard"],
		"units": [["guildmaster", 1], ["vampirecount", 1], ["spadequeen", 1], ["cardinal", 1], ["werewolf", 1], ["nun", 2]], "items": ["thorns"],
		"enemy": [["spadequeen", 1], ["plaguelord", 1], ["countess", 1], ["deathlord", 1], ["executioner", 2]]},
]

static func count() -> int:
	return LIST.size()

static func get_p(i: int) -> Dictionary:
	return LIST[clampi(i, 0, LIST.size() - 1)]

static func cap(p: Dictionary) -> int:
	return Rules.cap_of(int(p.level))

## Отряд врага (5 линий).
static func enemy_board(p: Dictionary) -> Array:
	if p.has("monster"):
		return (Match.monster_info(int(p.monster)).board as Array).duplicate(true)
	var out: Array = []
	var uid := 70001
	for e in p.enemy:
		if e == null:
			out.append(null)
		else:
			out.append({"uid": uid, "id": String(e[0]), "star": int(e[1]), "items": (e[2] if e.size() > 2 else []).duplicate(), "fed": null})
		uid += 1
	return out

## Бой по расстановке: board — 5 линий из юнитов игрока. true — победа.
static func run(p: Dictionary, board: Array) -> String:
	var b := Battle.new(board, enemy_board(p), {"name": L.t("Вы"), "augs": p.get("augs", [])},
		{"name": L.t("Враг"), "ai": false, "monster": p.has("monster")}, int(p.seed), int(p.round))
	b.run_to_end()
	return b.outcome()

## Перебор (для тестов): {wins, total, naive}. limit — сколько расстановок проверить (случайная выборка при большем числе).
static func solve(p: Dictionary, limit := 2500) -> Dictionary:
	var units: Array = []
	var uid := 1
	for x in p.units:
		units.append({"uid": uid, "id": String(x[0]), "star": int(x[1]), "items": [], "fed": null})
		uid += 1
	var k: int = mini(cap(p), units.size())
	var items: Array = p.items
	var combos: Array = Ai.combos(range(units.size()), k)
	var lanes_all: Array = _perms([0, 1, 2, 3, 4], k)
	var cand: Array = []
	for c in combos:
		for ln in lanes_all:
			var item_opts: int = int(pow(k, items.size()))
			for io in item_opts:
				cand.append([c, ln, io])
	var rng := Rng.new(99)
	if cand.size() > limit:
		for i in range(cand.size() - 1, 0, -1):
			var j: int = rng.next_int(i + 1)
			var t = cand[i]; cand[i] = cand[j]; cand[j] = t
		cand = cand.slice(0, limit)
	var wins := 0
	var example: Array = []
	for cd in cand:
		var board := _board(units, cd[0], cd[1], items, int(cd[2]), k)
		if run(p, board) == "home":
			wins += 1
			if example.is_empty():
				example = board
	# «в лоб»: первые k карт на линии 0..k-1, усиления — первому
	var naive := _board(units, range(k), range(k), items, 0, k)
	return {"wins": wins, "total": cand.size(), "naive": run(p, naive), "example": example}

static func _board(units: Array, pick: Array, lanes: Array, items: Array, io: int, k: int) -> Array:
	var board: Array = [null, null, null, null, null]
	var chosen: Array = []
	for i in pick.size():
		var u: Dictionary = (units[pick[i]] as Dictionary).duplicate(true)
		board[lanes[i]] = u
		chosen.append(u)
	var x := io
	for it in items:
		var who: int = x % k
		x /= k
		(chosen[who].items as Array).append(it)
	return board

static func _perms(arr: Array, k: int) -> Array:
	var out: Array = []
	_perm_rec(arr, k, [], out)
	return out

static func _perm_rec(arr: Array, k: int, acc: Array, out: Array) -> void:
	if acc.size() == k:
		out.append(acc.duplicate())
		return
	for a in arr:
		if not acc.has(a):
			acc.append(a)
			_perm_rec(arr, k, acc, out)
			acc.pop_back()
